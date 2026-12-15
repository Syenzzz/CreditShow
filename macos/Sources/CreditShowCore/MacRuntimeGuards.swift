import CryptoKit
import Darwin
import Foundation

// MARK: - Single Instance Lock (P0-5)

public final class SingleInstanceLockHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var fileDescriptor: Int32
    public let lockPath: String

    init(fileDescriptor: Int32, lockPath: String) {
        self.fileDescriptor = fileDescriptor
        self.lockPath = lockPath
    }

    public func release() {
        lock.lock()
        let fd = fileDescriptor
        fileDescriptor = -1
        lock.unlock()
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
        }
    }

    deinit {
        release()
    }
}

public enum SingleInstanceLockResult: Sendable {
    case acquired(SingleInstanceLockHandle)
    case alreadyRunning
    case failed(errnoCode: Int32, message: String)
}

public enum SingleInstanceLock {
    public static func acquire(in dataDirectory: URL, fileName: String = ".instance.lock") -> SingleInstanceLockResult {
        do {
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        } catch let error as NSError {
            let code = error.domain == NSPOSIXErrorDomain ? Int32(error.code) : EIO
            return .failed(errnoCode: code, message: "无法创建数据目录 \(dataDirectory.path)：\(error.localizedDescription)")
        }

        let lockPath = dataDirectory.appendingPathComponent(fileName).path
        let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        if fd < 0 {
            let err = errno
            return .failed(errnoCode: err, message: "无法打开单实例锁文件 \(lockPath)：\(String(cString: strerror(err))) (errno=\(err))")
        }

        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            close(fd)
            if err == EWOULDBLOCK || err == EAGAIN {
                return .alreadyRunning
            }
            return .failed(errnoCode: err, message: "单实例锁加锁失败 \(lockPath)：\(String(cString: strerror(err))) (errno=\(err))")
        }

        return .acquired(SingleInstanceLockHandle(fileDescriptor: fd, lockPath: lockPath))
    }
}

// MARK: - App Location Stability Guard (P0-5)

public struct AppLocationVolumeAttributes: Equatable, Sendable {
    public let isReadOnly: Bool
    public let isRemovable: Bool
    public let isEjectable: Bool
    public let isLocal: Bool
    public let isInternal: Bool

    public init(
        isReadOnly: Bool = false,
        isRemovable: Bool = false,
        isEjectable: Bool = false,
        isLocal: Bool = true,
        isInternal: Bool = true
    ) {
        self.isReadOnly = isReadOnly
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.isLocal = isLocal
        self.isInternal = isInternal
    }
}

public enum AppLocationRiskReason: String, Equatable, Sendable {
    case emptyPath
    case notExecutable
    case appTranslocation
    case temporaryDirectory
    case readOnlyVolume
    case removableOrDiskImage
    case trashDirectory
    case nonLocalVolume
}

public struct AppLocationAssessment: Equatable, Sendable {
    public let isStableForRegistration: Bool
    public let resolvedPath: String
    public let reasons: [AppLocationRiskReason]
    public let userMessage: String?

    public init(
        isStableForRegistration: Bool,
        resolvedPath: String,
        reasons: [AppLocationRiskReason],
        userMessage: String?
    ) {
        self.isStableForRegistration = isStableForRegistration
        self.resolvedPath = resolvedPath
        self.reasons = reasons
        self.userMessage = userMessage
    }
}

public enum AppLocationGuard {
    public typealias VolumeInspector = (URL) -> AppLocationVolumeAttributes?

    public static func defaultVolumeInspector(_ url: URL) -> AppLocationVolumeAttributes? {
        let keys: Set<URLResourceKey> = [
            .volumeIsReadOnlyKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsLocalKey,
            .volumeIsInternalKey
        ]
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        guard let values = try? probe.resourceValues(forKeys: keys) else {
            return nil
        }
        return AppLocationVolumeAttributes(
            isReadOnly: values.volumeIsReadOnly ?? false,
            isRemovable: values.volumeIsRemovable ?? false,
            isEjectable: values.volumeIsEjectable ?? false,
            isLocal: values.volumeIsLocal ?? true,
            isInternal: values.volumeIsInternal ?? true
        )
    }

    public static func assess(
        executablePath: String?,
        requireExecutable: Bool = true,
        volumeInspector: VolumeInspector? = nil,
        temporaryDirectory: String = NSTemporaryDirectory()
    ) -> AppLocationAssessment {
        guard let raw = executablePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return AppLocationAssessment(
                isStableForRegistration: false,
                resolvedPath: "",
                reasons: [.emptyPath],
                userMessage: "无法确定当前程序路径，未写入持久化配置。"
            )
        }

        let inputURL = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
        let resolvedURL = inputURL.resolvingSymlinksInPath()
        let path = resolvedURL.path
        let lowerPath = path.lowercased()
        var reasons: [AppLocationRiskReason] = []

        if requireExecutable && !FileManager.default.isExecutableFile(atPath: path) {
            reasons.append(.notExecutable)
        }

        if lowerPath.contains("/apptranslocation/") || inputURL.path.lowercased().contains("/apptranslocation/") {
            reasons.append(.appTranslocation)
        }

        if lowerPath.contains("/.trash/") {
            reasons.append(.trashDirectory)
        }

        let normTemp = URL(fileURLWithPath: temporaryDirectory).standardizedFileURL.resolvingSymlinksInPath().path
        let tempPrefixes = [
            normTemp,
            "/tmp",
            "/private/tmp",
            "/var/folders",
            "/private/var/folders"
        ].map { $0.hasSuffix("/") ? $0 : $0 + "/" }

        if tempPrefixes.contains(where: { path.hasPrefix($0) || inputURL.path.hasPrefix($0) })
            || lowerPath.contains("/library/caches/")
        {
            reasons.append(.temporaryDirectory)
        }

        let inspector = volumeInspector ?? defaultVolumeInspector
        if let vol = inspector(resolvedURL) {
            if vol.isReadOnly {
                reasons.append(.readOnlyVolume)
            }
            if vol.isRemovable || vol.isEjectable {
                reasons.append(.removableOrDiskImage)
            }
            if !vol.isLocal {
                reasons.append(.nonLocalVolume)
            }
        } else if lowerPath.hasPrefix("/volumes/") {
            reasons.append(.removableOrDiskImage)
        }

        let isStable = reasons.isEmpty
        let message: String?
        if isStable {
            message = nil
        } else if reasons.contains(.notExecutable) {
            message = "目标可执行文件不存在或不可执行，未写入持久化配置。"
        } else {
            message = "当前应用运行在临时目录、只读卷或磁盘映像中（\(path)），请先将 CreditShow.app 移至 /Applications 后再启用此项。"
        }

        return AppLocationAssessment(
            isStableForRegistration: isStable,
            resolvedPath: path,
            reasons: reasons,
            userMessage: message
        )
    }
}

// MARK: - Guarded Atomic File Operations (P0-4)

public struct FileStateSnapshot: Equatable, Sendable {
    public let exists: Bool
    public let isSymlink: Bool
    public let device: UInt64
    public let inode: UInt64
    public let size: Int64
    public let contentSha256: String?
    public let posixMode: UInt16?

    public init(
        exists: Bool,
        isSymlink: Bool,
        device: UInt64 = 0,
        inode: UInt64 = 0,
        size: Int64 = 0,
        contentSha256: String? = nil,
        posixMode: UInt16? = nil
    ) {
        self.exists = exists
        self.isSymlink = isSymlink
        self.device = device
        self.inode = inode
        self.size = size
        self.contentSha256 = contentSha256
        self.posixMode = posixMode
    }
}

public enum FileProtectionError: LocalizedError, Equatable {
    case symlinkNotSupported(String)
    case concurrentModification(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .symlinkNotSupported(let path):
            return "配置文件为符号链接（\(path)），为保护原文件已跳过修改。"
        case .concurrentModification(let path):
            return "配置文件在写入前已被其他进程修改（\(path)），已中止覆盖以保护用户配置。"
        case .verificationFailed(let detail):
            return "写入后校验失败：\(detail)"
        }
    }
}

public enum FileProtectionGuard {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func isSymlink(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func captureSnapshot(of url: URL) throws -> FileStateSnapshot {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let err = errno
            if err == ENOENT {
                return FileStateSnapshot(exists: false, isSymlink: false)
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: String(cString: strerror(err))
            ])
        }

        let isLink = (st.st_mode & S_IFMT) == S_IFLNK
        if isLink {
            return FileStateSnapshot(
                exists: true,
                isSymlink: true,
                device: UInt64(st.st_dev),
                inode: UInt64(st.st_ino),
                size: Int64(st.st_size),
                contentSha256: nil,
                posixMode: UInt16(st.st_mode & 0o777)
            )
        }

        let data = try Data(contentsOf: url)
        return FileStateSnapshot(
            exists: true,
            isSymlink: false,
            device: UInt64(st.st_dev),
            inode: UInt64(st.st_ino),
            size: Int64(st.st_size),
            contentSha256: sha256Hex(data),
            posixMode: UInt16(st.st_mode & 0o777)
        )
    }

    public static func saveAtomicallyGuarded(
        _ data: Data,
        to url: URL,
        expectedSnapshot: FileStateSnapshot? = nil,
        defaultMode: UInt16 = 0o600,
        verifyWritten: ((Data) throws -> Void)? = nil
    ) throws {
        if isSymlink(at: url) {
            throw FileProtectionError.symlinkNotSupported(url.path)
        }

        let currentSnapshot = try captureSnapshot(of: url)
        if currentSnapshot.isSymlink {
            throw FileProtectionError.symlinkNotSupported(url.path)
        }

        if let expected = expectedSnapshot, expected != currentSnapshot {
            throw FileProtectionError.concurrentModification(url.path)
        }

        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let targetMode = currentSnapshot.posixMode ?? expectedSnapshot?.posixMode ?? defaultMode
        let tempURL = dir.appendingPathComponent("\(url.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tempURL, options: [])
            _ = chmod(tempURL.path, mode_t(targetMode))

            // Second check right before atomic rename to narrow the TOCTOU window
            if let expected = expectedSnapshot {
                let latestSnapshot = try captureSnapshot(of: url)
                if latestSnapshot.isSymlink {
                    throw FileProtectionError.symlinkNotSupported(url.path)
                }
                if latestSnapshot != expected {
                    throw FileProtectionError.concurrentModification(url.path)
                }
            }

            if Darwin.rename(tempURL.path, url.path) != 0 {
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: String(cString: strerror(code))
                ])
            }

            if let verifyWritten {
                let written = try Data(contentsOf: url)
                do {
                    try verifyWritten(written)
                } catch {
                    throw FileProtectionError.verificationFailed(error.localizedDescription)
                }
            }
        } catch {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
            throw error
        }
    }
}
