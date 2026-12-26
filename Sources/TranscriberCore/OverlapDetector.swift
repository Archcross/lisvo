import AVFoundation
import CoreML
import Foundation

/// Read the powerset probabilities before exclusive speaker postprocessing.
/// Input is Lisvo's normalized 16 kHz mono WAV. Output is one score per 20 ms.
enum OverlapDetector {
    static func detect(audio: URL, modelURL: URL, output: URL) throws {
        let input = try AVAudioFile(forReading: audio)
        guard input.processingFormat.channelCount == 1, input.processingFormat.sampleRate == 16000
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let model = try MLModel(contentsOf: modelURL, configuration: config)
        let count = Int(input.length)
        let frame = 320
        let window = 160000
        let hop = 32000
        var scores = [Float](repeating: 0, count: (count + frame - 1) / frame)
        var weights = scores
        let offsets = Array(stride(from: 0, to: count, by: hop))
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(window))
        else {
            throw CocoaError(.fileReadUnknown)
        }
        for batch in stride(from: 0, to: offsets.count, by: 8) {
            try Task.checkCancellation()
            try autoreleasepool {
                let starts = offsets[batch...].prefix(8)
                let x = try MLMultiArray(
                    shape: [NSNumber(value: starts.count), 1, NSNumber(value: window)], dataType: .float32)
                let dest = x.dataPointer.assumingMemoryBound(to: Float.self)
                for (j, start) in starts.enumerated() {
                    input.framePosition = AVAudioFramePosition(start)
                    try input.read(into: buffer, frameCount: AVAudioFrameCount(min(count - start, window)))
                    guard let data = buffer.floatChannelData else { throw CocoaError(.fileReadUnknown) }
                    let n = Int(buffer.frameLength)
                    (dest + j * window).update(from: data[0], count: n)
                    (dest + j * window + n).update(repeating: 0, count: window - n)
                }
                let features = try MLDictionaryFeatureProvider(dictionary: [
                    "audio": MLFeatureValue(multiArray: x)
                ])
                let prediction = try model.prediction(from: features)
                guard let y = prediction.featureValue(for: "log_probs")?.multiArrayValue,
                    y.dataType == .float32, y.shape.count == 3, y.shape[2].intValue == 7,
                    y.shape[0].intValue == starts.count
                else { throw CocoaError(.fileReadCorruptFile) }
                let frames = y.shape[1].intValue
                let strides = y.strides.map(\.intValue)
                let values = y.dataPointer.assumingMemoryBound(to: Float.self)
                for (j, start) in starts.enumerated() {
                    for t in 0..<min(window / frame, scores.count - start / frame) {
                        let p = t * frames / (window / frame)
                        let row = values + j * strides[0] + p * strides[1]
                        let prob =
                            exp(row[4 * strides[2]]) + exp(row[5 * strides[2]]) + exp(row[6 * strides[2]])
                        let weight = Float(min(50, min(t + 1, window / frame - t)))
                        scores[start / frame + t] += weight * prob
                        weights[start / frame + t] += weight
                    }
                }
            }
        }
        for i in scores.indices { scores[i] /= max(weights[i], 1) }
        try scores.withUnsafeBytes { try Data($0).write(to: output, options: .atomic) }
    }
}
