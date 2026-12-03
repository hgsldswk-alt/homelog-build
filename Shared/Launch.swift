import Foundation

enum Launch {
    static let freePeriod = false
    static let arguments = ProcessInfo.processInfo.arguments
    static var testing: Bool {
        _isDebugAssertConfiguration() &&
            (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
             ["-seed", "-ui-test", "-paywall", "-pro", "-skip-first-paywall"].contains(where: arguments.contains))
    }
    static func value(_ flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

enum L {
    static func t(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    static func f(_ key: String, _ values: CVarArg...) -> String {
        String(format: t(key), locale: Locale.current, arguments: values)
    }
}
