import Combine
import Foundation
import OpenScepterCore

protocol PreviewCapture: AnyObject {
    func startLevelPreview(_ device: AudioInputDevice, level: @escaping (Float) -> Void) throws
    func stop(flushRemaining: Bool)
}

extension AudioCaptureService: PreviewCapture {}

/// A separate capture lifetime keeps preview samples and timeouts out of dictation.
@MainActor
final class MicrophoneLevelPreviewer: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var level: Float = 0
    @Published private(set) var errorMessage: String?
    private var timeout: Task<Void, Never>?
    private var generation = 0
    private let capture: PreviewCapture
    private let duration: Duration

    init(capture: PreviewCapture = AudioCaptureService(), duration: Duration = .seconds(15)) {
        self.capture = capture
        self.duration = duration
        (capture as? AudioCaptureService)?.onStartFailure = { [weak self] error in
            self?.stop()
            self?.errorMessage = error.localizedDescription
        }
    }

    func start(device: AudioInputDevice) {
        stop()
        let token = generation
        do {
            // Samples arrive on a serial audio queue. Limit main-thread updates to 30 Hz.
            var nextUpdate = DispatchTime.now().uptimeNanoseconds
            try capture.startLevelPreview(device) { [weak self] rms in
                let now = DispatchTime.now().uptimeNanoseconds
                guard now >= nextUpdate else { return }
                nextUpdate = now + 33_333_333
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.isRunning else { return }
                    self.level = min(1, max(0, rms, self.level * 0.72))
                }
            }
            isRunning = true
            timeout = Task { [weak self, duration] in
                do { try await Task.sleep(for: duration) } catch { return }
                guard self?.generation == token else { return }
                self?.stop()
            }
        } catch {
            capture.stop(flushRemaining: false)
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        if errorMessage != nil { errorMessage = nil }
        guard isRunning else { return }
        generation += 1
        timeout?.cancel()
        timeout = nil
        capture.stop(flushRemaining: false)
        level = 0
        isRunning = false
    }
}
