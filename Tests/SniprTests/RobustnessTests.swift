import Darwin
import Foundation
import os
import Testing
@testable import SniprCore

@Suite("Robustness")
struct RobustnessTests {

    @Test("SingleInstanceLock enforces exclusive ownership with 0600 permissions and blocks concurrent instance")
    func singleInstanceLockBlocksConcurrentInstance() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "SniprLockTest-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempDir) }

        let primary = SingleInstanceLock(lockDirectoryURL: tempDir)
        let contender = SingleInstanceLock(lockDirectoryURL: tempDir)

        #expect(primary.tryAcquire(retryTimeout: 0.1))
        #expect(primary.isLocked)

        // Lock file must be owner-only 0600.
        let lockPath = tempDir.appendingPathComponent("instance.lock").path
        var st = stat()
        #expect(Darwin.lstat(lockPath, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // While primary holds the kernel lock, contender must fail cleanly after retry timeout.
        #expect(!contender.tryAcquire(retryTimeout: 0.08, pollInterval: 0.015))
        #expect(!contender.isLocked)

        primary.release()
        #expect(!primary.isLocked)

        // Once primary releases, contender acquires immediately.
        #expect(contender.tryAcquire(retryTimeout: 0.1))
        contender.release()
    }

    @Test("SingleInstanceLock recovers cleanly during Quit & Reopen race when predecessor exits mid-retry")
    func singleInstanceLockRecoversDuringQuitAndReopenRace() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "SniprQuitReopen-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempDir) }

        let dyingPredecessor = SingleInstanceLock(lockDirectoryURL: tempDir)
        #expect(dyingPredecessor.tryAcquire(retryTimeout: 0.1))

        // Simulate predecessor exiting 80ms after the relaunched instance starts.
        Task.detached {
            try? await Task.sleep(for: .milliseconds(80))
            dyingPredecessor.release()
        }

        let relaunched = SingleInstanceLock(lockDirectoryURL: tempDir)
        let acquired = await Task.detached {
            relaunched.tryAcquire(retryTimeout: 0.6, pollInterval: 0.02)
        }.value

        #expect(acquired)
        #expect(relaunched.isLocked)
        relaunched.release()
    }

    @Test("SingleInstanceLock refuses symlink lock targets via O_NOFOLLOW")
    func singleInstanceLockRefusesSymlinkTarget() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "SniprLockSymlink-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let targetFile = tempDir.appendingPathComponent("victim.txt")
        try Data("intact".utf8).write(to: targetFile)
        let symlinkLock = tempDir.appendingPathComponent("instance.lock")
        try fm.createSymbolicLink(at: symlinkLock, withDestinationURL: targetFile)

        let lock = SingleInstanceLock(lockDirectoryURL: tempDir)
        #expect(!lock.tryAcquire(retryTimeout: 0.05))
        #expect(!lock.isLocked)
        #expect(try Data(contentsOf: targetFile) == Data("intact".utf8))
    }

    @Test("Transient capture retry recovers on second attempt and fails fast on permissionDenied")
    func transientCaptureRetryBehavior() async throws {
        // 1. Transient `.captureFailed` retries once and succeeds.
        let transientAttempts = OSAllocatedUnfairLock(initialState: 0)
        let recovered: String = try await ScreenCaptureKitService.withTransientCaptureRetry(
            delay: .milliseconds(10)
        ) {
            let count = transientAttempts.withLock { c -> Int in
                c += 1
                return c
            }
            if count == 1 {
                throw ScreenCaptureError.captureFailed("transient wake glitch")
            }
            return "captured-ok"
        }
        #expect(recovered == "captured-ok")
        #expect(transientAttempts.withLock { $0 } == 2)

        // 2. `.permissionDenied` must NEVER retry (fail-fast).
        let deniedAttempts = OSAllocatedUnfairLock(initialState: 0)
        do {
            let _: String = try await ScreenCaptureKitService.withTransientCaptureRetry(
                delay: .milliseconds(10)
            ) {
                deniedAttempts.withLock { $0 += 1 }
                throw ScreenCaptureError.permissionDenied
            }
            Issue.record("Expected ScreenCaptureError.permissionDenied")
        } catch ScreenCaptureError.permissionDenied {
            #expect(deniedAttempts.withLock { $0 } == 1)
        }

        // 3. Persistent `.captureFailed` stops after 2 attempts total.
        let persistentAttempts = OSAllocatedUnfairLock(initialState: 0)
        do {
            let _: String = try await ScreenCaptureKitService.withTransientCaptureRetry(
                delay: .milliseconds(10)
            ) {
                persistentAttempts.withLock { $0 += 1 }
                throw ScreenCaptureError.captureFailed("still failing")
            }
            Issue.record("Expected ScreenCaptureError.captureFailed")
        } catch ScreenCaptureError.captureFailed {
            #expect(persistentAttempts.withLock { $0 } == 2)
        }
    }
}
