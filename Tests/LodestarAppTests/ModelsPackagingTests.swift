import Foundation
@testable import LodestarLanguage
import XCTest

final class ModelsPackagingTests: XCTestCase {
    func testTheServiceIsPackagedUnderTheNameTheAppAsksFor() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("packaging/Models-Info.plist")))
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, Models.serviceName)
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "LodestarModels")
        XCTAssertEqual(plist["CFBundlePackageType"] as? String, "XPC!")
        let service = try XCTUnwrap(plist["XPCService"] as? [String: Any])
        XCTAssertEqual(service["ServiceType"] as? String, "Application")
        XCTAssertNil(service["RunLoopType"], "StoicXPC's host parks the main thread in dispatchMain itself")
        XCTAssertNil(service["JoinExistingSession"], "files and the GPU are not per-session resources")

        let makeApp = try String(contentsOf: root.appendingPathComponent("scripts/make-app.sh"), encoding: .utf8)
        XCTAssertTrue(makeApp.contains("Contents/XPCServices/LodestarModels.xpc"))
        XCTAssertTrue(makeApp.contains("cp -R \"$bundle\" \"$MODELS/Contents/Resources/\""),
                      "MLX finds its kernels in the main bundle's Resources, and in a service that is the .xpc")
        for script in ["scripts/make-app.sh", "scripts/release.sh"] {
            let lines = try String(contentsOf: root.appendingPathComponent(script), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            let signsService = lines.firstIndex { $0.contains("--sign") && ($0.contains("\"$MODELS\"") || $0.contains("LodestarModels.xpc\"")) }
            let signsApp = lines.firstIndex { $0.contains("--sign") && $0.hasSuffix("\"$APP\"") }
            let service = try XCTUnwrap(signsService, "\(script) signs the service")
            let app = try XCTUnwrap(signsApp, "\(script) signs the app")
            XCTAssertLessThan(service, app, "\(script): inside out, the service before the app")
            XCTAssertFalse(lines[service].contains("--entitlements"), "\(script): hardened runtime and nothing more")
        }

        let package = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        let dependencies = try Self.targetDependencies(package)
        var linked: Set<String> = [], frontier = ["lodestar"]
        while let next = frontier.popLast() {
            guard linked.insert(next).inserted else { continue }
            let text = try XCTUnwrap(dependencies[next]?.text, "\(next) is a target in Package.swift")
            for mlx in ["MLX", "LodestarMLX", "Tokenizers", "HuggingFace"] {
                XCTAssertFalse(text.contains("\"\(mlx)"), "the app links no \(mlx), and \(next) is in the app")
            }
            frontier += dependencies[next]?.targets ?? []
        }
        XCTAssertTrue(linked.isSuperset(of: SourceTree.app.map(\.lastPathComponent) + ["LodestarEars", "LodestarCore"]), "\(linked.sorted())")
        let ears = try XCTUnwrap(package.range(of: ".target(name: \"LodestarEars\""))
        let earsLine = package[ears.lowerBound...].prefix { $0 != "\n" }
        XCTAssertFalse(earsLine.contains("MLX"), "the ears the app links carry no MLX")
        let files = SourceTree.swiftFiles(in: SourceTree.directories(linked.sorted()))
        XCTAssertGreaterThan(files.count, 340, "the app's sources were found")
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8)
            XCTAssertNil(code.range(of: #"(?m)^import (MLX|Tokenizers|Hub|LodestarMLX)"#, options: .regularExpression),
                         "\(file.deletingLastPathComponent().lastPathComponent)/\(file.lastPathComponent) imports MLX")
        }
    }

    /// Each target's dependency list as written, and the targets of this package it names.
    static func targetDependencies(_ package: String) throws -> [String: (text: String, targets: [String])] {
        var out: [String: (text: String, targets: [String])] = [:]
        let target = try NSRegularExpression(pattern: #"\.(?:target|executableTarget|testTarget)\(name: "(\w+)", dependencies: \[([^\]]*)\]"#)
        let named = try NSRegularExpression(pattern: #"(?<!name: )(?<!package: )"(\w+)""#)
        let whole = NSRange(package.startIndex..., in: package)
        for match in target.matches(in: package, range: whole) {
            guard let name = Range(match.range(at: 1), in: package), let list = Range(match.range(at: 2), in: package) else { continue }
            let text = String(package[list])
            let targets = named.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
                Range($0.range(at: 1), in: text).map { String(text[$0]) }
            }
            out[String(package[name])] = (text, targets)
        }
        return out
    }

    func testTheServicesAreHostedWithTheAppsBuildAndTheModelsIdleExit() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let models = try String(contentsOf: root.appendingPathComponent("Sources/LodestarModels/main.swift"), encoding: .utf8)
        XCTAssertTrue(models.contains("XPCHost(build: Build.id, policy: XPCHostPolicy(idleExit: Models.idleExit))"))
        XCTAssertTrue(models.contains("ModelsService(host: host, engine: MLXModelsEngine())"))
        let reader = try String(contentsOf: root.appendingPathComponent("Sources/LodestarClipboardReader/main.swift"), encoding: .utf8)
        XCTAssertTrue(reader.contains("XPCHost(build: Build.id)"))
        XCTAssertTrue(reader.contains("PasteboardReaderService(host: host)"))
        let app = try String(contentsOf: SourceTree.file("ModelsClient.swift"), encoding: .utf8)
        XCTAssertTrue(app.contains("XPCPeer(service: Models.serviceName, build: Build.id)"))
        let pasteboard = try String(contentsOf: SourceTree.file("PasteboardReader.swift"), encoding: .utf8)
        XCTAssertTrue(pasteboard.contains("XPCPeer(service: PasteboardRead.serviceName, build: Build.id)"))
    }
}
