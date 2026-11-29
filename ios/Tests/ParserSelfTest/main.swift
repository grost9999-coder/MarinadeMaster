import Foundation

// 以 swiftc 與 RecipeTextParser.swift 一起編譯執行：不依賴 XCTest／Xcode 專案。
var failures = 0
var checks = 0

func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL: \(message)")
    }
}

func find(_ r: ParsedRecipeText, _ name: String) -> ParsedIngredientLine? {
    r.ingredients.first { $0.name == name }
}

// 1) 使用者的實際配方格式（A包濕料／B包乾料／C包粉料＋雞肉重量）
let sample = """
A包(濕料)
紅麴豆腐乳340g
純釀造醬油85ml
米酒100ml
冰水170ml
B包(乾料)
全豆纖維豆漿粉 25g
紅麴粉4g
蒜粉 34 g
細砂糖３４g
白胡椒粉17g
C包(粉料)
地瓜粉 425g
玉米粉102g
8.5kg 翅腿
"""
let r1 = RecipeTextParser.parse(sample)
check(r1.baseKg == 8.5, "base weight 8.5kg, got \(String(describing: r1.baseKg))")
check(r1.ingredients.count == 11, "11 ingredients, got \(r1.ingredients.count)")
check(r1.unparsedLines.isEmpty, "no unparsed lines, got \(r1.unparsedLines)")
check(find(r1, "紅麴豆腐乳")?.amount == 340 && find(r1, "紅麴豆腐乳")?.group == "濕料", "tofu 340g in 濕料")
check(find(r1, "米酒")?.unit == "ml" && find(r1, "米酒")?.amount == 100, "米酒 stays 100 ml (no silent conversion)")
check(find(r1, "細砂糖")?.amount == 34, "full-width digits normalized")
check(find(r1, "蒜粉")?.amount == 34 && find(r1, "蒜粉")?.unit == "g", "space between number and unit")
check(find(r1, "地瓜粉")?.group == "粉料", "地瓜粉 in 粉料")
check(find(r1, "白胡椒粉")?.group == "乾料", "白胡椒粉 in 乾料")

// 2) 比例
let pct = RecipeTextParser.percentOfChicken(amount: 340, unit: "g", baseKg: 8.5)
check(pct != nil && abs(pct! - 4.0) < 1e-9, "340g of 8.5kg = 4%")
check(RecipeTextParser.percentOfChicken(amount: 100, unit: "ml", baseKg: 8.5) == nil, "ml has no weight ratio")
check(RecipeTextParser.percentOfChicken(amount: 1, unit: "g", baseKg: 0) == nil, "zero base has no ratio")
let perKg = RecipeTextParser.gramsPerKgChicken(amount: 425, unit: "g", baseKg: 8.5)
check(perKg != nil && abs(perKg! - 50) < 1e-9, "425g / 8.5kg = 50 g per kg")
check(RecipeTextParser.grams(amount: 1.5, unit: "kg") == 1500, "1.5kg = 1500g")

// 3) 名稱與數字在不同行
let r3 = RecipeTextParser.parse("米酒\n100ml\n醬油\n50 g")
check(r3.ingredients.count == 2, "name/amount on separate lines, got \(r3.ingredients.count)")
check(find(r3, "米酒")?.amount == 100 && find(r3, "醬油")?.amount == 50, "separate-line values")

// 4) 數量在前、千分位、公升換算、中文單位、編號
let r4 = RecipeTextParser.parse("1.8g CMC\n1,200 g 地瓜粉\n1.5L 冰水\n1. 紅麴豆腐乳 340 公克\n② 醋 5克")
check(find(r4, "CMC")?.amount == 1.8, "amount-first line")
check(find(r4, "地瓜粉")?.amount == 1200, "thousands separator")
check(find(r4, "冰水")?.amount == 1500 && find(r4, "冰水")?.unit == "ml", "1.5L -> 1500 ml")
check(find(r4, "紅麴豆腐乳")?.amount == 340 && find(r4, "紅麴豆腐乳")?.unit == "g", "numbering + 公克")
check(find(r4, "醋")?.amount == 5, "circled number + 克")

// 5) 不誤判：雞粉不是雞肉重量；合計行不當成原料；無單位數字不猜測
let r5 = RecipeTextParser.parse("雞粉 20g\n合計 1850g\n鹽 5")
check(r5.baseKg == nil, "雞粉 is not chicken weight")
check(find(r5, "雞粉")?.amount == 20, "雞粉 stays an ingredient")
check(r5.ingredients.count == 1, "total line and unit-less line are not ingredients, got \(r5.ingredients.count)")
check(r5.unparsedLines.contains { $0.contains("合計") }, "total line kept as unparsed")

// 6) 單位保留，不自動換算
let r6 = RecipeTextParser.parse("檸檬汁 2大匙\n鹽 1 tsp")
check(find(r6, "檸檬汁")?.unit == "tbsp" && find(r6, "檸檬汁")?.amount == 2, "tbsp kept")
check(find(r6, "鹽")?.unit == "tsp", "tsp kept")

// 7) 同一列合併（OCR 分段）
let pieces = [
    TextPiece(text: "340g", minX: 0.7, midY: 0.80, height: 0.03),
    TextPiece(text: "紅麴豆腐乳", minX: 0.1, midY: 0.805, height: 0.03),
    TextPiece(text: "100ml", minX: 0.7, midY: 0.70, height: 0.03),
    TextPiece(text: "米酒", minX: 0.1, midY: 0.698, height: 0.03),
]
let merged = RecipeTextParser.mergeRows(pieces)
check(merged == "紅麴豆腐乳 340g\n米酒 100ml", "rows merged top-to-bottom, left-to-right: \(merged)")
let r7 = RecipeTextParser.parse(merged)
check(r7.ingredients.count == 2 && find(r7, "米酒")?.amount == 100, "merged rows parse")

// 8) 空輸入
let r8 = RecipeTextParser.parse("")
check(r8.ingredients.isEmpty && r8.baseKg == nil && r8.unparsedLines.isEmpty, "empty input")

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
