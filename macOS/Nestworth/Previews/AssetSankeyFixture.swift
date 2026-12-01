import Foundation

enum AssetSankeySample: String, CaseIterable {
    case complete, crowded, mixed

    func fixture(strings: AppLocalization) -> AssetSankeyData {
        // Synthetic source totals at every depth, including fractional units.
        // Fixtures pin their reconciliation independently of the chart layout.
        let stockCoverage: ChartValueState = self == .mixed ? .knownSubtotal : .verified
        let root = AssetFlowNode(id: "total", parentID: nil, level: .total, entityID: "total",
                                 label: strings.catalog(self == .mixed ? "catalog.sankey.positive" : "catalog.sankey.total"),
                                 amount: self == .crowded ? "137500.1375" : "127500.1375", state: stockCoverage)
        var nodes = [root]
        func group(_ key: String, _ label: AppText, _ amount: String, state: ChartValueState = .verified) {
            nodes.append(.init(id: key, parentID: root.id, level: .assetClass,
                               entityID: key, label: strings.text(label), amount: amount, state: state))
        }
        func institution(_ group: String, _ key: String, _ name: String, _ amount: String, state: ChartValueState = .verified) {
            nodes.append(.init(id: group + "/" + key, parentID: group, level: .institution,
                               entityID: key, label: name, amount: amount, state: state))
        }
        func account(_ parent: String, _ key: String, _ name: String, _ amount: String?) {
            nodes.append(.init(id: parent + "/" + key, parentID: parent, level: .account,
                               entityID: key, label: strings.catalog("catalog.sankey." + name), amount: amount,
                               state: amount == nil ? .missing : .verified))
        }

        group("cash", .assetCash, "73500.1375")
        institution("cash", "north", "North Bank", "56500.1375")
        account("cash/north", "1042", "savings", "40500.1375")
        account("cash/north", "2098", "reserve", "16000")
        institution("cash", "harbor", "Harbor Bank", "17000")
        account("cash/harbor", "4820", "savings", "17000")
        group("stock", .assetStock, "54000", state: stockCoverage)
        institution("stock", "meridian", "Meridian", "54000", state: stockCoverage)
        account("stock/meridian", "7613", "brokerage", "32000")
        account("stock/meridian", "9310", "pension", "22000")

        if self == .crowded {
            group("bond", .assetBond, "10000")
            institution("bond", "north", "North Bank", "4000")
            account("bond/north", "2098", "reserve", "1200.125")
            account("bond/north", "5320", "treasury", "799.875")
            account("bond/north", "1156", "income", "2000")
            institution("bond", "bayside", "Bayside Trust", "6000")
            account("bond/bayside", "8403", "reserve", "2250")
            account("bond/bayside", "7320", "treasury", "500")
            account("bond/bayside", "8376", "income", "2125")
            account("bond/bayside", "4208", "pension", "1125")
        } else if self == .mixed {
            // As in the Go composition, only positive amounts fill the bands.
            account("cash/north", "3041", "overdraft", "-230.75")
            account("cash/north", "5016", "unused", "0")
            account("stock/meridian", "8419", "unpriced", nil)
        }
        return AssetSankeyData(nodes: nodes, currency: "CNY")
    }
}
