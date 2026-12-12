import CoreGraphics
import Darwin
import Foundation
import LineLensCore
import LineLensVision

@main
enum OCRWorkerMain {
    static func main() async {
        do {
            // The socket pairs replies with requests by order, including cancelled requests.
            while let (request, bytes) = try autoreleasepool(invoking: readRequest) {
                let response = await recognize(request, bytes: bytes)
                try autoreleasepool {
                    try OCRWorkerWire.write(JSONEncoder().encode(response), to: STDOUT_FILENO)
                }
            }
        } catch {
            // EOF and other transport errors end this private session.
        }
    }

    private static func readRequest() throws -> (OCRWorkerRequest, Data)? {
        guard let header = try OCRWorkerWire.read(from: STDIN_FILENO) else { return nil }
        let request = try JSONDecoder().decode(OCRWorkerRequest.self, from: header)
        guard let byteCount = request.byteCount,
              let bytes = try OCRWorkerWire.read(from: STDIN_FILENO, limit: OCRWorkerWire.maxPacketSize, expectedSize: byteCount)
        else { return nil }
        return (request, bytes)
    }

    private static func recognize(_ request: OCRWorkerRequest, bytes: Data) async -> OCRWorkerResponse {
        do {
            guard let provider = CGDataProvider(data: bytes as CFData),
                  let image = CGImage(width: request.width, height: request.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: request.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                return .failed
            }
            let (lines, mode) = try await VisionOCR.recognize(image, request: request)
            return .recognized(lines, mode)
        } catch is VisionOCR.UnsupportedLanguage {
            return .unsupportedLanguage
        } catch {
            return .failed
        }
    }
}
