import ExeHarborCore
import Foundation

/// The words shown for an error, in the app's language. Core's own texts are
/// English (they also go into logs and reports); the ones a person meets are
/// translated here.
enum ErrorText {
    static func describe(_ error: Error) -> String {
        let b = AppLocale.bundle
        switch error {
        case let failure as EngineInstaller.Failure:
            switch failure {
            case .notAppleSilicon:
                return String(localized: "The engine runs only on a Mac with Apple silicon.", bundle: b)
            case .macOSTooOld(let needed):
                return String(localized: "The engine needs macOS \(needed) or later.", bundle: b)
            case .unpack(let detail):
                return String(localized: "The engine could not be unpacked: \(detail)", bundle: b)
            case .signature(let detail):
                return String(localized: "The engine's signature is not the expected one: \(detail)", bundle: b)
            case .notEnoughSpace(let needed, let available):
                let n = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                let a = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
                return String(localized: "The engine and the first Windows environment need \(n) free on this disk; \(a) is free.", bundle: b)
            }
        case let failure as Downloader.Failure:
            switch failure {
            case .http(let code):
                let text = String(code)
                return String(localized: "The server answered \(text).", bundle: b)
            case .checksum(let expected, let actual):
                return String(localized: "The file is not the expected one (SHA-256 \(actual), expected \(expected)).", bundle: b)
            case .host(let host):
                return String(localized: "The download came from an unexpected server (\(host)).", bundle: b)
            }
        case let failure as ComponentInstaller.Failure:
            switch failure {
            case .untrustedSource(let detail):
                return String(localized: "The download did not come from the expected publisher: \(detail)", bundle: b)
            case .installerFailed(let name, let status):
                let text = String(status)
                return String(localized: "\(name) did not install (status \(text)).", bundle: b)
            }
        case let failure as BenchRunner.Failure:
            switch failure {
            case .noResult(let runtime):
                return String(localized: "The \(runtime) run gave no result.", bundle: b)
            }
        case let failure as URLError where Downloader.isConnectivity(failure) && failure.code != .cancelled:
            return String(localized: "The Mac is not connected to the internet, or the server cannot be reached. Try again once it is; a download continues where it stopped.", bundle: b)
        default:
            return error.localizedDescription
        }
    }
}
