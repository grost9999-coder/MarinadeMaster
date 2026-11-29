import SwiftUI
import SwiftData
import PhotosUI
import AVFoundation
import UIKit

/// 從照片辨識醃製紀錄：選圖／拍照 → 文字辨識 → 可編輯預覽（含成分比例）→ 另存為新配方。
/// 辨識結果一律先讓使用者確認，不會直接寫入配方。
struct RecipeImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var pickerItem: PhotosPickerItem?
    @State private var cameraImage: UIImage?
    @State private var showCamera = false
    @State private var cameraMessage = ""
    @State private var showCameraUnavailable = false
    @State private var cameraNeedsSettings = false

    @State private var isRecognizing = false
    @State private var errorMessage = ""
    @State private var didRecognize = false

    @State private var name = ""
    @State private var version = RecipeImportView.defaultVersion()
    @State private var baseKg = ""
    @State private var note = ""
    @State private var ingredients: [RecipeIngredient] = []
    @State private var unparsed: [String] = []
    @State private var rawText = ""

    private static func defaultVersion() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "圖片匯入 " + formatter.string(from: Date())
    }

    private static let baseUnits = ["g", "kg", "ml"]

    var body: some View {
        NavigationStack {
            Form {
                pickSection
                if didRecognize {
                    basicSection
                    ingredientSection
                    if !unparsed.isEmpty { unparsedSection }
                    Section {
                        DisclosureGroup("辨識出的原文") {
                            Text(rawText).font(.footnote).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("從圖片匯入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") { save() }.disabled(!canSave)
                }
            }
            .sheet(isPresented: $showCamera) { CameraPicker(image: $cameraImage) }
            .alert("此裝置沒有可用相機", isPresented: $showCameraUnavailable) {
                Button("確定", role: .cancel) {}
            } message: {
                Text(cameraMessage)
            }
            .alert("相機權限未開啟", isPresented: $cameraNeedsSettings) {
                Button("前往設定") {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(url)
                }
                Button("改用相簿", role: .cancel) {}
            } message: {
                Text(cameraMessage)
            }
            .onChange(of: cameraImage) { _, image in
                guard let image else { return }
                cameraImage = nil
                recognize(image)
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              let image = UIImage(data: data) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        pickerItem = nil
                        recognize(image)
                    } catch {
                        pickerItem = nil
                        errorMessage = "讀取相簿照片失敗：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    // MARK: - 區塊

    private var pickSection: some View {
        Section {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label("從相簿選擇醃製紀錄圖片", systemImage: "photo")
            }
            Button { requestCameraAccess() } label: {
                Label("拍攝醃製紀錄", systemImage: "camera")
            }
            if isRecognizing {
                HStack { ProgressView(); Text("辨識中…").foregroundStyle(.secondary) }
            }
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("圖片來源")
        } footer: {
            Text("每行一個原料與用量，例如「紅麴豆腐乳 340g」。請一併拍到雞肉重量（例如「8.5kg 翅腿」）才能算出比例。辨識在手機上完成，不會上傳圖片。")
        }
    }

    private var basicSection: some View {
        Section {
            TextField("配方名稱", text: $name)
            TextField("版本", text: $version)
            TextField("基準雞肉重量（kg）", text: $baseKg).keyboardType(.decimalPad)
            TextField("備註", text: $note, axis: .vertical)
        } header: {
            Text("配方基本資料")
        } footer: {
            if (Double(baseKg) ?? 0) <= 0 {
                Text("圖片中沒有找到雞肉重量，請手動輸入，才能計算比例。").foregroundStyle(.orange)
            } else {
                Text("比例＝原料克數 ÷ 基準雞肉克數。")
            }
        }
    }

    private var ingredientSection: some View {
        Section {
            ForEach($ingredients) { $item in
                VStack(alignment: .leading, spacing: 6) {
                    TextField("群組（例如：濕料）", text: $item.group)
                    TextField("原料名稱", text: $item.name)
                    HStack {
                        TextField("用量", value: $item.amount, format: .number)
                            .keyboardType(.decimalPad)
                        Picker("單位", selection: $item.unit) {
                            ForEach(unitOptions(for: item.unit), id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    if item.unit != "g" && item.unit != "kg" {
                        Text("單位「\(item.unit)」無法直接算成重量比例。程式不會自動換算，請確認實際用量後改成 g 或 kg。")
                            .font(.caption).foregroundStyle(.orange)
                    } else if let text = ratioText(for: item) {
                        Text(text).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { ingredients.remove(atOffsets: $0) }
            Button { ingredients.append(.init(group: "醃料", name: "", amount: 0, unit: "g")) } label: {
                Label("新增原料", systemImage: "plus.circle")
            }
        } header: {
            Text("辨識出的原料與比例（請逐項核對）")
        }
    }

    private var unparsedSection: some View {
        Section {
            ForEach(Array(unparsed.enumerated()), id: \.offset) { _, line in
                Text(line).font(.footnote)
            }
        } header: {
            Text("未能解析的行")
        } footer: {
            Text("這些行不會成為原料，儲存時會附在備註中供對照。")
        }
    }

    // MARK: - 邏輯

    private func unitOptions(for current: String) -> [String] {
        Self.baseUnits.contains(current) ? Self.baseUnits : Self.baseUnits + [current]
    }

    private var totalGrams: Double {
        ingredients.compactMap { RecipeTextParser.grams(amount: $0.amount, unit: $0.unit) }.reduce(0, +)
    }

    private func ratioText(for item: RecipeIngredient) -> String? {
        guard let base = Double(baseKg), base > 0, item.amount > 0,
              let percent = RecipeTextParser.percentOfChicken(amount: item.amount, unit: item.unit, baseKg: base),
              let perKg = RecipeTextParser.gramsPerKgChicken(amount: item.amount, unit: item.unit, baseKg: base)
        else { return nil }
        var text = "占雞肉 \(percent.formatted(.number.precision(.fractionLength(2))))%・每 kg 雞肉 \(perKg.formatted(.number.precision(.fractionLength(1)))) g"
        if totalGrams > 0, let g = RecipeTextParser.grams(amount: item.amount, unit: item.unit) {
            text += "・占料總重 \((g / totalGrams * 100).formatted(.number.precision(.fractionLength(1))))%"
        }
        return text
    }

    private var canSave: Bool {
        guard didRecognize,
              !name.trimmingCharacters(in: .whitespaces).isEmpty,
              !version.trimmingCharacters(in: .whitespaces).isEmpty,
              let base = Double(baseKg), base > 0,
              !ingredients.isEmpty else { return false }
        return ingredients.allSatisfy {
            !$0.group.trimmingCharacters(in: .whitespaces).isEmpty
                && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty
                && $0.amount > 0
                && ($0.unit == "g" || $0.unit == "kg")
        }
    }

    private func recognize(_ image: UIImage) {
        isRecognizing = true
        errorMessage = ""
        Task { @MainActor in
            do {
                let text = try await RecipeOCR.recognizeText(in: image)
                apply(text)
            } catch {
                errorMessage = error.localizedDescription
            }
            isRecognizing = false
        }
    }

    private func apply(_ text: String) {
        let parsed = RecipeTextParser.parse(text)
        rawText = text
        unparsed = parsed.unparsedLines
        ingredients = parsed.ingredients.map {
            RecipeIngredient(group: $0.group, name: $0.name, amount: $0.amount, unit: $0.unit)
        }
        if let base = parsed.baseKg {
            baseKg = base.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(base)) : String(base)
        }
        didRecognize = true
        if ingredients.isEmpty {
            errorMessage = "沒有辨識到「原料＋用量（g／kg／ml）」的行。請確認照片清晰，或手動新增原料。"
        }
    }

    private func save() {
        guard canSave, let base = Double(baseKg) else { return }
        var noteLines: [String] = []
        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { noteLines.append(note) }
        noteLines.append("由圖片辨識匯入，以原始紀錄為準。")
        if !unparsed.isEmpty { noteLines.append("未能解析的行：" + unparsed.joined(separator: "｜")) }
        context.insert(RecipeRecord(name: name, version: version, baseKg: base,
                                    note: noteLines.joined(separator: "\n"), ingredients: ingredients))
        dismiss()
    }

    private func requestCameraAccess() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            cameraMessage = "此裝置沒有可用相機，可改用相簿選擇圖片。"
            showCameraUnavailable = true
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            showCamera = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted {
                        showCamera = true
                    } else {
                        cameraMessage = "請在 iPhone「設定 > MarinadeMaster > 相機」允許相機權限，或改用相簿選擇。"
                        cameraNeedsSettings = true
                    }
                }
            }
        case .denied, .restricted:
            cameraMessage = "相機權限目前未允許。可前往設定開啟，或改用相簿選擇圖片。"
            cameraNeedsSettings = true
        @unknown default:
            cameraMessage = "無法確認相機權限，可改用相簿選擇圖片。"
            showCameraUnavailable = true
        }
    }
}
