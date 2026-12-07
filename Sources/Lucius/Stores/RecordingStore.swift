import Foundation
import LuciusCore

extension ScanStore {
    var displayedRecording: SystemRecording? {
        recordings.first { $0.id == selectedRecordingID } ?? recordings.first
    }

    func startRecording() {
        guard !isBusy else { return }
        section = .recording
        activityStartedAt = Date()
        isRecording = true
        isCancelling = false
        recordingSamples = []
        task = Task { [weak self] in
            let report = await SystemRecording.record { [weak self] sample in
                await self?.receiveRecordingSample(sample)
            }
            guard let self else { return }
            if !report.samples.isEmpty {
                selectedRecordingID = report.id
                recordings.insert(report, at: 0)
                recordings = Array(recordings.prefix(10))
                saveReports(recordings, to: recordingURL)
            }
            isRecording = false
            isCancelling = false
            task = nil
        }
    }

    private func receiveRecordingSample(_ sample: SystemRecordingSample) {
        recordingSamples.append(sample)
    }
}
