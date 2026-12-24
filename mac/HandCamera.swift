import AVFoundation
import Vision

private let jointOrder: [VNHumanHandPoseObservation.JointName] = [
    .wrist, .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
    .indexMCP, .indexPIP, .indexDIP, .indexTip,
    .middleMCP, .middlePIP, .middleDIP, .middleTip,
    .ringMCP, .ringPIP, .ringDIP, .ringTip,
    .littleMCP, .littlePIP, .littleDIP, .littleTip,
]

final class HandDetector {
    private let request: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()

    func hands(using handler: VNImageRequestHandler, aspect: Double) -> [Hand] {
        try? handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let points = try? observation.recognizedPoints(.all) else { return nil }
            let joints = jointOrder.compactMap { points[$0] }
            // Плохо видимую руку лучше пропустить, чем нажать что-то наугад.
            guard joints.count == 21, joints.filter({ $0.confidence > 0.3 }).count >= 19 else { return nil }
            return joints.map { CGPoint(x: (1 - $0.location.x) * aspect, y: 1 - $0.location.y) }
        }
    }
}

final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "hands", qos: .userInteractive)
    var onFrame: (([Hand], Double, Double) -> Void)? // руки, время, пропорции кадра
    private let detector = HandDetector()

    func start() throws {
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw NSError(domain: "camera", code: 1, userInfo: [NSLocalizedDescriptionKey: "Камера не найдена"])
        }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        queue.async { self.session.startRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        let aspect = Double(CVPixelBufferGetWidth(image)) / Double(CVPixelBufferGetHeight(image))
        let hands = detector.hands(using: VNImageRequestHandler(cvPixelBuffer: image), aspect: aspect)
        onFrame?(hands, CMSampleBufferGetPresentationTimeStamp(buffer).seconds, aspect)
    }
}
