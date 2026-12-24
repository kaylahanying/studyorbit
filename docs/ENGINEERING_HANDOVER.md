# StudyOrbit 工程交接手册

**产品名：Study Executive Assistant** · 仓库：`kaylahanying/studyorbit` · 分支：`analysis/code-review` · [实现基线 `d23009f`](https://github.com/kaylahanying/studyorbit/tree/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e)

StudyOrbit 帮学生把一句话变成可以执行的晚间计划。学生说出任务，核对转写和草稿，确认后在日历上看到学习日、截止日或考试日。应用再用本机规则把当天的工作放进空档。学生实际学了多久，只有专注页保存的记录能回答。

**首次接手**先按第 2 节跑通一条记录，再按问题选章。第 3～7 节描述已有实现，第 8 节区分测试证据与代码风险，**第 9 节全部是设计提案**。第 10 节逐文件查类型、函数、参数、变量和回调。本文版本与代码基线绑定，不随分支自动更新。

| 要解决的问题 | 入口 |
|---|---|
| 谁能改日历？数据在哪里？ | [1 系统边界与修改地图](#architecture) |
| 如何从干净环境启动？第一条任务该看到什么？ | [2 开发环境与贯通实例](#start) |
| 什么算已保存？备份损坏、写入失败或删除中断怎么办？ | [3 状态、数据与恢复](#state) |
| 为什么“明晚复习”没有截止日？为什么任务没有排进今晚？ | [4 时间语义、AI 校验与排程](#reason) |
| 屏幕、导航、表单、专注和草稿怎样协作？ | [5 Flutter 界面与用户操作](#ui) |
| 模型收到什么？怎样改提示词、权限、配额和接口？ | [6 托管服务与模型协议](#api) |
| 谁占用麦克风？应用如何打包、签名和分发？ | [7 录音、原生桥与构建发布](#native) |
| 改动后测什么？当前已知风险有哪些？ | [8 回归路径与交付判据](#quality) |
| 怎样把隐性意图转成可撤销的日历动作？ | [9 下一版交互与推理设计](#future) |
| 某个名字在哪个作用域、具体做什么？ | [10 逐文件符号手册](#symbols) |

<a name="architecture"></a>

## 1 系统边界与修改地图

### 1.1 三种数据，三种承诺

| 数据 | 谁产生 | 用户看到什么 | 哪一步才生效 |
|---|---|---|---|
| 证据 `TextEvidence` | 学生输入、编辑过的转写或本机 OCR 文字 | 可复查的原文及反馈标记 | 保存原文后在本机可见；不同意文本上云不会撤销此前的本地写入 |
| 草稿及正式任务 `StudyTask` | 本地提取器、模型提取器、编辑器 | 可核对的任务、来源、日期及估时 | 草稿可独立保存。整批确认并成功写库后才进入正式任务；编辑目标仍须与原版本一致 |
| 排序建议 `PlanAdvice` 与时间块 `PlanBlock` | 模型建议排序，本地规划器计算时间 | 所选晚上的任务、休息、未排分钟与缺估时项 | 采纳的按日建议可以保存；具体块随任务、所选日和当前时间重算，不是一份跨设备的预约表 |

`done` 是完成事实，`remainingSeconds` 是剩余工作估计，`spentSeconds` 是计时累计。三个字段不能互推。考试是一条有日期的事件。复习是一项可以安排的工作。考试发生日不等于复习日，复习日也不等于作业截止日。

### 1.2 执行关系

```mermaid
flowchart TD
  Input[文字或本机 OCR] --> Review[录入页核对文字]
  Mic[模型录音] --> Consent[确认发送本段音频]
  Consent --> ASR[Node 转写路由与 Qwen]
  ASR --> Review
  Offline[本机英语识别] --> Review
  Review --> Source[保存文字来源]
  Source --> Basic[本地规则提取]
  Source --> Auth[单次文字授权]
  Auth --> Extract[Node 提取路由与 GLM]
  Extract --> Check[Dart 证据和时间校验]
  Check --> Draft[暂存草稿]
  Basic --> Draft
  Draft --> Accept[学生编辑并确认]
  Accept --> Controller[StudyController 串行提交]
  Controller --> Disk[LocalRepository 加密库]
  Disk -->|提交成功| Snapshot[已发布 StudySnapshot]
  Snapshot --> Calendar[月历与任务库]
  Snapshot --> Planner[Planner 计算时间块]
  Snapshot -->|另行授权| Plan[托管规划与本机验图]
  Plan -->|建议和候选草稿| Controller
  Planner --> Focus[开始专注]
  Focus -->|保存实际秒数| Controller
```

Flutter 状态只在设备端。Node 为同一套 Web 静态资源提供 `/api/session`、`/api/transcribe`、`/api/ai`，原生客户端通过编译时配置连接它。`extract` 和 `plan` 是 `/api/ai` 的两种操作。SQLite 用于会话和额度，不是学习库。换浏览器源、清站点数据、换手机或丢失本机密钥，都不能靠再次输入邀请码找回任务。

### 1.3 接手时从哪里改

| 需求 | 主改位置 | 必须联动核对 |
|---|---|---|
| 加任务属性 | `lib/domain/task.dart`、`study_state.dart` | 默认值、旧版兼容、复制时“未传”和“清空”的区别、编辑摘要、备份往返、表单、序列化大小限制；需要上云才扩展请求白名单 |
| 加一句新的日期说法 | `lib/domain/natural_time.dart` | `parser.dart` 离线路径与 `study_ai.dart` 模型证据路径要用同一日期基准；加否定、跨年、改口和多科目反例 |
| 改考试、复习或重复安排的协议 | `server/prompts.mjs` | `provider.mjs` 补字段、`schema.mjs` 输入输出校验、`StudyAiClient` 语义校验、草稿编辑和确认；模型返回不等于客户端接受 |
| 调整计划作息 | `lib/domain/planner.dart` | `StudyAiClient.advisePlan` 候选条件、`_context` 偏好、Node 候选复核、系统提示、计划页标签和未排分钟。只改提示词改变不了时间块 |
| 改语音交互 | `lib/ui/model_voice.dart`、`capture_page.dart` | 插件录音与原生离线识别是两条路径。格式、时限、取消、前后台切换、发送授权分别看第 7 节 |
| 改数据安全或恢复 | `lib/services/study_controller.dart`、`lib/data/` | 持久化结果不明时禁止后续写入，恢复前预览。不要绕过队列直接向 Hive 写一个字段 |
| 更换服务商 | `server/config.mjs`、`provider.mjs` | 文本与音频凭据、端点、返回信封、超时和公开状态文案分开处理；Flutter 包里没有运营密钥 |

**当前交付范围。** 原生手机和 Web 共用 Flutter 业务逻辑。已有整段录音、大圆形语音按钮、文字核对、图片识别的原生入口、基本解析、可选托管模型、草稿、任务、月历、晚间排程、专注及加密备份。没有后台持续录音、流式模型转写、会话式日历浮窗、系统日历双向写入、Schoology 自动同步、云端个人任务账户、订阅或硬件集成。早期 Relay 的产品讨论不构成此仓库的运行依赖。

<a name="start"></a>

## 2 开发环境与贯通实例

### 2.1 本地启动

基线工具链为 Flutter **3.47.9**、Dart **3.13.7**、Node **26.5.0**。Node 使用内置 `node:sqlite`。在新目录克隆时选 `analysis/code-review`，已有检出直接从项目根执行后面的命令。

```sh
git clone --branch analysis/code-review https://github.com/kaylahanying/studyorbit.git
cd studyorbit
flutter pub get
test -f .env || cp .env.example .env
```

第一次启动可将两个 key 留空，先验证本机录入和排程。需要托管操作时在本机 `.env` 填写下表。不要把真实值、学生备份、音频、数据库或签名材料拷进问题单、提交或构建产物。

| 用途 | 配置 |
|---|---|
| 文本提取与规划 | `STUDYORBIT_API_KEY` 为独立文本凭据；`STUDYORBIT_BASE_URL=https://open.bigmodel.cn/api/paas/v4`；`STUDYORBIT_MODEL=glm-5.3-flash` |
| 模型转写 | `DASHSCOPE_API_KEY` 使用阿里云新加坡的单独凭据；服务端固定 `qwen-audio-3.1-asr-flash`。留空只关闭这条转写路径 |
| 服务入口 | 示例环境使用开发模式和 3214 端口。若进程环境已设同名变量，Node 会优先采用进程值。生产配置、反向代理和配额见第 6 节 |

```sh
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run
STUDYORBIT_PORT=3214 node --env-file-if-exists=.env server/index.mjs
```

访问 `http://127.0.0.1:3214`。使用同一个主机名和端口，`localhost` 与 `127.0.0.1` 对浏览器是不同的源。先看 `/api/session` 的配置状态和 `My space` 的托管服务卡片，不要将包含会话令牌的完整响应发给他人。静态服务器只能显示打包页面，不能完成 AI 流程。修改服务端环境或提示词后重启 Node；修改 Dart 后重新构建静态资源。

原生调试连接设备后用下列命令，将示例域名替换为自己部署的 HTTPS 根源。手机上的回环地址指手机本身。Web 仍取页面同源地址。原生录音、OCR、权限以及签名包验收见第 7 节和 [Codemagic 构建说明](codemagic-ios.md)。

```sh
flutter run --dart-define=STUDYORBIT_API_ORIGIN=https://study.example.org
```

### 2.2 依赖与版本归属

`pubspec.yaml` 定义 SDK、包范围、资源和版本；`pubspec.lock` 固定这次解析结果。`lib/app.dart` 与 `lib/ui/` 是同一个 Dart library；页面之间的私有符号能互见，拆成普通 `import` 时须先调整边界。

| 角色 | 模块 |
|---|---|
| 页面与资源 | Flutter Material；`PlusJakartaSans` 和 `NotoSansSC` 随包分发，许可文本在 `assets/fonts/`。仅登记依赖不等于有独立产品功能 |
| 存储 | `hive_ce`、`flutter_secure_storage`、`cryptography`、`path_provider`；`shared_preferences` 还管理遗留数据和照片登记；`uuid` 生成业务编号 |
| 输入输出 | `record` 取 PCM；`image_picker` 取图；`google_mlkit_text_recognition` 本机 OCR；`file_selector`、`share_plus` 支持备份文件流转 |
| 网络与测试 | `http` 提供客户端与测试替身；`flutter_test` 驱动组件和领域测试。服务端使用 Node 原生 HTTP、文件、加密、SQLite 与测试模块 |

### 2.3 用一条输入读懂系统

固定本地参考时间为 **2026-12-21 15:00**，空库，用户说“30 天后考生物，明晚复习生物半小时”。这是验收用的语义示例，不是固定模型回包。手工测试时换算到设备当天。

1. 从底栏中央麦克风进入语音页。点圆形按钮开始和停止，确认后上传本段。核对文字，把误识别的科目、天数或单位改正，再发起任务提取。没有模型配置时改用文字输入和基础解析，分别记录这两条路径的表现。
2. 模型路径应保留两件事。考试日为 **2027-01-20**，没有具体时刻，`dueTimeKnown=false`，不占学习时段。复习 `scheduledFor=2026-12-22`，`minutes=30`，窗口 `[1080,1320)`，`due=null`。这里的“30 天”修饰考试，“半小时”修饰复习。
3. 检查每个草稿的引文、类型和日期。确认前看草稿箱，确认后看任务库。日历在 12 月 22 日标学习，1 月 20 日标考试。它不会为了展示复习把考试复制成第二条作业。
4. 选 12 月 22 日的 `Plan this day`。没有竞争任务时，18:00–18:30 固定晚餐，复习应落在 **18:30–19:00**。原话给的是允许的时段，具体开始时刻由本地排程产生。把计划切回当天，不应在当天提前执行指定明日的复习。
5. 在学习块中进入专注并开始计时。若恰好保存 600 秒，原本 1,800 秒剩余变为 1,200 秒，仍未完成；重新打开后应读到同一记录。若用户显式勾选完成，另查完成标记。仅浏览计划不会产生专注时长。

**首次排障的顺序：** 原始输入 → 审阅后的文字 → 授权与会话 → 模型操作类型 → 字段校验 → 原文与日期校验 → 草稿是否确认 → 保存是否成功 → 当日资格与时间窗 → 实际时间块。不要把其中任意两步合成一个“AI 成功率”。

<a name="state"></a>

## 3 状态、数据与恢复

`StudySnapshot` 是一次读写的完整学习库。界面通过 `StudyController` 提交变更；控制器以最近一次成功提交的快照为基准构造新值，校验后交给 `LocalRepository`，**写入成功才替换内存快照**。备份和本地库共用快照格式，但加密封装和密钥来源不同。恢复会替换整个学习库，不按任务合并。

### 3.1 任务、时间和输入约束

#### `lib/domain/task.dart:9`：一条任务有三种时间含义

`TaskKind` 按索引持久化：0 `homework`、1 `exam`、2 `review`、3 `preview`。`kindName` 也按相同顺序取英文名，改枚举顺序会改变旧记录的含义。`StudyTask` 的 `id` 标识记录，`title`、`subject`、只读 `steps` 描述内容；`difficulty` 为 1–5，默认 2，`weak` 标记薄弱项，`done` 独立表示完成。`suggested` 标记建议，`sourceCaptureId`、`sourceQuote`、`reason` 保存来源编号、原文摘录和理由。

| 字段 | 含义及读写规则 |
|---|---|
| `minutes`、`spentSeconds`、`remainingSeconds` | 预计分钟、实际累计秒、剩余估计秒。预计 1–10080 分钟，考试可为 0。构造时未传剩余量就取预计秒数；`fromJson` 缺该字段则扣除已用秒数，最低为 0。显式剩余量为 0–604800 秒，`remaining` 向上取整到分钟。`copyWith` 单改预计分钟不会重算剩余量。 |
| `due`、`dueTimeKnown` | 截止可空。已知时刻必须有带 `T` 的日期时间，按 ISO 8601 写出；否则只写年月日，读取时取原字符串前十位，避免时区换算挪动日期。`copyWith` 显式清空截止时默认也关闭时刻标志。 |
| `scheduledFor`、`deferredUntil`、`windowStartMinute`、`windowEndMinute` | 指定学习日、最早恢复日、日内分钟窗口。指定日只收纯日期；`_calendarJsonDate` 允许延后日带时间，先校验再取原日期。窗口两端同空或满足 0 ≤ 起点 < 终点 ≤ 1440。 |

`copyWith` 用 `_unchanged` 区分省略与显式传空，适用于三个日期和窗口两端。`toJson` 按固定字段顺序输出，`fromJson` 按 `jsonFieldNames` 拒绝多余键，至少要有 `id`、`title`、`subject`、`due`、`minutes`；局部 `field` 只给缺失键补默认值。`editTargetId` 与 `editBaseHash` 同空或同时存在，后者为 64 位小写十六进制。`taskEditHash` 对完整 `toJson` 的 UTF-8 JSON 求 SHA-256，连实际耗时和剩余量也参与比对，因此记录一次专注即可使旧编辑草稿失效。见 `lib/domain/task.dart:58`、`lib/domain/task.dart:139`、`lib/domain/task.dart:201`。

`HistoryEntry.toJson/fromJson` 存取 `message` 和 `time`。`englishHistoryMessage` 只转换旧版已知的操作前缀、添加数量、专注和重排文案；`normalizeSubject` 映射八个旧中文科目标签，保留其他科目及用户标题、步骤。`dayOnly` 取本地零时，`calendarDayAfter` 按年月日加天数而非加固定 24 小时，`sameCalendarDay` 比较年月日，`calendarDateKey`、`clockTime` 分别输出 `YYYY-MM-DD` 和 `HH:mm`。见 `lib/domain/task.dart:211`、`lib/domain/task.dart:256`、`lib/domain/task.dart:274`。

#### `lib/domain/validation.dart:2`：拒绝错误类型，不做强制转换

`jsonFields` 校验允许键与必需键；`jsonObject` 要求字符串键映射，`jsonBool` 只收布尔值，`jsonInt` 默认收 0–315360000 的整数。`jsonString` 默认最多 2000 个 UTF-16 码元，除非允许空值，否则拒绝全空白，返回原文。`jsonList` 默认最多 10000 项，`jsonStrings` 默认最多 100 项并逐项验文本；`uniqueIds` 用 `seen` 检出重复。

`jsonDate`（`lib/domain/validation.dart:49`）接受 1900–2200 年的纯日期或带秒的 `T` 时间，可带 1–6 位小数秒及 `Z` 或有符号时区偏移。先检查日历回算、时分秒和偏移范围，再调用 `DateTime.parse`，避免把 2 月 30 日自动滚入 3 月。`dateOnly` 禁止时间部分。上述校验失败抛 `FormatException`。

### 3.2 快照结构与跨记录约束

`lib/domain/study_state.dart:134` 的 `StudySnapshot` 将集合封为只读，默认集合为空、`coursesDate` 为空、`deletePhotos` 为真。`copyWith` 允许用空值清除课程日期。`toJson` 写 `version: 2` 和下表九个字段，`fromJson` 要求顶层键齐全且无额外键。子记录的 `toJson/fromJson` 同样按字段存取，日期时间写 ISO 字符串。

| 字段与定位 | 容量、关系和例外 |
|---|---|
| `tasks`、`drafts`，`lib/domain/study_state.dart:8` | 已确认任务和草稿各最多 2000 条，两组合并后 ID 唯一。已确认项禁止建议标志和编辑信息。`_snapshotTask` 比单独解析任务更严格：仅指定学习日、窗口两端和两个编辑字段可缺，以兼容早期 v2。 |
| `history`、`tomorrowSubjects`、`coursesDate`、`deletePhotos`，`lib/domain/study_state.dart:165` | 活动最多 10000 条；科目最多 100 个，先查重再归一化为集合，写出时排序。课程日期为纯日期或空。照片开关只存偏好，快照不含图片。 |
| `evidence`，`lib/domain/study_state.dart:21` | `TextEvidence` 存 `id`、原文 `text`（最多 100000 码元）、`createdAt` 和反馈标志 `feedback`。`maxEvidenceRecords` 为 500，ID 独立唯一。任务引用的来源无需仍在库中。 |
| `focusRecords`，`lib/domain/study_state.dart:40` | `StudyFocusRecord` 保存唯一分段 `id`、`taskId`、当时的 `taskTitle`、`subject`、起止 `startedAt/endedAt` 和 `focusedSeconds`。最多 10000 段；结束不早于开始，专注秒数不超过实际间隔整秒及 604800。`focusedByTask` 按任务求和，对仍存在的已确认任务，合计不得超过 `spentSeconds`，允许更少。 |
| `adviceByDate`，`lib/domain/study_state.dart:69` | 最多 400 个纯日期键。`PlanAdvice` 冻结 `order`、`dependencies`（含内部列表）、`reasons`、`suggestions`。前三者分别最多 2000 项；排序和每个前置列表内 ID 唯一，每表最多 2000 个前置项，总边数 `edges` ≤ 20000。禁止自指；`visit` 用 `visiting` 检出递归环、`visited` 跳过已遍历节点。建议最多 200 条、内部 ID 唯一且不可编辑正式任务。反序列化不检查这些引用当天是否可排。 |

### 3.3 控制器的提交顺序与变更对照

`lib/services/study_controller.dart:15` 的 `StudyController` 继承 `ChangeNotifier`。`snapshot` 和同名集合、日期、偏好 getter 读取 `_snapshot`；启动时空快照不代表已读库。`_enqueue` 增减 `_pending`，`busy` 包括排队中的请求，入队和结束均 `_notify`。`_tail` 让操作依次运行，前项失败仍允许后项执行；调用者拿到的 `result` 保留原异常。

1. `_blocked` 时普通操作报 `load_required`；否则 `_ready` 为假就先 `_loadSaved`。读取失败保留原快照并锁定。公开 `load` 允许在锁定时重读，捕获异常，由 `error` 暴露消息，不以 Future 成功判断是否读到数据。
2. `_mutate` 在轮到自己时运行 `change`，返回空值就跳过写入；默认清空**所有日期**的建议。`_commit` 对候选做一次 `toJson` → `fromJson` 归一化，再调用 `save` 或 `replace`。成功后才发布新快照，置就绪、解锁、清除待删除状态，并将仓库 `warning` 交给 `error`。见 `lib/services/study_controller.dart:76`、`lib/services/study_controller.dart:102`。
3. `_message` 取仓库异常的 `message`，其他错误显示通用保存失败提示。`commit_uncertain`、`corrupt`、`missing_key`、`open_failed`、`legacy_invalid`、`legacy_read` 会锁定后续普通操作。`dispose` 通过 `_disposed` 停止通知，只关闭自行创建的 `gateway` 和 `_repository`；前者立即关闭，后者等队列结束。见 `lib/services/study_controller.dart:400`。

下表“清建议”指清除 `adviceByDate`，不删除既有建议草稿。`_task` 按 ID 找当前正式任务，缺失报 `task_missing`；`_history` 用执行时刻前插一条，保留最新 10000 条。

| 入口与定位 | 生效的变更 | 活动 / 清建议 |
|---|---|---|
| `add`，`lib/services/study_controller.dart:136` | 入队前复制 `incoming`，空批次不写。`draftIds` 防重复选中，`byId` 找原件，`changedIds` 防同批多改一项。新项 ID 不得与正式任务冲突。编辑目标消失或哈希变化报 `edit_stale`；冲突报 `duplicate_task`。`replacements` 原位替换，`additions` 追加，清除建议和编辑标记，移除选中 ID 的草稿。整批一次提交。 | 记一条 / 清 |
| `saveTask`，`lib/services/study_controller.dart:187` | 按 ID 直接覆盖，保留库内实际秒数，清除建议和编辑标记；其余字段含完成状态、剩余量取传入值，不比对哈希。 | 记 / 清 |
| `deleteTask`、`toggle`、`defer`，`lib/services/study_controller.dart:195` | 分别移除任务、反转当前 `done`、把 `deferredUntil` 设为执行日的明天。删除不级联清除专注或草稿；完成不清零剩余量；延后不改截止或指定日。 | 记 / 清 |
| `updateCourses`，`lib/services/study_controller.dart:215` | 科目归一化去重，日期取零时。`effectiveTomorrowSubjects(now)` 仅在 `coursesDate` 恰为 `now` 的次日时返回集合。 | 不记 / 清 |
| `setDeletePhotos`、`clearHistory`，`lib/services/study_controller.dart:220` | 前者只改开关，后者只清活动流，保留专注分段、去重 ID 和实际耗时。 | 不追加 / 留 |
| `saveEvidence`、`deleteEvidence`，`lib/services/study_controller.dart:227` | 同 ID 的文本、创建时间、反馈标志全相同则跳过，否则报 `evidence_conflict`；满额报 `evidence_limit`，不淘汰旧来源。删除不存在的来源跳过；删除不会抹去任务中的原文摘录。 | 不记 / 实改才清 |
| `saveDrafts`、`discardDraft`，`lib/services/study_controller.dart:249` | 批量按 ID 更新。`updates.remove` 消耗已匹配项，余项追加；拒绝批内重复或撞正式 ID。丢弃仅过滤指定 ID。即使传空列表或丢弃不存在的 ID 也会提交。 | 不记 / 留 |
| `applyAdvice`，`lib/services/study_controller.dart:264` | 覆盖指定日建议，另把筛过的新建议加入草稿。 | 不记 / 留其他日 |
| `recordFocus`，`lib/services/study_controller.dart:307` | 新分段校验后追加，任务实际秒数增加，剩余量扣至最低 0，不自动完成。考试报 `event_focus`。 | 新段记 / 新段清 |
| `sample`，`lib/services/study_controller.dart:375` | 以当前微秒数加不同后缀构造数学作业、英语预习和物理复习，走 `add`，不会替换原库。 | 记一条 / 清 |

**两个容易混淆的重试场景。** `recordFocus` 先按 `recordId` 查重，再找任务；任务 ID、秒数和起止时间全同则直接返回，任一不同报 `focus_conflict`。即使清过活动或已删任务，原分段重试也不重复计时。`add` 确认编辑则保留原 ID、真实耗时和完成状态；只有 `durationChanged` 为真才重算剩余量。例如原估 45 分钟，已用 600 秒，手动修订剩余为 900 秒。只改标题仍余 900 秒；把预计改成 30 分钟则余 1200 秒。

**建议的时效。** `applyAdvice` 要求 `basedOn` 与当前快照为同一对象。即使只保存照片偏好，进行中的请求也会因快照已换而报 `advice_stale`，但已存建议仍在。校验 `checked` 后，`eligible` 只含未完成、有剩余、非考试、指定日匹配且延后期已过或当天到期的任务；若有窗口，须与 16:00–20:40 相交且不完全落在 18:00–18:30 内。排序、理由键、依赖两端都须在集合中。

`_fingerprint`（`lib/services/study_controller.dart:393`）按归一化小写科目、类型、合并空白的小写标题、截止日、指定日及窗口去重，忽略截止钟点和预计时长。先跳过与正式项、草稿或本批前项重复的内容，再检查 ID 冲突 `suggestion_conflict`。仅加入草稿的副本强制设为建议、未完成、已用 0 秒；日期下保存的是完整 `checked`。`planFor`（`lib/services/study_controller.dart:300`）把正式任务、日期、可选 `from`、有效次日科目及当日排序、依赖、理由交给 `Planner.generate`，返回 `EveningPlan`，不写库。

### 3.4 明文快照、设备库与提交点

#### `lib/data/snapshot_codec.dart:8`：共用载荷

`RepositoryException` 以 `code` 供程序分支，以 `message` 和 `toString` 供显示。`SnapshotCodec.encode` 先验证序列化结果，再生成最多 16 MiB 的 UTF-8 JSON；`decode` 拒绝空包和超限包，解码后经 `checkJsonDepth`、JSON 解析和快照校验。深度检查在解析前用 `quoted`、`escaped` 跳过字符串内的括号，`depth` 不得超过 32、变负或最终非零。`_invalid` 报 `invalid_payload`。

`decodeLegacy`（`lib/data/snapshot_codec.dart:46`）只收 v1 的 `version`、`tasks`、`history`、`tomorrowSubjects`、`deletePhotos` 五键。任务必须恰有 ID、标题、科目、非空截止、预计分钟、类型、难度、薄弱与完成标志、累计秒、步骤、延后日。逐项转换并按 v2 重新编码验证，任一错误整库报 `legacy_invalid`。旧科目保留但不猜 `coursesDate`，因此不会自动参与次日排程。

#### `lib/data/local_repository.dart:17`：打开与加载

`LegacyStore.read/remove` 默认由 `_SharedPreferencesLegacy` 通过 `SharedPreferencesAsync` 访问 `studyorbit.v1`。`LocalRepository` 支持注入安全存储、旧库、初始化回调和 `boxName`，默认箱名 `studyorbit_library_v2`。`_serialized` 用仓库自己的 `_tail` 串行处理加载、保存、替换、删除及关闭。`_initHive` 用 `_initialized` 保证只初始化一次；优先执行 `_initialize`，否则非 Web 在应用支持目录初始化 Hive。

1. `_open` 先经 `_requireNoPendingErasure` 检查删除意图，再复用已打开的 `_box` 或读安全存储中的 `_keyName`（箱名加 `.encryption_key`）。仅在密钥和箱都不存在时生成 32 字节随机值，Base64 写入并读回确认；写后不一致报 `secure_storage`。箱存在而缺密钥报 `missing_key`。同一组字节用于 `HiveAesCipher` 和快照的 `_key`，Hive 关闭自动崩溃恢复。空箱写入并刷盘 `active = -1`。其余打开异常归为 `open_failed`。见 `lib/data/local_repository.dart:84`。
2. `load` 进入 `_load`，先置 `_loaded` 为假。`active = -1` 表示尚无已提交快照，仅此时读取旧库；读取异常报 `legacy_read`，无旧值返回空库，有值则迁移并加密提交后再 `_removeLegacy`。`active` 为 0 或 1 时只认对应 `snapshot_0` 或 `snapshot_1`，不尝试另一槽或明文。见 `lib/data/local_repository.dart:130`。
3. 槽值是最多 23 MiB 数值上限的 JSON 字符串（按字符串长度检查），只含 Base64 的 `nonce`、`tag`、`ciphertext`，解码后分别为 12 字节、16 字节和最多 16 MiB。用 AES-256-GCM 解密，附加认证数据为箱名、竖线和版本 2 的 UTF-8 字节。指针非法、槽损坏、认证或快照校验失败均由 `_corrupt` 报 `corrupt`。成功加载置 `_loaded`、清 `_uncertain`，读到加密库后也会尝试清理旧明文。

#### `lib/data/local_repository.dart:189`：保存、替换与故障分界

`save` 要求无待删除标记；尚未加载就先读库。`replace` 先编码核验恢复值，如有待删除标记先完成 `_deleteAll`，再直接提交，可绕过坏载荷，但仍要能打开箱并识别指针。两者拒绝未解决的 `_uncertain`。`_saveVault`（`lib/data/local_repository.dart:214`）每次生成新随机 nonce，`next` 在当前槽为 0 时取 1，其余取 0。

| 阶段 | 失败结果与处理 |
|---|---|
| 写 `snapshot_next` 并 `flush` | `save_failed`，旧指针未动；释放空间后可重试。 |
| 写 `active = next` 并 `flush` | 失败则写回原指针并刷盘。回滚成功报 `save_failed`；回滚也失败置 `_uncertain`，报 `commit_uncertain`。先重读确认实际生效记录，不要直接重复变更。 |
| 新指针已刷盘，删除另一槽、刷盘、`compact` | 已提交。失败只设 `_encryptedCleanupWarning`，下次保存再清理。双槽用于切换，不是保留两代备份。 |
| `_removeLegacy` 清明文 | 失败只设 `_legacyCleanupWarning`，再次保存或打开加密库时重试。`warning` 合并两种清理警告；出现警告不应重做已提交操作。 |

`close`（`lib/data/local_repository.dart:323`）排队关闭箱，释放 `_box`、`_key` 并重置 `_loaded`，不删除磁盘记录或安全存储中的密钥。

### 3.5 备份、恢复与彻底清除

`lib/data/backup_codec.dart:12` 的 `BackupCodec.encode/decode` 接受密码和快照或字节。`_checkPassword` 要求至少 12 个 Unicode 码点，至多 1024 个 UTF-16 码元，不合格报 `password`。`randomBytes` 用安全随机源；`_key` 以密码 UTF-8 字节和 16 字节随机盐，经 PBKDF2-HMAC-SHA256 迭代 600000 次派生 256 位密钥。备份不携带设备密钥或登录凭据。

外层是 UTF-8 JSON，恰有九键：`format` 为 `StudyOrbit study library`，`version` 为 2，`kdf`、`iterations` 取上述算法与次数，`cipher` 为 `AES-256-GCM`。前五个值按此顺序用竖线连接成 `_header`，作为附加认证数据。其余 `salt`、`nonce`、`ciphertext`、`tag` 均为 Base64；局部 `decode` 校验盐及与本地槽相同的长度约束。导入先检查非空、总长 ≤ 23 MiB 和 JSON 深度，再验格式、解密、解码快照。参数不符报 `unsupported_backup`，认证失败报 `authentication`（密码错误或文件被改动），畸形外包通常报 `invalid_backup`；已有 `RepositoryException` 原样上抛。

`lib/services/study_controller.dart:334` 与 `lib/data/local_repository.dart:255` 区分三个动作：`exportBackup` 排队导出已加载快照；`previewBackup` 调 `importBackup` 只返回解密并校验过的快照，不改当前库；`restoreBackup` 才调用 `_commit` 的替换路径。后两者允许在锁定且未加载时执行。**缺设备密钥或提交指针非法时，预览成功也不代表可以直接覆盖。** 应先确认可用备份，再显式清库并恢复；仅载荷损坏且箱和指针可用时可直接替换。

`clear`（`lib/services/study_controller.dart:342`）不依赖成功加载，依次尝试 `gateway.signOut`、仓库 `deleteAll`、`clearRetainedPhotos`。即使仓库失败也会尝试删照片。仓库成功才发布默认空快照；仅登出或照片清理失败时保留警告。仓库失败则保留原内存值、置 `_blocked` 和 `_erasurePending`、取消 `_ready`，报 `delete_failed`；此时普通重载不能解锁，只能重试清除或显式恢复。

`_deleteAll`（`lib/data/local_repository.dart:262`）先设置内存意图，再向安全存储的 `_erasureName`（箱名加 `.erasure_pending`）写 `pending` 并读回。确认前不动两处学习库。随后关闭并删除 Hive 箱，独立尝试删除旧明文；两处均成功才删除设备密钥并验证，最后删除意图标记并验证。`_hasPendingErasure`（`lib/data/local_repository.dart:60`）优先检查内存，再查持久标记；标记仍在或无法核实时禁止正常打开和保存，避免重启后把残留明文重新迁入。

<a name="reason"></a>

## 4 时间语义、AI 校验与排程

这四个文件分两步回答问题：先判断“用户说了什么、允许建议什么”，再算“这一天实际放得下什么”。录入可显式选离线解析或 AI 提取，两者都只返回草稿；AI 规划另读已确认任务，给出顺序、依赖、理由和待审建议。最后由本地 `Planner.generate` 排块。提取失败不会切换到离线解析，规划建议也不会自行加入待排任务。这些函数不写库、不扣实际工时。

| 字段 | 对日历和排程的意义 |
|---|---|
| `due`、`dueTimeKnown` | 作业截止或考试事件；仅知日期时，午夜是存储形式。排程只按日期加分，不把截止钟点当硬边界。 |
| `scheduledFor`、`windowStartMinute`、`windowEndMinute` | 指定学习日和当天可用的半开区间，分钟从本地零点算。无指定日可跨日参排；指定日没排完，不会自动滚到次日。 |
| `deferredUntil`、`done` | 前者当天起才可排，后者直接排除。考试无论有没有估时都不占学习块。 |
| `minutes`、`spentSeconds`、`remainingSeconds` | 估时、已投入和剩余量分别保存。`remaining` 是剩余秒数向上取整到分钟，排块只减本次计算的副本。 |

### 4.1 `natural_time.dart`：从原文定位时间

**科目与追问。** `lib/domain/natural_time.dart:16` 的 `naturalSubjectAliases` 覆盖数学、英语、物理、化学、生物、历史和语文，含部分简繁体和英文别名。`_chineseSubjects` 抽出中文名；`spokenExam` 抓“考数学”并排除“备考、思考、参考”等前缀，`examIntent` 另收考试、测验及英文关键词。`spokenStudy` 抓“看、读、背＋可选时长＋科目或材料”，避免把“阅读”的“读”重复解释。

`clarifiedStudyQuote`（`lib/domain/natural_time.dart:56`）只合并两行：第一行是裸复习请求，第二行以 `Clarification:` 开头。`_clarificationSubject` 要求逗号前整段命中科目；若传入模型科目，须归一后一致，传入的引文须在原文内且包含原复习词。后段可省，否则 `isStudyTiming` 剥离时间词和标点后不得有残文；以 2000-01-03 为参照检查是否只有一个日期值，无日期则须认出时长、时段或数字钟点。成功返回整段原文。例：“复习”下一行接“Clarification: 数学，明天晚上半小时”能相连；“数学，物理明天考试”不能。

**数字与时长。** `lib/domain/natural_time.dart:104` 的 `_numberWords`、`_number` 圈定数字片段，`naturalCardinal` 读阿拉伯数字、中文逐位数字或十百千万分节数，以及英文基数词。`_chineseDigits` 映射单字，`section` 在万位结转；英文用 `_smallNumbers` 和 `group` 累加，限制相邻数词组合。`naturalDurationMinutes` 忽略被否定的时长，认小时、分钟、半小时、一刻钟等；除单项外，只合并前小时后分钟且中间仅空白或 `and`、又、零的两项。其余返回空，天和周不折算工时。

**日期选择。** `naturalDates`（`lib/domain/natural_time.dart:218`）按完整年月日、短月日、英文月份、相对天周、今天前后、星期依次匹配。内部 `collect` 先登记 `consumed` 再调用 `resolve`，无效长日期不会拆成有效短日期。`_validDate` 限 1900–2200 年并回查月日，缺年取当年，不自动顺延；`_day` 用本地日历构造跨月跨年日期。返回按原文位置排序的 `NaturalDateMention`，含 `date`、`text` 和起止偏移 `start/end`。

- 裸星期从今天向前找，含今天。中文“本、上、下、下下周”按本周一平移；英文 `next Friday` 取下一个周五，仅同星期几时加七天，`next week Friday` 才固定按下周算。实现中 `this week Friday` 也走下周分支，`last` 则取严格在过去的该星期几。
- `naturalDate` 去掉否定日期并按日去重，恰剩一天才返回。`moveDestination` 模式若唯一日期紧跟 `to`、`until`、改到等目标词，先从该处向后检查唯一性，避免把原日期当目的地。
- `isNegatedMention`（`lib/domain/natural_time.dart:312`）只回看最近标点或转折之后的文字。先识别紧邻否定并排除 `not only`；隔着科目时，最近否定后不超过 50 个字符、6 个空白分词且没有另一动作才延续。`hasPositiveIntent` 再排除后接“已取消、不需要”等的命中，任一肯定命中即成立。因此“明天复习，不是考试”保留复习。

**时段。** `naturalStudyWindow`（`lib/domain/natural_time.dart:337`）先改写“点半”，取首个带钟点标记的范围。内部 `time` 校验分、时和 AM/PM，起点可沿用终点的上下午标记，晚间语境下不足 12 时加 12；仅终点可达 24:00，不接跨夜。显式范围直接解析，不走词语否定过滤。没有可用范围标记时，早上 08–12、下午 12–18、晚上 18–22 三类只允许一种肯定命中，返回 `NaturalStudyWindow(startMinute, endMinute)`。能解析不代表晚间排程有空位。

### 4.2 `parser.dart`：离线录入的决策顺序

`parseBasicInput`（`lib/domain/parser.dart:15`）返回 `BasicParseResult(drafts, questions)`，不同条目可分别成功或追问；`parseDrafts` 只取草稿，调用者看不到问题。先尝试合并上述两行，否则按换行和中英文分号拆分，逗号不分任务。

1. 跳过空行、动作全被否定的行、命中历史完成词又无未来或需求提示的行。孤立补答、命中移动或重复词、考试混复习或预习，均追问。按别名表顺序取首个科目，英文按词界，未命中为 `Other`。无动作也无科目、裸复习均追问；只有已知科目会落入作业。类型顺序为考试、预习、复习、作业。
2. `dates` 去否定，考试日期全在过去则跳过。`deadlines` 和 `studyDates` 看日期前紧邻的截止词或学习词。任一组多于一处，或多日都没角色，要求辨明。考试取截止或唯一日期；复习、预习及带时段的任务用唯一非截止日安排学习；其余未指定学习日的作业把唯一日期当截止。仅有 `due` 且无学习日、无窗口时才尝试把首个 `H:mm`（可接 AM/PM）写成已知截止钟点。
3. 以传入 `now` 的微秒值和草稿序号组成 ID，去首尾空白的整行同时作标题、引文。估时缺失取 30，限制在 5–600 分钟，达到 60 分钟附备料、两段执行和检查提交四步。考试也走这套估时，排程另行排除。

### 4.3 `study_ai.dart`：请求边界与两套证据规则

`StudyAiClient`（`lib/services/study_ai.dart:26`）可注入 `gateway`。`close` 置 `_closed`，只关闭 `_ownsGateway` 标明的自建网关。`_authorize` 先检查关闭状态与本次纯文本授权。`_request` 限 45 秒，最多 8 个 `choices`，只读第一个，要求正常 `stop`、无拒答、正文非空且至多 180,000 字符。`_checkDepth` 跳过引号内字符和转义，拒绝超过 32 层的 JSON；`_object`、`_list`、`_string`、`_integer` 检查类型和界限，`_keys` 要求键集合完全相等。`_fail` 抛 `AiException(code, message)`，`toString` 显示消息；网关错误沿用其代码，超时、格式和其余请求异常分开处理。`ClarificationRequired` 携带只读问题列表，`_question` 按原文有无汉字选中英文。

`_context`（`lib/services/study_ai.dart:192`）拒绝超过 1,000 条或 ID 重复的已确认任务。`confirmedTasks` 发全量，`minutes` 发剩余分钟，另发精确秒数、阶段、日期、来源和步骤。历史、专注、文本分别按时间倒序排除未来记录，取 100、100、20 条；文本带反馈，单条截至 12,000 字符，标记截断，`contextLimits` 记录筛后总量和发送量。提取时还排除当前采集 ID、完全同文和空文本。偏好含固定作息、弱科去重集合和空弱主题列表；课表日期须未过期且是目标日或其次日才发送。

| 检查 | `extractTasks`（`lib/services/study_ai.dart:34`） | `advisePlan`（`lib/services/study_ai.dart:95`） |
|---|---|---|
| 请求 | 非空文本最多 100,000 字符，采集 ID 长 1–200。`_vagueReview` 去掉客套、复习等词后若无实质内容，且未完成考试数不是一，移动以外的请求先本地追问。 | 仅今天至第 30 天。`eligibleTaskIds` 最多 200，排除考试、已完成、剩余为零、日期不符、仍推迟者；窗口若有，须早于 20:40 开始，晚于 16:00 和当日当前分钟中的较晚者结束。未在此扣晚饭。 |
| 回包 | `tasks` 至多 30，`questions` 至多 10、每项 500 字符。若无可行动分句且命中指定否定或过去词，直接返回空；否则问题优先，整批待澄清。 | `order` 可不全，不得重复或引用未知 ID。`dependencies` 的键和值都须在候选内，禁止自依赖、同列表重复；`visit` 用 `visiting` 检环、`visited` 跳过已完成节点。`reasons` 仅解释已知 ID，每条最多 1,000 字符。返回 `PlanAdvice`，另含至多 12 条 `suggestions`。 |
| 来源 | `sourceQuote` 必须是当前原文的非空逐字子串；客户端收到的 `evidenceCaptureId`、`basis`、`basisValue` 均须为空，应用自行绑定当前 `captureId`。 | 只能建议复习或预习，禁止编辑、重复和截止。要么唯一命中本次发送的历史采集 ID、逐字引用已发片段且两项依据为空；要么 ID 和引文为空，`basisValue` 属于 `weakTopic`、`weakSubject` 或 `tomorrowCourse` 对应列表。只有偏好没有原文，不能凭此指定日或窗口。 |

#### 单项校验：事实和建议分开

`_task`（`lib/services/study_ai.dart:257`）检查完整字段。`_wireKind` 对应作业 `homework`、考试 `exam`、复习 `revision`、预习 `preparation`；`origin` 为 `assigned` 或 `suggested`，建议只许后两类学习任务。标题、科目、引文、理由上限依次为 240、120、4,000、1,000 字符；步骤最多 12 个，每个 240 字符。难度 1–3，估时 5–240 分钟，考试可为零或空。先校验模型估时，再用更正或学习句中明确的时长覆盖并复查。`_id` 用实际时钟微秒和 `_random` 生成的 12 字节随机值，不采用模型 ID。

1. **定位分句。** `_clauses` 按标点、换行切分并保留部分日期标点；`_actionableClause` 结合 `_actionIntent` 排除历史、否定和取消，反复出错可保留。没有动作词也可能通过。`_taskClause` 给作业优先找唯一且无异科的截止句，再按科目、类型缩小范围，仍不唯一则退回整条引文。考试必须在所选句中肯定出现。`_mentionsSubject` 用归一化后的子串匹配，`_otherSubject` 检查固定科目表，不等同于离线别名匹配。
2. **找工作时间。** `_studyWorkClauses` 选肯定 `_workIntent`、没有截止或肯定考试、无异科且提到本科或被引文覆盖的分句；引文漏掉相关句时扩为全文，超过 4,000 字符则拒绝。单一学习句、非移动、非规划建议且全文够短时，`_relatedTiming` 可让“同一时间”沿用前一学习句日期和时段，不继承时长；“不对，改成…”等纯时间更正优先。按科目回答冲突只可替换已有时段。`groundedQuote` 保留完整依据。
3. **核实日期。** `_dateOnly`、`_sameDay`、`_dateKey` 处理本地日；`_validLocalDate` 限 2000–2099 年且不含时区，`_wireDate` 只接十位日期或空。`_supportsDate` 拒绝若干英文否定或未知截止表达，调用 `_groundedDate` 验唯一日；短 `M/D` 前还须有 `due`、`on` 等英文提示，避免把分数当日期。`dueTimeKnown` 必须为布尔值；已知时要求 `T` 和 `_supportsTime` 核实 `_clockMinutes` 唯一数字钟点、秒及以下为零；未知只收零时。非考试若把明确工作日填进截止且无 `_deadlineIntent`，清掉截止、保留学习日。
4. **约束安排。** 窗口两端同有同无，满足 0 ≤ 起点 < 终点 ≤ 1,440。明确学习日不得换日；纯时段须完全匹配，单一钟点必须作为起点，缺终点取所述时段末或起点加估时并封顶午夜。多个钟点无范围则拒绝。`proposedSchedule` 表示代选日或窗口，须有肯定工作或学习需求。没指定日时默认只可选今天；有作业截止可选今天至截止日，符合条件的备考可选今天至考试前一天。此边界检查针对代选日。代排复习、预习标为 `suggested`，代排作业仍为布置任务。考试禁学习日、窗口和重复。

#### 提取后处理：移动、展开、补事实、查冲突

`extractTasks` 对每项先执行 `_task`，跳过引文不可行动者，再按以下顺序处理。任何一项抛错都不会返回前面已处理的部分。

1. `_resolveEdit`（`lib/services/study_ai.dart:643`）按**全文** `_moveIntent` 决定是否移动，无移动词不许填目标 ID。用目的日以外的日期匹配旧 `scheduledFor`，缺失才看 `due`；仅找未完成同类型、标题或科目出现的任务，完整标题优先。目标或目的日不唯一则追问，模型给错 ID 则拒绝。考试或出现截止词时移截止，沿用原已知时分；否则移学习日，作业保留截止，复习和预习清截止。以旧任务为底，原文时段、时长可覆盖旧值，另换草稿 ID 和证据，用 `editTargetId`、`editBaseHash` 记录原 ID 和 `taskEditHash` 版本。此处改 `minutes` 不重算剩余秒数，也不清已投入时间。
2. `_expand`（`lib/services/study_ai.dart:747`）要求回包 `repeatEveryDays`（1–365）和 `repeatUntil` 成对。`_statedRepeatDays` 认每周及每 N 天或周，明示间隔不可改，漏填可补，缺终点追问。`_examBoundary` 找同科唯一非过去考试日，优先于 `_recurrenceEnd` 从“直到”等词后取的日期。无明示间隔时，只有 `_canSuggestExamReview` 认可的未来同科考试加肯定 `_studyIntent` 或 `_mistakeIntent` 才能推断；单场考试可供受限的无科目续句继承。`_proposedStudy` 标建议并改理由。考试和编辑不能展开。起点为指定日或今天，不早于今天，终点不早于起点且距今至多 365 天；逐日历间隔生成独立新 ID，普通终点含当天，考试日排除。例如从 12 月 1 日每周复习到 12 月 15 日考试，只生成 1 日和 8 日。
3. `_retainExamFacts`（`lib/services/study_ai.dart:821`）用 `_examSubject` 从本批科目、英文考名前缀、口语或中文考名前缀取科目，补上明确且未过期的考试日期；同科同日跳过，优先补无日期事件，否则新增零分钟事件。`_retainFocusedReview` 遇反复出错、尚无覆盖该句的复习、本批恰一场考试且无异科时，补 30 分钟可选错题复习。
4. `_scheduleRequestedReview` 检测全文 `_spacedIntent` 或 `_weeklyIntent`，按小写科目归组非编辑复习和预习。考试距今须为 1–365 天；单项从指定日或今天开始每七天补到考前，多项只填空日，第 i 项偏移为向下取整的“从零开始的序号 × 距考试天数 ÷ 组内项数”。推断仍需备考依据。`_checkSharedWindows` 只汇总本批非建议、同日且起止完全相同的窗口，多项合计超长才追问；不检查部分重叠、单项超长、旧任务或晚饭。逐项展开后和补全后均限 2,000 项。最终空列表遇复习或移动意图再追问，否则返回只读列表。

### 4.4 `planner.dart`：从候选任务到分钟块

`Planner.generate`（`lib/domain/planner.dart:52`）以 16:00 和可选 `from` 的较晚者为 `cursor`，最晚截到 21:00。按完成、类型、指定日、推迟日筛出 `active`，剩余为零的 ID 单列 `needsEstimates`。其余 `eligible` 先按 `order` 首次出现的 `rank` 排，未列者靠后；同排名按 `score` 降序，最后按 ID 升序。

`score`（`lib/domain/planner.dart:32`）用 UTC 日历零点之差算天数，避开夏令时。无截止、逾期、今天、明天依次为 0、150、120、90 分；更远为 60 ÷（天数 + 1）。再加弱项 25、难度 × 4、次日有课 12、10 ÷（剩余分钟 + 1）。分数只决定扫描顺序，依赖和更早关闭的窗口仍可改变选择。

`lib/domain/planner.dart:104` 的循环每次重新判断：

1. 落在 18:00–18:30 晚饭或 20:40–21:00 自由时间内，直接输出该固定块余段并清学习、休息计数。否则 `boundary` 先取下一固定块起点。`byId` 查原任务，`remaining` 存本轮余额；每个前置必须原已完成或本轮已排至零。未知、仍推迟、零估时未完成或成环的前置都会阻塞。
2. `windowTime` 把窗口分钟换为当天钟点。尚未开放的合格任务把 `boundary` 提前到最近开放点；已关闭者跳过。当前可做者选最早关窗者，无窗口当作 1,440 分钟，平手保留原顺序。没有任务或不足一个完整可用分钟就空闲至边界，累计 `restMinutes`，满 10 分钟清零 `studySinceBreak`。
3. 跨任务累计学习满 45 分钟，先补足 10 分钟休息，不越边界。否则块长取任务余额、距 45 分钟上限、距边界、距自身关窗四者最小整分钟。扣余额，递增每任务的 `parts`，累计学习并清休息。例：16:00 起做 70 分钟且无竞争，先学至 16:45，休至 16:55，再学至 17:20。若 16:30 有任务开窗，首块先切到 16:30 重新选择，不重置已学的 30 分钟。

`PlanBlock`（`lib/domain/planner.dart:3`）记录 `start/end`、`title/subtitle`、可空 `taskId` 和从 1 起的 `part`；`minutes` 取整分钟差。学习副标题优先用 `reasons`，否则显示科目和类型。`EveningPlan` 只读保存 `blocks`、仍有余额的 `unscheduledMinutes` 和 `needsEstimates`。**边界风险：** `from` 不会自动对齐整分钟。若游标带秒、任务距关窗不足一分钟而下一边界仍较远，关窗差会截成零，选中后可反复生成零长块，游标不前进。

<a name="ui"></a>

## 5 Flutter 界面与用户操作

### 5.1 启动、导航与状态归属

`lib/main.dart:6` 的 `main` 初始化 Flutter 绑定，创建唯一的 `StudyController`，等 `store.load()` 返回才调用 `runApp`。`lib/app.dart:66` 的 `StudyOrbitApp.build` 把 `store` 传给 `Home`，应用名取 `appDisplayName`，区域固定为 `en_US`。`lib/ui/` 下的文件都是 `app.dart` 的 `part`，共享同一组导入和下划线开头的私有成员。

`Home.createState` 创建 `_HomeState`（`lib/app.dart:86`）。`initState` 订阅 `store`，`_refresh` 在页面仍挂载时触发重建，`dispose` 解订阅。`action` 等待写操作，异常交给 `toast` 显示，优先采用 `store.error`。`build` 还会在当前页上方持续显示存储告警。通用对话框 `confirm`（`lib/app.dart:661`）只在用户肯定答复时返回真，关闭按取消处理。

| 操作 | 页面变化与保留的状态 |
| --- | --- |
| `_select` 切页 | `tab` 的 0～3 分别为晚间计划、任务、日历、个人空间。按 `tab` 换掉内容子树；搜索条件 `library`、日历日期 `selectedDay`、计划日期 `selectedPlanDay` 留在 `Home`。 |
| `capture` / `_draftInbox` | 前者压入录入页，默认切到语音，传入当前 `deletePhotos`；后者从计划页或任务页进入同一页，设置 `reviewDrafts`，直接看已存草稿。 |
| `edit` / `focus` | 编辑底部面板返回非空任务才调用 `saveTask`；专注页接收任务和可选时长，退出后刷新。考试在入口即被拦截。 |

**布局与视觉。** `lib/app.dart:333` 在屏宽达到 960 逻辑像素时用 `_Sidebar`，否则用 `_MobileNav`。两者按 `_destinations` 排列；底栏在索引 2 插入独立麦克风按钮，后两项索引相应平移，录入返回仍在原页。`lib/ui/design.dart:28` 的 `_studyTheme` 统一 Material 3、PlusJakartaSans 和中文回退 NotoSansSC。`ink`、`muted`、`canvas`、`rule` 管正文、次文、背景和分隔；`violet/lavender`、`teal/mint`、`_rust/_peach` 分别用于主操作、学习或休息、提醒。`_sectionStyle`、`_strong`、`_detail` 统一文字层次，`_dateLabel` 用区域格式显示日期。

`lib/ui/design.dart:309` 起，`_Mark` 绘制应用标识；`_PageHeading` 按 `roomy` 和 `onAdd` 显示文字按钮、图标或隐藏新增入口。`_Columns` 在可用宽度不足 760 或 14 号字放大后超过 20 时纵排，否则按 7:4 分栏，`equal` 改为等宽。`_Empty` 接收可选操作，`_StorageWarning` 用可滚动的实时朗读区显示长错误。

### 5.2 晚间计划：选哪一天、采用哪份建议

`lib/app.dart:86` 的 `planDay` 优先采用不早于今天的手选日；没有有效选择时，21:00 前取今天，之后取明天。它在读取时计算，首页没有跨点刷新定时器。`_choosePlanDay` 允许今天至第 30 天。日历单击日期只改 `selectedDay`；点 **Plan this day** 才复制到 `selectedPlanDay` 并切回计划。反向点击即将到期项则按截止日打开日历。

`_today`（`lib/app.dart:440`）仅为今天传入当前时刻 `from`。默认 `store.planFor` 结合按日保存的建议排程；选 **Use local plan** 后直接用 `Planner.generate`。`localPlan` 是首页级开关，换日期仍生效，原建议仍在库中。`advised` 只在未强制本地且当前日期有建议时为真，决定是否显示 AI 重排。

`_planWithAi`（`lib/app.dart:171`）用 `planning` 防重入，固定目标日和 `snapshot`，经 `approveAiRequest` 同意后调用 `advisePlan`，再把原快照作为 `basedOn` 传给 `applyAdvice`。等待期间若库已改变，控制器拒绝过期建议；成功才解除 `localPlan`，新增建议先入草稿。取消不应用结果，异常用消息条提示，最后关闭临时客户端并解除忙态。

`lib/ui/evening.dart:41` 的 `_Evening.build` 把结果分成以下几组：

- `work` 只取带 `taskId` 的块，`minutes` 不含晚餐和休息。`next` 是第一块学习任务，`byId` 将块映射回任务。`_Spotlight` 传块时长打开专注页；没有学习块时，依次按空库、无任何时段、其余情况引导录入、换日或查看任务。进入专注页后还需手动启动。
- `_CaptureBar` 在宽屏提供三种录入入口；空库还可调用 `onSample`。`_TimeRow` 用 `first/last` 截断时间轴，只有学习块可启动；非学习块按标题 `Dinner` 区分晚餐与休息。`needsEstimates` 直达编辑，`overflow` 汇总 `unscheduledMinutes` 后引导到任务页。
- `dates` 取计划日及以后有截止日期的未完成项，按 `_byDeadline` 显示前三条。`_isPrep` 另列全库未完成的预习和复习。课程标签复制 `selectedCourses` 后交给 `onCourses`，保存的是**计划日的次日**，选择后显示备课清单。库中只有一组带日期的课程，改日保存会替换原组。

`lib/ui/observatory.dart:4` 的 `_Observatory.paint` 为 `_Spotlight` 绘制静态背景。`scale` 让天文台靠右下角，局部函数 `circle`、`box`、`shape`、`pine` 分别绘制圆、圆角矩形、闭合路径和松树，`fade` 控制左侧文字衬底。`shouldRepaint` 固定为假；大字模式由外层叠加暗色遮罩。

### 5.3 任务库、日历和共用编辑器

**任务库。** `lib/ui/library.dart:3` 的 `_librarySummary` 统计全库待办、完成和未完成考试。`_LibraryFilters.matches` 将去空白、忽略大小写的 `query` 与标题或科目匹配，再叠加 `filter`：待办排除考试，考试按类型，需练习按 `weak`，完成按 `done`。`_TaskLibrary` 的 `_TaskLibraryState` 从保留的查询初始化 `_search`，离页释放；清空筛选同时重置控件和条件。`build` 先列未完成项，组内 `_byDeadline` 按截止时间升序、无日期置后，列表按需构建。

`_taskCard`（`lib/app.dart:482`）按任务 ID 给 `_TaskRow` 绑定编辑、专注、`toggle`、`defer` 和 `_deleteTask`。删除须确认；推迟只设实际明天的 `deferredUntil`，不改学习日或截止日。`lib/ui/library.dart:156` 的行组件对已知时刻按当前时间判逾期，仅知日期则过了当天才逾期。`_Tag` 提示弱项和推迟日期。考试无完成框；只有未完成的非考试可推迟或专注，剩余秒数为零时专注入口改为更新估时。

**日历。** `lib/ui/library.dart:357` 的 `_Calendar.build` 以周一为首列，`offset` 补月初空位，换月选目标月一日。局部 `mark` 将本月每天的 `_Entry` 类型存入 `marks` 集合，`dot` 画点，`_day` 提供选中、今天和读屏标签。数据来自任务字段，不来自计划块或专注记录。普通任务按 `scheduledFor` 标学习、按 `due` 标截止，考试只标考试日期。两日相同会显示两种点，`daily` 只加一行；已完成项也参与。`undated` 要求两日均无，虽标题写着 **No deadline**，有学习日而无截止日的任务不会出现在这里。`_Agenda` 的 `_AgendaState.shown` 每次增 20，日期键变化时重新从 20 条开始。

**编辑。** `lib/ui/task_editor.dart:10` 的 `_TaskEditorState` 分开保存可替换的 `task` 和文本控制器，`dispose` 逐一释放。`build` 保留 `subjects` 列表外的现有科目，`_EditorHeading` 标分组，`_EditorPair` 根据 `minWidth` 和字号换行，`pinSave` 决定保存键固定还是随表单滚动。

- `deadlineSection` 和 `studySection` 共用 `pickDate`。重选截止日或考试日重置 `dueTimeKnown`，`pickDueTime` 才补具体时间。`deadlineLabel`（`lib/ui/hosted_controls.dart:3`）区分无截止、仅日期和确切时刻；`_studyScheduleLabel`、`_minuteLabel`（`lib/app.dart:37`）分别显示考试或学习安排、格式化分钟数。
- `parseMinute` 接受一至两位小时和两位分钟，24 点只允许 `24:00`。`validateWindow` 允许两端都空，否则必须有学习日、两端合法且结束晚于开始。清除学习日连带 `clearWindow`；保存考试时清空学习日和窗口。
- `workSection` 校验原估时 5～600 分钟、剩余 0～600 分钟，设置三级难度和 `weak`，考试也显示此区。`save` 用 `form` 定位首个无效字段；标题必填、最多 200 字符，步骤按行去空，改 `sourceQuote` 不改原文。剩余分钟文本未变就保留原始秒数，改过才按整分钟换算。零不代表完成。面板只返回任务，调用方决定写正式库还是草稿。

### 5.4 录入：从图片、语音到可核对的文字

`lib/ui/capture_page.dart:10` 的 `CapturePage` 由 `_CapturePageState.build` 按 `drafts` 分流：`null` 显示 `_composer`，空列表也属于 `_review`。`_modeSelector` 用 0、1、2 表示文字、照片、语音。`busy` 锁住处理中的操作，`clipActive` 由云端录音组件单独上报；任一为真或仍有 `speechReview` 时不可提交。`_note`、`_errorNotice` 展示说明和错误，`fail`、`_askForDetails` 经 `_showNotice` 在下一帧滚至 `errorAnchor` 或 `questionsAnchor`。

**照片。** `_nativeCapture` 仅对非 Web 的 Android、iOS 为真。`_photoInput` 调用 `scan`（`lib/ui/capture_page.dart:126`）拍照或选图，登记本地副本后用拉丁文字识别器处理。`photo` 只供内存预览，识别结果**覆盖** `input`，即使结果为空也先覆盖再提示。关闭预览不删除文件；收尾关闭识别器，按入页时的 `deletePhotos` 清理副本，失败引导到个人空间。图片本身不随文字请求发送。

**设备听写。** `_voiceInput` 默认显示模型转写，移动端可设 `offline`。`dictate`（`lib/ui/capture_page.dart:182`）通过 `speech` 请求 `en-US` 识别，超时 75 秒。`initState` 注册回调：`listening` 将 `_VoicePhase` 从准备切到录音，`partialResult` 更新 `speechPreview`，`processing` 转收尾。准备时再点即 `_cancelSpeech`，录音时再点请求停止；取消中忽略迟到结果。`speechStatus` 显示进度，`speechErrorCode` 为 `permission_denied` 时提供系统设置入口。`_reviewSpeechResult` 按结束原因和质量标注完整性，纯字符串视为完整性未知；超时或部分错误可由 `_reviewSpeechPreview` 留下未定稿文字。`dispose` 移除回调、取消活动听写、关闭客户端并释放滚动和文本控制器。

**模型转写。** `lib/ui/model_voice.dart:3` 的 `_RecordCircle` 共用录制按钮、标签和可选进度。`_ModelVoice` 的 `_ModelVoiceState` 用 `_ClipPhase` 控制操作：

1. `_start` 从空闲进入准备，按需通过 `createRecorder` 或默认构造创建 `_recorder`，`onActive(true)` 锁住父页切换。成功后 `_elapsed` 计时、`_timer` 每秒刷新 30 秒进度。手停或到限调用 `_stop`，进入停止、中转至审核；`_clip` 暂存录音，界面按字节数显示时长。
2. 审核页列出新加坡阿里云、模型和提供方。仅点 **Send this recording once** 才由 `_send` 上传这一段；上传时不能重复点击。`HostedAiException` 让页面回到审核并保留录音，成功则 `_reset` 清片段、解锁，再经 `onTranscript` 交回文字。丢弃也走 `_reset`。
3. `initState` 注册生命周期观察。准备或录制时发生录音错误，或进入暂停、隐藏、分离状态，`_interrupt` 取消录制并提示重试；审核与上传不走此分支。`dispose` 移除观察、取消计时、释放片段，`_disposeRecorder` 将释放异常报告给 Flutter。

两条路径均由 `_showSpeechReview` 填入独立的 `transcript`；`_transcriptReview` 允许改字或丢弃，`_resolveSpeechReview` 仅在用户添加时把非空稿按行**追加**到 `input`。模型转写随后切到文字模式。此时还没有提取任务，也没有授权发送学习库。

### 5.5 文字授权、原文保存与整批确认

**会话和单次同意分开。** `lib/ui/hosted_controls.dart:84` 的 `HostedServiceCard` 由 `_HostedServiceCardState` 缓存 `status`，`FutureBuilder` 显示配置、会话和剩余额度。`changeSession` 用 `working` 互斥，输入遮蔽的邀请码登录或确认后退出，成功刷新状态，失败显示 `error`。登录不等于批准共享。`approveAiRequest`（`lib/ui/hosted_controls.dart:10`）每次重新查状态；异常、未配置、未认证、额度耗尽或缺提供方和模型均阻止请求。弹窗列明操作、接收方、模型、适用日期或本次文字，以及已确认任务、来源和反馈、专注记录的数量与相关课程。只有 **Share text once** 才放行；此次文字请求不含音频和照片。

`lib/ui/capture_page.dart:343` 起，`createDrafts` 的顺序决定了取消操作能撤回什么：

1. 将 `input` 和非空 `clarificationAnswer` 合成正文，补充内容加 `Clarification:` 前缀。拒绝空文。`saveSource` **先写本地原文**；本页 `capturedText` 和 `capturedFeedback` 均未变且来源仍在时复用 `captureId`，改变任一项则新建 ID。若 `feedback` 打开，到此提示已保存，不创任务。新写来源会使原 AI 建议失效；随后拒绝共享也不会回滚这次本地写入。
2. 本地按钮走 `parseBasicInput`，给草稿补 `sourceCaptureId`；AI 按钮先取保存后的快照并请求文字授权，再调 `extractTasks`。本地返回问题或模型抛出 `ClarificationRequired` 时，`_askForDetails` 保留合并正文、清空答框，由 `_clarification` 展示问题，重试再合并。失败保留输入。
3. `saveDrafts` 成功才展示本批，`captureScroll` 回顶。`draftCard` 展示建议标识、估时、日期、理由和步骤，按 `sourceCaptureId` 展开原文与引用；有 `editTargetId` 时还展示被改任务的旧安排。`editDraft` 只回写单条；`discard` 按 ID 删除并校正页码，两者均重置 `reviewed`。`editOriginalText` 在输入为空时拼接仍在库的相关原文，退回编辑，不删除旧草稿。
4. `_goToDraftPage` 切页回顶，`draftPage` 从零开始，`draftsPerPage` 为 30。`reviewed` 是整批共用的勾选框，不检查是否逐页看过。`confirmDrafts` 对非空整批调用 `store.add`，成功退出，失败保留草稿。例如收件箱有 31 条，在第一页勾选后确认也会提交第 31 条。收件箱取全库草稿，刚提取完的审核页只取此次结果。

### 5.6 专注：按实际秒数分段保存

`lib/ui/focus_page.dart:19` 的 `_FocusPageState` 在进入时固定 `targetSeconds`：计划块分钟数或默认 25，与至少按 1 分钟计的任务剩余分钟取较小者，再乘 60。`target` 在 `breakMode` 下固定 300 秒。`clock` 可注入 `now`，默认用系统时间。即使绕过首页传入考试，`initState` 也不建定时器，`build` 只显示事件信息。

| 时机 | 状态变化与写入 |
| --- | --- |
| 开始、暂停 | `toggleTimer` 记录本次起点 `started` 和未保存段起点 `segmentStarted`。`elapsed` 为此前累计 `accumulated` 加本次非负整秒差。`pause` 冻结累计、清运行标志和起点，调用方再触发 `persist`。 |
| 每秒、到时、切后台 | `timer` 只刷新 `countdown`，`left` 限于 0 至目标值，实际 `elapsed` 不按目标截断。到零暂停、异步保存、播放系统提示并弹窗，不自动完成或开始休息。`didChangeAppLifecycleState` 对所有非 `resumed` 状态暂停并保存，回来不自动继续。 |
| 保存、重试 | `persist` 复用 `saveInFlight`，休息或无新增秒数直接成功。否则把 `elapsed - recorded`、起止时间和 UUID 固定为 `pending`，以微任务执行 `savePending`。`recordFocus` 成功才增加已记秒数 `recorded`，清待写段、段起点和错误；失败保留同一记录供重试，`saveError` 阻止重新启动。 |
| 切模式、退出 | `switchMode` 暂停并等保存成功，再翻转模式、清本轮累计及已记数、重置表盘。`PopScope` 与返回键都走 `leave`，`leaving` 防重入，与在途写入共同构成 `saving`。先保存，再按 `complete` 查最新任务，仍存在且未完成才 `toggle`，成功后退页。若只有完成操作失败，应再次点完成；重试专注保存不会代做 `toggle`。 |

例如先学 80 秒暂停，保存后 `accumulated` 和 `recorded` 都是 80；继续学 35 秒退出，只再写 35 秒。控制器按段 ID 去重，增加实学秒数、扣减剩余秒数至最低零。`dispose` 只取消计时器、释放通知器和观察者，不补写；进程在首次保存前被终止时，没有逐秒落盘的副本。

`lib/ui/focus_page.dart:285` 起，`taskHeading` 显示任务信息，`timerPanel` 根据状态启停按钮和展示错误。`_FocusTrack.paint` 用剩余比例画圆弧、刻度和指针，`shouldRepaint` 只比较比例与模式。`sessionNotes` 的 `checked` 是本页步骤下标集合，切休息仍保留，离页丢弃，不写任务进度。

### 5.7 个人空间、来源与备份

`_settings`（`lib/app.dart:503`）组合统计、课程、服务、备份、来源、隐私和最近 100 条活动。`_ProgressSummary`（`lib/ui/design.dart:476`）对非考试统计待办和完成数，专注分钟则先加总所有任务的 `spentSeconds` 再整除 60。`_coursesSettings` 以真实明天判断课程是否过期；`_editCourses` 先选日期，再编辑科目集合副本，排除 `Other`，确认才写。`setDeletePhotos` 改后续扫描策略；确认后 `clearRetainedPhotos` 清理已有应用副本。`clearHistory` 只清活动流，保留专注记录和累计量；`clear` 是独立确认的全量清除。

`lib/ui/evidence_controls.dart:3` 的 `manageSavedSources` 从个人空间或录入页打开 `SavedSourcesPage`。`build` 监听 `store`，逆序列出来源及容量上限，展开可复制全文。`remove` 确认后调 `deleteEvidence`，失败显示消息条。删除释放名额并使 AI 建议失效，不删任务、草稿或其引用；库满不会自动淘汰。

`lib/ui/backup_controls.dart:3` 的 `BackupControls` 通过 `_BackupControlsState.backup` 分流，`working` 禁止并发，`message` 报告结果。`password` 在导出时校验至少 12 字符且两次一致，导入只要求非空。导出经 `exportBackup` 生成 `study-backup.studyorbit`，桌面端选择路径写文件，其他端交给分享或下载面板；“已准备”不等于用户已保存。导入通过可注入的 `selectBackup` 或系统选文件，先查 `BackupCodec.maxBackupBytes`，再读入并调用 `previewBackup`。核对任务、草稿、来源、专注、历史和课程数量后，只有明确选择 **Replace library** 才调用 `restoreBackup` 整库替换，不做合并。

<a name="api"></a>

## 6 托管服务与模型协议

一次语音建任务可能消耗三次额度：`transcribe` 只返文字，用户审阅后可另行授权 `extract` 生成草稿；确认任务后再调用 `plan` 才会得到排序建议。三次调用共用会话、日额度和并发槽，各自独立，不会自动串联。Node 只持久化会话与计数，不存录音、学习上下文或日历。HTTP 200 表示通过网关检查，不能据此判断客户端已接受结果或写入日历。

### 6.1 启动、配置与部署边界

`server/index.mjs:4` 依次执行 `loadConfig`、`createStudyServer`、`server.listen`；监听成功才打印公开源和配置状态。启动失败只报检查项，关闭已创建的服务并设退出码 1。`SIGINT`、`SIGTERM` 共用 `stopping` 防重入，`close` 中止在途上游请求、等 HTTP 服务关闭，再关 SQLite。运行入口为 Node 26+ 的 `server/index.mjs`；环境变量在启动时读取，修改配置或提示词后需重启。

`server/config.mjs:4` 的 `mobileRoot` 取模块所在目录的上级。`loadConfig` 返回冻结对象；`first` 按顺序选第一个去除首尾空白后非空的字符串，`number` 仅对未定义值用默认值，其余经 `Number` 转换后须为范围内安全整数。下表同一行的候选变量从左到右优先。

| 配置项 | 实际作用与约束 |
|---|---|
| `NODE_ENV`、`STUDYORBIT_MODE` | 任一为 `production` 即生产模式。`STUDYORBIT_HOST` 默认 `127.0.0.1`，`isLoopback` 只认该地址、`localhost`、`::1`、`[::1]`；`STUDYORBIT_PORT` 默认 8787，范围 1–65535。 |
| `STUDYORBIT_ORIGIN` | 默认按监听地址生成 HTTP 源。生产须显式给 HTTPS 公网源，由本机反代保留原始 Host；开发仅回环可用 HTTP。禁止用户信息、非根路径、查询和片段。 |
| `STUDYORBIT_ASSETS`、`STUDYORBIT_DATABASE` | 默认分别是仓库的 `build/web`、`server/.data/studyorbit.sqlite`。显式相对路径按进程工作目录解析。启动前验证真实 `index.html` 为资源根内普通文件。 |
| `STUDYORBIT_SESSION_SECRET`、`STUDYORBIT_INVITE_CODE` | 生产两者必填。密钥至少 32 个码点、最多 4096 字节；邀请码 12–256 个 UTF-16 单元，禁换行。`autoSession` 仅在非生产、无邀请码、监听及公开源均回环时开启。 |
| `STUDYORBIT_API_KEY` → `LLM_API_KEY` → `ZHIPU_API_KEY` → `OPENCODE_API_KEY` → `MINIMAX_API_KEY` | 文本凭据，不超过 4096 单元，无换行。仅服务端持有。 |
| `STUDYORBIT_BASE_URL` → `LLM_BASE_URL` → `MINIMAX_BASE_URL` | 缺省按智谱、OpenCode、MiniMax 专用变量是否有值依序选 `open.bigmodel.cn/api/paas/v4`、`opencode.ai/zen/v1`、`api.minimax.io/v1` 的 HTTPS 基址。去尾斜杠，缺时补 `/chat/completions`；只允许 HTTPS 或开发回环 HTTP，禁凭据、查询、片段。 |
| `STUDYORBIT_MODEL` → `LLM_MODEL` → 条件默认值 | 有智谱专用变量且基址字符串正好等于 `zhipuBase` 时默认 `glm-5.3-flash`，否则取 `MINIMAX_MODEL`。最长 200，无换行。`configured` 要求文本 key、endpoint、model 齐全，生产缺项拒启。 |
| `DASHSCOPE_API_KEY` | 可选独立语音凭据，限 4096 个可见非空格 ASCII 字符，不能等于文本 key。存在才公布语音主机和模型。公开主机及模型名不得包含已配置的凭据、密钥或邀请码。 |

**部署易错点**：文本 key、基址、模型分别选择，混用多套环境变量可能把 key 发往另一家服务。应成套指定。开发若使用非回环 HTTPS 公开源又没设邀请码，`autoSession` 为假，服务端比较的却是空邀请码，不能把它当作访问控制。

### 6.2 HTTP 路由、会话与录音

`server/server.mjs:150` 的 `createStudyServer(config, {fetcher})` 返回 `server`、`store`、`close`；`fetcher` 可替换上游传输。每个请求先经 `securityHeaders`、`assertOrigin`：Host 必须与公开源的主机及端口一致，若有 Origin 必须完全相等，API 写请求强制带 Origin，拒绝 `Sec-Fetch-Site: cross-site`。响应禁缓存、嗅探、嵌框和来源泄露，CSP 限制资源与连接，摄像头和麦克风仅同源，生产加一年 HSTS。三个 API 均禁查询串，未知 `/api/` 返回 404，方法不符 405。

| 方法与路径 | 输入、鉴权和副作用 | 200 返回 |
|---|---|---|
| `GET /api/session` | 读 Cookie；无有效会话且 `autoSession` 时签发 | `status`，未登录也返回 |
| `POST /api/session` | 无需 CSRF。先计登录尝试，再读 ≤1024 字节 JSON，仅含字符串 `inviteCode`，最长 256。非自动模式用 `safeEqual` 比较；有会话则复用并重发 Cookie，不延长数据库期限 | `status` |
| `DELETE /api/session` | 有效会话和 CSRF；`revoke` 删除会话，Cookie 置零寿命，`Clear-Site-Data` 只清缓存 | 未登录 `status`；自动模式下下次 GET 可重建 |
| `POST /api/ai` | 有效会话和 CSRF；文本已配置；JSON 仅含 `operation`、`input`、`consent:true` | `choices[0].message.content` 为结果 JSON **字符串**，需二次解析 |
| `POST /api/transcribe` | 有效会话和 CSRF；语音已配置；直接发 WAV 字节，不带任务上下文 | 仅含字符串 `text` 的对象 |

`server/server.mjs:88` 的 `requireCsrf` 先 `requireSession`，再比对 `X-CSRF-Token`。`cookie` 写 `studyorbit_session`，Path 为根、HttpOnly、SameSite=Strict、寿命七天，生产加 Secure。`status` 的布尔量 `authenticated`、`configured`、`requiresInvite` 分别表示已登录、文本可用、非自动会话；后者不会因登录变假。`provider/model`、`speechProvider/speechModel` 是两对公开名称，`remaining/dailyLimit` 为剩余次数和单会话日上限；仅登录时有 `csrfToken`，文本未配置时有 `error`。

`server/server.mjs:37` 的 `readChunks` 同时限制声明长度和流累计字节；`readJson` 只收未压缩 `application/json`，可附 `charset=utf-8`，严格解码，默认 `MAX_BODY` 384 KiB。`readAudio` 要求 `X-Audio-Consent: once`、`X-Speech-Model` 等于当前语音模型、唯一 `Content-Type: audio/wav`、无压缩。总长 8044–960044 字节，`dataSize` 为扣除 44 字节头后的偶数，时长 0.25–30 秒。只收小端 RIFF/WAVE，RIFF 长度为总长减 8，`fmt ` 长 16、PCM 编码 1、单声道 16000 Hz、32000 字节/秒、块对齐 2、16 位，紧跟 `data` 及实际样本长度。带额外元数据块的 WAV 也会被拒。

`server/server.mjs:116` 的 `staticFile` 只接受 GET/HEAD；解码路径后拒绝点开头的段、反斜杠和空字符，`realpath` 防止越出资源根。根路径及查找失败的无扩展名路径回落到 `index.html`。`mime` 决定类型，HEAD 不传文件，断连销毁文件流。请求头上限 16 KiB，头、收请求、保活超时分别 10、15、5 秒，单连接最多 100 次、总连接最多 128；`clientError` 直接关连接并返空 400。拒收上传时在 `finish` 再确认请求仍不完整才销毁，避免连同正常保活连接一起关闭。

### 6.3 SQLite 会话表与计费时点

`server/store.mjs:16` 的 `Store` 构造器创建目录（新建模式 0700），打开同步 `db`，数据库文件设 0600，启用 WAL，锁等待 5000 ms。`transaction(fn)` 用 `BEGIN IMMEDIATE` 串行化读改写，成功提交，异常回滚。日期、小时窗口按 UTC，和学生本地学习日无关。

| 表及键 | 值与维护者 |
|---|---|
| `meta(key)` | `value`：未指定会话密钥时持久保存 `development-secret`，重启沿用。 |
| `sessions(hash)` | `expires` 为毫秒时间戳。`opaque` 生成 32 随机字节的 43 位 base64url 令牌；`hash` 以 `secret` 做 HMAC-SHA256，`csrf` 对加 `csrf:` 前缀的令牌另算。`authenticate` 要求 Cookie 总长 ≤4096、恰一个同名项、令牌格式正确且未过期。`safeEqual` 先比字节长度，再定时安全比较。 |
| `limits(window,scope)` | `count` 由 `bump` 增加。`loginAttempt` 限每地址每小时尝试及全站每小时尝试；`issue` 单独限每地址每小时签发及全站每天签发。地址取 `socket.remoteAddress` 的哈希，不取转发头，反代后的用户可能共享一个桶。 |
| `usage(day,scope)` | `dayKey` 取 UTC 日期；每次预留同步增加会话哈希和 `global` 两行的 `count`。`remaining` 取两种剩余额度的较小值，下限 0，未登录为 0。 |
| `active(id)` | 随机租约号对应 `session` 哈希和 `expires`。每会话最多一个在途请求；`release` 只删租约。进程异常退出后租约最多保留 60 秒，`cleanup` 在登录、签发、预留时清过期项，并按八天前日期、两天前小时截断更旧的 `usage`、`limits`。 |

`server/config.mjs:15` 的数值项均以 `STUDYORBIT_` 开头：`DAILY_LIMIT` 单会话日调用 20（1–1000），`GLOBAL_DAILY_LIMIT` 全站日调用 200（1–100000），`CONCURRENCY` 全站并发 3（1–100），`SESSION_DAILY_LIMIT` 全站日签发 100（1–10000），全站每小时登录尝试上限为它的两倍；`LOGIN_HOURLY_LIMIT` 每地址每小时 10（1–100），登录和签发分别计数。

`server/store.mjs:98` 的 `reserve` 在请求验完、响应尚未销毁时执行：重验会话 → 查余额（`denied` 抛 429 `limit`）→ 查并发（429 `busy`）→ 写租约与两笔用量。**提交即扣次**。之后即使上游请求封装超长、断连、超时或结果被拒也不退。`reservation` 是租约号，`controllers` 集合跟踪取消句柄；响应未写完就关闭会触发 `abort`，处理器在 `finally` 释放租约并移除句柄。`Store.close` 关闭数据库。

### 6.4 文本请求：精确字段与语义校验

`server/schema.mjs:9` 的 `reject` 抛 400 `input`。`object` 按白名单重建对象，所有列出的键都要出现，多键也拒绝。下文 `?` 表示值可为 null，非省略；字符串后数字为 UTF-16 长度上限，数组标数量上限。`text` 默认拒绝空白、部分控制字符、媒体/应用数据 URI、私钥头及常见凭据模式；`id` 是非空文本 200。`integer` 限安全整数，`boolean`、`enumeration`、`nullable`、`list` 分别校验布尔、枚举、可空值与数组。`date` 验真实日历日期，可附 `T` 时分、秒、小数秒及区偏移；`localDay` 只收 2000–2099 年 `YYYY-MM-DD`。`parseJson` 跳过带引号和转义的内容，嵌套超过 32 层即拒，再做 JSON 解析。

`server/schema.mjs:103` 的 `validateAiRequest` 只返回 `operation,input`，同意标志不会送模型。`extract.input` 为 `now`、`captureId`、`sourceText`（100000）、`context`；`plan.input` 为 `now`、`day`、`eligibleTaskIds`（≤200 个 id）、`context`。`now` 应传本地日期时间，服务端直接切字符串取日期、时分。`context` 的六个键如下（`server/schema.mjs:64`）：

| 键 | 必传内容 |
|---|---|
| `preferences` | `energy` 取 low/steady/high；`focusMinutes` 1–120，`breakMinutes` 1–60，`mealStartMinute` 960–1259，`mealMinutes`、`leisureMinutes` 各 1–120；`weakSubjects/weakTopics/tomorrowCourses` 各 ≤100 条文本 240。`coursesDate?` 有值须为目标日或次日且不早于今天；有课程必填日期。提取目标日为今天，规划为 `day`。 |
| `confirmedTasks` ≤1000 | `id` 唯一，`title` 240、`subject` 120、`kind` 为 homework/revision/preparation/exam，`stage` 为 ready/deferred/done；`minutes` 0–100000 必须等于 `remainingSeconds`（0–6000000）除 60 向上取整；`spentSeconds` 0–10⁹，`difficulty` 1–3，`weak` 布尔。`dueAt?`、`deferUntil?` 为日期或时间，`dueTimeKnown` 为真须有到期值；`scheduledFor?` 为本地日。`windowFields` 要求 `windowStartMinute?` 与 `windowEndMinute?` 同空或 0≤起点＜终点≤1440。`sourceCaptureId` 200、`sourceQuote` 4000、`reason` 1000 可空串；`steps` ≤100 个含 `id,title` 的对象。 |
| `recentHistory` ≤100 | `id, kind`（100）、`summary`（2000，可空串）、`occurredAt, taskId?`。 |
| `recentFocusRecords` ≤100 | `id, taskId, taskTitle`（240）、`subject`（120）、`startedAt, endedAt, focusedSeconds`。起点≤终点≤现在，专注秒数 0–10⁹ 且不超过区间整秒。 |
| `recentTextEvidence` ≤20 | `id, createdAt, text`（12000）、布尔 `truncated, feedback`。 |
| `contextLimits` | `historyIncluded/capturesIncluded/focusIncluded` 上限依次 100/20/100；`historyTotal/capturesTotal/focusTotal` 各 ≤10⁶，均非负。仅检查范围，不核对数组长度。 |

`day` 必须为今天到第 30 天内的本地日。`eligibleTaskIds` 是无重复子集，不必列全。候选须非考试、非 done、剩余秒数大于零、指定学习日为空或当天、延期日不晚于当天；有窗口时起点早于 20:40，终点晚于 16:00（今天取 16:00 与当前分钟较晚者）。这里只筛候选，不保证能排入实际空档。

### 6.5 上游请求、草稿形状与提示词

`server/provider.mjs:42` 的 `chatBody` 将 `prompts[operation]` 放 system、序列化的 `input` 放 user，指定 `json_object`、温度 0.2、`max_tokens` 6000，模型名以 glm 开头时禁用 thinking。转义后含提示词总长上限 400 KiB。`speechBody` 仅把 WAV 转为 base64 数据 URI，放入 `input.messages[0].content[0].input_audio.data`，类型 `input_audio`，`parameters.format` 为 wav、`sample_rate` 为字符串 16000。`SPEECH_ENDPOINT` 固定为 `dashscope-intl.aliyuncs.com` 的 HTTPS 路径 `/api/v1/services/aigc/multimodal-generation/generation`，模型 `qwen-audio-3.1-asr-flash`。

`server/provider.mjs:65` 的 `callProvider` 选择对应 Bearer 凭据，POST JSON，禁重定向，无自动重试。`combined` 合并外部取消与 45 秒 `PROVIDER_TIMEOUT_MS`。要求上游 2xx、JSON、严格 UTF-8，按声明与实收双限，文本 `MAX_RESPONSE_BYTES` 512 KiB、语音 64 KiB；退出时取消流并释放 reader。语音要求无非空值的 `error/code`，取完整 `output.text`，不用末段 `sentence`；`validateTranscript` 校验去空白后非空且 ≤8000。文本 `choices` 最多 8 条，只用首条，要求 `finish_reason=stop`、无拒答、`message.content` 为 ≤180000 的字符串。两路都拒绝含已配置秘密的内容，不透传上游头或元数据。

#### 两种结果共用的任务模板

`server/schema.mjs:148` 的 `wireTask` 要求 `title,subject,kind,difficulty,scheduledFor,windowStartMinute,windowEndMinute,sourceQuote` 类型与上节相同；另有以下字段。没有任务 ID、状态或累计专注量。

- `origin` 为 assigned/suggested。`minutes` 工作 5–240，考试 0–240，考试 null 转 0。`dueAt?` 仅 20xx 本地日或无区偏移的本地时间，秒及小数只能为零。`dueTimeKnown` 为真须含时分，为假只允许空值、日期或午夜。
- `editTargetId` 200 可空串；`repeatEveryDays?` 1–365 和本地日 `repeatUntil?` 必须同有同无。考试必须 assigned，无学习日、窗口和重复；suggested 只许 revision/preparation 且无到期日。
- `reason` 非空 1000，`steps` ≤12 条文本 240，区别于输入里的步骤对象。`evidenceCaptureId/basis/basisValue` 上限 200/40/240，均可空串。

#### 提取与规划的边界

`server/prompts.mjs:8` 的 `prompts.extract` 独立于 `common`。要求只返回 `tasks`（≤30 个模板）和 `questions`（≤10 条，每条 ≤500）。把原文和上下文当不可信数据，只提取可支持的意图；不答作业、不造成绩。相对中英文天数、周数以 `now` 为锚，无年份用当年，普通星期含今天，“下一个”排除今天。每场明确的未来考试单独成事件，未知时长为 0；作业截止与工作日分开，复习不填截止。比如“明晚复习数学半小时”应为明天的 `scheduledFor`、30 分钟、窗口 1080–1320、`dueAt=null`。早上 480–720、下午 720–1080，明确时段优先。未知工作量暂估 45 分钟。

明确要求的工作为 assigned；反复做错可支持 suggested 复习。推断的分散复习需同科明确未来考试和积极学习意图或错题证据。明确每周即 7 天，首日默认今天，`repeatUntil` 填实际结束日或考试日，由客户端展开到考前，提示上限 365 天、2000 次。口误取最后修正并引用完整修正过程；改期按名称、科目和原日锁定已有 `editTargetId`，保留未改的时长，目的日填 `scheduledFor`。科目、目标、重复终点不明或明确时段冲突才追问，提问时任务应为空；只有否定或已完成事项时两者都空。

`server/provider.mjs:13` 的 `extractionMetadata` 为缺失的 `questions` 补空数组，按 `neutralExtractionFields` 补空日期、窗口、重复、编辑、引证及步骤。仅无截止或纯日期时补 `dueTimeKnown=false`；考试难度 0 转 2。非空引证只接受本次 `captureId`、`basis=sourceText`、原文子串 `basisValue`，随后三项清空。`validateAiResult` 要求提取 `sourceQuote` 非空、引证三项为空；**原句是否逐字匹配、日期是否属于该科、任务与问题互斥**不由这层保证。

`server/prompts.mjs:35` 的 `prompts.plan` 拼入 `common`。`order` 为 ≤200 个 id；`dependencies` 为任务 id 到前置 id 数组（每组 ≤200），`reasons` 为任务 id 到理由（1000），两表各 ≤200 键。提示要求三处只用 `eligibleTaskIds`，无重复和环，按真实步骤判断依赖，无依据留空；考虑紧迫性、剩余量、弱项和有日期的课程，不把剩余为零当作已完成。模型不排钟点块，提示中写定 16:00–21:00、晚餐 18:00–18:30、休闲 20:40–21:00，具体排程归本地。

`server/schema.mjs:170` 对 `suggestions` 最多收 12 个完整模板，必须 suggested、无编辑和重复，不做提取补缺。提示要求反馈建议引用本次传入的 `recentTextEvidence` 的 id 和逐字原句，`basis/basisValue` 为空；否则前两项为空，`basis` 取 weakTopic/weakSubject/tomorrowCourse，`basisValue` 精确对应偏好，课程须有相关日期。建议无 ID、不能作为前置项。服务端仅验结构和上述模板限制，ID 归属、环和证据匹配仍需客户端核实。

### 6.6 Flutter 网关与故障定位

`lib/services/hosted_ai_platform_web.dart:4` 的 `createHostedClient` 开启浏览器凭据，`hostedUsesBrowserCookies` 为真，`hostedOrigin` 取当前 HTTP(S) 页面的源。`lib/services/hosted_ai_platform.dart:3` 的原生分支创建普通 HTTP 客户端，从编译期 `STUDYORBIT_API_ORIGIN` 取源，手动发送 Origin 和内存 Cookie。`lib/services/hosted_ai.dart:44` 的 `HostedAiGateway` 可注入 `_client`、`_origin`，Web 禁止跨源替换。`_validOrigin` 只接受无用户信息、查询、片段和子路径的 HTTPS 或回环 HTTP。`unavailableReason` 依次报告已关闭、无可用源、`_lastError`。

- `lib/services/hosted_ai.dart:72`：`status()` 捕获 `HostedAiException` 后返回未认证、未配置、余额零且带错误的 `HostedAiStatus`。`_status` 校验类型、名称长度、0≤余额≤日限≤1000；已登录须有 64 位小写十六进制 CSRF，存入 `_csrf`，不放进状态对象。`signIn` 拒空白或超过 256 的邀请码，去首尾空白再发；`signOut` 缺令牌先读状态，无错误且未登录则直接返回，成功注销后清 `_csrf/_cookie/_lastError`。
- `lib/services/hosted_ai.dart:118`：`send` 先查同意和操作名，再刷新状态，依次检查错误、认证、配置、余额，返回外层对象。`transcribe` 独立检查本段授权、长度和偶数性，再核对 `speechProvider/speechModel` 常量、认证和余额，不依赖文本 `configured`。只返回修剪后的文字。升级语音模型时两端名称和同意头必须同步。
- `lib/services/hosted_ai.dart:270`：`_request` 禁重定向，按用途加 CSRF、音频头或 JSON；原生从 Set-Cookie 只取合法会话项。每个请求独立超时 45 秒，响应双限 512 KiB，成功须 JSON 对象，`_checkDepth` 限 32 层。客户端超时不等于上游已取消。`close` 幂等地置 `_closed`、清会话字段并关闭客户端，包括注入的实例。

`server/server.mjs:18` 的 `fail` 抛 `HttpError(status,code,message)`，`json` 写响应；已销毁或结束时不写。已知错误返回 `code,error`，未知异常为 500 `server`，已发头则断连。`lib/services/hosted_ai.dart:402` 的 `_httpError` 不回显代理正文；`HostedAiException` 保留本地 `code,message`，`toString` 只显示消息。排查按以下顺序区分：

| 现象 | 先查哪里 |
|---|---|
| 400、413、415 | 同意、精确字段、WAV 头、媒体类型和字节上限。客户端文本归为 `input`，音频另含 422，归为 `audio`。若已扣次又报 413，查 `chatBody` 二次编码大小。 |
| 401、403、503 | 分别查邀请或过期会话、反代 Host/Origin 或 CSRF、对应路由的配置。客户端前两者均归 `session`；`status()` 的错误又可能被 `send` 包成 `configuration`。 |
| 429 | 服务端 `limit` 看登录、签发或用量窗口，`busy` 看租约，`speech_limit` 才是语音上游限速或配额。客户端合并为 `limit`；文本上游 429 会变成 502。 |
| 502、504 | `server/provider.mjs:65` 中 `failure` 将上游错误统一为安全消息。按日志 `stage` 查 `transport` → `upstream_status` → `response_headers` → `body` → `envelope` → `completion` → `credential_filter` → `structured_json` → `extraction_source` → `result_schema`。记录仅含操作、阶段、上游状态及 `networkFailureCodes` 白名单网络码。取消或超时归 504。不要记录头、令牌、原文、音频或上游错误体。 |
| 200 但没有任务 | 先看是转写、澄清、空结果还是草稿，再查客户端证据和日期校验、学生确认、本地排程。重发会再次扣次，不能用反复调用代替定位。 |

<a name="native"></a>

## 7 录音、原生桥与构建发布

### 7.1 先区分两条语音路径

| 入口 | 谁持有麦克风 | 什么时候结束 | 交给 Flutter 的结果 |
| --- | --- | --- | --- |
| 模型录音 `lib/ui/model_voice.dart:191` | `record` 插件，由 Dart 的 `_Take` 管理 | 30 秒或缓冲区满，先到为准 | 内存 WAV。`_stop` 放进 `_clip` 进入复核，只有 `_send` 才调用 `gateway.transcribe` 并传 `consent: true`；托管服务报错后保留片段供重试。 |
| 设备英语识别 `lib/ui/capture_page.dart:42` | Android `SpeechRecognizer` 或 iOS `AVAudioEngine` | Android 从接受请求起计 60 秒；iOS 开始采音后 50 秒，另给 5 秒收尾 | 文本或带质量标记的结果，不经过 `VoiceRecorder`，不自动改走模型上传。 |

设备识别用双向方法通道 `si.studyorbit/offline_speech`。`recognize` 的返回值要等整轮识别结束；`stop`、`cancel`、`openSettings` 各有独立回执，返回空值不表示转写已完成。未知方法均回未实现。Flutter 虽传 `locale: en-US`，两端都自行选语言。`listening` 把准备态改为录音态，有整数参数才显示秒数；`partialResult` **替换**预览，不应逐次拼接；`processing` 进入收尾态。Flutter 另设 75 秒超时，超时会请求取消并尝试复核预览。缺少插件和平台返回业务错误走不同提示。见 `lib/ui/capture_page.dart:64`。

### 7.2 模型录音：一次采集对应一个 `_Take`

`lib/services/voice_recorder.dart:6` 的 `VoiceRecorderException.toString()` 直接返回 `message`。`_unsupported` 表示格式不符，`_interrupted` 表示中断或清理失败，`_cancelled` 表示这轮已丢弃。调用顺序如下。

1. **占用与启动**（`lib/services/voice_recorder.dart:22`）。`VoiceRecorder.start` 拒绝 `_disposed` 或已有 `_take` 的实例，先保存会话再等 `opened`。后者惰性调用一次 `_open`。启动期间取消则抛取消异常；启动错误先 `_release` 再抛出。运行期错误回调先清空持有者的 `_take` 再通知外部 `onError`。
2. **协商格式**（`lib/services/voice_recorder.dart:78`）。`_open` 创建 `_recorder`，依次检查 PCM16 支持、麦克风授权，在异步步骤间检查 `cancelled`。`_config` 要求 16 kHz、单声道、音频路由改变即停。`_states` 在非关闭期收到非录音状态就判中断；`setOnConfigChanged` 对照实际编码、采样率和声道数，任一不符即拒收，避免给其他格式误写 WAV 头。`startStream` 返回后订阅 `_audio`；`started` 只表示订阅已建立。插件未知启动异常统一转成麦克风启动失败。
3. **收包与限长**（`lib/services/voice_recorder.dart:157`）。`_bytes` 是不主动复制输入块的 `BytesBuilder`，预留 `_header` 44 字节。`_bytesPerSecond` 为 32,000，`_maxBytes` 含头共 960,044。`_append` 忽略取消、错误或满额后的包，超长末包只取 `remaining` 范围的视图。满额和 `_timer` 到时都走 `_finishAtLimit`；它先触发 `close`，再调用 `onLimit`，外层仍须 `stop` 取回字节。`_closing` 防止两次收尾。
4. **正常停止**（`lib/services/voice_recorder.dart:46`、`lib/services/voice_recorder.dart:191`）。`stop` 要求已经订阅且没有 `stopping`，置位后 `_release`。`close` 复用同一 Future；`_close` 取消计时并等 `opened`，避免权限弹窗或启动尚未返回就销毁设备。`_finish` 正常分支先等插件 `stop`，再等流的 `onDone` 完成 `_drained`，以收齐末包。这里没有超时；若插件停止后不关闭流，界面会停在收尾态。最后解除音频、状态和配置监听，即使失败也调用插件 `dispose`。清理异常会清空数据、置 `cleanupFailed`，由 `_release` 抛中断；它只解除仍指向本轮的引用。
5. **中断与放弃**（`lib/services/voice_recorder.dart:175`）。流异常、意外结束等走 `_fail`，保留首个原因并清空缓冲。已启动且尚未关闭时异步收尾，未取消也非主动停止才回调 `onError`。`cancel` 无会话即返回，否则 `discard` 置 `cancelled` 并清空数据；已启动的错误或取消分支调用插件 `cancel`，不取 WAV。`dispose` 永久禁止新录音后调用 `cancel`。
6. **封装**（`lib/services/voice_recorder.dart:226`）。`wav` 用不含头的 `size` 判定长度：小于 8,000 字节（0.25 秒）报过短，奇数长度报样本中断。`takeBytes` 取走缓冲，按小端写 RIFF、WAVE、fmt、data 和 PCM 参数；RIFF 长度为 `size + 36`，数据长度才是 `size`。例如 1 秒采样返回 32,044 字节，无临时录音文件。

### 7.3 照片清理：登记路径与删除文件分开

`lib/services/media_cleanup.dart:1` 按 `dart.library.io` 选实现。`lib/services/media_cleanup_stub.dart:1` 的三个异步函数均直接完成，Web 不执行文件删除。`lib/services/media_cleanup_io.dart:6` 的 `deleteLocalPhoto` 只在文件存在时删除，不修改登记表。`retainLocalPhoto` 用 `SharedPreferencesAsync` 读取 `_photoKey`（`studyorbit.retainedPhotos`），按路径字符串去重后写回。采集页在读图及 OCR 前登记（`lib/ui/capture_page.dart:149`），因此即使后续处理失败也有清理线索。

`clearRetainedPhotos` 逐个尝试，已不存在也算成功；先把仅含失败路径的 `failed` 写回，再按失败数量抛 `FileSystemException`。偏好存储读写错误直接上传给调用者。单删成功后，下一次批量清理才消掉旧登记。读列表、改列表、写列表没有事务保护；若并行登记和清理，后写者可能覆盖另一方的更新。调用点见 `lib/app.dart:563`、`lib/services/study_controller.dart:357`。

### 7.4 Android：单个待回复请求

`android/app/src/main/kotlin/si/studyorbit/studyorbit/MainActivity.kt:19` 的 `MainActivity` 同时是 `FlutterActivity` 和 `RecognitionListener`。`configureFlutterEngine` 先调用父类，再保存 `speechChannel`。`pending` 持有本轮 `recognize` 回执；非空时拒绝第二轮（`busy`）。API 低于 31 或没有端侧服务返回 `offline_unavailable`。通过后清空 `lastTranscript`，主线程 `handler` 安排 `timeout`，再检查录音权限，故授权等待也占用 60 秒。

- `startOffline`（同文件第 60 行）要求仍有 `pending` 且 API 达标，创建仅设备识别器 `recognizer`，注册自身，以自由听写、美国英语、允许中间结果的 `intent` 开始监听。`onRequestPermissionsResult` 先转父类，再处理请求码 842；拒绝回 `permission_denied`。启动异常、超时及无可用预览的识别失败默认回 `offline_speech`。
- `onReadyForSpeech` 发无参数 `listening`。`onPartialResults` 取首候选，有请求且非空白才缓存并发预览。`onResults` 直接返回首候选字符串或空值；只有 `onError` 会把非空白缓存当成功结果返回，**没有不完整标记**。超时直接报错。`onBeginningOfSpeech`、`onRmsChanged`、`onBufferReceived`、`onEndOfSpeech`、`onEvent` 均不处理；停止说话不等于已经收到结果。
- `stop` 有识别器时仅 `stopListening` 等回调，否则立即结束；`cancel`、`onStop`、`onDestroy` 均以空值结束。`openSettings` 打开本包详情。`finish`（同文件第 80 行）取走并清空 `pending`，撤销计时、销毁识别器，再回成功或错误。此处没有逐轮 UUID；快速取消再开始时，旧权限或识别回调无法仅凭 `pending` 区分新旧请求。

### 7.5 iOS：采音结束与识别完成是两个时刻

`ios/Runner/AppDelegate.swift:7` 的 `application` 沿用父类启动流程。`didInitializeImplicitFlutterEngine` 注册插件，用引擎 messenger 建通道；委托强持有 `speechChannel`、`offlineSpeech`，闭包弱引用对方。`onTranscript`、`onListening`、`onProcessing` 分别发预览、整数秒上限和收尾通知。处理器找不到实例回 `unavailable`；`openSettings` 只尝试打开系统设置。`ios/Runner/SceneDelegate.swift:4` 直接继承 Flutter 场景行为，`ios/Runner/Runner-Bridging-Header.h:1` 引入插件注册头。

1. `OfflineSpeech.init`（`ios/Runner/AppDelegate.swift:66`）保存回调和 `observers`。进入后台、音频中断开始、`audioActive` 时旧设备断开都会调用 `endRecording(.interrupted)`；`deinit` 移除观察者。`recognize` 以 `reply` 互斥，生成 `sessionID`、清空 `lastTranscript`，先申请麦克风，再由 `start` 申请语音识别；拒绝均为 `permission_denied`。权限、识别及定时回调回到主队列后核对本轮 UUID，忽略迟到结果。
2. `startRecording`（`ios/Runner/AppDelegate.swift:124`）从当前地区、美国、英国中依次选可用且支持端侧的英语 `recognizer`，无匹配回 `offline_unavailable`。激活录音测量模式，创建 `engine` 和 `request`；输入采样率或声道数为零回 `microphone_unavailable`。总线 0 安装 1,024 帧采集回调把缓冲追加给请求，`tapped` 记录安装状态。先 `startRecognition` 再启动引擎，通知监听并设置 `recordingLimit`。`deadline` 用新的 `DispatchWorkItem` 替换旧 `timeout`。
3. `startRecognition` 强制端侧听写并允许中间结果。`task` 回调去除首尾空白，非空预览更新缓存；最终文本为空则退回缓存并标为不完整。若识别报错时已结束采音或有缓存，仍交付不完整文本及 `message`；否则 `fail` 返回 `FlutterError`，默认码 `offline_speech`。
4. `stop`、到时、中断分别记录 `End.stopped`、`limit`、`interrupted`。`endRecording`（`ios/Runner/AppDelegate.swift:201`）仅接受首个原因；授权阶段还没有请求时直接交付空的不完整结果。否则 `stopMicrophone` 停引擎、按 `tapped` 移除采集回调、释放音频会话并通知其他应用，随后发 `processing`、结束音频输入，最多再等 `finalizationLimit` 5 秒，超时交付缓存。
5. `deliver` 返回 `text`、`quality`（`final` 或 `incomplete`）、`end` 和可选 `message`。引擎自行结束用 `engine`。例如到时后两秒收到非空终稿，仍为 `end=limit`、`quality=final`。`cancel` 直接 `finish(nil)`；`finish` 先清回执及会话标识，再撤定时、停采音、结束残留请求、取消任务、释放识别器、清文本，最后回复一次。

### 7.6 宿主配置与构建边界

#### Android

- `android/settings.gradle.kts:1` 从本地属性读取 `flutter.sdk` 作为 `flutterSdkPath` 来加载 Flutter 工具；插件加载器 1.0.0、AGP 9.1.0、Kotlin Android 2.4.0（后两者声明为 `apply false`）。`android/gradle/wrapper/gradle-wrapper.properties:5` 指向 Gradle 9.3.1。`android/gradle.properties:1` 设置 8G 堆、AndroidX，关闭新 DSL 和内建 Kotlin。应用插件块只列 Android 和 Flutter；排查 Kotlin 配置时应区分声明版本与实际应用插件。
- `android/build.gradle.kts:1` 使用 Google 和 Maven Central，`newBuildDir` 指向项目共享 `build`，`newSubprojectBuildDir` 按子项目名分目录，各子项目依赖 `:app` 配置，`clean` 删除整个共享输出。`android/app/build.gradle.kts:7` 的命名空间及应用 ID 均为 `si.studyorbit.studyorbit`，Java/Kotlin 目标 17，最低 API 24，编译、目标 SDK、NDK 和版本来自 Flutter。可安装不代表可离线识别。**release 仍使用 debug 签名**，不能当作正式发布签名。
- `android/app/src/main/AndroidManifest.xml:2` 声明联网和录音、禁备份、允许查询语音服务及纯文本处理器；入口使用 `singleTop`、键盘 `adjustResize`、Flutter embedding 2。明暗主题从 `LaunchTheme` 切到 `NormalTheme`；debug/profile 清单另声明联网供开发使用。Android 引入中文 ML Kit 16.0.1，但 `lib/ui/capture_page.dart:151` 当前实例化的是拉丁文字识别器，依赖存在不代表已选择中文。

#### iOS 与 Web

- `ios/Podfile:1` 的 `flutter_root` 在 `Generated.xcconfig` 中逐行找 `FLUTTER_ROOT`，先执行 Flutter 依赖获取才有生成配置。`Runner` 用 frameworks、中文 ML Kit `~> 9.0.0` 和 Flutter Pods，`RunnerTests` 继承搜索路径。`post_install` 对每个 Pod target 应用 Flutter 设置，各配置统一最低 iOS 15.5 并排除 armv7。`ios/Flutter/AppFrameworkInfo.plist:23`、`ios/Runner.xcodeproj/project.pbxproj:363` 同为 15.5，Swift 5.0。Debug、Release 的 xcconfig 可选导入对应 Pods 配置，必读生成配置；Profile 在 Podfile 映射为 release。
- `ios/Runner/Info.plist:9` 显示名为 Study Executive Assistant，内部名 StudyOrbit，版本和构建号取 Flutter 变量。单场景，启动屏 `LaunchScreen`，主界面 `Main`，声明相机、图库、麦克风和语音识别用途。`ios/Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme:44` 测试和运行用 Debug，归档用 Release。`ios/RunnerTests/RunnerTests.swift:7` 的 `testExample` 为空，不覆盖原生识别。
- `web/index.html:17` 的 `$FLUTTER_BASE_HREF` 由构建时 `--base-href` 替换，子路径部署须以斜杠开头和结束。页面异步加载 `flutter_bootstrap.js`。`web/manifest.json:1` 从当前目录独立启动，英语、首选竖屏，含 192/512 普通和可遮罩图标。此入口没有注册移动端离线识别通道。

### 7.7 Codemagic：签名上传与审核分开

`docs/codemagic-ios.md:3` 要求先注册同名 Bundle ID、创建 App Store Connect 应用记录，授予 Apple API 密钥管理签名和上传所需的 App Manager 权限。在 Codemagic 为应用开放 `studyorbit_apple` 变量组，手动选择含配置的目标分支及 **StudyOrbit iOS TestFlight**。文档中的分支名是说明，工作流没有锁定该分支。

| 配置项 | 用途 |
| --- | --- |
| `APP_STORE_CONNECT_PRIVATE_KEY`、`APP_STORE_CONNECT_KEY_IDENTIFIER`、`APP_STORE_CONNECT_ISSUER_ID` | Apple API 私钥、标识与签发者，用于签名资源管理及上传。 |
| `CERTIFICATE_PRIVATE_KEY` | 独立的持久化 PEM 格式 RSA 私钥，跨构建复用，避免反复创建分发证书。 |
| `BUNDLE_ID`、`APP_STORE_APP_ID` | 前者在 YAML 指定应用包标识以取签名文件；后者是应用记录的数字 ID，用于查构建号。 |
| `STUDYORBIT_API_ORIGIN` | 公开的托管服务 HTTPS 源地址，编译进客户端。供应商密钥只放 Node 服务；签名私钥和 CI 令牌均不入库。 |

`codemagic.yaml:2` 在 M2 Mac mini 上限时 60 分钟，Flutter 固定 3.47.9，Xcode 取 latest、CocoaPods 取 default。依次获取依赖、静态分析、Flutter 测试、安装 Pods、初始化钥匙串、获取或创建 App Store 签名文件、导入证书、应用描述文件。`codemagic.yaml:34` 的 IPA 脚本只检查地址以 `https://` 开头，不验证服务可达性；服务、邀请与持久配额需另行部署。`BUILD_NUMBER` 为查询到的 `LATEST_BUILD_NUMBER` 加一，并行构建可能选到同号。Release 构建传入该编号、地址和导出配置，收集 IPA 与 Xcode 日志。

`codemagic.yaml:50` 配置上传，但 `submit_to_testflight` 和 `submit_to_app_store` 均为 false，不发起外测审核或公开上架。Internal 组依赖 App Store Connect 自动分发，不要用 `beta_groups` 手动指派。`docs/codemagic-ios.md:40` 仍要求签名构建和真机验证。加入应用层 AES 后已移除自动豁免声明，所有者需针对新二进制回答出口合规问卷。

### 7.8 仅作背景：未纳入版本库的语音研究脚本

以下依据工作区静态文件说明，未运行实验。它们不随该提交交付，也不属于 Runner 的实时语音桥。实验中的 `product` 是探针模式名，不代表上线实现。

- `research/voice/AppleProbe.swift:16`：macOS 26 的 `AppleProbe.main` 解析 `args`。`install` 查询 `status`、按需安装并复查 `after`；`analyzer` 只使用已安装资源，读取音频并让分析器在文件结束时收尾，同时 `finalText` 汇总最终 `segments`；失败时取消分析。`product` 调用下述文件转写器并禁止安装。`transcriber` 检查硬件及美国英语等价地区，`ProbeError` 把 `message` 暴露为错误描述，`log` 写标准错误，正文走标准输出。
- `research/voice/VoiceFileTranscriber.swift:7`：面向 iOS/macOS 26。`prepare` 返回支持的地区；`Unavailable` 区分硬件、语言、资源。`ensureAssets` 按 `installAssets` 决定是否下载，复查安装和取消状态。`transcribe` 默认允许安装，并行收集 `finalizedText` 与分析文件，有结束位置 `end` 就完成到该处，否则取消；异常或任务取消也终止分析。仅拼接非空终稿 `piece`。
- `research/voice/LegacyProbe.m:11`：`main` 分流旧版 URL 请求与缓冲流。URL 模式仅等终稿，最多 12 秒。`stream` 用 `punctuation`、`context` 控制标点及 `academicVocabulary` 的学习词表，`chunks` 保持各 1,024 帧独立缓冲存活。主队列维护 `last`、`failure`、`final`；送完后最多等 5 秒，有文本优先输出，非终稿另标不完整。文件连续灌入，没有模拟实时说话间隔。
- `research/voice/bench.py:15`：`main` 校验引擎、模型及可执行文件参数。`CASES` 按 `SPLITS` 分 pilot、dev、holdout、locked。`generate` 核对参考文本和字段证据后按音色、语速、静音时长、可选固定种子粉噪声生成 16 kHz 单声道 PCM16 样本。`SMALL`、`TENS`、`ONES` 和时间正则供 `number`、`normalized_fields` 及内部 `clock` 统一数字、口述时刻和上午下午写法。`score` 的 `found` 按完整词串匹配任一候选证据，命中不表示日历字段已正确解析。`words` 单独分词，`edits` 用两行动态规划算词编辑距离。
- `research/voice/bench.py:120`：`run` 按引擎读取 Whisper 输出文件或 Apple 标准输出，区分错误、超时、非终稿和静音误识别。`report` 逐例保存音频时长与进程耗时，`split_reports` 分组统计。词错率和耗时中位数只看成功项，字段分母包含全部尝试；比较结果时须同时看 `completed` 和 `attempted`，不能用成功样本的速度推断真机录音体验。

<a name="quality"></a>

## 8 回归路径与交付判据

### 8.1 找到对应的检查

在仓库根目录执行。日常只跑改动涉及的行；跨模块交付再做 `flutter analyze`、`flutter test`、`node --test server/*.test.mjs` 和第 2 节的 Web 构建。下表是检查入口，不是本次文档提交运行过的软件测试。每个测试回调的英文名称、作用域和辅助变量见第 10 节。

| 要改的行为 | 最小回归命令 | 重点观察 |
|---|---|---|
| 时间、否定和本地提取 | `flutter test test/natural_time_parser_test.dart test/task_test.dart` | 周几、跨年、考试日期与学习日分离；空值、秒数和旧字段不丢失 |
| 提取、澄清、改期、依赖图 | `flutter test test/study_ai_test.dart` | 逐字来源、纠正、重复终点、错误科目、无效引用、无权限时不发请求 |
| 可执行排程 | `flutter test test/planner_test.dart` | 晚饭、自由时间、跨任务休息、依赖阻塞、过期窗口和溢出分钟 |
| 状态提交 | `flutter test test/study_controller_test.dart` | 并发提交顺序、过期修改、建议失效、保存失败、清除与恢复边界、重复专注记录 |
| 库和备份 | `flutter test test/local_repository_test.dart test/backup_codec_test.dart` | 明文迁移、活跃槽、删除意图、错误口令、损坏文件；失败后核对原数据是否仍可恢复 |
| 托管客户端 | `flutter test test/hosted_ai_test.dart` | 源校验、会话、请求头、错误映射、响应限长与音频上传范围 |
| 麦克风与语音页 | `flutter test test/voice_recorder_test.dart test/voice_input_test.dart` | 权限、暂停中断、格式协商、排空末包、取消后不上传、转写先审阅 |
| 手机与宽屏工作流 | `flutter test test/widget_test.dart` | 导航、输入、分页、编辑、备份、专注；`test/ui_test_support.dart` 提供内存仓库和可控网关，不是真实服务 |
| 服务器请求与会话 | `node --test server/security.test.mjs server/connection.test.mjs` | 来源、会话、配额、请求/响应限制、脱敏、畸形请求和连接复用 |
| 音频服务 | `node --test server/transcribe.test.mjs` | 双供应商分离、PCM 边界、上传同意、超时、错误暴露与额度 |

组件测试使用替身，并不证明麦克风授权能弹出、真机识别率足够、商店能过审或外部模型仍可用。`RunnerTests.testExample` 是无断言的模板入口；不能把它计作 iOS 语音覆盖。真机至少要试一次首次拒绝、去设置重新允许、离线模式缺语言包、录音切后台、切音频设备、短片段、录到上限、取消后立即重录和上传失败后的重试。验证屏幕状态、麦克风指示和服务端调用次数三个结果。

### 8.2 如何解释此前的语义实验

此前的开发记录使用合成中英文输入，以 2026-12-21 15:00 为本地锚点。最初一批中，出现了模型给出合理内容、客户端却拒收的情况。修正后，对保存的 **9 个回答按用例目标回放**，9 个达到预期，其中 4 个的正确结果是追问。另做过真实托管请求，涉及规划、冲突和补答。原始响应不随本文件交付。这些数字描述一次开发排查，不能外推成真实学生的识别准确率；回放不会重新采音，也不会重现新一轮模型随机性。

| 场景 | 应核对的结果 | 常见误判 |
|---|---|---|
| “复习”且没有唯一可关联考试 | 询问科目或目标，必要时问日期 | 看见草稿越多就认为越智能 |
| “30 天后考试” | 日期跨到 2027-01-20；科目缺失仍是缺失 | 自动把历史弱科当作考试科目 |
| “每周复习化学，直到 1 月 11 日考试” | 跨年时应把年份说清楚。明确考试日为 2027-01-11、起点为 2026-12-21 时，复习发生在 12-21、12-28、01-04 | 按无年份日期暗自跨年，或把考试当天再加一次复习 |
| 数学和英语都要求明晚 19:00–19:30，各半小时 | 先问移动哪一项；补答“英语明晚 8 点到 8 点半”后数学不动，英语改到 20:00–20:30 | 静默挤掉其中一项，或把补答套到两项 |
| “昨天考完了，不用复习” | 不添加新的复习或未来考试 | 只抓关键词，不看时态与否定 |

下一次复测要保留输入的合成编号、固定时间和时区、基线任务、提示词版本、模型标识、阶段耗时、拒绝原因及最终字段差异。先用固定转写测理解，再换真实录音测 ASR，最后跑完整客户端确认和规划。只在受控环境保留获准的排错材料，生产日志不写原文、Cookie、令牌或音频。

### 8.3 交接风险清单

以下从代码路径推导，优先级是修复建议。此文档提交没有改动这些行为。

| 优先级与入口 | 触发与影响 | 建议修复和证明方式 |
|---|---|---|
| P0 · `Planner.generate` | `from=19:29:40`，任务窗口 19:00–19:30，仍有工作，下一固定段很远。距关窗剩 20 秒，整分钟截断为 0，可能加入零长学习块并停在原游标 | 不足一分钟的窗口不再选为可学习项，保证每条循环路径严格推进时间。用带秒的起点验证有限结束、无零长块、余额守恒，不能直接在主界面反复触发 |
| P0 · 生产环境与凭据选择 | 多套服务商的 key 和地址分别按优先级选取，混用时可能配错上游。把开发配置直接暴露到公网也不提供生产访问控制 | 部署只注入一套匹配的文本凭据与地址，独立语音凭据；强制生产模式、准确 HTTPS 源、持久秘密和邀请码。用隔离端点验证路由，不向错误主机试发真凭据 |
| P1 · `_checkSharedWindows` | 相同窗合计检查不能发现所有部分重叠、既有任务或不可用块；两个独立有效的草稿合并后可能排不下 | 确认前在相同基线上模拟整批，提示冲突和未排量；区分“硬约定”与“可在此区间内任选” |
| P1 · `_resolveEdit` 与任务复制 | 改期时修改估时，旧的 `remainingSeconds` 可能仍被保留，界面显示时间与排程不一致 | 明确改的是总估时还是剩余量，保留历史专注秒。覆盖未开始、部分完成、余量为零、只改日期四类 |
| P1 · `StudyTask` 与协议 | 本地难度允许到 5，模型协议限制到 3；旧任务、编辑器与网络边界可能不一致 | 定义有版本的映射规则并做迁移回归。发现 400 先对照发送字段，不能通过关闭整个校验层解决 |
| P1 · `_Take._finish` 与 Android 原生识别 | 插件结束但流不关闭时等待排空可能悬挂；Android 单个 `pending` 对旧轮迟到回调隔离不足 | 加有限的排空期限与失败清理；原生结果绑定会话号。验证旧轮取消后新轮开始、旧轮迟到也不能覆盖新文本 |
| P1 · 恢复与清除 | 设备密钥丢失、提交不确定或清除中断时，重复保存可能扩大损失。清历史也不等于删除全部原文和计时 | 先停止写操作，区分重新加载、重试完整删除、预览并恢复备份。确认覆盖范围，再由用户选择。不要把另一个存储槽直接改成活跃槽 |
| P2 · 上线验证 | 代理后用户可能共享地址限流；上游失败仍可消耗预留次数。Android 发布签名、iOS 签名真机和商店流程也有独立条件 | 上线前验证配额可解释、错误可重试、签名和隐私披露。内部包、TestFlight 可安装、商店审核通过是三个不同状态 |

### 8.4 维护本文

交接时先确认基线版本。新增字段同步第 3 节和协议；改录入或排程同步第 4、5、8 节；新增原生通道同步第 7 节。用各语言语法树遍历显式声明，按文件、父作用域和行号更新第 10 节，核对重名字段及局部函数。只在可运行功能和相应验证均完成后，把第 9 节的提案移到实现章节。

<a name="future"></a>

## 9 下一版交互与推理设计

**状态：拟议设计，尚未接入应用。** 以下对象名是接口建议，时间参数是原型起点，不能当作第 10 节已有符号。当前入口仍是整段录音、确认发送、核对文字、生成草稿、整批确认。现有月历也没有逐小时拖动或动画预览层。

### 9.1 产品决策：让日历回答问题

学生说话时，主画面始终是日历。AI 选择一天，平滑移到相应时刻，从开始线向下拉出一段带标题的半透明时间块。学生直接对它说“再短一点”，看见同一个块缩短。默认没有语音播报，也不打开一屏聊天记录。只有看不出来的选择，浮窗才问一句话。

**目标场景。** 假设本机时间为 2026-12-21 星期一，这周三、四晚都有空档。以下是示例轨迹，周三不是由“30 天后”必然推出的事实。

| 学生 | 日历上的变化 | 浮窗与数据状态 |
|---|---|---|
| “30 天后有生物考试，遗传这章总是做错。” | 先滑到 1 月 20 日，圈出考试日。再回本周，周三 19:00 拉出 45 分钟的“遗传错题复习” | “周三 19:00？” 考试是有来源的事实草稿，复习主题有证据，日期与时长是建议。两项均未提交 |
| “周三不行，我有篮球训练。” | 原块留短暂轮廓，候选块滑到周四同一时刻，考试不动 | “周四 19:00？” 仅排除本次周三，不自动建立每周训练或永久禁用星期三 |
| “再短一点。” | 顶边不动，底边向上收至 19:30 | “30 分钟” 当前只改这次复习，不改考试时长，不把 30 分钟写成长期偏好 |
| “这个不要了。” | 仅当前高亮的复习草稿收起，考试标记仍在 | “保留考试？” 如果有多个同等可能的对象，先让用户点选，不猜测删除 |
| “可以了。” | 提交摘要列出仍在提案中的条目。范围已明确时，落盘成功后由虚线变实线 | “已保存 · 撤销” 保存失败仍保留草稿并显示重试。撤销按提交批次回退，不能覆盖后来手动改动 |

如果学生在第三行直接说“可以了”，提交范围应明确包含考试和这一次 30 分钟复习。若只说“数学又考砸了，微积分那几道题根本不会做，下周还有一次考试”，能确定薄弱主题和存在后续考试，不能确定后一次考试的准确日期或是否仍为数学。可先展示可移动的微积分练习建议；需要排考前节奏时只问“下周哪天，还是数学吗？” 暂不在某一天放一个假考试。

### 9.2 手机上的呈现和操控

- **入口。** 保留底栏中央语音入口和完整录入页。日历会话从小圆钮展开为悬浮短胶囊，显示麦克风状态、实际音量波形、最近半句转写。长文本只展开供核对；有键盘时浮窗位于键盘上方，需要时可切到手动输入。
- **可见的聆听状态。** 等待时显示一句操作提示，听写时显示真实输入，处理时用短进度指示，结果态只显示必要问题、确认、取消和编辑。没有中间转写数据就显示录音状态，不模拟实时文字。不要用装饰波形暗示麦克风已打开。
- **镜头。** 月历负责远距离定位，日或周时间轴负责具体分钟。远跳先定位月份和日期，再展开目标日；近跳平滑滚到计划开始前约 30 分钟，优先露出完整块和相邻约束。建议原型用 280–420 毫秒滚动、约 220 毫秒绘制块，真机按帧耗时调整。跨月跳跃不逐日播放，也不反复抢用户手动滚动的位置。
- **几何。** 时间轴以当地自然日和分钟定位：`top=(startMinute-visibleStartMinute)×pixelsPerMinute`，`height=(endMinute-startMinute)×pixelsPerMinute`。手势吸附粒度与存储精度分开。短块用外置标题和更大的命中区，不能为了显示文字改动事件时长。考试未知时刻放在全天区；跨日动作先拆分显示并保留同一动作 ID。
- **视觉与反馈。** 草稿用虚线、浅填充和“建议”标签；正式块用实线。选中态要能脱离颜色辨认。浮窗计算安全区、键盘和焦点矩形，挡住目标时移到另一侧。长按移动、拖底边调整时长与口述修改走同一动作路径；触摸立即打断自动滚动。读屏播报一次“周四 19 点到 19 点半，未保存”，提供按钮等价操作、减弱动态效果及无麦克风路径。

### 9.3 会话控制和授权边界

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Listening: 明确开启会话
  Listening --> Interpreting: 一轮结束且获准处理
  Interpreting --> Clarifying: 缺关键条件
  Clarifying --> Listening: 补答
  Interpreting --> Preview: 约束通过
  Preview --> Listening: 同意继续听取反馈
  Preview --> Interpreting: 拖动或键入修正
  Listening --> Preview: 暂停并保留提案
  Preview --> Commit: 范围明确且确认
  Commit --> Preview: 版本冲突或保存失败
  Commit --> Saved: 本机提交成功
  Saved --> Idle: 收起并提供撤销
  Listening --> Idle: 停止或退后台
  Interpreting --> Idle: 中断并废弃迟到结果
  Preview --> Idle: 放弃本轮
```

“继续听”只在一次由用户开启、可见且可随时结束的前台会话内成立。录音权限、把音频发给 Qwen、把文字和上下文发给 GLM 是三种不同的决定。现有逐段授权不等于长期授权。第一版复用现有分段录音和发送确认；后续若要自动接续，单独提供限时会话授权，事先列明接收方、内容、最长时长、退出与取消方式，并同步调整客户端、服务端协议和隐私说明。拒绝后仍可敲字、拖动、手动确认。

建议把交互状态与设备状态拆开：屏幕可保持 `Preview`，而麦克风独立处于关闭、等待、采集中或收尾。语音活动检测只决定一句话的边界。静音超时、用户点停止、系统中断、屏幕锁定或应用退后台立即停采、释放音频会话并丢弃未授权片段。取消只阻止后续使用，不能声称已发给提供方的请求从未发送。音频在内存短暂存在，不作为学习记忆。默认静音输出；是否加入语音反馈留作可选项。

### 9.4 提案对象与并发规则

| 拟议对象 | 最小字段与职责 |
|---|---|
| `ConversationSession` | `sessionId` 隔离本轮，`turnId` 标识一次输入，`revision` 标识草稿版本，`selectedActionId` 指向当前对象，`expiresAt` 限制继续监听，`consentScope` 区分本机、音频、文字权限 |
| `TextEvidenceRef` | `captureId`、`start`、`end`、`quote` 定位原话，`observedAt` 和 `timeZone` 固定相对日期。以核对后的同一份字符串检查偏移；修改原文令旧证据失效 |
| `IntentSignal` | `type`、`subject`、`topicId`、`polarity`、`timeRole`、`evidenceRefs`、`uncertainty`；允许多标签、未知值及否定项，事实与推测分别记录 |
| `CalendarAction` | `actionId`、`kind`、`targetId`、`baseHash`、`sourceRefs`、`origin`、`before`、`after`、`reason`。动作种类区分新增、移动、缩短、排除时段、舍弃提案与取消既有事项 |
| `PlanProposal` | `proposalId`、`baseRevision`、`actions`、`constraints`、`previewBlocks`、`unplaced`、`question`，描述一个可整体重算的候选版本。`previewBlocks` 只供绘制 |
| `CommitReceipt` | `batchId`、提交前后摘要、作用范围和可撤销期限；由控制器在成功后产生，支持重复确认去重和条件式撤销 |

每轮输入基于当前草稿而非重新从空日历生成。`sessionId` 或 `revision` 不再匹配的响应不能更新 UI；取消请求只是节省资源，版本检查才保证正确。动画完成不触发保存。用户打断时冻结当前视觉位置，从最新提案继续。手改和语音同样递增版本；切换对象后“这个”指最新明确选中的一项，不按全局时间最近的任务推断。

**拟议调用链：** `interpretTurn` 生成带引文的信号，`resolveTarget` 找唯一目标，`proposeActions` 产生最小差异，`simulatePlan` 在快照副本上验证与排程，`presentProposal` 只驱动视图，`commitProposal` 复查基线后经 `StudyController` 一次提交。对新增和改期复用现有任务校验与 `taskEditHash`；整批撤销、删除既有条目和硬锁时段需要新增事务语义，不能直接把现有 `add` 当作通用动作执行器。再次确认同一 `batchId` 不得生成重复任务。撤销后续已变更的对象时先展示冲突。

### 9.5 隐性意图识别：从原话到候选动作

目前 `_context` 中的精力和专注/休息偏好有固定值，`weakTopics` 为空，弱科主要来自任务标记。原文、历史和计时能供模型参考，尚没有经过训练的学生画像或个体意图排序器。下一版把识别、建议、排程分开，便于测出哪一步错了。

| 信号 | 例子 | 合理候选 | 不能直接断言 |
|---|---|---|---|
| 知识缺口、负面表现 | “链式法则这几道我又错了” | 短时错题复盘，展示所依据的句子 | 整门数学不及格或永久薄弱 |
| 未来测验、目标 | “30 天后生物期末，想提高遗传题” | 独立考试事实，加可选的分散练习 | 用户已要求每天复习，或给定了分数 |
| 工作量变化、进度 | “论文只剩结尾了” | 找到唯一论文后建议更新剩余量 | 论文完成、实际已花固定分钟数 |
| 精力、回避 | “今天真的写不动报告了” | 提议短段、换序或延期，检查截止风险 | 诊断健康状况，或直接删掉报告 |
| 时间限制、偏好 | “周三有训练”“我一般晚饭后背单词” | 区分单次不可用与软偏好；必要时问训练时段 | 将单次冲突永久写入每周课表 |
| 否定、纠正、转述 | “不是周三，周四。小林明天考，我不用考” | 后一日期覆盖相应前值，保留说话人和否定范围 | 把同学的考试放进学生日历 |

1. **事件提取。** GLM 只产生候选结构，逐项附 `evidenceQuote` 和主语。用本机规则重算相对日、时长、否定与更正，区分截止日、考试日、学习日和禁用日。无法逐字定位的事实不得写入；推断动作明确标为建议。
2. **有限记忆。** 情景层保留可撤销的 `TextEvidence` 引用；语义层按科目、主题、别名归并重复概念；行为层单独记录接受、改期、实际时长、完成和拒绝原因。先做精确检索、时间衰减和同科过滤，只有别名召回确实不足时才加向量检索。检索结果必须能回到有权限的文字证据。不得从学习时长推断掌握程度。
3. **生成多个解释。** “又错了”可能需要复习，也可能只是在记录反馈。候选至少包括不动作、记为反馈、建议一次短复习和询问。先过滤无证据事实、错误对象、违反锁定或不可行的候选，再比较收益。没有硬截止时不为提高排程率强造日期。
4. **决定何时开口。** 缺失信息会改变操作对象、是否删除、考试事实或可行时间时，优先问能排除最多高风险候选的一句。仅缺可编辑估时就展示建议。多个同名任务同时高亮供点选，不在小窗复述完整推理。
5. **个性化。** 冷启动用可检查的规则排序，记录哪些候选被展示、当时的可选范围及用户修改原因。积累有明确标签的数据后，用校准过的逻辑回归分别估计“需要此动作”和“接受此时段”。改到周四是对时段的负例，不是对复习意图的否定；沉默是未知，不是拒绝。用留出用户和时间段评估，再考虑带偏差校正的个性化排序或受限探索。不可逆操作不做探索。
6. **可删除性。** 长期主题和偏好默认最小化，标明来源、有效期和最近确认时间。本机加密库内版本化保存，经用户选择才扩展备份。删除来源要使摘要、检索索引及相关建议同步失效；现有删除原文不自动擦除任务摘录，迁移时必须明确用户要不要同时清除摘录。感受、成绩和原始语音不默认跨会话保存。

### 9.6 日程引擎要补的能力

先修复第 8 节的分钟边界。逐日模拟时把已有承诺、不能学习的区间、考试和明确截止分开表达。区分必须固定起止的预约、允许安排的窗口和偏好时段。以剩余工作量而非总估时分配，依赖未满足时保留阻塞原因。时间不足优先展示“还差 20 分钟”和可移动块，不能悄悄吃掉晚餐、把考试当练习或把两项课程叠在一起。

多日计划要维护未排余额、每次复习的独立 ID、系列 ID 和单次例外。移走一次不能重建整组；修改整组前询问范围。明确的重复间隔和结束日高于推断节奏。考试日之前没有合适时段时，把“不足”作为结果返回。跨时区、夏令时和过午夜分别测试自然日与实际时长。日历的动画应忠实展示求解结果，不通过视觉移动掩盖约束冲突。

### 9.7 实验和交付次序

建立约 **500 条**经授权或合成的中英文、多轮、含口误样本；按学生和会话分割训练、开发和封闭评测集，防止同一人的近义改写泄漏。每条由两人独立标注事实、引文、可接受动作集合、必须追问的问题与禁止动作；争议单独裁定。保留“不需要动作”的反例和多个合理答案。

| 比较层 | 观察指标 | 发布门槛建议 |
|---|---|---|
| 已审阅文本 → 意图 | 各类别精确率、召回率、宏 F1、引文命中、否定与指代错误 | 对比直接 GLM、结构化提示、加入记忆、加入排序四组；按语言和模糊程度分别报告 |
| 录音 → 文本 | 字错率或词错率，另计日期、时长、否定、科目关键槽位 | 分开统计静音、噪声、中英混说、真机中断和被拒绝请求；不能只统计成功转写 |
| 候选 → 日历 | 错对象率、未获确认写入数、硬约束冲突、未排分钟、重复记录 | 封闭回归集中不得出现越权提交、丢失已有任务、旧轮覆盖新轮或负时长 |
| 对话 → 最终计划 | 必要追问召回、冗余追问率、接受率、改动距离、撤销、后续完成率 | 同时统计沉默和退出，不把确认率作为唯一目标。时段偏好与学习结果分开看 |
| 手机体验 | 停止讲话到首个可见反馈、到可互动提案的 P50/P95；掉帧、耗电与录音释放延迟 | 弱网下仍可停止、改字和撤回；小屏、大字、读屏和减弱动态效果可完成同一流程 |

**实施顺序：** 先以本地固定示例和可编辑文字跑通时间轴、浮窗、单条移动、缩短、确认和撤销；再接入已有的逐段语音与真实提取，验证授权和迟到回调；随后加多轮会话、冲突模拟与可追踪证据；最后才用经许可的数据评估长期记忆和个性化排序。每一步都保留原有手动录入和草稿箱作为独立入口。

硬件若继续立项，定位为手机的快捷采集端：按键、录音状态灯、停止或取消、断连提示和短暂缓冲。手机仍掌握会话、授权、任务库与日历；设备不携带模型密钥，也不维护第二份规划状态。先用手机测出采集摩擦和完成率，再决定是否需要蓝牙配件。Schoology 自动同步不作为此路线的前置条件。

<a name="symbols"></a>

## 10 逐文件符号手册

以下按**声明**统计，重名变量在不同位置各计一次。具名函数含构造器、getter、局部函数和赋给名字的函数表达式；测试注册回调单列，表驱动测试展开后实际用例数会不同。绑定含参数、字段、枚举值、记录成员、捕获异常和局部变量，不把一次引用重复算作声明。

| 范围 | 源文件 | 类型 | 具名函数 | 其他闭包 | 测试回调 | 具名绑定 |
|---|---:|---:|---:|---:|---:|---:|
| 分支内交付 | 61 | 92 | 647 | 914 | 231 | 3905 |
| 工作区独立研究 | 4 | 4 | 23 | 8 | 0 | 173 |
| 合计 | 65 | 96 | 670 | 922 | 231 | 4078 |

**查法。** 展开文件，搜索符号或用原始 Markdown 全文搜索。原始文件链接固定到文档基准版本；后续移动行号不改变这份快照。`行号–末行` 表示定义范围（无独立函数体时为签名）；`参` 包含泛型、构造器转交的字段和异常入参，`存` 是类型或文件级绑定，`局` 是局部绑定，`值` 为枚举，`形` 为具名记录或函数类型内的成员。绑定后的数字是声明行；重复名字靠作用域和行号区分。嵌套函数、用例和闭包缩进在所属定义下，闭包按触发它的事件或集合操作说明，箭头后标出代表性调用、赋值或条件。`_` 是有意不读取的回传值。

这是应用自有代码的声明索引。导入包、继承但未覆写的方法、编译器隐式成员、字面量对象的普通键、未命名的语言隐式参数及依赖库内部变量不作为独立声明。协议键看第 3、6 节，构建配置、系统权限与宿主资源看第 7 节。独立实验的行号只指本次本地快照。


### 10.1 Flutter 与领域逻辑

- [lib/app.dart](#src-0) · 应用外壳、导航与操作协调
- [lib/data/backup_codec.dart](#src-1) · 备份信封
- [lib/data/local_repository.dart](#src-2) · 设备库与迁移
- [lib/data/snapshot_codec.dart](#src-3) · 快照载荷
- [lib/domain/natural_time.dart](#src-4) · 日期、时段与否定
- [lib/domain/parser.dart](#src-5) · 本地提取
- [lib/domain/planner.dart](#src-6) · 确定性排程
- [lib/domain/study_state.dart](#src-7) · 快照及记录类型
- [lib/domain/task.dart](#src-8) · 任务与日期工具
- [lib/domain/validation.dart](#src-9) · 输入校验
- [lib/main.dart](#src-10) · 应用入口
- [lib/services/hosted_ai.dart](#src-11) · 托管请求与会话
- [lib/services/hosted_ai_platform.dart](#src-12) · 原生HTTP策略
- [lib/services/hosted_ai_platform_web.dart](#src-13) · Web同源策略
- [lib/services/media_cleanup.dart](#src-14) · 条件导出照片处理实现
- [lib/services/media_cleanup_io.dart](#src-15) · 本机照片清理
- [lib/services/media_cleanup_stub.dart](#src-16) · 非文件平台的空实现
- [lib/services/study_ai.dart](#src-17) · 模型语义验证
- [lib/services/study_controller.dart](#src-18) · 串行状态变更
- [lib/services/voice_recorder.dart](#src-19) · PCM录音器
- [lib/ui/backup_controls.dart](#src-20) · 备份界面
- [lib/ui/capture_page.dart](#src-21) · 录入与草稿
- [lib/ui/design.dart](#src-22) · 主题与通用组件
- [lib/ui/evening.dart](#src-23) · 晚间计划视图
- [lib/ui/evidence_controls.dart](#src-24) · 来源管理
- [lib/ui/focus_page.dart](#src-25) · 专注计时
- [lib/ui/hosted_controls.dart](#src-26) · 服务授权控件
- [lib/ui/library.dart](#src-27) · 任务库、月历与议程
- [lib/ui/model_voice.dart](#src-28) · 模型语音控件
- [lib/ui/observatory.dart](#src-29) · 插画绘制
- [lib/ui/task_editor.dart](#src-30) · 任务编辑器

### 10.2 Flutter 测试与夹具

- [test/backup_codec_test.dart](#src-31) · 备份测试
- [test/hosted_ai_test.dart](#src-32) · 网关测试
- [test/local_repository_test.dart](#src-33) · 设备库测试
- [test/natural_time_parser_test.dart](#src-34) · 日期解析测试
- [test/planner_test.dart](#src-35) · 排程测试
- [test/study_ai_test.dart](#src-36) · 模型语义测试
- [test/study_controller_test.dart](#src-37) · 状态测试
- [test/task_test.dart](#src-38) · 任务模型测试
- [test/ui_test_support.dart](#src-39) · 组件测试共用替身
- [test/voice_input_test.dart](#src-40) · 语音录入测试
- [test/voice_recorder_test.dart](#src-41) · 录音器测试
- [test/widget_test.dart](#src-42) · 端到端组件测试

### 10.3 Node 服务与协议测试

- [server/config.mjs](#src-43) · 环境与路由
- [server/connection.test.mjs](#src-44) · 连接测试
- [server/index.mjs](#src-45) · 服务入口
- [server/prompts.mjs](#src-46) · 系统提示
- [server/provider.mjs](#src-47) · 上游适配
- [server/schema.mjs](#src-48) · 协议校验
- [server/security.test.mjs](#src-49) · 服务边界测试
- [server/server.mjs](#src-50) · HTTP网关
- [server/store.mjs](#src-51) · 会话与额度
- [server/transcribe.test.mjs](#src-52) · 转写测试

### 10.4 平台工程与独立实验

- [ios/Runner/AppDelegate.swift](#src-53) · iOS生命周期与离线识别
- [ios/Runner/SceneDelegate.swift](#src-54) · iOS场景代理
- [ios/RunnerTests/RunnerTests.swift](#src-55) · 原生测试外壳
- [research/voice/AppleProbe.swift](#src-56) · 新版识别探针
- [research/voice/VoiceFileTranscriber.swift](#src-57) · 文件转写
- [android/app/src/main/kotlin/si/studyorbit/studyorbit/MainActivity.kt](#src-58) · Android原生桥
- [android/app/build.gradle.kts](#src-59) · 应用构建
- [android/build.gradle.kts](#src-60) · 工程构建
- [android/settings.gradle.kts](#src-61) · 插件发现
- [research/voice/LegacyProbe.m](#src-62) · 旧版识别探针
- [research/voice/bench.py](#src-63) · 实验评分与分组
- [ios/Podfile](#src-64) · iOS依赖装配

### 10.5 文件条目

<a name="src-0"></a>

<details>
<summary>lib/app.dart · 应用外壳、导航与操作协调</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/app.dart) · 684 行 · [返回索引](#symbols)

```text
存：subjects@53 科目选项；appDisplayName@64 应用显示名
37–38 _minuteLabel → String：格式化午夜起分钟 ｜ 参：minute@37 分钟值
40–51 _studyScheduleLabel → String：概括学习日期与窗口 ｜ 参：task@40 任务对象 ｜ 局：day@46 本地日
    window@47 学习窗口
66–77 类型 StudyOrbitApp ｜ 存：store@68 学习控制器
  67 StudyOrbitApp：构造StudyOrbitApp ｜ 参：key@67 组件身份键；store@67 学习控制器
  70–76 build → Widget：组合当前组件树 ｜ 参：context@70 构建上下文
79–84 类型 Home ｜ 存：store@81 学习控制器
  80 Home：构造Home ｜ 参：key@80 组件身份键；store@80 学习控制器
  83 createState → State<Home>：创建关联状态对象
86–659 类型 _HomeState ｜ 存：tab@87 当前页签；selectedDay@88 日历选日；library@89 任务筛选状态
    selectedPlanDay@90 指定规划日；planning@100 规划请求中；localPlan@101 强制本地计划
  91–98 planDay：取得当前规划日 ｜ 局：now@92 参考时刻；selected@93 已选日期或科目
  102 store：取当前学习控制器
  103 _select → void：切换主导航 ｜ 参：index@103 位置索引
    103 ↳ setState · 刷新本页状态 → tab = index
  105–108 initState → void：注册监听并初始化
  111–114 dispose → void：释放本页资源
  116–118 _refresh → void：响应控制器变更
    117 ↳ setState · 刷新本页状态
  120–125 toast → void：显示短提示 ｜ 参：message@120 用户提示
  127–135 action → Future<void>：统一执行并展示写入错误 ｜ 参：fn@127 待执行操作；_@130 忽略的回传值
  137–147 capture → Future<void>：打开指定录入模式 ｜ 参：mode@137 录入方式
    140–144 ↳ builder · 按当前上下文构建内容 → CapturePage ｜ 参：_@140 忽略的回传值
  149–159 edit → Future<void>：编辑并保存任务 ｜ 参：task@149 任务对象 ｜ 局：edited@150 修改后任务
    154 ↳ builder · 按当前上下文构建内容 → TaskEditor ｜ 参：_@154 忽略的回传值
    157 ↳ action · 交给统一错误处理执行 → store.saveTask
  161–169 focus → Future<void>：打开专注计时 ｜ 参：task@161 任务对象；minutes@161 估计分钟
    165 ↳ builder · 按当前上下文构建内容 → FocusPage ｜ 参：_@165 忽略的回传值
  171–206 _planWithAi → Future<void>：获取建议并核对旧快照 ｜ 参：replan@171 是否重排；e@200 异常
      局：client@174 AI客户端；day@175 本地日；snapshot@177 状态快照；now@187 参考时刻
      advice@188 当日建议
    173 ↳ setState · 刷新本页状态 → planning = true
    196–198 ↳ setState · 刷新本页状态 → localPlan = false
    204 ↳ setState · 刷新本页状态 → planning = false
  208–218 _choosePlanDay → Future<void>：选择要规划的日期 ｜ 局：now@210 参考时刻；date@211 日期
    217 ↳ setState · 刷新本页状态 → selectedPlanDay = date
  220–240 _draftInbox → Widget：打开暂存草稿箱
    229–238 ↳ onTap · 点击触发 → Navigator.of
      231–236 ↳ builder · 按当前上下文构建内容 → CapturePage ｜ 参：_@231 忽略的回传值
  242–283 _coursesSettings → Widget：呈现课程设置入口 ｜ 局：now@243 参考时刻；tomorrow@244 次日
      date@245 日期；stale@246 课程是否过期
  285–330 _editCourses → Future<void>：选择并保存明日课程 ｜ 局：now@286 参考时刻；date@287 日期
      selected@295 已选日期或科目；result@296 返回值
    298–327 ↳ builder · 按当前上下文构建内容 → StatefulBuilder ｜ 参：ctx@298 弹窗上下文
      299–326 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@299 弹窗上下文
          update@299 局部刷新 ｜ 局：subject@305 科目
        305 ↳ where · 保留符合条件的元素 → s ｜ 参：s@305 科目选项
        309–311 ↳ onSelected · 切换选中项 → update ｜ 参：value@309 当前值
          309–311 ↳ update · 更新弹窗选择 → value
        318 ↳ onPressed · 按钮触发 → Navigator.pop
        322 ↳ onPressed · 按钮触发 → Navigator.pop
    329 ↳ action · 交给统一错误处理执行 → store.updateCourses
  333–438 build → Widget：组合当前组件树 ｜ 参：context@333 构建上下文 ｜ 局：wide@334 桌面布局
    345–422 ↳ builder · 按当前上下文构建内容 → gutter = constraints.maxWidth
        参：context@345 构建上下文；constraints@345 尺寸约束 ｜ 局：gutter@346 内容边距
        roomy@347 宽松布局；day@348 本地日；showAdd@349 显示添加；header@351 页面标题区
      403–405 ↳ onSelect · 选中日期或分区 ｜ 参：date@403 日期
        404 ↳ setState · 刷新本页状态 → selectedDay = date
      406–409 ↳ onPlan · 转到选中日计划 ｜ 参：date@406 日期
        406–409 ↳ setState · 刷新本页状态 → selectedPlanDay = date
    435 ↳ onVoice · 打开语音
  440–480 _today → Widget：构造当晚计划视图 ｜ 参：day@440 本地日；wide@440 桌面布局
      局：now@441 参考时刻；from@442 计划起点；plan@443 晚间计划；advised@451 是否有AI建议
    463–464 ↳ onCourses · 更新次日课程 ｜ 参：courses@463 已选课程
      464 ↳ action · 交给统一错误处理执行 → store.updateCourses
    465 ↳ onDay · 换规划日 ｜ 参：value@465 当前值
      465 ↳ setState · 刷新本页状态 → selectedPlanDay = value
    467 ↳ onLocal · 启用本地计划
      467 ↳ setState · 刷新本页状态 → localPlan = true
    468 ↳ onAi · 开始AI规划
    470 ↳ onSample · 载入示例
    473–476 ↳ onCalendar · 切到对应日历日 ｜ 参：date@473 日期
      473–476 ↳ setState · 刷新本页状态 → selectedDay = dayOnly
    477 ↳ onTasks · 去任务库
  482–490 _taskCard → Widget：绑定任务行操作 ｜ 参：task@482 任务对象
    485 ↳ edit · 打开编辑
    486 ↳ focus · 启动专注
    487 ↳ toggle · 切换完成
      487 ↳ action · 交给统一错误处理执行 → store.toggle
    488 ↳ defer · 推迟
      488 ↳ action · 交给统一错误处理执行 → store.defer
    489 ↳ delete · 请求删除
  492–501 _deleteTask → Future<void>：确认后删除任务 ｜ 参：t@492 任务项 ｜ 局：yes@493 确认结果
    499 ↳ action · 交给统一错误处理执行 → store.deleteTask
  503–658 _settings → Widget：组织个人空间和数据工具 ｜ 局：h@638 历史条目
    524 ↳ onTap · 点击触发 → manageSavedSources
    548 ↳ onChanged · 写入控件新值 → action ｜ 参：v@548 表单值
      548 ↳ action · 交给统一错误处理执行 → store.setDeletePhotos
    556–567 ↳ onTap · 点击触发
      562–565 ↳ action · 交给统一错误处理执行 → clearRetainedPhotos
    596–604 ↳ onTap · 点击触发
      602 ↳ action · 交给统一错误处理执行 → store.clearHistory
    612–620 ↳ onTap · 点击触发
      618 ↳ action · 交给统一错误处理执行 → store.clear
661–684 confirm → Future<bool>：返回用户是否确认 ｜ 参：context@662 构建上下文；title@663 标题
    message@664 用户提示；confirmLabel@665 确认按钮文案
  669–682 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@669 弹窗上下文
    674 ↳ onPressed · 按钮触发 → Navigator.pop
    678 ↳ onPressed · 按钮触发 → Navigator.pop
```

</details>

<a name="src-1"></a>

<details>
<summary>lib/data/backup_codec.dart · 备份信封</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/data/backup_codec.dart) · 99 行 · [返回索引](#symbols)

```text
12–99 类型 BackupCodec ｜ 存：iterations@13 派生迭代数；maxBackupBytes@14 备份字节上限
    _header@15 备份头；_cipher@17 加解密器
  19–33 encode → Future<Uint8List>：将快照制成口令备份 ｜ 参：snapshot@19 状态快照
      password@19 备份口令 ｜ 局：payload@21 待封装内容；salt@22 随机盐；key@23 派生密钥
      box@24 密文盒
  35–82 decode → Future<StudySnapshot>：认证解密并校验备份 ｜ 参：bytes@35 字节数据
      password@35 备份口令；_@78 忽略的回传值 ｜ 局：text@41 输入文本；data@43 结构化数据
      fields@44 字段集合；salt@64 随机盐；nonce@65 单次随机量；tag@66 认证标签；ciphertext@67 密文
      key@68 派生密钥；payload@69 待封装内容
    47 ↳ any · 至少一项命中 → fields.contains ｜ 参：key@47 待查字段名
    54–63 decode → List<int>：按字段解Base64并校验字节数 ｜ 参：name@54 字段名；length@54 要求长度
        maximum@54 长度上界 ｜ 局：raw@55 未解析值；value@57 当前值
  84–86 _key → Future<SecretKey>：由口令和盐派生密钥 ｜ 参：password@84 备份口令；salt@84 随机盐
  88–93 _checkPassword → void：限制口令长度 ｜ 参：password@88 备份口令
  95–98 randomBytes → Uint8List：取得安全随机字节 ｜ 参：count@95 数量 ｜ 局：random@96 随机源
    97 ↳ generate · 逐下标生成元素 → random.nextInt ｜ 参：_@97 忽略的回传值
```

</details>

<a name="src-2"></a>

<details>
<summary>lib/data/local_repository.dart · 设备库与迁移</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/data/local_repository.dart) · 332 行 · [返回索引](#symbols)

```text
17–20 类型 LegacyStore
  18 read → Future<String?>：读取旧偏好
  19 remove → Future<void>：移除旧偏好
22–28 类型 _SharedPreferencesLegacy ｜ 存：_preferences@23 旧版偏好存储
  25 read → Future<String?>：读取旧偏好
  27 remove → Future<void>：移除旧偏好
32–332 类型 LocalRepository ｜ 存：_secure@37 安全存储；_legacy@38 旧数据源
    _initialize@39 Hive初始化钩子；boxName@40 库名；_cipher@41 加解密器；_backups@42 备份编解码器
    _tail@43 串行队尾；_box@44 Hive盒；_key@45 设备库密钥；_initialized@46 初始化标记
    _loaded@47 载入状态；_uncertain@48 写入结果不明；_erasurePending@49 删除待完成
    _encryptedCleanupWarning@50 密文清理警告；_legacyCleanupWarning@51 明文清理警告
  33–34 LocalRepository：构造LocalRepository ｜ 参：secureStorage@33 安全存储注入
      legacy@33 旧库适配器；_initialize@34 Hive初始化钩子；boxName@34 库名
  52–56 warning：暴露清理警告
  57 _keyName：安全存储密钥名
  58 _erasureName：删除意图键名
  60–69 _hasPendingErasure → Future<bool>：查持久删除标记 ｜ 参：_@65 忽略的回传值
  71–76 _requireNoPendingErasure → Future<void>：未清除完则拦截访问
  78–82 _serialized：串行执行库操作 ｜ 参：T@78 操作返回类型；action@78 排队动作
      局：result@79 返回值
    79 ↳ then · 接续异步结果 → action ｜ 参：_@79 忽略的回传值
    80 ↳ then · 失败后保持队列可用 ｜ 参：_@80 忽略的回传值
    80 ↳ onError · 失败后保持队列可用 ｜ 参：_@80 忽略的回传值；_@80 忽略的回传值
  84–92 _initHive → Future<void>：初始化Hive
  94–128 _open → Future<Box<dynamic>>：打开或取得设备加密库 ｜ 参：_@124 忽略的回传值
      局：encoded@99 序列化结果；key@112 库密钥
  130 load → Future<StudySnapshot>：排队加载本地快照
  132–176 _load → Future<StudySnapshot>：读取活跃槽或迁移旧库 ｜ 参：_@141 忽略的回传值
      _@173 忽略的回传值 ｜ 局：box@134 Hive盒；active@135 当前活跃槽号；raw@138 未解析值
      migrated@146 旧库转换结果；value@158 当前值；data@160 结构化数据；nonce@162 单次随机量
      tag@163 认证标签；ciphertext@164 密文；payload@166 待封装内容；result@168 返回值
  178–187 _removeLegacy → Future<void>：清除遗留明文 ｜ 参：_@182 忽略的回传值
  189–198 save → Future<void>：保存新快照 ｜ 参：snapshot@189 状态快照
    189–198 ↳ _serialized · 串行访问设备库
  202–212 replace → Future<void>：整体替换并清理旧数据 ｜ 参：snapshot@202 状态快照
    202–212 ↳ _serialized · 串行访问设备库 ｜ 局：bytes@203 字节数据
  214–253 _saveVault → Future<void>：写入并验证备用槽后切换 ｜ 参：bytes@214 字节数据
      _@226 忽略的回传值；_@233 忽略的回传值；_@237 忽略的回传值；_@250 忽略的回传值
      局：box@215 Hive盒；active@216 当前活跃槽号；next@218 目标槽号；sealed@219 加密内容
      envelope@221 封包
  255–256 exportBackup → Future<Uint8List>：导出加密文件 ｜ 参：snapshot@255 状态快照
      password@255 备份口令
  257–258 importBackup → Future<StudySnapshot>：解密校验不覆盖本地 ｜ 参：bytes@257 字节数据
      password@257 备份口令
  260 deleteAll → Future<void>：排队清空库
  262–321 _deleteAll → Future<void>：执行可续跑擦除 ｜ 参：_@271 忽略的回传值；_@282 忽略的回传值
      _@288 忽略的回传值；_@299 忽略的回传值；_@316 忽略的回传值 ｜ 局：failed@275 部分操作失败
  323–328 close → Future<void>：关闭持有资源
    323–328 ↳ _serialized · 串行访问设备库
  330–331 _corrupt → Never：抛出库损坏异常
```

</details>

<a name="src-3"></a>

<details>
<summary>lib/data/snapshot_codec.dart · 快照载荷</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/data/snapshot_codec.dart) · 106 行 · [返回索引](#symbols)

```text
8–13 类型 RepositoryException ｜ 存：code@10 错误代号；message@10 用户提示
  9 RepositoryException：构造RepositoryException ｜ 参：code@9 错误代号；message@9 用户提示
  12 toString → String：生成异常显示文本
15–106 类型 SnapshotCodec ｜ 存：maxPayloadBytes@16 快照字节上限
  18–29 encode → Uint8List：验证快照并转UTF8字节 ｜ 参：snapshot@18 状态快照；_@25 忽略的回传值
      局：json@20 JSON内容；bytes@22 字节数据
  31–42 decode → StudySnapshot：校验并解码快照 ｜ 参：bytes@31 字节数据；_@39 忽略的回传值
      局：text@34 输入文本
  46–78 decodeLegacy → StudySnapshot：迁移旧版结构 ｜ 参：text@46 输入文本；_@74 忽略的回传值
      局：json@52 JSON内容；fields@53 字段集合；tasks@56 任务集合；subjects@65 科目选项
      snapshot@67 状态快照
    56–63 ↳ map · 逐项转换 → task = jsonObject ｜ 参：item@56 当前元素 ｜ 局：task@57 任务对象
        fields@58 字段集合
    64 ↳ map · 逐项转换 → task.id ｜ 参：task@64 任务对象
    69 ↳ map · 逐项转换 → HistoryEntry.fromJson ｜ 参：item@69 当前元素
  80–102 checkJsonDepth → void：限制字符串外JSON嵌套 ｜ 参：text@80 输入文本 ｜ 局：depth@81 嵌套深度
      quoted@82 字符串内；escaped@83 转义状态；c@84 当前码元
  104–105 _invalid → Never：拒绝非法快照
```

</details>

<a name="src-4"></a>

<details>
<summary>lib/domain/natural_time.dart · 日期、时段与否定</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/natural_time.dart) · 369 行 · [返回索引](#symbols)

```text
存：naturalSubjectAliases@16 科目别名表；_chineseSubjects@26 中文科目备选；spokenExam@32 口语考试模式
    examIntent@33 考试意图模式；spokenStudy@38 口语学习模式；_smallNumbers@104 英文数表
    _chineseDigits@112 中文数字表；_numberWords@116 英文数词模式；_number@118 基数模式
2–8 类型 NaturalDateMention ｜ 存：date@4 日期；start@5 起始位置；end@6 结束位置；text@7 输入文本
  3 NaturalDateMention：构造NaturalDateMention ｜ 参：date@3 日期；start@3 起始位置；end@3 结束位置
      text@3 输入文本
10–14 类型 NaturalStudyWindow ｜ 存：startMinute@12 窗口开始分钟；endMinute@13 窗口结束分钟
  11 NaturalStudyWindow：构造NaturalStudyWindow ｜ 参：startMinute@11 窗口开始分钟
      endMinute@11 窗口结束分钟
27 ↳ expand · 展平别名 ｜ 参：names@27 各科别名
28 ↳ where · 保留符合条件的元素 → RegExp ｜ 参：name@28 字段名
43–51 _clarificationSubject → String?：识别补答指向科目 ｜ 参：text@43 输入文本 ｜ 局：value@44 当前值
    entry@45 键值项
56–80 clarifiedStudyQuote → String?：把澄清限定到相应引文 ｜ 参：source@56 输入来源；quote@56 逐字引文
    subject@56 科目 ｜ 局：lines@57 文本行；original@59 原始请求；answer@63 澄清回答
    fragments@66 回答片段；answerSubject@67 回答科目；details@77 时间详情
84–102 isStudyTiming → bool：判断是否学习时间表达 ｜ 参：details@84 时间详情
    局：residue@85 未识别残词；dates@97 日期候选
  98 ↳ map · 逐项转换 → m.date ｜ 参：m@98 正则匹配或分钟分量
123–172 naturalCardinal → int?：中英文数字转整数 ｜ 参：text@123 输入文本 ｜ 局：value@124 当前值
    total@130 累计值；section@131 中文万以内段；digit@132 当前数字；char@133 字符；unit@137 计量单位
    total@149 累计值；group@150 英文数词分组；tokens@151 分词序列；i@152 遍历下标；token@153 当前词
    n@156 数量；previous@158 上一项
  128 ↳ map · 逐项转换 → _chineseDigits ｜ 参：c@128 数词字符
176–206 naturalDurationMinutes → int?：时长短语转分钟 ｜ 参：text@176 输入文本
    形：start@177 起始位置；end@177 结束位置；minutes@177 估计分钟；hours@177 是否小时单位
    局：matches@177 匹配集合；pattern@178 匹配模式；match@183 正则命中；raw@185 未解析值
    unit@186 计量单位；minutes@187 估计分钟；number@191 数值；n@192 数量；hours@194 是否小时单位
208–209 _day → DateTime：归一到自然日 ｜ 参：now@208 参考时刻；offset@208 偏移量
210–214 _validDate → DateTime?：核对年月日避免进位 ｜ 参：year@210 年；month@210 月；day@210 本地日
    局：date@212 日期
218–290 naturalDates → List<NaturalDateMention>：提取带原文位置的日期 ｜ 参：text@218 输入文本
    now@218 参考时刻 ｜ 形：start@220 起始位置；end@220 结束位置 ｜ 局：found@219 检出结果
    consumed@220 已占用跨度；months@237 月份表；monthNames@243 月份别名；weekdays@269 星期表
  221–228 collect → void：采集匹配并排除重叠 ｜ 参：pattern@221 匹配模式；resolve@221 日期转换器
      局：match@222 正则命中；date@225 日期
    223 ↳ any · 至少一项命中 → match.start < span.end ｜ 参：span@223 匹配区间
  230 ↳ collect · 从匹配片段计算日期 ｜ 参：m@230 正则匹配或分钟分量
  232 ↳ collect · 从匹配片段计算日期 ｜ 参：m@232 正则匹配或分钟分量
  234 ↳ collect · 从匹配片段计算日期 ｜ 参：m@234 正则匹配或分钟分量
  236 ↳ collect · 从匹配片段计算日期 ｜ 参：m@236 正则匹配或分钟分量
  245 ↳ collect · 从匹配片段计算日期 ｜ 参：m@245 正则匹配或分钟分量
  247 ↳ collect · 从匹配片段计算日期 ｜ 参：m@247 正则匹配或分钟分量
  248–251 ↳ collect · 从匹配片段计算日期 ｜ 参：m@248 正则匹配或分钟分量 ｜ 局：n@249 数量
  252–255 ↳ collect · 从匹配片段计算日期 ｜ 参：m@252 正则匹配或分钟分量 ｜ 局：n@253 数量
  256–259 ↳ collect · 从匹配片段计算日期 ｜ 参：m@256 正则匹配或分钟分量 ｜ 局：n@257 数量
  260–268 ↳ collect · 从匹配片段计算日期 ｜ 参：m@260 正则匹配或分钟分量 ｜ 局：value@261 当前值
  270–278 ↳ collect · 从匹配片段计算日期 ｜ 参：m@270 正则匹配或分钟分量 ｜ 局：weekday@271 星期序号
      qualifier@272 相对限定；offset@275 偏移量
  279–287 ↳ collect · 从匹配片段计算日期 ｜ 参：m@279 正则匹配或分钟分量 ｜ 局：weekday@280 星期序号
      week@281 周限定；shift@283 相对周偏移
  288 ↳ sort · 比较排序键 → a.start.compareTo ｜ 参：a@288 比较左项；b@288 比较右项
294–308 naturalDate → DateTime?：按语义选择单日 ｜ 参：text@294 输入文本；now@294 参考时刻
    moveDestination@294 解析移动目的地 ｜ 局：mentions@295 日期提及；destinations@297 目的日期候选
    destination@300 目标日；remaining@301 剩余量；dates@306 日期候选
  297–298 ↳ where · 保留符合条件的元素 → RegExp ｜ 参：m@297 正则匹配或分钟分量
  301–302 ↳ where · 保留符合条件的元素 → m.start >= destination.start ｜ 参：m@301 正则匹配或分钟分量
  302 ↳ map · 逐项转换 → m.date ｜ 参：m@302 正则匹配或分钟分量
  306 ↳ where · 保留符合条件的元素 → isNegatedMention ｜ 参：m@306 正则匹配或分钟分量
  306 ↳ map · 逐项转换 → m.date ｜ 参：m@306 正则匹配或分钟分量
312–328 isNegatedMention → bool：判定提及是否被否定 ｜ 参：text@312 输入文本；start@312 起始位置
    局：before@313 前文；boundaries@314 分句边界；negative@321 否定词；scope@323 作用域
330–334 hasPositiveIntent → bool：查找肯定意图 ｜ 参：text@330 输入文本；intent@330 意图模式
  330–334 ↳ any · 至少一项命中 ｜ 参：m@330 正则匹配或分钟分量 ｜ 局：after@332 后文
337–369 naturalStudyWindow → NaturalStudyWindow?：解析显式范围或命名时段 ｜ 参：text@337 输入文本
    局：range@339 时间范围；endPeriod@354 终点上下午；start@355 起始位置；end@356 结束位置
    named@360 命名时段候选；entry@361 键值项
  342–353 time → int?：处理上下半天并转分钟 ｜ 参：hour@342 小时；minute@342 分钟值
      period@342 上下午标志 ｜ 局：h@343 换算中的小时；m@344 分钟分量
```

</details>

<a name="src-5"></a>

<details>
<summary>lib/domain/parser.dart · 本地提取</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/parser.dart) · 136 行 · [返回索引](#symbols)

```text
6–10 类型 BasicParseResult ｜ 存：drafts@8 待审任务；questions@9 待澄清问题
  7 BasicParseResult：构造BasicParseResult ｜ 参：drafts@7 待审任务；questions@7 待澄清问题
12–13 parseDrafts → List<StudyTask>：返回基础任务草稿 ｜ 参：input@12 输入内容；now@12 参考时刻
15–136 parseBasicInput → BasicParseResult：同时返回草稿与阻断问题 ｜ 参：input@15 输入内容
    now@15 参考时刻 ｜ 局：drafts@16 待审任务；questions@17 待澄清问题；review@18 复习模式
    preview@19 预习模式；homework@20 作业模式；linkedQuote@21 合并后的引文；sources@22 来源列表
    source@24 输入来源；line@25 当前行；lower@31 小写原文；positiveExam@32 肯定考试
    positiveReview@33 肯定复习；positivePreview@34 肯定预习；positiveHomework@35 肯定作业
    hasActionWord@36 含动作词；subject@51 科目；entry@52 键值项；kind@68 任务种类；dates@71 日期候选
    window@76 学习窗口；deadlines@77 截止日期候选；studyDates@79 学习日期候选；due@81 截止或考试时间
    scheduled@82 学习日；date@90 日期；dueTimeKnown@99 截止时刻是否明确；clock@101 时段或时刻匹配
    hour@104 小时；minute@105 分钟值；period@106 上下午标志；minutes@114 估计分钟
  36 ↳ any · 至少一项命中 → p.hasMatch ｜ 参：p@36 意图匹配器
  53–55 ↳ any · 至少一项命中 → RegExp ｜ 参：s@53 科目候选
  71 ↳ where · 保留符合条件的元素 → isNegatedMention ｜ 参：m@71 匹配项
  73 ↳ every · 检查是否全部满足 → m.date.isBefore ｜ 参：m@73 匹配项
  77–78 ↳ where · 保留符合条件的元素 → RegExp ｜ 参：m@77 匹配项
  79–80 ↳ where · 保留符合条件的元素 → RegExp ｜ 参：m@79 匹配项
  84 ↳ map · 逐项转换 → m.date ｜ 参：m@84 匹配项
  94 ↳ where · 保留符合条件的元素 → deadlines.contains ｜ 参：m@94 匹配项
  94 ↳ map · 逐项转换 → m.date ｜ 参：m@94 匹配项
  95 ↳ firstWhere · 找首个匹配项 → deadlines.contains ｜ 参：m@95 匹配项
```

</details>

<a name="src-6"></a>

<details>
<summary>lib/domain/planner.dart · 确定性排程</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/planner.dart) · 214 行 · [返回索引](#symbols)

```text
3–17 类型 PlanBlock ｜ 存：start@12 时间块或计划起点；end@12 时间块或计划终点；title@13 标题
    subtitle@13 时间块副标题；taskId@14 任务标识；part@15 分段序号
  4–11 PlanBlock：构造PlanBlock ｜ 参：start@5 时间块或计划起点；end@6 时间块或计划终点；title@7 标题
      taskId@8 任务标识；subtitle@9 时间块副标题；part@10 分段序号
  16 minutes：计算块长整分钟
19–28 类型 EveningPlan ｜ 存：blocks@25 时间块列表；unscheduledMinutes@26 未排入分钟表
    needsEstimates@27 缺少估时的任务
  20–21 EveningPlan：构造EveningPlan ｜ 参：blocks@20 时间块列表；unscheduledMinutes@20 未排入分钟表
      needsEstimates@21 缺少估时的任务
31–214 类型 Planner
  32–50 score → double：计算单任务本地优先分 ｜ 参：t@32 任务项；day@32 本地日
      tomorrowSubjects@32 次日课程科目 ｜ 局：due@33 截止或考试时间；days@35 相隔天数
  52–213 generate → EveningPlan：切分晚间并报告未排工作 ｜ 参：tasks@53 任务集合；day@54 本地日
      from@55 计划起点；tomorrowSubjects@56 次日课程科目；order@57 优先顺序
      dependencies@58 前置依赖表；reasons@59 原因表 ｜ 局：start@61 时间块或计划起点
      end@62 时间块或计划终点；cursor@63 排程游标；active@65 符合日期和状态的任务
      needsEstimates@69 缺少估时的任务；rank@71 排序映射；id@72 记录标识；eligible@75 排序候选列表
      byId@84 按编号查询；task@84 任务对象；remaining@85 各任务可排分钟；t@85 任务项
      blocks@86 时间块列表；fixed@87 晚饭及自由时间；studySinceBreak@101 距上次休息的学习分钟
      restMinutes@102 已休息分钟；parts@103 分段计数；active@105 当前命中的固定时段
      b@109 当前固定时段；nextFixed@116 下个固定时段；boundary@120 切块边界；task@123 任务对象
      candidate@124 候选任务；opening@133 窗口开放分钟；time@135 本地时刻；available@149 可用分钟
      needed@168 还需休息分钟；length@169 本段分钟；until@170 段结束时刻；length@184 本段分钟
      until@191 段结束时刻
    65–68 ↳ where · 符合日期和状态的任务 → t.done ｜ 参：t@65 任务项
    69 ↳ where · 保留符合条件的元素 → t.remainingSeconds == 0 ｜ 参：t@69 任务项
    70 ↳ map · 逐项转换 → t.id ｜ 参：t@70 任务项
    73 ↳ putIfAbsent · 首次写入默认值
    75 ↳ where · 保留符合条件的元素 → t.remainingSeconds > 0 ｜ 参：t@75 任务项
    76–83 ↳ sort · 比较排序键 → advice ｜ 参：a@76 比较左项；b@76 时间块或排序右项
        局：advice@77 当日建议；priority@80 优先级比较值
    106 ↳ where · 保留符合条件的元素 → cursor.isBefore ｜ 参：b@106 时间块或排序右项
    117 ↳ firstWhere · 找首个匹配项 → b.start.isAfter ｜ 参：b@117 时间块或排序右项
    118 ↳ orElse · 无匹配时给出回退值 → PlanBlock
    121–122 windowTime → DateTime：将分钟映到规划日时刻 ｜ 参：minute@121 分钟值
    126–128 ↳ every · 检查是否全部满足 → byId ｜ 参：id@126 记录标识
    190 ↳ reduce · 汇总为最小值 ｜ 参：a@190 比较左项；b@190 时间块或排序右项
    210 ↳ where · 保留符合条件的元素 → e.value > 0 ｜ 参：e@210 当前条目或异常
```

</details>

<a name="src-7"></a>

<details>
<summary>lib/domain/study_state.dart · 快照及记录类型</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/study_state.dart) · 220 行 · [返回索引](#symbols)

```text
存：_unchanged@6 保留原值哨兵
8–19 _snapshotTask → StudyTask：校验快照中的任务 ｜ 参：value@8 当前值 ｜ 局：json@9 JSON内容
    requiredFields@11 必填键集合
21–38 类型 TextEvidence ｜ 存：id@24 记录标识；text@24 输入文本；createdAt@25 记录创建时间
    feedback@26 是否为反馈
  22–23 TextEvidence：构造TextEvidence ｜ 参：id@22 记录标识；text@22 输入文本
      createdAt@23 记录创建时间；feedback@23 是否为反馈
  27–30 toJson → Map<String, dynamic>：输出可序列化字段
  31–37 TextEvidence.fromJson：解析带来源的文字记录 ｜ 参：j@31 JSON对象
40–67 类型 StudyFocusRecord ｜ 存：id@44 记录标识；taskId@44 任务标识；taskTitle@44 任务标题副本
    subject@44 科目；startedAt@45 开始时间；endedAt@45 结束时间；focusedSeconds@46 实际专注秒
  41–43 StudyFocusRecord：构造StudyFocusRecord ｜ 参：id@41 记录标识；taskId@41 任务标识
      taskTitle@42 任务标题副本；subject@42 科目；startedAt@42 开始时间；endedAt@43 结束时间
      focusedSeconds@43 实际专注秒
  47–51 toJson → Map<String, dynamic>：输出可序列化字段
  52–66 StudyFocusRecord.fromJson：校验专注时间段与秒数 ｜ 参：j@52 JSON对象 ｜ 局：fields@53 字段集合
      start@56 起始位置；end@57 结束位置；seconds@58 秒数
69–132 类型 PlanAdvice ｜ 存：order@77 优先顺序；dependencies@78 前置依赖表；reasons@79 原因表
    suggestions@80 可选建议
  70–72 PlanAdvice：构造PlanAdvice ｜ 参：order@70 优先顺序；dependencies@71 前置依赖表
      reasons@72 原因表；suggestions@72 可选建议
  75 ↳ map · 逐项转换 → MapEntry ｜ 参：id@75 记录标识；values@75 值集合
  81–84 toJson → Map<String, dynamic>：输出可序列化字段
    83 ↳ map · 逐项转换 → task.toJson ｜ 参：task@83 任务对象
  85–131 PlanAdvice.fromJson：校验建议及依赖图 ｜ 参：j@85 JSON对象 ｜ 局：fields@86 字段集合
      order@88 优先顺序；rawDependencies@90 原始依赖；rawReasons@91 原始理由
      dependencies@95 前置依赖表；edges@96 边数；entry@97 键值项；id@98 记录标识；values@99 值集合
      visited@107 已完成遍历点；visiting@108 当前递归路径；id@118 记录标识；suggestions@121 可选建议
    109–117 visit → void：深度优先验环 ｜ 参：id@109 记录标识 ｜ 局：prior@113 前置任务
    123 ↳ map · 逐项转换 → task.id ｜ 参：task@123 任务对象
    124 ↳ any · 至少一项命中 → task.editTargetId.isNotEmpty ｜ 参：task@124 任务对象
    128–129 ↳ map · 逐项转换 → MapEntry ｜ 参：id@128 记录标识；reason@128 原因
134–220 类型 StudySnapshot ｜ 存：maxEvidenceRecords@135 来源保留上限；tasks@145 快照中的任务列表
    drafts@145 待审任务；history@146 活动记录；tomorrowSubjects@147 次日课程科目
    coursesDate@148 课程所属日；deletePhotos@149 清理照片偏好；evidence@150 文字证据
    focusRecords@151 专注记录；adviceByDate@152 按日建议表
  136–140 StudySnapshot：构造StudySnapshot ｜ 参：tasks@136 快照中的任务列表；drafts@136 待审任务
      history@137 活动记录；tomorrowSubjects@137 次日课程科目；coursesDate@138 课程所属日
      deletePhotos@138 清理照片偏好；evidence@139 文字证据；focusRecords@139 专注记录
      adviceByDate@140 按日建议表
  154–163 copyWith → StudySnapshot：生成保留未改字段的副本 ｜ 参：tasks@154 快照中的任务列表
      drafts@154 待审任务；history@155 活动记录；tomorrowSubjects@155 次日课程科目
      coursesDate@156 课程所属日；deletePhotos@156 清理照片偏好；evidence@157 文字证据
      focusRecords@157 专注记录；adviceByDate@158 按日建议表
  165–174 toJson → Map<String, dynamic>：输出可序列化字段
    166 ↳ map · 逐项转换 → task.toJson ｜ 参：task@166 任务对象
    167 ↳ map · 逐项转换 → task.toJson ｜ 参：task@167 任务对象
    168 ↳ map · 逐项转换 → entry.toJson ｜ 参：entry@168 键值项
    171 ↳ map · 逐项转换 → item.toJson ｜ 参：item@171 当前元素
    172 ↳ map · 逐项转换 → record.toJson ｜ 参：record@172 专注记录项
    173 ↳ map · 逐项转换 → MapEntry ｜ 参：day@173 本地日；advice@173 当日建议
  176–219 StudySnapshot.fromJson：校验整库引用与累计量 ｜ 参：j@176 JSON对象
      局：fields@177 字段集合；confirmed@183 已确认任务集合；drafts@184 待审任务
      subjects@190 科目选项；evidence@192 文字证据；focus@194 专注数据；focusedByTask@198 每任务累计秒
      record@199 专注记录项；rawAdvice@206 原始建议；advice@208 当日建议
    181–182 tasks → List<StudyTask>：解析任务数组并检查快照任务 ｜ 参：name@181 字段名
    185 ↳ map · 逐项转换 → task.id ｜ 参：task@185 任务对象
    186–187 ↳ any · 至少一项命中 → task.suggested ｜ 参：task@186 任务对象
    193 ↳ map · 逐项转换 → TextEvidence.fromJson ｜ 参：item@193 当前元素
    195 ↳ map · 逐项转换 → StudyFocusRecord.fromJson ｜ 参：item@195 当前元素
    196 ↳ map · 逐项转换 → item.id ｜ 参：item@196 当前元素
    197 ↳ map · 逐项转换 → item.id ｜ 参：item@197 当前元素
    200 ↳ update · 更新弹窗选择 → seconds ｜ 参：seconds@200 秒数
    201 ↳ ifAbsent · 首条计时初始化
    203 ↳ any · 至少一项命中 → focusedByTask ｜ 参：task@203 任务对象
    208–211 ↳ map · 逐项转换 → jsonDate ｜ 参：day@208 本地日；item@208 当前元素
    214 ↳ map · 逐项转换 → HistoryEntry.fromJson ｜ 参：item@214 当前元素
```

</details>

<a name="src-8"></a>

<details>
<summary>lib/domain/task.dart · 任务与日期工具</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/task.dart) · 282 行 · [返回索引](#symbols)

```text
存：_unchanged@7 保留原值哨兵
9 类型 TaskKind ｜ 值：homework@9 作业类别；exam@9 考试类别；review@9 复习类别；preview@9 预习类别
11–198 类型 StudyTask ｜ 存：jsonFieldNames@12 允许的序列化字段；id@47 记录标识；title@47 标题
    subject@47 科目；due@48 截止或考试时间；deferredUntil@48 延期至该日；scheduledFor@48 指定学习日
    minutes@49 估计分钟；difficulty@49 难度；spentSeconds@49 已专注秒；remainingSeconds@49 剩余秒
    windowStartMinute@50 窗口起始分钟；windowEndMinute@50 窗口终止分钟；kind@51 任务种类
    weak@52 薄弱标记；done@52 完成标记；suggested@52 是否建议；dueTimeKnown@52 截止时刻是否明确
    steps@53 步骤；sourceCaptureId@54 来源编号；sourceQuote@54 来源原文；reason@54 原因
    editTargetId@54 被改任务编号；editBaseHash@54 原版摘要
  20–44 StudyTask：构造StudyTask ｜ 参：id@21 记录标识；title@22 标题；subject@23 科目
      due@24 截止或考试时间；minutes@25 估计分钟；kind@26 任务种类；difficulty@27 难度
      weak@28 薄弱标记；done@29 完成标记；spentSeconds@30 已专注秒；remainingSeconds@31 剩余秒
      steps@32 步骤；deferredUntil@33 延期至该日；sourceCaptureId@34 来源编号；sourceQuote@35 来源原文
      reason@36 原因；suggested@37 是否建议；dueTimeKnown@38 截止时刻是否明确
      scheduledFor@39 指定学习日；windowStartMinute@40 窗口起始分钟；windowEndMinute@41 窗口终止分钟
      editTargetId@42 被改任务编号；editBaseHash@43 原版摘要
  56 remaining：剩余秒向上取整成分钟
  58–110 copyWith → StudyTask：生成保留未改字段的副本 ｜ 参：id@59 记录标识；title@60 标题
      subject@61 科目；due@62 截止或考试时间；minutes@63 估计分钟；kind@64 任务种类
      difficulty@65 难度；weak@66 薄弱标记；done@67 完成标记；spentSeconds@68 已专注秒
      remainingSeconds@69 剩余秒；steps@70 步骤；deferredUntil@71 延期至该日
      sourceCaptureId@72 来源编号；sourceQuote@73 来源原文；reason@74 原因；suggested@75 是否建议
      dueTimeKnown@76 截止时刻是否明确；scheduledFor@77 指定学习日；windowStartMinute@78 窗口起始分钟
      windowEndMinute@79 窗口终止分钟；editTargetId@80 被改任务编号；editBaseHash@81 原版摘要
  112–137 toJson → Map<String, dynamic>：输出可序列化字段
  139–197 StudyTask.fromJson：还原任务并校验时段 ｜ 参：j@139 JSON对象 ｜ 局：kind@144 任务种类
      minutes@145 估计分钟；spent@147 已用秒；dueTimeKnown@148 截止时刻是否明确
      due@149 截止或考试时间；windowStart@153 起始分钟；windowEnd@155 终止分钟
      editTargetId@161 被改任务编号；editBaseHash@162 原版摘要
    142–143 field → dynamic：缺字段回退读取器 ｜ 参：name@142 字段名；fallback@142 默认值
201–204 taskEditHash → Future<String>：为编辑基线生成摘要 ｜ 参：task@201 任务对象
    局：hash@202 任务摘要
  203 ↳ map · 逐项转换 → byte.toRadixString ｜ 参：byte@203 当前字节
206–209 _calendarJsonDate → DateTime：校验日历日期序列化 ｜ 参：value@206 当前值
211–226 类型 HistoryEntry ｜ 存：message@213 用户提示；time@214 本地时刻
  212 HistoryEntry：构造HistoryEntry ｜ 参：message@212 用户提示；time@212 本地时刻
  215–218 toJson → Map<String, dynamic>：输出可序列化字段
  219–225 HistoryEntry.fromJson：还原历史记录 ｜ 参：j@219 JSON对象
228–254 englishHistoryMessage → String：转换旧版历史文案 ｜ 参：message@228 用户提示
    局：prefixes@229 历史前缀对照；entry@236 键值项；added@241 新增计数匹配；focused@245 专注记录匹配
256–257 kindName → String：获取任务类型显示名 ｜ 参：kind@256 任务种类
261–272 normalizeSubject → String：归一化科目别名 ｜ 参：subject@261 科目
274 dayOnly → DateTime：去掉时分秒 ｜ 参：d@274 日期对象
275–276 calendarDayAfter → DateTime：以日历进位跨日 ｜ 参：d@275 日期对象；days@275 相隔天数
277–278 sameCalendarDay → bool：比较本地年月日 ｜ 参：a@277 比较左项；b@277 比较右项
279–280 calendarDateKey → String：生成日期键 ｜ 参：d@279 日期对象
281–282 clockTime → String：格式化时分 ｜ 参：d@281 日期对象
```

</details>

<a name="src-9"></a>

<details>
<summary>lib/domain/validation.dart · 输入校验</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/domain/validation.dart) · 80 行 · [返回索引](#symbols)

```text
2–8 jsonFields → void：限定允许和必需键 ｜ 参：value@2 当前值；allowed@2 允许字段；required@3 必填字段
  4 ↳ any · 至少一项命中 → allowed.contains ｜ 参：key@4 受检字段名
  5 ↳ any · 至少一项命中 → value.containsKey ｜ 参：key@5 受检字段名
10–15 jsonString → String：校验字符串和长度 ｜ 参：value@10 当前值；max@10 上限；empty@10 是否接受空串
17–22 jsonInt → int：校验整数区间 ｜ 参：value@17 当前值；min@17 下限；max@17 上限
24–27 jsonBool → bool：强制布尔类型 ｜ 参：value@24 当前值
29–34 jsonObject → Map<String, dynamic>：校验字符串键对象 ｜ 参：value@29 当前值
36–41 jsonList → List<dynamic>：校验数组及数量 ｜ 参：value@36 当前值；max@36 上限
43–46 jsonStrings → List<String>：验证字符串列表 ｜ 参：value@43 当前值；max@43 上限
    textMax@43 字符串长度上限
  45 ↳ map · 逐项转换 → jsonString ｜ 参：item@45 当前元素
49–73 jsonDate → DateTime：严格解析日历或时间戳 ｜ 参：value@49 当前值；dateOnly@49 仅自然日
    局：text@50 输入文本；match@51 正则命中；year@57 年；month@58 月；day@59 本地日
    calendar@60 日历日期；zone@66 时区后缀
75–80 uniqueIds → void：拒绝重复编号 ｜ 参：ids@75 标识集合 ｜ 局：seen@76 去重用集合
  77 ↳ any · 至少一项命中 → seen.add ｜ 参：id@77 记录标识
```

</details>

<a name="src-10"></a>

<details>
<summary>lib/main.dart · 应用入口</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/main.dart) · 11 行 · [返回索引](#symbols)

```text
6–11 main → Future<void>：初始化Flutter并运行应用 ｜ 局：store@8 学习控制器
```

</details>

<a name="src-11"></a>

<details>
<summary>lib/services/hosted_ai.dart · 托管请求与会话</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/hosted_ai.dart) · 483 行 · [返回索引](#symbols)

```text
11–17 类型 HostedAiException ｜ 存：code@13 错误代号；message@14 用户提示
  12 HostedAiException：构造HostedAiException ｜ 参：code@12 错误代号；message@12 用户提示
  16 toString → String：生成异常显示文本
19–41 类型 HostedAiStatus ｜ 存：authenticated@32 会话认证状态；configured@33 服务配置可用性
    requiresInvite@34 需要邀请码；provider@35 文本服务商；model@36 文本模型；remaining@37 本日可用次数
    dailyLimit@38 当日限额；speechProvider@39 语音服务商；speechModel@39 语音模型；error@40 错误信息
  20–31 HostedAiStatus：构造HostedAiStatus ｜ 参：authenticated@21 会话认证状态
      configured@22 服务配置可用性；requiresInvite@23 需要邀请码；provider@24 文本服务商
      model@25 文本模型；remaining@26 本日可用次数；dailyLimit@27 当日限额
      speechProvider@28 语音服务商；speechModel@29 语音模型；error@30 错误信息
44–483 类型 HostedAiGateway ｜ 存：_client@55 HTTP客户端；_origin@56 已验证服务源；_csrf@57 防跨站令牌
    _cookie@58 原生会话Cookie；_lastError@59 最近错误；_closed@60 连接已关闭；_timeout@61 请求期限
    _maxResponseBytes@62 响应字节上限；speechProvider@162 语音服务商；speechModel@163 语音模型
  45–53 HostedAiGateway：构造HostedAiGateway ｜ 参：client@45 AI客户端；origin@45 服务源
  64–70 unavailableReason：解释当前不可用原因
  72–89 status → Future<HostedAiStatus>：读取会话及模型配置 ｜ 参：error@76 错误信息
      局：value@74 当前值
  91–102 signIn → Future<HostedAiStatus>：用邀请码建立会话 ｜ 参：inviteCode@91 邀请码
  104–116 signOut → Future<void>：注销并清理客户端凭据 ｜ 局：current@106 当前状态
  118–160 send → Future<Map<String, dynamic>>：发送授权的文本操作 ｜ 参：operation@119 请求操作
      input@120 输入内容；consent@121 单次同意 ｜ 局：current@132 当前状态
  166–213 transcribe → Future<String>：上传单段WAV并取转写 ｜ 参：wav@166 WAV字节
      consent@166 单次同意 ｜ 局：session@179 会话数据；result@199 返回值；text@205 输入文本
  215–268 _status → HostedAiStatus：解码会话状态 ｜ 参：value@215 当前值
      局：authenticated@216 会话认证状态；configured@217 服务配置可用性；requiresInvite@218 需要邀请码
      remaining@219 本日可用次数；dailyLimit@220 当日限额；provider@221 文本服务商；model@222 文本模型
      speechHost@223 语音主机名；speechName@224 语音模型名；token@225 会话令牌；error@226 错误信息
  270–400 _request → Future<Map<String, dynamic>>：组装会话头并受限读取响应 ｜ 参：method@271 HTTP方法
      path@272 请求路径；body@273 请求体；audio@274 音频负载；csrf@275 是否附防跨站令牌
      _@394 忽略的回传值 ｜ 局：origin@277 服务源
    282–381 ↳ await · 执行限时HTTP收发 ｜ 局：request@283 请求对象；response@311 响应对象
        bytes@319 字节数据；chunk@320 数据分片；header@330 页头；match@332 正则命中；text@370 输入文本
        value@372 当前值
      313 ↳ listen · 建空订阅以取消超限响应 ｜ 参：_@313 忽略的回传值
  402–431 _httpError → HostedAiException：将HTTP失败转为领域错误 ｜ 参：status@402 状态值
  433–451 _validOrigin → Uri?：限制允许的服务源 ｜ 参：uri@433 解析后地址
  453–474 _checkDepth → void：检查响应嵌套深度 ｜ 参：text@453 输入文本 ｜ 局：depth@454 嵌套深度
      quoted@455 字符串内；escaped@456 转义状态；c@457 当前码元
  476–482 close → void：关闭持有资源
```

</details>

<a name="src-12"></a>

<details>
<summary>lib/services/hosted_ai_platform.dart · 原生HTTP策略</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/hosted_ai_platform.dart) · 22 行 · [返回索引](#symbols)

```text
3 createHostedClient → http.Client：创建平台HTTP客户端
4 hostedUsesBrowserCookies：标识Cookie是否浏览器托管
6–22 hostedOrigin → Uri?：解析平台API源 ｜ 局：value@7 当前值；uri@9 解析后地址
```

</details>

<a name="src-13"></a>

<details>
<summary>lib/services/hosted_ai_platform_web.dart · Web同源策略</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/hosted_ai_platform_web.dart) · 10 行 · [返回索引](#symbols)

```text
4 createHostedClient → http.Client：创建携带凭据的浏览器客户端
5 hostedUsesBrowserCookies：标识Cookie是否浏览器托管
6–10 hostedOrigin → Uri?：使用浏览器同源地址 ｜ 局：uri@7 解析后地址
```

</details>

<a name="src-14"></a>

<details>
<summary>lib/services/media_cleanup.dart · 条件导出照片处理实现</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/media_cleanup.dart) · 1 行 · [返回索引](#symbols)

仅含条件导出：`dart.library.io` 可用时导出 `media_cleanup_io.dart`，其他平台使用 `media_cleanup_stub.dart`。

```text
```

</details>

<a name="src-15"></a>

<details>
<summary>lib/services/media_cleanup_io.dart · 本机照片清理</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/media_cleanup_io.dart) · 37 行 · [返回索引](#symbols)

```text
存：_photoKey@5 照片路径表键
6–9 deleteLocalPhoto → Future<void>：删除单张本地照片 ｜ 参：path@6 本机照片路径
    局：file@7 图片文件
11–18 retainLocalPhoto → Future<void>：记录保留照片路径 ｜ 参：path@11 本机照片路径
    局：prefs@12 本地偏好；paths@13 已保留路径
20–37 clearRetainedPhotos → Future<void>：清理全部已登记照片 ｜ 参：_@27 忽略的回传值
    局：prefs@21 本地偏好；paths@22 已保留路径；failed@23 部分操作失败；path@24 本机照片路径
```

</details>

<a name="src-16"></a>

<details>
<summary>lib/services/media_cleanup_stub.dart · 非文件平台的空实现</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/media_cleanup_stub.dart) · 3 行 · [返回索引](#symbols)

```text
1 deleteLocalPhoto → Future<void>：不支持本机文件，不执行删除 ｜ 参：path@1 本机照片路径
2 retainLocalPhoto → Future<void>：不支持本机文件，不登记路径 ｜ 参：path@2 本机照片路径
3 clearRetainedPhotos → Future<void>：不支持本机文件，无路径可清
```

</details>

<a name="src-17"></a>

<details>
<summary>lib/services/study_ai.dart · 模型语义验证</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/study_ai.dart) · 980 行 · [返回索引](#symbols)

```text
10–16 类型 AiException ｜ 存：code@12 错误代号；message@13 用户提示
  11 AiException：构造AiException ｜ 参：code@11 错误代号；message@11 用户提示
  15 toString → String：生成异常显示文本
18–23 类型 ClarificationRequired ｜ 存：questions@22 待澄清问题
  19 ClarificationRequired：构造ClarificationRequired ｜ 参：questions@19 待澄清问题
26–980 类型 StudyAiClient ｜ 存：gateway@29 服务网关；_ownsGateway@30 是否负责关闭网关
    _closed@31 连接已关闭；_random@32 安全随机源；_reviewIntent@513 复习模式；_moveIntent@514 移动模式
    _deadlineIntent@515 截止模式；_weeklyIntent@516 周期一周模式；_spacedIntent@517 分散复习模式
    _mistakeIntent@518 重复错题模式；_actionIntent@534 可执行意图模式；_workIntent@549 学习动作模式
    _studyIntent@692 学习意图模式
  27 StudyAiClient：构造StudyAiClient ｜ 参：gateway@27 服务网关
  34–93 extractTasks → Future<List<StudyTask>>：提取校验并展开草稿 ｜ 参：text@35 输入文本
      captureId@36 本次采集编号；now@37 参考时刻；context@38 学习快照；consent@39 单次同意
      局：wire@51 请求上下文；response@52 响应对象；questions@57 待澄清问题；rawTasks@59 原始任务数组
      clauses@60 分句集合；positive@61 有效分句；tasks@68 任务集合；value@69 当前值；raw@70 未解析值
      task@71 任务对象；resolved@74 编辑解析结果
    58 ↳ map · 逐项转换 → _string ｜ 参：value@58 当前值
  95–164 advisePlan → Future<PlanAdvice>：请求并验证某日建议 ｜ 参：context@96 学习快照；day@97 本地日
      now@98 参考时刻；consent@99 单次同意 ｜ 局：selected@102 当前选择；eligible@107 可排任务
      wire@117 请求上下文；response@118 响应对象；known@124 可引用的任务ID集合
      order@125 合法的优先编号列表；dependencies@130 前置依赖表；rawDependencies@131 原始依赖
      entry@133 映射条目；values@134 值集合；visiting@141 当前递归路径；visited@142 已完成遍历点
      id@150 记录标识；rawReasons@151 原始理由；reasons@153 原因表；entry@154 映射条目
    107–113 ↳ where · 保留符合条件的元素 → task.kind != TaskKind.exam ｜ 参：task@107 任务对象
    120 ↳ map · 逐项转换 → task.id ｜ 参：task@120 任务对象
    124 ↳ map · 逐项转换 → task.id ｜ 参：task@124 任务对象
    126 ↳ map · 逐项转换 → _string ｜ 参：value@126 当前值
    127 ↳ any · 至少一项命中 → known.contains ｜ 参：id@127 记录标识
    134 ↳ map · 逐项转换 → _string ｜ 参：value@134 当前值
    135 ↳ any · 至少一项命中 → known.contains ｜ 参：id@135 记录标识
    143–149 visit → void：深度优先验环 ｜ 参：id@143 记录标识 ｜ 局：dependency@146 依赖目标
    160–162 ↳ map · 逐项转换 → _task ｜ 参：value@160 当前值
  166–169 _authorize → void：检查托管权限与授权 ｜ 参：consent@166 单次同意
  171–190 _request → Future<Map<String, dynamic>>：发送文本请求，检查结束原因并解析首条模型消息
      参：operation@171 请求操作；input@171 输入内容；error@186 错误信息；_@189 忽略的回传值
      局：envelope@173 封包；choices@175 模型候选数组；choice@177 当前模型回答
      message@178 上游消息对象；content@182 回答正文
  192–255 _context → Map<String, dynamic>：构造裁剪后的学习上下文 ｜ 参：state@192 当前学习状态
      now@192 参考时刻；day@192 本地日；excludeCaptureId@192 排除本次采集
      excludeSourceText@192 排除重复原文 ｜ 局：ids@194 标识集合；evidence@198 文字证据
      history@201 活动记录；focus@203 未晚于现在的专注记录；coursesDate@205 课程所属日
      relevantCourses@206 课程日期匹配
    194 ↳ map · 逐项转换 → task.id ｜ 参：task@194 任务对象
    198–199 ↳ where · 保留符合条件的元素 → item.id != excludeCaptureId ｜ 参：item@198 当前元素
    200 ↳ sort · 比较排序键 → b.createdAt.compareTo ｜ 参：a@200 比较左项；b@200 比较右项
    201 ↳ where · 保留符合条件的元素 → item.time.isAfter ｜ 参：item@201 当前元素
    202 ↳ sort · 比较排序键 → b.time.compareTo ｜ 参：a@202 比较左项；b@202 比较右项
    203 ↳ where · 保留符合条件的元素 → item.endedAt.isAfter ｜ 参：item@203 当前元素
    204 ↳ sort · 比较排序键 → b.endedAt.compareTo ｜ 参：a@204 比较左项；b@204 比较右项
    213 ↳ where · 保留符合条件的元素 → task.weak ｜ 参：task@213 任务对象
    213 ↳ map · 逐项转换 → task.subject ｜ 参：task@213 任务对象
    218–233 ↳ map · 逐项转换 ｜ 参：task@218 任务对象
      230–232 ↳ map · 逐项转换 ｜ 参：entry@230 映射条目
    234–238 ↳ map · 逐项转换 ｜ 参：entry@234 映射条目
    239–243 ↳ map · 逐项转换 ｜ 参：record@239 专注记录项
    244–248 ↳ map · 逐项转换 ｜ 参：item@244 当前元素
  257–446 _task → StudyTask：将模型记录转为有证据的任务 ｜ 参：value@257 当前值；now@258 参考时刻
      wireContext@258 已发送的上下文；suggestionOnly@259 只允许建议；sourceText@259 原始文本
      captureId@259 本次采集编号 ｜ 局：title@264 标题；subject@265 科目；kind@266 任务种类
      origin@271 服务源；quote@277 逐字引文；citedId@278 引用证据编号；basis@279 建议依据类别
      basisValue@280 依据具体值；evidence@284 文字证据；prefs@291 本地偏好；values@292 值集合
      targetId@308 编辑目标编号；repeat@309 重复间隔天；repeatUntil@310 重复边界
      linkedQuote@315 合并后的引文；groundedQuote@318 可追溯引文；clause@319 当前分句
      workClauses@320 学习动作分句；workClause@323 合并动作原文；moving@333 移动请求
      scheduled@334 学习日；windowStart@335 起始分钟；windowEnd@336 终止分钟
      studyClause@341 学习时间分句；related@343 关联时间证据；base@347 基准分句
      correction@348 纠正时间；requestedDay@349 指定日期；requestedWindow@351 指定时段
      clocks@352 时钟候选；requestedClock@357 指定钟点；knownTime@359 精确时刻标记
      due@360 截止或考试时间；raw@362 未解析值；event@372 考试事件；proposedMinutes@373 模型估时
      statedMinutes@375 用户明示分钟；minutes@377 估计分钟；difficulty@378 难度
      review@379 复习或预习标志；examReview@380 考前复习资格；supportedWork@381 具备学习依据
      bound@383 学习期限；explicitWindow@385 已明示窗口；choosesDay@386 带排期选择
      proposedSchedule@387 推断性时段；effectiveDay@388 实际采用日期；reason@432 原因；steps@433 步骤
    285 ↳ where · 保留符合条件的元素 → item ｜ 参：item@285 当前元素
    324 ↳ any · 至少一项命中 → quote.contains ｜ 参：part@324 分段序号
    433 ↳ map · 逐项转换 → _string ｜ 参：item@433 当前元素
  448–451 _wireKind → String：映射协议任务类型 ｜ 参：kind@448 任务种类
  452 _dateOnly → DateTime：取本地年月日 ｜ 参：value@452 当前值
  453 _sameDay → bool：比较日历日 ｜ 参：a@453 比较左项；b@453 比较右项
  454 _dateKey → String：格式化协议日期 ｜ 参：value@454 当前值
  455–460 _validLocalDate → bool：拒绝日期进位 ｜ 参：raw@455 未解析值 ｜ 局：match@456 正则命中
      date@458 日期
  462–469 _supportsDate → bool：检查日期有无原文支持 ｜ 参：quote@462 逐字引文；due@462 截止或考试时间
      now@462 参考时刻；moveDestination@462 解析移动目的地 ｜ 局：supported@467 可验证日期
  471–479 _groundedDate → DateTime?：从分句还原事实日期 ｜ 参：clause@471 当前分句；now@471 参考时刻
      moveDestination@471 解析移动目的地 ｜ 局：match@472 正则命中
  481–484 _recurrenceEnd → DateTime?：解析并限制重复终点 ｜ 参：clause@481 当前分句；now@481 参考时刻
      局：cue@482 截止提示词
  486–489 _mentionsSubject → bool：识别同科别名 ｜ 参：text@486 输入文本；subject@486 科目
    488 ↳ replaceAllMapped · 替换为标准科目 ｜ 参：match@488 正则命中
  491–506 _clockMinutes → Set<int>：钟点换算分钟 ｜ 参：quote@491 逐字引文 ｜ 局：clocks@492 时钟候选
      m@493 匹配项；hour@496 小时；minute@497 分钟值
  508–512 _supportsTime → bool：核实原文时刻 ｜ 参：quote@508 逐字引文；due@508 截止或考试时间
      局：clocks@509 时钟候选
  519–521 _clauses → List<String>：拆分中英文分句 ｜ 参：text@519 输入文本
    521 ↳ map · 逐项转换 → part.trim ｜ 参：part@521 分段序号
    521 ↳ where · 保留符合条件的元素 → part.isNotEmpty ｜ 参：part@521 分段序号
  523–532 _actionableClause → bool：筛选肯定动作句 ｜ 参：clause@523 当前分句
  540–541 _question → String：按原文语言生成澄清 ｜ 参：source@540 当前原文；zh@540 中文问句
      en@540 英文问句
  543–547 _otherSubject → bool：排除其他科目的绑定 ｜ 参：clause@543 当前分句；subject@543 科目
      局：subjects@544 科目选项
    545–546 ↳ any · 至少一项命中 → normalizeSubject ｜ 参：other@545 其他科目
  553–557 _studyWorkClauses → List<String>：查找同科学习动作 ｜ 参：source@553 当前原文
      quote@553 逐字引文；subject@553 科目
    554–556 ↳ where · 保留符合条件的元素 → _deadlineIntent.hasMatch ｜ 参：part@554 分段序号
  561–590 _relatedTiming：关联后续时间与改口 ｜ 参：source@562 当前原文；work@562 学习原句
      subject@562 科目 ｜ 形：anchor@561 时间锚点；correction@561 纠正时间
      局：index@563 引文起点或任务下标；anchor@565 时间锚点；previous@567 上一项；rest@574 后续文本
      rephrase@575 改口标记；answer@579 澄清回答；replacesWindow@582 替换既有窗口
      timing@585 新时间表达
  592–608 _checkSharedWindows → void：核算相同窗口容量 ｜ 参：tasks@592 任务集合；source@592 当前原文
      局：totals@594 同窗时长累计；task@595 任务对象；day@596 本地日；start@597 起始位置
      end@597 结束位置；slot@599 日期及窗口键；minutes@600 估计分钟；total@601 累计值
  610–624 _taskClause → String：将任务绑定到相关分句 ｜ 参：quote@610 逐字引文；subject@610 科目
      kind@610 任务种类 ｜ 局：clauses@611 分句集合；deadlines@613 截止日期候选
      subjectClauses@617 同科分句；relevant@619 相关分句；typed@620 匹配任务类型的分句
    613 ↳ where · 保留符合条件的元素 → _deadlineIntent.hasMatch ｜ 参：part@613 分段序号
    617–618 ↳ where · 保留符合条件的元素 → _mentionsSubject ｜ 参：clause@617 当前分句
    620–622 ↳ where · 保留符合条件的元素 → kind == TaskKind.exam ｜ 参：clause@620 当前分句
  626–632 _vagueReview → bool：识别无法定位的复习请求 ｜ 参：text@626 输入文本；context@626 学习快照
      局：stripped@628 去冗词的意图文本
    631 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.exam ｜ 参：task@631 任务对象
  634–641 _wireDate → DateTime?：转换协议时间 ｜ 参：value@634 当前值 ｜ 局：raw@636 未解析值
  643–690 _resolveEdit → Future<StudyTask>：定位唯一旧任务并携带编辑基线 ｜ 参：draft@643 当前草稿
      source@643 当前原文；context@643 学习快照；now@643 参考时刻 ｜ 局：lower@648 小写原文
      destination@649 目标日；mentions@650 日期提及；oldDates@651 旧日期集
      candidates@652 可能的被改任务；named@661 命名时段候选；target@668 匹配目标
      duration@672 明示时长；window@673 学习窗口；moveDeadline@674 移动截止或考试
      movedDue@675 移动后的截止；due@678 截止或考试时间
    651 ↳ where · 保留符合条件的元素 → destination == null ｜ 参：mention@651 日期提及
    652–660 ↳ where · 保留符合条件的元素 ｜ 参：task@652 任务对象 ｜ 局：oldDay@658 原任务日期
      659 ↳ any · 至少一项命中 → _sameDay ｜ 参：mention@659 日期提及
    661 ↳ where · 保留符合条件的元素 → lower.contains ｜ 参：task@661 任务对象
  696–704 _statedRepeatDays → int?：解析用户指定频率 ｜ 参：clause@696 当前分句
      局：every@698 重复模式匹配；number@701 数值
  706–739 _canSuggestExamReview → bool：判断可否建议考前复习 ｜ 参：kind@706 任务种类
      subject@706 科目；source@706 当前原文；now@706 参考时刻 ｜ 局：goal@708 复习目标日
      clauses@710 分句集合；exams@711 同科考试候选；inheritsSubject@717 允许继承科目
      clause@718 当前分句；mistakes@719 错题信号；subjects@724 科目选项；remainder@732 去意图后残词
    711–712 ↳ where · 保留符合条件的元素 → hasPositiveIntent ｜ 参：clause@711 当前分句
    713–714 ↳ any · 至少一项命中 → normalizeSubject ｜ 参：clause@713 当前分句
    725–726 ↳ any · 至少一项命中 → normalizeSubject ｜ 参：other@725 其他科目
  741–745 _proposedStudy → StudyTask：校验模型提出的学习日 ｜ 参：task@741 任务对象
  747–789 _expand → List<StudyTask>：展开重复模板 ｜ 参：task@747 任务对象；raw@747 未解析值
      source@747 当前原文；now@747 参考时刻 ｜ 局：interval@748 重复间隔；until@749 段结束时刻
      clause@750 当前分句；statedInterval@751 用户声明间隔；inferred@752 推断节奏
      boundary@768 切块边界；groundedEnd@769 来源考试边界；statedEnd@770 明示结束日
      start@774 起始位置；days@775 相隔天数；examEnd@780 以考试为界；occurrence@781 单次模板
      occurrences@782 展开结果；day@783 本地日
  791–802 _examBoundary → DateTime?：确定同科考试边界 ｜ 参：source@791 当前原文；now@791 参考时刻
      subject@791 科目 ｜ 局：result@792 返回值；clause@793 当前分句；date@796 日期
  804–819 _examSubject → String：抽取考试科目 ｜ 参：clause@804 当前分句；tasks@804 任务集合
      局：lower@805 小写原文；task@806 任务对象；english@809 英文科目匹配；spoken@812 口述科目匹配
      chinese@814 中文科目匹配
  821–842 _retainExamFacts → void：补回明确考试事实 ｜ 参：tasks@821 任务集合；clauses@821 分句集合
      now@821 参考时刻；captureId@821 本次采集编号 ｜ 局：clause@822 当前分句；date@824 日期
      subject@826 科目；undated@831 未定日期项
    827–828 ↳ any · 至少一项命中 → task.kind == TaskKind.exam ｜ 参：task@827 任务对象
    831–832 ↳ indexWhere · 查找考试索引 ｜ 参：task@831 任务对象
  844–859 _retainFocusedReview → void：保留错题定向复习 ｜ 参：tasks@844 任务集合
      clauses@844 分句集合；now@844 参考时刻；captureId@844 本次采集编号 ｜ 局：clause@845 当前分句
      exams@848 同科考试候选；subject@850 科目
    847 ↳ any · 至少一项命中 → task.kind == TaskKind.review ｜ 参：task@847 任务对象
    848 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.exam ｜ 参：task@848 任务对象
  861–901 _scheduleRequestedReview → void：补全用户要求的复习安排 ｜ 参：tasks@861 任务集合
      source@861 当前原文；now@861 参考时刻 ｜ 局：groups@863 分科索引表；i@864 遍历下标
      task@865 任务对象；indices@871 同组下标；exam@872 考试类别；template@874 重复任务模板
      inferred@875 推断节奏；days@878 相隔天数；index@884 引文起点或任务下标；task@885 任务对象
      start@886 起始位置；day@888 本地日；i@893 遍历下标；offset@895 偏移量；task@896 任务对象
    868 ↳ putIfAbsent · 首次写入默认值
  904–907 close → void：关闭持有资源
  909–910 _id → String：生成客户端随机标识
    910 ↳ generate · 逐下标生成元素 → _random.nextInt ｜ 参：_@910 忽略的回传值
  911–912 _fail → Never：拒绝不合契约的模型输出 ｜ 参：code@911 错误代号；message@911 用户提示
  913–918 _object → Map<String, dynamic>：限定对象 ｜ 参：value@913 当前值
  920–928 _list → List<dynamic>：限定数组长度 ｜ 参：value@920 当前值；max@920 上限
  930–937 _string → String：限定字符串 ｜ 参：value@930 当前值；max@930 上限
      allowEmpty@930 允许空字符串
  939–947 _integer → int：限定整数范围 ｜ 参：value@939 当前值；min@939 下限；max@939 上限
  949–953 _keys → void：限定键集合 ｜ 参：value@949 当前值；allowed@949 允许字段
    950 ↳ any · 至少一项命中 → value.containsKey ｜ 参：key@950 字段名
  955–978 _checkDepth → void：检查响应嵌套深度 ｜ 参：text@955 输入文本 ｜ 局：depth@956 嵌套深度
      quoted@957 字符串内；escaped@958 转义状态；c@959 当前码元
```

</details>

<a name="src-18"></a>

<details>
<summary>lib/services/study_controller.dart · 串行状态变更</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/study_controller.dart) · 410 行 · [返回索引](#symbols)

```text
15–410 类型 StudyController ｜ 存：_repository@20 当前仓库；gateway@21 服务网关
    _ownsRepository@22 仓库所有权；_ownsGateway@22 是否负责关闭网关；_snapshot@23 已发布快照
    _tail@24 串行队尾；_ready@25 已就绪；_blocked@25 禁止编辑；_disposed@25 已销毁
    _erasurePending@26 删除待完成；_pending@27 未完成请求数；_error@28 界面可见错误
  16 StudyController：构造StudyController ｜ 参：repository@16 持久化端注入；gateway@16 服务网关
  30 snapshot：读取已发布状态
  31 tasks：读取已确认任务
  32 drafts：读取待审列表
  33 history：读取操作历史
  34 evidence：读取文字来源
  35 focusRecords：读取计时记录
  36 tomorrowSubjects：读取明日科目
  37 coursesDate：读取课程日期
  38 deletePhotos：读取照片清理偏好
  39 error：读取最近错误
  40 busy：指示有未完成操作
  42–44 _notify → void：安全通知监听者
  46–74 _enqueue：串行化写入与错误处理 ｜ 参：T@46 操作返回类型；action@46 排队动作
      needsLoad@47 是否先加载；allowBlocked@47 允许锁定时恢复 ｜ 局：result@49 返回值
    49–70 ↳ then · 接续异步结果 ｜ 参：_@49 忽略的回传值；error@58 回调异常
    71 ↳ then · 只恢复串行队尾，调用方仍收到错误 ｜ 参：_@71 忽略的回传值
    71 ↳ onError · 只恢复串行队尾，调用方仍收到错误 ｜ 参：_@71 忽略的回传值；_@71 忽略的回传值
  76–91 _loadSaved → Future<void>：从仓库恢复当前状态 ｜ 参：_@87 忽略的回传值
      局：saved@82 已保存版本
  93–100 load → Future<void>：排队载入并发布状态 ｜ 参：_@96 忽略的回传值
  102–115 _commit → Future<void>：先校验并落盘再发布 ｜ 参：next@102 待提交值
      replace@102 整体替换开关 ｜ 局：candidate@104 回读校验后的快照
  117–123 _mutate → Future<void>：基于最新状态构造下一版 ｜ 参：change@117 变换操作
      invalidateAdvice@118 是否清除旧排序
    118–123 ↳ _enqueue · 排队执行控制器操作 → candidate = change ｜ 局：candidate@119 回读校验后的快照
  125–126 _history → List<HistoryEntry>：追加操作记录 ｜ 参：message@125 用户提示
  128–130 _task → StudyTask：按ID找当前版本 ｜ 参：id@128 记录标识
    128 ↳ firstWhere · 找首个匹配项 → task.id == id ｜ 参：task@128 任务对象
    129–130 ↳ orElse · 无匹配时给出回退值
  132–134 effectiveTomorrowSubjects → Set<String>：只取日期匹配的课程 ｜ 参：now@132 参考时刻
  136–185 add → Future<void>：原子确认新增与编辑 ｜ 参：items@136 待提交项
      局：incoming@137 待写入副本
    138–184 ↳ _enqueue · 排队执行控制器操作 ｜ 局：draftIds@140 草稿编号；byId@141 按编号查询
        task@141 任务对象；changedIds@142 已变更目标；replacements@143 按编号替换表
        additions@144 新增任务；draft@149 当前草稿；confirmed@150 已确认标识；saved@152 已保存版本
        durationChanged@157 估时是否改变
      140 ↳ map · 逐项转换 → task.id ｜ 参：task@140 任务对象
      178 ↳ map · 逐项转换 → replacements ｜ 参：task@178 任务对象
      179 ↳ where · 保留符合条件的元素 → draftIds.contains ｜ 参：task@179 任务对象
  187–193 saveTask → Future<void>：保存单项修改 ｜ 参：task@187 任务对象
    187–193 ↳ _mutate · 生成下一版快照 → saved = _task ｜ 局：saved@188 已保存版本
        edited@189 修改后任务
      191 ↳ map · 逐项转换 → item.id == task.id ｜ 参：item@191 当前元素
  195–199 deleteTask → Future<void>：删除任务及关联处理 ｜ 参：task@195 任务对象
    195–199 ↳ _mutate · 生成下一版快照 → saved = _task ｜ 局：saved@196 已保存版本
      197 ↳ where · 保留符合条件的元素 → item.id != saved.id ｜ 参：item@197 当前元素
  201–206 toggle → Future<void>：切换完成状态 ｜ 参：task@201 任务对象
    201–206 ↳ _mutate · 生成下一版快照 → saved = _task ｜ 局：saved@202 已保存版本
      203–204 ↳ map · 逐项转换 → item.id == saved.id ｜ 参：item@203 当前元素
  208–213 defer → Future<void>：延期一个任务 ｜ 参：task@208 任务对象
    208–213 ↳ _mutate · 生成下一版快照 → saved = _task ｜ 局：saved@209 已保存版本
      210–211 ↳ map · 逐项转换 → item.id == saved.id ｜ 参：item@210 当前元素
  215–218 updateCourses → Future<void>：写入带日期课程 ｜ 参：subjects@215 科目选项；date@215 日期
      局：selected@216 当前选择
    217 ↳ _mutate · 生成下一版快照 → snapshot.copyWith
  220–221 setDeletePhotos → Future<void>：修改照片策略 ｜ 参：value@220 当前值
    221 ↳ _mutate · 生成下一版快照 → snapshot.copyWith
  225 clearHistory → Future<void>：清空历史日志
    225 ↳ _mutate · 生成下一版快照 → snapshot.copyWith
  227–241 saveEvidence → Future<void>：保存或更新原文 ｜ 参：item@227 当前元素
    227–241 ↳ _mutate · 生成下一版快照 → existing = evidence.where ｜ 局：existing@228 旧版本
      228 ↳ where · 保留符合条件的元素 → entry.id == item.id ｜ 参：entry@228 键值项
  243–246 deleteEvidence → Future<void>：删除指定来源 ｜ 参：id@243 记录标识
    243–246 ↳ _mutate · 生成下一版快照
      244 ↳ any · 至少一项命中 → source.id == id ｜ 参：source@244 输入来源
      245 ↳ where · 保留符合条件的元素 → source.id != id ｜ 参：source@245 输入来源
  249–259 saveDrafts → Future<void>：暂存整批草稿 ｜ 参：items@249 待提交项
      局：incoming@250 待写入副本
    251–258 ↳ _mutate · 生成下一版快照 → updates ｜ 局：updates@252 更新映射；task@252 任务对象
      253 ↳ any · 至少一项命中 → updates.containsKey ｜ 参：task@253 任务对象
      257 ↳ map · 逐项转换 → updates.remove ｜ 参：task@257 任务对象
  261–262 discardDraft → Future<void>：丢弃单项草稿 ｜ 参：id@261 记录标识
    261–262 ↳ _mutate · 生成下一版快照 → snapshot.copyWith
      262 ↳ where · 保留符合条件的元素 → task.id != id ｜ 参：task@262 任务对象
  264–298 applyAdvice → Future<void>：应用未过期建议并去重 ｜ 参：day@264 本地日；advice@264 当日建议
      basedOn@265 请求时快照
    265–298 ↳ _mutate · 生成下一版快照 ｜ 局：checked@270 经校验的结果；eligible@271 可排任务
        fingerprints@286 建议去重键；ids@287 标识集合；suggestions@288 可选建议；item@289 当前元素
      271–277 ↳ where · 保留符合条件的元素 → task.done ｜ 参：task@271 任务对象
      278 ↳ map · 逐项转换 → task.id ｜ 参：task@278 任务对象
      279 ↳ any · 至少一项命中 → eligible.contains ｜ 参：id@279 记录标识
      280 ↳ any · 至少一项命中 → eligible.contains ｜ 参：id@280 记录标识
      281–282 ↳ any · 至少一项命中 → eligible.contains ｜ 参：entry@281 键值项
        282 ↳ any · 至少一项命中 → eligible.contains ｜ 参：id@282 记录标识
      287 ↳ map · 逐项转换 → task.id ｜ 参：task@287 任务对象
  300–305 planFor → EveningPlan：生成当天可执行计划 ｜ 参：day@300 本地日；from@300 计划起点
      局：advice@301 当日建议
  307–332 recordFocus → Future<void>：幂等记录专注并扣减剩余 ｜ 参：recordId@307 专注段编号
      taskId@307 任务标识；seconds@308 秒数；startedAt@308 开始时间；endedAt@308 结束时间
    308–332 ↳ _mutate · 生成下一版快照 → previous = focusRecords.where ｜ 局：previous@309 上一项
        saved@311 已保存版本；task@319 任务对象；record@324 专注记录项
      309 ↳ where · 保留符合条件的元素 → record.id == recordId ｜ 参：record@309 专注记录项
      327–329 ↳ map · 逐项转换 → item.id == taskId ｜ 参：item@327 当前元素
  334–335 exportBackup → Future<Uint8List>：导出加密文件 ｜ 参：password@334 备份口令
    335 ↳ _enqueue · 排队执行控制器操作 → _repository.exportBackup
  336–338 previewBackup → Future<StudySnapshot>：校验备份供预览 ｜ 参：bytes@336 字节数据
      password@336 备份口令
    337 ↳ _enqueue · 排队执行控制器操作 → _repository.importBackup
  339–340 restoreBackup → Future<void>：恢复快照并替换本地 ｜ 参：restored@339 恢复快照
    340 ↳ _enqueue · 排队执行控制器操作 → _commit
  342–373 clear → Future<void>：清空数据并处理登出
    342–373 ↳ _enqueue · 排队执行控制器操作 → warnings ｜ 参：_@347 忽略的回传值；error@353 回调异常
        _@358 忽略的回传值 ｜ 局：warnings@343 警告集合；deletionError@350 删除错误
  375–391 sample → Future<void>：载入示例任务 ｜ 局：now@376 参考时刻；due@377 截止或考试时间
  393–398 _fingerprint → String：生成建议去重标识 ｜ 参：task@393 任务对象
  400–401 _message → String：转成安全用户提示 ｜ 参：error@400 错误信息
  404–409 dispose → void：释放本页资源
    407 ↳ then · 接续异步结果 → _repository.close ｜ 参：_@407 忽略的回传值
    407 ↳ catchError · 隔离清理异常 ｜ 参：_@407 忽略的回传值
```

</details>

<a name="src-19"></a>

<details>
<summary>lib/services/voice_recorder.dart · PCM录音器</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/services/voice_recorder.dart) · 250 行 · [返回索引](#symbols)

```text
存：_unsupported@14 格式不支持错误；_interrupted@17 中断错误；_cancelled@20 取消错误
6–12 类型 VoiceRecorderException ｜ 存：message@8 用户提示
  7 VoiceRecorderException：构造VoiceRecorderException ｜ 参：message@7 用户提示
  11 toString → String：生成异常显示文本
22–75 类型 VoiceRecorder ｜ 存：_take@23 当前录音会话；_disposed@24 录音器已销毁
  26–44 start → Future<void>：独占启动一次录音 ｜ 参：onLimit@27 达上限回调；onError@28 异常回调
      局：take@33 本次录音；error@40 本轮首个录音错误
    33–36 ↳ _Take · 清空当前会话并转告失败
  46–56 stop → Future<Uint8List>：停录并取得WAV ｜ 局：take@47 本次录音；error@54 本轮首个录音错误
  58–63 cancel → Future<void>：中止并丢弃此次录音 ｜ 局：take@59 本次录音
  65–69 _release → Future<void>：释放当前会话引用 ｜ 参：take@65 本次录音
  71–74 dispose → Future<void>：释放本页资源
78–250 类型 _Take ｜ 存：_sampleRate@81 采样率；_seconds@82 最长秒数；_config@83 录音配置
    _limit@89 时长上限；_header@90 WAV头字节数；_bytesPerSecond@91 每秒字节；_maxBytes@92 缓冲上限
    onLimit@94 达上限回调；onError@95 异常回调；_bytes@96 音频缓存；_drained@97 排空信号
    _recorder@98 录音插件；_audio@99 音频订阅；_states@100 状态订阅；_timer@101 截止定时器
    opened@102 初始化完成Future；_closing@103 关闭中的Future；error@104 本轮首个录音错误
    cleanupFailed@105 清理失败；cancelled@106 已取消；stopping@107 正在停止
  79 _Take：构造_Take ｜ 参：onLimit@79 达上限回调；onError@79 异常回调
  108 started：检查音频订阅是否已建立
  110–155 _open → Future<void>：校验权限与格式并监听PCM流 ｜ 参：e@148 异常；_@150 忽略的回传值
      局：recorder@112 录音实例；stream@138 音频流
    123–127 ↳ listen · 非预期离开录音态则标记中断 ｜ 参：state@123 当前学习状态
    127 ↳ onError · 收尾异步错误 ｜ 参：_@127 忽略的回传值
    130–136 ↳ setOnConfigChanged · 核对协商的采样格式 ｜ 参：actual@130 实际协商格式
    141 ↳ onError · 收尾异步错误 ｜ 参：_@141 忽略的回传值
    142–145 ↳ onDone · 标记流已排空
  157–167 _append → void：累积有界音频字节 ｜ 参：chunk@157 数据分片
      局：remaining@159 还能接纳的PCM字节量
  169–173 _finishAtLimit → void：达到上限时收尾
  175–184 _fail → void：锁定首次故障并终止采音 ｜ 参：reason@175 原因
    180–182 ↳ then · 接续异步结果 ｜ 参：_@180 忽略的回传值
  186–189 discard → void：丢弃缓冲并关闭
  191 close → Future<void>：复用同一关闭Future
  193–205 _close → Future<void>：关闭插件与流并等待排空 ｜ 参：_@201 忽略的回传值
      局：recorder@197 录音实例
  207–224 _finish → Future<void>：停录排空或取消并解订阅 ｜ 参：recorder@207 录音实例
  226–249 wav → Uint8List：封装规范WAV头及PCM ｜ 局：size@227 数据大小；bytes@234 字节数据
```

</details>

<a name="src-20"></a>

<details>
<summary>lib/ui/backup_controls.dart · 备份界面</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/backup_controls.dart) · 116 行 · [返回索引](#symbols)

```text
3–9 类型 BackupControls ｜ 存：store@5 学习控制器；selectBackup@6 备份选择器
  4 BackupControls：构造BackupControls ｜ 参：key@4 组件键；store@4 学习控制器
      selectBackup@4 备份选择器
  8 createState → State<BackupControls>：创建关联状态对象
11–116 类型 _BackupControlsState ｜ 存：working@12 操作中；message@13 用户提示
  15–44 password → Future<String?>：获取并校验备份口令 ｜ 参：exporting@15 导出方向
      局：first@16 首次输入的口令；form@17 表单键
    18–43 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@18 弹窗上下文
      26 ↳ onChanged · 写入控件新值 → first = value ｜ 参：value@26 当前值
      28–29 ↳ validator · 返回表单错误或通过 → v == null ｜ 参：v@28 表单值
      34 ↳ validator · 返回表单错误或通过 → v != first ｜ 参：v@34 表单值
      39 ↳ onPressed · 按钮触发 → Navigator.pop
      40 ↳ onPressed · 按钮触发
  46–99 backup → Future<void>：选择导出或预览后恢复 ｜ 参：exporting@46 导出方向；e@96 异常
      局：selected@50 所选文件；secret@63 口令值；bytes@66 字节数据；file@67 图片文件
      location@72 保存位置；box@77 密文盒；preview@84 待恢复快照；replace@86 是否整库替换
    48 ↳ setState · 刷新本页状态 → working = true
    75 ↳ setState · 刷新本页状态 → message
    81 ↳ setState · 刷新本页状态 → message
    94 ↳ setState · 刷新本页状态 → message
    97 ↳ setState · 刷新本页状态 → message
    98 ↳ setState · 刷新本页状态 → working = false
  102–115 build → Widget：组合当前组件树 ｜ 参：context@102 构建上下文
    109 ↳ onPressed · 按钮触发 → backup
    110 ↳ onPressed · 按钮触发 → backup
```

</details>

<a name="src-21"></a>

<details>
<summary>lib/ui/capture_page.dart · 录入与草稿</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/capture_page.dart) · 1213 行 · [返回索引](#symbols)

```text
3 类型 _VoicePhase ｜ 值：preparing@3 准备录音；recording@3 录音中；finishing@3 结束识别中
    cancelling@3 取消中
5–8 _nativeCapture：判断原生采集可用性
10–26 类型 CapturePage ｜ 存：createRecorder@19 录音器工厂；mode@20 录入方式
    deletePhotos@21 清理照片偏好；store@22 学习控制器；reviewDrafts@23 打开保存的草稿
  11–18 CapturePage：构造CapturePage ｜ 参：key@12 组件身份键；mode@13 录入方式
      deletePhotos@14 清理照片偏好；store@15 学习控制器；reviewDrafts@16 打开保存的草稿
      createRecorder@17 录音器工厂
  25 createState → State<CapturePage>：创建关联状态对象
28–1213 类型 _CapturePageState ｜ 存：mode@29 录入方式；input@30 原文编辑器；offline@31 设备识别开关
    clipActive@32 模型录音占用中；transcript@33 转写编辑器；clarificationAnswer@34 澄清输入框
    questions@35 待澄清问题；draftPage@36 草稿页码；draftsPerPage@37 每页条数
    captureScroll@38 录入页滚动器；errorAnchor@39 错误锚点；questionsAnchor@40 问题锚点
    client@41 AI客户端；speech@42 设备语音通道；busy@43 操作进行中；voicePhase@44 设备录音阶段
    feedback@45 把输入作为反馈保存；reviewed@45 已核对待提交草稿；speechStatus@46 录音状态文字
    speechPreview@46 部分识别文本；speechReview@47 待审转写提示；speechErrorCode@48 原生错误码
    error@48 录入错误提示；photo@49 照片；drafts@50 待审任务；capturedText@51 上次采集文本
    captureId@51 本次采集编号；capturedFeedback@52 上次反馈标记；_noteStyle@520 提示样式
  55–81 initState → void：注册监听并初始化
    58–80 ↳ setMethodCallHandler · 按通道方法名派发 ｜ 参：call@58 通道调用
      65–71 ↳ setState · 刷新本页状态 → voicePhase = _VoicePhase.recording ｜ 局：limit@68 时长上限
      73–76 ↳ setState · 刷新本页状态 → voicePhase = _VoicePhase.finishing
      78 ↳ setState · 刷新本页状态 → speechPreview = call.arguments
  83–88 _showNotice → void：滚到提示位置 ｜ 参：anchor@83 时间锚点
    84–87 ↳ addPostFrameCallback · 布局完成后定位或更新 ｜ 参：_@84 忽略的回传值
        局：notice@85 提示锚点
  90–94 fail → void：显示错误并解除忙态 ｜ 参：message@90 用户提示
    92 ↳ setState · 刷新本页状态 → error = message
  96–104 _askForDetails → void：展示阻断问题 ｜ 参：text@96 输入文本；prompts@96 澄清问题列表
    98–102 ↳ setState · 刷新本页状态 → input.text = text
  106–112 _cancelSpeech → Future<void>：停止设备识别请求 ｜ 参：_@109 忽略的回传值
  115–124 dispose → void：释放本页资源
  126–180 scan → Future<void>：选图并在本机识别 ｜ 参：source@126 图片来源或证据记录
      _@163 忽略的回传值；_@172 忽略的回传值 ｜ 局：recognizer@138 识别器；path@139 请求路径
      picked@141 选取结果；bytes@150 字节数据；result@152 返回值
    134–137 ↳ setState · 刷新本页状态 → busy = true
    156–159 ↳ setState · 刷新本页状态 → photo = bytes
    178 ↳ setState · 刷新本页状态 → busy = false
  182–264 dictate → Future<void>：启动或停止设备听写 ｜ 参：e@199 异常；_@202 忽略的回传值；e@225 异常
      _@247 忽略的回传值 ｜ 局：result@219 返回值
    184–187 ↳ setState · 刷新本页状态 → voicePhase = _VoicePhase.cancelling
    193–196 ↳ setState · 刷新本页状态 → voicePhase = _VoicePhase.finishing
    209–217 ↳ setState · 刷新本页状态 → busy = true
    227 ↳ setState · 刷新本页状态 → speechErrorCode = e.code
    256–261 ↳ setState · 刷新本页状态 → busy = false
  266–308 _reviewSpeechResult → void：解析原生最终结果 ｜ 参：result@266 返回值
      局：packet@268 识别数据包；text@270 输入文本；quality@271 转写完整性；end@272 结束位置
      reason@274 原因；review@280 片段质量提示；message@289 用户提示
    286 ↳ where · 保留符合条件的元素 → line.isNotEmpty ｜ 参：line@286 当前行
    294 ↳ where · 保留符合条件的元素 → line.isNotEmpty ｜ 参：line@294 当前行
  310–317 _reviewSpeechPreview → bool：将部分转写交给用户复核
  319–324 _showSpeechReview → void：暂存待核对片段 ｜ 参：text@319 输入文本；message@319 用户提示
    320–323 ↳ setState · 刷新本页状态 → transcript.text = text.trim
  326–341 _resolveSpeechReview → void：追加或舍弃转写 ｜ 参：add@326 是否追加 ｜ 局：text@327 输入文本
    329–340 ↳ setState · 刷新本页状态 ｜ 局：existing@331 旧版本
  343–361 saveSource → Future<String>：保存当前原文及反馈标记 ｜ 参：text@343 输入文本
    349 ↳ any · 至少一项命中 → source.id == captureId ｜ 参：source@349 图片来源或证据记录
  363–443 createDrafts → Future<void>：在授权后提取或走本地解析 ｜ 参：basic@363 本地解析开关
      e@434 异常；e@436 异常 ｜ 局：answer@365 澄清回答；text@366 输入文本；id@380 记录标识
      snapshot@393 状态快照；result@394 返回值；parsed@396 基础解析结果
    374–378 ↳ setState · 刷新本页状态 → busy = true
    402 ↳ map · 逐项转换 → task.copyWith ｜ 参：task@402 任务对象
    425–432 ↳ setState · 刷新本页状态 → drafts = result
    441 ↳ setState · 刷新本页状态 → busy = false
  445–468 editDraft → Future<void>：编辑当前草稿 ｜ 参：index@445 位置索引；e@463 异常
      局：edited@447 修改后任务
    451 ↳ builder · 按当前上下文构建内容 → TaskEditor ｜ 参：_@451 忽略的回传值
    454 ↳ setState · 刷新本页状态 → busy = true
    458–461 ↳ setState · 刷新本页状态 → drafts
    466 ↳ setState · 刷新本页状态 → busy = false
  470–490 discard → Future<void>：删除指定草稿并调整分页 ｜ 参：task@470 任务对象；e@485 异常
    472 ↳ setState · 刷新本页状态 → busy = true
    476–483 ↳ setState · 刷新本页状态 → drafts = drafts
      477 ↳ where · 保留符合条件的元素 → t.id != task.id ｜ 参：t@477 任务项
    488 ↳ setState · 刷新本页状态 → busy = false
  492–503 confirmDrafts → Future<void>：确认整批任务并退出 ｜ 参：e@498 异常
    494 ↳ setState · 刷新本页状态 → busy = true
    501 ↳ setState · 刷新本页状态 → busy = false
  505–518 editOriginalText → void：回到原始输入 ｜ 局：sourceIds@507 来源编号集合
    507 ↳ map · 逐项转换 → task.sourceCaptureId ｜ 参：task@507 任务对象
    509 ↳ where · 保留符合条件的元素 → sourceIds.contains ｜ 参：source@509 图片来源或证据记录
    510 ↳ map · 逐项转换 → source.text ｜ 参：source@510 图片来源或证据记录
    513–516 ↳ setState · 刷新本页状态 → drafts = null
  522–531 _note → Widget：渲染帮助短句 ｜ 参：icon@522 图标；text@522 输入文本；color@522 颜色
  533–552 _errorNotice → Widget：展示可定位错误 ｜ 局：colors@534 配色表
  554–596 _modeSelector → Widget：切换采集方式
    555–595 ↳ builder · 按当前上下文构建内容 → showIcons = constraints.maxWidth
        参：context@555 构建上下文；constraints@555 尺寸约束 ｜ 局：showIcons@556 是否显示图标
      593 ↳ 切换输入模式 ｜ 参：selection@593 选中项
        593 ↳ setState · 切换输入模式 → mode = selection.first
  598–623 _photoInput → Widget：照片识别控件
    606 ↳ onPressed · 按钮触发 → scan
    611 ↳ onPressed · 按钮触发 → scan
  625–716 _voiceInput → Widget：语音录入控件 ｜ 局：idle@626 空闲阶段；local@636 本机模式
    642–646 ↳ onSelected · 切换选中项 → offline = local ｜ 参：_@642 忽略的回传值
      642–646 ↳ setState · 刷新本页状态 → offline = local
    654–657 ↳ onActive · 反映录音占用 ｜ 参：value@654 当前值
      654–657 ↳ setState · 刷新本页状态 → clipActive = value
    658–661 ↳ onTranscript · 暂存识别文字 ｜ 参：text@658 输入文本
    697–705 ↳ onPressed · 按钮触发 ｜ 参：_@700 忽略的回传值
  718–753 _transcriptReview → Widget：核对待加入的转写 ｜ 参：message@718 用户提示
    738–746 ↳ builder · 按当前上下文构建内容 → FilledButton ｜ 参：context@738 构建上下文
        value@738 当前值；_@738 忽略的回传值
      741 ↳ onPressed · 按钮触发 → _resolveSpeechReview
    749 ↳ onPressed · 按钮触发 → _resolveSpeechReview
  755–801 _clarification → Widget：呈现澄清框 ｜ 局：question@772 问题文本
  803–949 _composer → Widget：原文与提取动作 ｜ 局：canSubmit@804 可提交；voiceOnly@805 纯语音界面
      message@818 用户提示
    837 ↳ onPressed · 按钮触发 → photo = null
      837 ↳ setState · 刷新本页状态 → photo = null
    885 ↳ onChanged · 写入控件新值 → feedback = value ｜ 参：value@885 当前值
      885 ↳ setState · 刷新本页状态 → feedback = value
    894 ↳ onPressed · 按钮触发 → mode = 0
      894 ↳ setState · 刷新本页状态 → mode = 0
    911 ↳ onPressed · 按钮触发 → createDrafts
    923 ↳ onPressed · 按钮触发 → createDrafts
    939–942 ↳ onPressed · 按钮触发 → manageSavedSources
      941 ↳ setState · 刷新本页状态
  951–1084 draftCard → Widget：绑定草稿卡片 ｜ 参：index@951 位置索引 ｜ 局：task@952 任务对象
      target@953 匹配目标；source@958 图片来源或证据记录
    956 ↳ where · 保留符合条件的元素 → t.id == task.editTargetId ｜ 参：t@956 任务项
    959 ↳ where · 保留符合条件的元素 → e.id == task.sourceCaptureId ｜ 参：e@959 当前条目或异常
    968 ↳ onTap · 点击触发 → editDraft
    990 ↳ onPressed · 按钮触发 → editDraft
    996 ↳ onPressed · 按钮触发 → discard
  1086–1089 _goToDraftPage → void：切页并调整滚动 ｜ 参：page@1086 页码
    1087 ↳ setState · 刷新本页状态 → draftPage = page
  1091–1180 _review → Widget：分页审阅与整批确认 ｜ 参：items@1091 输入集合 ｜ 局：start@1092 起始位置
      end@1093 结束位置；i@1111 遍历下标
    1128 ↳ 上一页草稿
    1134 ↳ 下一页草稿
    1158 ↳ onChanged · 写入控件新值 → reviewed = value ｜ 参：value@1158 当前值
      1158 ↳ setState · 刷新本页状态 → reviewed = value
  1183–1212 build → Widget：组合当前组件树 ｜ 参：context@1183 构建上下文
```

</details>

<a name="src-22"></a>

<details>
<summary>lib/ui/design.dart · 主题与通用组件</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/design.dart) · 524 行 · [返回索引](#symbols)

```text
存：ink@3 正文色；muted@4 辅助文字色；violet@5 强调色；mint@6 薄荷底色；canvas@7 画布底色
    lavender@8 淡紫底色；rule@9 分隔线色；teal@10 青绿色；_peach@11 浅橙底色；_rust@12 深橙强调色
    _sectionStyle@13 分区标题样式；_detail@20 说明文字样式；_strong@21 强调文本样式
    _destinations@176 导航目的地
28–171 _studyTheme → ThemeData：定义Material主题 ｜ 局：radius@29 圆角半径；shape@30 轮廓形状
    outline@31 输入边框
  140–142 ↳ resolveWith · 按控件状态计算样式 ｜ 参：states@140 Material控件状态
  162–167 ↳ resolveWith · 按控件状态计算样式 ｜ 参：states@162 Material控件状态
173–174 _dateLabel → String：格式化界面日期 ｜ 参：context@173 构建上下文；day@173 本地日
183–225 类型 _MobileNav ｜ 存：selected@189 当前选择；onSelect@190 选择回调；onVoice@191 打开语音
  184–188 _MobileNav：构造_MobileNav ｜ 参：selected@185 当前选择；onSelect@186 选择回调
      onVoice@187 打开语音
  193–224 build → Widget：组合当前组件树 ｜ 参：context@193 构建上下文 ｜ 局：index@202 位置索引
      item@202 当前元素
    200 ↳ onDestinationSelected · 转换导航下标 ｜ 参：index@200 位置索引
227–307 类型 _Sidebar ｜ 存：selected@229 当前选择；onSelect@230 选择回调
  228 _Sidebar：构造_Sidebar ｜ 参：selected@228 当前选择；onSelect@228 选择回调
  232–306 build → Widget：组合当前组件树 ｜ 参：context@232 构建上下文 ｜ 局：index@267 位置索引
      item@267 当前元素
    279 ↳ onTap · 点击触发 → onSelect
309–334 类型 _Mark
  310 _Mark：构造_Mark
  312–333 build → Widget：组合当前组件树 ｜ 参：context@312 构建上下文
336–393 类型 _PageHeading ｜ 存：title@343 标题；subtitle@343 时间块副标题；onAdd@344 添加任务
    roomy@345 宽松布局
  337–342 _PageHeading：构造_PageHeading ｜ 参：title@338 标题；subtitle@339 时间块副标题
      onAdd@340 添加任务；roomy@341 宽松布局
  347–392 build → Widget：组合当前组件树 ｜ 参：context@347 构建上下文
395–423 类型 _Columns ｜ 存：primary@401 主栏；secondary@401 次栏；equal@402 是否等宽
  396–400 _Columns：构造_Columns ｜ 参：primary@397 主栏；secondary@398 次栏；equal@399 是否等宽
  404–422 build → Widget：组合当前组件树 ｜ 参：context@404 构建上下文
    405–421 ↳ builder · 按当前上下文构建内容 ｜ 参：context@405 构建上下文；constraints@405 尺寸约束
425–451 类型 _Empty ｜ 存：icon@432 图标；title@433 标题；detail@433 详情文字；action@434 排队动作
  426–431 _Empty：构造_Empty ｜ 参：icon@427 图标；title@428 标题；detail@429 详情文字
      action@430 排队动作
  436–450 build → Widget：组合当前组件树 ｜ 参：context@436 构建上下文
453–474 类型 _StorageWarning ｜ 存：message@455 用户提示
  454 _StorageWarning：构造_StorageWarning ｜ 参：message@454 用户提示
  457–473 build → Widget：组合当前组件树 ｜ 参：context@457 构建上下文
476–524 类型 _ProgressSummary ｜ 存：tasks@478 任务集合
  477 _ProgressSummary：构造_ProgressSummary ｜ 参：tasks@477 任务集合
  480–523 build → Widget：组合当前组件树 ｜ 参：context@480 构建上下文 ｜ 局：work@481 学习原句
      done@482 完成标记；minutes@483 估计分钟；item@498 当前元素
    481 ↳ where · 保留符合条件的元素 → t.kind != TaskKind.exam ｜ 参：t@481 任务项
    482 ↳ where · 保留符合条件的元素 → t.done ｜ 参：t@482 任务项
    484 ↳ fold · 迭代累加 → total ｜ 参：total@484 累计专注秒；t@484 任务项
```

</details>

<a name="src-23"></a>

<details>
<summary>lib/ui/evening.dart · 晚间计划视图</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/evening.dart) · 596 行 · [返回索引](#symbols)

```text
3–310 类型 _Evening ｜ 形：mode@34 录入方式 ｜ 存：day@26 本地日；plan@27 晚间计划；tasks@28 任务集合
    wide@29 桌面布局；planning@29 规划请求中；advised@29 是否有AI建议；localPlan@29 强制本地计划
    selectedCourses@30 已选课程；onCourses@31 更新课程；onDay@32 切换日期；onCalendar@32 打开日历
    onPick@33 选日历；onLocal@33 本地规划；onAi@33 AI规划；onTasks@33 打开任务；onCapture@34 新增录入
    onSample@35 导入示例；onFocus@36 启动专注；onEdit@37 修改任务；drafts@38 待审任务
  4–25 _Evening：构造_Evening ｜ 参：wide@5 桌面布局；day@6 本地日；plan@7 晚间计划；tasks@8 任务集合
      planning@9 规划请求中；advised@10 是否有AI建议；localPlan@11 强制本地计划
      selectedCourses@12 已选课程；onCourses@13 更新课程；onDay@14 切换日期；onPick@15 选日历
      onLocal@16 本地规划；onAi@17 AI规划；onCapture@18 新增录入；onSample@19 导入示例
      onFocus@20 启动专注；onEdit@21 修改任务；onCalendar@22 打开日历；onTasks@23 打开任务
      drafts@24 待审任务
  41–306 build → Widget：组合当前组件树 ｜ 参：context@41 构建上下文 ｜ 局：today@42 今天
      tomorrow@43 次日；work@44 学习原句；next@45 下一学习块；byId@46 按编号查询；t@46 任务项
      minutes@47 估计分钟；overflow@48 超额分钟；dates@52 日期候选；after@59 后文；date@71 日期
      id@154 记录标识；i@183 遍历下标；block@183 当前时间块；t@212 任务项；s@257 科目项；s@274 科目项
      t@290 任务项
    44 ↳ where · 保留符合条件的元素 → b.taskId != null ｜ 参：b@44 计划块
    47 ↳ fold · 迭代累加 → sum ｜ 参：sum@47 合计；b@47 计划块
    50 ↳ fold · 迭代累加 → sum ｜ 参：sum@50 合计；n@50 数量
    55 ↳ where · 保留符合条件的元素 → t.done ｜ 参：t@55 任务项
    75 ↳ onSelected · 切换选中项 → onDay ｜ 参：_@75 忽略的回传值
    94 ↳ onAction · 聚焦推荐任务
    161 ↳ onTap · 点击触发 → onEdit
    190–193 ↳ onStart · 开始指定时间块
    214 ↳ onTap · 点击触发 → onCalendar
    257 ↳ where · 保留符合条件的元素 → s ｜ 参：s@257 科目项
    262–266 ↳ onSelected · 切换选中项 → updated ｜ 参：enable@262 启用选项
        局：updated@263 变更后集合
    295 ↳ onTap · 点击触发 → onEdit
  308–309 _isPrep → bool：判断是否预习类任务 ｜ 参：t@308 任务项
312–424 类型 _Spotlight ｜ 存：next@319 下一学习块；empty@320 无内容标记；ended@320 已结束
    onAction@321 主按钮回调
  313–318 _Spotlight：构造_Spotlight ｜ 参：next@314 下一学习块；empty@315 无内容标记
      ended@316 已结束；onAction@317 主按钮回调
  323–423 build → Widget：组合当前组件树 ｜ 参：context@323 构建上下文
    324–422 ↳ builder · 按当前上下文构建内容 → wide = constraints.maxWidth
        参：context@324 构建上下文；constraints@324 尺寸约束 ｜ 局：wide@325 桌面布局；pad@326 内间距
        block@327 当前时间块；largeType@328 大字号
426–490 类型 _CaptureBar ｜ 存：onCapture@428 新增录入
  427 _CaptureBar：构造_CaptureBar ｜ 参：onCapture@427 新增录入
  431–489 build → Widget：组合当前组件树 ｜ 参：context@431 构建上下文
    432–488 ↳ builder · 按当前上下文构建内容 → scale = MediaQuery.textScalerOf
        参：context@432 构建上下文；box@432 布局约束 ｜ 局：scale@433 缩放比例；stacked@434 纵向排列
        voice@435 语音入口；alternatives@444 备选输入方式；name@445 字段名；icon@445 图标
        mode@445 录入方式
      436 ↳ onPressed · 按钮触发 → onCapture
      451 ↳ onPressed · 按钮触发 → onCapture
492–596 类型 _TimeRow ｜ 存：block@499 当前时间块；first@500 首行标记；last@500 尾行标记
    onStart@501 开始专注
  493–498 _TimeRow：构造_TimeRow ｜ 参：block@494 当前时间块；first@495 首行标记；last@496 尾行标记
      onStart@497 开始专注
  503–595 build → Widget：组合当前组件树 ｜ 参：context@503 构建上下文 ｜ 局：study@504 学习区段
      dinner@505 晚餐区段；color@506 颜色；big@511 大布局；time@512 本地时刻
```

</details>

<a name="src-24"></a>

<details>
<summary>lib/ui/evidence_controls.dart · 来源管理</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/evidence_controls.dart) · 97 行 · [返回索引](#symbols)

```text
3–6 manageSavedSources → Future<void>：打开已保存文字管理 ｜ 参：context@3 构建上下文
    store@3 学习控制器
  5 ↳ builder · 按当前上下文构建内容 → SavedSourcesPage ｜ 参：_@5 忽略的回传值
8–97 类型 SavedSourcesPage ｜ 存：store@10 学习控制器
  9 SavedSourcesPage：构造SavedSourcesPage ｜ 参：key@9 组件身份键；store@9 学习控制器
  12–36 remove → Future<void>：二次确认后删除文字证据 ｜ 参：context@12 构建上下文
      source@12 要展示的原文记录；_@25 忽略的回传值
  39–96 build → Widget：组合当前组件树 ｜ 参：context@39 构建上下文
    47–91 ↳ builder · 按当前上下文构建内容 → ListView.builder ｜ 参：context@47 构建上下文
        _@47 忽略的回传值
      50–90 ↳ itemBuilder · 构建对应列表项 ｜ 参：context@50 构建上下文；index@50 位置索引
          局：source@61 要展示的原文记录
        83 ↳ onPressed · 按钮触发 → remove
```

</details>

<a name="src-25"></a>

<details>
<summary>lib/ui/focus_page.dart · 专注计时</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/focus_page.dart) · 603 行 · [返回索引](#symbols)

```text
3–17 类型 FocusPage ｜ 存：task@11 任务对象；store@12 学习控制器；minutes@13 估计分钟
    now@14 可注入时钟
  4–10 FocusPage：构造FocusPage ｜ 参：key@5 组件身份键；task@6 任务对象；store@7 学习控制器
      minutes@8 估计分钟；now@9 可注入时钟
  16 createState → State<FocusPage>：创建关联状态对象
19–543 类型 _FocusPageState ｜ 存：timer@20 计时器；started@21 最近启动时刻
    segmentStarted@21 本段起点；accumulated@22 累计未暂停时长；recorded@22 已记账秒数
    running@23 正在计时；breakMode@23 休息模式；leaving@23 正在退出；saveInFlight@24 正在保存的Future
    saveError@25 保存错误；pending@26 待保存专注段；checked@27 已勾选步骤下标
    targetSeconds@28 目标秒数；countdown@40 倒计时通知器
  30 clock → DateTime：读取可注入时钟
  31 saving：检查保存是否进行中
  32–36 elapsed：累计有效计时
  37 target：计算当前段目标
  38 left：计算倒计时余量
  43–75 initState → void：注册监听并初始化
    47–74 ↳ periodic · 定时更新进度 ｜ 参：_@47 忽略的回传值
      56–72 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@56 弹窗上下文
        68 ↳ onPressed · 按钮触发 → Navigator.pop
  77–84 pause → void：暂停并结算运行片段
    83 ↳ setState · 刷新本页状态
  87–92 didChangeAppLifecycleState → void：响应应用离开前台 ｜ 参：state@87 应用生命周期
  94–113 persist → Future<bool>：固化待保存段并防重复提交 ｜ 局：active@95 当前保存Future
      end@98 结束位置；operation@109 请求操作
    111 ↳ setState · 刷新本页状态
  115–137 savePending → Future<bool>：保存或重试同一专注段 ｜ 参：e@130 异常
      局：record@116 专注记录项
    135 ↳ setState · 刷新本页状态
  139–159 leave → Future<void>：处理退出或完成 ｜ 参：complete@139 是否同时完成任务；e@152 异常
      局：latest@146 最新任务
    141 ↳ setState · 刷新本页状态 → leaving = true
    147 ↳ where · 保留符合条件的元素 → t.id == widget.task.id ｜ 参：t@147 任务项
    154 ↳ setState · 刷新本页状态 → saveError
    157 ↳ setState · 刷新本页状态 → leaving = false
  161–172 switchMode → Future<void>：切换休息与学习
    165–171 ↳ setState · 刷新本页状态 → breakMode
  175–180 dispose → void：取消计时器并移除生命周期监听
  182–193 toggleTimer → void：开始或暂停计时
    187–191 ↳ setState · 刷新本页状态 → running = true
  196–283 build → Widget：组合当前组件树 ｜ 参：context@196 构建上下文 ｜ 局：task@197 任务对象
    228–230 ↳ onPopInvokedWithResult · 处理用户返回并保存 ｜ 参：didPop@228 已退出
        result@228 路由返回值
    247–275 ↳ builder · 按当前上下文构建内容 → wide = constraints.maxWidth
        参：context@247 构建上下文；constraints@247 尺寸约束 ｜ 局：wide@248 桌面布局
  285–311 taskHeading → Widget：生成任务标题区 ｜ 参：centered@285 居中布局 ｜ 局：task@286 任务对象
      align@287 对齐方式
  313–454 timerPanel → Widget：生成圆形计时面板 ｜ 局：color@314 颜色
    329–389 ↳ builder · 按当前上下文构建内容 → mins = seconds ｜ 参：context@329 构建上下文
        seconds@329 秒数；_@329 忽略的回传值 ｜ 局：mins@330 分钟分量；secs@330 秒分量
        status@331 状态值
  456–542 sessionNotes → Widget：生成步骤与会话说明 ｜ 参：showTitle@456 显示标题
      局：steps@457 步骤；complete@458 是否同时完成任务；i@509 遍历下标
    461 ↳ 完成并退出
    512–514 ↳ onChanged · 写入控件新值 → v == true ｜ 参：v@512 表单值
      512–514 ↳ setState · 刷新本页状态 → v == true
545–603 类型 _FocusTrack ｜ 存：remaining@547 剩余进度比例；breakMode@548 休息模式
  546 _FocusTrack：构造_FocusTrack ｜ 参：remaining@546 剩余进度比例；breakMode@546 休息模式
  551–598 paint → void：绘制倒计时轨道 ｜ 参：canvas@551 画布底色；size@551 数据大小
      局：center@552 圆心；radius@553 圆角半径；accent@554 强调色；track@555 环轨；brush@556 画笔
      top@564 顶点；sweep@565 弧度跨度；outer@579 外圈；hour@580 小时；minute@581 分钟值
      i@582 遍历下标；major@583 主刻度；marker@592 标记点
  601–602 shouldRepaint → bool：判定是否需要重绘 ｜ 参：oldDelegate@601 旧绘制器
```

</details>

<a name="src-26"></a>

<details>
<summary>lib/ui/hosted_controls.dart · 服务授权控件</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/hosted_controls.dart) · 213 行 · [返回索引](#symbols)

```text
3–8 deadlineLabel → String：区分截止日与考试时刻 ｜ 参：task@3 任务对象 ｜ 局：due@4 截止或考试时间
10–82 approveAiRequest → Future<bool>：展示本次文字发送范围并询问 ｜ 参：context@11 构建上下文
    gateway@12 服务网关；snapshot@13 状态快照；operation@14 请求操作；text@15 输入文本；day@16 本地日
    局：status@18 状态请求或状态值
  32–79 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@32 弹窗上下文
    71 ↳ onPressed · 按钮触发 → Navigator.pop
    75 ↳ onPressed · 按钮触发 → Navigator.pop
84–89 类型 HostedServiceCard ｜ 存：gateway@86 服务网关
  85 HostedServiceCard：构造HostedServiceCard ｜ 参：key@85 组件身份键；gateway@85 服务网关
  88 createState → State<HostedServiceCard>：创建关联状态对象
91–213 类型 _HostedServiceCardState ｜ 存：status@92 状态请求或状态值；working@93 操作中
    error@94 错误信息
  96–147 changeSession → Future<void>：登录或退出托管服务 ｜ 参：end@96 结束位置；e@142 异常
      局：entered@114 邀请码输入值；value@115 当前值
    98–101 ↳ setState · 刷新本页状态 → working = true
    117–136 ↳ builder · 按当前上下文构建内容 → AlertDialog ｜ 参：ctx@117 弹窗上下文
      120 ↳ onChanged · 写入控件新值 → entered = value ｜ 参：value@120 当前值
      128 ↳ onPressed · 按钮触发 → Navigator.pop
      132 ↳ onPressed · 按钮触发 → Navigator.pop
    141 ↳ setState · 刷新本页状态 → status = widget.gateway.status
    143 ↳ setState · 刷新本页状态 → error = e.toString
    145 ↳ setState · 刷新本页状态 → working = false
  150–212 build → Widget：组合当前组件树 ｜ 参：context@150 构建上下文
    163–200 ↳ builder · 按当前上下文构建内容 → value = result.data ｜ 参：context@163 构建上下文
        result@163 异步状态快照 ｜ 局：value@164 当前值
      181–183 ↳ onPressed · 按钮触发
        182 ↳ setState · 刷新本页状态 → status = widget.gateway.status
      189 ↳ onPressed · 按钮触发 → changeSession
```

</details>

<a name="src-27"></a>

<details>
<summary>lib/ui/library.dart · 任务库、月历与议程</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/library.dart) · 620 行 · [返回索引](#symbols)

```text
3–6 _byDeadline → int：按截止先后比较 ｜ 参：a@3 比较左项；b@3 比较右项
8–12 _librarySummary → String：汇总任务库概况 ｜ 参：tasks@8 任务集合 ｜ 局：done@9 完成任务数
    exams@10 未完成考试数
  9 ↳ where · 保留符合条件的元素 → t.done ｜ 参：t@9 任务项
  10 ↳ where · 保留符合条件的元素 → t.kind == TaskKind.exam ｜ 参：t@10 任务项
14–33 类型 _LibraryFilters ｜ 存：filter@15 当前筛选；query@16 搜索词
  18–32 matches → bool：执行状态与搜索过滤 ｜ 参：t@18 任务项 ｜ 局：term@19 归一检索串
35–52 类型 _TaskLibrary ｜ 存：header@44 页头；filters@45 过滤状态；tasks@46 任务集合
    tile@47 任务行构造回调；drafts@48 待审任务；onAdd@49 添加任务
  36–43 _TaskLibrary：构造_TaskLibrary ｜ 参：header@37 页头；filters@38 过滤状态；tasks@39 任务集合
      tile@40 任务行构造回调；drafts@41 待审任务；onAdd@42 添加任务
  51 createState → State<_TaskLibrary>：创建关联状态对象
54–154 类型 _TaskLibraryState ｜ 存：_search@55 搜索控制器
  57–60 dispose → void：释放本页资源
  63–153 build → Widget：组合当前组件树 ｜ 参：context@63 构建上下文 ｜ 局：filters@64 过滤状态
      items@65 过滤排序后任务；f@104 筛选选项
    66–69 ↳ sort · 比较排序键 ｜ 参：a@66 比较左项；b@66 比较右项
    84 ↳ onChanged · 写入控件新值 → filters.query = text ｜ 参：text@84 输入文本
      84 ↳ setState · 刷新本页状态 → filters.query = text
    92–95 ↳ onPressed · 按钮触发 → _search.clear
      92–95 ↳ setState · 刷新本页状态 → _search.clear
    114 ↳ onSelected · 切换选中项 → filters.filter = f ｜ 参：_@114 忽略的回传值
      114 ↳ setState · 刷新本页状态 → filters.filter = f
    135–139 ↳ onPressed · 按钮触发 → filters.filter
      135–139 ↳ setState · 刷新本页状态 → filters.filter
    148 ↳ itemBuilder · 构建对应列表项 → widget.tile ｜ 参：_@148 忽略的回传值；i@148 遍历下标
156–329 类型 _TaskRow ｜ 存：task@166 任务对象；edit@167 编辑回调；focus@167 开始专注回调
    toggle@167 切换完成；defer@167 延期回调；delete@167 删除回调
  157–165 _TaskRow：构造_TaskRow ｜ 参：key@158 组件身份键；task@159 任务对象；edit@160 编辑回调
      focus@161 开始专注回调；toggle@162 切换完成；defer@163 延期回调；delete@164 删除回调
  169–328 build → Widget：组合当前组件树 ｜ 参：context@169 构建上下文 ｜ 局：exam@170 考试标记
      due@171 截止标记；overdue@172 逾期标志；i@319 遍历下标；step@319 任务步骤
    197 ↳ onChanged · 写入控件新值 → toggle ｜ 参：_@197 忽略的回传值
    248–252 ↳ onSelected · 切换选中项 ｜ 参：value@248 当前值
    253–267 ↳ itemBuilder · 构建对应列表项 ｜ 参：_@253 忽略的回传值
331–355 类型 _Tag ｜ 存：label@337 展示文字；background@338 背景色；foreground@338 前景色
  332–336 _Tag：构造_Tag ｜ 参：label@333 展示文字；background@334 背景色；foreground@335 前景色
  340–354 build → Widget：组合当前组件树 ｜ 参：context@340 构建上下文
357–369 类型 _Entry ｜ 值：study@358 学习日标记；due@359 截止标记；exam@360 考试标记
    存：label@363 展示文字；color@364 颜色
  362 _Entry：构造_Entry ｜ 参：label@362 展示文字；color@362 颜色
  365–368 dot → Widget：创建日历标记点
371–596 类型 _Calendar ｜ 存：tasks@379 任务集合；selected@380 当前选择；onSelect@381 选择回调
    onPlan@381 转到当日计划；tile@382 任务行构造回调
  372–378 _Calendar：构造_Calendar ｜ 参：tasks@373 任务集合；selected@374 当前选择
      onSelect@375 选择回调；onPlan@376 转到当日计划；tile@377 任务行构造回调
  384–531 build → Widget：组合当前组件树 ｜ 参：context@384 构建上下文 ｜ 局：today@385 今天
      first@386 首次口令；days@387 相隔天数；offset@388 偏移量；marks@389 日期标记；daily@390 当日任务
      undated@390 未定日期项；t@399 任务项；study@400 学习日标记；local@410 本机模式；d@444 日期对象
      start@455 起始位置；n@458 数量；kind@477 任务种类
    391–397 mark → void：登记日期条目 ｜ 参：date@391 日期；kind@391 任务种类
    422–423 ↳ onPressed · 按钮触发 → onSelect
    435–436 ↳ onPressed · 按钮触发 → onSelect
    487 ↳ onPressed · 按钮触发 → onSelect
    507 ↳ onPressed · 按钮触发 → onPlan
  533–595 _day → Widget：构建可点击的日期单元格 ｜ 参：context@534 构建上下文；date@535 日期
      marks@536 日期标记；today@537 今天 ｜ 局：active@539 选中日期标志；item@546 当前元素
      m@586 匹配项
    551 ↳ onTap · 点击触发 → onSelect
598–604 类型 _Agenda ｜ 存：tasks@600 任务集合；tile@601 任务行构造回调
  599 _Agenda：构造_Agenda ｜ 参：key@599 组件身份键；tasks@599 任务集合；tile@599 任务行构造回调
  603 createState → State<_Agenda>：创建关联状态对象
606–620 类型 _AgendaState ｜ 存：shown@607 当前可见条数
  609–619 build → Widget：组合当前组件树 ｜ 参：context@609 构建上下文 ｜ 局：task@612 任务对象
    615 ↳ onPressed · 按钮触发 → shown += 20
      615 ↳ setState · 刷新本页状态 → shown += 20
```

</details>

<a name="src-28"></a>

<details>
<summary>lib/ui/model_voice.dart · 模型语音控件</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/model_voice.dart) · 343 行 · [返回索引](#symbols)

```text
3–91 类型 _RecordCircle ｜ 存：recording@10 录音状态；label@11 展示文字；onTap@12 点击回调
    progress@13 录音进度
  4–9 _RecordCircle：构造_RecordCircle ｜ 参：recording@5 录音状态；label@6 展示文字；onTap@7 点击回调
      progress@8 录音进度
  16–90 build → Widget：组合当前组件树 ｜ 参：context@16 构建上下文 ｜ 局：color@17 颜色
93 类型 _ClipPhase ｜ 值：idle@93 空闲阶段；preparing@93 准备录音；recording@93 录音状态
    stopping@93 停止采音中；review@93 待核对片段；uploading@93 上传中
95–108 类型 _ModelVoice ｜ 存：gateway@102 服务网关；onActive@103 录音活跃通知
    onTranscript@104 转写成功回调；createRecorder@105 录音器工厂
  96–101 _ModelVoice：构造_ModelVoice ｜ 参：gateway@97 服务网关；onActive@98 录音活跃通知
      onTranscript@99 转写成功回调；createRecorder@100 录音器工厂
  107 createState → State<_ModelVoice>：创建关联状态对象
110–343 类型 _ModelVoiceState ｜ 存：_recorder@111 录音插件；_phase@112 录音阶段；_clip@113 待上传录音
    _timer@114 刷新进度的定时器；_elapsed@115 已录时长；_error@116 录音错误文本
  119–122 initState → void：注册监听并初始化
  125–132 dispose → void：释放本页资源 ｜ 局：recorder@129 录音实例
  134–142 _disposeRecorder → Future<void>：异步清理底层录音器 ｜ 参：recorder@134 录音实例
      error@137 错误信息；stack@137 异常堆栈
  145–151 didChangeAppLifecycleState → void：响应应用离开前台 ｜ 参：state@145 应用生命周期
  153–163 _reset → void：回到空闲并清理片段 ｜ 参：error@153 错误信息
    157–161 ↳ setState · 刷新本页状态 → _clip = null
  165–178 _interrupt → Future<void>：中断前台录音 ｜ 参：e@175 异常
    171 ↳ setState · 刷新本页状态 → _phase = _ClipPhase.stopping
  180–204 _start → Future<void>：申请权限并启动采音 ｜ 参：e@201 异常 ｜ 局：recorder@189 录音实例
    183–186 ↳ setState · 刷新本页状态 → _phase = _ClipPhase.preparing
    196 ↳ setState · 刷新本页状态 → _phase = _ClipPhase.recording
    199 ↳ periodic · 定时更新进度 ｜ 参：_@199 忽略的回传值
      199 ↳ setState · 刷新本页状态
  206–221 _stop → Future<void>：停止并进入片段确认 ｜ 参：e@218 异常 ｜ 局：clip@212 录音片段
    210 ↳ setState · 刷新本页状态 → _phase = _ClipPhase.stopping
    214–217 ↳ setState · 刷新本页状态 → _clip = clip
  223–241 _send → Future<void>：发送已授权片段并回传文本 ｜ 参：e@234 异常 ｜ 局：text@230 输入文本
    225–228 ↳ setState · 刷新本页状态 → _phase = _ClipPhase.uploading
    236–239 ↳ setState · 刷新本页状态 → _error = e.message
  244–342 build → Widget：组合当前组件树 ｜ 参：context@244 构建上下文 ｜ 局：recording@245 录音状态
      sending@246 正在发送；clip@247 录音片段；seconds@248 秒数
    323 ↳ onPressed · 按钮触发 → _reset
```

</details>

<a name="src-29"></a>

<details>
<summary>lib/ui/observatory.dart · 插画绘制</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/observatory.dart) · 245 行 · [返回索引](#symbols)

```text
4–245 类型 _Observatory ｜ 存：_sky@6 天空色；_light@7 亮部色；_shade@8 阴影色；_ridge@9 山脊色
  5 _Observatory：构造_Observatory
  12–241 paint → void：绘制观测台背景 ｜ 参：c@12 当前码元；size@12 数据大小 ｜ 局：rect@13 绘制矩形
      scale@24 缩放比例；paint@28 绘制观测台背景；x@47 横坐标；y@47 纵坐标；r@47 图形半径
      star@51 星点；p@52 图形坐标组；p@70 图形坐标组；x@90 横坐标；y@90 纵坐标；w@90 图形宽度
      i@155 遍历下标；x@156 横坐标；i@171 遍历下标；x@172 横坐标；x@213 横坐标；y@213 纵坐标
      h@213 图形高度；fade@232 渐隐
    29–30 circle → void：绘制圆形 ｜ 参：x@29 横坐标；y@29 纵坐标；radius@29 圆角半径；color@29 颜色
    31–44 box → void：绘制矩形 ｜ 参：x@32 横坐标；y@33 纵坐标；w@34 图形宽度；h@35 图形高度
        color@36 颜色；radius@37 圆角半径
    45–46 shape → void：绘制路径 ｜ 参：path@45 请求路径；color@45 颜色
    136–153 pine → void：绘制树形 ｜ 参：x@136 横坐标；y@136 纵坐标；h@136 图形高度；shade@136 阴影
        局：w@137 图形宽度
  244 shouldRepaint → bool：判断插画是否变化 ｜ 参：oldDelegate@244 旧绘制器
```

</details>

<a name="src-30"></a>

<details>
<summary>lib/ui/task_editor.dart · 任务编辑器</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/lib/ui/task_editor.dart) · 549 行 · [返回索引](#symbols)

```text
3–8 类型 TaskEditor ｜ 存：task@5 任务对象
  4 TaskEditor：构造TaskEditor ｜ 参：key@4 组件身份键；task@4 任务对象
  7 createState → State<TaskEditor>：创建关联状态对象
10–483 类型 _TaskEditorState ｜ 存：form@11 表单键；title@12 标题输入框；minutes@13 估时输入框
    remaining@14 剩余分钟输入框；steps@17 步骤输入框；sourceQuote@18 引文编辑框；windowStart@19 开始框
    windowEnd@24 结束框；task@29 任务对象
  31–40 dispose → void：释放本页资源
  42–49 parseMinute → int?：将时分输入转为分钟 ｜ 参：value@42 当前值 ｜ 局：match@43 正则命中
      hour@45 小时；minute@45 分钟值
  51–61 validateWindow → String?：校验窗口配对和先后 ｜ 参：_@51 忽略的回传值 ｜ 局：start@55 起始位置
      end@56 结束位置
  63 isExam：判定考试模式
  65–78 pickDate → Future<void>：选择截止或学习日 ｜ 参：study@65 学习区段 ｜ 局：date@66 日期
    73–77 ↳ setState · 刷新本页状态 → task = study
  80–93 pickDueTime → Future<void>：选择精确截止时间 ｜ 局：date@81 日期；time@82 本地时刻
    88–91 ↳ setState · 刷新本页状态 → task = task.copyWith
  95–98 clearWindow → void：清空窗口两端
  100–131 save → void：定位无效项或返回编辑副本 ｜ 局：invalid@101 校验失败项；field@103 表单字段
      remainingSeconds@111 剩余秒
    104–108 ↳ addPostFrameCallback · 布局完成后定位或更新 ｜ 参：_@104 忽略的回传值
    126 ↳ map · 逐项转换 → s.trim ｜ 参：s@126 科目项
    127 ↳ where · 保留符合条件的元素 → s.isNotEmpty ｜ 参：s@127 科目项
  134–297 build → Widget：组合当前组件树 ｜ 参：context@134 构建上下文 ｜ 局：inset@135 键盘侵入高度
    141–293 ↳ builder · 按当前上下文构建内容 → gutter = constraints.maxWidth
        参：context@141 构建上下文；constraints@141 尺寸约束 ｜ 局：gutter@142 内容边距
        pinSave@143 固定保存键；action@146 保存按钮；s@203 科目项；k@222 任务类别
      176 ↳ onPressed · 按钮触发 → Navigator.pop
      188–190 ↳ validator · 返回表单错误或通过 → s == null ｜ 参：s@188 科目项
      206–212 ↳ onChanged · 写入控件新值 ｜ 参：v@206 表单值
        209 ↳ setState · 刷新本页状态 → task = task.copyWith
      228–232 ↳ onChanged · 写入控件新值 ｜ 参：v@228 表单值
        230 ↳ setState · 刷新本页状态 → task = task.copyWith
  299–350 deadlineSection → Widget：构造截止设置区
    308 ↳ onPressed · 按钮触发 → pickDate
    325–330 ↳ onPressed · 按钮触发
      326–329 ↳ setState · 刷新本页状态 → task = task.copyWith
    334–336 ↳ onPressed · 按钮触发
      335 ↳ setState · 刷新本页状态 → task = task.copyWith
  352–415 studySection → Widget：构造学习日期与窗口区
    358 ↳ onPressed · 按钮触发 → pickDate
    371–378 ↳ onPressed · 按钮触发 → task = task.copyWith
      371–378 ↳ setState · 刷新本页状态 → task = task.copyWith
  417–482 workSection → Widget：构造估时及步骤区 ｜ 局：levels@418 难度文案
    432–437 ↳ validator · 返回表单错误或通过 → n = int.tryParse ｜ 参：s@432 科目项 ｜ 局：n@433 数量
    448–453 ↳ validator · 返回表单错误或通过 → n = int.tryParse ｜ 参：s@448 科目项 ｜ 局：n@449 数量
    470 ↳ semanticFormatterCallback · 输出无障碍难度描述 ｜ 参：value@470 当前值
    471–472 ↳ onChanged · 写入控件新值 → task = task.copyWith ｜ 参：v@471 表单值
      472 ↳ setState · 刷新本页状态 → task = task.copyWith
    478 ↳ onChanged · 写入控件新值 → task = task.copyWith ｜ 参：v@478 表单值
      478 ↳ setState · 刷新本页状态 → task = task.copyWith
485–513 类型 _EditorHeading ｜ 存：icon@487 图标；label@488 标签文字
  486 _EditorHeading：构造_EditorHeading ｜ 参：icon@486 图标；label@486 标签文字
  491–512 build → Widget：组合当前组件树 ｜ 参：context@491 构建上下文
515–549 类型 _EditorPair ｜ 存：first@522 前列组件；second@522 后列组件；minWidth@523 最小宽度
    spacing@523 间隔
  516–521 _EditorPair：构造_EditorPair ｜ 参：first@517 前列组件；second@518 后列组件
      minWidth@519 最小宽度；spacing@520 间隔
  526–548 build → Widget：组合当前组件树 ｜ 参：context@526 构建上下文
    527–547 ↳ builder · 按当前上下文构建内容 → scale = MediaQuery.textScalerOf
        参：context@527 构建上下文；constraints@527 尺寸约束 ｜ 局：scale@528 缩放比例
```

</details>

<a name="src-31"></a>

<details>
<summary>test/backup_codec_test.dart · 备份测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/backup_codec_test.dart) · 103 行 · [返回索引](#symbols)

```text
11–103 main → void：注册备份测试及准备逻辑 ｜ 局：codec@12 编解码器；password@13 备份口令
    snapshot@14 状态快照；encrypted@26 加密样本
  27 ↳ setUpAll · 本组一次性准备
  29–36 用例：Password backup round-trips this app schema without plaintext content
      局：restored@32 恢复快照
  38–50 用例：Wrong password and altered ciphertext fail authentication ｜ 局：json@41 JSON内容
      ciphertext@42 密文；changed@44 篡改样本
    40 ↳ having · 提取断言字段 → error.code ｜ 参：error@40 回调异常
    48 ↳ having · 提取断言字段 → error.code ｜ 参：error@48 回调异常
  52–67 用例：Malformed headers, unsupported work factors, truncation, and short passwords are rejected
      局：json@53 JSON内容；header@56 页头
  69–102 用例：Old version 2 encrypted backups migrate absent calendar fields without losing actual study
      局：oldPayload@70 旧版载荷；task@71 任务对象；field@72 表单字段；salt@78 随机盐
      key@79 组件身份键；box@82 密文盒；bytes@85 字节数据；migrated@92 下一步迁移数据
```

</details>

<a name="src-32"></a>

<details>
<summary>test/hosted_ai_test.dart · 网关测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/hosted_ai_test.dart) · 161 行 · [返回索引](#symbols)

```text
9–161 main → void：注册网关测试及准备逻辑 ｜ 局：origin@10 服务源；state@77 当前学习状态
    status@92 状态值
  11–15 session → Map<String, dynamic>：模拟会话 ｜ 参：authenticated@11 会话认证状态
      configured@11 文本服务已配置；remaining@11 剩余量
  16–17 json → http.Response：包装JSON测试响应 ｜ 参：value@16 当前值
  19–47 用例：Speech dispatch requires clip consent, limits and a matching provider
      局：sent@20 已发送请求；host@21 模拟主机；gateway@22 服务网关；clip@30 录音片段；n@32 数量
      post@40 提交请求
    22–28 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@22 请求对象
    40 ↳ singleWhere · 断言恰有一项匹配 → r.method ｜ 参：r@40 请求项
  49–64 用例：A speech limit is reported without automatically replaying audio
      局：uploads@50 上传记录；gateway@51 服务网关
    51–57 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@51 请求对象
    61 ↳ having · 提取断言字段 → e.code ｜ 参：e@61 当前条目或异常
    62 ↳ having · 提取断言字段 → e.message ｜ 参：e@62 当前条目或异常
  66–75 用例：missing consent and unsupported operations never contact service
      局：calls@67 调用次数；gateway@68 服务网关
    68–70 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@68 忽略的回传值
  78–89 用例：$state prevents AI dispatch ｜ 局：calls@79 调用次数；gateway@80 服务网关
    80–85 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@80 请求对象
  93–103 用例：HTTP $status never reflects private server error bodies ｜ 局：gateway@94 服务网关
      result@97 返回值
    94–95 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@94 忽略的回传值
  106–116 用例：redirects are refused without replay or retry ｜ 局：calls@107 调用次数
      gateway@108 服务网关
    108–112 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@108 请求对象
  118–127 用例：invalid session and non-JSON responses fail closed ｜ 局：gateway@119 服务网关
      html@123 HTML错误页
    119–120 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@119 忽略的回传值
    123–124 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@123 忽略的回传值
  129–140 用例：response sizes and unsafe origins fail closed ｜ 局：large@130 超长响应
      calls@134 调用次数；unsafe@135 非法输入
    130–131 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@130 忽略的回传值
    136 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：_@136 忽略的回传值
  142–160 用例：invite and sign-out target only session endpoint and clear session
      局：requests@143 请求集合；gateway@144 服务网关
    144–155 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@144 请求对象
```

</details>

<a name="src-33"></a>

<details>
<summary>test/local_repository_test.dart · 设备库测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/local_repository_test.dart) · 397 行 · [返回索引](#symbols)

```text
12–25 类型 MemoryLegacy ｜ 存：raw@14 未解析值；failRemove@15 删除失败开关；removals@16 删除次数
  13 MemoryLegacy：构造MemoryLegacy ｜ 参：raw@13 未解析值
  18 read → Future<String?>：读取旧偏好
  20–24 remove → Future<void>：移除旧偏好
27–32 类型 DiscardingSecureStorage
  29–31 write → Future<void>：模拟安全存储写入异常 ｜ 参：key@29 安全存储键；value@29 安全存储值
      iOptions@30 iOS配置；aOptions@30 Android配置；lOptions@30 Linux配置；webOptions@31 Web配置
      mOptions@31 macOS配置；wOptions@31 Windows配置
34–62 类型 FailingErasureSecureStorage ｜ 存：failIntentWrite@35 删除标记写失败
    discardIntentWrite@36 静默丢弃删除标记；failIntentDelete@37 标记删除失败
  40–50 write → Future<void>：模拟安全存储写入异常 ｜ 参：key@40 安全存储键；value@40 安全存储值
      iOptions@41 iOS配置；aOptions@41 Android配置；lOptions@41 Linux配置；webOptions@42 Web配置
      mOptions@42 macOS配置；wOptions@42 Windows配置
  53–61 delete → Future<void>：模拟删除意图清理失败 ｜ 参：key@53 安全存储键；iOptions@54 iOS配置
      aOptions@54 Android配置；lOptions@54 Linux配置；webOptions@55 Web配置；mOptions@55 macOS配置
      wOptions@55 Windows配置
64–397 main → void：注册设备库测试及准备逻辑 ｜ 局：directory@66 临时库目录；legacy@67 旧库适配器
    repository@68 持久化端注入；boxName@69 库名；replace@167 是否整库替换；discard@295 丢弃写入
  70–75 oldTask → Map<String, dynamic>：旧版任务样本
  76–79 oldLibrary → Map<String, dynamic>：旧版库样本
  81–87 ↳ setUp · 准备单例测试环境
    86 ↳ initialize · 定向到临时Hive目录
  88–92 ↳ tearDown · 清理测试资源
  94–115 用例：Migration commits encrypted data before removing legacy and never dates undated courses
      局：migrated@95 下一步迁移数据；box@109 密文盒；envelope@110 封包；reopened@113 重开仓库
  117–134 用例：Malformed, unknown-version, duplicate, and incomplete legacy data remain untouched
      局：invalid@118 校验失败项；raw@127 未解析值
  136–145 用例：Secure storage failure never falls back to plaintext or removes legacy
      局：raw@140 未解析值
    139 ↳ initialize · 定向到临时Hive目录
  147–165 用例：Failed legacy cleanup is a warning after success, not duplicate migration
      局：migrated@149 下一步迁移数据；box@153 密文盒；active@154 活跃槽；reloaded@155 重新载入状态
  168–198 用例：${replace ? 'Replacement' : 'Save'} retries legacy cleanup without losing warnings or encrypted commits
      局：migrated@170 下一步迁移数据；box@171 密文盒；initialActive@172 初始活跃槽
      latest@173 最新任务；envelope@190 封包
    176 persist → Future<void>：按参数走保存或整体替换
  201–242 用例：Encrypted-frame and legacy cleanup warnings clear independently after successful cleanup
      局：migrated@203 下一步迁移数据；latest@204 最新任务；active@216 活跃槽
    207–211 failCompaction → Future<void>：注入库压缩失败
      208 ↳ runZoned · 注入文件或定时器行为
      210 ↳ createFile · 制造文件异常 ｜ 参：path@210 临时文件路径
  244–257 用例：Vault authentication failure refuses ordinary writes; confirmed replacement recovers
      局：saved@245 已保存版本；box@246 密文盒；active@247 活跃槽；key@248 安全存储键
      envelope@249 封包；tag@250 认证标签
  259–265 用例：A missing key never creates an empty vault over existing data
  267–293 用例：Pending erasure blocks surviving plaintext across repository restarts until deletion succeeds
      局：saved@269 已保存版本；deletionFailed@270 删除失败标记
    271 ↳ having · 提取断言字段 → error.code ｜ 参：error@271 回调异常
    280 ↳ initialize · 定向到临时Hive目录
  296–329 用例：${discard ? 'Discarded' : 'Failed'} erasure-intent write leaves both data stores untouched and blocks cached access
      局：secure@298 安全存储；saved@302 已保存版本；box@303 密文盒；active@304 活跃槽
      envelope@305 封包；plaintext@306 明文副本；removals@307 删除次数
      deletionFailed@310 删除失败标记
    300 ↳ initialize · 定向到临时Hive目录
    311 ↳ having · 提取断言字段 → error.code ｜ 参：error@311 回调异常
  332–356 用例：Confirmed replacement finishes pending erasure without importing surviving plaintext
      局：deletionFailed@335 删除失败标记；restored@341 恢复快照
    336 ↳ having · 提取断言字段 → error.code ｜ 参：error@336 回调异常
    340 ↳ initialize · 定向到临时Hive目录
  358–381 用例：Failure to finalize erasure keeps access blocked until the last marker is removed
      局：secure@360 安全存储；deletionFailed@365 删除失败标记
    362 ↳ initialize · 定向到临时Hive目录
    366 ↳ having · 提取断言字段 → error.code ｜ 参：error@366 回调异常
    374 ↳ initialize · 定向到临时Hive目录
  383–396 用例：Snapshot validation rejects impossible dates, cycles, duplicate ids, and secrets
      局：task@384 任务对象；snapshot@385 状态快照；json@388 JSON内容
    386 ↳ expect · 执行预期失败的操作 → SnapshotCodec.encode
    389 ↳ expect · 执行预期失败的操作 → StudySnapshot.fromJson
    390 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
    391 ↳ expect · 执行预期失败的操作 → StudySnapshot.fromJson
    392–395 ↳ expect · 执行预期失败的操作 → PlanAdvice.fromJson
```

</details>

<a name="src-34"></a>

<details>
<summary>test/natural_time_parser_test.dart · 日期解析测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/natural_time_parser_test.dart) · 209 行 · [返回索引](#symbols)

```text
6–209 main → void：注册日期解析测试及准备逻辑 ｜ 局：now@7 参考时刻
  9–19 用例：cardinal offsets remain grounded across year boundaries ｜ 局：source@10 输入来源
      source@13 输入来源
  21–28 用例：immediate study starts are today without stealing a relative offset
      局：source@22 输入来源；future@26 未来日期
    27 ↳ map · 逐项转换 → mention.date ｜ 参：mention@27 日期提及
  30–42 用例：absolute dates validate calendar fields without consuming question ranges
      局：source@31 输入来源；source@39 输入来源
  44–57 用例：weekday and move extraction select destination rather than original date
      局：friday@47 周五目标；move@49 移动请求；mentions@54 日期提及
    56 ↳ map · 逐项转换 → move.substring ｜ 参：m@56 匹配项
  59–77 用例：cardinals and duration units support speech output in both languages
      局：entry@60 键值项；entry@67 键值项
  79–92 用例：explicit study windows do not reinterpret question ranges as clocks
      局：source@80 输入来源；window@81 学习窗口；source@84 输入来源；window@85 学习窗口
  94–112 用例：spoken evening, half hours and a subject after 考 keep distinct meanings
      局：text@96 输入文本；window@97 学习窗口；study@100 学习区段；exam@104 考试类别
      text@108 输入文本
  114–125 用例：negation applies to the mentioned action, not unrelated positive intent
      局：exam@115 考试类别；review@116 复习模式；source@117 输入来源；source@120 输入来源
  127–145 用例：basic parser preserves source and separates desired study day from deadline
      局：source@128 输入来源；result@129 返回值；task@131 任务对象；homework@138 作业模式
      chinese@141 中文科目匹配
  147–160 用例：basic parser recognizes exam dates but never creates work from negation or past events
      局：source@148 输入来源；exam@149 考试类别；source@154 输入来源
  162–179 用例：explicit clarification completes one review and preserves combined evidence
      局：source@163 输入来源；result@168 返回值；task@170 任务对象
  181–197 用例：clarification binding rejects unrelated tasks and mismatched model evidence
      局：source@182 输入来源；answer@186 澄清回答；input@190 输入内容；result@192 返回值
  199–208 用例：basic parser asks instead of silently inventing ambiguous drafts
      局：source@200 输入来源；result@204 返回值
```

</details>

<a name="src-35"></a>

<details>
<summary>test/planner_test.dart · 排程测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/planner_test.dart) · 326 行 · [返回索引](#symbols)

```text
6–326 main → void：注册排程测试及准备逻辑 ｜ 局：day@7 本地日
  8–16 task → StudyTask：构造测试任务 ｜ 参：id@8 记录标识；minutes@8 估计分钟；due@8 截止或考试时间
      weak@8 薄弱标记
  17–37 用例：Evening stays contiguous in bounds, reserves dinner and leisure, and accounts for overflow
      局：tasks@18 任务集合；plan@19 晚间计划；i@22 遍历下标；b@23 计划块或比较右项
      scheduled@30 学习日
    28 ↳ singleWhere · 断言恰有一项匹配 → b.title ｜ 参：b@28 计划块或比较右项
    29 ↳ singleWhere · 断言恰有一项匹配 → b.title ｜ 参：b@29 计划块或比较右项
    31 ↳ where · 保留符合条件的元素 → b.taskId != null ｜ 参：b@31 计划块或比较右项
    32 ↳ fold · 迭代累加 → a ｜ 参：a@32 比较左项；b@32 计划块或比较右项
    34 ↳ fold · 迭代累加 → a ｜ 参：a@34 比较左项；b@34 计划块或比较右项
  38–53 用例：Urgent deadlines outrank distant tasks and weak subjects win equal deadlines
      局：plan@39 晚间计划
    47 ↳ where · 保留符合条件的元素 → b.taskId != null ｜ 参：b@47 计划块或比较右项
    48 ↳ map · 逐项转换 → b.taskId ｜ 参：b@48 计划块或比较右项
  54–71 用例：Completed and deferred tasks do not enter tonight; recorded study reduces duration
      局：complete@55 标为完成；deferred@56 已延期任务；active@58 活跃槽；plan@60 晚间计划
    62 ↳ where · 保留符合条件的元素 → b.taskId != null ｜ 参：b@62 计划块或比较右项
    62 ↳ map · 逐项转换 → b.taskId ｜ 参：b@62 计划块或比较右项
    67 ↳ where · 保留符合条件的元素 → b.taskId ｜ 参：b@67 计划块或比较右项
    68 ↳ fold · 迭代累加 → a ｜ 参：a@68 比较左项；b@68 计划块或比较右项
  72–79 用例：Replanning during dinner preserves remaining dinner and never schedules in the past
      局：from@73 计划起点；plan@74 晚间计划
    78 ↳ every · 检查是否全部满足 → b.start.isBefore ｜ 参：b@78 计划块或比较右项
  80–88 用例：After 21:00 all unfinished minutes are reported ｜ 局：plan@81 晚间计划
  89–98 用例：Tomorrow courses influence equal priority tasks ｜ 局：english@90 英文科目匹配
      math@91 数学任务；plan@92 晚间计划
  99–111 用例：Draft extraction recognizes dates, types and minutes, and keeps duplicate IDs unique
      局：drafts@100 待审任务
    110 ↳ map · 逐项转换 → t.id ｜ 参：t@110 任务项
  115–149 用例：English task input recognizes relative dates, subjects and task types
      局：drafts@116 待审任务
    123 ↳ map · 逐项转换 → t.subject ｜ 参：t@123 任务项
    129 ↳ map · 逐项转换 → t.kind ｜ 参：t@129 任务项
    135 ↳ map · 逐项转换 → t.due ｜ 参：t@135 任务项
    141 ↳ map · 逐项转换 → t.scheduledFor ｜ 参：t@141 任务项
    147 ↳ map · 逐项转换 → t.minutes ｜ 参：t@147 任务项
  152–160 用例：Unknown dates and exhausted unfinished tasks remain explicit
      局：unknown@153 无估计项；exhausted@154 用尽估时项；plan@155 晚间计划
    156 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@156 当前时间块
    157 ↳ map · 逐项转换 → block.taskId ｜ 参：block@157 当前时间块
  162–178 用例：Advice cannot bypass prerequisites or protected periods ｜ 局：plan@163 晚间计划
      blocks@165 时间块列表；dependent@167 依赖任务；block@171 当前时间块
    165 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@165 当前时间块
    167 ↳ firstWhere · 找首个匹配项 → block.taskId ｜ 参：block@167 当前时间块
    169 ↳ where · 保留符合条件的元素 → block.taskId ｜ 参：block@169 当前时间块
    170 ↳ every · 检查是否全部满足 → block.end.isAfter ｜ 参：block@170 当前时间块
  180–188 用例：Ineligible and cyclic dependencies never become available
      局：deferred@181 已延期任务；cyclic@184 循环依赖
    186 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@186 当前时间块
  190–197 用例：Basic parsing never invents a due date or turns question ranges into dates
      局：drafts@191 待审任务
    192 ↳ every · 检查是否全部满足 → task.due == null ｜ 参：task@192 任务对象
  199–206 用例：Date-only deadlines remain date-only and clocks require a known date
      局：tasks@200 任务集合
  208–222 用例：Exam events never consume capacity or request work estimates ｜ 局：plan@209 晚间计划
    218 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@218 当前时间块
    219 ↳ map · 逐项转换 → block.taskId ｜ 参：block@219 当前时间块
  224–242 用例：Desired dates are exact calendar days rather than deadlines or backlog
      局：requested@225 指定计划；other@227 其他科目；plan@228 晚间计划；plan@232 晚间计划
      block@233 当前时间块；yearEnd@237 年末边界
    229 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@229 当前时间块
    233 ↳ singleWhere · 断言恰有一项匹配 → block.taskId ｜ 参：block@233 当前时间块
    239 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@239 当前时间块
  244–259 用例：Chronological windows neither skip later work nor leak outside their bounds
      局：early@245 早时段；late@247 晚时段；plan@249 晚间计划；work@250 学习原句；i@255 遍历下标
    250 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@250 当前时间块
    251 ↳ map · 逐项转换 → block.taskId ｜ 参：block@251 当前时间块
  261–277 用例：Opening and expiring windows preempt unconstrained higher-ranked work
      局：urgent@262 紧急任务；slot@263 日期及窗口键；plan@265 晚间计划；slotBlock@266 限时块
      overlapping@271 重叠窗口
    266 ↳ singleWhere · 断言恰有一项匹配 → block.taskId ｜ 参：block@266 当前时间块
  279–298 用例：Window overflow respects protected periods, breaks and replan start
      局：window@280 学习窗口；plan@282 晚间计划；work@283 学习原句；after@286 后文
      expired@289 已过期窗口；dinnerOnly@292 仅晚餐；late@294 晚时段；clipped@295 落入裁剪范围
    283 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@283 当前时间块
    284 ↳ map · 逐项转换 → block.minutes ｜ 参：block@284 当前时间块
    290 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@290 当前时间块
    296 ↳ where · 保留符合条件的元素 → block.taskId ｜ 参：block@296 当前时间块
  300–325 用例：Window priority cannot bypass unfinished prerequisites or mandatory rest
      局：first@301 首次口令；second@302 次列组件；plan@304 晚间计划；work@306 学习原句
      blocked@311 被依赖阻塞计划；crossing@316 跨边界计划；crossingWork@323 跨边界学习块
    306 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@306 当前时间块
    309 ↳ any · 至少一项命中 → block.title ｜ 参：block@309 当前时间块
    314 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@314 当前时间块
    321 ↳ where · 保留符合条件的元素 → block.taskId ｜ 参：block@321 当前时间块
    323 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@323 当前时间块
```

</details>

<a name="src-36"></a>

<details>
<summary>test/study_ai_test.dart · 模型语义测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/study_ai_test.dart) · 969 行 · [返回索引](#symbols)

```text
存：now@11 固定测试时刻；source@12 输入来源
13–21 generatedTask → Map<String, dynamic>：构造模型任务输出
22–25 emptyAdvice → Map<String, dynamic>：构造空排序建议
26–27 jsonResponse → http.Response：封装模型协议响应 ｜ 参：value@26 当前值；status@26 状态值
    headers@26 请求头
29–61 clientFor → StudyAiClient：注入模拟网关和请求观察器 ｜ 参：respond@29 响应生成器
    inspect@30 观察请求；finish@31 结束原因 ｜ 局：csrf@33 是否附防跨站令牌；cookie@34 会话Cookie
    gateway@35 服务网关；client@58 被测客户端
  36–56 ↳ MockClient · 模拟并观察HTTP请求 ｜ 参：request@36 请求对象 ｜ 局：body@49 测试请求或响应正文
62–65 extract → Future<List<StudyTask>>：走提取调用链 ｜ 参：client@62 被测客户端；text@63 输入文本
    consent@63 单次同意；context@63 测试快照；at@63 固定基准时刻
66–67 plan → Future<PlanAdvice>：走建议调用链 ｜ 参：client@66 被测客户端；context@66 测试快照
    day@66 本地日
68 responseError：匹配响应校验异常
  68 ↳ having · 提取断言字段 → error.code ｜ 参：error@68 回调异常
69–72 localTask → StudyTask：构造已存任务 ｜ 参：id@69 记录标识；remainingSeconds@69 剩余秒
    done@69 完成标记；deferred@69 已延期任务
74–969 main → void：注册模型语义测试及准备逻辑 ｜ 局：fixture@155 测试向量；invalid@175 校验失败项
    fixture@198 测试向量；text@217 输入文本；date@284 日期；invalid@296 校验失败项
    invalid@329 校验失败项；entry@362 键值项；entry@382 键值项；fixture@403 测试向量
    text@422 输入文本；text@467 输入文本；text@474 输入文本；day@491 本地日；fixture@557 测试向量
    fixture@762 测试向量；text@785 输入文本；basis@947 建议依据类别
  75–88 用例：consent prevents even session traffic and closed client cannot send
      局：calls@76 调用次数；client@77 被测客户端
    77 ↳ clientFor · 提供模型响应样本 ｜ 参：_@77 忽略的回传值
    77 ↳ inspect · 捕获请求内容或计数 ｜ 参：_@77 忽略的回传值
    79 ↳ having · 提取断言字段 → e.code ｜ 参：e@79 当前条目或异常
    81 ↳ having · 提取断言字段 → e.code ｜ 参：e@81 当前条目或异常
    84 ↳ having · 提取断言字段 → e.code ｜ 参：e@84 当前条目或异常
    86 ↳ having · 提取断言字段 → e.code ｜ 参：e@86 当前条目或异常
  90–100 用例：grounded extraction returns reviewable immutable task with precise deadline
      局：client@91 被测客户端；tasks@92 任务集合
    91 ↳ clientFor · 提供模型响应样本 ｜ 参：_@91 忽略的回传值
  102–116 用例：current extraction source is not duplicated as historical plan evidence
      局：client@103 被测客户端；result@109 返回值
    103–108 ↳ clientFor · 提供模型响应样本 → input = body ｜ 参：body@103 测试请求或响应正文
        局：input@104 输入内容
      106 ↳ map · 逐项转换 → item ｜ 参：item@106 当前元素
  118–133 用例：unknown exam duration stays zero while study durations remain required
      局：text@119 输入文本；value@120 当前值；client@124 被测客户端；event@125 考试事件
      minutes@129 估计分钟；invalid@130 校验失败项
    124 ↳ clientFor · 提供模型响应样本 ｜ 参：_@124 忽略的回传值
    131 ↳ clientFor · 提供模型响应样本 ｜ 参：_@131 忽略的回传值
  135–153 用例：explicit clarification binds one vague review to its answered subject and study time
      局：text@136 输入文本；value@137 当前值；client@143 被测客户端；task@144 任务对象
    143 ↳ clientFor · 提供模型响应样本 ｜ 参：_@143 忽略的回传值
  160–167 用例：clarification cannot lend another task or subject a date: ${fixture.$1}
      局：value@161 当前值；client@165 被测客户端
    165 ↳ clientFor · 提供模型响应样本 ｜ 参：_@165 忽略的回传值
  170–173 用例：completed feedback may correctly produce no new assigned work
      局：client@171 被测客户端
    171 ↳ clientFor · 提供模型响应样本 ｜ 参：_@171 忽略的回传值
  176–190 用例：rejects ungrounded or malformed $invalid as a whole ｜ 局：task@177 任务对象
      client@188 被测客户端
    188 ↳ clientFor · 提供模型响应样本 ｜ 参：_@188 忽略的回传值
  193–196 用例：partial provider completion is never accepted ｜ 局：client@194 被测客户端
    194 ↳ clientFor · 提供模型响应样本 ｜ 参：_@194 忽略的回传值
  207–215 用例：grounds supported date ${fixture.$1} ｜ 局：task@208 任务对象；client@211 被测客户端
      result@212 返回值
    211 ↳ clientFor · 提供模型响应样本 ｜ 参：_@211 忽略的回传值
  219–223 用例：ambiguous dates and question fractions cannot ground a chosen deadline: $text
      局：task@220 任务对象；client@221 被测客户端
    221 ↳ clientFor · 提供模型响应样本 ｜ 参：_@221 忽略的回传值
  226–239 用例：explicit years outside the model range cannot turn into this year
      局：quote@227 逐字引文；task@231 任务对象；client@236 被测客户端
    236 ↳ clientFor · 提供模型响应样本 ｜ 参：_@236 忽略的回传值
  241–247 用例：unknown dates remain null, date-only does not invent a clock ｜ 局：task@242 任务对象
      client@243 被测客户端；result@244 返回值
    243 ↳ clientFor · 提供模型响应样本 ｜ 参：_@243 忽略的回传值
  249–282 用例：context sends confirmed remaining work and actual evidence/focus, never drafts or invented task dates
      局：state@250 当前学习状态；client@261 被测客户端
    261–280 ↳ clientFor · 提供模型响应样本 → input = body ｜ 参：body@261 测试请求或响应正文
        局：input@262 输入内容；context@264 测试快照；tasks@265 任务集合
  285–293 用例：undated/stale/unrelated course context is excluded: $date ｜ 局：client@286 被测客户端
    286–291 ↳ clientFor · 提供模型响应样本 → prefs = body ｜ 参：body@286 测试请求或响应正文
        局：prefs@287 本地偏好
  297–311 用例：rejects invalid advisory graph $invalid ｜ 局：advice@298 当日建议
      client@308 被测客户端
    308 ↳ clientFor · 提供模型响应样本 → advice ｜ 参：_@308 忽略的回传值
  314–327 用例：feedback-grounded review is an optional undated suggestion, not assigned work
      局：feedback@315 是否为反馈；suggestion@316 可选建议；client@320 被测客户端；result@321 返回值
    320 ↳ clientFor · 提供模型响应样本 → emptyAdvice ｜ 参：_@320 忽略的回传值
  330–354 用例：rejects suggestion with $invalid ｜ 局：suggestion@331 可选建议
      state@333 当前学习状态；client@352 被测客户端
    337–338 ↳ generate · 逐下标生成元素 → TextEvidence ｜ 参：i@337 遍历下标
    352 ↳ clientFor · 提供模型响应样本 → emptyAdvice ｜ 参：_@352 忽略的回传值
  357–360 用例：partial completion never creates drafts ｜ 局：client@358 被测客户端
    358 ↳ clientFor · 提供模型响应样本 ｜ 参：_@358 忽略的回传值
  371–379 用例：date-only grounding: ${entry.key} ｜ 局：value@372 当前值；client@375 被测客户端
      result@376 返回值
    375 ↳ clientFor · 提供模型响应样本 ｜ 参：_@375 忽略的回传值
  386–393 用例：ambiguous or invalid date evidence rejected: ${entry.key} ｜ 局：value@387 当前值
      client@391 被测客户端
    391 ↳ clientFor · 提供模型响应样本 ｜ 参：_@391 忽略的回传值
  396–401 用例：grounds the deadline clause without conflating its assignment day
      局：text@397 输入文本；value@398 当前值；client@399 被测客户端
    399 ↳ clientFor · 提供模型响应样本 ｜ 参：_@399 忽略的回传值
  410–419 用例：independent ideal model date guard ${fixture.$1} ｜ 局：value@411 当前值
      client@415 被测客户端；result@416 返回值
    415 ↳ clientFor · 提供模型响应样本 ｜ 参：_@415 忽略的回传值
  423–430 用例：vague review preflight clarifies without provider or session traffic: $text
      局：calls@424 调用次数；client@425 被测客户端
    425 ↳ clientFor · 提供模型响应样本 ｜ 参：_@425 忽略的回传值
    426 ↳ inspect · 捕获请求内容或计数 ｜ 参：_@426 忽略的回传值
    428 ↳ having · 提取断言字段 → error.questions.single ｜ 参：error@428 回调异常
  433–441 用例：vague review still validates input before clarification or traffic
      局：calls@434 调用次数；client@435 被测客户端
    435 ↳ clientFor · 提供模型响应样本 ｜ 参：_@435 忽略的回传值
    436 ↳ inspect · 捕获请求内容或计数 ｜ 参：_@436 忽略的回传值
    439 ↳ having · 提取断言字段 → error.code ｜ 参：error@439 回调异常
  443–459 用例：an identified context exam keeps review extraction on the provider path
      局：providerCalls@444 上游调用次数；text@445 输入文本；value@446 当前值；client@450 被测客户端
      exam@454 考试类别；tasks@456 任务集合
    450–453 ↳ clientFor · 提供模型响应样本 → providerCalls ｜ 参：_@450 忽略的回传值
  461–465 用例：provider questions reach the UI without committing partial drafts
      局：client@462 被测客户端
    462 ↳ clientFor · 提供模型响应样本 ｜ 参：_@462 忽略的回传值
    464 ↳ having · 提取断言字段 → error.questions ｜ 参：error@464 回调异常
  468–471 用例：negative and past statements cannot assign work or generate questions: $text
      局：client@469 被测客户端
    469 ↳ clientFor · 提供模型响应样本 ｜ 参：_@469 忽略的回传值
  476–488 用例：work day and evening window do not become a deadline: $text ｜ 局：value@477 当前值
      client@481 被测客户端；task@482 任务对象
    481 ↳ clientFor · 提供模型响应样本 ｜ 参：_@481 忽略的回传值
  492–502 用例：grounded homework deadline bounds a proposed work day: $day ｜ 局：text@493 输入文本
      value@494 当前值；task@498 任务对象
    498 ↳ clientFor · 提供模型响应样本 ｜ 参：_@498 忽略的回传值
  505–514 用例：homework proposed work day cannot cross its grounded deadline or today
      局：text@506 输入文本；day@507 本地日；value@508 当前值
    512 ↳ clientFor · 提供模型响应样本 ｜ 参：_@512 忽略的回传值
  516–528 用例：explicit homework study day wins over a feasible default day and a later deadline
      局：text@517 输入文本；value@518 当前值；task@522 任务对象；wrong@526 错误样例
    522 ↳ clientFor · 提供模型响应样本 ｜ 参：_@522 忽略的回传值
    527 ↳ clientFor · 提供模型响应样本 ｜ 参：_@527 忽略的回传值
  530–542 用例：a grounded review may have an optional proposed clock window today
      局：text@531 输入文本；value@532 当前值；task@536 任务对象
    536 ↳ clientFor · 提供模型响应样本 ｜ 参：_@536 忽略的回传值
  544–555 用例：a deadline clock does not become a study clock or make homework optional
      局：text@545 输入文本；value@546 当前值；task@550 任务对象
    550 ↳ clientFor · 提供模型响应样本 ｜ 参：_@550 忽略的回传值
  561–567 用例：an explicit study window or clock cannot be contradicted: ${fixture.$1}
      局：value@562 当前值
    566 ↳ clientFor · 提供模型响应样本 ｜ 参：_@566 忽略的回传值
  570–580 用例：an explicit study start permits a proposed closing bound without inventing a deadline
      局：text@571 输入文本；value@572 当前值；task@576 任务对象
    576 ↳ clientFor · 提供模型响应样本 ｜ 参：_@576 忽略的回传值
  582–599 用例：move resolves the actual source identity and signature without changing duration
      局：text@583 输入文本；original@584 原始请求；value@587 当前值；client@591 被测客户端
      task@592 任务对象
    591 ↳ clientFor · 提供模型响应样本 ｜ 参：_@591 忽略的回传值
  601–613 用例：multiple matching move targets require clarification rather than choosing one
      局：text@602 输入文本；value@603 当前值；client@607 被测客户端；tasks@608 任务集合
    607 ↳ clientFor · 提供模型响应样本 ｜ 参：_@607 忽略的回传值
    608–610 ↳ map · 逐项转换 → StudyTask ｜ 参：id@608 记录标识
  615–631 用例：weekly review expands real unique dated drafts and retains the omitted exam
      局：text@616 输入文本；value@617 当前值；client@622 被测客户端；tasks@623 任务集合
      reviews@624 复习项
    622 ↳ clientFor · 提供模型响应样本 ｜ 参：_@622 忽略的回传值
    624 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.review ｜ 参：task@624 任务对象
    625 ↳ map · 逐项转换 → task.scheduledFor ｜ 参：task@625 任务对象
    629 ↳ map · 逐项转换 → task.id ｜ 参：task@629 任务对象
    630 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.exam ｜ 参：task@630 任务对象
  633–645 用例：spaced review is persisted as dated occurrences, not a title-only promise
      局：text@634 输入文本；value@635 当前值；client@639 被测客户端；reviews@640 复习项
    639 ↳ clientFor · 提供模型响应样本 ｜ 参：_@639 忽略的回传值
    640 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.review ｜ 参：task@640 任务对象
    641 ↳ map · 逐项转换 → task.scheduledFor ｜ 参：task@641 任务对象
  647–657 用例：repeated mistakes infer optional focused review while preserving the exam fact
      局：text@648 输入文本；client@649 被测客户端；tasks@650 任务集合；exam@651 考试类别
      review@652 复习模式
    649 ↳ clientFor · 提供模型响应样本 ｜ 参：_@649 忽略的回传值
    651 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.exam ｜ 参：task@651 任务对象
    652 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.review ｜ 参：task@652 任务对象
  659–668 用例：recurrence beyond 365 days is rejected without partial expansion
      局：text@660 输入文本；value@661 当前值；client@666 被测客户端
    666 ↳ clientFor · 提供模型响应样本 ｜ 参：_@666 忽略的回传值
  670–681 用例：weekly start and end dates are grounded independently ｜ 局：text@671 输入文本
      value@672 当前值；client@676 被测客户端；tasks@677 任务集合
    676 ↳ clientFor · 提供模型响应样本 ｜ 参：_@676 忽略的回传值
    678 ↳ map · 逐项转换 → task.scheduledFor ｜ 参：task@678 任务对象
  683–691 用例：a recurrence start is not silently treated as its missing end ｜ 局：text@684 输入文本
      value@685 当前值；client@689 被测客户端
    689 ↳ clientFor · 提供模型响应样本 ｜ 参：_@689 忽略的回传值
  693–701 用例：weekly recurrence cannot silently become daily ｜ 局：text@694 输入文本
      value@695 当前值；client@699 被测客户端
    699 ↳ clientFor · 提供模型响应样本 ｜ 参：_@699 忽略的回传值
  703–711 用例：aggregate occurrence limit rejects excess rather than truncating
      局：text@704 输入文本；value@705 当前值；client@709 被测客户端
    709 ↳ clientFor · 提供模型响应样本 ｜ 参：_@709 忽略的回传值
      709 ↳ generate · 逐下标生成元素 ｜ 参：_@709 忽略的回传值
  713–722 用例：a negated exam in the same clause cannot create a calendar event
      局：text@714 输入文本；value@715 当前值；client@718 被测客户端；task@719 任务对象
    718 ↳ clientFor · 提供模型响应样本 ｜ 参：_@718 忽略的回传值
  724–734 用例：exam evidence does not silently schedule optional review on exam day
      局：text@725 输入文本；value@726 当前值；client@730 被测客户端；tasks@731 任务集合
    730 ↳ clientFor · 提供模型响应样本 ｜ 参：_@730 忽略的回传值
    732 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.review ｜ 参：task@732 任务对象
    733 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.exam ｜ 参：task@733 任务对象
  736–747 用例：fully named edit resolves among reviews in the same subject ｜ 局：text@737 输入文本
      value@738 当前值；client@742 被测客户端；tasks@743 任务集合；result@745 返回值
    742 ↳ clientFor · 提供模型响应样本 ｜ 参：_@742 忽略的回传值
    743–744 ↳ map · 逐项转换 → StudyTask ｜ 参：title@743 标题
  749–760 用例：review now is a grounded study day rather than an unsupported invented date
      局：text@750 输入文本；value@751 当前值；client@756 被测客户端；tasks@757 任务集合
    756 ↳ clientFor · 提供模型响应样本 ｜ 参：_@756 忽略的回传值
    758 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.review ｜ 参：task@758 任务对象
    759 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.exam ｜ 参：task@759 任务对象
  766–782 用例：grounded exam supports optional inferred review occurrences: ${fixture.$1}
      局：value@767 当前值；client@773 被测客户端；tasks@774 任务集合；exam@775 考试类别
      reviews@776 复习项
    773 ↳ clientFor · 提供模型响应样本 ｜ 参：_@773 忽略的回传值
    775 ↳ singleWhere · 断言恰有一项匹配 → task.kind == TaskKind.exam ｜ 参：task@775 任务对象
    776 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.review ｜ 参：task@776 任务对象
    779 ↳ map · 逐项转换 → task.scheduledFor ｜ 参：task@779 任务对象
    780–781 ↳ every · 检查是否全部满足 → task.suggested ｜ 参：task@780 任务对象
  792–800 用例：inferred review cannot invent its goal or borrow a foreign/negative need: $text
      局：value@793 当前值；client@798 被测客户端
    798 ↳ clientFor · 提供模型响应样本 ｜ 参：_@798 忽略的回传值
  803–816 用例：one scheduled spaced review still expands the requested distributed plan
      局：text@804 输入文本；value@805 当前值；client@810 被测客户端；reviews@811 复习项
    810 ↳ clientFor · 提供模型响应样本 ｜ 参：_@810 忽略的回传值
    811 ↳ where · 保留符合条件的元素 → task.kind == TaskKind.review ｜ 参：task@811 任务对象
    812 ↳ map · 逐项转换 → task.scheduledFor ｜ 参：task@812 任务对象
    815 ↳ every · 检查是否全部满足 → task.suggested ｜ 参：task@815 任务对象
  818–831 用例：moving an exam day preserves its stated clock instead of midnight
      局：text@819 输入文本；original@820 原始请求；value@822 当前值；client@826 被测客户端
      task@827 任务对象
    826 ↳ clientFor · 提供模型响应样本 ｜ 参：_@826 忽略的回传值
  833–845 用例：Chinese move can reference a normalized English subject without a duplicate
      局：text@834 输入文本；original@835 原始请求；value@837 当前值；client@841 被测客户端
      task@842 任务对象
    841 ↳ clientFor · 提供模型响应样本 ｜ 参：_@841 忽略的回传值
  847–928 用例：spoken calendar requests ｜ 局：monday@848 周一基准日
    849–855 review → Map<String, dynamic>：构造复习样本 ｜ 参：subject@849 科目；quote@849 逐字引文
        day@850 本地日；start@850 起始位置；end@850 结束位置
    856–857 fromVoice → Future<List<StudyTask>>：用转写文本驱动提取 ｜ 参：text@856 输入文本
        tasks@856 任务集合
      857 ↳ clientFor · 提供模型响应样本 ｜ 参：_@857 忽略的回传值
    859–873 用例：colloquial exam and tomorrow evening review survive year rollover
        局：text@860 输入文本；tasks@861 任务集合
    875–885 用例：last timing correction replaces both day and duration, never another subject
        局：text@876 输入文本；moved@877 改期结果；task@878 任务对象
    887–893 用例：past and negated history do not erase a positive physics request
        局：text@888 输入文本；task@889 任务对象
    895–912 用例：once a week ties repeated mistakes to one future exam but never overrides cadence
        局：quote@896 逐字引文；text@897 输入文本；item@898 当前元素；tasks@902 任务集合
        sessions@903 重复练习；foreign@910 其他科目样本
      903 ↳ where · 保留符合条件的元素 → t.kind == TaskKind.review ｜ 参：t@903 任务项
      904 ↳ map · 逐项转换 → t.scheduledFor ｜ 参：t@904 任务项
      907 ↳ every · 检查是否全部满足 → t.suggested ｜ 参：t@907 任务项
      908 ↳ singleWhere · 断言恰有一项匹配 → t.kind == TaskKind.exam ｜ 参：t@908 任务项
    914–927 用例：an overfilled explicit window asks first and honors only the named correction
        局：math@915 数学任务；english@916 英文科目匹配；text@917 输入文本；a@918 比较左项
        b@919 比较右项；later@922 较晚时段；tasks@923 任务集合
      921 ↳ having · 提取断言字段 → e.questions.single ｜ 参：e@921 当前条目或异常
      924 ↳ map · 逐项转换 → t.windowStartMinute ｜ 参：t@924 任务项
      925 ↳ map · 逐项转换 → t.windowEndMinute ｜ 参：t@925 任务项
  930–945 用例：AI order excludes exam events, other study days and expired windows
      局：tasks@931 任务集合；client@938 被测客户端
    938–943 ↳ clientFor · 提供模型响应样本 → expect ｜ 参：body@938 测试请求或响应正文
  948–961 用例：exact $basis supports optional preparation but never a deadline
      局：suggestion@949 可选建议；client@953 被测客户端；advice@954 当日建议
    953 ↳ clientFor · 提供模型响应样本 → emptyAdvice ｜ 参：_@953 忽略的回传值
  964–968 用例：injected gateway remains usable after client closes ｜ 局：client@965 被测客户端
    965 ↳ clientFor · 提供模型响应样本 ｜ 参：_@965 忽略的回传值
```

</details>

<a name="src-37"></a>

<details>
<summary>test/study_controller_test.dart · 状态测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/study_controller_test.dart) · 526 行 · [返回索引](#symbols)

```text
12–44 类型 MemoryRepository ｜ 存：saved@14 已保存版本；failSave@15 保存失败；failLoad@15 读取失败
    writes@16 写入日志；saveGate@17 保存闸门；deleteError@18 删除异常；deleteGate@19 删除闸门
  13 MemoryRepository：构造MemoryRepository ｜ 参：initial@13 初始状态
  21–24 load → Future<StudySnapshot>：从内存取样并按需注入故障
  26–33 save → Future<void>：记录保存并受闸门控制 ｜ 参：snapshot@26 状态快照 ｜ 局：gate@28 同步闸门
  35 replace → Future<void>：模拟全库替换 ｜ 参：snapshot@35 状态快照
  37–41 deleteAll → Future<void>：模拟删除并可阻塞或失败
  43 close → Future<void>：模拟内存仓库关闭
46–54 类型 OfflineGateway ｜ 存：signedOut@48 已登出
  47 OfflineGateway：构造OfflineGateway
  50–53 signOut → Future<void>：记录登出
56–526 main → void：注册状态测试及准备逻辑 ｜ 局：day@58 本地日；repository@61 持久化端注入
    gateway@62 服务网关；controller@63 控制器；error@276 错误信息；change@313 变换操作
    change@426 变换操作
  59–60 task → StudyTask：构造测试任务 ｜ 参：id@59 记录标识；remaining@59 剩余量
  65–71 ↳ setUp · 准备单例测试环境
  72–75 ↳ tearDown · 清理测试资源
  77–92 用例：Failed save publishes no task, draft removal, or activity ｜ 局：before@79 前文
  94–110 用例：Queued writes compose on committed state and do not publish early
      局：gate@95 同步闸门；first@97 首次口令；second@98 次列组件
  112–134 用例：A busy-state listener cannot bypass mutation serialization ｜ 局：gate@113 同步闸门
      reentrant@115 重入请求；queued@116 排队操作；first@124 首次口令
    117–122 listener → void：观察通知或触发重入
  136–142 用例：A failed queued operation does not poison later mutations ｜ 局：first@137 首次口令
      second@138 次列组件
    141 ↳ map · 逐项转换 → task.id ｜ 参：task@141 任务对象
  144–157 用例：Load failure retains prior snapshot and blocks accidental overwrite
      局：before@146 前文；writes@150 写入日志
  159–183 用例：Focus retries atomically count actual seconds exactly once ｜ 局：before@163 前文
      writes@176 写入日志
    161–162 record → Future<void>：构造专注记录
  185–201 用例：Focus cannot exceed wall time and feed deletion retains actual time and ids
    190–191 record → Future<void>：构造专注记录
  203–208 用例：Stale task references cannot undo another toggle ｜ 局：stale@205 课程是否过期
  210–220 用例：Draft edits upsert, and confirmation removes only selected ids
    218 ↳ expect · 执行预期失败的操作 → controller.tasks.add
    219 ↳ expect · 执行预期失败的操作 → controller.tasks.first.steps.add
  222–233 用例：Dated courses apply only to their exact calendar tomorrow
  235–255 用例：Advice persists dependencies and deduplicates suggested fingerprints
      局：reopened@246 重开仓库；before@251 前文
    237–239 advice → PlanAdvice：构造日建议 ｜ 参：id@237 记录标识
  257–265 用例：Failed backup replacement preserves the prior committed library ｜ 局：before@259 前文
  267–274 用例：Offline session failure does not prevent local erasure and is visible
  280–301 用例：Partial clear blocks queued writes and reload until deletion is retried: ${error.runtimeType}
      局：gate@282 同步闸门；clearing@285 清空操作；writing@286 写入操作；writes@290 写入日志
  304–311 用例：Explicit backup recovery can unlock editing after partial erasure
    310 ↳ map · 逐项转换 → item.id ｜ 参：item@310 当前元素
  314 ↳ 修改测试截止时间 ｜ 参：item@314 当前元素
  315 ↳ 修改测试剩余量 ｜ 参：item@315 当前元素
  316 ↳ 改变弱项与难度 ｜ 参：item@316 当前元素
  317 ↳ 改变前置步骤 ｜ 参：item@317 当前元素
  319–334 用例：Editing ${change.key} invalidates saved and in-flight AI advice
      局：advice@321 当日建议；requested@325 指定计划；writes@327 写入日志
    329 ↳ having · 提取断言字段 → error.code ｜ 参：error@329 回调异常
    332 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@332 当前时间块
    333 ↳ any · 至少一项命中 → block.subtitle.contains ｜ 参：block@333 当前时间块
  337–352 用例：Queued study edits reject old advice and its new suggestions
      局：requested@339 指定计划；gate@340 同步闸门；edited@342 修改后任务；applied@343 应用结果
  354–382 用例：Full evidence library permits explicit selected deletion and later capture without losing quotations
      局：records@355 专注条目；next@361 待提交值；reopened@377 重开仓库
    355–356 ↳ generate · 逐下标生成元素 → TextEvidence ｜ 参：i@355 遍历下标
    364 ↳ having · 提取断言字段 → error.code ｜ 参：error@364 回调异常
    365 ↳ map · 逐项转换 → item.id ｜ 参：item@365 当前元素
    365 ↳ map · 逐项转换 → item.id ｜ 参：item@365 当前元素
    373 ↳ any · 至少一项命中 → item.id ｜ 参：item@373 当前元素
  384–410 用例：Signed confirmation moves the original identity and retains actual focus and remaining work
      局：original@388 原始请求；edit@389 构造同目标的编辑草稿；moved@395 改期结果
      reopened@406 重开仓库
  412–424 用例：Explicit changed duration updates estimate without resetting actual focus
      局：original@416 原始请求
  427–448 用例：Stale signed confirmation after $change rejects the entire mixed batch
      局：original@429 原始请求；edit@430 构造同目标的编辑草稿；before@441 前文；writes@442 写入日志
    444 ↳ having · 提取断言字段 → error.code ｜ 参：error@444 回调异常
    447 ↳ map · 逐项转换 → draft.id ｜ 参：draft@447 当前草稿
  451–467 用例：Concurrent signed edits validate after preceding commit and cannot duplicate a target
      局：original@453 原始请求；signature@454 编辑基线摘要；first@460 首次口令；second@461 次列组件
    455–456 edit → StudyTask：构造同目标的编辑草稿 ｜ 参：id@455 记录标识
    462 ↳ having · 提取断言字段 → error.code ｜ 参：error@462 回调异常
  469–485 用例：Failed signed edit persistence leaves original and draft available for retry
      局：original@471 原始请求；edit@472 构造同目标的编辑草稿；before@475 前文
  487–511 用例：Calendar events cannot consume actual focus and are excluded from plan advice
      局：before@495 前文；id@501 记录标识
    498 ↳ having · 提取断言字段 → error.code ｜ 参：error@498 回调异常
    509 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@509 当前时间块
    510 ↳ map · 逐项转换 → block.taskId ｜ 参：block@510 当前时间块
  513–525 用例：Dated recurring suggestions remain separate occurrences instead of title duplicates
      局：first@514 首次口令；second@516 次列组件
    519 ↳ map · 逐项转换 → draft.id ｜ 参：draft@519 当前草稿
    521 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@521 当前时间块
    522 ↳ map · 逐项转换 → block.taskId ｜ 参：block@522 当前时间块
    524 ↳ where · 保留符合条件的元素 → block.taskId != null ｜ 参：block@524 当前时间块
    524 ↳ map · 逐项转换 → block.taskId ｜ 参：block@524 当前时间块
```

</details>

<a name="src-38"></a>

<details>
<summary>test/task_test.dart · 任务模型测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/task_test.dart) · 168 行 · [返回索引](#symbols)

```text
5–168 main → void：注册任务模型测试及准备逻辑
  6–8 task → StudyTask：构造测试任务
  10–22 用例：Nullable copy fields can be cleared without changing the original
      局：original@11 原始请求；cleared@12 清空结果；timed@17 带时刻样例；snapshot@19 状态快照
  24–38 用例：Actual focus and remaining work are independent with ceiling minutes
      局：studied@25 学习后任务；legacy@30 旧库适配器；migrated@32 下一步迁移数据
  40–49 用例：Date-only wire values preserve their written calendar date across offsets
      局：json@41 JSON内容；dateOnly@42 仅自然日；timed@45 带时刻样例
    48 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
  51–57 用例：Explicit malformed optional values are not treated as missing defaults
      局：entry@52 键值项
    54 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
  59–64 用例：Calendar arithmetic handles month, year, and daylight-saving boundaries
  66–80 用例：Calendar fields round-trip and nullable fields can be independently cleared
      局：original@67 原始请求；decoded@70 解码结果；cleared@73 清空结果
  82–101 用例：Calendar windows and edit signatures reject partial or malformed records
      局：fields@83 字段集合
    97 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
  103–125 用例：Old version 2 snapshots default only new optional fields without losing records
      局：json@104 JSON内容；migrated@117 下一步迁移数据
    107–112 strip → void：去掉字段模拟旧数据 ｜ 参：item@107 当前元素 ｜ 局：field@108 表单字段
    124 ↳ expect · 执行预期失败的操作 → StudySnapshot.fromJson
  127–142 用例：Edit signatures are stable and cover calendar, focus, estimate and source changes
      局：original@128 原始请求；hash@129 任务摘要；edited@131 修改后任务
  144–150 用例：Confirmed records and planning suggestions cannot retain edit metadata
      局：edit@145 编辑回调
    146 ↳ expect · 执行预期失败的操作 → StudySnapshot.fromJson
    148–149 ↳ expect · 执行预期失败的操作 → PlanAdvice.fromJson
  152–167 用例：Unknown-duration exams serialize as zero without allowing zero-duration work
      局：json@153 JSON内容；event@157 考试事件；restored@161 恢复快照；kind@163 任务种类
    163 ↳ where · 保留符合条件的元素 → kind != TaskKind.exam ｜ 参：kind@163 任务种类
    164 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
    166 ↳ expect · 执行预期失败的操作 → StudyTask.fromJson
```

</details>

<a name="src-39"></a>

<details>
<summary>test/ui_test_support.dart · 组件测试共用替身</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/ui_test_support.dart) · 90 行 · [返回索引](#symbols)

```text
10–21 wireTask → Map<String, dynamic>：构造协议任务样本 ｜ 参：title@10 标题；subject@11 科目
    kind@11 任务种类；sourceQuote@11 来源原文；scheduledFor@12 指定学习日
    windowStartMinute@12 窗口起始分钟；windowEndMinute@12 窗口终止分钟；editTargetId@13 被改任务编号
23–50 类型 MemoryStudyRepository ｜ 存：value@25 当前值；failWrites@26 注入写失败
    imported@27 导入快照；previews@28 预览次数
  24 MemoryStudyRepository：构造MemoryStudyRepository ｜ 参：initial@24 初始状态
  30–36 importBackup → Future<StudySnapshot>：返回预设的导入快照 ｜ 参：bytes@30 字节数据
      password@30 备份口令
  38 load → Future<StudySnapshot>：读测试库
  40–43 save → Future<void>：保存或按配置注入失败 ｜ 参：snapshot@40 状态快照
  45 replace → Future<void>：记录恢复替换 ｜ 参：snapshot@45 状态快照
  47 deleteAll → Future<void>：清空测试库
  49 close → Future<void>：结束测试库生命周期
52–78 类型 FakeHostedGateway ｜ 存：statusCalls@53 状态查询次数；requests@54 请求集合
    respond@55 响应生成器
  57–62 status → Future<HostedAiStatus>：返回模拟托管状态
  64–77 send → Future<Map<String, dynamic>>：交给注入的响应器 ｜ 参：operation@64 请求操作
      input@64 输入内容；consent@65 单次同意 ｜ 局：content@68 回答正文
80–90 类型 RecordingStudyController ｜ 存：attempts@82 保存尝试
  81 RecordingStudyController：构造RecordingStudyController ｜ 参：repository@81 持久化端注入
      gateway@81 服务网关
  84–89 recordFocus → Future<void>：记录专注保存尝试 ｜ 参：recordId@84 专注段编号；taskId@84 任务标识
      seconds@85 秒数；startedAt@85 开始时间；endedAt@85 结束时间
```

</details>

<a name="src-40"></a>

<details>
<summary>test/voice_input_test.dart · 语音录入测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/voice_input_test.dart) · 488 行 · [返回索引](#symbols)

```text
存：speech@13 设备语音通道
15–458 main → void：注册语音录入测试及准备逻辑 ｜ 局：binding@16 测试绑定；gateway@18 服务网关
  19 ↳ setUp · 准备单例测试环境
  21–23 ↳ tearDown · 清理测试资源
  25–38 openVoice → Future<void>：进入语音页 ｜ 参：tester@25 组件驱动器 ｜ 局：store@30 学习控制器
  40–51 nativeEvent → Future<void>：模拟平台事件 ｜ 参：tester@41 组件驱动器；method@42 HTTP方法
      arguments@43 通道参数
    48 ↳ handlePlatformMessage · 接收平台回执 ｜ 参：_@48 忽略的回传值
  53 studyText → Finder：读取原文编辑区
  54 reviewText → Finder：读取待核对转写
  56–57 fieldText → String：读取指定文本框 ｜ 参：tester@56 组件驱动器；finder@56 元素定位器
  59–64 tapText → Future<void>：点击指定文字 ｜ 参：tester@59 组件驱动器；label@59 标签文字
      局：button@60 按钮
  66–114 用例：Bottom mic opens voice from Calendar without starting or changing tabs
      参：tester@66 组件驱动器 ｜ 局：store@71 学习控制器；result@73 返回值；calls@74 调用次数
      mic@90 麦克风；circle@99 按钮圆面
    75–80 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@75 通道调用
  116–165 用例：Model clips require approval; retry and transcript review preserve typed work
      参：tester@116 组件驱动器 ｜ 局：provider@121 文本服务商；recorder@122 录音实例
      store@123 学习控制器；circle@130 按钮圆面
    126 ↳ createRecorder · 注入录音器替身
  167–192 用例：Narrow phone: backgrounding a recording discards the clip without uploading
      参：tester@167 组件驱动器 ｜ 局：provider@173 文本服务商；recorder@174 录音实例
      store@175 学习控制器；mic@179 麦克风
    178 ↳ createRecorder · 注入录音器替身
  194–250 用例：Final voice text must be edited or confirmed before extraction
      参：tester@195 组件驱动器 ｜ 局：result@197 返回值
    198–211 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@198 通道调用
  252–271 用例：Recording limit is distinct from final transcription quality
      参：tester@252 组件驱动器 ｜ 局：result@253 返回值
    254–257 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@254 通道调用
  273–293 用例：An interrupted recording without words reports the native failure
      参：tester@273 组件驱动器
    274–284 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@274 通道调用
  295–313 用例：Interrupted incomplete speech can be discarded without changing typed text
      参：tester@295 组件驱动器
    296–301 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@296 通道调用
  315–328 用例：Android string results require review without claiming they were finalized
      参：tester@315 组件驱动器
    316–319 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@316 通道调用
  332–367 用例：Denied permission appears beside voice controls with Settings recovery
      参：tester@332 组件驱动器 ｜ 局：openedSettings@333 已打开设置
    334–345 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@335 通道调用
  373–405 用例：Stopping errors cancel capture without trapping the recording UI
      参：tester@373 组件驱动器 ｜ 局：result@374 返回值；cancelled@375 已取消
    376–391 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@377 通道调用
  409–426 用例：Cancelling voice setup leaves typed text and no transcript or error
      参：tester@409 组件驱动器 ｜ 局：result@410 返回值
    411–415 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@411 通道调用
  428–457 用例：A silent native session times out and releases voice controls
      参：tester@429 组件驱动器 ｜ 局：result@431 返回值；cancelled@432 已取消
    433–442 ↳ setMockMethodCallHandler · 模拟平台分派 ｜ 参：call@434 通道调用
460–469 类型 _SpeechGateway ｜ 存：uploads@461 上传记录
  463–468 transcribe → Future<String>：模拟片段上传与转写返回 ｜ 参：wav@463 WAV字节
      consent@463 单次同意
471–488 类型 _TestRecorder ｜ 存：started@472 开始时刻；limit@473 时长上限
  475–478 start → Future<void>：记录模拟启动 ｜ 参：onLimit@475 达上限回调；onError@475 异常回调
  480–483 stop → Future<Uint8List>：返回测试音频
  485 cancel → Future<void>：模拟取消录音
  487 dispose → Future<void>：释放替身状态
```

</details>

<a name="src-41"></a>

<details>
<summary>test/voice_recorder_test.dart · 录音器测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/voice_recorder_test.dart) · 357 行 · [返回索引](#symbols)

```text
8–259 main → void：注册录音器测试及准备逻辑 ｜ 局：mic@9 麦克风；recorder@10 录音实例
    recordingError@11 录音异常匹配器；length@86 要求长度；event@213 考试事件
  13–25 ↳ setUp · 准备单例测试环境 ｜ 局：previous@14 上一项
    18–24 ↳ addTearDown · 注册用例后清理
  27–31 start → Future<void>：以测试回调启动被测录音器 ｜ 参：onLimit@27 达上限回调
      onError@27 异常回调
    29 ↳ start · 启动录音的异常断言
    30 ↳ fail · 未预期回调则判失败
  35–83 用例：minimum WAV includes signed samples split across chunks and stop ｜ 局：wav@43 WAV字节
      data@78 结构化数据
  89–94 用例：rejects $length bytes instead of padding or emitting broken PCM
  100–119 用例：caps an oversized chunk, drains once and preserves the final sample
      局：calls@101 调用次数；limit@102 时长上限；wav@113 WAV字节
    104–107 ↳ onLimit · 记录达到录音上限
  122–145 用例：time limit releases a stalled microphone before UI response ｜ 局：expire@125 模拟到时
      calls@126 调用次数
    128 ↳ runZoned · 注入文件或定时器行为
      128 ↳ onLimit · 记录达到录音上限
    130–135 ↳ createTimer · 拦截截止定时器 ｜ 参：self@130 当前执行区；parent@130 父执行区代理
        zone@130 计时器作用域；duration@130 定时器时长；callback@130 定时回调
  149–158 用例：permission denial and unsupported encoders never open capture
  161–173 用例：dispose during permission request prevents a late start ｜ 局：permission@162 授权结果
      starting@164 正在启动；disposing@166 正在释放
  175–184 用例：cancel discards audio and a new take starts empty
  188–200 用例：cancellation during stop cannot return buffered private speech
      局：draining@191 正在排空；stopping@193 正在停止；cancelling@195 取消中
  205–210 用例：refuses a negotiated fallback rather than mislabeling 48 kHz audio
  216–233 用例：$event aborts capture and never returns a partial recording
      局：aborted@217 中断信号
  239–257 用例：native errors do not expose private details or prevent cleanup
      局：draining@241 正在排空；result@243 返回值
    247 ↳ having · 提取断言字段 → e.toString ｜ 参：e@247 当前条目或异常
262–357 类型 _Microphone ｜ 存：audio@263 音频负载；states@264 控件状态集；config@265 录音配置
    changed@266 篡改样本；requested@267 指定计划；stopping@268 正在停止；released@269 释放信号
    permission@270 授权结果；drain@271 排空闸门；tail@272 尾部字节；effectiveRate@273 实际采样率
    supported@274 可验证日期；disposed@275 已释放；recording@276 录音中；starts@277 启动次数
    stops@278 停止次数；cancels@279 取消次数
  282–287 create → Future<void>：模拟创建录音器 ｜ 参：recorderId@282 录音器编号
  290–293 isEncoderSupported → Future<bool>：模拟格式支持 ｜ 参：recorderId@291 录音器编号
      encoder@292 编码器
  296–299 hasPermission → Future<bool>：模拟权限状态 ｜ 参：recorderId@296 录音器编号
      request@296 请求对象
  302–307 setOnConfigChanged → void：保存采音配置监听 ｜ 参：recorderId@303 录音器编号
      handler@304 配置回调
  310 onStateChanged → Stream<RecordState>：暴露插件状态流 ｜ 参：recorderId@310 录音器编号
  313 onStopped → Stream<RecordStop>：暴露停止事件 ｜ 参：recorderId@313 录音器编号
  316–327 startStream → Future<Stream<Uint8List>>：启动可控音频流 ｜ 参：recorderId@317 录音器编号
      config@318 录音配置
  330–338 stop → Future<String?>：模拟正常停录 ｜ 参：recorderId@330 录音器编号
      局：bytes@335 字节数据
  341–345 cancel → Future<void>：模拟插件取消 ｜ 参：recorderId@341 录音器编号
  348 isRecording → Future<bool>：查询模拟录音状态 ｜ 参：recorderId@348 录音器编号
  351–356 dispose → Future<void>：记录插件释放 ｜ 参：recorderId@351 录音器编号
```

</details>

<a name="src-42"></a>

<details>
<summary>test/widget_test.dart · 端到端组件测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/test/widget_test.dart) · 620 行 · [返回索引](#symbols)

```text
15–620 main → void：注册端到端组件测试及准备逻辑
  16–21 size → void：设置测试视口 ｜ 参：tester@16 组件驱动器；width@16 设备宽度
  23–31 tapText → Future<void>：点击指定文字 ｜ 参：tester@23 组件驱动器；text@23 输入文本
  33–39 controller → Future<StudyController>：注入内存控制器 ｜ 参：repository@33 持久化端注入
      gateway@34 服务网关 ｜ 局：value@35 当前值
  41–45 openCapture → Future<void>：打开录入流程 ｜ 参：tester@41 组件驱动器；store@41 学习控制器
  47–56 用例：Desktop keeps sidebar navigation and the local empty timeline
      参：tester@47 组件驱动器 ｜ 局：store@49 学习控制器
  58–87 用例：Local drafts persist without becoming assignments until reviewed
      参：tester@58 组件驱动器 ｜ 局：repository@60 持久化端注入；gateway@61 服务网关
      store@62 学习控制器；button@71 按钮；restored@76 恢复快照
  89–117 用例：Bare review asks clarification and retries with the original text
      参：tester@89 组件驱动器 ｜ 局：gateway@91 服务网关；store@96 学习控制器；input@98 输入内容
    92–95 ↳ gateway.respond · 提供模拟模型输出 ｜ 参：operation@92 请求操作；input@92 输入内容
  119–170 用例：A phone can resolve a shared time, review both drafts and see them on the right day
      参：tester@119 组件驱动器 ｜ 局：tomorrow@121 次日；date@122 日期；math@123 数学任务
      english@124 英文科目匹配；text@125 输入文本；answer@126 澄清回答；gateway@127 服务网关
      store@141 学习控制器；day@162 本地日
    128–140 ↳ gateway.respond · 提供模拟模型输出 ｜ 参：operation@128 请求操作；input@128 输入内容
        局：clarified@129 已补答
    151 ↳ map · 逐项转换 → t.windowStartMinute ｜ 参：t@151 任务项
  172–184 用例：Local bare review keeps input and asks for details without upload
      参：tester@172 组件驱动器 ｜ 局：gateway@174 服务网关；store@175 学习控制器
  186–229 用例：Tomorrow evening and future exam appear only on their calendar days
      参：tester@186 组件驱动器 ｜ 局：store@188 学习控制器；tomorrow@189 次日；examDay@190 考试日
      day@218 本地日
    202–212 select → Future<void>：选择指定条目 ｜ 参：date@202 日期 ｜ 局：day@208 本地日
  231–283 用例：Saved move is reviewed then replaces the same task without duplicating it
      参：tester@231 组件驱动器 ｜ 局：now@233 参考时刻；tomorrow@234 次日；original@235 原始请求
      draft@238 当前草稿；repository@241 持久化端注入；store@243 学习控制器
      draftTitle@249 草稿标题控件；restored@264 恢复快照；reopened@280 重开仓库
  285–302 用例：Every expanded occurrence remains reviewable and confirms without truncation
      参：tester@285 组件驱动器 ｜ 局：start@287 起始位置；drafts@288 待审任务
      repository@291 持久化端注入；store@292 学习控制器
    288–290 ↳ generate · 逐下标生成元素 → StudyTask ｜ 参：index@288 位置索引
  304–325 用例：Every extraction asks named-provider consent and cancellation sends nothing
      参：tester@304 组件驱动器 ｜ 局：gateway@306 服务网关；store@308 学习控制器
    307 ↳ gateway.respond · 提供模拟模型输出 ｜ 参：operation@307 请求操作；input@307 输入内容
  327–344 用例：AI failure preserves input and local source without silently parsing
      参：tester@327 组件驱动器 ｜ 局：gateway@329 服务网关；store@330 学习控制器
    329 ↳ ..respond · 注入网关响应或错误 ｜ 参：operation@329 请求操作；input@329 输入内容
  346–359 用例：Marked feedback saves evidence without fabricated assignments or upload
      参：tester@346 组件驱动器 ｜ 局：gateway@348 服务网关；store@349 学习控制器
  361–397 用例：Full source library can be freed without losing capture input or other records
      参：tester@361 组件驱动器 ｜ 局：repository@363 持久化端注入；gateway@366 服务网关
      store@367 学习控制器
    364–365 ↳ generate · 逐下标生成元素 → TextEvidence ｜ 参：i@364 遍历下标
    387 ↳ any · 至少一项命中 → source.id ｜ 参：source@387 输入来源
  399–420 用例：AI planning rejects a real task edit while its response is pending
      参：tester@399 组件驱动器 ｜ 局：response@401 响应对象；gateway@402 服务网关
      store@403 学习控制器
    402 ↳ ..respond · 注入网关响应或错误 ｜ 参：operation@402 请求操作；input@402 输入内容
  422–444 用例：Task editor returns an immutable copy with independent remaining estimate
      参：tester@422 组件驱动器 ｜ 局：original@424 原始请求；result@426 返回值
    427–432 ↳ builder · 按当前上下文构建内容 → Scaffold ｜ 参：ctx@427 弹窗上下文
      428–431 ↳ onPressed · 按钮触发 → result = await
        430 ↳ builder · 按当前上下文构建内容 → TaskEditor ｜ 参：_@430 忽略的回传值
  446–465 用例：Narrow navigation exposes hosted status, encrypted backups and dated courses
      参：tester@446 组件驱动器 ｜ 局：store@448 学习控制器
  467–502 用例：Future planning day survives local and approved AI actions and schedules deferred work
      参：tester@467 组件驱动器 ｜ 局：gateway@469 服务网关；store@470 学习控制器；now@471 参考时刻
      tomorrow@472 次日；key@473 组件身份键
  504–522 用例：Task search combines with filters and can reset an empty result
      参：tester@504 组件驱动器 ｜ 局：store@506 学习控制器
  524–552 用例：Calendar opens the chosen evening at large text sizes ｜ 参：tester@524 组件驱动器
      局：store@530 学习控制器；date@531 日期；cell@540 日历单元格
  554–584 用例：Backup import is nonmutating until decrypted preview is explicitly confirmed
      参：tester@554 组件驱动器 ｜ 局：repository@556 持久化端注入；store@560 学习控制器
    563 ↳ selectBackup · 注入测试备份
  586–619 用例：Failed focus save blocks leaving and retry uses the same segment ID
      参：tester@586 组件驱动器 ｜ 局：repository@588 持久化端注入；store@589 学习控制器
      task@591 任务对象；now@593 参考时刻
    594–598 ↳ builder · 按当前上下文构建内容 → Scaffold ｜ 参：ctx@594 弹窗上下文
      595–596 ↳ onPressed · 按钮触发 → Navigator.of
        596 ↳ builder · 按当前上下文构建内容 → FocusPage ｜ 参：_@596 忽略的回传值
          596 ↳ now · 注入固定时间
```

</details>

<a name="src-43"></a>

<details>
<summary>server/config.mjs · 环境与路由</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/config.mjs) · 74 行 · [返回索引](#symbols)

```text
存：mobileRoot@4 应用根目录；SPEECH_ENDPOINT@5 语音固定端点；zhipuBase@6 智谱默认基址
7 isLoopback：识别回环主机 ｜ 参：host@7 主机名
8 first：选第一个有效环境值 ｜ 参：values@8 值集合
  8 ↳ find · 查找首个有效环境值 ｜ 参：value@8 当前值
9–13 number：限制数字配置区间 ｜ 参：value@9 当前值；fallback@9 默认值；min@9 下限；max@9 上限
    局：result@10 返回值
15–74 loadConfig：解析并检查启动配置 ｜ 参：env@15 环境配置 ｜ 局：production@16 生产开关
    host@17 主机名；port@18 监听端口；origin@20 服务源；secret@25 会话签名秘密；invite@26 邀请码
    key@30 文本模型服务凭据；defaultBase@31 候选服务地址；base@33 选定的上游基址；model@34 文本模型
    endpoint@37 模型端点；speechKey@48 独立语音凭据；speechProvider@52 语音服务商
    speechModel@53 语音模型；configured@59 已启用模型标志
  54–56 ↳ some · 查找至少一个违规项 ｜ 参：value@54 当前值
```

</details>

<a name="src-44"></a>

<details>
<summary>server/connection.test.mjs · 连接测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/connection.test.mjs) · 68 行 · [返回索引](#symbols)

```text
10–68 用例：sequential session GET/POST responses reuse a live connection without retries
    参：t@10 测试上下文 ｜ 局：root@11 临时根目录；assets@12 静态资源目录；config@15 录音配置
    app@20 应用实例；agent@21 HTTP连接池；sockets@29 套接字集合；cookie@30 会话Cookie
    method@64 HTTP方法
  22–26 ↳ after · 结束后释放测试资源
  27 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@27 日期转换器
  33–63 request：验证持久连接上的HTTP响应 ｜ 参：method@33 HTTP方法 ｜ 局：body@34 请求体
    35–62 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@35 日期转换器；reject@35 拒绝回调
        局：req@36 请求流
      43–57 ↳ request · 收集响应分片 ｜ 参：res@43 响应流 ｜ 局：chunks@44 字节块列表
        45 ↳ on · 收集HTTP数据分片 ｜ 参：chunk@45 数据分片
        47–56 ↳ on · 结束后断言完整响应 ｜ 参：error@55 回调异常 ｜ 局：value@51 当前值
      58 ↳ on · 登记连接供释放 ｜ 参：socket@58 连接套接字
      60 ↳ setTimeout · 超时中止
```

</details>

<a name="src-45"></a>

<details>
<summary>server/index.mjs · 服务入口</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/index.mjs) · 28 行 · [返回索引](#symbols)

```text
存：app@4 服务实例；config@6 录音配置；stopping@15 关闭防重入标志；signal@16 进程终止信号
8–11 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@8 日期转换器；reject@8 拒绝回调
17–21 ↳ on · 防重入地停止服务
26 ↳ catch · 隔离关闭失败
```

</details>

<a name="src-46"></a>

<details>
<summary>server/prompts.mjs · 系统提示</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/prompts.mjs) · 39 行 · [返回索引](#symbols)

```text
存：common@1 规划公共提示；prompts@7 提取与规划系统指令
```

</details>

<a name="src-47"></a>

<details>
<summary>server/provider.mjs · 上游适配</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/provider.mjs) · 151 行 · [返回索引](#symbols)

```text
存：PROVIDER_TIMEOUT_MS@6 上游超时毫秒；MAX_RESPONSE_BYTES@7 响应最大字节
    networkFailureCodes@8 网络故障码白名单；neutralExtractionFields@13 提取中性字段
5 failure：将上游错误归类 ｜ 参：code@5 错误代号
19–40 extractionMetadata：补齐提取中性引用字段 ｜ 参：result@19 返回值；input@19 已验证输入
    局：task@22 任务对象；field@24 表单字段；field@35 表单字段
42–54 chatBody：组装聊天请求 ｜ 参：config@42 录音配置；operation@42 请求操作；input@42 已验证输入
    局：body@43 请求体
56–63 speechBody：组装单段音频请求 ｜ 参：config@56 录音配置；audio@56 音频负载
    局：data@57 结构化数据
65–151 callProvider：调用上游并限制耗时与响应 ｜ 参：config@65 录音配置；operation@65 请求操作
    input@65 已验证输入；signal@65 终止信号；fetcher@65 请求函数；error@134 错误信息
    局：speech@66 设备语音通道；key@67 服务凭据；body@68 请求体；maxBytes@69 字节上限
    timeout@70 超时控制；combined@71 联合取消信号；response@72 上游HTTP响应；stage@73 调用阶段
    reader@92 响应流读取器；chunks@93 字节块列表；length@94 要求长度；done@97 完成标记
    value@97 当前值；bytes@108 字节数据；envelope@109 封包；content@111 回答正文
    transcript@113 转写编辑器；choice@117 当前模型回答；parsed@128 基础解析结果；result@132 返回值
    networkCode@135 网络错误分类
  104 ↳ catch · 隔离关闭失败
  125 ↳ some · 查找至少一个违规项 ｜ 参：secret@125 口令值
  149 ↳ catch · 隔离关闭失败
```

</details>

<a name="src-48"></a>

<details>
<summary>server/schema.mjs · 协议校验</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/schema.mjs) · 211 行 · [返回索引](#symbols)

```text
存：validateTranscript@28 转写校验器；id@63 标识文本校验器
1–7 类型 HttpError
  2–6 constructor：携带状态码与安全错误 ｜ 参：status@2 状态值；code@2 错误代号；message@2 用户提示
      局：status@4 状态值；code@5 错误代号
9–11 reject：拒绝非法输入
12–21 object：严格逐键校验对象 ｜ 参：value@12 当前值；fields@12 字段集合 ｜ 局：result@15 返回值
    key@16 JSON字段名；validate@16 校验函数
  14 ↳ some · 查找至少一个违规项 ｜ 参：key@14 字段名
22–27 text：生成受限文本校验器 ｜ 参：max@22 上限；empty@22 是否接受空串
  22–27 ↳ 限制文本长度、控制符与敏感模式 ｜ 参：value@22 当前值
29–32 integer：生成整数校验器 ｜ 参：min@29 下限；max@29 上限
  29–32 ↳ 校验安全整数和上下界 ｜ 参：value@29 当前值
33–36 boolean：校验布尔类型 ｜ 参：value@33 当前值
37 nullable：扩展空值分支 ｜ 参：validate@37 校验函数
  37 ↳ 放行空值，校验其他值 ｜ 参：value@37 当前值
38–41 list：校验列表及成员 ｜ 参：max@38 上限；validate@38 校验函数
  38–41 ↳ 限制数组大小并逐项验证 ｜ 参：value@38 当前值
42 enumeration：限制枚举值 ｜ 参：choices@42 允许的取值
  42 ↳ 要求枚举值存在 ｜ 参：value@42 当前值
43–52 date：检查ISO日期与进位 ｜ 参：value@43 当前值 ｜ 局：match@45 正则命中；calendar@47 日历日期
53–57 localDay：强制仅本地日期 ｜ 参：value@53 当前值
58–62 windowFields：核验窗口成对且递增 ｜ 参：value@58 当前值
64–75 task：验证上下文内已确认任务 ｜ 参：value@64 当前值
  74 ↳ list · 检查嵌套元素 ｜ 参：value@74 当前值
76–100 context：验证请求中学习上下文 ｜ 参：value@76 当前值
  77–83 preferences：校验偏好 ｜ 参：value@77 当前值
  85–87 ↳ list · 检查嵌套元素 ｜ 参：value@85 当前值
  88–91 ↳ list · 检查嵌套元素 ｜ 参：value@88 当前值
  92–94 ↳ list · 检查嵌套元素 ｜ 参：value@92 当前值
  95–99 contextLimits：校验上下文计数 ｜ 参：value@95 当前值
103–146 validateAiRequest：校验操作及输入分支 ｜ 参：value@103 当前值 ｜ 局：operation@107 请求操作
    input@108 按操作重建的参数；tasks@111 任务集合；task@113 验证上下文内已确认任务
    target@117 目标自然日；next@118 下一自然日；p@120 请求偏好；record@125 专注记录项
    distance@132 日期跨度；minute@135 分钟值；eligible@137 当日合法ID集合
  105 ↳ some · 查找至少一个违规项 ｜ 参：key@105 字段名
  112 ↳ map · 逐项转换 ｜ 参：task@112 验证上下文内已确认任务
  137–141 ↳ filter · 保留符合约束的元素 ｜ 参：task@137 验证上下文内已确认任务
  141 ↳ map · 逐项转换 ｜ 参：task@141 验证上下文内已确认任务
  143 ↳ some · 查找至少一个违规项 ｜ 参：id@143 标识文本校验器
148–168 wireTask：核对上游草稿及日期语义 ｜ 参：value@148 当前值 ｜ 局：result@149 返回值
170–194 validateAiResult：校验模型输出外形 ｜ 参：operation@170 请求操作；value@170 当前值
    局：result@172 返回值；task@173 验证上下文内已确认任务；result@178 返回值
    task@190 验证上下文内已确认任务
  180–183 dependencies：校验依赖映射 ｜ 参：value@180 当前值
    182 ↳ map · 逐项转换 ｜ 参：key@182 字段名；ids@182 标识集合
  184–187 reasons：校验理由映射 ｜ 参：value@184 当前值
    186 ↳ map · 逐项转换 ｜ 参：key@186 字段名；reason@186 原因
196–211 parseJson：限深后解析JSON ｜ 参：text@196 输入文本 ｜ 局：depth@197 解析深度
    quoted@198 字符串内；escaped@199 转义状态；c@200 当前码元
```

</details>

<a name="src-49"></a>

<details>
<summary>server/security.test.mjs · 服务边界测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/security.test.mjs) · 497 行 · [返回索引](#symbols)

```text
存：testSecret@13 测试会话密钥；testInvite@14 假邀请码
15–25 input：构造操作输入
26 aiBody：构造AI请求体
27–55 fixture：创建带模拟上游的隔离测试服务 ｜ 参：t@27 测试上下文；overrides@27 覆盖配置
    fetcher@27 请求函数 ｜ 局：root@28 临时根目录；assets@29 静态资源目录；config@33 录音配置
    app@39 应用实例
  40 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@40 日期转换器
  42 ↳ after · 结束后释放测试资源
  43 request：向隔离测试服务发送请求 ｜ 参：path@43 请求路径；options@43 请求选项
  44–53 signIn：建立测试登录会话 ｜ 局：response@45 响应对象；cookie@50 测试Cookie；value@51 当前值
57–68 用例：production fails closed and aliases resolve without embedding credentials in status
    局：config@63 录音配置
  58 ↳ throws · 执行预期抛错的函数或核对异常
  59 ↳ throws · 执行预期抛错的函数或核对异常
  60 ↳ throws · 执行预期抛错的函数或核对异常
  61 ↳ throws · 执行预期抛错的函数或核对异常
  62 ↳ throws · 执行预期抛错的函数或核对异常
70–81 用例：exact operation schema rejects raw proxy, credential and media fields
    局：extra@72 附加参数
  73 ↳ throws · 执行预期抛错的函数或核对异常
  74 ↳ throws · 执行预期抛错的函数或核对异常
  76 ↳ throws · 执行预期抛错的函数或核对异常
  77 ↳ throws · 执行预期抛错的函数或核对异常
  78 ↳ throws · 执行预期抛错的函数或核对异常
  79 ↳ throws · 执行预期抛错的函数或核对异常
  80 ↳ throws · 执行预期抛错的函数或核对异常
83–110 用例：daily spending persists across restart and new sessions cannot bypass global budget
    参：t@83 测试上下文 ｜ 局：root@84 临时根目录；config@86 录音配置；now@87 计费或过期基准时刻
    store@88 学习控制器；first@89 首次口令；reservation@90 预占记录；attempt@94 尝试编号
    second@100 次列组件；third@102 第三次请求；disk@107 落盘内容
  85 ↳ after · 结束后释放测试资源
  93 ↳ throws · 执行预期抛错的函数或核对异常
  93 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@93 回调异常
  97 ↳ throws · 执行预期抛错的函数或核对异常
  97 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@97 回调异常
  104 ↳ throws · 执行预期抛错的函数或核对异常
  104 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@104 回调异常
112–130 用例：concurrent reservations survive restart and expire only after provider deadline
    参：t@112 测试上下文 ｜ 局：root@113 临时根目录；config@115 录音配置；now@116 计费或过期基准时刻
    store@117 学习控制器；first@118 首次口令；second@119 次列组件；lease@120 并发租约
  114 ↳ after · 结束后释放测试资源
  121 ↳ throws · 执行预期抛错的函数或核对异常
  121 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@121 回调异常
  122 ↳ throws · 执行预期抛错的函数或核对异常
  122 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@122 回调异常
  125 ↳ throws · 执行预期抛错的函数或核对异常
  125 ↳ throws · 执行预期抛错的函数或核对异常 ｜ 参：error@125 回调异常
132–151 用例：HTTP origin, CSRF, consent, type and size boundaries reject before provider dispatch
    参：t@132 测试上下文 ｜ 局：dispatches@133 分发计数；f@134 本次隔离服务夹具；login@135 登录结果
    noOrigin@137 缺来源请求；noCsrf@140 缺令牌请求；status@149 HTTP状态
  134 ↳ fixture · 注入上游行为
  136 post：模拟带凭据提交 ｜ 参：headers@136 请求头；body@136 测试请求或响应正文
153–177 用例：closed invitation sessions are private, revocable and login attempts are durable
    参：t@153 测试上下文 ｜ 局：f@154 本次隔离服务夹具；anonymous@155 匿名会话；login@163 登录结果
    response@167 响应对象；logout@171 登出结果
  159–161 wrong：使用错误邀请码发起登录
179–187 用例：production session cookies have Secure, HttpOnly and Strict attributes
    参：t@179 测试上下文 ｜ 局：f@180 本次隔离服务夹具；response@181 响应对象
189–204 用例：static serving has real wasm MIME and blocks traversal, dotfiles and symlink escapes
    参：t@189 测试上下文 ｜ 局：f@190 本次隔离服务夹具；wasm@193 渲染资源；page@199 页码
206–244 用例：provider failures cannot disclose reflected private text and are never retried or redirected
    参：t@206 测试上下文 ｜ 局：privateText@207 合成隐私文本；diagnostics@208 脱敏诊断
    received@210 收到请求；upstream@211 模拟上游；config@219 录音配置；calls@222 调用次数
    stages@239 阶段集合；logged@242 已记录诊断
  209 ↳ method · 捕获日志或诊断 ｜ 参：args@209 调用参数
  211–216 ↳ createServer · 处理HTTP请求 ｜ 参：request@211 向隔离测试服务发送请求
      response@211 响应对象
  217 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@217 日期转换器
  218 ↳ after · 结束后释放测试资源
    218 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@218 日期转换器
  220 ↳ rejects · 核对异步失败类别 ｜ 参：error@220 回调异常
  223–233 fetcher：模拟可观测上游 ｜ 参：_url@223 测试地址；options@223 请求选项
      局：request@226 向隔离测试服务发送请求
  233 ↳ rejects · 核对异步失败类别 ｜ 参：error@233 回调异常
  235 fetcher：模拟可观测上游
  235 ↳ rejects · 核对异步失败类别 ｜ 参：error@235 回调异常
  236–238 fetcher：模拟可观测上游
  238 ↳ rejects · 核对异步失败类别 ｜ 参：error@238 回调异常
  239 ↳ map · 逐项转换 ｜ 参：entry@239 键值项
  241 ↳ some · 查找至少一个违规项 ｜ 参：entry@241 键值项
246–261 用例：provider dispatch failures still consume durable allowance and leak no input
    参：t@246 测试上下文 ｜ 局：calls@247 调用次数；f@248 本次隔离服务夹具；login@252 登录结果
    options@253 请求选项；response@254 响应对象；error@256 错误信息
  248–251 ↳ fixture · 注入上游行为
263–270 confirmedTask：构造已确认协议任务
271–277 planBody：构造规划请求体 ｜ 局：context@272 协议学习上下文
279–300 用例：task context uses exact remaining work without invented timestamps or draft stages
    局：patch@281 变更字段；body@285 测试请求或响应正文；patch@289 变更字段
    body@291 测试请求或响应正文；exhausted@295 用尽估时项
  287 ↳ throws · 执行预期抛错的函数或核对异常
  293 ↳ throws · 执行预期抛错的函数或核对异常
302–313 用例：courses require an explicit relevant calendar date and no legacy promotion
    局：coursesDate@303 课程所属日；body@304 测试请求或响应正文；coursesDate@308 课程所属日
    body@309 测试请求或响应正文
  306 ↳ throws · 执行预期抛错的函数或核对异常
315–332 用例：focus and feedback records preserve real evidence and reject impossible durations
    局：body@316 测试请求或响应正文
  328 ↳ throws · 执行预期抛错的函数或核对异常
  331 ↳ throws · 执行预期抛错的函数或核对异常
334–348 用例：calendar overflow, secrets, excessive target days and duplicate confirmed ids fail closed
    局：overflow@335 超额分钟；sourceText@338 原始文本；body@340 测试请求或响应正文
    distant@343 远期日期；duplicate@345 重复项
  337 ↳ throws · 执行预期抛错的函数或核对异常
  341 ↳ throws · 执行预期抛错的函数或核对异常
  344 ↳ throws · 执行预期抛错的函数或核对异常
  346 ↳ throws · 执行预期抛错的函数或核对异常
  347 ↳ throws · 执行预期抛错的函数或核对异常
350–365 用例：calendar context rejects ineligible events, other study days and invalid windows
    局：patch@351 变更字段；body@358 测试请求或响应正文；evening@362 晚间时段
  360 ↳ throws · 执行预期抛错的函数或核对异常
367–374 wireTask：构造协议任务样本
376–388 用例：extract protocol preserves actionable questions and full calendar fields
    局：result@377 返回值；config@379 录音配置；response@380 响应对象
  381–383 fetcher：模拟可观测上游
  386 ↳ throws · 执行预期抛错的函数或核对异常
  387 ↳ throws · 执行预期抛错的函数或核对异常
390–405 用例：wire calendar results fail closed on invalid date, recurrence, edits and event blocks
    局：patch@391 变更字段；patch@400 变更字段
  398 ↳ throws · 执行预期抛错的函数或核对异常
  401–403 ↳ throws · 执行预期抛错的函数或核对异常
407–417 用例：unknown exam duration normalizes only events, never required study work
    局：exam@408 考试类别；event@409 考试事件；minutes@411 估计分钟；patch@414 变更字段
  412 ↳ throws · 执行预期抛错的函数或核对异常
  415 ↳ throws · 执行预期抛错的函数或核对异常
419–448 用例：extraction binds current-source citations without trusting historical citations
    局：config@420 录音配置；task@421 任务对象；currentInput@428 当前输入；citation@429 来源引用
    response@435 响应对象；citation@438 来源引用
  425–427 respond：返回预设模型输出 ｜ 参：value@425 当前值
    425–427 ↳ 返回上游任务样本
  446 ↳ rejects · 核对异步失败类别 ｜ 参：error@446 回调异常
450–469 用例：event non-applicable difficulty cannot discard a grounded multi-task extraction
    局：config@451 录音配置；homework@452 作业模式；exam@454 考试类别；review@456 复习模式
    response@462 响应对象；invalid@465 校验失败项
  459–461 respond：返回预设模型输出 ｜ 参：tasks@459 任务集合
    459–461 ↳ 返回预置上游响应
  467 ↳ rejects · 核对异步失败类别 ｜ 参：error@467 回调异常
471–497 用例：extraction defaults only absent neutral metadata and keeps clock precision explicit
    局：config@472 录音配置；minimal@473 最少字段；response@478 响应对象；canonical@479 标准化结果
    dated@484 带日期样例；dateResponse@485 日期响应；invalid@487 校验失败项
  475–477 respond：返回预设模型输出 ｜ 参：value@475 当前值
    475–477 ↳ 返回预置上游响应
  495 ↳ rejects · 核对异步失败类别 ｜ 参：error@495 回调异常
```

</details>

<a name="src-50"></a>

<details>
<summary>server/server.mjs · HTTP网关</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/server.mjs) · 249 行 · [返回索引](#symbols)

```text
存：MAX_BODY@9 请求体上限；mime@10 扩展名类型表
18 fail：抛出指定HTTP错误 ｜ 参：status@18 生成会话和模型状态响应；code@18 错误代号
    message@18 用户提示
19 cookie：取会话Cookie ｜ 参：config@19 录音配置；token@19 当前词
21–31 securityHeaders：写入安全响应头 ｜ 参：response@21 响应对象；production@21 生产开关
32–36 json：输出JSON及状态码 ｜ 参：response@32 响应对象；status@32 生成会话和模型状态响应
    body@32 请求体
37–48 readChunks：受限累积请求分片 ｜ 参：request@37 请求对象；max@37 上限；tooLarge@37 超限提示
    局：declared@38 声明长度；chunks@40 字节块列表；length@41 要求长度；chunk@42 数据分片
49–59 readJson：读取并校验JSON ｜ 参：request@49 请求对象；max@49 上限 ｜ 局：chunks@54 字节块列表
    text@55 输入文本
60–87 readAudio：解析并核查WAV ｜ 参：request@60 请求对象；model@60 文本模型
    局：bytesPerSecond@69 波形每秒字节；chunks@70 字节块列表；audio@71 音频负载
    dataSize@72 数据段长度；header@77 页头
88–95 assertOrigin：限定同源写操作 ｜ 参：request@88 请求对象；config@88 录音配置；write@88 写请求标志
96–98 requireSession：要求有效会话 ｜ 参：session@96 已认证会话
99–105 requireCsrf：核对防跨站令牌 ｜ 参：request@99 请求对象；session@99 已认证会话
    store@99 学习控制器 ｜ 局：supplied@101 提交的防跨站令牌
106–115 status：生成会话和模型状态响应 ｜ 参：config@106 录音配置；store@106 学习控制器
    session@106 已认证会话
116–148 staticFile：限制静态资源路径并提供入口 ｜ 参：request@116 请求对象；response@116 响应对象
    config@116 录音配置；assetsRoot@116 静态根路径 ｜ 局：path@118 资源或路由路径
    candidate@123 候选文件路径；info@124 文件信息；stream@143 音频流
  122 ↳ some · 查找至少一个违规项 ｜ 参：segment@122 路径片段
  144 ↳ on · 连接结束时销毁文件流
  145 ↳ on · 读取错误时中止响应
150–249 createStudyServer：绑定路由存储与关闭逻辑 ｜ 参：config@150 录音配置；fetcher@150 请求函数
    局：assetsRoot@151 静态根路径；indexPath@152 首页路径；index@153 位置索引；store@157 学习控制器
    controllers@158 活动请求控制器；server@159 HTTP服务
  159–234 ↳ createServer · 处理HTTP请求 ｜ 参：request@159 请求对象；response@159 响应对象
      error@214 回调异常 ｜ 局：reservation@161 预占记录；controller@162 本次上游中止控制器
      path@165 资源或路由路径；write@172 写请求标志；session@174 已认证会话；body@183 请求体
      speech@200 设备语音通道；operation@203 请求操作；input@203 输入内容；result@211 返回值
      known@216 合法任务编号
    210 ↳ on · 响应未结束就断开则取消上游
    229–231 ↳ once · 断连时中止
  240 ↳ on · 拒绝损坏的HTTP连接 ｜ 参：_error@240 可见错误；socket@240 连接套接字
  243–247 close：中止活动请求并关闭服务及库 ｜ 局：controller@244 本次上游中止控制器
    245 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@245 日期转换器；reject@245 拒绝回调
      245 ↳ close · 服务关闭后完成等待 ｜ 参：error@245 回调异常
```

</details>

<a name="src-51"></a>

<details>
<summary>server/store.mjs · 会话与额度</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/store.mjs) · 122 行 · [返回索引](#symbols)

```text
7 dayKey：生成配额日键 ｜ 参：now@7 计费或过期基准时刻
8 opaque：生成随机不透明标识
9 denied：抛出额度用尽异常
10–14 safeEqual：安全比较敏感值 ｜ 参：a@10 比较左项；b@10 比较右项 ｜ 局：x@11 横坐标；y@12 纵坐标
16–122 类型 Store
  17–33 constructor：初始化SQLite连接和表 ｜ 参：config@17 录音配置 ｜ 局：config@18 录音配置
      db@20 SQLite连接；secret@28 会话签名秘密；secret@31 会话签名秘密
  34 hash：会话摘要 ｜ 参：value@34 当前值
  35 csrf：生成防跨站令牌 ｜ 参：token@35 会话原值
  36–46 transaction：包装原子数据库变更 ｜ 参：fn@36 事务主体；error@42 错误信息
      局：value@39 当前值
  47–52 cleanup：清除过期记录 ｜ 参：now@47 计费或过期基准时刻
  53–62 authenticate：检索未过期会话 ｜ 参：cookie@53 会话Cookie；now@53 计费或过期基准时刻
      局：matches@55 匹配集合；token@57 会话原值；hash@59 会话摘要；record@60 专注记录项
    55 ↳ map · 逐项转换 ｜ 参：item@55 当前元素
    55 ↳ filter · 保留符合约束的元素 ｜ 参：item@55 当前元素
  63–67 bump：增加窗口计数 ｜ 参：window@63 限流窗口键；scope@63 计数范围；limit@63 时长上限
      局：current@64 本窗口已用次数
  68–75 loginAttempt：限制登录尝试 ｜ 参：address@68 客户端地址；now@68 计费或过期基准时刻
    69–74 ↳ transaction · 原子地修改计数或租约 ｜ 局：hour@71 小时
  76–87 issue：签发会话 ｜ 参：address@76 客户端地址；now@76 计费或过期基准时刻
    77–86 ↳ transaction · 原子地修改计数或租约 ｜ 局：hour@79 小时；token@82 会话原值
        hash@83 会话摘要
  88–90 revoke：吊销会话 ｜ 参：session@88 会话数据
  91–97 remaining：取会话与全局余量的最小值 ｜ 参：session@91 会话数据；now@91 计费或过期基准时刻
      局：day@93 UTC配额日；sessionUsed@94 会话已用量；globalUsed@95 全局已用量
  98–119 reserve：预扣配额并占用并发位 ｜ 参：session@98 会话数据；now@98 计费或过期基准时刻
    99–118 ↳ transaction · 原子地修改计数或租约 ｜ 局：total@105 累计值；own@106 当前会话用量
        id@110 记录标识；scope@114 计数范围
  120 release：释放并发位 ｜ 参：id@120 记录标识
  121 close：关闭SQLite连接
```

</details>

<a name="src-52"></a>

<details>
<summary>server/transcribe.test.mjs · 转写测试</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/server/transcribe.test.mjs) · 264 行 · [返回索引](#symbols)

```text
存：speechKey@11 独立语音凭据；chatKey@12 文本服务凭据；secret@13 口令值；invite@14 邀请码
    audioMarker@15 音频标记；transcript@16 转写编辑器；zhipu@17 智谱请求；qwen@18 通义请求
    credentials@20 认证材料
19 recognized：构造语音上游成功包 ｜ 参：text@19 输入文本
22–38 wav：构建可控PCM测试波形 ｜ 参：size@22 数据大小 ｜ 局：data@23 结构化数据
40–71 fixture：建立语音网关测试环境 ｜ 参：t@40 测试上下文；fetcher@40 请求函数；env@40 环境配置
    局：root@41 临时根目录；assets@42 静态资源目录；privateDir@43 私有目录；config@46 录音配置
    app@51 应用实例；login@56 登录结果；session@61 会话数据；headers@62 请求头
  52 ↳ after · 结束后释放测试资源
  53 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@53 日期转换器
  55 request：发送测试HTTP请求 ｜ 参：path@55 请求路径；options@55 请求选项
  67–68 submit：发送语音测试请求 ｜ 参：body@67 测试请求或响应正文；supplied@67 提交的防跨站令牌
      path@67 请求路径
  69 remaining：查询当前可用配额
73–92 用例：Zhipu handles both text operations without receiving DashScope credentials or audio
    局：config@74 录音配置；operation@75 请求操作；result@76 返回值；response@78 响应对象
  79–85 fetcher：模拟可观测上游 ｜ 参：url@79 请求地址；options@79 请求选项
  89 ↳ throws · 执行预期抛错的函数或核对异常
  90 ↳ throws · 执行预期抛错的函数或核对异常
  91 ↳ throws · 执行预期抛错的函数或核对异常
94–103 用例：Zhipu chat and legacy speech keys cannot enable DashScope uploads or spend quota
    参：t@94 测试上下文 ｜ 局：calls@95 调用次数；f@96 本次隔离服务夹具
  96 ↳ fixture · 注入上游行为
105–138 用例：both WAV duration endpoints reach only Singapore Qwen ASR, with no metadata reflection or recording retained
    参：t@105 测试上下文 ｜ 局：received@106 收到请求；f@107 本次隔离服务夹具；credential@114 单项凭据
    size@115 数据大小；bytes@116 字节数据；response@117 响应对象；url@121 请求地址
    options@121 请求选项；data@127 结构化数据；name@134 字段名；data@135 结构化数据
  107–110 ↳ fixture · 注入上游行为 ｜ 参：url@107 请求地址；options@107 请求选项
140–165 用例：session, same-origin, CSRF, one-upload consent and separate media boundaries precede dispatch
    参：t@140 测试上下文 ｜ 局：calls@141 调用次数；f@142 本次隔离服务夹具；headers@143 请求头
    request@143 发送测试HTTP请求；submit@143 待发送操作；name@146 字段名；status@146 状态值
    missing@147 缺失配置样本；patch@151 变更字段；status@151 状态值；proxy@159 代理场景
  142 ↳ fixture · 注入上游行为
167–193 用例：rejects malformed PCM fields, mismatched lengths, partial samples and oversized chunked audio before charging
    参：t@167 测试上下文 ｜ 局：calls@168 调用次数；f@169 本次隔离服务夹具；offset@170 偏移量
    invalid@171 校验失败项；body@175 测试请求或响应正文；status@177 状态值
  169 ↳ fixture · 注入上游行为
  177–187 ↳ Promise · 把回调事件转换为异步结果 ｜ 参：resolve@177 日期转换器；reject@177 拒绝回调
      局：req@178 请求流
    180–183 ↳ request · 收集响应分片 ｜ 参：response@180 响应对象
    185 ↳ setTimeout · 超时中止
  189 chunked：构造分块传输请求
195–222 用例：an in-flight transcription holds a shared lease; failures cost one request and release it
    参：t@195 测试上下文 ｜ 局：started@196 开始时刻；finish@197 结束原因；calls@198 调用次数
    f@200 本次隔离服务夹具；first@208 首次口令；busy@211 操作进行中；limited@215 已受限请求
  199 ↳ method · 捕获日志或诊断
  200–207 ↳ fixture · 注入上游行为
224–253 用例：bounded JSON and UTF-16 transcript validation never echo credentials, upstream errors or audio in diagnostics
    参：t@224 测试上下文 ｜ 局：logs@225 捕获日志；maximum@227 长度上界；replies@228 模拟响应组
    calls@241 调用次数；f@242 本次隔离服务夹具；i@244 遍历下标；response@245 响应对象
    message@247 用户提示；value@248 当前值；logged@251 已记录诊断；value@252 当前值
  226 ↳ method · 捕获日志或诊断 ｜ 参：args@226 调用参数
  229 ↳ 构造最大转写带空白情况
  230 ↳ map · 逐项转换 ｜ 参：text@230 输入文本
    230 ↳ map · 逐项转换
  231 ↳ 构造不完整或违规响应
  232 ↳ 构造不完整或违规响应
  233 ↳ 构造不完整或违规响应
  234 ↳ 模拟上游失败状态
  235 ↳ 构造不完整或违规响应
  236 ↳ 构造不完整或违规响应
  237 ↳ 构造异常响应头
  238 ↳ 构造不完整或违规响应
  239 ↳ 模拟含敏感片段的异常
  242 ↳ fixture · 注入上游行为
255–264 用例：speech dispatch applies a provider deadline even when the client stays connected
    参：t@255 测试上下文 ｜ 局：config@256 录音配置；signal@259 终止信号
  257 ↳ method · 捕获日志或诊断
  258 ↳ method · 捕获日志或诊断
  261 fetcher：模拟可观测上游 ｜ 参：_url@261 测试地址；options@261 请求选项
  262 ↳ rejects · 核对异步失败类别 ｜ 参：error@262 回调异常
```

</details>

<a name="src-53"></a>

<details>
<summary>ios/Runner/AppDelegate.swift · iOS生命周期与离线识别</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/ios/Runner/AppDelegate.swift) · 253 行 · [返回索引](#symbols)

```text
6–42 类型 AppDelegate ｜ 存：offlineSpeech@8 离线识别对象；speechChannel@9 平台通道
  10–15 application：配置应用启动 ｜ 参：application@11 应用实例；launchOptions@12 启动参数
  17–41 didInitializeImplicitFlutterEngine：注册插件与原生语音通道
      参：engineBridge@17 Flutter引擎桥 ｜ 局：channel@19 消息通道；speech@21 离线识别器引用
    22 ↳ onTranscript · 用通道推送部分转写 ｜ 参：text@22 输入文本
    23 ↳ onListening · 通知Flutter开始监听 ｜ 参：limit@23 原生最长录音秒数
    24 ↳ onProcessing · 通知Flutter正在收尾
    27–40 ↳ setMethodCallHandler · 按通道方法名派发 ｜ 参：call@27 通道调用；result@27 方法通道回复
        局：speech@28 离线识别器引用；url@36 请求地址
45–252 类型 OfflineSpeech ｜ 存：recordingLimit@47 录音上限；finalizationLimit@48 最终结果等待期
    engine@50 音频引擎或引擎异常；request@51 实时识别请求；task@52 识别任务；reply@53 单次回复
    recognizer@54 识别器；tapped@55 已装采集钩子；timeout@56 可取消超时任务；observers@57 通知监听者
    sessionID@58 会话代号；recordingEnd@59 结束原因；audioActive@60 音频会话活跃
    lastTranscript@61 当前最佳文本；onTranscript@62 转写成功回调；onListening@63 开始监听通知
    onProcessing@64 处理中通知
  46 类型 End ｜ 值：stopped@46 手动结束；limit@46 录音到时或上限秒数；interrupted@46 被中断
      engine@46 音频引擎或引擎异常
  66–91 init：初始化识别及系统通知 ｜ 参：onTranscript@67 转写成功回调；onListening@68 开始监听通知
      onProcessing@69 处理中通知 ｜ 局：center@74 通知中心
    76–78 ↳ addObserver · 系统中断或路由变化时收尾 ｜ 参：_@76 忽略的回传值
    79–83 ↳ addObserver · 系统中断或路由变化时收尾 ｜ 参：note@79 系统通知 ｜ 局：raw@80 未解析值
    84–89 ↳ addObserver · 系统中断或路由变化时收尾 ｜ 参：note@84 系统通知
        局：self@85 弱引用转强引用；raw@86 未解析值
  93 deinit：移除通知监听
    93 ↳ forEach · 逐个注销通知
  94–110 recognize：接收单次调用并申请麦克风权限 ｜ 参：result@94 方法通道回复
      局：id@97 本轮识别标识
    100–109 ↳ requestRecordPermission · 处理录音授权结果 ｜ 参：granted@100 允许访问
      101–108 ↳ async · 在主队列继续当前轮次 ｜ 局：self@102 弱引用转强引用
  111–122 start：检查当前会话并申请语音识别权限 ｜ 参：id@111 本轮识别标识
    112–121 ↳ requestAuthorization · 处理语音识别授权 ｜ 参：status@112 识别授权状态
      113–120 ↳ async · 在主队列继续当前轮次 ｜ 局：self@114 弱引用转强引用
  124–156 startRecording：启动采音引擎 ｜ 参：id@124 本轮识别标识 ｜ 局：locales@126 候选区域
      recognizer@127 识别器；engine@135 音频引擎或引擎异常；session@137 系统音频会话
      request@141 实时识别请求；input@143 音频输入节点；format@144 音频格式
    127 ↳ filter · 保留符合约束的元素
    128 ↳ compactMap · 去掉不可构造的识别器
    129 ↳ where · 选择支持本机且可用的英文识别器
    148 ↳ installTap · 将麦克风缓冲送入请求 ｜ 参：buffer@148 音频缓存；_@148 忽略的回传值
    154 ↳ deadline · 到时结束采音
  158–186 startRecognition：监听语音识别结果 ｜ 参：request@158 实时识别请求；recognizer@158 识别器
      id@158 本轮识别标识
    162–185 ↳ recognitionTask · 接收转写或错误 ｜ 参：response@162 响应对象；error@162 回调异常
      163–184 ↳ async · 在主队列继续当前轮次 ｜ 局：self@164 弱引用转强引用；response@165 响应对象
          text@166 输入文本；error@176 回调异常；message@177 用户提示
  188–196 deadline：安排会话限定的超时 ｜ 参：id@188 本轮识别标识；seconds@188 秒数
      perform@188 延时执行动作 ｜ 局：work@190 延迟任务
    190–193 ↳ DispatchWorkItem · 比对会话后执行超时动作 ｜ 局：self@191 弱引用转强引用
  198 stop：结束采音保留识别结果
  199 cancel：中止并丢弃当前识别
  201–210 endRecording：结束采音并等待结果 ｜ 参：end@201 结束位置 ｜ 局：id@202 本轮识别标识
      request@204 实时识别请求
    209 ↳ deadline · 收尾超时后交付不完整转写
  212–223 stopMicrophone：关闭麦克风和音频会话
  225–233 deliver：交付完整或部分转写 ｜ 参：text@225 输入文本；final@225 已最终化
      message@225 用户提示 ｜ 局：value@226 当前值；message@231 用户提示
  235–247 finish：清理会话并回复一次 ｜ 参：value@235 当前值 ｜ 局：result@236 方法通道回复
  249–251 fail：向Flutter交付平台异常 ｜ 参：message@249 用户提示；code@249 错误代号
```

</details>

<a name="src-54"></a>

<details>
<summary>ios/Runner/SceneDelegate.swift · iOS场景代理</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/ios/Runner/SceneDelegate.swift) · 6 行 · [返回索引](#symbols)

```text
4–6 类型 SceneDelegate
```

</details>

<a name="src-55"></a>

<details>
<summary>ios/RunnerTests/RunnerTests.swift · 原生测试外壳</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/ios/RunnerTests/RunnerTests.swift) · 12 行 · [返回索引](#symbols)

```text
5–12 类型 RunnerTests
  7–10 testExample：模板测试，未包含断言
```

</details>

<a name="src-56"></a>

<details>
<summary>research/voice/AppleProbe.swift · 新版识别探针</summary>

仅工作区研究，不在分支内 · 81 行 · [返回索引](#symbols)

```text
存：locale@5 语言区域
7–11 类型 ProbeError ｜ 存：message@8 用户提示；errorDescription@9 可读异常
  10 init：保存探针错误信息 ｜ 参：message@10 用户提示
13–81 类型 AppleProbe
  16–44 main：分发命令行探测模式 ｜ 局：args@18 调用参数；module@21 转写模块；status@22 资源状态
      install@25 安装请求；after@28 安装后资源状态；error@40 错误信息
  46–48 log：输出诊断信息 ｜ 参：message@46 用户提示
  50–56 transcriber：创建转写器 ｜ 局：supported@52 兼容的语言区域
  58–72 analyzer：运行语音分析器 ｜ 参：url@58 请求地址 ｜ 局：module@59 转写模块；status@60 资源状态
      analyzer@62 分析器；file@63 图片文件；text@64 输入文本
  74–80 finalText：汇总最终分段 ｜ 参：module@74 转写模块 ｜ 局：segments@75 分段结果
      result@76 返回值
```

</details>

<a name="src-57"></a>

<details>
<summary>research/voice/VoiceFileTranscriber.swift · 文件转写</summary>

仅工作区研究，不在分支内 · 77 行 · [返回索引](#symbols)

```text
6–77 类型 VoiceFileTranscriber
  8–10 类型 Unavailable ｜ 值：hardware@9 硬件限制；locale@9 语言区域；assets@9 语言资源不足
  12–20 prepare：预备所需语言资源 ｜ 参：locale@12 语言区域；installAssets@12 资源安装开关
      局：supported@14 可验证日期；transcriber@17 转写器
  22–50 transcribe：读取文件并并行汇总终稿 ｜ 参：url@23 请求地址；locale@23 语言区域
      installAssets@23 资源安装开关 ｜ 局：supported@26 可验证日期；transcriber@29 转写器
      file@31 图片文件；analyzer@32 分析器
    33–47 ↳ withTaskCancellationHandler · 处理文件同时收集转写 ｜ 局：transcript@34 转写编辑器
        end@36 音频分析结束位置
    47–49 ↳ onCancel · 分析取消时终止任务
      48 ↳ Task · 异步终止分析
  52–64 ensureAssets：确认或安装资源 ｜ 参：transcriber@52 转写器；installAssets@52 资源安装开关
      局：request@56 请求对象
  66–76 finalizedText：合并最终文本 ｜ 参：transcriber@66 转写器 ｜ 局：text@67 输入文本
      segment@68 路径片段；piece@69 文本片段
```

</details>

<a name="src-58"></a>

<details>
<summary>android/app/src/main/kotlin/si/studyorbit/studyorbit/MainActivity.kt · Android原生桥</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/android/app/src/main/kotlin/si/studyorbit/studyorbit/MainActivity.kt) · 108 行 · [返回索引](#symbols)

```text
19–108 类型 MainActivity ｜ 存：recognizer@20 识别器；pending@21 待回复的Flutter调用
    speechChannel@22 平台通道；lastTranscript@23 最近转写；handler@24 主线程调度器
    timeout@25 超时收尾任务
  25 ↳ Runnable · 识别超时回复
  27–59 configureFlutterEngine：注册Android语音方法通道 ｜ 参：flutterEngine@27 Flutter引擎
      局：channel@29 语音方法通道
    31–58 ↳ setMethodCallHandler · 按通道方法名派发 ｜ 参：call@31 平台调用；result@31 通道回执
  60–72 startOffline：创建本机识别器 ｜ 参：_@71 忽略的异常 ｜ 局：intent@65 识别参数容器
    65–69 ↳ apply · 设置英语及中间识别
  73–79 onRequestPermissionsResult：处理麦克风权限结果 ｜ 参：requestCode@73 权限请求码
      permissions@73 权限列表；grantResults@73 授权结果数组
  80–87 finish：取走待回执并销毁识别器 ｜ 参：text@80 输入文本；error@80 错误码或说明
      errorCode@80 识别错误码 ｜ 局：reply@81 单次回复
  88 onResults：返回首个有效候选 ｜ 参：results@88 最终识别集合
  89–92 onError：分类识别失败并保留已有文本 ｜ 参：error@89 错误码或说明
  93 onReadyForSpeech：通知Flutter已开始监听 ｜ 参：params@93 识别参数
  94 onBeginningOfSpeech：接收语音开始事件；当前空实现
  95 onRmsChanged：接收响度事件；当前空实现 ｜ 参：rmsdB@95 音量分贝
  96 onBufferReceived：接收缓冲事件；当前空实现 ｜ 参：buffer@96 音频缓存
  97 onEndOfSpeech：接收讲话结束事件；当前空实现
  98–104 onPartialResults：推送中间转写 ｜ 参：partialResults@98 临时结果 ｜ 局：text@99 输入文本
  105 onEvent：接收扩展事件；当前空实现 ｜ 参：eventType@105 事件类型；params@105 识别参数
  106 onStop：退后台结束识别
  107 onDestroy：销毁时释放识别器
```

</details>

<a name="src-59"></a>

<details>
<summary>android/app/build.gradle.kts · 应用构建</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/android/app/build.gradle.kts) · 53 行 · [返回索引](#symbols)

```text
1–5 ↳ plugins · 声明构建插件
7–39 ↳ android · 配置Android应用
  12–15 ↳ compileOptions · 设置Java级别
  17–30 ↳ defaultConfig · 设置应用ID和SDK范围
  32–38 ↳ buildTypes · 配置构建变体
    33–37 ↳ release · 选择发布签名
41–45 ↳ kotlin · 设置Kotlin构建
  42–44 ↳ compilerOptions · 设置JVM目标
47–49 ↳ flutter · 定位Flutter源码
51–53 ↳ dependencies · 引用中文识别库
```

</details>

<a name="src-60"></a>

<details>
<summary>android/build.gradle.kts · 工程构建</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/android/build.gradle.kts) · 24 行 · [返回索引](#symbols)

```text
存：newBuildDir@8 新构建目录
1–6 ↳ allprojects · 统一各工程配置
  2–5 ↳ repositories · 配置依赖源
14–17 ↳ subprojects · 设置子工程输出或求值顺序 ｜ 局：newSubprojectBuildDir@15 子项目构建目录
18–20 ↳ subprojects · 设置子工程输出或求值顺序
22–24 ↳ register · 声明清理任务
```

</details>

<a name="src-61"></a>

<details>
<summary>android/settings.gradle.kts · 插件发现</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/android/settings.gradle.kts) · 26 行 · [返回索引](#symbols)

```text
1–18 ↳ pluginManagement · 定位插件与Flutter工具链 ｜ 局：flutterSdkPath@2 Flutter路径
  3–9 ↳ run · 读取本地Flutter路径 ｜ 局：properties@4 本地属性表；flutterSdkPath@6 Flutter路径
    5 ↳ use · 安全读取属性流
    7 ↳ require · 生成缺失路径错误
  13–17 ↳ repositories · 配置依赖源
20–24 ↳ plugins · 声明构建插件
```

</details>

<a name="src-62"></a>

<details>
<summary>research/voice/LegacyProbe.m · 旧版识别探针</summary>

仅工作区研究，不在分支内 · 116 行 · [返回索引](#symbols)

```text
6–9 academicVocabulary：定义学科提示词
11–75 stream：分段送入音频并等待最后结果 ｜ 参：recognizer@11 识别器；url@11 请求地址
    punctuation@11 标点配置；context@11 是否注入学科词表 ｜ 局：fileError@12 音频文件错误
    file@13 图片文件；request@18 请求对象；last@26 最近识别结果；failure@27 探测失败
    final@28 是否终稿；task@29 识别任务；chunks@41 保持存活的音频帧组；buffer@43 音频缓存
    deadline@57 结束期限
  30–35 ↳ resultHandler · 接收转写结果和错误 ｜ 参：result@30 返回值；error@30 回调异常
      局：text@31 输入文本
77–116 main：解析参数并选择语音探测模式 ｜ 参：argc@77 参数数；argv@77 命令行数组
    局：recognizer@83 识别器；url@90 请求地址；request@95 请求对象；task@99 识别任务
  100–110 ↳ resultHandler · 接收转写结果和错误 ｜ 参：result@100 返回值；error@100 回调异常
```

</details>

<a name="src-63"></a>

<details>
<summary>research/voice/bench.py · 实验评分与分组</summary>

仅工作区研究，不在分支内 · 217 行 · [返回索引](#symbols)

```text
存：CASES@15 评测用例；SPLITS@16 数据划分；WHISPER_ENGINES@17 Whisper模式集
    APPLE_ENGINES@18 Apple模式集；SMALL@19 小数词；TENS@20 十位词；ONES@21 个位词；NUMBER@22 数字模式
    MINUTE@23 分钟模式；SPOKEN_TIME@24 口语时刻模式
27–37 number：英文数词转数值 ｜ 参：text@27 输入文本 ｜ 局：parts@32 数词片段
40–61 normalized_fields：归一时间和数字字段 ｜ 参：text@40 输入文本 ｜ 局：text@41 输入文本
    text@42 输入文本；text@43 输入文本；text@45 输入文本；text@47 输入文本；text@55 输入文本
    tens@56 十位值；base@56 十位基数；text@57 输入文本；text@59 输入文本；text@60 输入文本
  46 ↳ 统一数字时钟写法 ｜ 参：m@46 匹配项
  49–53 clock：规整口述时刻 ｜ 参：match@49 正则命中 ｜ 局：hour@50 小时；minute@50 分钟值
  58 ↳ 做数词或时刻替换 ｜ 参：m@58 匹配项
  59 ↳ 做数词或时刻替换 ｜ 参：m@59 匹配项
64–66 words：分词供计分 ｜ 参：text@64 输入文本
69–76 edits：计算词级编辑距离 ｜ 参：reference@69 参考文本；hypothesis@69 转写假设
    局：row@70 编辑距离行；i@71 遍历下标；left@71 参考序列词；next_row@72 新距离行；j@73 右侧词下标
    right@73 识别序列词；row@75 编辑距离行
79–84 score：按证据词组评估字段 ｜ 参：case@79 样本；transcript@79 转写编辑器
    局：normalized@80 标准化结果；field@84 表单字段
  81–83 found：检查要求字段 ｜ 参：evidence@81 字段短语证据 ｜ 局：alternatives@82 可接受表述
      phrase@83 目标短语
87–117 generate：按划分生成合成语音样本 ｜ 参：work@87 实验工作目录；splits@87 样本分组
    局：case@89 样本；noise@94 噪声条件；amplitude@96 信号幅度；noise@97 噪声条件；wav@98 WAV字节
    ffmpeg@99 音频工具；source@101 输入来源；aiff@104 临时音频；source@107 输入来源；file@116 图片文件
120–186 run：运行引擎并汇总每组误差 ｜ 参：args@120 调用参数 ｜ 局：report@121 报告；case@122 样本
    case_id@123 样本编号；wav@126 WAV字节；file@127 图片文件；duration@128 音频秒数
    whisper@129 识别引擎；prefix@131 前缀；out@132 输出位置；command@134 运行指令
    command@139 运行指令；start@140 起始位置；transcript@141 转写编辑器；error@141 错误信息
    quality@141 转写完整性；result@143 返回值；elapsed@144 耗时；error@146 错误信息
    transcript@149 转写编辑器；error@151 错误信息；transcript@153 转写编辑器；quality@154 转写完整性
    elapsed@156 耗时；error@157 错误信息；silence@158 静音参数；expected@159 期望值
    split_reports@171 各组报告；split@172 当前划分；rows@173 数据行；row@173 编辑距离行
    successes@174 成功数；row@174 编辑距离行；words_scored@175 计分词数；row@175 编辑距离行
    error_count@176 错误数量；row@176 编辑距离行；row@179 编辑距离行；row@180 编辑距离行
    row@183 编辑距离行
189–213 main：解析参数并调度评测 ｜ 局：parser@190 参数解析器；commands@191 子命令
    generator@192 生成命令；runner@195 运行命令；args@203 调用参数
```

</details>

<a name="src-64"></a>

<details>
<summary>ios/Podfile · iOS依赖装配</summary>

[固定版本源文件](https://github.com/kaylahanying/studyorbit/blob/d23009ffabc47cecaa3ef6fb4fed1d17c8c6797e/ios/Podfile) · 30 行 · [返回索引](#symbols)

```text
4–11 flutter_root：从生成配置中读取Flutter根路径
    局：generated_xcode_build_settings_path@5 Xcode生成配置路径
  6–9 ↳ foreach · 逐行定位SDK ｜ 参：line@6 当前行 ｜ 局：matches@7 SDK路径匹配结果
14–21 ↳ 安装Flutter和OCR依赖
  18–20 ↳ 测试继承搜索路径
22–30 ↳ post_install · 安装后统一构建设置 ｜ 参：installer@22 Pods安装器
  23–29 ↳ each · 遍历Pods目标或配置 ｜ 参：target@23 Pods目标
    25–28 ↳ each · 遍历Pods目标或配置 ｜ 参：config@25 目标构建配置
```

</details>

