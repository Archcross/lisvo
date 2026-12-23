import Foundation

/// 一位講者的聲紋：分講者模型把聲音特徵轉成的 256 個數字，已正規化成長度 1。
/// 聲紋能辨認個人，只留在記憶體或加密的 VoiceVault，不寫進逐字稿、記錄檔或終端機。
public struct Voiceprint: Codable, Sendable, Equatable {
    public let vector: [Float]
    /// 這份聲紋取自多少秒的說話。
    public let seconds: Double

    /// 向量平均後正規化；沒有可用的向量時回傳 nil。
    public init?(averaging vectors: [[Float]], seconds: Double) {
        guard let size = vectors.first?.count, size > 0 else { return nil }
        var sum = [Float](repeating: 0, count: size)
        for vector in vectors where vector.count == size {
            // 先各自正規化，音量或信心較大的片段才不會主導結果。
            guard let unit = Self.normalized(vector) else { continue }
            for index in sum.indices { sum[index] += unit[index] }
        }
        guard let average = Self.normalized(sum) else { return nil }
        self.vector = average
        self.seconds = seconds
    }

    /// 相似度（餘弦），1 代表完全相同。
    public func similarity(to other: Voiceprint) -> Double {
        guard vector.count == other.vector.count else { return 0 }
        return Double(zip(vector, other.vector).reduce(Float(0)) { $0 + $1.0 * $1.1 })
    }

    private static func normalized(_ vector: [Float]) -> [Float]? {
        let length = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard length.isFinite, length > 1e-6 else { return nil }
        return vector.map { $0 / length }
    }
}
