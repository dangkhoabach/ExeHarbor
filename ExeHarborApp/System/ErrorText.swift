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
        case let failure as ImportFailure:
            switch failure {
            case .running:
                return String(localized: "Quit Whisky and its programs first.", bundle: b)
            case .notEnoughSpace(let needed, let available):
                let n = ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)
                let a = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
                return String(localized: "The import needs \(n) free on this disk; \(a) is free.", bundle: b)
            case .copy(let path, ENOSPC):
                return String(localized: "The disk is full. It stopped at \(path).", bundle: b)
            case .copy(let path, let code):
                return String(localized: "\(path) could not be copied: \(String(cString: strerror(code)))", bundle: b)
            }
        case let failure as WhiskyBottle.Failure:
            switch failure {
            case .unknownVersion(let version):
                return String(localized: "It was made by a version of Whisky that ExeHarbor does not know (\(version)).", bundle: b)
            case .unreadable(let file):
                return String(localized: "Its file \(file) cannot be read.", bundle: b)
            }
        case let failure as BenchRunner.Failure:
            switch failure {
            case .noResult(let runtime):
                return String(localized: "The \(runtime) run gave no result.", bundle: b)
            }
        case let failure as SaveBackup.Failure:
            switch failure {
            case .incomplete(let path):
                return String(localized: "The copy of \(path) does not have every file.", bundle: b)
            case .unknownPlace(let path):
                return String(localized: "\(path) cannot be found from this Mac.", bundle: b)
            }
        case let failure as SaveKeeper.Failure:
            switch failure {
            case .running(let name):
                return String(localized: "Quit \(name) first: it would write over the restored saves.", bundle: b)
            case .tooWide:
                return String(localized: "Choose the game's own folder, not one that holds other things too.", bundle: b)
            }
        case let failure as ModKeeper.Failure:
            switch failure {
            case .running(let name):
                return String(localized: "Quit \(name) first: its files cannot change while it runs.", bundle: b)
            case .rival(let name):
                return String(localized: "\(name) already loads mods through the same file. Turn it off first.", bundle: b)
            case .outside:
                return String(localized: "Choose a folder inside the game's folder.", bundle: b)
            case .tooWide:
                return String(localized: "Choose the mod's own folder, not one that holds other things too.", bundle: b)
            }
        case let failure as ModStore.Failure:
            switch failure {
            case .gameMissing:
                return String(localized: "The game's folder is not there. If it is on another disk, connect it first.", bundle: b)
            case .blocked(let path):
                return String(localized: "\(path) in the game's folder leads somewhere else, so no mod is put there.", bundle: b)
            }
        case let failure as ModArchive.Failure:
            switch failure {
            case .password:
                return String(localized: "The archive has a password. Unpack it yourself and add the folder.", bundle: b)
            case .unreadable(let detail):
                return String(localized: "The archive cannot be read. \(detail)", bundle: b)
            case .unsafe(let name):
                return String(localized: "The archive wants to write outside its own folder (\(name)), so nothing of it was used.", bundle: b)
            case .empty:
                return String(localized: "There are no files in it.", bundle: b)
            }
        case let failure as ModContents.Unsupported:
            switch failure {
            case .installerScript:
                return String(localized: "It has an installer with choices of its own (FOMOD), which ExeHarbor cannot run.", bundle: b)
            case .plugInOrder:
                return String(localized: "It has plug-ins that need a set order (.esp, .esm, .esl), which ExeHarbor cannot give them.", bundle: b)
            case .ownLauncher(let name):
                return String(localized: "The game has to be started with its \(name) instead. Copy it into the game's folder and add that program to ExeHarbor.", bundle: b)
            case .graphics(let name):
                return String(localized: "It replaces the graphics with its \(name), which the engine needs to draw on the Mac.", bundle: b)
            case .architecture(let name, let is64Bit):
                return is64Bit ? String(localized: "\(name) is for 64-bit games, and this one is 32-bit. Look for the x86 version of the mod.", bundle: b)
                    : String(localized: "\(name) is for 32-bit games, and this one is 64-bit. Look for the x64 version of the mod.", bundle: b)
            }
        case let failure as URLError where Downloader.isConnectivity(failure) && failure.code != .cancelled:
            return String(localized: "The Mac is not connected to the internet, or the server cannot be reached. Try again once it is; a download continues where it stopped.", bundle: b)
        default:
            return error.localizedDescription
        }
    }
}
