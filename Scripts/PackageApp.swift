import AppKit
import Darwin
import Security

@main enum Packager {
    private static let helperID = "io.github.idealstarry.concertino.tun"

    private static func sign(_ file: URL, _ flags: [String]) throws {
        let signer = Process()
        signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = flags + [file.path]
        try signer.run()
        signer.waitUntilExit()
        guard signer.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
    }

    private static func signature(_ url: URL, matching requirement: String? = nil) -> [String: Any]? {
        var code: SecStaticCode?, rule: SecRequirement?, info: CFDictionary?
        if let requirement {
            guard SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess,
                  rule != nil else { return nil }
        }
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), rule) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return info as? [String: Any]
    }

    /// Avoid a second private-key operation for an unchanged TUN helper.
    /// Compare only thin executables, using the same ad hoc options on two
    /// disposable copies. Only the original verified Apple signature is reused.
    static func reuseHelper(from app: URL, identity: String, built: URL, scratch: URL) throws -> Bool {
        guard identity.count == 40, identity.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return false }
        let anchor = "anchor apple generic and certificate leaf = H\"\(identity)\""
        guard signature(app, matching: "identifier \"io.github.idealstarry.concertino\" and " + anchor) != nil
        else { return false }
        let previous = app.appendingPathComponent("Contents/Helpers/ConcertinoTUN")
        let saved = scratch.appendingPathComponent("signed-helper")
        var attributes = stat()
        guard lstat(previous.path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              (1..<10_000_000).contains(attributes.st_size) else { return false }
        try FileManager.default.copyItem(at: previous, to: saved)
        guard let fields = signature(saved, matching: "identifier \"\(helperID)\" and " + anchor),
              fields[kSecCodeInfoFlags as String] as? UInt32 == SecCodeSignatureFlags.runtime.rawValue,
              fields[kSecCodeInfoEntitlementsDict as String] == nil else { return false }
        func normalizedHash(_ file: URL) throws -> Data? {
            let bytes = try Data(contentsOf: file)
            guard bytes.starts(with: [0xcf, 0xfa, 0xed, 0xfe]) else { return nil } // MH_MAGIC_64
            let copy = scratch.appendingPathComponent(UUID().uuidString)
            try bytes.write(to: copy, options: .withoutOverwriting)
            try sign(copy, ["--force", "--options", "runtime", "--timestamp=none", "--sign", "-",
                            "--identifier", helperID])
            return signature(copy)?[kSecCodeInfoUnique as String] as? Data
        }
        guard let expected = try normalizedHash(built), expected.count == 20,
              try normalizedHash(saved) == expected else { return false }
        guard rename(saved.path, built.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return true
    }

    static func chunk(_ type: String, _ payload: Data) -> Data {
        var data = Data(type.utf8), size = UInt32(payload.count + 8).bigEndian
        withUnsafeBytes(of: &size) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }
    static func icon(at destination: URL, mark: ScoreMark) throws {
        let codes = [(16, "icp4"), (32, "ic11"), (32, "icp5"), (64, "ic12"), (128, "ic07"),
                     (256, "ic13"), (256, "ic08"), (512, "ic14"), (512, "ic09"), (1024, "ic10")]
        var all = Data()
        for (size, code) in codes {
            let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            mark.draw(in: CGRect(x: 0, y: 0, width: size, height: size), context: ctx,
                           ink: CGColor(gray: 0.035, alpha: 1), placement: .appIcon)
            let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
            all.append(chunk(code, png))
        }
        try chunk("icns", all).write(to: destination)
    }
    static func main() {
        guard CommandLine.arguments.count == 5 else {
            FileHandle.standardError.write(Data("Usage: PackageApp executable Info.plist output.app helper\n".utf8))
            exit(EX_USAGE)
        }
        do {
            try package()
        } catch {
            // Cancelling Keychain access makes codesign exit unsuccessfully.
            // Unwind the staging directory before returning a normal failure.
            let reason = (error as? CocoaError)?.code == .executableNotLoadable
                ? "Signing or verification did not complete. The existing app was left unchanged."
                : "Could not package Concertino. \(error.localizedDescription)"
            FileHandle.standardError.write(Data((reason + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func package() throws {
        let args = CommandLine.arguments, fm = FileManager.default
        let output = URL(fileURLWithPath: args[3]), parent = output.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".package-" + UUID().uuidString)
        let bundle = temporary.appendingPathComponent("Concertino.app")
        try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temporary) }
        let agents = bundle.appendingPathComponent("Contents/Library/LaunchAgents")
        let proxy = "io.github.idealstarry.concertino.proxy.plist"
        try fm.createDirectory(at: agents, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "Resources/" + proxy), to: agents.appendingPathComponent(proxy))
        let helpers = bundle.appendingPathComponent("Contents/Helpers")
        try fm.createDirectory(at: helpers, withIntermediateDirectories: true)
        let tunnel = helpers.appendingPathComponent("ConcertinoTUN")
        try fm.copyItem(at: URL(fileURLWithPath: args[4]), to: tunnel)
        let resources = bundle.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/Concertino/Marks"), to: resources.appendingPathComponent("Marks"))
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/Concertino/EnsembleApp"), to: resources.appendingPathComponent("EnsembleApp"))
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/Concertino/KaTeX"), to: resources.appendingPathComponent("KaTeX"))
        try fm.copyItem(at: URL(fileURLWithPath: "docs/mihomo.json"), to: resources.appendingPathComponent("mihomo.json"))
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/ConcertinoCore/api-prices.json"),
                        to: resources.appendingPathComponent("api-prices.json"))
        for name in ["LICENSE", "NOTICE"] {
            try fm.copyItem(at: URL(fileURLWithPath: name), to: resources.appendingPathComponent(name + ".txt"))
        }
        try fm.copyItem(at: URL(fileURLWithPath: "Scripts/ConfigureSessionHooks.py"), to: resources.appendingPathComponent("ConfigureSessionHooks.py"))
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/CTOML/LICENSE"), to: resources.appendingPathComponent("tomlc17-LICENSE.txt"))
        try fm.copyItem(at: URL(fileURLWithPath: "Sources/CZstd/LICENSE"), to: resources.appendingPathComponent("zstd-LICENSE.txt"))
        let probe = URL(fileURLWithPath: "Sources/Concertino/Probe")
        let packagedProbe = resources.appendingPathComponent("Probe")
        try fm.createDirectory(at: packagedProbe, withIntermediateDirectories: true)
        for script in try fm.contentsOfDirectory(at: probe, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            where ["py", "rb"].contains(script.pathExtension) {
            guard try script.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try fm.copyItem(at: script, to: packagedProbe.appendingPathComponent(script.lastPathComponent))
        }
        let localization = URL(fileURLWithPath: "Sources/Concertino/Localization")
        for folder in try fm.contentsOfDirectory(at: localization, includingPropertiesForKeys: nil) where folder.pathExtension == "lproj" {
            try fm.copyItem(at: folder, to: resources.appendingPathComponent(folder.lastPathComponent))
        }
        // Keep SwiftPM's original executable for symbolication. Only the
        // packaged copy drops debug and local symbols, before code signing.
        let strip = Process()
        strip.executableURL = URL(fileURLWithPath: "/usr/bin/strip")
        strip.arguments = ["-S", "-x", "-o", bundle.appendingPathComponent("Contents/MacOS/Concertino").path, args[1]]
        try strip.run()
        strip.waitUntilExit()
        guard strip.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        try fm.copyItem(at: URL(fileURLWithPath: args[2]), to: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let mark = ScoreMark(fontURL: resources.appendingPathComponent("Marks/Bravura/Bravura.otf")) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try icon(at: resources.appendingPathComponent("AppIcon.icns"), mark: mark)
        guard let refresh = MenuRefreshSymbol.templatePNG() else { throw CocoaError(.fileWriteUnknown) }
        try refresh.write(to: resources.appendingPathComponent(MenuRefreshSymbol.fileName))
        // Repeated development builds can use the same existing Apple signing
        // identity. Never create a credential or change keychain trust here.
        let identity = ProcessInfo.processInfo.environment["CONCERTINO_SIGN_IDENTITY"] ?? "-"
        guard !identity.isEmpty else { throw CocoaError(.executableNotLoadable) }
        let flags = ["--force", "--options", "runtime", "--timestamp=none", "--sign", identity]
        let previous = ProcessInfo.processInfo.environment["CONCERTINO_SIGNED_APP"] ?? "build/Concertino.app"
        if try !reuseHelper(from: URL(fileURLWithPath: previous), identity: identity, built: tunnel, scratch: temporary) {
            try sign(tunnel, flags + ["--identifier", helperID])
        }
        try sign(bundle, flags)
        try sign(bundle, ["--verify", "--strict", "--deep"])
        if fm.fileExists(atPath: output.path) {
            // Swap entire signed bundles so a running app never sees a partially copied executable.
            guard renameatx_np(AT_FDCWD, bundle.path, AT_FDCWD, output.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else { try fm.moveItem(at: bundle, to: output) }
        print(output.path)
    }
}
