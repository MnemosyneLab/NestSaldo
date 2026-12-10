# NestSaldo 性能审查

2026-12-10 · 审查版本 `de56ecc16cb6` · Apple M3 Pro（arm64），macOS 27.2.1，Go 1.27.4，Apple Swift 6.4.2，项目使用的 SQLite 3.54.1。

**建议先修概览的汇率查询，再修普通记账的历史回放。** 在只有 6 个币对、每对一年日汇率的合成账本上，概览、趋势和待办摘要三次原生接口调用合计 **1.44 秒**。另一个独立实验中，账本已有 2 万笔流水时，给最新一笔收入指定一秒前的生效时间，预览耗时 **552 毫秒**。两条路径分别影响日常查账和记账。

本次沿 SwiftUI 页面、C ABI、Go 应用服务、SQLite 和相关 MCP 工具追踪了以下 10 项问题。P1 表示已在日常交互路径上复现数百毫秒以上的延迟，P2 表示在特定设置、较大账本或特定入口下有可避免的开销。计时均来自本机隔离的合成数据。C 接口计时包含 Go 取数、计算和响应编码，窗口渲染、主线程帧时间与真实用户账本均未采样。Go 的 MB/次按十进制累计分配量统计，峰值内存需另行采样。

## P1 · 优先修复

### 1. 概览的三个读请求反复扫描外汇报价历史

同一管理会话内依次调用 `nestsaldo_overview`、含今天的 `nestsaldo_net_worth_trend("30d")` 和 `nestsaldo_overview_summaries`。从仓库的 `complete` 合成账本复制两份，仅向第二份加入 6 个币对各 365 条日参考汇率。每份预热一轮，再测五轮。合计列是每轮三次调用总耗时的中位数。

| 账本 | 概览 | 30 天趋势 | 待办摘要 | 三次合计 |
| --- | ---: | ---: | ---: | ---: |
| 原始夹具，2 条汇率 | 1.18 ms | 2.12 ms | 1.08 ms | 4.39 ms |
| 新增 2,190 条，共 2,192 条 | 471 ms | 484 ms | 483 ms | **1,442 ms** |

首页先取概览。带今天的趋势会再算当前估值，待办摘要也会读取流动性快照中的组合。三者都进入 `listLatestFXQuotesQuery`，Swift 管理连接串行执行读请求，所以单条查询的代价会累积。趋势与摘要在真实窗口中的排队顺序可变。[页面加载](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/OverviewScreen.swift#L97) · [摘要加载](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/OverviewScreen.swift#L385) · [趋势当前点](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/trend.go#L66) · [流动性快照](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/liquidity_repository.go#L24) · [管理队列](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/BridgeClient.swift#L259)

**根因和对照。** 当前 SQL 对每条候选报价相关查询同一家庭的“更新报价”。执行计划中，内外两次对 `idx_fx_quotes_latest` 的查找都只使用 `household_id`。另建单供应商、6 个币对的夹具，按每组原有排序用 `ROW_NUMBER()` 选取第一行。三个规模都逐字段核对了返回的六条报价。下表是独立的 Go 仓储函数计时。[候选查询](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/portfolio_repository.go#L914) · [分组与平局规则](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/current_quote_candidates.go#L20)

| 每个币对的天数 | 总行数 | 当前查询 | 分组排序原型 |
| ---: | ---: | ---: | ---: |
| 30 | 180 | 4.21 ms | 1.05 ms |
| 90 | 540 | 31.83 ms | 2.54 ms |
| 365 | 2,190 | 490.38 ms | 9.70 ms |

先优化共享查询，三个入口都受益。回归应逐字段、逐顺序核对正反向币对、多供应商、日参考与实时报价、撤回及同一时刻的修订和平局，并复测三次原生调用。

### 2. 普通记账只要生效时间早于当前时钟，就回放整个家庭的流水

普通新记账必须提交生效日期和时间。即使新记录已经排在所有旧流水之后，只要预览时的时钟更晚，`prepareRecordedChange` 仍从起点加载全部活动，应用旧分录，插入新活动，再回放金额。确认也调用这段逻辑。[原生预览入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/history/native_plan.go#L116) · [读取与回放](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_entry.go#L13) · [确认入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/history/native_plan.go#L266) · [确认时重新计算](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/change_service.go#L272)

在同一 CNY 账户中以 1,000 元起步，每笔旧收入为 1 元，全部发生在测试时钟的前一天。通过 `PreviewChangeGuarded` 再预览 1 元收入，预热一次、测五次。两种时间在每个规模都得到相同余额，2 万笔时均为 21,001 元。下表只计预览。[历史插入夹具](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_insertion_test.go#L13)

| 已有流水 | 生效时间等于测试时钟 | 生效时间早 1 秒 |
| ---: | ---: | ---: |
| 100 | 0.82 ms | 2.37 ms |
| 1,000 | 0.82 ms | 15.36 ms |
| 5,000 | 0.90 ms | 80.11 ms |
| 20,000 | 0.83 ms | **552.47 ms** |

建议为确实追加在时间线末尾的操作提供快速路径。在同一受保护状态下确认没有更晚的有效活动或相关余额、持仓观察，保留用户提交的生效时间。实际插入历史中段时继续校验后续状态。用普通追加、同刻多笔、中间补录、绝对余额观察、冲正和预览后并发写入逐项对比预览与最终入账。

### 3. 贵金属换算报价随原始报价时间数增加，选取候选的成本接近平方增长

读取当前组合时，换算后的贵金属报价按原始行情时间 `rawQuotedAt` 分组，同一原始观察可有多次汇率修订。当前 SQL 对每行探测同标的、来源类型和币种下的其他报价，重复解析 `conversion_json` 识别分组。[组合读入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/portfolio_repository.go#L89) · [候选比较](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/portfolio_repository.go#L882) · [JSON 分组键](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/current_quote_candidates.go#L15)

单个黄金标的、每个原始时间一条带换算元数据的供应商实时报价。以下为 SQL 读完结果的中位数（一次预热、五次测量）。分组排序原型返回了相同的全部报价 ID 和顺序。

| 不同原始时间数 | 当前查询 | 分组排序原型 |
| ---: | ---: | ---: |
| 64 | 26.37 ms | 1.13 ms |
| 128 | 100.03 ms | 2.34 ms |
| 256 | 411.79 ms | 4.66 ms |
| 512 | **1,583.69 ms** | 8.37 ms |

建议优先优化换算分组，使每个候选的分组键只需计算一次，保留每个原始观察按现有规则选出的修订。普通收盘报价需要单独回归，同样的原型处理 2,500 条普通收盘时为 9.57 ms，当前实现为 8.06 ms。验收同时覆盖两类报价、撤回和同一时间的修订顺序。[已有撤回恢复用例](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/agent_marketdata_regression_test.go#L12)

## P2 · 页面交互

### 4. 概览趋势在数据表折叠时仍格式化每一天

概览为折线图生成一次 `chartPoints`，为表格行再生成一次，并提前构造资产和负债两列的文本字典。数据表的展开判断在这些工作之后。选择非 ISO 日期格式时，每个日期都会创建并重新配置 `DateFormatter`。[趋势构造](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/OverviewScreen.swift#L559) · [表格行](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/OverviewScreen.swift#L205) · [金额列](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/OverviewScreen.swift#L743) · [展开控件](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/Components/Charts/ChartPanel.swift#L85) · [日期格式化](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/Localization.swift#L131)

用 `swiftc -O` 运行相同的日期格式化函数，英文区域、日/月/年格式，连续 UTC 日，一次预热后取五次中位数。仅日期标签在 **31 天为 10.05 ms，365 天为 120.62 ms，3,650 天为 1,237.31 ms**。ISO 快速路径三组都低于 0.1 ms。建议复用图点，把表格行和金额列推迟到展开或导出时生成，并按区域、日期格式复用解析和显示工具。验收可对折叠状态断言表格专用格式化调用数为零，再核对展开内容、选择和复制结果。[支持一年及全部历史的预设](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/overview_calendar.go#L33)

### 5. 从持仓列表点开标的，又计算整套持仓和隐藏的行情

持仓详情展示的是列表已有的、符合当前账户筛选的行。每次点选标的却会先等待详情接口，该接口列出全部标的，重新读取收益快照，计算持仓，再取最新价和默认一年的报价序列。快照还包含成本事件、历史汇率和股息。连续打开 K 个不同标的并让各次详情加载完成，会在列表读取之外再执行 K 次收益快照读取。[页面取数](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/InvestmentsScreen.swift#L977) · [页面实际使用的持仓](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/InvestmentsScreen.swift#L714) · [详情服务](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/investment/investment.go#L103) · [快照内容](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/gain_snapshot.go#L30)

用两个合成账户、一个标的、一笔持仓及 300 条逐小时报价调用实际 `investment.Service.Detail`。JSON 响应 **51,816 B**，其中 **50,131 B（96.75%）** 属于行情序列，含 13 个绘图点和 300 条原始观察。默认持仓标签不展示行情，Swift 行情模型也只读取绘图点等字段。建议持仓列表入口复用同一筛选和版本的已有行，元信息按 ID 读取。用户打开行情时再取对应字段。从标的目录进入时保留完整持仓和跨账户转入成本语义。验收分别统计点选时的快照次数和响应大小。[Swift 行情模型](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/InvestmentClient.swift#L144) · [行情区域](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/InvestmentsScreen.swift#L832) · [合成夹具](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/investment/investment_test.go#L141)

### 6. 低活跃账户的最近 10 笔流水要在全家流水中逐条查找

非持仓账户详情显示最近 10 笔，向流水接口请求 11 笔以判断是否还有更多，仓储再多取 1 笔。当前计划沿家庭时间线倒序访问活动，对每条活动查询关联分录。当这个账户只出现在较早的几笔时，其余账户的新流水决定了查询耗时。[账户详情入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/AccountsScreen.swift#L947) · [账户过滤](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/activity_repository.go#L283) · [排序与限制](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/activity_repository.go#L328)

在 1 万、5 万、10 万条各带一条分录的流水中，让目标账户仅匹配最早的 10 笔。实际列表 SQL 分别用 **7.35、40.92、89.29 ms**。原型从目标账户的直接分录和关联持仓分录取得活动 ID，合并去重后按主键读取并排序，分别为 **0.065、0.072、0.075 ms**，结果 ID 与顺序一致。这里计量 SQL 选择阶段。建议用低活跃和高活跃账户分别比较计划，覆盖一笔活动多条分录、经持仓关联、同刻排序及跨页游标。

### 7. 返回流水列表恢复位置时，最多顺序重取 33 页

恢复逻辑记住可见活动 ID 和已载入数量，首次重读最多 100 条，再从首页逐页寻找锚点，最多额外读 32 页。若仍未命中，后续页全部丢弃并展示首页。每次真实读页还会加载关联分录、检查是否可重复记账并跨桥传输。[恢复循环](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/LedgerClient.swift#L286) · [列表提交恢复结果](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/LedgerScreen.swift#L754) · [分录读取](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/activity_repository.go#L353) · [重复记账状态](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/history/history.go#L273)

使用实际 Swift 恢复函数、按 ID 返回合成页的读页替身，共 4,000 条，首页 100 条。锚点在第 50、850、3,500 条时，分别发起 **1、9、33 次**读取。最后一种读了 3,300 条，最终仍回到首页。这是调用次数实验。建议保存筛选条件与可见页的排序游标，优先读取锚点附近的一页，支持向两端翻页。用深锚点、锚点已删除及新增更晚流水验证恢复，保留现有去重和排序行为。[现有恢复测试](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldoTests/LedgerPageStateTests.swift#L884)

### 8. 收益年历只展示月汇总，却传输全年的日明细

年视图使用全年区间和默认的日粒度，并让后端构造所有日单元格。网格和数据表都从月汇总取值。Go 目前只接受日粒度。[年视图读取](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/ReturnAnalysisCalendar.swift#L282) · [年视图展示](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/macOS/NestSaldo/ReturnAnalysisCalendar.swift#L149) · [粒度校验](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_return_projections.go#L215) · [日单元格映射](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/desktopapi/analysis/return_native.go#L65)

对相同的、已计算完成的 30 账户分析结果做闰年投影。生成 366 个日明细和 12 个月汇总耗时 **3.66 ms，分配 11.85 MB/次**。仅生成 12 个月汇总为 **0.064 ms，0.19 MB/次**。两者均排除底层分析、编码和绘制。建议增加原生年视图的月汇总请求，继续用逐日收益计算复利，逐月核对金额、收益率、覆盖天数和缺值状态。进入月份时再取日明细。[现有月汇总逻辑](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_return_projections.go#L639)

## P2 · MCP 查询与分析计算

### 9. 历史净资产区间先扫描 45 张表，再按天从起点回放

MCP `get_historical_overview` 的 `from/to` 模式允许读取 1 至 31 个已结日。仓储先按列计算 45 张表的候选记录字节数，再按读取时刻装载历史事实。每生成一天，回放器都会重新遍历活动、分配活动切片、从起点应用分录。[MCP 区间入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/mcpserver/historical_read_tools.go#L408) · [仓储预扫描](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/infrastructure/sqlite/historical_series_repository.go#L42) · [区间与逐日调用](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_series.go#L158) · [回放器](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_replay.go#L43)

运行仓库已有基准，100 个账户、9 个标的、1,000 个估值组成项，密集场景额外加入 9,000 条报价及 25,000 笔活动。下表是三次服务调用的中位数。两个区间的输入规模和 SQL 次数相同，31 天的累计分配明显更高。[基准](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_series_perf_test.go#L61) · [夹具](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/historical_series_benchmark_test.go#L14)

| 请求区间 | 候选记录 | SQL 次数 | 耗时 | Go 累计分配/次 |
| --- | ---: | ---: | ---: | ---: |
| 1 天 | 86,433 | 273 | 0.942 s | 253.2 MB |
| 31 天 | 86,433 | 273 | 1.247 s | **1,081.3 MB** |

建议先缩小实际读取的候选集合，在同一读事务内保留行数、字节和取消保护，再从首日可验证的状态增量推进，复用前一日余额。补录、修订、起始持仓、跨日估值和缺失日期均需与原回放逐日对比。此处测到的是历史区间服务，概览首页趋势走另一条路径。

### 10. MCP 收益贡献在一个请求内为每个分组重新计算全部分组

`list_contributions` 为分页和后续钻取冻结同一批数据。请求总收益并按账户分组时，服务先汇总列表，再对每个组扫描全部逐日组成项，并重新执行一次全组汇总。G 个组因此执行 G+1 次 `FoldReturnGroups`。调小首屏条数仍须完成这些计算。计算期间占用与写入共用的操作锁。[MCP 入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/mcpserver/attribution_tools.go#L69) · [遍历分组](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_return_projections.go#L311) · [按组扫描](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_return_projections.go#L492) · [重复汇总](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_return_projections.go#L548)

固定 31 天、每个合成 USD 账户一组，预热底层分析缓存。10、30、90 组的生成完整列表和明细分别耗时 **0.97、9.15、76.32 ms**，累计分配 **1.90、15.85、140.11 MB**。90 组时单独生成列表为 **2.41 ms、1.56 MB**。这个对照用于区分列表和明细的成本。建议一次汇总得到分组索引，一次遍历按组归集明细，共用不可变结果生成分页和钻取。验收要在中途写账后继续读取同一份冻结结果，并比对逐组金额、收益率和缺失原因。[分析夹具](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/internal/application/analysis_projections_test.go#L795)

## PR #70 修复与复测

以下结果来自隔离合成账本。每行沿用对应问题的数据分布和计量边界，涉及两个阶段的结果以同一阶段作比较。

| 项目 | 修复与结果 |
| --- | --- |
| 1. 当前汇率 | 按币对、来源和观察分组排序，仅回表读取各组首行。6 个币对各 365 条报价的仓储对照为 **335.69 → 5.29 ms**，返回的报价和顺序一致。原生接口的三次调用中位数合计 **1,442 → 25 ms**。 |
| 2. 日期追加 | 在预览与提交共用的账本保护范围内检查后续事实。只有活动和余额、现金、持仓投影的时间排序键均为固定宽度 UTC 毫秒格式时，才允许时间线末尾复用当前状态。2 万笔流水及 2 万条余额投影的合成账本上，追加预览为 **552.47 → 16.21 ms**，包含格式校验。存在带偏移或混合精度的时间戳时，按实际时刻筛选及回放。回归确认 12:30 UTC 的存入无法为补记在 12:00 UTC 的支出提供余额。 |
| 3. 贵金属换算报价 | 每条报价只计算一次排序键。512 条换算报价为 **1,604.23 → 4.58 ms**，2,500 条普通收盘为 **8.25 → 5.25 ms**。两组返回的报价和顺序一致。 |
| 4. 趋势数据表 | 图和表使用同一组图点，展开或复制时才生成表格文本，复用日期格式器。3,650 个非 ISO 日期标签的独立格式化为 **1,237.31 → 170.83 ms**。折叠时跳过这批表格格式化。 |
| 5. 持仓详情 | 持仓列表点选后按 ID 取元信息，持仓行沿用当前列表筛选。展开原始行情时单独请求最新价和绘图点。300 条原始报价的同一账本上，完整响应 **51,856 B**，元信息 **394 B**，行情 **2,814 B**。行情仍有 13 个绘图点。目录中的持仓详情继续计算完整持仓。 |
| 6. 低活跃账户 | 用有上限的分录探测选择读取方式。10 万笔流水中目标账户只有 10 笔匹配，选择查询从 **82.12 ms** 降到 **0.067 ms**，分布探测平均 **0.013 ms**。高活跃账户继续按倒序时间线取页。 |
| 7. 流水位置恢复 | 按锚点定位后支持双向翻页。4,000 条合成流水中恢复第 3,500 条，从 **33 次读页后回到首页** 变为 **2 次读取并定位成功**。锚点删除后两次读取即可回到首页。 |
| 8. 收益年历 | 年视图请求月汇总，省去逐日单元格、日估算和逐日问题明细。30 账户闰年数据的投影累计分配为 **11.85 → 0.19 MB/次**。月金额、收益率、缺值和覆盖天数保持一致，切换到月视图继续读取日数据。 |
| 9. 历史净资产区间 | 将历史读取收窄至请求末日及估值所需证据。早期单日读取为 **900 → 69 ms**，候选事实 **86,433 → 2,475**。同一账本的近期 31 天累计分配 **1,081 → 441 MB/次**，总耗时 **1.10 → 1.01 s**。账户余额和持仓只推进一次，仍逐日解析估值。 |
| 10. 收益贡献 | 每次捕获汇总一次，按组归集每日明细，继续冻结分页与钻取。90 组完整捕获为 **76.32 → 1.21 ms**，累计分配 **140.11 → 1.63 MB/次**。 |

Go 全仓短测、`go vet`、97 项 macOS QA 单元测试和投资 Swift/C 桥接检查均通过。收益桥接的月汇总对照通过，零本金和缺价缺汇率的既有日收益断言在修复前后均可复现失败。图形概览回归在 XCTest 初始化的系统授权阶段中止，QA 进程已退出。

## 复测方法

从仓库根目录执行以下命令，可重跑第 9 项的稀疏和密集对照。基准自己建立临时 SQLite 账本，输出 `ns/op`、`B/op`、`facts/op` 及 `queries/op`。

```sh
cd backend
go test -mod=readonly -tags perf -run '^$' -bench '^BenchmarkHistoricalSeriesBounded$' \
  -benchtime=1x -count=3 -benchmem ./internal/application
```

第 1 项的原生接口复测可用仓库的 `native-overview-qa-seed -scenario complete` 在临时目录生成一对账本与偏好文件。复制成两组，在第二组的 `fx_quotes` 中按日插入 USD、EUR、SGD、JPY、GBP、AUD 兑 CNY 的 `daily_reference` 记录，从 2024-01-01 起连续 365 天，同一供应商 `frankfurter`，每条使用独立 UUID。以 `nestsaldo_open_startup` 分别打开两组，丢弃首轮，按第 1 项的三个端点顺序测五轮，每次释放响应。建库、打开、关闭均在计时区间之外。[夹具入口](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/backend/cmd/native-overview-qa-seed/main.go#L15) · [C 客户端构建与链接示例](https://github.com/MnemosyneLab/NestSaldo/blob/de56ecc16cb69f8fdce83127e670fa0ad0348012a26bfebdeed942f4c934b999/scripts/tests/test-native-bridge#L7)

其余比较分别测量 SQL、Go 服务或投影、JSON 字节数及 Swift 局部调用。复测时应沿用各节的数据分布，尤其要区分普通收盘与换算报价、高低活跃账户，以及窗口是否包含今天。先比较同条件下的结果、调用数和分配量，再比较耗时。
