import SwiftUI
import SwiftData

struct InventoryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \InventoryItem.name) private var items: [InventoryItem]
    @Query(sort: \InventoryPurchase.createdAt, order: .reverse) private var purchases: [InventoryPurchase]
    @State private var category = "marinade"
    @State private var showingAdd = false
    @State private var showingPurchase = false
    @State private var selectedItem: InventoryItem?

    private var categoryItems: [InventoryItem] { items.filter { $0.stockCategory == category } }
    private var categoryPurchases: [InventoryPurchase] {
        purchases.filter { purchase in
            let purchaseCategory = purchase.category ?? items.first(where: { $0.name == purchase.itemName })?.stockCategory ?? "marinade"
            return purchaseCategory == category
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("庫存分類", selection: $category) {
                        Text("醃料原料").tag("marinade")
                        Text("肉品").tag("meat")
                    }.pickerStyle(.segmented)
                }
                Section(category == "meat" ? "肉品庫存" : "醃料原料庫存") {
                    if categoryItems.isEmpty {
                        ContentUnavailableView(category == "meat" ? "尚無肉品" : "尚無醃料原料", systemImage: "shippingbox", description: Text("先新增品項，再登記進貨。"))
                    }
                    ForEach(categoryItems) { item in
                        HStack {
                            Button { selectedItem = item } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(item.name).font(.headline)
                                        Spacer()
                                        Text(item.onHand, format: .number)
                                        Text(" " + item.unit)
                                    }.foregroundColor(item.onHand > 0 ? .primary : .orange)
                                    HStack(spacing: 3) {
                                        Text("加權平均成本：")
                                        Text(item.averageCost, format: .currency(code: "TWD"))
                                        Text("/" + item.unit)
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                            Button(role: .destructive) {
                                context.delete(item)
                                try? context.save()
                            } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                        }
                    }
                }
                Section(category == "meat" ? "肉品進貨紀錄" : "醃料原料進貨紀錄") {
                    if categoryPurchases.isEmpty { Text("尚無進貨紀錄").foregroundStyle(.secondary) }
                    ForEach(Array(categoryPurchases.prefix(50))) { purchase in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(purchase.itemName).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(purchase.totalCost.formatted(.currency(code: "TWD")))
                            }
                            Text("\(purchase.quantity.formatted()) \(purchase.unit) × \(purchase.unitPrice.formatted(.currency(code: "TWD")))")
                                .font(.caption).foregroundStyle(.secondary)
                            if !purchase.supplier.isEmpty { Text(purchase.supplier).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .navigationTitle("庫存與成本")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingPurchase = true } label: { Label("進貨", systemImage: "cart.badge.plus") }
                        .disabled(categoryItems.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingAdd = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showingAdd) { InventoryItemEditorView(defaultCategory: category) }
            .sheet(isPresented: $showingPurchase) { PurchaseEntryView(items: categoryItems, category: category) }
            .sheet(item: $selectedItem) { item in InventoryItemEditorView(item: item) }
        }
    }
}

struct InventoryItemEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let item: InventoryItem?
    @State private var name: String
    @State private var unit: String
    @State private var category: String
    @State private var quantity: String
    @State private var averageCost: String

    init(item: InventoryItem? = nil, defaultCategory: String = "marinade") {
        self.item = item
        _name = State(initialValue: item?.name ?? "")
        _unit = State(initialValue: item?.unit ?? (defaultCategory == "meat" ? "kg" : "g"))
        _category = State(initialValue: item?.stockCategory ?? defaultCategory)
        _quantity = State(initialValue: item.map { String($0.onHand) } ?? "0")
        _averageCost = State(initialValue: item.map { String($0.averageCost) } ?? "0")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("品項資料") {
                    TextField(category == "meat" ? "肉品名稱（例：翅腿、三節翅、雞腳）" : "醃料原料名稱", text: $name)
                    Picker("分類", selection: $category) {
                        Text("醃料原料").tag("marinade")
                        Text("肉品").tag("meat")
                    }.onChange(of: category) { _, value in if value == "meat" && unit == "g" { unit = "kg" } }
                    Picker("庫存單位", selection: $unit) {
                        Text("g").tag("g")
                        Text("kg").tag("kg")
                        Text("個／包／瓶").tag("個").disabled(category == "meat")
                    }
                    TextField("目前庫存", text: $quantity).keyboardType(.decimalPad)
                    TextField("平均單位成本（元／單位）", text: $averageCost).keyboardType(.decimalPad)
                }
                if item != nil { Text("直接調整庫存會保留平均成本；正式盤點差異紀錄功能仍待補。").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle(item == nil ? "新增庫存品項" : "編輯庫存品項")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("儲存", action: save).disabled(!valid) }
            }
        }
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (Double(quantity).map { $0 >= 0 } ?? false) && (Double(averageCost).map { $0 >= 0 } ?? false)
    }

    private func save() {
        guard valid, let qty = Double(quantity), let cost = Double(averageCost) else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let item {
            item.name = cleanName; item.unit = unit; item.category = category
            item.onHand = qty; item.averageCost = cost; item.updatedAt = .now
        } else {
            context.insert(InventoryItem(name: cleanName, unit: unit, category: category, onHand: qty, averageCost: cost))
        }
        try? context.save()
        dismiss()
    }
}

struct PurchaseEntryView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let items: [InventoryItem]
    let category: String
    @State private var selectedID: UUID?
    @State private var quantity = ""
    @State private var unitPrice = ""
    @State private var supplier = ""
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("\(category == "meat" ? "肉品" : "醃料原料")進貨資料") {
                    Picker("品項", selection: $selectedID) {
                        Text("請選擇").tag(Optional<UUID>.none)
                        ForEach(items) { item in Text("\(item.name)（\(item.unit)）").tag(Optional(item.id)) }
                    }
                    TextField("進貨數量", text: $quantity).keyboardType(.decimalPad)
                    TextField("每單位價格（元）", text: $unitPrice).keyboardType(.decimalPad)
                    TextField("供應商", text: $supplier)
                    TextField("備註", text: $note)
                }
                Text("進貨會增加庫存，並依加權平均法更新單位成本。數量與品項庫存單位一致。").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("新增進貨")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("確認進貨", action: save).disabled(!valid) }
            }
            .onAppear { if selectedID == nil { selectedID = items.first?.id } }
        }
    }

    private var valid: Bool { selectedID != nil && (Double(quantity).map { $0 > 0 } ?? false) && (Double(unitPrice).map { $0 > 0 } ?? false) }

    private func save() {
        guard let id = selectedID, let item = items.first(where: { $0.id == id }),
              let qty = Double(quantity), qty > 0, let price = Double(unitPrice), price > 0 else { return }
        let newQty = item.onHand + qty
        item.averageCost = newQty > 0 ? (item.onHand * item.averageCost + qty * price) / newQty : price
        item.onHand = newQty; item.updatedAt = .now
        context.insert(InventoryPurchase(itemName: item.name, unit: item.unit, category: category, quantity: qty, unitPrice: price, supplier: supplier, note: note))
        do { try context.save(); dismiss() } catch { context.rollback() }
    }
}
