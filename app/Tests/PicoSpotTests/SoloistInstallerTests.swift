import Darwin
import Foundation
import Testing
@testable import PicoSpot

@Suite
struct SoloistInstallerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picospot-installer-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFakeMachO(at url: URL) throws {
        // Minimal 64-bit little-endian Mach-O magic header (arm64 / x86_64).
        let data = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
        try data.write(to: url)
    }

    @Test func installsRawMachOBinarySetsExecutablePermissionsAndClearsQuarantine() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("soloist")
        try writeFakeMachO(at: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        // Attach a quarantine xattr so we verify SoloistInstaller strips it.
        let qValue = "0081;00000000;Safari;"
        _ = source.path.withCString { cPath in
            qValue.withCString { cVal in
                setxattr(cPath, "com.apple.quarantine", cVal, strlen(cVal), 0, 0)
            }
        }

        let dest = dir.appendingPathComponent("bin/soloist")
        let installed = try SoloistInstaller.install(from: source, to: dest)
        #expect(installed == dest)
        #expect(FileManager.default.isExecutableFile(atPath: dest.path))

        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o755)

        let xattrResult = dest.path.withCString { cPath in
            getxattr(cPath, "com.apple.quarantine", nil, 0, 0, 0)
        }
        #expect(xattrResult == -1)
    }

    @Test func extractsAndInstallsSoloistFromTarGzArchiveAndReplacesExisting() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payloadDir = dir.appendingPathComponent("payload/nested")
        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        let rawBinary = payloadDir.appendingPathComponent("soloist")
        try writeFakeMachO(at: rawBinary)

        let archive = dir.appendingPathComponent("soloist_release_arm64.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", dir.appendingPathComponent("payload").path, "nested/soloist"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)

        let dest = dir.appendingPathComponent("bin/soloist")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho old\n".utf8).write(to: dest)

        let installed = try SoloistInstaller.install(from: archive, to: dest)
        #expect(installed == dest)
        #expect(FileManager.default.isExecutableFile(atPath: dest.path))
        let installedData = try Data(contentsOf: dest)
        #expect(installedData.prefix(4) == Data([0xCF, 0xFA, 0xED, 0xFE]))
    }

    @Test func extractsAndInstallsSoloistFromZipArchive() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payloadDir = dir.appendingPathComponent("zip-payload")
        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        let rawBinary = payloadDir.appendingPathComponent("soloist")
        try writeFakeMachO(at: rawBinary)

        let archive = dir.appendingPathComponent("soloist.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", payloadDir.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)

        let dest = dir.appendingPathComponent("bin/soloist")
        let installed = try SoloistInstaller.install(from: archive, to: dest)
        #expect(installed == dest)
        #expect(FileManager.default.isExecutableFile(atPath: dest.path))
    }

    @Test func rejectsNonExecutableFileMissingSourceAndArchiveWithoutSoloist() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = dir.appendingPathComponent("bin/soloist")
        let missing = dir.appendingPathComponent("does-not-exist")
        #expect(throws: SoloistInstaller.InstallError.sourceNotFound) {
            try SoloistInstaller.install(from: missing, to: dest)
        }

        let bogus = dir.appendingPathComponent("not-a-binary.txt")
        try Data("just some plain text".utf8).write(to: bogus)
        do {
            _ = try SoloistInstaller.install(from: bogus, to: dest)
            Issue.record("Expected invalidBinary error")
        } catch let error as SoloistInstaller.InstallError {
            guard case .invalidBinary = error else {
                Issue.record("Expected invalidBinary, got \(error)")
                return
            }
        }

        let emptyPayload = dir.appendingPathComponent("empty-payload")
        try FileManager.default.createDirectory(at: emptyPayload, withIntermediateDirectories: true)
        try Data("readme".utf8).write(to: emptyPayload.appendingPathComponent("README.txt"))
        let archive = dir.appendingPathComponent("no-soloist.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", emptyPayload.path, "README.txt"]
        try tar.run()
        tar.waitUntilExit()
        #expect(tar.terminationStatus == 0)

        #expect(throws: SoloistInstaller.InstallError.binaryNotFoundInArchive) {
            try SoloistInstaller.install(from: archive, to: dest)
        }
    }
}
