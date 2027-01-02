import Darwin
import Foundation

/// Installs or updates the user-downloaded official Spotify Soloist binary into
/// PicoSpot's Application Support bin directory without requiring Terminal commands.
///
/// Accepts either a raw `soloist` executable or an official `.tar.gz`/`.tgz`/`.tar`/`.zip`
/// archive, validates the binary header, removes macOS Gatekeeper quarantine via
/// `removexattr`, sets `0755` permissions, and atomically replaces the target binary.
enum SoloistInstaller {
    static let downloadsPageURL = URL(string: "https://developer.spotify.com/documentation/soloist/downloads")!

    static var defaultInstallURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("PicoSpot/bin/soloist")
    }

    enum InstallError: LocalizedError, Equatable {
        case sourceNotFound
        case archiveExtractionFailed(String)
        case binaryNotFoundInArchive
        case invalidBinary(String)
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .sourceNotFound:
                return "Selected Soloist file could not be found."
            case .archiveExtractionFailed(let detail):
                return "Could not unpack Soloist archive: \(detail)"
            case .binaryNotFoundInArchive:
                return "No `soloist` executable was found inside the selected archive."
            case .invalidBinary(let detail):
                return "Selected file is not a valid macOS Soloist executable (\(detail))."
            case .installFailed(let detail):
                return "Failed to install Soloist: \(detail)"
            }
        }
    }

    @discardableResult
    static func install(from sourceURL: URL, to destinationURL: URL = defaultInstallURL) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw InstallError.sourceNotFound
        }

        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("picospot-soloist-install-\(UUID().uuidString)")
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingRoot) }

        let candidateURL: URL
        let lowerName = sourceURL.lastPathComponent.lowercased()
        if lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tgz") || lowerName.hasSuffix(".tar") {
            let extractDir = stagingRoot.appendingPathComponent("extracted")
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try runTool(executable: "/usr/bin/tar", arguments: ["-xf", sourceURL.path, "-C", extractDir.path])
            candidateURL = try locateSoloistBinary(in: extractDir)
        } else if lowerName.hasSuffix(".zip") {
            let extractDir = stagingRoot.appendingPathComponent("extracted")
            try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try runTool(executable: "/usr/bin/ditto", arguments: ["-x", "-k", sourceURL.path, extractDir.path])
            candidateURL = try locateSoloistBinary(in: extractDir)
        } else {
            candidateURL = sourceURL
        }

        try validateExecutableCandidate(at: candidateURL)

        let destinationDir = destinationURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
            let stagedBinary = destinationDir.appendingPathComponent(".soloist.tmp.\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stagedBinary) }
            try fm.copyItem(at: candidateURL, to: stagedBinary)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedBinary.path)
            clearQuarantineAttribute(at: stagedBinary.path)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: stagedBinary)
            } else {
                try fm.moveItem(at: stagedBinary, to: destinationURL)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destinationURL.path)
            clearQuarantineAttribute(at: destinationURL.path)
            return destinationURL
        } catch let error as InstallError {
            throw error
        } catch {
            throw InstallError.installFailed(error.localizedDescription)
        }
    }

    static func validateExecutableCandidate(at url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw InstallError.invalidBinary("not a regular file")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw InstallError.invalidBinary("unreadable file")
        }
        defer { try? handle.close() }

        let header = (try? handle.read(upToCount: 4)) ?? Data()
        guard header.count >= 2 else {
            throw InstallError.invalidBinary("file is empty")
        }
        let bytes = Array(header)
        let isShebang = bytes[0] == 0x23 && bytes[1] == 0x21 // #!
        let isMachO: Bool
        if bytes.count >= 4 {
            let magic = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            isMachO = magic == 0xFEEDFACF // MH_MAGIC_64
                || magic == 0xCFFAEDFE    // MH_CIGAM_64 (arm64 / x86_64 little-endian)
                || magic == 0xFEEDFACE    // MH_MAGIC
                || magic == 0xCEFAEDFE    // MH_CIGAM
                || magic == 0xCAFEBABE    // FAT_MAGIC
                || magic == 0xBEBAFECA    // FAT_CIGAM
        } else {
            isMachO = false
        }
        guard isMachO || isShebang else {
            throw InstallError.invalidBinary("expected a macOS Mach-O executable")
        }
    }

    private static func locateSoloistBinary(in root: URL) throws -> URL {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw InstallError.binaryNotFoundInArchive
        }
        var matches: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent == "soloist" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            if values?.isRegularFile == true {
                matches.append(fileURL)
            }
        }
        guard let chosen = matches.sorted(by: { $0.path.count < $1.path.count }).first else {
            throw InstallError.binaryNotFoundInArchive
        }
        return chosen
    }

    private static func runTool(executable: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            throw InstallError.archiveExtractionFailed(error.localizedDescription)
        }
        proc.waitUntilExit()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus == 0 else {
            let detail = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw InstallError.archiveExtractionFailed(detail.isEmpty ? "exit \(proc.terminationStatus)" : detail)
        }
    }

    private static func clearQuarantineAttribute(at path: String) {
        _ = path.withCString { cPath in
            removexattr(cPath, "com.apple.quarantine", 0)
        }
    }
}
