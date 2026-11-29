import Foundation

/// An export owns one same-directory staging file. Only a closed, completed file
/// is published. The input snapshot and an individual row/record may exceed this buffer.
final class BufferedArtifactWriter {
    private static let capacity = 64 * 1024
    private let handle: FileHandle
    private var buffer = Data()

    private init(_ handle: FileHandle) {
        self.handle = handle
        buffer.reserveCapacity(Self.capacity)
    }

    func write(_ text: String) throws { try write(Data(text.utf8)) }

    func write(_ data: Data) throws {
        try Task.checkCancellation()
        if data.count >= Self.capacity {
            try flush()
            try handle.write(contentsOf: data) // don't copy a large record into the buffer
        } else {
            if buffer.count + data.count > Self.capacity { try flush() }
            buffer.append(data)
        }
    }

    private func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    static func withFile<T>(at url: URL, _ encode: (BufferedArtifactWriter) throws -> T) throws -> T {
        try Task.checkCancellation()
        let template = url.deletingLastPathComponent().appendingPathComponent(".openhealth-XXXXXX")
        var name = Array(template.path.utf8CString)
        let fd = mkstemp(&name) // exclusive creation, mode 0600; write through this descriptor
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let staging = String(cString: name)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(atPath: staging) } }

        let result: T
        do {
            #if os(iOS)
            // Fail closed: set the protection class before the first health byte is written.
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                  ofItemAtPath: staging)
            #endif
            let writer = BufferedArtifactWriter(handle)
            result = try encode(writer)
            try Task.checkCancellation()
            try writer.flush()
        } catch {
            try? handle.close()
            throw error
        }
        try handle.close()
        try Task.checkCancellation()
        // Same filesystem: a failed encode/rename must not remove a previous complete artifact.
        guard rename(staging, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        published = true
        return result
    }
}
