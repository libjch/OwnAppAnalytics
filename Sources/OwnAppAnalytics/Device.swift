import Foundation
#if canImport(UIKit)
import UIKit
#endif

extension Context {
    @MainActor
    static var current: Context {
        let info = Bundle.main.infoDictionary ?? [:]
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return Context(
            device: deviceKind,
            model: model,
            os: "\(system.majorVersion).\(system.minorVersion)",
            version: "\(info["CFBundleShortVersionString"] as? String ?? "0") (\(info["CFBundleVersion"] as? String ?? "0"))",
            channel: channel,
            language: String((Bundle.main.preferredLocalizations.first ?? "en").prefix { $0 != "-" && $0 != "_" }),
            country: Locale.current.region?.identifier
        )
    }

    @MainActor
    private static var deviceKind: String {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if ProcessInfo.processInfo.isiOSAppOnMac { return "mac" }
        return switch UIDevice.current.userInterfaceIdiom {
        case .pad: "ipad"
        case .vision: "vision"
        default: "iphone"
        }
        #else
        return "mac"
        #endif
    }

    /// "iPhone18,1", also in the simulator.
    private static var model: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Testers and developers are kept apart from the users of the App Store.
    private static var channel: String {
        #if DEBUG || targetEnvironment(simulator)
        return "dev"
        #else
        // Present in apps installed by Xcode, removed by the App Store and TestFlight.
        if Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil { return "dev" }
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "testflight" : "appstore"
        #endif
    }
}
