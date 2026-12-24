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
        return (request.results ?? []).compactMap { observation -> Hand? in
            guard let points = try? observation.recognizedPoints(.all) else { return nil }
            let joints = jointOrder.compactMap { points[$0] }
            guard joints.count == 21 else { return nil }
            return Hand(points: joints.map { CGPoint(x: (1 - $0.location.x) * aspect, y: 1 - $0.location.y) },
                        sure: joints.map(\.confidence))
        }
    }
}

final class HandCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    let queue = DispatchQueue(label: "hands", qos: .userInteractive)
    var onFrame: (([Hand], @escaping Flow, Double, Double) -> Void)? // руки, сдвиг кожи, время, пропорции кадра
    private var palmFlow = PalmFlow()
    private let detector = HandDetector()

    private var isReady = false
    private var emptyFrames = 0 // подряд без рук

    func start() throws {
        if !isReady { try configure(); isReady = true }
        queue.async { if !self.session.isRunning { self.session.startRunning() } }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func configure() throws {
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw NSError(domain: "camera", code: 1, userInfo: [NSLocalizedDescriptionKey: "Камера не найдена"])
        }
        // «В центре внимания» ведёт кадр за лицом и обрезает края. Нам нужен весь угол и неподвижная камера.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        // Отдельная плоскость яркости: её сравнивает PalmFlow.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        // Почти квадратный кадр 4:3 выше обычного 16:9: у руки больше места сверху и снизу.
        func size(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        let tall = device.formats.filter {
            let s = size($0), ratio = Double(s.width) / Double(s.height)
            return (1.25...1.4).contains(ratio) && s.height >= 720 && s.height <= 1500
        }.max { size($0).height < size($1).height }
        if let tall, (try? device.lockForConfiguration()) != nil {
            device.activeFormat = tall
            // В полутьме камера сама снижает частоту до 15 кадров, и курсор дёргается. Держим 30: темнее, но плавно.
            let frame = CMTime(value: 1, timescale: 30)
            if tall.videoSupportedFrameRateRanges.contains(where: { $0.minFrameDuration <= frame && frame <= $0.maxFrameDuration }) {
                device.activeVideoMinFrameDuration = frame
                device.activeVideoMaxFrameDuration = frame
            }
            device.unlockForConfiguration()
        } else if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // Рук давно нет — смотрим каждый третий кадр: батарея садится медленнее, а рука находится почти так же быстро.
        if emptyFrames > 90, emptyFrames % 3 != 0 { emptyFrames += 1; return }
        guard let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        let aspect = Double(CVPixelBufferGetWidth(image)) / Double(CVPixelBufferGetHeight(image))
        let hands = detector.hands(using: VNImageRequestHandler(cvPixelBuffer: image), aspect: aspect)
        emptyFrames = hands.isEmpty ? emptyFrames + 1 : 0
        palmFlow.load(image)
        // Из отражённых долей кадра в пиксели и обратно.
        let height = Double(CVPixelBufferGetHeight(image)), flow = palmFlow
        onFrame?(hands, { from, radius, guess in
            flow.shift(from: CGPoint(x: (aspect - from.x) * height, y: from.y * height), radius: radius * height,
                       guess: CGVector(dx: -guess.dx * height, dy: guess.dy * height))
                .map { CGVector(dx: -$0.dx / height, dy: $0.dy / height) }
        }, CMSampleBufferGetPresentationTimeStamp(buffer).seconds, aspect)
    }
}
