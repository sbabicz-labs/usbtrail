import CryptoKit
import XCTest
@testable import usbtrail

final class UpdateTests: XCTestCase {
    private let payload = Data("sample".utf8)
    private let commit = String(repeating: "a", count: 40)
    private let tag = "v12.3.4"

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fixture(_ sums: Data = Data("checksum".utf8),
                         change: (inout Properties, inout [Properties]) -> Void = { _, _ in }) throws -> Release {
        var fields: Properties = [
            "tag_name": tag, "target_commitish": commit, "html_url": "\(Release.repository)/releases/tag/\(tag)",
            "immutable": true, "draft": false, "prerelease": false
        ]
        func asset(_ name: String, _ data: Data) -> Properties {
            ["name": name, "size": data.count, "state": "uploaded", "digest": "sha256:" + hash(data),
             "browser_download_url": "\(Release.repository)/releases/download/\(tag)/\(name)"]
        }
        var assets = [asset("usbtrail", payload), asset("SHA256SUMS", sums)]
        change(&fields, &assets)
        fields["assets"] = assets
        return try Release.parse(JSONSerialization.data(withJSONObject: fields))
    }

    func testUpdateFlagsAreExplicit() throws {
        XCTAssertEqual(try Options(["--version"]).command, .version)
        XCTAssertEqual(try Options(["version", "--json"]).command, .version)
        XCTAssertEqual(try Options(["update", "--check", "--json"]).command, .update(checkOnly: true))
        XCTAssertEqual(try Options(["update"]).command, .update(checkOnly: false))
        for args in [["update", "--port", "2"], ["update", "--seconds", "3"], ["--check"],
                     ["update", "https://example.org"], ["update", "--all"]] {
            XCTAssertThrowsError(try Options(args))
        }
    }

    func testStableNumericVersionsOnly() throws {
        XCTAssertTrue(try Release.newer("v1.10.0", than: "v1.9.9"))
        XCTAssertFalse(try Release.newer("v1.2.3", than: "v1.2.3"))
        XCTAssertFalse(try Release.newer("v1.2.3", than: "v2.0.0"))
        for value in ["", "1.2.3", "v1.2", "v1..2.3", "v2.0.0-beta", "v1.0.02", "v1.0.2\n",
                      "v1.2.3/extra", "v4294967296.0.0"] {
            XCTAssertThrowsError(try Release.newer(value))
        }
    }

    func testOnlyNewerStableVersionsProduceNotifications() {
        let latest = "v4294967295.0.0"
        XCTAssertEqual(Updates.notification(for: latest),
                       "usbtrail \(latest) available (installed \(Release.installed)). Run usbtrail update")
        for value in [Release.installed, "v0.0.0", "v99.0.0-beta", "v9.0.0\nrun command", "latest"] {
            XCTAssertNil(Updates.notification(for: value))
        }
    }

    func testRejectsUntrustedReleases() {
        for key in ["immutable", "draft", "prerelease"] {
            XCTAssertThrowsError(try fixture { fields, _ in fields[key] = key != "immutable" })
        }
        XCTAssertThrowsError(try fixture { fields, _ in fields["target_commitish"] = "main" })
        XCTAssertThrowsError(try fixture { fields, _ in fields["html_url"] = "https://example.org" })
        XCTAssertThrowsError(try fixture { _, assets in assets[0]["browser_download_url"] = "https://example.org" })
        XCTAssertThrowsError(try fixture { _, assets in assets[0]["size"] = Int.max })
        XCTAssertThrowsError(try fixture { _, assets in assets[1]["digest"] = nil })
        XCTAssertThrowsError(try fixture { _, assets in assets.append(assets[0]) })
        XCTAssertThrowsError(try fixture { _, assets in assets.removeLast() })
        XCTAssertThrowsError(try Release.parse(Data("{}".utf8)))
    }

    func testOnlyGitHubAssetRedirects() throws {
        let host = "release-assets.githubusercontent.com"
        XCTAssertTrue(Updates.assetRedirect(try XCTUnwrap(URL(string: "https://\(host)/asset"))))
        for url in ["https://\(host).example.org", "http://\(host)", "https://\(host):80",
                    "https://user@\(host)", "https://example.org"] {
            XCTAssertFalse(Updates.assetRedirect(try XCTUnwrap(URL(string: url))))
        }
    }

    func testTagAndCommitMustMatch() throws {
        let release = try fixture()
        func reference(_ name: String, _ value: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "ref": "refs/tags/" + name, "object": ["type": "commit", "sha": value]
            ])
        }
        try release.verifyTag(reference(tag, commit))
        XCTAssertThrowsError(try release.verifyTag(reference(tag, String(repeating: "b", count: 40))))
        XCTAssertThrowsError(try release.verifyTag(reference("v1.0.0", commit)))
    }

    func testBothSHA256SourcesMustAgree() throws {
        let entry = hash(payload) + "  usbtrail\n"
        let sums = Data(entry.utf8)
        let release = try fixture(sums)
        try release.verifyChecksums(sums)
        let file = try release.asset("usbtrail")
        try file.verify(payload)
        XCTAssertThrowsError(try file.verify(Data("tamper".utf8)))
        XCTAssertThrowsError(try release.verifyChecksums(Data("different".utf8)))
        for invalid in [entry + entry, hash(payload) + "  usbtrail.gif\n", hash(sums) + "  usbtrail\n"] {
            let bad = Data(invalid.utf8)
            XCTAssertThrowsError(try fixture(bad).verifyChecksums(bad))
        }
    }

    func testFailedUpdateKeepsOriginalExecutable() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("usbtrail")
        try payload.write(to: file)
        XCTAssertEqual(chmod(file.path, 0o755), 0)
        let original = try Updates.identity(file)
        XCTAssertThrowsError(try Updates.replace(file, original: original, data: Data("unsigned".utf8)))
        XCTAssertEqual(try Data(contentsOf: file), payload)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), ["usbtrail"])
        let alias = directory.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: file)
        XCTAssertThrowsError(try Updates.identity(alias))
        XCTAssertEqual(chmod(directory.path, 0o777), 0)
        XCTAssertThrowsError(try Updates.identity(file))
    }
}
