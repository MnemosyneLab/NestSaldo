import SwiftUI

struct AppSidebar: View {
    @State private var selection: SidebarPage? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    routes(.overview, .accounts, .liquidity, .investments)
                } header: {
                    Text("Nestworth")
                        .font(.headline)
                        .padding(.bottom, 4)
                }

                Section("活动") {
                    routes(.reviews, .transactions)
                }

                Section("洞察") {
                    routes(.assetHistory, .returns, .assetChanges)
                }

                Section("管理") {
                    routes(.directory, .maintenance, .settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 260)
            .accessibilityLabel("导航")
        } detail: {
            let page = selection ?? .overview
            Text("\(page.title)页面待实现")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(page.title)
        }
    }

    private func routes(_ pages: SidebarPage...) -> some View {
        ForEach(pages, id: \.self) { page in
            NavigationLink(value: page) {
                Label(page.title, systemImage: page.symbol)
            }
        }
    }
}

private enum SidebarPage {
    case overview, accounts, liquidity, investments
    case reviews, transactions
    case assetHistory, returns, assetChanges
    case directory, maintenance, settings

    var title: String {
        switch self {
        case .overview: "概览"
        case .accounts: "账户"
        case .liquidity: "可用资金"
        case .investments: "投资资产"
        case .reviews: "待办核查"
        case .transactions: "账务记录"
        case .assetHistory: "资产回溯"
        case .returns: "收益分析"
        case .assetChanges: "资产变动"
        case .directory: "名录"
        case .maintenance: "数据维护"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house"
        case .accounts: "wallet.bifold"
        case .liquidity: "banknote"
        case .investments: "chart.pie"
        case .reviews: "checklist"
        case .transactions: "list.bullet.rectangle"
        case .assetHistory: "calendar"
        case .returns: "chart.xyaxis.line"
        case .assetChanges: "arrow.left.arrow.right"
        case .directory: "person.2"
        case .maintenance: "arrow.clockwise"
        case .settings: "gearshape"
        }
    }
}
