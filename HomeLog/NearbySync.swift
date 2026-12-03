import Combine
import CryptoKit
import Foundation
import MultipeerConnectivity

enum NearbyWire {
    static let service = "homelog-sync"
    static let maxBytes = 200 * 1024 * 1024

    static func key(_ secret: UUID) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(("HomeLog/nearby/v1/" + secret.uuidString).utf8))))
    }

    static func proof(_ label: String, secret: UUID) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: key(secret)))
    }

    static func seal<T: Encodable>(_ value: T, secret: UUID, role: String) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(value)
        guard data.count < maxBytes - 28,
              let sealed = try AES.GCM.seal(data, using: key(secret), authenticating: Data(role.utf8)).combined
        else { throw HomeError.tooLarge }
        return sealed
    }

    static func open<T: Decodable>(_ type: T.Type, _ bytes: Data, secret: UUID, role: String) throws -> T {
        guard bytes.count <= maxBytes else { throw HomeError.tooLarge }
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key(secret), authenticating: Data(role.utf8))
        return try PropertyListDecoder().decode(type, from: plaintext)
    }
}

@MainActor
final class NearbySync: ObservableObject {
    enum Status: String { case waiting, syncing, synced, conflict, unavailable, failed, premium }
    @Published private(set) var statuses: [UUID: Status] = [:]
    private weak var model: HomeModel?
    private var endpoints: [UUID: NearbyEndpoint] = [:]

    init(model: HomeModel) { self.model = model }

    func refresh(active: Bool) {
        let pairs = active && !Launch.testing && model?.loadingArchive == false ? (model?.state.nearbyPairs ?? []) : []
        let ids = Set(pairs.map(\.id))
        for id in Array(endpoints.keys) where !ids.contains(id) { endpoints.removeValue(forKey: id)?.stop() }
        for pair in pairs where endpoints[pair.id] == nil {
            let endpoint = NearbyEndpoint(pair: pair, model: model) { [weak self] status in self?.statuses[pair.id] = status }
            endpoints[pair.id] = endpoint
            endpoint.start()
        }
    }

    func retry(_ id: UUID, preferGuest: Bool? = nil) {
        endpoints[id]?.retry(preferGuest: preferGuest)
    }
}

@MainActor
private final class NearbyEndpoint: NSObject {
    let id: UUID
    let isHost: Bool
    private let peer: MCPeerID
    private let tag: String
    private weak var model: HomeModel?
    private let setStatus: (NearbySync.Status) -> Void
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var session: MCSession?
    private var partner: MCPeerID?
    private var candidates: [MCPeerID] = []
    private var request: NearbyRequest?
    private var challenge: UUID?
    private var received = false
    private var preference: Bool?
    private var ticker: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var upload: URL?
    private var running = false
    private var status: NearbySync.Status = .waiting { didSet { setStatus(status) } }

    init(pair: NearbyPair, model: HomeModel?, status: @escaping (NearbySync.Status) -> Void) {
        id = pair.id
        isHost = pair.isHost
        peer = MCPeerID(displayName: pair.device.uuidString)
        tag = NearbyWire.proof("advertise", secret: pair.id).prefix(12).base64EncodedString()
        self.model = model
        setStatus = status
    }

    func start() {
        running = true
        status = .waiting
        if isHost {
            let advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: ["pair": tag], serviceType: NearbyWire.service)
            self.advertiser = advertiser
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
        } else {
            let browser = MCNearbyServiceBrowser(peer: peer, serviceType: NearbyWire.service)
            self.browser = browser
            browser.delegate = self
            browser.startBrowsingForPeers()
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(12))
                    guard !Task.isCancelled else { break }
                    self?.connect()
                }
            }
        }
    }

    func stop() {
        running = false
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        ticker?.cancel()
        close()
    }

    func retry(preferGuest: Bool?) {
        if let preferGuest { preference = preferGuest }
        if status == .failed && candidates.isEmpty && session == nil {
            stop()
            start()
        }
        connect()
    }

    private func connect() {
        guard running, !isHost, session == nil, let browser, let partner = candidates.first,
              let pair = model?.state.nearbyPairs?.first(where: { $0.id == id }),
              let request = model?.nearbyRequest(pair: pair, preferGuest: preference) else { return }
        self.request = request
        let session = begin(with: partner)
        let proof = NearbyWire.proof("invite/" + peer.displayName, secret: id)
        browser.invitePeer(partner, to: session, withContext: proof, timeout: 15)
    }

    private func begin(with partner: MCPeerID) -> MCSession {
        let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        self.session = session
        self.partner = partner
        session.delegate = self
        status = .syncing
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { self?.fail(.failed) }
        }
        return session
    }

    private func close() {
        timeout?.cancel()
        operation?.cancel()
        let previous = session
        session = nil
        request = nil
        challenge = nil
        received = false
        partner = nil
        previous?.disconnect()
        if let upload { try? FileManager.default.removeItem(at: upload) }
        upload = nil
    }

    private func fail(_ state: NearbySync.Status) {
        status = state
        close()
    }

    private func send<T: Encodable>(_ message: T, role: String, over connection: MCSession, to target: MCPeerID) {
        guard let challenge else { return }
        let authenticatedRole = role + "/" + challenge.uuidString
        operation = Task { [weak self, id = self.id] in
            do {
                let packet = try await Task.detached(priority: .utility) {
                    try NearbyWire.seal(message, secret: id, role: authenticatedRole)
                }.value
                guard let self, self.session === connection, !Task.isCancelled else { return }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("HomeLog-nearby-" + UUID().uuidString)
                try packet.write(to: file, options: [.atomic, .completeFileProtection])
                self.upload = file
                connection.sendResource(at: file, withName: role, toPeer: target) { [weak self] error in
                    Task { @MainActor in
                        try? FileManager.default.removeItem(at: file)
                        guard let self, self.session === connection else { return }
                        self.upload = nil
                        if error != nil { self.fail(.failed) }
                    }
                }
            } catch {
                guard let self, self.session === connection, !Task.isCancelled else { return }
                self.fail(.failed)
            }
        }
    }

    private func receive(_ data: Data, role: String, over connection: MCSession, from source: MCPeerID) {
        guard session === connection, partner == source, !received, let challenge,
              role == (isHost ? "request" : "response") else { return }
        received = true
        let authenticatedRole = role + "/" + challenge.uuidString
        operation = Task { [weak self, id = self.id, isHost = self.isHost] in
            do {
                if isHost {
                    var request = try await Task.detached(priority: .utility) {
                        try NearbyWire.open(NearbyRequest.self, data, secret: id, role: authenticatedRole)
                    }.value
                    guard let self, self.session === connection, !Task.isCancelled, let model = self.model,
                          request.device.uuidString == source.displayName else { return }
                    request.preferGuest = self.preference ?? request.preferGuest
                    let response: NearbyResponse
                    do {
                        response = try model.answerNearby(request, pairID: id)
                    } catch {
                        let result: NearbyResponse.Status = (error as? NearbySyncError) == .conflict ? .conflict : .unavailable
                        guard let device = UUID(uuidString: self.peer.displayName) else { return }
                        response = NearbyResponse(nonce: request.nonce, device: device, status: result)
                    }
                    switch response.status {
                    case .synced: self.status = .synced; self.preference = nil
                    case .conflict: self.status = .conflict
                    case .unavailable: self.status = .unavailable
                    case .busy: self.status = .waiting
                    }
                    self.send(response, role: "response", over: connection, to: source)
                } else {
                    let response = try await Task.detached(priority: .utility) {
                        try NearbyWire.open(NearbyResponse.self, data, secret: id, role: authenticatedRole)
                    }.value
                    guard let self, self.session === connection, !Task.isCancelled,
                          let model = self.model, let request = self.request,
                          response.nonce == request.nonce, response.device.uuidString == source.displayName else { return }
                    switch response.status {
                    case .synced:
                        try model.acceptNearby(response, request: request, pairID: id)
                        self.preference = nil
                        self.fail(.synced)
                    case .conflict: self.fail(.conflict)
                    case .unavailable: self.fail(.unavailable)
                    case .busy: self.fail(.waiting)
                    }
                }
            } catch {
                guard let self, self.session === connection, !Task.isCancelled else { return }
                if (error as? HomeError) == .premium { self.fail(.premium) }
                else if (error as? NearbySyncError) == .conflict { self.fail(.conflict) }
                else if (error as? NearbySyncError) == .unavailable { self.fail(.waiting) }
                else { self.fail(.failed) }
            }
        }
    }
}

extension NearbyEndpoint: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer source: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard running, self.advertiser === advertiser, isHost, session == nil, let context,
                  let sourceID = UUID(uuidString: source.displayName),
                  let pair = model?.state.nearbyPairs?.first(where: { $0.id == id }), pair.partner == nil || pair.partner == sourceID,
                  HMAC<SHA256>.isValidAuthenticationCode(context, authenticating: Data(("invite/" + source.displayName).utf8), using: NearbyWire.key(id))
            else { invitationHandler(false, nil); return }
            invitationHandler(true, begin(with: source))
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in if self.advertiser === advertiser && running { fail(.failed) } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer source: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard running, self.browser === browser, info?["pair"] == tag,
                  let sourceID = UUID(uuidString: source.displayName),
                  let pair = model?.state.nearbyPairs?.first(where: { $0.id == id }), pair.partner == nil || pair.partner == sourceID
            else { return }
            if !candidates.contains(source) { candidates.append(source) }
            connect()
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer source: MCPeerID) {
        Task { @MainActor in if self.browser === browser { candidates.removeAll { $0 == source } } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in if self.browser === browser && running { fail(.failed) } }
    }

    nonisolated func session(_ session: MCSession, peer source: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard self.session === session, partner == source else { return }
            if state == .connected, isHost, challenge == nil {
                let value = UUID()
                challenge = value
                do { try session.send(Data(value.uuidString.utf8), toPeers: [source], with: .reliable) }
                catch { fail(.failed) }
            }
            if state == .notConnected { close(); if status == .syncing { status = .waiting } }
        }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        let bytes: Data? = localURL.flatMap { url in
            guard error == nil, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= NearbyWire.maxBytes else { return nil }
            return try? Data(contentsOf: url, options: .alwaysMapped)
        }
        Task { @MainActor in
            guard self.session === session, partner == peerID else { return }
            guard let bytes else { fail(.failed); return }
            receive(bytes, role: resourceName, over: session, from: peerID)
        }
    }

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {
        if progress.totalUnitCount > Int64(NearbyWire.maxBytes) { progress.cancel() }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard data.count == 36, let text = String(data: data, encoding: .utf8), let value = UUID(uuidString: text) else { return }
        Task { @MainActor in
            guard self.session === session, partner == peerID, !isHost, challenge == nil, let request else { return }
            challenge = value
            send(request, role: "request", over: session, to: peerID)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        stream.close()
    }
}
