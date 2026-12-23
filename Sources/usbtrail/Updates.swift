import Foundation
import Security

private final class AssetRedirects: NSObject, URLSessionTaskDelegate {
    let allowed: Bool

    init(allowed: Bool) { self.allowed = allowed }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let accepted = allowed && request.url.map(Updates.assetRedirect) == true
        completionHandler(accepted ? request : nil)
    }
}

enum Updates {
    static func assetRedirect(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "release-assets.githubusercontent.com"
            && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    private static func fetch(_ path: String, limit: Int, timeout: TimeInterval = 10) async throws -> Data {
        let asset = path.hasPrefix(Release.repository + "/releases/download/")
        guard asset || path.hasPrefix(Release.api + "/"), let url = URL(string: path) else {
            throw Failure("Unexpected release URL")
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = timeout
        config.httpAdditionalHeaders = ["User-Agent": "usbtrail", "Accept-Encoding": "identity"]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url, delegate: AssetRedirects(allowed: asset))
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= limit else {
                throw Failure("Invalid or oversized GitHub response")
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Failure("Oversized GitHub response") }
                data.append(byte)
            }
            return data
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure("Cannot reach the usbtrail release on GitHub. Try again later")
        }
    }

    static func latest(timeout: TimeInterval = 10) async throws -> Release {
        let data = try await fetch(Release.api + "/releases/latest", limit: 512 * 1024, timeout: timeout)
        return try Release.parse(data)
    }

    // The cache can produce a hint only. An explicit check or update always uses fresh metadata.
    static func notice(cache: URL) async {
        let tag: String
        if let date = try? cache.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           (0..<86400).contains(-date.timeIntervalSinceNow),
           let data = try? smallFile(cache), let cached = String(data: data, encoding: .utf8),
           (try? Release.version(cached)) != nil {
            tag = cached
        } else {
            guard let release = try? await latest(timeout: 2) else { return }
            tag = release.tagName
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? Data(tag.utf8).write(to: cache, options: .atomic)
        }
        if let message = notification(for: tag) { fputs(message + "\n", stderr) }
    }

    static func notification(for tag: String) -> String? {
        guard (try? Release.newer(tag)) == true else { return nil }
        return "usbtrail \(tag) available (installed \(Release.installed)). Run usbtrail update"
    }

    static func install(_ release: Release) async throws {
        guard try Release.newer(release.tagName), let path = Bundle.main.executableURL else {
            throw Failure("A newer release and an installed copy are required")
        }
        let target = path.resolvingSymlinksInPath()
        let original = try identity(target)
        let ref = Release.api + "/git/ref/tags/" + release.tagName
        try release.verifyTag(await fetch(ref, limit: 8192))
        let sums = try release.asset("SHA256SUMS")
        try release.verifyChecksums(await fetch(sums.browserDownloadUrl, limit: sums.size))
        let binary = try release.asset("usbtrail")
        let data = try await fetch(binary.browserDownloadUrl, limit: binary.size, timeout: 60)
        try binary.verify(data)
        try replace(target, original: original, data: data)
    }

    static func identity(_ url: URL) throws -> stat {
        var file = stat()
        var parent = stat()
        guard getuid() != 0, getuid() == geteuid(),
              lstat(url.path, &file) == 0, file.st_mode & S_IFMT == S_IFREG,
              file.st_uid == getuid(), file.st_nlink == 1, file.st_mode & 0o6022 == 0,
              lstat(url.deletingLastPathComponent().path, &parent) == 0,
              parent.st_uid == getuid(), parent.st_mode & 0o022 == 0 else {
            throw Failure("Update a user-owned copy in a private directory such as ~/.local/bin, without sudo")
        }
        return file
    }

    static func replace(_ target: URL, original: stat, data: Data) throws {
        let staged = target.deletingLastPathComponent().appendingPathComponent(".usbtrail-\(UUID().uuidString)")
        do {
            try data.write(to: staged, options: .withoutOverwriting)
        } catch {
            throw Failure("Cannot stage the update beside the executable")
        }
        defer { try? FileManager.default.removeItem(at: staged) }
        guard chmod(staged.path, original.st_mode & 0o755) == 0, (try? Data(contentsOf: staged)) == data,
              signedExecutable(staged) else {
            throw Failure("The staged usbtrail executable failed validation")
        }
        let current = try identity(target)
        guard current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              rename(staged.path, target.path) == 0 else {
            throw Failure("Cannot replace the installed executable safely")
        }
    }

    private static func signedExecutable(_ url: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let identifier = "identifier \"io.github.sbabicz-labs.usbtrail\"" as CFString
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(identifier, [], &requirement) == errSecSuccess, let requirement else {
            return false
        }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
