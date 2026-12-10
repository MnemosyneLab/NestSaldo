# NestSaldo 的 SwiftUI、C ABI 与 Go 架构评审

下文保留修复前的评审结果与复现基线。`fix/c-abi-architecture-review` 实现了以下修复。

- 只读与管理会话首次打开时统一估值配置，SQLite 保留每个 FX 供应商的候选报价。合成账本的两种句柄均返回 CNY 115，并标记 1 条过期报价。只读句柄重开后读取更新的配置。
- C 公共头进入 cgo 的构建依赖。暖缓存回归检查只改头文件中的 ABI 版本，重新编译后检查 C 客户端可以打开会话。Swift 概览检查已加入 macOS CI。
- 会话关闭和账本恢复等已接纳的 MCP 请求退出后再关闭 SQLite。行情取消只等待目标任务，后台任务结束时会通知页面刷新已经写入的报价或快照。设置页通过一次查询读取最近 20 条 MCP 回执摘要。
- 建账请求拒绝陌生字段，常规账本操作区分等待建账、需要重开与已关闭。投资表按十进制排序，已经取消的报价查询可在排队阶段退出。分组搜索仍使用 Swift 的本地化匹配，C 接口接受最多 1 MiB 的选择请求，已用 1,700 个账户验证分组与精确合计。
- 行情轮询走轻量进度，展开明细或读取终态时获取完整记录。在各明细数组 4,096 项的 Go 基准中，每次取数由约 1.51 MB 降至 24 B。启动与重开显示具体的占用或关闭错误，解码日志记录端点、状态和结构字段路径。

修复后的 Go 快速测试、定向竞态检查、C ABI、暖缓存构建、各相关 Swift 桥接用例和 88 项原生单测均通过。Go 扩展测试中的 `TestHistoricalOverviewDenseEntrySingleAndComparison` 在修复分支与原始 `main` 都返回 20 行，两个子用例均仍期望 22 行。 [扩展测试](../../backend/internal/application/historical_overview_dense_test.go#L14)

评审日期为 2026-12-10。验证所用提交 `b08842d42779` 与交付时的 `main`（`9e0571c79664`）具有相同的 Git 文件树。验证环境为 Apple Silicon、macOS 27.2.1、Xcode 27.2、Go 1.27.4。所有账本实验均使用隔离的合成数据。

**建议保留现有架构。** SwiftUI 负责交互，Go 统一处理金额、估值和事务，C ABI 让两者可以在同一进程内交换带长度的字节缓冲区。应先让两种公开句柄按相同规则估值，并让公共头文件的变化可靠地触发 Go 静态库重编。前者已经影响合成账本上的净资产和行情质量，后者已在实际构建脚本上复现。另一个应优先验证的风险是关闭账本时，已经进入 Go 的外部 MCP 读取能否安全退出。

## 当前边界和所有权

```mermaid
flowchart LR
    UI["SwiftUI 页面"] --> Client["Swift 类型化客户端"]
    Client --> Queue["ManagementConnection 串行队列"]
    Queue --> ABI["C ABI · 句柄、字节、状态码"]
    ABI --> Session["Go 会话注册表与每会话锁"]
    Session --> API["desktopapi / application"]
    MCP["已启用的本机 MCP 服务"] --> API
    API --> DB["SQLite"]
```

- **句柄和缓冲区。** C 侧拿到的是整数句柄。输入指针只在同步调用期间借用，Go 检查长度和 UTF-8 后转为字符串。输出用 `C.CBytes` 分配，Swift 复制到 `Data` 后解码，并用 `defer` 归还原缓冲区，错误路径也会释放。同一个缓冲区释放后清零，再次释放安全。保留这个所有权模型。重复释放的保证只适用于原结构体，复制含有同一指针的结构体不会产生第二份所有权。[C 契约](../../bridge/README.md) · [Go 分配与释放](../../backend/cmd/nestsaldo-bridge/main.go#L76) · [Swift 封装](../../macOS/NestSaldo/BridgeClient.swift#L137)
- **并发。** Swift 的串行队列负责把同步调用移出主线程，并安排应用客户端的执行顺序。Go 的每会话锁保护直接 C 调用者与 `close` 并发访问同一会话。注册表只在查找、注册、摘除句柄时加锁，因此保留两层同步都有理由。外部 MCP 也能使用同一个 Go 服务，关闭时需要单独管理它的请求。[Swift 队列](../../macOS/NestSaldo/BridgeClient.swift#L211) · [Go 会话锁与关闭](../../backend/cmd/nestsaldo-bridge/main.go#L178) · [管理会话组装](../../backend/cmd/nestsaldo-bridge/management.go#L91)
- **契约规模。** 12 个公共头文件共声明 91 个函数，与 Go 的 91 个 `//export` 名称逐项一致。类型化的 Swift 客户端隔离了大部分指针操作。日常演进还涉及 JSON 字段、枚举、空响应与错误码，这些变化可以通过二进制链接，却仍会影响应用行为。[公共入口](../../bridge/include/NestSaldoBridge.h#L11) · [状态码与错误解码](../../macOS/NestSaldo/BridgeClient.swift#L137)

## 优先修复

### 1. 同一账本在两种句柄下得到不同的估值

通过真实 C 静态库，先后用 `nestsaldo_open` 和 `nestsaldo_open_management` 打开同一个合成账本，调用同一个 `nestsaldo_overview`。账本有 CNY 120 资产和 USD 1 负债。下表的净资产取自 `displayValuation.netWorth.total`。

| 合成条件 | 只读句柄 | 管理句柄（主窗口使用） |
| --- | --- | --- |
| 对照组，仅有配置的 Frankfurter 汇率 5，报价有效期 12 小时 | 净资产 CNY 115 | 净资产 CNY 115 |
| 保留 Frankfurter 汇率 5，同币对有一条更新的旧来源汇率 9，两条均为 `latest` | 净资产 CNY 111，报告完整 | 净资产为 `null`，已知小计 CNY 120，缺 1 条汇率 |
| 仅有 Frankfurter 汇率 5，最近报价距今 2 小时，有效期设为 1 小时 | 净资产 CNY 115，`staleCount = 0` | 净资产 CNY 115，`staleCount = 1` |

这里有两个独立缺陷，只修其中一个仍会留下错误。

1. **只读会话忽略账本配置。** 打开时验证了偏好文件，却丢弃加载结果，随后创建默认的 Go 服务。权威的 FX 来源和报价有效期保存在 SQLite 中。只读服务实际使用空的来源键和默认 12 小时有效期，空键会放行其他供应商的报价。应提供无写入的配置读取路径，复用现有的 `SetStoredFXProvider` 和 `SetQuoteCacheTTL`。直接复用管理会话的 `Attach` 会初始化配置和重写偏好文件。[只读构造](../../backend/cmd/nestsaldo-bridge/main.go#L130) · [管理会话配置](../../backend/cmd/nestsaldo-bridge/management.go#L76) · [配置存储](../../backend/internal/settings/persistence.go#L64) · [已有只读来源设置接口](../../backend/internal/application/service.go#L93)
2. **SQLite 提前丢弃了当前来源的候选报价。** 快照查询按币对、来源类型和报价类别排除较旧记录，同组比较漏了供应商 `source_key`。上表第二行中，Go 只收到旧来源的 9。管理会话随后按配置过滤掉它，已无机会选到库里仍存在的 Frankfurter 5。这条路径也影响使用管理会话的主窗口。建议在快照查询内保留每个供应商的有效候选，再由 Go 选择当前来源。验收时，两种句柄在第二行都应返回 CNY 115，第三行都应标记 1 条过期报价。[SQLite 候选查询](../../backend/internal/infrastructure/sqlite/portfolio_repository.go#L901) · [分组表达式](../../backend/internal/infrastructure/sqlite/current_quote_candidates.go#L7) · [Go 来源过滤](../../backend/internal/application/valuation.go#L992) · [主窗口读取](../../macOS/NestSaldo/BridgeClient.swift#L98)

### 2. 增量构建会把新 C 头链接到旧 Go 静态库

在该提交的临时源码副本上，用项目的 `build-native-bridge` 构建，再用 C 客户端分别读取头文件常量和库函数返回值。第一次得到 `header=1 archive=1`。只在副本里把公共头版本改为 2，复用同一 Go 缓存和构建脚本，第二次得到 **`header=2 archive=1`**。正式工作区的头文件保持版本 1。

公共头在 cgo 包目录之外，脚本当前传入的 Go 构建参数没有反映其内容变化。即使 Xcode 重新运行脚本，Go 仍能复用旧对象。这会让只更新头文件常量的构建产出自相矛盾的 ABI，版本检查会拒绝打开会话。建议将权威头文件放入 cgo 能跟踪的包目录，或将全部公共头的内容摘要纳入桥接包的编译输入。回归检查应连续构建两次，只在中间更改头文件，并同时检查新头、库报告的版本和打开会话的结果。[cgo 引入位置](../../backend/cmd/nestsaldo-bridge/main.go#L4) · [实际构建命令](../../scripts/build/build-native-bridge#L29) · [Xcode 构建阶段](../../macOS/NestSaldo.xcodeproj/project.pbxproj#L1403)

### 3. 关闭管理会话时，已接纳的外部 MCP 读取可能仍在访问 SQLite

**静态确认等待范围有缺口，尚未观测到运行时崩溃。** 普通 C 读与关闭共用会话锁。外部 MCP 的 HTTP 请求通过另一条路径访问数据库。管理会话关闭时会等待应用写入和行情任务，MCP 关闭监听器、连接并等待写操作锁。已经进入处理函数的读取没有对应的完成屏障。例如，`get_operation` 忽略请求上下文，经配置仓库读取 `db.SQL`，而会话关闭随后会关闭数据库并将该字段置空。慢读取跨过关闭时刻时，可能读失败或并发访问同一字段。[会话关闭顺序](../../backend/cmd/nestsaldo-bridge/management.go#L126) · [MCP 关闭路径](../../backend/internal/mcpserver/service.go#L335) · [回执读取](../../backend/internal/mcpserver/tools.go#L207) · [数据库读取](../../backend/internal/infrastructure/sqlite/configuration.go#L14) · [数据库关闭](../../backend/internal/infrastructure/sqlite/database.go#L219)

建议先阻止接纳新请求，再让在途读取完成或取消并退出，最后关闭账本。等待时应释放处理函数退出所需的锁。验收可用一个受控的合成仓库阻塞已接纳的读取，分别验证正常退出和关闭后重开，确认 SQLite 的关闭发生在读取退出之后，并在 `-race` 下运行。

### 4. Swift 概览桥接回归检查当前无法编译

实际运行 `scripts/tests/test-native-management-client overview`，编译器在 `OverviewBridgeChecks.swift:104` 报告 `NetWorthTrend` 缺少 `weeklyDates` 和 `monthlyDates`，所有概览场景都未执行。Go 的趋势 DTO 仍输出这两个字段，当前 Swift 模型只消费每日点，概览界面也用每日点作图。直接影响是这一整组跨语言回归检查失效。此次结果不能证明概览页面在运行时加载失败。[失败断言](../../macOS/Checks/OverviewBridgeChecks.swift#L100) · [Swift 模型](../../macOS/NestSaldo/OverviewModels.swift#L273) · [Go DTO](../../backend/internal/desktopapi/portfolio/portfolio.go#L192) · [概览图表](../../macOS/NestSaldo/OverviewScreen.swift#L594)

建议在 Go 或 C 契约测试中保留周、月采样标签的断言，让 Swift 检查验证界面实际消费的每日点、覆盖率和日期范围。将修复后的 Swift 概览检查接入 macOS CI。当前 CI 运行 C 客户端和 Xcode 单元测试，没有调用该独立检查脚本。[CI 配置](../../.github/workflows/ci.yml#L124)

## 其他可定位的问题

| 问题与证据 | 影响及建议 |
| --- | --- |
| **取消旧行情任务会等待新任务。** `CancelSyncJob(A)` 对 A 发出取消后，等待服务级 `syncWG`。用受控的 Go 任务验证，已完成的 A 在 B 运行时收到取消请求，直到 B 退出才返回。[Go 取消实现](../../backend/internal/application/marketdata_sync.go#L749) · [UI 使用先前读到的任务 ID](../../macOS/NestSaldo/MaintenanceOperations.swift#L220) | 期间同步 C 调用占用管理队列，其他页面读写需要排队。给每个任务单独的完成信号，全局等待留给会话关闭。 |
| **外部行情修复完成后可能漏刷新页面。** MCP 成功提交后台任务便递增 revision，后台之后才提交批次并发出完成事件。原生会话只把 MCP 操作回调接到 revision。静态核对了这条路径。[任务提交](../../backend/internal/mcpserver/data_health_tools.go#L79) · [成功通知](../../backend/internal/mcpserver/operations.go#L179) · [会话接线](../../backend/cmd/nestsaldo-bridge/management.go#L112) · [Swift 轮询](../../macOS/NestSaldo/ExternalMCPView.swift#L383) | 若页面在最后一次提交前已刷新，后续轮询可能一直看到同一 revision，旧金额会保留至下一次刷新。将实际已提交的数据更新接入失效通知，覆盖部分完成和取消前已提交的批次。 |
| **创建账本静默接受拼错的可选日期字段。** C 客户端传入 `historyStartDat` 和 `2026-01-01`，创建返回成功。只读回查合成账本，实际起点为 `2026-12-10T00:00:00Z`。当前 Swift 客户端发送的字段名正确。[创建请求解码](../../backend/cmd/nestsaldo-bridge/onboarding.go#L355) · [日期默认值](../../backend/internal/application/service.go#L332) · [Swift 请求](../../macOS/NestSaldo/OnboardingScreen.swift#L6) | 对会持久化的创建命令复用现有严格 JSON 解码器，保留 16 KiB 限额和真正省略字段时的默认日期。验收应分别覆盖合法省略、合法指定和陌生字段。[严格解码器](../../backend/cmd/nestsaldo-bridge/accounts.go#L26) |
| **活着的建账句柄被报告为已关闭。** C 实测同一新句柄调用概览得到 `session_closed`，调用账户选项得到 `onboarding_required`。建账成功但尚未重开时，前者仍报 `session_closed`，后者已报 `restart_required`。[概览会话判断](../../backend/cmd/nestsaldo-bridge/main.go#L178) · [管理会话判断](../../backend/cmd/nestsaldo-bridge/management.go#L164) | 调用者可能丢弃仍能完成建账的句柄。统一判断顺序，区分已关闭、等待建账、需要重开，并覆盖每种状态下的读和写。 |
| **投资表头排序会丢失精度。** 点击数量、成本、市值或盈亏列时，Swift 把 Go 的十进制字符串转为 `Double`。独立 Swift 验证中，合法数量 `9007199254740992` 和 `9007199254740993` 变成相同的排序键。[排序键](../../macOS/NestSaldo/InvestmentClient.swift#L69) · [表头绑定](../../macOS/NestSaldo/InvestmentsScreen.swift#L520) · [Go 数值范围](../../backend/internal/domain/decimal.go#L27) | 持仓行可能排序错误，账本金额本身保持精确。用十进制比较器排序，显式定义缺值的顺序。 |
| **分组搜索有可推导的规模上限。** Swift 将所有命中账户的 UUID 发回 Go 计算机构分组。仅 1,681 个标准 UUID 的紧凑 JSON 数组就有 65,560 字节，已超过通用请求上限 65,536 字节。此项按调用路径和字节数核对。[界面取全部 ID](../../macOS/NestSaldo/AccountsScreen.swift#L112) · [Swift 请求](../../macOS/NestSaldo/AccountClient.swift#L189) · [Go 限额](../../backend/cmd/nestsaldo-bridge/accounts.go#L18) | 大账本按机构分组且搜索命中较多时，重试同一条件仍会失败。让后端接受能表达同一搜索语义的条件，或为此端点制定明确的有界请求方案，用超过边界的样本核对分组合计。 |

## 优化顺序

1. **缩小行情轮询的返回值。** 维护页成功轮询间隔为 450 ms，快捷汇率查询为 350 ms，两者都读取完整任务快照。现有 Go 基准中，明细、阻塞项和先决条件各有 4,096 条时，完整 getter 每次分配约 1.51 MB，已有的 `GetSyncJobProgress` 只分配 24 B。这是 Go 取数成本，端到端 UI 延迟仍需单独测量。让常态轮询只取序号、阶段、计数和结果，在展示明细或到达终态时取完整内容。[Swift 轮询](../../macOS/NestSaldo/MaintenanceClient.swift#L283) · [完整快照](../../backend/internal/desktopapi/maintenance/sync.go#L36) · [轻量进度](../../backend/internal/application/marketdata_sync_progress.go#L30) · [基准夹具](../../backend/internal/application/marketdata_sync_progress_perf_test.go#L16)
2. **让过时的纯读请求在入队后仍可取消。** 行情辅助输入随 SwiftUI 表单变化启动查询。旧任务即使已取消，当前普通管理队列仍会让它进入 Go，界面最后才丢弃结果。先让这种已明确为纯读取的调用复用 `withManagementRead`，避免过时工作排在有效操作前面。对于已经进入 Go 的长查询，再按实测决定是否增加可向下传播的取消机制。提交交易和确认恢复需要各自明确的完成结果。[表单任务](../../macOS/NestSaldo/QuoteAmountAssistant.swift#L109) · [调用方](../../macOS/NestSaldo/LedgerClient.swift#L268) · [现有排队取消](../../macOS/NestSaldo/BridgeClient.swift#L226) · [Go 读取语义](../../backend/internal/application/entry_quote.go#L46)
3. **只查询设置页显示的最近 20 条回执。** 外部 MCP 设置在前台每 5 秒刷新。SQLite 路径先取全部回执的键和值，随后按每个键再次读取完整回执，排序后才截取 20 条。随历史增大，每次刷新要执行 1 + N 次查询。给配置仓库增加按创建时间取最近摘要的读取方法，只投影界面使用的字段，并用合成回执验证结果顺序和查询次数。[设置页轮询](../../macOS/NestSaldo/ExternalMCPView.swift#L58) · [枚举回执](../../backend/internal/mcpserver/persistence.go#L54) · [逐条读取](../../backend/internal/mcpserver/operations.go#L88)
4. **把 ABI 错误保留到能采取行动的位置。** `ledger_in_use` 在启动界面被映射成“无法加载概览”，应引导用户关闭占用该账本的实例。Swift 的 `closeHandle` 也丢弃了 C 返回状态，重开时应保留关闭失败的信息。解码失败可记录端点名、状态码和字段路径，便于识别 DTO 漂移，同时避免记录账本、凭据或整段 JSON。[启动错误映射](../../macOS/NestSaldo/BridgeClient.swift#L56) · [关闭返回值](../../macOS/NestSaldo/BridgeClient.swift#L287) · [实例锁](../../backend/cmd/nestsaldo-bridge/management.go#L58)

## 验证范围

| 实际执行 | 结果 |
| --- | --- |
| `go test -mod=readonly -count=1 ./cmd/nestsaldo-bridge`，并以 `-race` 再跑一次 | 两次通过。现有用例覆盖建账、升级、恢复等 Go 流程。MCP 在途读取与关闭的特定时序仍待定向验证。 |
| `scripts/tests/test-native-bridge`，使用新生成的 complete、partial、empty 账本 | 三组通过。只读概览和趋势与参考 Go DTO 相同，读取前后账本和偏好文件哈希一致。C 客户端还检查了错误 ABI 版本、响应复用、重复释放和并发读/关。 |
| `scripts/tests/test-native-management-client preferences`、`overview` | 偏好设置通过，覆盖部分更新和进程重开。概览在编译阶段失败，原因见上文。 |
| 额外定向验证 | 当前来源与旧来源的 FX 对照、非默认有效期、两次增量构建、空账本的启动句柄和历史起点日期均经真实 C 客户端验证。任务取消使用 Go 合成夹具，排序精度使用独立 Swift 数值对照。 |

本次未启动图形应用，未检查真实用户账本。优先验收条件是同一账本的两种句柄返回一致的估值和质量、头文件变更后库版本同步更新，以及关闭流程能等到已接纳的读取退出。
