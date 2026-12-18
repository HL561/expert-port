# config 目录说明

[English](README.en.md)

`config\` 是 expert-port 随代码附带的**配置模板库**，供拷贝、参考、扩展。
程序真正运行时读的是数据根（`<exe目录>\.wzxp\experts\`），不是这里。

## 目录内容

```
config\
├─ experts.json        100 个专家（元信息 + 完整提示词）
├─ teams.json           30 个团队（成员编排 + 阶段 + 汇总规范）
├─ mode.json            运行模式模板
├─ members-skeleton\   100 个专家目录骨架
│   └─ <专家ID>\
│       ├─ system.md      系统提示词
│       └─ brief.md       一句话职责
└─ teams-skeleton\      30 个团队目录骨架
    └─ <团队ID>\
        ├─ plan.md        编排说明（人读）
        └─ members.json   成员编排（机读）
```

## 为什么是 `*-skeleton` 而不是 `members\` / `teams\`

运行时，一个**真正在用**的专家/团队目录里会有更多东西：

```
实际运行时的目录结构
<数据根>\experts\
├─ members\<专家ID>\
│   ├─ system.md
│   ├─ brief.md
│   ├─ notes.md           ← 备注（会随使用增长）
│   ├─ overrides.json     ← 单独覆盖的模型/接口
│   └─ out\               ← 这个专家的历史产出（可能几百个文件）
└─ teams\<团队ID>\
    ├─ plan.md
    ├─ members.json
    ├─ runs\              ← 运行记录（.json，几 KB，复盘用）
    └─ out\<runID>\       ← 每次运行的产出正文（.md，可能很大）
```

`out\` 和 `runs\` 是**运行产物**，属于使用者自己的数据，不该放进模板库。
所以这里只保留"配置"本身，并改名为 `*-skeleton` 明确其性质。

### `out\` 和 `runs\` 各管什么

这两个目录容易混，区别在于**存的是产出还是记录**：

| 目录 | 存什么 | 文件形态 | 谁生成 |
|---|---|---|---|
| `out\` | 成员写出来的**正文** | `.md`，人读 | `TRealTeamRun.SaveMemberOut` |
| `runs\` | 这次运行的**元信息** | `.json`，机读 | `TExpertStore.SaveRun` |

#### `out\` —— 正文产出

```
teams\<团队ID>\out\<runID>\
├─ 1-ta-bull.md            阶段 1 · 多头
├─ 1-ta-bear.md            阶段 1 · 空头
└─ 2-ta-researchmgr.md     阶段 2 · 裁决
```

文件名是 `<阶段号>-<专家ID>.md`。

**这是下游成员读取的东西**。阶段 3 的裁决拿到的路径就是
`...\out\20261212-134348-6c8a\1-ta-bull.md` 这类绝对路径，
用 `read_file` 读它。

顶层还有一个 `experts\out\`，那是**单专家模式**（不经过团队）的产出：

```
experts\out\
└─ <runID>.<专家ID>.md
```

#### `runs\` —— 运行记录

```
teams\<团队ID>\runs\
└─ 20261212-134348-6c8a.json
```

内容是一份结构化记录：

```json
{
  "id": "20261212-134348-6c8a",
  "team_id": "ta-debate",
  "team_name": "多空辩论专项",
  "task": "分析600519",
  "started":   "2026-12-12T13:43:48",
  "finished":  "2026-12-12T13:45:27",
  "simulated": false,
  "members": [
    {
      "id": "ta-bull",
      "name": "多头",
      "phase": 1,
      "state": "done",
      "chars": 10856,
      "elapsed_ms": 58766,
      "out_file": "teams\ta-debate\out\20261212-134348-6c8a\1-ta-bull.md"
    }
  ],
  "events": [ ... ],
  "summary": "【成员结论】\n- 多头（阶段 1）：已完成，10856 字，耗时 59 秒..."
}
```

**它用来复盘**：

- 能看到每个成员的字数、耗时、状态、产出路径
- `events` 是完整的事件时间线（进入阶段、起跑、完成、阶段门）
- `summary` 是汇总文本
- 监控窗的「复制 Markdown」按钮就是拿这条记录重新生成的

顶层 `experts\runs\` 同理，存**单专家模式**的运行记录。

> ⚠️ 监控窗的「打开 runs 目录」按钮打开的是**顶层** `experts\runs\`，
> 不是 `teams\<团队ID>\runs\`。团队自己的记录要手动进那个目录看。
> （代码在 `wxmonitor.pas` 的 `TMonForm.OnOpenDir`，用的是 `FStore.RunDir`。）

#### 为什么分成两处

| | `out\` | `runs\` |
|---|---|---|
| 数据量 | 大（正文动辄上万字） | 小（几 KB） |
| 需要人看 | 是（最终成果） | 偶尔（复盘时） |
| 删了会怎样 | 产出没了，但记录还在 | 复盘信息没了，产出还在 |

分开存的好处：清磁盘时可以只删 `out\` 保留 `runs\`（记录留着，
能知道什么时候跑过什么），或者反过来只删旧的 `runs\`。

## 少了 `out\` 和 `runs\` 会不会有问题

**不会。** 程序启动和保存时会自动补全：

| 目录 | 谁建 |
|---|---|
| 数据根顶层（`experts\`、`runs\`、`out\`） | `TExpertStore.EnsureLayout` |
| 每个专家目录 + `out\` | `TExpertStore.SyncExpertDir` |
| 每个团队目录 + `runs\` + `out\` | `TExpertStore.SyncTeamDir` |

所以把 `config\` 的内容拷到数据根，**不用手动建任何子目录**，
第一次 `Load` + `Save` 之后结构就齐了。

`members-skeleton` / `teams-skeleton` 里的文件是**给你看的样例**，
不是程序运行必需 —— 真正权威的数据是 `experts.json` 和 `teams.json`。

## `plan.md` 和 `members.json` 是派生的

这两个文件的内容完全来自 `teams.json`：

```json
{
  "id": "ta-debate",
  "members": [
    {"expert": "ta-bull",  "phase": 1, "role": "多头"},
    {"expert": "ta-bear",  "phase": 1, "role": "空头"},
    {"expert": "ta-researchmgr", "phase": 2, "role": "裁决"}
  ],
  "phase_gate": true,
  "aggregate": "按「多方最强论据 → 空方最强论据 → ...」汇总"
}
```

`plan.md` 的第一行就写着：

> 本文件由程序生成，手改会在下次保存时被覆盖。

**要改团队，改 `teams.json`（或用界面），不要改这两个文件。**

## 怎么用这套模板

### 方式一：整体拷走

```bat
copy config\experts.json  <数据根>\experts\
copy config\teams.json    <数据根>\experts\
copy config\mode.json     <数据根>\experts\
```

启动程序，它会自动建好所有子目录。

### 方式二：只要一部分

从 `experts.json` / `teams.json` 里挑出需要的条目，
把对应的 `members-skeleton\<ID>\system.md` 也拷过去。

注意：**专家和团队要成对**。团队引用的专家 ID 必须存在，
否则该团队在界面上会显示为不可用（`TeamUsable` 返回 False）。

### 方式三：改改再用

`members-skeleton\<ID>\system.md` 是纯 Markdown，直接用编辑器改。
改完拷到数据根，重启程序生效。

## 生效时机

配置**不会热加载**。改完后：

- 界面里改 → 点保存即生效（部分项要重开会话）
- 直接改 JSON → 重启程序

因为要重建所有会话的 Registry（工具权限、技能白名单都在那里面）。

## 校验配置是否健康

```bat
REM 跑 TA 系列完整性检查（需要先有数据根）
tests\ttaverify.exe .wzxp
```

手工检查要点：

| 检查项 | 怎么看 |
|---|---|
| 团队引用的专家是否存在 | `teams.json` 里的 `expert` 值都要能在 `experts.json` 找到 |
| 专家 ID 是否重复 | `experts.json` 里 `id` 唯一 |
| 阶段号是否连续 | `members[].phase` 应是 1..N 连续，不能断档 |
| 提示词是否为空 | 每个专家的 `system` 非空 |
| 人数是否超限 | 单团队不超过 50（`cxMaxTeamMembers`） |

## 现有内容

- **100 个专家**：分 19 类，覆盖评审、编码、调研、股票投研、写作、
  职场、合规、学习、产品、医疗、财务、法务、运维、数据、办公、
  教学、生活、运营、决策
- **30 个团队**：分 8 类，其中 3 个带 `datapack`（股票投研类会自动取行情）

逐个说明见 `docs\config专家与团队说明.md`。
