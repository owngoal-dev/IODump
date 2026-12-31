import CommonCrypto
import Darwin
import Foundation
import XPC

/// Decides before the first request is decoded: the audit token's euid (root
/// or mobile), the entitlements, then the executable on disk. The fast path
/// matches a canonical installed client under `installRoot` directly; when that
/// misses for an `.app` client, the fallback accepts a container-hosted copy
/// under `<containerAppsRoot>/<UUID>/<App>.app/<Executable>` only after
/// whole-bundle `lstat` ownership, structure, symlink, and SHA-256 mirror
/// verification against `<installRoot>/Applications/<App>.app`.
/// Require `platform-application` only while the app carries it.
final class PeerAuthenticator: @unchecked Sendable {
    private static let requiredEntitlements = [
        AppProtocol.clientEntitlement,
        "com.apple.private.security.no-sandbox",
        "platform-application",
    ]

    let installRoot: String
    private let clientPaths: [String]
    private let mirrorVerifier: ContainerMirrorVerifier

    init(
        installRoot: String,
        clientPaths: [String] = AppProtocol.clientPaths,
        containerAppsRoot: String = ContainerMirrorVerifier.defaultContainerAppsRoot,
        trustedOwner: uid_t = 0
    ) {
        self.installRoot = installRoot
        self.clientPaths = clientPaths
        self.mirrorVerifier = ContainerMirrorVerifier(
            containerAppsRoot: containerAppsRoot,
            trustedOwner: trustedOwner
        )
    }

    func authenticate(_ connection: xpc_connection_t) -> Bool {
        var token = audit_token_t()
        daemonConnectionAuditToken(connection, &token)
        let euid = token.val.1
        let pid = Int32(bitPattern: token.val.5)
        guard pid > 1, euid == 0 || euid == 501,
              Self.requiredEntitlements.allSatisfy({ hasEntitlement($0, token: &token) }),
              let path = executablePath(pid: pid) else { return false }
        return isAuthorizedClientPath(path)
    }

    func isAuthorizedClientPath(_ clientPath: String) -> Bool {
        mirrorVerifier.isAuthorizedClientPath(
            clientPath,
            installRoot: installRoot,
            clientPaths: clientPaths
        )
    }

    private func hasEntitlement(_ name: String, token: inout audit_token_t) -> Bool {
        guard let value = name.withCString({ daemonCopyEntitlement($0, &token) }) else { return false }
        return xpc_get_type(value) == AppXPC.typeBool && xpc_bool_get_value(value)
    }
}

/// Verifies that a client executable is either a canonical installed client
/// under `installRoot` (fast path) or an exact, owner-verified container mirror
/// of an installed `.app` bundle under `<containerAppsRoot>/<UUID>/<App>.app`.
final class ContainerMirrorVerifier: @unchecked Sendable {
    static let defaultContainerAppsRoot = "/private/var/containers/Bundle/Application"

    private static let maxDirectoryDepth = 64
    private static let maxEntryCount = 50_000
    private static let maxSymlinkHops = 32
    private static let maxCacheEntries = 16
    private static let hashChunkSize = 64 * 1024

    private enum EntryKind: Equatable {
        case directory
        case regularFile
        case symlink(target: String)
    }

    private struct EntryMetadata: Equatable {
        let relativePath: String
        let kind: EntryKind
        let dev: dev_t
        let ino: ino_t
        let mode: mode_t
        let uid: uid_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int

        init(relativePath: String, kind: EntryKind, stat info: stat) {
            self.relativePath = relativePath
            self.kind = kind
            self.dev = info.st_dev
            self.ino = info.st_ino
            self.mode = info.st_mode
            self.uid = info.st_uid
            self.size = info.st_size
            self.mtimeSec = info.st_mtimespec.tv_sec
            self.mtimeNsec = info.st_mtimespec.tv_nsec
            self.ctimeSec = info.st_ctimespec.tv_sec
            self.ctimeNsec = info.st_ctimespec.tv_nsec
        }
    }

    private struct CacheKey: Hashable {
        let installedBundlePath: String
        let containerBundlePath: String
    }

    private struct VerifiedSnapshot: Equatable {
        let installed: [EntryMetadata]
        let container: [EntryMetadata]
    }

    let containerAppsRoot: String
    let trustedOwner: uid_t

    private let lock = NSLock()
    private var cache: [CacheKey: VerifiedSnapshot] = [:]
    private var _cacheHitCount = 0
    private var _hashedFileCount = 0

    var cacheHitCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _cacheHitCount
    }

    var hashedFileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _hashedFileCount
    }

    init(
        containerAppsRoot: String = ContainerMirrorVerifier.defaultContainerAppsRoot,
        trustedOwner: uid_t = 0
    ) {
        self.containerAppsRoot = containerAppsRoot
        self.trustedOwner = trustedOwner
    }

    func isAuthorizedClientPath(
        _ clientPath: String,
        installRoot: String,
        clientPaths: [String]
    ) -> Bool {
        guard Self.isCleanAbsolutePath(clientPath) else { return false }

        var leafStat = stat()
        var parentStat = stat()
        guard lstat(clientPath, &leafStat) == 0,
              leafStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              lstat(Self.parentDirectory(of: clientPath), &parentStat) == 0,
              parentStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              let resolvedClient = canonicalPath(clientPath) else {
            return false
        }

        let normalizedRoot = Self.normalizeInstallRoot(installRoot)

        // Fast path: unchanged for standard rootless and roothide layouts.
        for client in clientPaths {
            if canonicalPath(normalizedRoot + client) == resolvedClient {
                return isRootOwnedExecutable(resolvedClient)
            }
        }

        // Generic container-mirror fallback for installed `.app` clients only.
        guard let resolvedContainerRoot = canonicalPath(containerAppsRoot),
              resolvedContainerRoot != "/" else {
            return false
        }

        for client in clientPaths {
            guard let (bundleName, executableName) = Self.parseInstalledAppClient(client) else {
                continue
            }
            guard let containerBundlePath = Self.matchContainerBundlePath(
                rawClientPath: clientPath,
                resolvedClientPath: resolvedClient,
                resolvedContainerAppsRoot: resolvedContainerRoot,
                bundleName: bundleName,
                executableName: executableName
            ) else {
                continue
            }

            let installedBundleCandidate = "\(normalizedRoot)/Applications/\(bundleName)"
            var installedBundleStat = stat()
            guard lstat(installedBundleCandidate, &installedBundleStat) == 0,
                  installedBundleStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  let installedBundlePath = canonicalPath(installedBundleCandidate) else {
                continue
            }

            let installedExecutablePath = "\(installedBundlePath)/\(executableName)"
            guard canonicalPath(normalizedRoot + client) == installedExecutablePath,
                  isRootOwnedExecutable(installedExecutablePath, followSymlinks: false),
                  isRootOwnedExecutable(resolvedClient, followSymlinks: false) else {
                return false
            }

            if verifyMirror(
                installedBundlePath: installedBundlePath,
                containerBundlePath: containerBundlePath
            ) {
                return true
            }
        }

        return false
    }

    func isRootOwnedExecutable(_ path: String, followSymlinks: Bool = true) -> Bool {
        var metadata = stat()
        let result = followSymlinks ? stat(path, &metadata) : lstat(path, &metadata)
        guard result == 0 else { return false }
        return metadata.st_uid == trustedOwner
            && metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            && metadata.st_mode & mode_t(S_IXUSR) != 0
            && metadata.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    static func isValidUUIDComponent(_ value: Substring) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                let isHex = (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                    || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
                    || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
                guard isHex else { return false }
            }
        }
        return true
    }

    // MARK: - Container Mirror Verification

    private func verifyMirror(
        installedBundlePath: String,
        containerBundlePath: String
    ) -> Bool {
        let key = CacheKey(
            installedBundlePath: installedBundlePath,
            containerBundlePath: containerBundlePath
        )

        let installedRootFD = open(installedBundlePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard installedRootFD >= 0 else {
            invalidateCache(for: key)
            return false
        }
        defer { close(installedRootFD) }

        let containerRootFD = open(containerBundlePath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard containerRootFD >= 0 else {
            invalidateCache(for: key)
            return false
        }
        defer { close(containerRootFD) }

        guard let installedEntries = collectBundleEntries(rootFD: installedRootFD),
              let containerEntries = collectBundleEntries(rootFD: containerRootFD),
              Self.structurallyMatch(installedEntries, containerEntries) else {
            invalidateCache(for: key)
            return false
        }

        let snapshot = VerifiedSnapshot(installed: installedEntries, container: containerEntries)
        if checkCacheHit(for: key, snapshot: snapshot) {
            return true
        }

        invalidateCache(for: key)

        var buffer = [UInt8](repeating: 0, count: Self.hashChunkSize)
        var hashedCount = 0
        for (installedEntry, containerEntry) in zip(installedEntries, containerEntries) {
            guard case .regularFile = installedEntry.kind else { continue }
            guard let installedDigest = sha256Digest(
                rootFD: installedRootFD,
                expected: installedEntry,
                buffer: &buffer
            ),
                let containerDigest = sha256Digest(
                    rootFD: containerRootFD,
                    expected: containerEntry,
                    buffer: &buffer
                ),
                installedDigest == containerDigest else {
                return false
            }
            hashedCount += 1
        }

        storeCache(snapshot, for: key, hashedFiles: hashedCount)
        return true
    }

    private func collectBundleEntries(rootFD: Int32) -> [EntryMetadata]? {
        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0,
              isTrustedEntry(rootStat, expectedType: mode_t(S_IFDIR)) else {
            return nil
        }

        var entries: [EntryMetadata] = [
            EntryMetadata(relativePath: "", kind: .directory, stat: rootStat),
        ]
        guard walkDirectory(dirFD: rootFD, relativePrefix: "", depth: 0, entries: &entries) else {
            return nil
        }

        entries.sort { $0.relativePath.utf8.lexicographicallyPrecedes($1.relativePath.utf8) }
        guard Self.allSymlinksResolveWithinBundle(entries) else {
            return nil
        }
        return entries
    }

    private func walkDirectory(
        dirFD: Int32,
        relativePrefix: String,
        depth: Int,
        entries: inout [EntryMetadata]
    ) -> Bool {
        guard depth <= Self.maxDirectoryDepth else { return false }

        let dupFD = dup(dirFD)
        guard dupFD >= 0 else { return false }
        guard let dir = fdopendir(dupFD) else {
            close(dupFD)
            return false
        }
        defer { closedir(dir) }

        while true {
            errno = 0
            guard let entryPtr = readdir(dir) else {
                return errno == 0
            }

            let name = withUnsafePointer(to: entryPtr.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            guard !name.isEmpty, !name.utf8.contains(UInt8(ascii: "/")),
                  entries.count < Self.maxEntryCount else {
                return false
            }

            var childStat = stat()
            guard fstatat(dirFD, name, &childStat, AT_SYMLINK_NOFOLLOW) == 0,
                  isTrustedOwnershipAndMode(childStat) else {
                return false
            }

            let relativePath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            switch childStat.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR):
                let childFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard childFD >= 0 else { return false }
                defer { close(childFD) }

                var openedStat = stat()
                guard fstat(childFD, &openedStat) == 0,
                      openedStat.st_dev == childStat.st_dev,
                      openedStat.st_ino == childStat.st_ino,
                      isTrustedEntry(openedStat, expectedType: mode_t(S_IFDIR)) else {
                    return false
                }
                entries.append(EntryMetadata(relativePath: relativePath, kind: .directory, stat: openedStat))
                guard walkDirectory(
                    dirFD: childFD,
                    relativePrefix: relativePath,
                    depth: depth + 1,
                    entries: &entries
                ) else {
                    return false
                }

            case mode_t(S_IFREG):
                guard childStat.st_size >= 0 else { return false }
                entries.append(EntryMetadata(relativePath: relativePath, kind: .regularFile, stat: childStat))

            case mode_t(S_IFLNK):
                guard let target = Self.readLinkTarget(dirFD: dirFD, name: name),
                      !target.isEmpty,
                      !target.hasPrefix("/") else {
                    return false
                }
                entries.append(EntryMetadata(relativePath: relativePath, kind: .symlink(target: target), stat: childStat))

            default:
                // Reject FIFOs, sockets, device nodes, whiteouts, and any other special file types.
                return false
            }
        }
    }

    private func sha256Digest(
        rootFD: Int32,
        expected: EntryMetadata,
        buffer: inout [UInt8]
    ) -> [UInt8]? {
        let fd = Self.openRelativeRegularFile(rootFD: rootFD, relativePath: expected.relativePath)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var opened = stat()
        guard fstat(fd, &opened) == 0,
              isTrustedEntry(opened, expectedType: mode_t(S_IFREG)),
              opened.st_dev == expected.dev,
              opened.st_ino == expected.ino,
              opened.st_size == expected.size,
              opened.st_mtimespec.tv_sec == expected.mtimeSec,
              opened.st_mtimespec.tv_nsec == expected.mtimeNsec,
              opened.st_ctimespec.tv_sec == expected.ctimeSec,
              opened.st_ctimespec.tv_nsec == expected.ctimeNsec else {
            return nil
        }

        var context = CC_SHA256_CTX()
        guard CC_SHA256_Init(&context) == 1 else { return nil }

        var totalRead: off_t = 0
        while true {
            let bytesRead = buffer.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                while true {
                    let count = read(fd, base, raw.count)
                    if count < 0 && errno == EINTR { continue }
                    return count
                }
            }
            if bytesRead < 0 { return nil }
            if bytesRead == 0 { break }
            totalRead += off_t(bytesRead)
            guard totalRead <= expected.size else { return nil }
            let updated = buffer.withUnsafeBytes { raw in
                CC_SHA256_Update(&context, raw.baseAddress, CC_LONG(bytesRead))
            }
            guard updated == 1 else { return nil }
        }
        guard totalRead == expected.size else { return nil }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        guard CC_SHA256_Final(&digest, &context) == 1 else { return nil }
        return digest
    }

    private static func openRelativeRegularFile(rootFD: Int32, relativePath: String) -> Int32 {
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return -1 }
        var currentFD = dup(rootFD)
        guard currentFD >= 0 else { return -1 }
        for directory in components.dropLast() {
            let nextFD = openat(currentFD, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(currentFD)
            guard nextFD >= 0 else { return -1 }
            currentFD = nextFD
        }
        let fileFD = openat(currentFD, components.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        close(currentFD)
        return fileFD
    }

    // MARK: - Path & Metadata Validation

    private func isTrustedOwnershipAndMode(_ info: stat) -> Bool {
        info.st_uid == trustedOwner && info.st_mode & mode_t(S_IWGRP | S_IWOTH) == 0
    }

    private func isTrustedEntry(_ info: stat, expectedType: mode_t) -> Bool {
        isTrustedOwnershipAndMode(info) && info.st_mode & mode_t(S_IFMT) == expectedType
    }

    private static func normalizeInstallRoot(_ root: String) -> String {
        if root == "/" { return "" }
        if root.hasSuffix("/") { return String(root.dropLast()) }
        return root
    }

    private static func parentDirectory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        if slash == path.startIndex { return "/" }
        return String(path[..<slash])
    }

    private static func isCleanAbsolutePath(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/"),
              !path.hasSuffix("/"),
              !path.utf8.contains(0) else {
            return false
        }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    private static func parseInstalledAppClient(_ client: String) -> (bundleName: String, executableName: String)? {
        guard isCleanAbsolutePath(client) else { return nil }
        let components = client.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 3,
              components[0] == "Applications",
              components[1].hasSuffix(".app"),
              components[1].count > 4,
              !components[2].isEmpty else {
            return nil
        }
        return (String(components[1]), String(components[2]))
    }

    private static func matchContainerBundlePath(
        rawClientPath: String,
        resolvedClientPath: String,
        resolvedContainerAppsRoot: String,
        bundleName: String,
        executableName: String
    ) -> String? {
        let rawComponents = rawClientPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard rawComponents.count >= 4 else { return nil }

        let rawUUID = rawComponents[rawComponents.count - 3]
        let rawBundle = rawComponents[rawComponents.count - 2]
        let rawExecutable = rawComponents[rawComponents.count - 1]
        guard rawBundle == bundleName[...],
              rawExecutable == executableName[...],
              isValidUUIDComponent(rawUUID) else {
            return nil
        }

        let rawParent = "/" + rawComponents.dropLast(3).joined(separator: "/")
        guard canonicalPath(rawParent) == resolvedContainerAppsRoot else { return nil }

        let rawUUIDPath = "\(rawParent)/\(rawUUID)"
        var uuidStat = stat()
        guard lstat(rawUUIDPath, &uuidStat) == 0,
              uuidStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            return nil
        }

        let rawBundlePath = "\(rawUUIDPath)/\(rawBundle)"
        var bundleStat = stat()
        guard lstat(rawBundlePath, &bundleStat) == 0,
              bundleStat.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else {
            return nil
        }

        let expectedBundle = "\(resolvedContainerAppsRoot)/\(rawUUID)/\(bundleName)"
        let expectedExecutable = "\(expectedBundle)/\(executableName)"
        guard resolvedClientPath == expectedExecutable else { return nil }
        return expectedBundle
    }

    private static func readLinkTarget(dirFD: Int32, name: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) + 1)
        let length = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CChar.self) else { return -1 }
            return readlinkat(dirFD, name, base, raw.count - 1)
        }
        guard length > 0, length < buffer.count - 1 else { return nil }
        let slice = buffer[..<length]
        guard !slice.contains(0) else { return nil }
        return String(bytes: slice, encoding: .utf8)
    }

    private static func allSymlinksResolveWithinBundle(_ entries: [EntryMetadata]) -> Bool {
        var symlinks: [String: String] = [:]
        for entry in entries {
            if case .symlink(let target) = entry.kind {
                symlinks[entry.relativePath] = target
            }
        }
        guard !symlinks.isEmpty else { return true }

        for (relativePath, target) in symlinks {
            guard resolvesWithinBundle(target: target, from: relativePath, symlinks: symlinks) else {
                return false
            }
        }
        return true
    }

    private static func resolvesWithinBundle(
        target: String,
        from relativePath: String,
        symlinks: [String: String]
    ) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.utf8.contains(0) else {
            return false
        }

        var stack = relativePath.split(separator: "/").dropLast().map(String.init)
        var pending = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var hops = 0

        while !pending.isEmpty {
            let segment = pending.removeFirst()
            if segment.isEmpty || segment == "." { continue }
            if segment == ".." {
                guard !stack.isEmpty else { return false }
                stack.removeLast()
                continue
            }

            stack.append(segment)
            let candidate = stack.joined(separator: "/")
            if let chainedTarget = symlinks[candidate] {
                hops += 1
                guard hops <= maxSymlinkHops,
                      !chainedTarget.isEmpty,
                      !chainedTarget.hasPrefix("/"),
                      !chainedTarget.utf8.contains(0) else {
                    return false
                }
                stack.removeLast()
                let expanded = chainedTarget.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
                pending.insert(contentsOf: expanded, at: 0)
            }
        }
        return true
    }

    private static func structurallyMatch(
        _ lhs: [EntryMetadata],
        _ rhs: [EntryMetadata]
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            guard a.relativePath == b.relativePath, a.kind == b.kind else { return false }
            if case .regularFile = a.kind, a.size != b.size { return false }
        }
        return true
    }

    // MARK: - Thread-Safe Cache

    private func checkCacheHit(for key: CacheKey, snapshot: VerifiedSnapshot) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard cache[key] == snapshot else { return false }
        _cacheHitCount += 1
        return true
    }

    private func invalidateCache(for key: CacheKey) {
        lock.lock()
        defer { lock.unlock() }
        cache.removeValue(forKey: key)
    }

    private func storeCache(_ snapshot: VerifiedSnapshot, for key: CacheKey, hashedFiles: Int) {
        lock.lock()
        defer { lock.unlock() }
        if cache.count >= Self.maxCacheEntries, cache[key] == nil {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = snapshot
        _hashedFileCount += hashedFiles
    }
}
