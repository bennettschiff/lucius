import Darwin
import Foundation
import CryptoKit
import Security

public enum StorageWorkload {
    static let readTitle = "Selected file read"
    static let roundTripTitle = "Temporary file round trip"
    static let readLimit = 64 * 1_048_576
    static let writeSize = 32 * 1_048_576
    private static let chunk = 1_048_576

    public static func read(_ url: URL) throws -> DiagnosticFinding {
        try Task.checkCancellation()
        guard let attributes = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey]),
              attributes.volumeIsLocal == true, attributes.isUbiquitousItem != true else {
            return unavailable(readTitle, "Select a regular file on a local volume.")
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return unavailable(readTitle, "macOS could not open the selected file.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            return unavailable(readTitle, "The target must be a nonempty regular file.")
        }
        let uncached = fcntl(fd, F_NOCACHE, 1) == 0
        let target = Int(min(Int64(readLimit), info.st_size))
        let timer = ContinuousClock()
        let start = timer.now
        let measurement = try transfer(fd: fd, target: target, writing: false, deadline: start.advanced(by: .seconds(8)))
        guard measurement == target else {
            return unavailable(readTitle, "Read \(byteLabel(Int64(measurement))) of \(byteLabel(Int64(target))) before the file changed, a read failed, or the time limit was reached.")
        }
        return .init(.storage, readTitle, .observed, "\(transferRate(measurement, start.duration(to: timer.now))) MiB/s",
                     "Read \(target.formatted()) bytes from the beginning of \(url.lastPathComponent). \(cacheNote(uncached)) This samples file reads and does not check the full drive or establish a performance target.")
    }

    public static func roundTrip(in directory: URL) throws -> DiagnosticFinding {
        try Task.checkCancellation()
        guard let values = try? directory.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey, .isDirectoryKey, .volumeAvailableCapacityKey]),
              values.volumeIsLocal == true, values.volumeIsReadOnly == false, values.isDirectory == true,
              let available = values.volumeAvailableCapacity, available >= writeSize * 2 else {
            return unavailable(roundTripTitle, "A writable local folder with at least 64 MiB of reported free space is required.")
        }
        var template = Array(directory.appendingPathComponent(".lucius-io-XXXXXX").path.utf8CString)
        let fd = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { return unavailable(roundTripTitle, "Could not create a private test file in the selected folder.") }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Remove the directory entry before writing so cancellation cannot leave a benchmark file behind.
        guard template.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else {
            return unavailable(roundTripTitle, "Could not unlink the empty temporary file. No test data was written.")
        }

        var payload = Data(count: writeSize)
        let random = payload.withUnsafeMutableBytes { buffer in SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!) }
        guard random == errSecSuccess else { return unavailable(roundTripTitle, "Could not create test data.") }
        let expected = SHA256.hash(data: payload)
        let uncached = fcntl(fd, F_NOCACHE, 1) == 0
        let timer = ContinuousClock()
        let began = timer.now
        let deadline = began.advanced(by: .seconds(12))
        let written = try payload.withUnsafeMutableBytes {
            try transfer(fd: fd, target: writeSize, writing: true, deadline: deadline, buffer: $0)
        }
        let writeTime = began.duration(to: timer.now)
        guard written == writeSize, lseek(fd, 0, SEEK_SET) == 0 else {
            return unavailable(roundTripTitle, "The write completed \(written.formatted()) bytes before an I/O error or the time limit.")
        }
        try Task.checkCancellation()
        let readStart = timer.now
        let read = try payload.withUnsafeMutableBytes {
            try transfer(fd: fd, target: writeSize, writing: false, deadline: deadline, buffer: $0)
        }
        let readTime = readStart.duration(to: timer.now)
        guard read == writeSize else {
            return unavailable(roundTripTitle, "Only \(read.formatted()) bytes were read back. There is no integrity verdict for an incomplete transfer.")
        }
        let matches = SHA256.hash(data: payload) == expected
        return .init(.storage, roundTripTitle, matches ? .observed : .attention,
                     matches ? "SHA-256 matched" : "SHA-256 mismatch",
                     "Wrote and read back 32 MiB. Write \(transferRate(written, writeTime)) MiB/s. Read \(transferRate(read, readTime)) MiB/s. \(cacheNote(uncached)) Writes were measured as accepted by the filesystem, without a durable-media flush.")
    }

    private static func transfer(fd: Int32, target: Int, writing: Bool, deadline: ContinuousClock.Instant,
                                 buffer supplied: UnsafeMutableRawBufferPointer? = nil) throws -> Int {
        var scratch = supplied == nil ? Data(count: chunk) : Data()
        func run(_ buffer: UnsafeMutableRawBufferPointer, reuse: Bool) throws -> Int {
            let clock = ContinuousClock()
            var moved = 0
            while moved < target && clock.now < deadline {
                try Task.checkCancellation()
                let amount = min(chunk, target - moved)
                let address = buffer.baseAddress!.advanced(by: reuse ? 0 : moved)
                let count = writing ? Darwin.write(fd, address, amount) : Darwin.read(fd, address, amount)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                moved += count
            }
            return moved
        }
        if let supplied { return try run(supplied, reuse: false) }
        return try scratch.withUnsafeMutableBytes { try run($0, reuse: true) }
    }

    private static func transferRate(_ bytes: Int, _ elapsed: Duration) -> String {
        let parts = elapsed.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return (Double(bytes) / 1_048_576 / max(seconds, 0.000_001)).formatted(.number.precision(.fractionLength(1)))
    }

    private static func cacheNote(_ uncached: Bool) -> String {
        uncached ? "macOS accepted the request to bypass file caching. Drive or bridge caching may still affect timings."
            : "File cache bypass was unavailable. Timings may include cached data."
    }

    private static func unavailable(_ title: String, _ reason: String) -> DiagnosticFinding {
        .init(.storage, title, .unavailable, "Workload incomplete", reason)
    }
}
