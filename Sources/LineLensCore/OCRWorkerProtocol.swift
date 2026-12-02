import Darwin
import Foundation

package enum OCRMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case fast, accurate
    package var id: String { rawValue }
    package var title: String { self == .fast ? "빠른 OCR" : "정확한 OCR" }
}

package struct OCRWorkerRequest: Codable, Sendable {
    package let width: Int
    package let height: Int
    package let language: String
    package let mode: OCRMode
    package let preferredLanguages: [String]

    package init(width: Int, height: Int, language: String, mode: OCRMode, preferredLanguages: [String]) {
        self.width = width
        self.height = height
        self.language = language
        self.mode = mode
        self.preferredLanguages = preferredLanguages
    }

    package var byteCount: Int? {
        guard width > 0, height > 0, width <= OCRWorkerWire.maxPacketSize / 4 / height else { return nil }
        return width * height * 4
    }
}

package enum OCRWorkerResponse: Codable, Sendable {
    case recognized([TextLine], OCRMode)
    case unsupportedLanguage
    case failed
}

/// Framed messages over the private socket inherited by the OCR worker.
package enum OCRWorkerWire {
    package static let maxPacketSize = 256 * 1024 * 1024
    package static let maxMessageSize = 4 * 1024 * 1024

    package static func read(from socket: Int32, limit: Int = maxMessageSize, expectedSize: Int? = nil) throws -> Data? {
        guard let header = try readExactly(MemoryLayout<UInt32>.size, from: socket) else { return nil }
        let size = Int(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
        guard size > 0, size <= limit, expectedSize == nil || size == expectedSize else {
            throw POSIXError(.EINVAL)
        }
        guard let data = try readExactly(size, from: socket) else { throw POSIXError(.EPIPE) }
        return data
    }

    package static func write(_ data: Data, to socket: Int32) throws {
        guard !data.isEmpty, data.count <= maxPacketSize else { throw POSIXError(.EINVAL) }
        var size = UInt32(data.count).bigEndian
        try withUnsafeBytes(of: &size) { try writeAll($0, to: socket) }
        try data.withUnsafeBytes { try writeAll($0, to: socket) }
    }

    private static func readExactly(_ count: Int, from socket: Int32) throws -> Data? {
        var data = Data(count: count)
        let didRead = try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
            var offset = 0
            while offset < count {
                let received = Darwin.recv(socket, buffer.baseAddress!.advanced(by: offset), count - offset, 0)
                if received == 0 {
                    if offset == 0 { return false }
                    throw POSIXError(.EPIPE)
                }
                if received < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                offset += received
            }
            return true
        }
        return didRead ? data : nil
    }

    private static func writeAll(_ buffer: UnsafeRawBufferPointer, to socket: Int32) throws {
        var offset = 0
        while offset < buffer.count {
            let written = Darwin.send(socket, buffer.baseAddress!.advanced(by: offset), buffer.count - offset, 0)
            if written <= 0 {
                if written < 0, errno == EINTR { continue }
                throw POSIXError(written == 0 ? .EPIPE : POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            offset += written
        }
    }
}
