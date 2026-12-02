import CoreGraphics
import Darwin
import Foundation
import LineLensCore
import Synchronization

@MainActor
final class OCRWorkerClient {
    private let executable: URL
    private let idleTimeout: Duration
    private var connection: OCRWorkerConnection?
    private var idleTask: Task<Void, Never>?

    nonisolated init(executable: URL = OCRWorkerClient.bundledExecutable, idleTimeout: Duration = .seconds(180)) {
        self.executable = executable
        self.idleTimeout = idleTimeout
    }

    nonisolated private static var bundledExecutable: URL {
        let bundle = Bundle.main
        if bundle.bundleURL.pathExtension == "app" {
            return bundle.bundleURL.appendingPathComponent("Contents/Helpers/LineLensOCRWorker")
        }
        return (bundle.executableURL?.deletingLastPathComponent() ?? bundle.bundleURL)
            .appendingPathComponent("LineLensOCRWorker")
    }

    var processIdentifier: Int32? { connection?.processIdentifier }

    func recognitionStarted() {
        idleTask?.cancel()
        idleTask = nil
    }

    func recognitionStopped() {
        guard processIdentifier != nil, idleTask == nil else { return }
        let deadline = ContinuousClock.now + idleTimeout
        idleTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.shutdown()
        }
    }

    func shutdown() {
        recognitionStarted()
        connection?.stop()
        connection = nil
    }

    func recognize(_ image: CGImage, language: String, mode: OCRMode, preferredLanguages: [String]) async throws -> ([TextLine], OCRMode) {
        try Task.checkCancellation()
        recognitionStarted()
        if processIdentifier == nil {
            do { connection = try OCRWorkerConnection(executable: executable) }
            catch { throw LineLensError.ocrWorkerUnavailable }
        }
        guard let connection else { throw LineLensError.ocrWorkerUnavailable }
        let request = OCRWorkerRequest(width: image.width, height: image.height, language: language,
                                       mode: mode, preferredLanguages: preferredLanguages)
        let response: OCRWorkerResponse
        do { response = try await connection.send(request, image: image) }
        catch is CancellationError { throw CancellationError() }
        catch { throw LineLensError.ocrWorkerUnavailable }
        try Task.checkCancellation()
        switch response {
        case .recognized(let lines, let usedMode): return (lines, usedMode)
        case .unsupportedLanguage: throw LineLensError.unsupportedOCR
        case .failed: throw LineLensError.ocrFailed
        }
    }
}

private final class OCRWorkerConnection: Sendable {
    private let process: Process
    private let socket: FileHandle
    private let queue = DispatchQueue(label: "com.linelens.ocr-worker", qos: .userInitiated)
    private let stopped = Mutex(false)

    init(executable: URL) throws {
        var descriptors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw POSIXError(.EIO) }
        let parent = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        for descriptor in descriptors {
            var enabled: Int32 = 1
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                  setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
            else { throw POSIXError(.EIO) }
        }
        // A hung worker should be replaceable by the next refresh.
        var timeout = timeval(tv_sec: 120, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            guard setsockopt(parent.fileDescriptor, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
            else { throw POSIXError(.EIO) }
        }

        let process = Process()
        process.executableURL = executable
        process.standardInput = child
        process.standardOutput = child
        process.qualityOfService = .userInitiated
        try process.run()
        try? child.close()
        self.socket = parent
        self.process = process
    }

    deinit { stop() }

    var processIdentifier: Int32? {
        !stopped.withLock { $0 } && process.isRunning ? process.processIdentifier : nil
    }

    func stop() {
        let wasStopped = stopped.withLock { value in
            let old = value
            value = true
            return old
        }
        guard !wasStopped else { return }
        _ = Darwin.shutdown(socket.fileDescriptor, SHUT_RDWR)
        if process.isRunning { process.terminate() }
    }

    func send(_ request: OCRWorkerRequest, image: CGImage) async throws -> OCRWorkerResponse {
        let exchange = OCRWorkerExchange()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard exchange.wait(continuation) else { return }
                queue.async { [self] in
                    guard !exchange.isCancelled else { return }
                    autoreleasepool {
                        guard request.byteCount != nil, let pixels = ImagePixels(image) else {
                            exchange.finish(.success(.failed))
                            return
                        }
                        guard !exchange.isCancelled else { return }
                        do {
                            let fd = socket.fileDescriptor
                            try OCRWorkerWire.write(JSONEncoder().encode(request), to: fd)
                            try OCRWorkerWire.write(Data(pixels.bytes), to: fd)
                            guard let reply = try OCRWorkerWire.read(from: fd) else { throw POSIXError(.EPIPE) }
                            exchange.finish(.success(try JSONDecoder().decode(OCRWorkerResponse.self, from: reply)))
                        } catch {
                            stop()
                            exchange.finish(.failure(error))
                        }
                    }
                }
            }
        } onCancel: { exchange.cancel() }
    }
}

/// Cancellation lets the caller release its capture immediately. A reply already in flight is
/// drained in order on the socket so the next request can reuse the same worker.
private final class OCRWorkerExchange: Sendable {
    private typealias Reply = CheckedContinuation<OCRWorkerResponse, any Error>
    private let state = Mutex<(cancelled: Bool, reply: Reply?)>((false, nil))

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func wait(_ continuation: CheckedContinuation<OCRWorkerResponse, any Error>) -> Bool {
        let waiting = state.withLock { value in
            guard !value.cancelled else { return false }
            value.reply = continuation
            return true
        }
        if !waiting { continuation.resume(throwing: CancellationError()) }
        return waiting
    }

    func cancel() {
        let reply = state.withLock { value in
            value.cancelled = true
            defer { value.reply = nil }
            return value.reply
        }
        reply?.resume(throwing: CancellationError())
    }

    func finish(_ result: Result<OCRWorkerResponse, any Error>) {
        let reply = state.withLock { value in
            defer { value.reply = nil }
            return value.reply
        }
        reply?.resume(with: result)
    }
}
