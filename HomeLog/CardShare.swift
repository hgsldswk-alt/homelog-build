import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

enum DownloadCode {
    static func url(storeID: String?) -> URL {
        if let storeID, !storeID.isEmpty, storeID.utf8.allSatisfy({ (48...57).contains($0) }) {
            return URL(string: "https://apps.apple.com/app/id" + storeID)!
        }
        return URL(string: "https://apps.apple.com/")!
    }

    static func image(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let bitmap = code.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cg = CIContext().createCGImage(bitmap, from: bitmap.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

struct CardShareView: View {
    static let hashtags = "#房屋维护 #HomeMaintenance #住まいのメンテナンス"

    @EnvironmentObject private var model: HomeModel
    let milestone: Bool
    @State private var file: URL?
    @State private var qr: UIImage?

    private var title: String { L.t(milestone ? "milestone.year" : "share.card") }
    private var figure: some View {
        HomeCard(title: title, roomCount: model.rooms.count, itemCount: model.items.filter { !$0.archived }.count,
                 completionCount: model.archive.log.filter { $0.homeID == model.house.id && $0.taskID != nil && $0.kind == .maintenance }.count,
                 milestone: milestone, qr: qr)
    }

    var body: some View {
        EditorPage(title: title) {
            ScrollView {
                VStack(spacing: 12) {
                    figure
                    if let file {
                        ShareLink(item: file) {
                            Label(L.t("share.card"), systemImage: "square.and.arrow.up")
                                .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                                .foregroundStyle(.white).background(Palette.green, in: RoundedRectangle(cornerRadius: 14))
                        }.accessibilityIdentifier("share-card-file")
                    } else {
                        ActionButton(title: L.t("generate.card"), icon: "photo", id: "generate-card", action: generate)
                    }
                    TextButton(title: L.t("copy.tags"), id: "copy-hashtags") {
                        UIPasteboard.general.string = Self.hashtags
                        model.notice = L.t("copied")
                    }
                }.page()
            }
        }
        .task {
            let url = DownloadCode.url(storeID: Bundle.main.object(forInfoDictionaryKey: "APP_STORE_ID") as? String)
            qr = DownloadCode.image(for: url)
            generate()
        }
    }

    private func generate() {
        model.act {
            guard qr != nil else { throw HomeError.invalid }
            let renderer = ImageRenderer(content: figure.frame(width: 360, height: 450).environment(\.dynamicTypeSize, .medium))
            renderer.proposedSize = ProposedViewSize(width: 360, height: 450)
            renderer.scale = 3
            guard let data = renderer.uiImage?.pngData() else { throw HomeError.invalid }
            file = try Documents.file(data, name: milestone ? "HomeLog-one-year.png" : "HomeLog-card.png")
        }
    }
}

private struct HomeCard: View {
    let title: String
    let roomCount: Int
    let itemCount: Int
    let completionCount: Int
    let milestone: Bool
    let qr: UIImage?

    var body: some View {
        VStack(spacing: 8) {
            Text(L.t("app.name")).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.green)
            Image("heroHouse").resizable().scaledToFit()
                .padding(8)
                .frame(width: 194, height: 160)
                .accessibilityHidden(true)
                .overlay(alignment: .bottomTrailing) {
                    if milestone {
                        Image("milestoneRosette").resizable().scaledToFit()
                            .frame(width: 40, height: 40)
                            .accessibilityHidden(true)
                    }
                }
            Text(title).font(.title2.bold()).foregroundStyle(Palette.forest).multilineTextAlignment(.center)
            HStack(alignment: .top, spacing: 8) {
                metric("rooms", roomCount)
                metric("archive.items", itemCount)
                metric("completed", completionCount)
            }
            HStack(spacing: 10) {
                if let qr {
                    Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().frame(width: 55, height: 55)
                        .padding(7).background(.white, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel(L.t("download.qr"))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("download.qr")).font(.caption.bold())
                    Text(CardShareView.hashtags).font(.caption2).foregroundStyle(Palette.muted)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.paper)
        .overlay {
            RoundedRectangle(cornerRadius: 19).strokeBorder(
                LinearGradient(colors: [Palette.green, Palette.mustard.opacity(0.7), Palette.green],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 19))
    }

    private func metric(_ key: String, _ value: Int) -> some View {
        VStack(spacing: 3) {
            Text(value.formatted()).font(.system(.title3, design: .rounded).weight(.bold))
            Text(L.t(key)).font(.caption2).multilineTextAlignment(.center)
        }.foregroundStyle(Palette.forest).frame(maxWidth: .infinity)
    }
}
