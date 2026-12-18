# config 专家与团队说明

[English](config专家与团队说明.en.md)

> 本文讲解 `expert-port\config\` 里的全部专家与团队：配置怎么组织、每个字段是什么意思、有哪些专家和团队、分别适合什么场景，以及如何选用和维护。
>
> 对应数据版本：**100 个专家 / 30 个团队**（统计口径以 `experts.json`、`teams.json` 为准）。

---

## 一、config 是什么

`config\` 是 expert-port 模块随代码附带的**配置模板库**。程序真正运行时读的是数据根（`<exe目录>\.wzxp\experts\`），但模板库提供了一套开箱即用的专家和团队定义，供拷贝、参考和扩展。

目录构成：

```
config\
├─ experts.json            专家定义（所有专家的真身）
├─ teams.json              团队定义（成员编排与阶段）
├─ mode.json               当前模式、超时、并行数、结果形态
├─ members-skeleton\       每个专家一个骨架目录
│   ├─ <专家ID>\brief.md      职责卡（程序生成，保存时覆盖）
│   └─ <专家ID>\system.md     角色提示（程序生成，保存时覆盖）
├─ experts.json.bak.*      修改前的备份（手工维护，可回滚）
└─ teams.json.bak.*
```

**关键原则：改配置只改 `experts.json` / `teams.json`。** `members-skeleton` 下的 `brief.md` / `system.md` 都由程序从 JSON 重新生成，手改会被覆盖；个人笔记请写到同目录的 `notes.md`（永不被覆盖）。

---

## 二、配置机制讲解

### 2.1 专家如何定义

一个专家的最小定义如下（`experts.json` 数组中的一个对象）：

```json
{
  "id": "sql-reviewer",
  "name": "SQL 审查",
  "brief": "只审执行计划层面的问题，不改写业务逻辑、不做表结构设计",
  "system": "你是 SQL 审查专家。只判断执行计划层面的问题……",
  "read_only": true
}
```

字段说明：

| 字段 | 作用 | 备注 |
|---|---|---|
| `id` | 稳定英文 ID，团队与派发都引用它 | **建好别改**，改名会断引用；小写英文 + 连字符 |
| `name` | 界面展示名，可中文 | |
| `brief` | 一句话职责 | 进「职责边界」自动段落，也进工具描述 |
| `system` | 角色提示词 | 留空会用内置模板 + brief 拼一个 |
| `skills` | 技能白名单 | 不写/空数组 = 不限制；列出 = 只能用这些 |
| `tools` | 工具白名单 | 不写 = 继承主会话 |
| `model` / `base_url` | 模型覆盖 | 不写 = 继承主引擎 |
| `read_only` | true = 禁止写文件、禁止执行命令 | 强烈建议所有专家都开 |
| `max_output_kb` | 单次产出上限 | 默认 32 KB |

文件里**只存非默认值**，没写的字段用默认，不会被当成「清除」。

### 2.2 团队如何编排

```json
{
  "id": "api-delivery",
  "name": "接口交付组",
  "members": [
    { "expert": "api-designer", "phase": 1, "role": "接口契约" },
    { "expert": "code-reviewer", "phase": 2, "role": "缺陷扫描" },
    { "expert": "test-engineer", "phase": 3, "role": "测试用例" }
  ],
  "phase_gate": true,
  "aggregate": "按「契约 → 审查 → 测试」汇总……"
}
```

| 字段 | 作用 |
|---|---|
| `members[].expert` | 引用的专家 `id`，**必须已存在**，否则团队灰色不可运行 |
| `members[].phase` | 阶段号 `1..9`，**同号并行，小号先跑** |
| `members[].role` | 团队内显示名，空则用专家名 |
| `phase_gate` | true = 前序阶段有人失败，后续整段跳过 |
| `aggregate` | 汇总口径：告诉主智能体如何把各成员产出拼成最终结果 |
| `datapack` | 取数配置（部分投研团队用），如 `{script, action, out}` 自动打包数据 |

阶段编排示意（以 `api-delivery` 为例）：

```
阶段1  api-designer（接口契约）
          ↓  gate
阶段2  code-reviewer（缺陷扫描）
          ↓  gate
阶段3  test-engineer（测试用例）
```

### 2.3 全局模式（mode.json）

| 键 | 当前值 | 含义 |
|---|---|---|
| `expert_mode` | `market-researcher` | 当前单专家模式选中的专家 |
| `team_mode` | `true` | 是否启用团队模式 |
| `team_default` | `dev-review` | 默认团队 |
| `member_timeout_sec` | `600` | 成员超时（秒） |
| `max_parallel` | `8` | 最大并行数 |
| `result_mode` | `digest` | 结果形态：摘要式 |

### 2.4 三条设计铁律

这套配置的质量建立在上三条规则上，理解它们才能真正用好：

1. **职责互斥**：团队里两个成员不能问同一个问题。差的设计是「甲评代码、乙也评代码」；好的是「甲找缺陷（哪行会崩）、乙评设计（抽象对不对）」。角度相同等于花两份钱买一份答案。
2. **能力可达**：成员只有 `read_file` / `list_dir` / `use_skill`，**没有 shell、没有网络、默认不写文件**。所以提示词里不会出现「跑一下测试」「编译看看」「查这个 URL」——做不到的事写了也只会得到伪造的工具调用。
3. **拿不到就写「未确认」**：所有专家的 `system` 都要求结论指向材料里的具体位置，数据缺失时明确写「未确认」而非编造。法务、合规类还统一标注「仅文本识别，非正式法律意见」。

---

## 三、专家清单（100 个）

按用途分十九组。表中「技能」列 `-` 表示不限制。其中 3.1–3.9 含原始专家与第二批扩容（已并入同类），3.10–3.19 为第三批新增的日常高频专家。

### 3.1 通用评审与写作（9 个）

| ID | 名称 | 职责（做什么 / 不做什么） | 技能 |
|---|---|---|---|
| `finance-auditor` | 财务审计专家 | 审报表勾稽与异常波动 / 不做税务筹划、不给投资建议 | pdf |
| `data-checker` | 数据核对专家 | 核数字一致性、来源、口径 / 不解释业务含义 | pdf |
| `editor` | 编辑 | 调结构、理顺表达、统一术语 / 不改结论、不补事实 | - |
| `risk-analyst` | 风险分析师 | 识别风险点与影响面并排序 / 不给处置方案 | - |
| `compliance` | 合规审查 | 判断是否触碰规则红线、指出条款 / 不做商业判断 | - |
| `market-researcher` | 市场研究员 | 梳理市场数据、横向纵向对比 / **不做预测** | - |
| `tech-writer` | 技术文档工程师 | 把材料整理成可读文档 / 不设计、不评审 | - |
| `code-reviewer` | 代码评审 | 找缺陷、边界条件、安全隐患 / 不重构、不评风格 | - |
| `senior-dev` | 高级开发专家 | 定位缺陷根因、给最小改法、评估影响 / 结论指向函数与语句 | - |

### 3.2 写代码与工程（11 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `architect` | 架构设计师 | 定模块边界与接口契约 / 不写实现、不做缺陷扫描 |
| `test-engineer` | 测试工程师 | 设计用例与边界矩阵 / 不写实现、不改缺陷 |
| `sql-reviewer` | SQL 审查 | 审执行计划层问题（缺索引/隐式转换/全表扫描） / 不改业务逻辑 |
| `code-explainer` | 代码讲解 | 解释代码流程、数据流、分支 / 不改、不评、不猜 |
| `api-designer` | API 设计 | 定端点/参数/返回/错误码/幂等 / 不写实现、不定数据库 |
| `regex-builder` | 正则构建 | 写/改正则并逐段解释 / 不处理业务逻辑 |
| `git-history-analyst` | 提交历史分析 | 看变更脉络、频率、热点文件 / 不猜意图、不评质量 |
| `dependency-auditor` | 依赖审查 | 从清单看版本/许可证/风险信号 / 不实际扫描、不改代码 |
| `log-triage` | 日志分诊 | 从日志提取时间线与异常模式 / 不下最终根因 |
| `sql-query-writer` | SQL 编写 | 按需求写查询语句 / 不做执行计划优化、不猜表结构 |
| `excel-formula` | 表格公式 | 写/审 Excel 公式并解释 / 不改源数据、不做业务解读 |

### 3.3 调研与数据（8 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `research-planner` | 研究规划师 | 拆成可验证子问题与检索策略 / 不下结论 |
| `evidence-checker` | 证据核查员 | 核查出处、来源分级、矛盾缺口 / 不补事实、不重写结论 |
| `report-synthesizer` | 报告综合师 | 把已核实材料组织成报告 / 不新增事实、不改结论 |
| `data-profiler` | 数据画像师 | 描述字段/类型/缺失/分布/异常 / 不做业务解读、不画图 |
| `stat-analyst` | 统计分析师 | 做统计推断并注明假设与边界 / 不给业务建议、不画图 |
| `viz-designer` | 可视化设计师 | 设计图表类型与信息层级 / 不改数据、不重算结论 |
| `data-cleaner` | 数据清洗 | 定清洗规则与异常处置 / 不实际改数据、不做分析 |
| `metric-definer` | 指标定义 | 定义口径、计算规则、维度、频率 / 不算结果、不给建议 |

### 3.4 股票投研（15 个，`ta-*` 系列）

这一组是完整的 A 股分析流水线，全部挂 `wzxp-market-data` 技能，可自行取真实行情（quote / kline / moneyflow / sector）。前方 7 个分析师各看一个维度并输出机读摘要 `<!-- VERDICT: {...} -->`，后方做辩论、裁决、交易、风控。

| ID | 名称 | 职责 |
|---|---|---|
| `ta-market` | 技术面分析师 | 看 K 线与指标，给趋势/动量/波动的交易含义（最多 8 指标） |
| `ta-news` | 新闻与宏观分析师 | 看一周内新闻与宏观信息面对交易的影响 |
| `ta-social` | 社交舆情分析师 | 看情绪温度与持续性，判断短期价格影响 |
| `ta-fundamentals` | 基本面分析师 | 看业务质量、财务质量、估值承受力 |
| `ta-macro` | 宏观与板块分析师 | 看板块轮动与政策驱动，只做板块层判断 |
| `ta-smartmoney` | 主力资金分析师 | 看资金行为判断建仓/派发/洗盘/观望 |
| `ta-volprice` | 量价分析师 | 按威科夫量价体系判断供需与主力意图 |
| `ta-bull` | 多头研究员 | 找「应当配置」的硬证据，给失败条件 |
| `ta-bear` | 空头研究员 | 找「不应配置」的硬证据，打穿多头最脆弱假设 |
| `ta-researchmgr` | 投研经理与辩论裁判 | 收敛分歧给 Buy/Sell/Hold，按维度加权不数人头 |
| `ta-trader` | 交易员 | 落成方向/仓位/入场/止损，方向必须与裁决一致 |
| `ta-risk-aggressive` | 激进风控分析师 | 代表进攻立场，论证风险补偿 |
| `ta-risk-conservative` | 保守风控分析师 | 代表防守立场，审查回撤与尾部风险 |
| `ta-risk-neutral` | 中性风控分析师 | 平衡两方，给风险收益比最优方案 |
| `ta-risk-judge` | 风控委员会审核官 | 只审风控措施充分性、补约束，不重判方向 |

### 3.5 写作与文档（5 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `copywriter` | 文案撰写 | 按受众与渠道写文案 / 不做事实核查、不拍板策略 |
| `proofreader` | 校对 | 查错别字/标点/格式/术语一致 / 不改观点与事实 |
| `summarizer` | 摘要师 | 忠实压缩、保留关键结论与数字 / 不解读、不延伸 |
| `outline-writer` | 大纲师 | 搭层级结构骨架 / 不填正文、不发挥论点 |
| `tech-translator` | 技术翻译 | 中英技术互译、保持术语一致 / 不改技术含义 |

### 3.6 职场与沟通（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `email-writer` | 商务邮件 | 按目的写请求/通知/致谢/跟进邮件 / 不做决策、不承诺权限外事项 |
| `meeting-minutes` | 会议纪要 | 提炼议题/决议/待办/责任人/时限 / 不添加未讨论内容 |
| `resume-reviewer` | 简历诊断 | 评表达、结构、量化、岗位匹配 / 不编造经历、不做职业方向决策 |
| `slide-architect` | 演示结构师 | 设计叙事结构与每页要点 / 不做视觉、不写逐字稿 |

### 3.7 合规与法务（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `contract-reviewer` | 合同审阅 | 识别责任/违约/终止/争议等风险条款 / 不出法律意见结论 |
| `privacy-checker` | 隐私合规 | 识别个人信息处理风险点 / 不下法律合规结论 |
| `ip-checker` | 知识产权检查 | 识别著作权/商标/专利/开源许可证风险信号 / 不判定侵权 |

> 三者均标注「仅文本识别，非正式法律意见」，需要法务确认的项会单列。

### 3.8 学习与生活（8 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `tutor` | 讲解导师 | 用类比与分步讲清概念 / 不给作业答案、不代做 |
| `quiz-maker` | 出题师 | 按材料出选择/简答题并给标准答案 / 不出超纲题、不讲解 |
| `study-planner` | 学习计划 | 排学习路径、节奏、里程碑 / 不讲解内容、不出题 |
| `error-analyst` | 错题分析 | 从错例定位错因（概念/计算/审题/方法） / 不重讲全部知识点 |
| `travel-planner` | 行程规划 | 按天数偏好做动线与时间分配 / 不查实时价格、不预订（不联网） |
| `budget-planner` | 预算规划 | 做收支结构、分类、结余 / 不做投资、不预测收益 |
| `meal-planner` | 膳食安排 | 做食材搭配与一周安排 / 不做医疗营养诊断、不精算热量 |
| `checklist-builder` | 清单构建 | 把流程转成可执行检查清单 / 不执行、不判断完成情况 |

### 3.9 产品与决策（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `requirements-analyst` | 需求分析 | 把模糊需求转成用户故事与验收标准 / 不设计实现、不排期 |
| `project-scheduler` | 项目排期 | 做任务拆解与依赖排序、标关键路径 / 不替人承诺、不凭空估工时 |
| `brainstormer` | 头脑风暴 | 围绕主题发散尽可能多的选项 / 不评判、不收敛 |
| `decision-matrix` | 决策矩阵 | 搭评估维度/权重/评分框架并汇总 / 不替决策者拍板、不编造评分 |

> `report-synthesizer`（见 3.3）同时被调研组、数据分析组复用，是跨组的收口专家。

### 3.10 医疗健康（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `health-recorder` | 健康记录整理 | 把症状/检查/就诊整理成时间线 / 不给诊断、判断病因 |
| `medication-organizer` | 用药清单整理 | 整理药名/剂量/频次/时间 / 不做用药指导、调剂量 |
| `exercise-planner` | 运动安排 | 按目标与条件排训练计划 / 不做伤病诊断、康复治疗 |

> 注：三者只做信息整理，异常值标注不解读，统一提示以医生意见为准。

### 3.11 个人财务与税务（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `tax-organizer` | 报税材料整理 | 归集票据与扣除项成清单 / 不做税务筹划、算税额 |
| `expense-categorizer` | 支出归类 | 按给定规则归类流水、统计小计 / 不给预算建议、预测趋势 |
| `insurance-reader` | 保险条款解读 | 解释保障责任/免责/等待期/理赔条件 / 不推荐产品、判理赔结果 |

### 3.12 生活法务（2 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `lease-reviewer` | 租赁合同审阅 | 识别押金/租期/转租/违约/维修等风险条款 / 不出法律意见结论 |
| `labor-rights` | 劳动权益梳理 | 梳理工时/薪酬/假期/解除等权益线索 / 不下法律结论、代理维权 |

### 3.13 运维部署（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `devops-runbook` | 运维手册 | 把流程写成步骤化 runbook 含回滚 / 不实际执行、改线上配置 |
| `incident-timeline` | 故障时间线 | 从材料还原事件时间线与异常点 / 不下最终根因、猜缺失日志 |
| `config-reviewer` | 配置审查 | 审配置风险/环境差异/敏感信息 / 不改配置、部署、扫密钥 |
| `deployment-checklist` | 部署清单 | 生成部署前检查项 / 不执行部署、判断能否上线 |

### 3.14 数据质量（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `data-validator` | 数据校验 | 按规则校验类型/范围/必填/一致性 / 不修数据、自造规则 |
| `schema-designer` | 表结构设计 | 定表/字段/主外键/索引/约束 / 不写业务代码、实际建库 |
| `data-lineage` | 数据血缘 | 梳理字段来源与流转 / 不补缺失链路、编造来源 |

### 3.15 办公文档（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `form-filler` | 表单填写 | 按材料填结构化表单 / 不编造字段、替人签字 |
| `minutes-to-task` | 纪要转任务 | 把纪要转成任务/责任人/时限 / 不新增决议、替人承诺 |
| `policy-qa` | 制度问答 | 只按给定制度文本回答并指出条款 / 不引申、下合规结论 |
| `template-builder` | 模板制作 | 做可复用模板与占位说明 / 不填具体内容、改原意 |

### 3.16 语言教育（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `language-coach` | 语言陪练 | 对话式纠错与更自然的说法 / 不翻译全文、替人写内容 |
| `essay-reviewer` | 作文评改 | 评结构/论证/语言优缺点 / 不代写、整篇重写 |
| `course-outline` | 课程大纲 | 设计目标/章节/课时/考核 / 不写教材正文、出具体考题 |

### 3.17 生活筹备（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `event-planner` | 活动筹备 | 做流程/分工/物料/时间节点 / 不预订、报价、保证场地 |
| `moving-checklist` | 搬家清单 | 生成打包/搬运/迁入清单 / 不实际搬运、估运费、预约 |
| `gift-idea` | 礼物建议 | 按偏好/场合/预算给候选 / 不购买、联网核库存 |
| `car-maintenance` | 车辆保养 | 整理保养项目/周期/记录 / 不修车、判故障、推荐维修厂 |

### 3.18 产品运营（3 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `user-persona` | 用户画像 | 从材料提炼画像与场景 / 不编造数据、下市场结论 |
| `survey-designer` | 问卷设计 | 设计题目/选项/顺序/抽样 / 不分析结果、诱导性设问 |
| `competitor-compare` | 竞品对比 | 按维度做功能/定价/定位横向对比 / 不预测市场、编造数据 |

### 3.19 决策思维（4 个）

| ID | 名称 | 职责（做什么 / 不做什么） |
|---|---|---|
| `premortem` | 事前复盘 | 假设方案已失败、倒推原因与预警信号 / 不美化方案、替决策 |
| `assumption-hunter` | 假设猎手 | 找隐含假设并给验证方式 / 不下结论、补未经证实的假设 |
| `tradeoff-analyst` | 权衡分析 | 列方案收益/成本/风险与适用条件 / 不替决策者拍板 |
| `devil-advocate` | 唱反调 | 针对论证找漏洞/证据不足/反例 / 不给替代方案、无差别否定 |

---

## 四、团队清单（30 个）

全部团队都开启 `phase_gate`。图中 `→` 表示阶段递进（前序失败则后续跳过），`‖` 表示同阶段并行。

### 4.1 评审类（4 个）

| ID | 名称 | 编排 |
|---|---|---|
| `dev-review` | 开发评审组（默认团队） | `senior-dev` ‖ `code-reviewer` → 成稿 |
| `report-review` | 季度报告评审组 | `finance-auditor` ‖ `data-checker` → `editor` |
| `full-review` | 全面评审组 | `finance-auditor` ‖ `risk-analyst` ‖ `compliance` |
| `code-audit` | 代码审计组 | `code-reviewer` ‖ `senior-dev` → `tech-writer` |

### 4.2 股票投研类（3 个）

| ID | 名称 | 人数 | 编排 |
|---|---|---|---|
| `ta-full-analysis` | 股票综合分析 | 15 | 7 分析师 → 多空辩论 → 投研裁决 → 交易方案 → 三方风控辩论 → 风控审核 |
| `ta-quick-scan` | 股票快速扫描 | 8 | 7 分析师 → 综合裁决（只要方向与关键风险） |
| `ta-debate` | 多空辩论专项 | 3 | `ta-bull` ‖ `ta-bear` → `ta-researchmgr` |

三者都带 `datapack`（自动打包 `{code}_data.md`）与 `aggregate`（四段式汇总口径）。

### 4.3 写代码 / 数据类（6 个）

| ID | 名称 | 编排 |
|---|---|---|
| `code-build-review` | 代码构建评审组 | `architect` → `senior-dev` ‖ `sql-reviewer` → `code-reviewer` ‖ `test-engineer` |
| `code-explain-audit` | 代码理解与审查组 | `code-explainer` ‖ `log-triage` → `code-reviewer` → `test-engineer` |
| `api-delivery` | 接口交付组 | `api-designer` → `code-reviewer` → `test-engineer` |
| `data-insight` | 数据分析组 | `data-profiler` → `stat-analyst` ‖ `viz-designer` → `report-synthesizer` |
| `data-workbench` | 数据处理工作台 | `data-profiler` → `data-cleaner` → `excel-formula` → `viz-designer` |
| `sql-workbench` | SQL 工作台 | `sql-query-writer` → `sql-reviewer` ‖ `metric-definer` |

### 4.4 内容 / 职场类（4 个）

| ID | 名称 | 编排 |
|---|---|---|
| `research-report` | 深度调研组 | `research-planner` → `market-researcher` ‖ `evidence-checker` → `report-synthesizer` |
| `content-factory` | 内容生产组 | `outline-writer` → `copywriter` → `editor` → `proofreader` |
| `biz-comms` | 职场沟通组 | `email-writer` ‖ `meeting-minutes` → `proofreader` |
| `learning-companion` | 学习陪伴组 | `study-planner` → `tutor` → `quiz-maker` |

### 4.5 专项类（3 个）

| ID | 名称 | 编排 |
|---|---|---|
| `resume-clinic` | 求职材料门诊 | `resume-reviewer` ‖ `requirements-analyst` → `copywriter` → `proofreader` |
| `compliance-scan` | 合规扫描组 | `contract-reviewer` ‖ `privacy-checker` ‖ `ip-checker` → `compliance` |
| `idea-to-plan` | 从想法到方案组 | `brainstormer` → `decision-matrix` → `requirements-analyst` → `project-scheduler` |

### 4.6 生活服务类（4 个）

| ID | 名称 | 编排 |
|---|---|---|
| `health-file` | 健康档案整理组 | `health-recorder` ‖ `medication-organizer` → `summarizer` |
| `personal-finance` | 个人财务整理组 | `expense-categorizer` ‖ `tax-organizer` → `budget-planner` |
| `legal-life` | 生活法务组 | `lease-reviewer` ‖ `labor-rights` → `contract-reviewer` |
| `life-events` | 生活筹备组 | `event-planner` ‖ `moving-checklist` ‖ `gift-idea` → `checklist-builder` |

> 四个团队都只做整理/识别/清单，不下诊断、法律、投资等结论，需外部确认的项逐条标注。

### 4.7 工程与数据类（3 个）

| ID | 名称 | 编排 |
|---|---|---|
| `devops-ops` | 运维交付组 | `config-reviewer` ‖ `deployment-checklist` → `incident-timeline` → `tech-writer` |
| `data-quality` | 数据质量组 | `data-validator` ‖ `schema-designer` → `data-lineage` → `data-profiler` |
| `office-kit` | 办公效率组 | `form-filler` ‖ `minutes-to-task` → `template-builder` → `proofreader` |

### 4.8 教学与决策类（3 个）

| ID | 名称 | 编排 |
|---|---|---|
| `teaching-kit` | 教学备课组 | `course-outline` → `essay-reviewer` ‖ `quiz-maker` → `language-coach` |
| `product-insight` | 产品洞察组 | `user-persona` ‖ `competitor-compare` → `survey-designer` → `requirements-analyst` |
| `decision-preflight` | 决策预检组 | `assumption-hunter` ‖ `premortem` → `devil-advocate` → `tradeoff-analyst` |

---

## 五、怎么选：专家还是团队

| 场景 | 建议 |
|---|---|
| 单一、明确的小任务（改个邮件、写段正则、审一条 SQL） | **单专家模式**，快且省 |
| 只有一个专业环节（数据画像、合同风险识别） | **单专家**，不必建团 |
| 需要多视角交叉（代码质量、合规扫描） | **团队**，同阶段并行多角度 |
| 需要串成流水线（调研成稿、内容生产、从想法到方案） | **团队 + 阶段门控**，前一阶段产出喂给后一阶段 |
| 复杂交付、要求可追溯（股票投研、深度报告） | **带 aggregate 的团队**，有汇总口径和机读摘要 |

选团队时看两点：**成员视角是否互斥**（否则重复花钱）、**阶段号是否反映真实依赖**（全写 1 等于全并行，依赖会被打乱）。

---

## 六、维护与生效

1. **先备份**：改 `experts.json` / `teams.json` 前先拷贝一份（本项目已留 `.bak.20261214`、`.bak.2-20261214`、`.bak.3-20261214` 三批备份）。程序不会自动回滚。
2. **只改 JSON**：`members-skeleton` 下的生成文件不要手改；个人笔记写 `notes.md`。
3. **校验可解析**：JSON 语法错一个逗号，整个专家库就读不出来。改完用 `python -m json.tool experts.json` 过一遍。
4. **引用完整**：`teams.json` 里每个 `members[].expert` 都必须对应存在的专家 ID。
5. **生效方式**：重启程序，或进设置窗格点一次保存，程序才会重建 `members\` 目录并加载新配置。
6. **验证**：设置 → 专家与团队 → 试跑。模拟运行只验流程，真跑才能验提示词；命令行可用 `realteams.exe "<数据根>" <团队ID> "<任务>"`。

常见问题：

| 症状 | 原因 | 处理 |
|---|---|---|
| 团队灰色不可运行 | 成员专家 ID 不存在 / 无成员 | 核对 `members[].expert` |
| 改了 system 不生效 | 改的是 `system.md`（会被覆盖） | 改 `experts.json` 的 `system` 字段 |
| 专家越界什么都答 | system 只写「做什么」没写「不做什么」 | 补「不做：」一段 |
| 两个成员结论雷同 | 分工角度没区分 | 改 system 让视角互斥 |
