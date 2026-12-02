import CoreGraphics
import Darwin
import Foundation
import LineLensCore
import LineLensVision

@main
enum OCRWorkerMain {
    static func main() {
        do {
            while try autoreleasepool(invoking: handleRequest) {}
        } catch {
            // EOF and other transport errors end this private session.
        }
    }

    private static func handleRequest() throws -> Bool {
        guard let header = try OCRWorkerWire.read(from: STDIN_FILENO) else { return false }
        let request = try JSONDecoder().decode(OCRWorkerRequest.self, from: header)
        guard let byteCount = request.byteCount,
              let bytes = try OCRWorkerWire.read(from: STDIN_FILENO, limit: OCRWorkerWire.maxPacketSize, expectedSize: byteCount)
        else { return false }

        let response: OCRWorkerResponse
        do {
            guard let provider = CGDataProvider(data: bytes as CFData),
                  let image = CGImage(width: request.width, height: request.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: request.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                try OCRWorkerWire.write(JSONEncoder().encode(OCRWorkerResponse.failed), to: STDOUT_FILENO)
                return true
            }
            let (lines, mode) = try VisionOCR.recognize(image, request: request)
            response = .recognized(lines, mode)
        } catch is VisionOCR.UnsupportedLanguage {
            response = .unsupportedLanguage
        } catch {
            response = .failed
        }
        try OCRWorkerWire.write(JSONEncoder().encode(response), to: STDOUT_FILENO)
        return true
    }
}
