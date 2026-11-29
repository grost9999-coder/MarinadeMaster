import Foundation

/// 單行辨識結果：一個原料與其用量。
struct ParsedIngredientLine: Equatable {
    var group: String
    var name: String
    var amount: Double
    /// 已正規化的單位："g"、"kg"、"ml"、"tsp"、"tbsp"。
    /// 只有 g／kg 可換算成重量比例；其他單位不會被自動換算。
    var unit: String
    var sourceLine: String
}

struct ParsedRecipeText: Equatable {
    var ingredients: [ParsedIngredientLine] = []
    /// 從文字中找到的雞肉基準重量（kg）。找不到時為 nil，不猜測。
    var baseKg: Double? = nil
    /// 無法解析成「原料＋用量」的行，保留原文供使用者參考。
    var unparsedLines: [String] = []
}

/// OCR 辨識到的一段文字與其位置（Vision 座標：原點在左下、值為 0～1）。
struct TextPiece {
    var text: String
    var minX: Double
    var midY: Double
    var height: Double
}

/// 把圖片辨識出的純文字解析成醃製配方原料與比例。
/// 只依賴 Foundation，方便在 CI 以 swiftc 單獨編譯與測試。
enum RecipeTextParser {
    static let defaultGroup = "醃料"

    private static let groupKeywords = ["調味料", "濕料", "乾料", "粉料", "粉漿", "醃料", "裹粉", "醬料", "麵糊", "醃汁"]
    private static let chickenKeywords = ["雞", "翅", "腿", "肉", "胸", "基準"]
    private static let notChickenWords = ["雞粉", "雞精", "雞湯", "雞汁", "雞油", "雞蛋", "雞骨"]

    private static let amountRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9.])(\d+(?:,\d{3})*(?:\.\d+)?|\.\d+)\s*(kg|公斤|ml|毫升|cc|公克|公升|大匙|小匙|湯匙|茶匙|tbsp|tsp|g|克|l)(?![A-Za-z])"#,
        options: [.caseInsensitive])

    private static let leadingMarkerRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:\d{1,2}[.、)](?=\D)|[①-⑳]|[-•・*▪●○·]+)\s*"#)

    private static let separators: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: ":,.…·-_=~→>|/\\、*•・▪●○")
        return set
    }()

    private struct Amount {
        var range: Range<String.Index>
        var value: Double
        var unit: String
    }

    // MARK: - 公開 API

    static func parse(_ text: String) -> ParsedRecipeText {
        var result = ParsedRecipeText()
        var group = defaultGroup
        var pendingName: String? = nil

        func flushPending() {
            if let p = pendingName { result.unparsedLines.append(p) }
            pendingName = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            var line = normalize(rawLine)
            line = stripLeadingMarker(line)
            if line.isEmpty { continue }

            if isTotalLine(line) {
                flushPending()
                result.unparsedLines.append(line)
                continue
            }

            let amounts = extractAmounts(in: line)

            if amounts.isEmpty {
                if let header = groupHeader(line) {
                    flushPending()
                    group = header
                    continue
                }
                flushPending()
                let name = cleanName(line)
                if !name.isEmpty && name.count <= 30 {
                    pendingName = name
                } else if !line.isEmpty {
                    result.unparsedLines.append(line)
                }
                continue
            }

            if result.baseKg == nil, let base = baseKgCandidate(line: line, first: amounts[0]) {
                flushPending()
                result.baseKg = base
                continue
            }

            let first = amounts[0]
            let prefix = String(line[line.startIndex..<first.range.lowerBound])
            let amountFirst = cleanName(prefix).isEmpty

            var entries: [(name: String, amount: Amount)] = []
            if amountFirst {
                for (i, a) in amounts.enumerated() {
                    let end = i + 1 < amounts.count ? amounts[i + 1].range.lowerBound : line.endIndex
                    entries.append((cleanName(String(line[a.range.upperBound..<end])), a))
                }
            } else {
                var cursor = line.startIndex
                for a in amounts {
                    entries.append((cleanName(String(line[cursor..<a.range.lowerBound])), a))
                    cursor = a.range.upperBound
                }
            }

            var usedPending = false
            for entry in entries {
                var name = entry.name
                if name.isEmpty {
                    if entries.count == 1, let p = pendingName {
                        name = p
                        usedPending = true
                    } else {
                        result.unparsedLines.append(line)
                        continue
                    }
                }
                let (unit, multiplier) = normalizeUnit(entry.amount.unit)
                result.ingredients.append(ParsedIngredientLine(
                    group: group, name: name, amount: entry.amount.value * multiplier,
                    unit: unit, sourceLine: line))
            }
            if usedPending { pendingName = nil } else { flushPending() }
        }
        flushPending()
        return result
    }

    /// 把 OCR 的多段文字依垂直位置合併成「同一列」，同列由左到右以空白連接。
    static func mergeRows(_ pieces: [TextPiece]) -> String {
        let sorted = pieces.sorted { $0.midY > $1.midY }
        var rows: [[TextPiece]] = []
        for piece in sorted {
            if let last = rows.last {
                let meanY = last.map { $0.midY }.reduce(0, +) / Double(last.count)
                let height = max(last.map { $0.height }.max() ?? 0, piece.height)
                if abs(piece.midY - meanY) <= height * 0.6 {
                    rows[rows.count - 1].append(piece)
                    continue
                }
            }
            rows.append([piece])
        }
        return rows
            .map { $0.sorted { $0.minX < $1.minX }.map { $0.text }.joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// 只有 g／kg 可換算成克；其他單位回傳 nil（不猜測密度或容量換算）。
    static func grams(amount: Double, unit: String) -> Double? {
        if unit == "g" { return amount }
        if unit == "kg" { return amount * 1000 }
        return nil
    }

    /// 占雞肉重量的百分比。例如 340g 對 8.5kg → 4.0。
    static func percentOfChicken(amount: Double, unit: String, baseKg: Double) -> Double? {
        guard baseKg > 0, let g = grams(amount: amount, unit: unit) else { return nil }
        return g / (baseKg * 1000) * 100
    }

    /// 每公斤雞肉所需克數。
    static func gramsPerKgChicken(amount: Double, unit: String, baseKg: Double) -> Double? {
        guard baseKg > 0, let g = grams(amount: amount, unit: unit) else { return nil }
        return g / baseKg
    }

    // MARK: - 內部

    static func normalize(_ s: String) -> String {
        var scalars = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.value == 0x3000 {
                scalars.append(" ")
            } else if u.value >= 0xFF01 && u.value <= 0xFF5E, let mapped = Unicode.Scalar(u.value - 0xFEE0) {
                scalars.append(mapped)
            } else {
                scalars.append(u)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripLeadingMarker(_ line: String) -> String {
        let range = NSRange(line.startIndex..., in: line)
        guard let m = leadingMarkerRegex.firstMatch(in: line, range: range),
              let r = Range(m.range, in: line) else { return line }
        return String(line[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isTotalLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return ["合計", "總計", "總重", "共計", "小計", "total"].contains { lower.contains($0) }
    }

    private static func extractAmounts(in line: String) -> [Amount] {
        let range = NSRange(line.startIndex..., in: line)
        return amountRegex.matches(in: line, range: range).compactMap { m in
            guard let whole = Range(m.range, in: line),
                  let numRange = Range(m.range(at: 1), in: line),
                  let unitRange = Range(m.range(at: 2), in: line),
                  let value = Double(line[numRange].replacingOccurrences(of: ",", with: "")) else { return nil }
            return Amount(range: whole, value: value, unit: String(line[unitRange]).lowercased())
        }
    }

    private static func normalizeUnit(_ raw: String) -> (String, Double) {
        switch raw {
        case "kg", "公斤": return ("kg", 1)
        case "g", "克", "公克": return ("g", 1)
        case "ml", "毫升", "cc": return ("ml", 1)
        case "l", "公升": return ("ml", 1000)
        case "tsp", "小匙", "茶匙": return ("tsp", 1)
        case "tbsp", "大匙", "湯匙": return ("tbsp", 1)
        default: return (raw, 1)
        }
    }

    private static func cleanName(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"[.…·]{2,}"#, with: " ", options: .regularExpression)
        t = t.trimmingCharacters(in: separators)
        return t
    }

    private static func groupHeader(_ line: String) -> String? {
        let found = groupKeywords.filter { line.contains($0) }
        let filtered = found.filter { k in !found.contains { $0 != k && $0.contains(k) } }
        if !filtered.isEmpty && line.count <= 16 {
            let ordered = filtered.sorted {
                (line.range(of: $0)?.lowerBound ?? line.endIndex) < (line.range(of: $1)?.lowerBound ?? line.endIndex)
            }
            return ordered.joined(separator: "／")
        }
        let isPackLabel = line.range(of: #"^[A-Za-z一二三四五六七八九十]\s*包"#, options: .regularExpression) != nil
        if line.count <= 12 && (isPackLabel || line.hasSuffix(":")) {
            let stripped = line.trimmingCharacters(in: CharacterSet(charactersIn: ":()[]【】 "))
            return stripped.isEmpty ? nil : stripped
        }
        return nil
    }

    private static func baseKgCandidate(line: String, first: Amount) -> Double? {
        guard chickenKeywords.contains(where: { line.contains($0) }),
              !notChickenWords.contains(where: { line.contains($0) }) else { return nil }
        let (unit, multiplier) = normalizeUnit(first.unit)
        let value = first.value * multiplier
        if unit == "kg" { return value }
        if unit == "g" && value >= 1000 { return value / 1000 }
        return nil
    }
}
