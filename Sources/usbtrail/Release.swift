import CryptoKit
import Foundation

struct Release: Decodable {
    static let installed = "v1.1.0"
    static let repository = "https://github.com/sbabicz-labs/usbtrail"
    // The ID stays with the repository even if someone else later acquires the name.
    static let api = "https://api.github.com/repositories/1509111497"

    let tagName: String
    let targetCommitish: String
    private let htmlUrl: String
    private let draft: Bool
    private let prerelease: Bool
    private let immutable: Bool
    private let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: String
        let digest: String?
        let size: Int
        let state: String

        func verify(_ data: Data) throws {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard data.count == size, digest == "sha256:" + hash else {
                throw Failure("Release asset failed SHA-256 or size verification")
            }
        }
    }

    static func version(_ tag: String) throws -> [UInt32] {
        let numbers = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false).compactMap {
            UInt32($0)
        }
        guard numbers.count == 3, tag == "v" + numbers.map(String.init).joined(separator: ".") else {
            throw Failure("Invalid stable release version")
        }
        return numbers
    }

    static func newer(_ tag: String, than current: String = installed) throws -> Bool {
        try version(current).lexicographicallyPrecedes(version(tag))
    }

    static func parse(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Self.self, from: data),
              release.immutable, !release.draft, !release.prerelease,
              release.htmlUrl == "\(repository)/releases/tag/\(release.tagName)",
              release.targetCommitish.utf8.count == 40, isHex(release.targetCommitish) else {
            throw Failure("Expected a stable, immutable usbtrail release pinned to a commit")
        }
        _ = try version(release.tagName)
        _ = try release.asset("usbtrail")
        _ = try release.asset("SHA256SUMS")
        return release
    }

    private static func isHex(_ value: String) -> Bool {
        value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func asset(_ name: String) throws -> Asset {
        let found = assets.filter { $0.name == name }
        let expected = "\(Self.repository)/releases/download/\(tagName)/\(name)"
        let limit = name == "usbtrail" ? 16 * 1024 * 1024 : 64 * 1024
        guard found.count == 1, let file = found.first,
              file.browserDownloadUrl == expected, file.state == "uploaded", (1...limit).contains(file.size),
              let digest = file.digest, digest.hasPrefix("sha256:"), digest.utf8.count == 71,
              Self.isHex(String(digest.dropFirst(7))) else {
            throw Failure("Missing, invalid or ambiguous release asset")
        }
        return file
    }

    func verifyTag(_ data: Data) throws {
        struct Object: Decodable {
            let type: String
            let sha: String
        }
        struct Tag: Decodable {
            let ref: String
            let object: Object
        }
        guard let tag = try? JSONDecoder().decode(Tag.self, from: data),
              tag.ref == "refs/tags/" + tagName, tag.object.type == "commit",
              tag.object.sha == targetCommitish else {
            throw Failure("The Git tag does not match the release commit")
        }
    }

    func verifyChecksums(_ data: Data) throws {
        try asset("SHA256SUMS").verify(data)
        let binary = try asset("usbtrail")
        guard let text = String(data: data, encoding: .utf8), let hash = binary.digest else {
            throw Failure("Invalid SHA256SUMS")
        }
        let entries = text.split(separator: "\n").filter { line in
            let name = line.split(whereSeparator: \.isWhitespace).last
            return name == "usbtrail" || name == "*usbtrail"
        }
        guard entries.count == 1, entries.first == hash.dropFirst(7) + "  usbtrail" else {
            throw Failure("SHA256SUMS does not confirm the usbtrail digest")
        }
    }
}
