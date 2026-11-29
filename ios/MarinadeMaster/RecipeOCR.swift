import Foundation
import ImageIO
import UIKit
import Vision

/// 使用 iPhone 內建 Vision 做文字辨識（繁體中文＋英文），全程在裝置上執行，不上傳圖片。
enum RecipeOCR {
    enum OCRError: LocalizedError {
        case invalidImage
        case noText
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .invalidImage: return "無法讀取這張圖片。"
            case .noText: return "圖片中沒有辨識到文字，請確認照片清晰、光線充足。"
            case .failed(let message): return "文字辨識失敗：\(message)"
            }
        }
    }

    static func recognizeText(in image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else { throw OCRError.invalidImage }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                // 關閉語言校正，避免把數字或原料名稱「自動修正」成別的字。
                request.usesLanguageCorrection = false
                let wanted = ["zh-Hant", "en-US"]
                if let supported = try? request.supportedRecognitionLanguages() {
                    let usable = wanted.filter { supported.contains($0) }
                    if !usable.isEmpty { request.recognitionLanguages = usable }
                }

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    continuation.resume(throwing: OCRError.failed(error.localizedDescription))
                    return
                }

                let observations = request.results ?? []
                let pieces: [TextPiece] = observations.compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let box = observation.boundingBox
                    return TextPiece(text: candidate.string, minX: Double(box.minX),
                                     midY: Double(box.midY), height: Double(box.height))
                }
                if pieces.isEmpty {
                    continuation.resume(throwing: OCRError.noText)
                } else {
                    continuation.resume(returning: RecipeTextParser.mergeRows(pieces))
                }
            }
        }
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
