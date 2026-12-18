# demo — 带界面的示例宿主程序

[English](README.en.md)

演示怎么把 `..\src` 里的专家/团队模块接进一个程序。

## 目录

```
demo\
├─ expertdemo.lpr      源码（单文件，约 800 行）
├─ expertdemo.lpi      Lazarus 工程文件（可用 Lazarus IDE 打开）
├─ expertdemo.exe      已编译好的程序
├─ build-demo.bat      编译脚本
├─ reset-demo.bat      清空数据并重建示例
├─ .wzxp\              运行时数据（exe 同级，首次运行自动创建）
└─ logs\               日志（设 WZXP_LOG=1 后才会有内容）
```

## 三种跑法

**① 直接跑编译好的程序**

```bat
expertdemo.exe
```

**② 用 Lazarus IDE**

双击 `expertdemo.lpi`，按 F9。工程已把 `../src` 下 26 个单元都加进去了。

**③ 用脚本编译**

```bat
build-demo.bat
```

**重置成初始状态**（改了数据想还原）：

```bat
reset-demo.bat
```

这会删掉 `.wzxp\` 和 `logs\`，再用 `--seed` 重建示例数据。

## 命令行

```bat
expertdemo.exe --seed                写入示例专家与团队（2 专家 + 1 团队）
expertdemo.exe --seed --quiet        静默
expertdemo.exe --seed --root=D:\data 指定数据根
expertdemo.exe --help                用法
```

`--seed` 不显示界面，适合在没有图形环境或做自动化验证时用。

## 界面

五个按钮：

| 按钮 | 作用 |
|---|---|
| 管理专家与团队 | 模块自带的管理界面（专家 / 团队 / 试跑三页） |
| 试跑团队 | 团队运行监控窗，看流程图、阶段门、并行编排 |
| 配置模型 | 填 BaseURL / Key / Model（仅本次运行有效，不落盘） |
| 外观与语言 | 主题（4 套）/ 语言（中英/跟随系统）/ 字体与字号 |
| 初始化示例数据 | 写入 2 个专家 + 1 个两阶段团队，覆盖同名 |

**没填 Key 也能看**：试跑会走模拟模式 —— 流程图、阶段门、并行编排
照常跑，只是不真的调模型，也不写产出文件。

---

## 生成的文件

运行后会生出这些东西。**第一次运行时 exe 会自己建好**，
这里写清楚是为了知道哪些能删、哪些不能。

### `.wzxp\experts\` —— 专家与团队配置

```
.wzxp\experts\
├─ experts.json        专家列表
├─ teams.json          团队列表
├─ mode.json           运行模式（团队开关、并行上限、超时）
├─ members\<专家ID>\   每个专家一个目录
│   ├─ system.md        系统提示词（真正的提示词在这里，不在 json 里）
│   ├─ brief.md         一句话职责
│   ├─ notes.md         备注
│   ├─ overrides.json   单独覆盖的模型/接口
│   └─ out\             这个专家的历史产出
├─ teams\<团队ID>\     每个团队一个目录
│   ├─ plan.md          团队说明
│   ├─ members.json     成员编排（阶段号、角色名）
│   ├─ runs\            运行记录
│   └─ out\<runID>\     成员产出
└─ runs\               全局运行记录
```

**为什么提示词在 .md 里而不是 json**：
提示词动辄几千字，塞进 json 要转义换行，改起来痛苦。
放 `system.md` 可以直接用编辑器改，改完重启程序就生效。

### 示例数据长什么样

跑过 `--seed` 之后：

```
members\demo-analyst\system.md    示例分析师（阶段 1，只梳理不下判断）
members\demo-reviewer\system.md   示例复核员（阶段 2，读上游后给结论）
teams\demo-team\plan.md           两阶段团队说明
teams\demo-team\members.json      2 个成员，阶段 1 / 阶段 2
```

两个专家都带 `VERDICT: 偏多 | 偏空 | 中性` 的机读结论行 ——
下游成员靠这一行快速拿到上游立场，不用读全文。

### 真跑时的产出

填了 API Key 之后试跑，会多出：

```
.wzxp\experts\teams\demo-team\out\20261214-145214-683d\
├─ 1-demo-analyst.md     阶段 1 的产出
└─ 2-demo-reviewer.md    阶段 2 的产出
```

文件名是 `<阶段号>-<专家ID>.md`。阶段 2 的成员任务里会带上
阶段 1 产出的**绝对路径**，让它用 `read_file` 去读。

### `logs\` —— 日志

默认**不写**。要开：

```bat
set WZXP_LOG=1
set WZXP_LOG_LEVEL=debug
expertdemo.exe
```

生成 `logs\wzxp.log`。可以边跑边看：

```bat
powershell -NoProfile -Command "Get-Content logs\wzxp.log -Wait -Tail 20"
```

### 哪些能删

| 路径 | 能删吗 | 说明 |
|---|---|---|
| `.wzxp\` | 能 | 删了下次运行自动重建，用 `--seed` 恢复示例数据 |
| `logs\` | 能 | 纯日志 |
| `expertdemo.exe` | 能 | `build-demo.bat` 能重新编出来 |
| `..\lib\` | 能 | 编译中间产物，重编会自动生成 |

### 哪些不能删

| 路径 | 为什么 |
|---|---|
| `..\src\` | 模块源码 |
| `..\skills\` | 成员取数全靠它，删了成员干不了活 |

---

## 缺省主题是 Sandstone

demo 启动时用 **Sandstone**（浅沙色），模块自身的缺省是 Graphite（深色）。

```pascal
{ wxtheme 的 initialization 段已经把主题初始化好了，缺省 Graphite。
  这个 demo 是给人看、截图贴文档、录屏演示用的，浅色更合适，
  所以在宿主入口处覆盖一次。 }
ApplyTheme(thSandstone);
```

**为什么不在 `wxtheme` 里改缺省**：那是模块公共单元，主程序也在用，
改它等于替所有宿主做决定。主题是宿主的选择，应该在宿主这一层定。

想看别的配色，点「外观与语言」，4 套都能试（Graphite / Sandstone /
Porcelain / Midnight），点一下立即生效。

## 这个 demo 演示了什么

| 演示点 | 在哪看 |
|---|---|
| 模块怎么初始化（Store / Provider / Skills / Registry） | `TDemoForm.Create` |
| 成员的工具权限从哪来 | `FBaseReg.SetReadOnly(True)` |
| 管理界面怎么调 | `OnManage` → `ShowExpertDialog` |
| 团队怎么跑、进度怎么看 | `OnMonitor` → `ShowMonitorDialog` |
| 写示例数据 | `SeedDemoData`（界面和 `--seed` 共用） |
| 换主题 | `TSettingsForm.OnThemePick` → `ApplyTheme` + `RestyleTree` |
| 换语言后重建界面 | `TDemoForm.RebuildUi` |
| 技能目录怎么找 | `FindSkillsDir` |

## 没做的

这是**宿主示例**，不是完整产品：

- 没有会话管理、没有对话历史
- 模型配置不落盘（每次启动要重填）
- 没有工具调用（只演示团队，没演示对话）
- 主题/语言选择不记忆（`wxtheme`/`wxi18n` 本身支持存配置，这里没接）

要看完整的怎么接，参考 `../docs/移植报告.md` 和主工程 `..\..\src\wxui.pas`。

---

## 配置文件与过滤设置

`expertdemo.exe` 启动时读 `<exe目录>\expertdemo.json`。文件不存在就用默认值，
不会报错 —— 第一次运行本来就没有配置。

### 界面入口

主窗口第二排按钮：

| 按钮 | 作用 |
|---|---|
| **配置与过滤** | 打开设置窗口（路径 / 过滤 / 模型三页） |
| **打开配置文件** | 在资源管理器里定位 `expertdemo.json` |

设置窗口里点「保存」才落盘，点「取消」一个字节都不改。

### 配置文件结构

```json
{
  "base_url": "https://api.openai.com/v1",
  "api_key_enc": "dpapi1:AQAAANCMnd8BFdERjHoAwE/Cl+sBAAAA...",
  "model": "gpt-4o-mini",
  "team": "demo-team",
  "task": "分析 600519",

  "enforce_read_scope": true,

  "paths": {
    "work_dir": "D:\\proj",
    "data_root": "D:\\proj\\.wzxp",
    "extra_read_roots": ["D:\\data\\shared"]
  },

  "filter": {
    "enabled": true,
    "exts": [".md", ".markdown", ".txt", ".log", ".csv", ".tsv",
             ".json", ".html", ".htm", ".pdf", ".docx", ".chm",
             ".doc", ".rtf", ".c", ".h", ".cpp", ".pas", ".py",
             ".hpp", ".cc", ".java", ".js", ".lpr", ".lpi"],
    "exclude_dirs": [".git", ".svn", ".hg", "node_modules", "__pycache__",
                     ".wzxp", ".idea", ".vscode", "obj", "bin",
                     "$recycle.bin", "system volume information"],
    "exclude_names": [".env", ".env.*", "*.key", "*.pem", "*.pfx", "*.p12",
                      "id_rsa*", "*.kdbx", "*密码*", "*密钥*", "*口令*",
                      "*证件*", "*.ovpn", "*身份证*"],
    "exclude_content": ["BEGIN RSA PRIVATE KEY",
                        "BEGIN OPENSSH PRIVATE KEY",
                        "BEGIN PRIVATE KEY"],
    "min_bytes": 1,
    "skip_hidden": true
  }
}
```

### 字段说明

**paths** —— 决定 agent 能碰到哪些目录

| 字段 | 说明 |
|---|---|
| `work_dir` | 工作目录。会话的默认目录，工具里的相对路径按它解析 |
| `data_root` | 数据根。`experts/`、`skills/` 所在，为空则用 `<exe>\.wzxp` |
| `extra_read_roots` | 子 AGENT 额外可读的根目录 |

**`enforce_read_scope`** —— 白名单总开关，默认 `true`

| 值 | 行为 |
|---|---|
| `true` | 子 AGENT 只能读白名单内的路径 |
| `false` | **子 AGENT 可读本机任意路径**（谨慎） |

主 Agent 不受这个开关影响 —— 它由你直接对话，本来就不受限。

> **读取边界只对子 AGENT 生效。** 主 Agent 由你直接对话，不受限；
> 子 AGENT 没有审批关卡，才需要限死在白名单内。
> 子 AGENT 的白名单 = 工作目录 + 技能目录 + 数据根 + `extra_read_roots`。

**filter** —— 决定哪些文件会被收录进上下文

| 字段 | 说明 |
|---|---|
| `enabled` | 过滤总开关，默认 `true`；`false` = 什么文件都收 |
| `exts` | 收录的扩展名（带点，不分大小写） |
| `exclude_dirs` | 跳过的目录名，逐级匹配路径里每一段 |
| `exclude_names` | 跳过的文件名，支持 `*` 和 `?` |
| `exclude_content` | 文件开头 4KB 里出现这些串就跳过 |
| `min_bytes` | 小于这个字节数跳过，1 = 只跳过空文件 |
| `skip_hidden` | 跳过隐藏/系统属性文件 |

**判定顺序：文件名 → 目录 → 扩展名 → 大小 → 内容。**

先查文件名和目录，是为了让拒绝理由准确 ——
`.env`、`id_rsa` 本来就没有「收录的扩展名」，
先查扩展名的话理由会变成「扩展名不在列表」，看着像配置漏了，
其实是安全规则主动拦下的。排前面就能直接说「命中排除规则」。

**模型部分** —— `base_url` / `api_key` / `model` 是上一次用的接口设置，
`team` 和 `task` 记住上次跑的东西，方便接着跑。

### 试一试：先看规则怎么判，再保存

过滤页底部有个「试一试」：

1. 填一个目录（或点 `...` 选）
2. 点「扫描」
3. 下面列出：扫描了多少个文件、收录了多少个、收录了哪些

规则写错了靠猜没用，得能看见它到底怎么判的。

「恢复默认」按钮把五组规则一次性还原成默认值。

### API Key 的存储

**不明文落盘。** 存的是 DPAPI 加密后的密文：

```json
"api_key_enc": "dpapi1:AQAAANCMnd8BFdERjHoAwE/Cl+sBAAAA..."
```

用的是 Windows 自带的 DPAPI（`wxsecret.pas`），密文与**当前用户 + 本机**绑定：

- 同一台机器同一个账户 → 能解开
- 拷到别的机器 / 换个账户 → 解不开

**解不开时的处理**（重要）：

| 情况 | 行为 |
|---|---|
| 密文能解开 | 正常读出明文 |
| 密文解不开 | `KeyBroken = True`，明文留空，**但密文原样保留** |
| 只有明文 `api_key`（老配置） | 读出来，下次保存时自动加密 |

第三行是备份场景：配置从旧机器拷来暂时用不了，
但**换回原机器还能用**——所以绝不能因为解不开就把密文清掉。

字段名故意从 `api_key` 改成 `api_key_enc`：
老配置里如果有明文的 `api_key`，读的时候能识别并迁移。

### 两个总开关

设置窗口里有两个开关，关掉后行为会明显变化：

#### 过滤开关（过滤页顶部）

关掉后：

- 所有扩展名的文件都收录（不再看 `exts`）
- 不再跳过 `.git` / `node_modules` 等目录
- 不再排除 `.env` / `*.key` 等文件
- 不查内容里的密钥头、不查大小

界面上的表现是把下面那些输入框**灰掉**——开关关了但输入框还能编辑，
用户会以为改了就生效，结果保存后一点变化都没有。

> 隐藏文件仍然跳过：那是遍历层面的，不属于规则筛选。

#### 白名单开关（路径页底部）

关掉后：

- 子 AGENT 可读本机任意路径
- 「子 AGENT 额外可读的目录」输入框变灰
- 状态栏给一句警示

关掉后 `FBaseReg.ReadScopeEnforced := False`，`wxmonitor` 建
`TRealTeamRun` 时会读这个值传下去（`FReal.EnforceReadScope`），
所以**改完立即生效**，不用重启。

> 这个开关只影响子 AGENT。主 Agent 永远不受限。

### 生效时机

| 改了什么 | 什么时候生效 |
|---|---|
| 过滤规则 | 下次扫描时 |
| 工作目录 / 数据根 | 重开程序 |
| 模型设置 | 下次调用模型时 |

不在界面上假装热加载：数据根一换，所有会话的 Registry 都要重建，
那是重启级别的事。

---

## 编译与运行

### 编译

```bat
build-demo.bat
```

输出 `expertdemo.exe`，同目录。

**编译脚本会自动找编译器**，顺序是：
1. 环境变量 `FPC_EXE` / `LAZ_DIR`
2. `E:\lazarus`、`D:\lazarus`、`C:\lazarus`
3. `PATH` 里的 `fpc`

找不到会明确告诉你该设哪个环境变量：

```bat
set FPC_EXE=C:\lazarus\fpc\3.2.2\bin\i386-win32\fpc.exe
set LAZ_DIR=C:\lazarus
build-demo.bat
```

> 早先这个脚本把 FPC 路径写死成 `E:\lazarus\...`，
> 换台机器必然失败。现在改成探测 + 环境变量覆盖。

编译时只显示**错误和统计行**，140 多条 warning 收进 `build.log`
（成功时自动删掉）。要全量输出就直接调 `fpc`。

### 没有黑窗

exe 编译成 **GUI 子系统**（`-WG`），双击不会弹黑窗。

但 `--seed` 这类命令行功能还需要输出。做法是运行时按需挂到父控制台：

```pascal
if ParamCount > 0 then
  AttachParentConsole;
```

- **双击启动**（无参数）→ 不挂控制台 → 没有黑窗
- **命令行带参数** → `AttachConsole(ATTACH_PARENT_PROCESS)` 借用 cmd 的控制台

> 为什么不能只 `AttachConsole` + `SetStdHandle` 了事：
> FPC 的 `WriteLn` 走的是进程启动时初始化好的 `TextFile` 记录，
> GUI 子系统启动时没有控制台，那个句柄在当时就定死成无效值了。
> 事后改 `SetStdHandle`，FPC 内部的缓存不会跟着变 —— 输出照样丢。
> 所以命令行输出改走 `ConOut`，内部用 `WriteFile` 直接写 `CONOUT$`。

验证子系统的办法：

```python
# 读 PE 头，Subsystem 2 = GUI，3 = Console
import struct
b = open('expertdemo.exe','rb').read()
pe = struct.unpack_from('<I', b, 0x3C)[0]
print(struct.unpack_from('<H', b, pe+24+68)[0])
```

### 命令行用法

```bat
expertdemo.exe                          REM 打开界面
expertdemo.exe --help                   REM 看用法
expertdemo.exe --seed                   REM 写入示例数据后退出
expertdemo.exe --seed --root=D:\data\.wzxp
expertdemo.exe --seed --quiet           REM 不打印细节
```
