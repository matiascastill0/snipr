import Darwin
import Foundation

/// Kernel-atomic POSIX `flock` single-instance guard.
///
/// Unlike `NSRunningApplication` polling alone, `flock(LOCK_EX | LOCK_NB)` is released
/// atomically by the macOS kernel the exact microsecond the owning process terminates
/// (including `SIGTERM`, `SIGKILL`, or System Settings' "Quit & Reopen").
///
/// Pairing `flock` with a short bounded retry window completely eliminates the race
/// where a relaunched instance sees its terminating predecessor and exits prematurely.
public final class SingleInstanceLock: @unchecked Sendable {
    private var fileDescriptor: Int32 = -1
    private let lockPath: String

    public init(lockDirectoryURL: URL? = nil, filename: String = "instance.lock") {
        let baseDir: URL
        if let lockDirectoryURL {
            baseDir = lockDirectoryURL
        } else if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            baseDir = caches.appendingPathComponent("com.matiascastill0.snipr", isDirectory: true)
        } else {
            baseDir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "com.matiascastill0.snipr",
                isDirectory: true
            )
        }
        self.lockPath = baseDir.appendingPathComponent(filename, isDirectory: false).path
    }

    deinit {
        release()
    }

    public var isLocked: Bool {
        fileDescriptor >= 0
    }

    /// Attempts to acquire an exclusive kernel lock, retrying up to `retryTimeout`
    /// while a terminating predecessor finishes exiting.
    /// - Returns: `true` if this process now exclusively owns the lock; `false` if another
    ///   live instance holds it.
    public func tryAcquire(retryTimeout: TimeInterval = 0.6, pollInterval: TimeInterval = 0.025) -> Bool {
        guard fileDescriptor < 0 else { return true }

        let parentPath = (lockPath as NSString).deletingLastPathComponent
        let fm = FileManager.default
        if !fm.fileExists(atPath: parentPath) {
            try? fm.createDirectory(
                atPath: parentPath,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        // Refuse to follow symlinks at either the lock directory or the lock file itself.
        var dirStat = stat()
        guard Darwin.lstat(parentPath, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR
        else {
            return false
        }

        let deadline = Date().addingTimeInterval(max(0, retryTimeout))
        while true {
            // `O_EXLOCK | O_NONBLOCK` acquires a BSD kernel advisory lock atomically inside
            // `open()`, closing any gap between open and lock and releasing on `close()` / exit.
            let fd = Darwin.open(
                lockPath,
                O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK,
                mode_t(0o600)
            )
            if fd >= 0 {
                var fileStat = stat()
                guard Darwin.fstat(fd, &fileStat) == 0,
                      (fileStat.st_mode & S_IFMT) == S_IFREG
                else {
                    Darwin.close(fd)
                    return false
                }
                fileDescriptor = fd
                return true
            }

            if errno != EWOULDBLOCK && errno != EAGAIN {
                return false
            }

            if Date() >= deadline {
                return false
            }
            Thread.sleep(forTimeInterval: max(0.005, pollInterval))
        }
    }

    /// Explicitly releases the kernel lock (also released automatically on `deinit` or process exit).
    public func release() {
        guard fileDescriptor >= 0 else { return }
        Darwin.close(fileDescriptor)
        fileDescriptor = -1
    }
}
