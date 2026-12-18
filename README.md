# expert-port

[English](README.en.md)

**专家 / 专家团**模块，含**可运行的带界面示例**。

## 目录

```
expert-port\
├─ src\      26 个 .pas（本体 6 + 依赖 20，共 28074 行 / 839 KB）
├─ skills\   4 个技能（成员取数靠它）
├─ config\   配置模板（100 专家 / 30 团队）
│   ├─ experts.json / teams.json / mode.json
│   ├─ members-skeleton\  100 个专家目录骨架
│   ├─ teams-skeleton\     30 个团队目录骨架
│   └─ README.md           为什么是骨架、怎么用模板
├─ demo\     带界面的示例宿主程序（源码 + 构建脚本）
├─ docs\     对外文档（中英双语）
├─ tests\    11 个测试源码
├─ build.bat 编译验证脚本
├─ LICENSE   MIT
└─ README.md / README.en.md
```

## 文档

| 文档 | 讲什么 |
|---|---|
| `docs\快速上手.md` | **5 分钟建一个可跑的团队**（先看这个） |
| `docs\config专家与团队说明.md` | 现有 100 个专家 / 30 个团队逐个说明 |
| `docs\专家与团队模式指南.md` | 概念 / 技术实现 / 技能 / 创建 / 调试 / 测试 |
| `docs\模块说明.md` | 模块构成、依赖分析、移植清单 |

`docs\README.md` 是按问题查的索引。

## 编译验证

```bat
build.bat
```

依次编译 6 个本体单元，全过说明代码完整、依赖齐全。

## 跑示例程序

```bat
cd demo
build-demo.bat       REM 编译出 expertdemo.exe（发布包不含 exe）
expertdemo.exe
```

界面上五个按钮：

| 按钮 | 作用 |
|---|---|
| 管理专家与团队 | 打开模块自带的完整管理界面（专家/团队/试跑三页） |
| 试跑团队 | 打开团队运行监控窗，看流程图与阶段编排 |
| 配置模型 | 填 BaseURL / Key / Model（仅本次运行有效） |
| 外观与语言 | 主题（4 套）/ 语言（中英/跟随系统）/ 字体与字号 |
| 初始化示例数据 | 写入 2 个专家 + 1 个两阶段团队 |

### 外观与语言

示例里演示了模块自带的两套 UI 能力：

**主题**（`wxtheme`）：4 套配色 —— Graphite / Sandstone /
Porcelain / Midnight。demo 缺省用 **Sandstone**（浅色，适合截图贴文档），
模块自身缺省是 Graphite。点一下立即生效，不需要保存：

```pascal
old := CurrentTheme;
ApplyTheme(id);          // 改全局配色表
RestyleTree(Self, old);  // 把窗口里已有控件的旧色映射成新色
```

`ApplyTheme` 只改配色表，已经画出来的控件不会自动变 ——
必须再调 `RestyleTree` 把旧主题的颜色逐个映射过去。

**语言**（`wxi18n`）：`Tr('中文', 'English')` 两种语言写在一起：

```pascal
Caption := Tr('管理专家与团队', 'Experts && teams');
```

三档：跟随系统 / 中文 / English。`lmAuto` 按系统语言判断，
所以中文 Windows 上默认是中文，英文系统上默认是英文。

**字体**：`ApplyFontSettings(界面字体, 等宽字体, 基准字号, 对话字号)`。
字号范围 8–11（`cMinUiPt`..`cMaxUiPt`）。

换语言或换字体后，窗口里所有看得见的字都要重新取一遍。示例里的
`RebuildUi` 是整块拆掉重建 —— 界面小的时候最省事；主程序那种复杂
界面就得逐个控件重设文字，或者让控件自己响应。

**注意**：`wxtheme` 在 initialization 段已经做了 `InitThemes` /
`ApplyTheme` / `InitWxFonts`，引入单元就生效，不要手动再调一次
（那两个函数在 implementation 段，外部也调不到）。

**没填 Key 也能看**：试跑会走模拟模式，流程图、阶段门、
并行编排照样跑，只是不真的调模型。填了 Key 就是真跑，
产出会落到 `.wzxp\experts\teams\demo-team\out\<runID>\`。

命令行也能写示例数据（无需界面）：

```bat
expertdemo.exe --seed                 REM 写入示例专家与团队
expertdemo.exe --seed --quiet         REM 静默
expertdemo.exe --seed --root=D:\data  REM 指定数据根
expertdemo.exe --help
```

## 技能：成员取数的前提

成员**没有** shell / python，唯一能取数的途径是 `run_script`，
它只能执行技能目录里的脚本。所以技能必须一起带上。

```
skills\
├─ wzxp-market-data\   行情取数（market.py）★ 股票团队必需
├─ wzxp-create-expert\ 建专家/团队规范
├─ wzxp-team-member\   成员提示词规范
└─ pdf\                PDF 处理（部分专家引用）
```

验证技能能用：

```bat
cd skills\wzxp-market-data
python market.py --list-actions      REM 输出动作清单 JSON
python market.py quote 600519        REM 输出实时行情
```

动作白名单是**脚本自报**的（`--list-actions`），程序里不硬编码 ——
加一个动作只改脚本，不用重编译。

## 最小移植（只要团队能跑，不要界面）

必需 12 个单元：

```
wxexpert.pas     专家/团队配置
wxteamrun.pas    执行引擎
wxprovider.pas   模型调用
wxtools.pas      工具层
wxskills.pas     技能库
wxutil.pas       基础工具
wxjson.pas       JSON
wxtypes.pas      公共类型
wxlog.pas        日志
wxsecret.pas     Key 加密
wxhttp.pas       HTTP
wxsysenv.pas     环境探测
```

可删界面：`wxteamflow / wxflowview / wxflowstore / wxexpdlg / wxmonitor`。

技能里至少要带 `wzxp-market-data`（或你自己的取数脚本）。

## 启动一个团队的最小代码

```pascal
uses wxexpert, wxprovider, wxteamrun, wxskills, wxtools, wxsysenv, wxlog;

var
  store: TExpertStore;
  prov: TProvider;
  reg: TRegistry;
  skills: TSkillStore;
  run: TRealTeamRun;
  err: string;
begin
  LogInit('');

  // 1. 配置：数据根\experts\ 下要有 experts.json / teams.json / mode.json
  store := TExpertStore.Create('D:\data\.wzxp');
  if not store.Load(err) then
  begin
    WriteLn('配置加载失败：', err);
    Halt(1);
  end;

  // 2. 模型
  prov := TProvider.Create;
  prov.BaseURL := 'https://api.example.com/v1';
  prov.APIKey  := 'sk-...';
  prov.Model   := 'your-model';
  prov.Stream  := False;
  prov.ContextWindow := 128000;

  // 3. 技能库 —— 成员靠它取数，路径不对就取不到
  skills := TSkillStore.Create('D:\data\.wzxp\skills');
  skills.SetEnabled(True);

  // 4. 成员的父 Registry —— 不给的话成员连 read_file 都没有
  reg := TRegistry.Create;
  reg.Skills := skills;
  reg.Env := DetectSystemEnv;
  reg.SetReadOnly(True);

  // 5. 跑
  run := TRealTeamRun.Create(store, prov, 'ta-debate', '分析 600519');
  try
    run.Skills := skills;
    run.BaseRegistry := reg;
    run.Start;
    while not run.Done do
      Sleep(200);
    WriteLn(run.Summary);
  finally
    run.Free;
  end;
end;
```

## 取数策略：共享还是各自取

| 情况 | 怎么做 |
|---|---|
| 多个成员要**同一份**数据 | 主控派活前统一取一次，落盘，成员 `read_file` 读 |
| 各成员要**不同**数据 | 让成员自己 `run_script` |

团队配置里用 `datapack` 声明：

```json
"datapack": {"script":"market","action":"pack","out":"{code}_data.md"}
```

没配 `datapack` 的团队（如代码审查）不会取数。

别让 7 个成员各请求一次 —— 慢，而且会被接口限流。

## 开日志排查

```bat
set WZXP_LOG=1
set WZXP_LOG_LEVEL=debug
expertdemo.exe
```

日志在 `<exe目录>\logs\wzxp.log`，可以边跑边看：

```bat
powershell -NoProfile -Command "Get-Content logs\wzxp.log -Wait -Tail 20"
```

已埋的点：`app` / `hub` / `agent` / `dispatch` / `script` / `team` / `flow`。

## 注意

- **只能在 Windows 上编译**：`wxwintools`（Win32 API）、`wxsecret`（DPAPI）、
  `wxhttp`（WinINet）、`wxtheme`（Windows 字体度量）都是 Windows 专属。
  跨平台要重写这 4 个，约占 40% 工作量。
- 示例程序只演示"怎么把模块接起来"，不是完整产品：
  没有会话、没有对话历史、配置不落盘。
