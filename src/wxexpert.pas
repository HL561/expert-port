{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxexpert;
{ 专家模式 / 团队模式 —— 配置目录、配置文件、运行时状态与执行引擎。

  **本单元刻意不引用 LCL**（只用 SysUtils / Classes / fpjson + 项目里的
  wxutil / wxjson / wxsecret）。理由：这一版是测试项目，逻辑后面要整体移植到
  另一版去；界面随时可能换（LCL / Win32 原生 / 别的壳），把配置与编排逻辑
  和界面绑在一起，移植时就得连带重写一遍。所以这里只有：

    1) 配置目录与文件布局（EnsureLayout / Load / Save / ExportReadme）
    2) 专家库 experts[]、团队库 teams[]、模式 mode 三段数据结构与增删改
    3) 从老的 subagents[] 自动迁移（只读老文件，不改它）
    4) 系统提示词片段（ExpertPromptBlock / TeamPromptBlock）—— 也不依赖界面
    5) TTeamRun：一次团队执行的运行时状态机（模拟 + 真实两用）

  目录布局（全部在 <数据根>\ 下，默认是 <exe目录>\.wzxp\）：
  注：.wzxp 是这套模块沿用的数据目录名，改它会让已有数据失效，故保留。

    .wzxp\experts\                 ← 配置目录（cxExpertDirName）
        experts.json               ← 专家库
        teams.json                 ← 团队编排
        mode.json                  ← 当前模式（高频写，与库分开）
        experts.md                 ← 自动生成的说明（给人看，不参与运行）
        runs\                      ← 运行记录，一次执行一个 json
        out\                       ← 成员产出正文（digest 模式下主上下文只看摘要）

  为什么拆三个文件而不是全塞进一个主配置：
    - 老配置读写走「读旧文件 → 覆盖已知键 → 写回」的合并策略，专家库一多，
      每次保存设置都要把整坨 JSON 重写一遍，几百行 diff 不可读；
    - 模式开关是高频写的（顶栏点一下就变），和库分开就不为一个布尔值重写整库；
    - 移植到另一版时，只要拷 experts\ 这个目录，专家和团队就跟着走。

  Key 一律 DPAPI 加密（api_key_enc，前缀 dpapi1:，与主配置同一套 wxsecret）。
  解不开时置 KeyBroken 但**保留原密文**（key_broken 只做标记，真实密文留在
  主配置里），绝不因为换了机器就把用户的 Key 抹掉。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, SyncObjs, fpjson, wxutil, wxjson, wxsecret;

const
  { 配置目录名：<数据根>\experts }
  cxExpertDirName = 'experts';
  cxExpertsFile = 'experts.json';
  cxTeamsFile = 'teams.json';
  cxModeFile = 'mode.json';
  cxReadmeFile = 'experts.md';
  cxRunDirName = 'runs';
  cxOutDirName = 'out';
  { 每个专家 / 每个团队各一个文件夹（在 experts\ 下）：
      experts\<expert-id>\  → brief.md / system.md / overrides.json / notes.md / out\
      teams\<team-id>\      → plan.md / members.json / runs\ / out\
    好处：把一个专家连同它的提示词、说明、产出一起拷走就能复用；
    运行记录也按团队分目录，几百次执行后仍能一眼找到是哪支队跑的。 }
  cxExpertsSubDir = 'members';
  { 主配置文件名。专家库需要它来同步 team_mode }
  cxMainCfgName = 'wzxp.json';
  cxTeamsSubDir = 'teams';
  cxExpertBriefFile = 'brief.md';
  cxExpertSystemFile = 'system.md';
  cxExpertNotesFile = 'notes.md';
  cxExpertOverridesFile = 'overrides.json';
  cxTeamPlanFile = 'plan.md';
  cxTeamMembersFile = 'members.json';

  { 单成员超时默认值（秒）。0 = 不超时 }
  cxDefaultMemberTimeout = 300;
  { 并行上限默认值。本机 2 物理核，网关也会按并发限流，4 是个稳的数 }
  cxDefaultMaxParallel = 4;
  { 团队人数上限。

    演变：8 → 20 → 50。原来取 8 的理由是「超过 5 人中转成本会吃掉并行
    收益」，但那是针对「同一阶段全并行」的估计 —— 人数多不等于同时跑：
    本机 max_parallel 默认 4，15 个成员分 6 个阶段，真正并发的最多 7 个
    （阶段 1 的 7 个分析师），仍在并行上限内排队。

    这个上限现在只是个防呆值（防止误配几百个成员把整轮跑成马拉松），
    真正控制开销的是 max_parallel 和阶段划分，不是它。 }
  cxMaxTeamMembers = 50;
  { digest 模式下，回给主模型的摘要字符上限 }
  cxDigestChars = 1200;
  { full 模式下的硬上限（老行为是 12000） }
  cxFullChars = 12000;

type
  TIntArr = array of Integer;

  { ---------------- 专家 ---------------- }
  TExpertCfg = record
    ID: string;           // 稳定英文 ID，工具与团队都引用它，改名不断引用
    Name: string;         // 展示名，可中文
    Brief: string;        // 一句话职责
    System: string;       // 角色提示（空 = 用内置模板 + Brief 拼）
    Skills: TStrArr;      // 技能白名单（空 = 全部）
    Tools: TStrArr;       // 工具白名单（空 = 继承主会话）
    Model: string;        // 模型覆盖（空 = 继承）
    BaseURL: string;      // 接口覆盖（空 = 继承）
    APIKey: string;       // 明文内存态；落盘走 api_key_enc
    KeyBroken: Boolean;   // 密文解不开
    ReadOnly: Boolean;    // 只读：禁止写文件 / 执行命令
    MaxOutputKB: Integer; // 单次产出上限（0 = 用默认 32）
  end;
  TExpertCfgArr = array of TExpertCfg;

  { ---------------- 团队 ---------------- }
  TTeamMemberCfg = record
    Expert: string;       // experts[].ID
    Phase: Integer;       // 1..9，同 phase 并行
    Role: string;         // 可选：团队内的角色名（空 = 用专家名）
  end;
  TTeamMemberCfgArr = array of TTeamMemberCfg;

  TTeamCfg = record
    ID: string;
    Name: string;
    Members: TTeamMemberCfgArr;
    PhaseGate: Boolean;   // 阶段门：前序有失败则下游跳过
    Aggregate: string;    // 汇总规范（空 = 内置四段式）
    { 派活前由执行器统一取好的数据包。空 = 这个团队不需要预取数据。
      必须由团队自己声明，不能在执行器里写死某一种数据 ——
      股票分析团队要行情，代码审查团队不要，硬编码会让后者白跑请求、
      还可能把任务里的数字误认成股票代码。
      JSON 形如：
        {"script":"market","action":"pack","out":"{code}_data.md"}
      含义：跑 <script>.py 的 <action> 动作（把任务写进临时文件传给它），
      输出存成 <out>（{code} 由程序从脚本输出里认到的 6 位数字替换）。
      动作名与输出格式全由脚本决定，程序不解释。 }
    DataPack: TJSONObject;
  end;
  TTeamCfgArr = array of TTeamCfg;

  { ---------------- 模式 ---------------- }
  TModeCfg = record
    ExpertMode: string;   // '' = 普通模式；否则 experts[].ID
    TeamMode: Boolean;
    TeamDefault: string;  // '' = 不指定，由模型自己挑成员
    MemberTimeout: Integer;
    MaxParallel: Integer;
    ResultMode: string;   // 'digest'（默认）| 'full'
  end;

  { ---------------- 运行时状态 ---------------- }
  TMemberState = (msPending, msRunning, msDone, msFailed, msTimeout, msSkipped);

  TRunStepKind = (rsPhase, rsStart, rsChunk, rsDone, rsFail, rsGate, rsSummary);

  TRunEvent = record
    At: TDateTime;
    Kind: TRunStepKind;
    Phase: Integer;
    MemberID: string;
    MemberName: string;
    Text: string;
    ElapsedMs: Integer;
  end;
  TRunEventArr = array of TRunEvent;

  TRunMember = record
    ID: string;
    Name: string;
    Phase: Integer;
    State: TMemberState;
    Chars: Integer;
    ElapsedMs: Integer;
    { 真跑时这个成员什么时候起跑的。运行中的耗时 = Now - StartedAt，
      否则节点只能一直显示「运行中 · 0 秒」（ElapsedMs 只在完成时才写）。 }
    StartedAt: TDateTime;
    ErrMsg: string;
    OutFile: string;
  end;
  TRunMemberArr = array of TRunMember;

  TRunLog = record
    ID: string;
    TeamID: string;
    TeamName: string;
    Task: string;
    Started: TDateTime;
    Finished: TDateTime;
    Simulated: Boolean;
    Members: TRunMemberArr;
    Events: TRunEventArr;
    Summary: string;
  end;

  { 状态码 ↔ 配置里的字符串。枚举顺序可能变，落盘一律走字符串。 }
  function StateKey(s: TMemberState): string;
  function StateOfKey(const s: string): TMemberState;
  function StateLabel(s: TMemberState): string;
  function StepKey(k: TRunStepKind): string;
  function StepOfKey(const s: string): TRunStepKind;

  { 记录清零（FPC 的 Default() 对含托管类型的记录可用，但这里统一走显式
     Clear*，一是防止旧编译器不支持，二是读代码时能一眼看出「全空」） }
  function NewExpert: TExpertCfg;
  function NewTeam: TTeamCfg;
  function NewTeamMember: TTeamMemberCfg;
  function NewMode: TModeCfg;
  function NewRunLog: TRunLog;

  { 生成稳定 ID：中文名会塌成空串，由 MakeUniqueID 补 expertN }
  function SlugID(const s: string): string;
  function MakeUniqueID(const want: string; const used: TStrArr): string;

  { 小工具（本单元自用，也方便界面/测试直接调） }
  function IfStr(c: Boolean; const a, b: string): string;
  function ArrHasText(const a: TStrArr; const s: string): Boolean;
  function ObjHas(o: TJSONObject; const key: string): Boolean;

  { ---------------- 存储 ---------------- }
  type
  TExpertStore = class
  private
    FDir: string;                 // <数据根>\experts
    FExperts: TExpertCfgArr;
    FTeams: TTeamCfgArr;
    FMode: TModeCfg;
    FNotes: TStringList;          // 加载 / 迁移 / 修复提示
    FDirty: Boolean;
    function GetExpertsRoot: string;
    function PathOf(const name: string): string;
    function ExpertsSubDir: string;
    function TeamsSubDir: string;
    procedure NormMode;
    procedure AddNote(const s: string);
    function ExpertJSON(const e: TExpertCfg): TJSONObject;
    procedure ExpertFromJSON(o: TJSONObject; var e: TExpertCfg);
    function TeamJSON(const t: TTeamCfg): TJSONObject;
    procedure TeamFromJSON(o: TJSONObject; var t: TTeamCfg);
    function ModeJSON: TJSONObject;
    procedure ModeFromJSON(o: TJSONObject);
    function ReadArrayFile(const path: string; out data: TJSONArray;
      out err: string): Boolean;
  public
    { 成员的 OutFile 是相对 experts 目录的路径（形如 teams/<id>/out/<run>/1-x.md），
      不是相对数据根 —— 拼绝对路径时要用这个。 }
    property ExpertsRoot: string read GetExpertsRoot;
    constructor Create(const dataRoot: string);
    destructor Destroy; override;

    { 建目录、缺文件时写默认模板。可反复调，已有文件一个字都不动。 }
    function EnsureLayout(out err: string): Boolean;
    function Load(out err: string): Boolean;
    function Save(out err: string): Boolean;
    { 只写 mode.json（顶栏切模式时用，不动库） }
    function SaveMode(out err: string): Boolean;
    { 切换团队模式，并把 team_mode 同步进主配置（wzxp.json）。

      为什么两处都要写：mode.json 是专家库自己的记录，主配置里的
      team_mode 是引擎/工具层判断「要不要注册子 AGENT 工具」的依据。
      只写一处就会出现「开关显示已开、实际派不了活」——
      DoToggleTeamFromMenu 以前就只写了 mode.json，踩过。

      只改配置，不碰会话：重挂工具由 THub.SetTeamMode 做（它持有会话表）。 }
    function SetTeamModeTo(b: Boolean; out err: string): Boolean;
    { 生成 experts.md，给人看的一份说明 }
    function ExportReadme(out err: string): Boolean;

    { 一次性迁移：读主配置里的 subagents[]，搬成 experts + default team。
      已经搬过（experts 非空）就返回 True 且 added=0，幂等。只读主配置。 }
    function SeedFromSubAgents(const mainCfgPath: string; out added: Integer;
      out err: string): Boolean;

    property Dir: string read FDir;
    property Notes: TStringList read FNotes;
    property Mode: TModeCfg read FMode write FMode;
    property Dirty: Boolean read FDirty write FDirty;
    function ExpertsPath: string;
    function TeamsPath: string;
    function ModePath: string;
    function RunDir: string;
    function OutDir: string;

    function ExpertCount: Integer;
    function TeamCount: Integer;
    function ExpertAt(i: Integer): TExpertCfg;
    function TeamAt(i: Integer): TTeamCfg;
    function ExpertIndex(const id: string): Integer;
    function TeamIndex(const id: string): Integer;
    function ExpertById(const id: string): TExpertCfg;
    function TeamById(const id: string): TTeamCfg;
    function HasExpert(const id: string): Boolean;
    function ExpertNameOf(const id: string): string;   // 找不到返回 id 本身
    function ExpertBriefOf(const id: string): string;
    function ExpertIDs: TStrArr;
    function TeamIDs: TStrArr;
    function ExpertNames: TStrArr;
    function TeamNames: TStrArr;

    function AddExpert(const e: TExpertCfg): Integer;
    function SetExpert(i: Integer; const e: TExpertCfg): Boolean;
    function DelExpert(i: Integer): Boolean;
    function AddTeam(const t: TTeamCfg): Integer;
    function SetTeam(i: Integer; const t: TTeamCfg): Boolean;
    function DelTeam(i: Integer): Boolean;
    { 把一个专家从所有团队里摘掉（删专家时自动调，避免悬空引用） }
    procedure PurgeExpertRefs(const expertID: string);
    { 团队里出现过的阶段号集合，升序 }
    function PhasesOf(const t: TTeamCfg): TIntArr;

    function SanitizeTeam(const t: TTeamCfg; out err: string): TTeamCfg;
    function TeamUsable(const id: string; out why: string): Boolean;

    { ---- 每个专家 / 团队的独立文件夹 ---- }
    function ExpertDir(const expertID: string): string;
    function TeamDir(const teamID: string): string;
    { 建出该专家的文件夹并写入 brief.md / system.md / notes.md，
      已存在的文件不覆盖（用户可能手改过） }
    function SyncExpertDir(const e: TExpertCfg; out err: string): Boolean;
    function SyncTeamDir(const t: TTeamCfg; out err: string): Boolean;
    { 团队本次执行的运行记录目录与产出目录（按 teamID 分） }
    function TeamRunsDir(const teamID: string): string;
    function TeamOutDir(const teamID: string): string;

    function NewRunID: string;
    function SaveRun(const log: TRunLog; out err: string): Boolean;
    function LoadRun(const path: string; out log: TRunLog; out err: string): Boolean;
    function ListRuns: TStrArr;                      // 完整路径，新的在前
    function MarkdownOf(const log: TRunLog): string;  // 导出成人看的 md
  end;

{ 进程级单例。界面与工具层都从这里拿同一份，避免各建一份互相覆盖。 }
function SharedExpertStore: TExpertStore;
{ 只给测试/换根目录用：下次调 SharedExpertStore 时按新根重建 }
procedure SetExpertStoreRoot(const dataRoot: string);

{ ---------------- 提示词片段 ----------------
  返回值自带前导空行（#10#10），直接接在 system 尾部即可 —— 与
  wxprompt.VisionPromptNote 同一套约定，调用处不用再补空行。
  不需要时返回空串。 }
function DefaultExpertSystem(const e: TExpertCfg): string;
{ 无论有没有自定义 system，都要追加的边界约束。
  自定义 system 常常只写「做什么」，不写「不做什么」；实测给一道越界题，
  模型会直接越界代劳。这段把底线固定下来，不靠每条提示词手写。 }
function ExpertBoundaryNote(const e: TExpertCfg): string;

function ExpertPromptBlock(store: TExpertStore; const expertID: string): string;
function TeamPromptBlock(store: TExpertStore; const teamID: string): string;
{ 工具描述用的一行清单（比整段短，进工具 description 不撑爆） }
function ExpertOneLiners(store: TExpertStore; const onlyTeam: string): TStrArr;

{ 汇总摘要：给定成员结果，按四段式拼一份 digest（真实执行与模拟共用） }
function BuildDigest(const team: TTeamCfg; const log: TRunLog): string;

{ ---------------- 执行引擎（模拟 / 真实两用） ----------------
  TTeamRun 只做状态推进，不碰网络、不碰 LCL。两种用法：

    模拟（监控窗体演示用）：由 TTimer 每 100ms 调 Advance(100)，
    Advance 内部按成员「模拟耗时」自行产生 start / chunk / done 事件。

    真实（以后接真接口）：外部按实际进度调 SetRunning / SetDone / SetFailed，
    再调 Advance(0) 让阶段推进与汇总发生。

  这样监控窗体对两种模式完全一样 —— 它只订阅事件，不关心事件从哪来。 }

  type
  TTeamRun = class
    FTeam: TTeamCfg;
    FStore: TExpertStore;
    FLog: TRunLog;
    FElapsed: Integer;
    FCurPhase: Integer;
    FDone: Boolean;
    FInjectFail: Boolean;
    FInjected: Boolean;
    FGateOverride: Boolean;
    FPhases: TIntArr;
    FSimDur: TIntArr;
    FSimStart: TIntArr;
    FSimStep: TIntArr;
    { 真跑时工作线程在写、界面线程在读。TRunLog 里全是动态数组，
      边 SetLength 边复制会直接把堆搞坏，所以对外接口一律加锁。 }
    FLock: TRTLCriticalSection;
    procedure Emit(k: TRunStepKind; const memberID, memberName, text: string);
    function MemberIndexOf(const expertID: string): Integer;
    procedure BuildMembers;
    function PhaseComplete(phase: Integer): Boolean;
    function PhaseFailed(phase: Integer): Boolean;
    function PhaseIsParallel(phase: Integer): Boolean;
    function PhaseIsLast(phase: Integer): Boolean;
    procedure Summarize;
    procedure SimulateDurations(const task: string);
    function GetElapsed: Integer;
  public
    constructor Create(store: TExpertStore; const teamID, task: string;
      simulated: Boolean);
    destructor Destroy; override;

    { 推进一步。dtMs = 距上次调用过了多少毫秒。
      返回 True 表示本次产生了新事件（监控窗体据此重绘）。 }
    function Advance(dtMs: Integer): Boolean;

    { 真实模式的三个钩子 }
    procedure SetRunning(const expertID: string);
    procedure SetDone(const expertID: string; chars: Integer; elapsedMs: Integer;
      const outFile: string);
    procedure SetFailed(const expertID: string; const errMsg: string);

    function Finished: Boolean;
    { 取当前日志的副本（含刚产生的事件） }
    function Snapshot: TRunLog;
    { 事件游标：界面拿到后只取新事件，避免每次重扫全部 }
    function EventsSince(sinceIdx: Integer; out fromIdx: Integer): TRunEventArr;

    property InjectFail: Boolean read FInjectFail write FInjectFail;
    { 本次运行是否启用阶段门。不改配置（那是团队本身的设计），
      只影响这一次执行 —— 监控窗体上的勾选框就是它。 }
    property PhaseGateOverride: Boolean read FGateOverride write FGateOverride;
    property Team: TTeamCfg read FTeam;
    { 已用时（毫秒）。模拟模式是 Advance 累加的逻辑时间；真跑没人调 Advance，
      只能按墙钟算，否则监 window 上的计时器永远停在 0。 }
    property Elapsed: Integer read GetElapsed;
    property Simulated: Boolean read FLog.Simulated;
  end;

implementation

uses
  Math;

const
  { 模拟耗时区间（毫秒）。真实感优先：太短看不出并行，太长演示要等 }
  cSimMinMs = 2200;
  cSimMaxMs = 9000;
  { chunk 事件分档数：一个成员最多发这么多次「进行中」 }
  cSimSteps = 3;

{ ============================ 小工具 ============================ }

function IfStr(c: Boolean; const a, b: string): string;
begin
  if c then
    Result := a
  else
    Result := b;
end;

function ArrHasText(const a: TStrArr; const s: string): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to High(a) do
    if SameText(a[i], s) then
      Exit(True);
end;

function ObjHas(o: TJSONObject; const key: string): Boolean;
begin
  Result := (o <> nil) and (o.Find(key) <> nil);
end;

{ 从 JSON 对象取字符串数组。项目里 wxconfig 有一份 StrArrOf 但它是 implementation
  私有的，这里要给外部（界面/测试）用，所以自带一份。 }
function StrArrFrom(const a: TJSONArray): TStrArr;
var
  i, n: Integer;
begin
  SetLength(Result, 0);
  if a = nil then
    Exit;
  n := 0;
  SetLength(Result, a.Count);
  for i := 0 to a.Count - 1 do
    if (a.Items[i] <> nil) and (a.Items[i].JSONType = jtString) then
    begin
      Result[n] := a.Items[i].AsString;
      Inc(n);
    end;
  SetLength(Result, n);
end;

function NewExpert: TExpertCfg;
begin
  Result.ID := '';
  Result.Name := '';
  Result.Brief := '';
  Result.System := '';
  Result.Skills := nil;
  Result.Tools := nil;
  Result.Model := '';
  Result.BaseURL := '';
  Result.APIKey := '';
  Result.KeyBroken := False;
  Result.ReadOnly := False;
  Result.MaxOutputKB := 0;
end;

function NewTeamMember: TTeamMemberCfg;
begin
  Result.Expert := '';
  Result.Phase := 1;
  Result.Role := '';
end;

function NewTeam: TTeamCfg;
begin
  Result.ID := '';
  Result.Name := '';
  Result.Members := nil;
  Result.PhaseGate := True;
  Result.Aggregate := '';
  Result.DataPack := nil;
end;

function NewMode: TModeCfg;
begin
  Result.ExpertMode := '';
  Result.TeamMode := False;
  Result.TeamDefault := '';
  Result.MemberTimeout := cxDefaultMemberTimeout;
  Result.MaxParallel := cxDefaultMaxParallel;
  Result.ResultMode := 'digest';
end;

function NewRunLog: TRunLog;
begin
  Result.ID := '';
  Result.TeamID := '';
  Result.TeamName := '';
  Result.Task := '';
  Result.Started := 0;
  Result.Finished := 0;
  Result.Simulated := False;
  Result.Members := nil;
  Result.Events := nil;
  Result.Summary := '';
end;

function StateKey(s: TMemberState): string;
begin
  case s of
    msRunning: Result := 'running';
    msDone:    Result := 'done';
    msFailed:  Result := 'failed';
    msTimeout: Result := 'timeout';
    msSkipped: Result := 'skipped';
    else       Result := 'pending';
  end;
end;

function StateOfKey(const s: string): TMemberState;
var
  t: string;
begin
  t := LowerCase(TrimU(s));
  if t = 'running' then Result := msRunning
  else if t = 'done' then Result := msDone
  else if t = 'failed' then Result := msFailed
  else if t = 'timeout' then Result := msTimeout
  else if t = 'skipped' then Result := msSkipped
  else Result := msPending;
end;

function StateLabel(s: TMemberState): string;
begin
  case s of
    msRunning: Result := '运行中';
    msDone:    Result := '完成';
    msFailed:  Result := '失败';
    msTimeout: Result := '超时';
    msSkipped: Result := '已跳过';
    else       Result := '等待';
  end;
end;

function StepKey(k: TRunStepKind): string;
begin
  case k of
    rsStart:   Result := 'start';
    rsChunk:   Result := 'chunk';
    rsDone:    Result := 'done';
    rsFail:    Result := 'fail';
    rsGate:    Result := 'gate';
    rsSummary: Result := 'summary';
    else       Result := 'phase';
  end;
end;

function StepOfKey(const s: string): TRunStepKind;
var
  t: string;
begin
  t := LowerCase(TrimU(s));
  if t = 'start' then Result := rsStart
  else if t = 'chunk' then Result := rsChunk
  else if t = 'done' then Result := rsDone
  else if t = 'fail' then Result := rsFail
  else if t = 'gate' then Result := rsGate
  else if t = 'summary' then Result := rsSummary
  else Result := rsPhase;
end;

function SlugID(const s: string): string;
var
  i: Integer;
  c: Char;
  sb: string;
  lastDash: Boolean;
begin
  { 只保留 a-z 0-9，其余折叠成一个 '-'。中文名会整体塌成空串，
    由 MakeUniqueID 补 expertN —— 服务名必须是 ASCII，否则写进工具参数、
    文件名、日志里都会出问题。 }
  sb := '';
  lastDash := True;
  for i := 1 to Length(s) do
  begin
    c := s[i];
    if ((c >= 'a') and (c <= 'z')) or ((c >= '0') and (c <= '9')) then
    begin
      sb := sb + c;
      lastDash := False;
    end
    else if (c >= 'A') and (c <= 'Z') then
    begin
      sb := sb + Chr(Ord(c) - Ord('A') + Ord('a'));
      lastDash := False;
    end
    else if not lastDash then
    begin
      sb := sb + '-';
      lastDash := True;
    end;
  end;
  while (Length(sb) > 0) and (sb[Length(sb)] = '-') do
    SetLength(sb, Length(sb) - 1);
  Result := sb;
end;

function MakeUniqueID(const want: string; const used: TStrArr): string;
var
  base, cand: string;
  n: Integer;
  dup: Boolean;
begin
  base := SlugID(want);
  if base = '' then
    base := 'expert';
  cand := base;
  n := 1;
  repeat
    dup := ArrHasText(used, cand);
    if dup then
    begin
      Inc(n);
      cand := base + '-' + IntToStr(n);
    end;
  until not dup;
  Result := cand;
end;

{ ============================ TExpertStore ============================ }

constructor TExpertStore.Create(const dataRoot: string);
begin
  inherited Create;
  FDir := PathJoin(dataRoot, cxExpertDirName);
  FNotes := TStringList.Create;
  FNotes.WriteBOM := False;
  FExperts := nil;
  FTeams := nil;
  FMode := NewMode;
  FDirty := False;
end;

destructor TExpertStore.Destroy;
begin
  FNotes.Free;
  inherited Destroy;
end;

procedure TExpertStore.AddNote(const s: string);
begin
  if TrimU(s) = '' then
    Exit;
  if FNotes.IndexOf(s) < 0 then
    FNotes.Add(s);
end;

procedure TExpertStore.NormMode;
begin
  if TrimU(FMode.ResultMode) = '' then
    FMode.ResultMode := 'digest'
  else
    FMode.ResultMode := LowerCase(TrimU(FMode.ResultMode));
  if (FMode.ResultMode <> 'digest') and (FMode.ResultMode <> 'full') then
    FMode.ResultMode := 'digest';
  if FMode.MemberTimeout < 0 then
    FMode.MemberTimeout := 0;
  if FMode.MemberTimeout = 0 then
    FMode.MemberTimeout := cxDefaultMemberTimeout;
  if FMode.MaxParallel <= 0 then
    FMode.MaxParallel := cxDefaultMaxParallel;
  if FMode.MaxParallel > 16 then
    FMode.MaxParallel := 16;
  { 指向不存在的专家/团队时主动清掉：否则界面显示「专家：xxx」而其实没生效 }
  if (TrimU(FMode.ExpertMode) <> '') and (ExpertIndex(FMode.ExpertMode) < 0) then
  begin
    AddNote('模式里的专家「' + FMode.ExpertMode + '」已不存在，已退回普通模式');
    FMode.ExpertMode := '';
  end;
  if (TrimU(FMode.TeamDefault) <> '') and (TeamIndex(FMode.TeamDefault) < 0) then
  begin
    AddNote('模式里的默认团队「' + FMode.TeamDefault + '」已不存在，已清除');
    FMode.TeamDefault := '';
  end;
end;

function TExpertStore.PathOf(const name: string): string;
begin
  Result := PathJoin(FDir, name);
end;

function TExpertStore.ExpertsSubDir: string;
begin
  Result := PathOf(cxExpertsSubDir);
end;

function TExpertStore.TeamsSubDir: string;
begin
  Result := PathOf(cxTeamsSubDir);
end;

function TExpertStore.ExpertsPath: string;
begin
  Result := PathOf(cxExpertsFile);
end;

function TExpertStore.TeamsPath: string;
begin
  Result := PathOf(cxTeamsFile);
end;

function TExpertStore.ModePath: string;
begin
  Result := PathOf(cxModeFile);
end;

function TExpertStore.RunDir: string;
begin
  Result := PathOf(cxRunDirName);
end;

function TExpertStore.OutDir: string;
begin
  Result := PathOf(cxOutDirName);
end;

function TExpertStore.EnsureLayout(out err: string): Boolean;
begin
  Result := False;
  err := '';
  if not EnsureDir(FDir) then
  begin
    err := '无法创建配置目录：' + FDir;
    Exit;
  end;
  if not EnsureDir(RunDir) then
  begin
    err := '无法创建运行记录目录：' + RunDir;
    Exit;
  end;
  if not EnsureDir(OutDir) then
  begin
    err := '无法创建产出目录：' + OutDir;
    Exit;
  end;
  { 只写「不存在」的文件，已有文件一个字都不动 —— 界面每次打开都会调这个。
    （本段由团队模式 dev-review 的两个子 AGENT 独立评审后加固：
     原来写完不看结果就直接 Result := True，磁盘满/权限不足时会谎报成功。） }
  try
    if not FileExistsU(ExpertsPath) then
      WriteFileText(ExpertsPath, '[]'#13#10);
    if not FileExistsU(TeamsPath) then
      WriteFileText(TeamsPath, '[]'#13#10);
    if not FileExistsU(ModePath) then
      WriteFileText(ModePath,
        '{'#13#10 +
      '    "expert_mode": "",'#13#10 +
      '    "team_mode": false,'#13#10 +
      '    "team_default": "",'#13#10 +
      '    "member_timeout_sec": ' + IntToStr(cxDefaultMemberTimeout) + ','#13#10 +
      '    "max_parallel": ' + IntToStr(cxDefaultMaxParallel) + ','#13#10 +
        '    "result_mode": "digest"'#13#10 +
        '}'#13#10);

    { 写后验证：WriteFileText 失败是静默的，只能用文件是否存在兜底 }
    if not FileExistsU(ExpertsPath) then
    begin
      err := '无法创建专家数据文件：' + ExpertsPath;
      Exit;
    end;
    if not FileExistsU(TeamsPath) then
    begin
      err := '无法创建团队数据文件：' + TeamsPath;
      Exit;
    end;
    if not FileExistsU(ModePath) then
    begin
      err := '无法创建模式配置文件：' + ModePath;
      Exit;
    end;
  except
    on E: Exception do
    begin
      err := '初始化配置文件失败：' + E.Message;
      Exit;
    end;
  end;
  Result := True;
end;

function TExpertStore.ReadArrayFile(const path: string; out data: TJSONArray;
  out err: string): Boolean;
var
  txt: string;
  dd: TJSONData;
  sl: TStringList;
  i: Integer;
  t: string;
begin
  Result := False;
  data := nil;
  err := '';
  if not FileExistsU(path) then
  begin
    data := TJSONArray.Create;
    Result := True;
    Exit;
  end;
  txt := ReadFileText(path);
  dd := JSONTryParse(txt);
  if dd = nil then
  begin
    { 允许手写时加 // 行注释：按行剥掉再解析一次 }
    sl := TStringList.Create;
    try
      sl.Text := txt;
      for i := 0 to sl.Count - 1 do
      begin
        t := TrimU(sl[i]);
        if (Length(t) >= 2) and (Copy(t, 1, 2) = '//') then
          sl[i] := '';
      end;
      txt := sl.Text;
    finally
      sl.Free;
    end;
    dd := JSONTryParse(txt);
  end;
  if dd = nil then
  begin
    err := '不是合法 JSON：' + path;
    Exit;
  end;
  if dd.JSONType <> jtArray then
  begin
    err := '顶层应当是数组：' + path;
    dd.Free;
    Exit;
  end;
  data := TJSONArray(dd);
  Result := True;
end;

function TExpertStore.ExpertJSON(const e: TExpertCfg): TJSONObject;
var
  a: TJSONArray;
  i: Integer;
  enc: string;
begin
  Result := TJSONObject.Create;
  Result.Add('id', e.ID);
  Result.Add('name', e.Name);
  if e.Brief <> '' then
    Result.Add('brief', e.Brief);
  if e.System <> '' then
    Result.Add('system', e.System);
  if Length(e.Skills) > 0 then
  begin
    a := TJSONArray.Create;
    for i := 0 to High(e.Skills) do
      a.Add(e.Skills[i]);
    Result.Add('skills', a);
  end;
  if Length(e.Tools) > 0 then
  begin
    a := TJSONArray.Create;
    for i := 0 to High(e.Tools) do
      a.Add(e.Tools[i]);
    Result.Add('tools', a);
  end;
  if e.Model <> '' then
    Result.Add('model', e.Model);
  if e.BaseURL <> '' then
    Result.Add('base_url', e.BaseURL);
  if e.APIKey <> '' then
  begin
    enc := SecretEncrypt(e.APIKey);
    if enc <> '' then
      Result.Add('api_key_enc', enc)
    else
      Result.Add('api_key', e.APIKey);   // DPAPI 不可用时的退路，与主配置一致
  end
  else if e.KeyBroken then
    Result.Add('key_broken', True);
  if e.ReadOnly then
    Result.Add('read_only', True);
  if e.MaxOutputKB > 0 then
    Result.Add('max_output_kb', e.MaxOutputKB);
end;

procedure TExpertStore.ExpertFromJSON(o: TJSONObject; var e: TExpertCfg);
begin
  e := NewExpert;
  e.ID := TrimU(JStr(o, 'id'));
  e.Name := TrimU(JStr(o, 'name'));
  if e.Name = '' then
    e.Name := e.ID;
  e.Brief := JStr(o, 'brief');
  e.System := JStr(o, 'system');
  e.Skills := StrArrFrom(JArr(o, 'skills'));
  e.Tools := StrArrFrom(JArr(o, 'tools'));
  e.Model := JStr(o, 'model');
  e.BaseURL := JStr(o, 'base_url');
  e.ReadOnly := JBool(o, 'read_only', False);
  e.MaxOutputKB := JInt(o, 'max_output_kb', 0);
  e.APIKey := '';
  e.KeyBroken := False;
  if ObjHas(o, 'api_key_enc') then
  begin
    if not SecretDecrypt(JStr(o, 'api_key_enc'), e.APIKey) then
    begin
      e.KeyBroken := True;
      e.APIKey := '';
    end;
  end
  else if ObjHas(o, 'api_key') then
    e.APIKey := JStr(o, 'api_key');
end;

function TExpertStore.TeamJSON(const t: TTeamCfg): TJSONObject;
var
  a: TJSONArray;
  m: TJSONObject;
  i: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('id', t.ID);
  Result.Add('name', t.Name);
  a := TJSONArray.Create;
  for i := 0 to High(t.Members) do
  begin
    m := TJSONObject.Create;
    m.Add('expert', t.Members[i].Expert);
    m.Add('phase', t.Members[i].Phase);
    if t.Members[i].Role <> '' then
      m.Add('role', t.Members[i].Role);
    a.Add(m);
  end;
  Result.Add('members', a);
  if t.PhaseGate then
    Result.Add('phase_gate', True);
  if t.Aggregate <> '' then
    Result.Add('aggregate', t.Aggregate);
    if t.DataPack <> nil then
      Result.Add('datapack', t.DataPack.Clone);
end;

procedure TExpertStore.TeamFromJSON(o: TJSONObject; var t: TTeamCfg);
var
  a: TJSONArray;
  i: Integer;
  mo, dp: TJSONObject;
begin
  t := NewTeam;
  t.ID := TrimU(JStr(o, 'id'));
  t.Name := TrimU(JStr(o, 'name'));
  if t.Name = '' then
    t.Name := t.ID;
  t.PhaseGate := JBool(o, 'phase_gate', True);
  t.Aggregate := JStr(o, 'aggregate');
  { datapack 是可选配置：只有需要预取数据的团队才写 }
  t.DataPack := nil;
  dp := JObj(o, 'datapack');
  if dp <> nil then
    t.DataPack := TJSONObject(dp.Clone);
  a := JArr(o, 'members');
  if a <> nil then
    for i := 0 to a.Count - 1 do
    begin
      if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
        Continue;
      mo := TJSONObject(a.Items[i]);
      SetLength(t.Members, Length(t.Members) + 1);
      t.Members[High(t.Members)] := NewTeamMember;
      t.Members[High(t.Members)].Expert := TrimU(JStr(mo, 'expert'));
      t.Members[High(t.Members)].Phase := JInt(mo, 'phase', 1);
      if t.Members[High(t.Members)].Phase < 1 then
        t.Members[High(t.Members)].Phase := 1;
      if t.Members[High(t.Members)].Phase > 9 then
        t.Members[High(t.Members)].Phase := 9;
      t.Members[High(t.Members)].Role := JStr(mo, 'role');
    end;
end;

function TExpertStore.ModeJSON: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('expert_mode', FMode.ExpertMode);
  Result.Add('team_mode', FMode.TeamMode);
  Result.Add('team_default', FMode.TeamDefault);
  Result.Add('member_timeout_sec', FMode.MemberTimeout);
  Result.Add('max_parallel', FMode.MaxParallel);
  Result.Add('result_mode', FMode.ResultMode);
end;

procedure TExpertStore.ModeFromJSON(o: TJSONObject);
begin
  FMode := NewMode;
  FMode.ExpertMode := TrimU(JStr(o, 'expert_mode'));
  FMode.TeamMode := JBool(o, 'team_mode', False);
  FMode.TeamDefault := TrimU(JStr(o, 'team_default'));
  FMode.MemberTimeout := JInt(o, 'member_timeout_sec', cxDefaultMemberTimeout);
  FMode.MaxParallel := JInt(o, 'max_parallel', cxDefaultMaxParallel);
  FMode.ResultMode := JStr(o, 'result_mode', 'digest');
end;

function TExpertStore.Load(out err: string): Boolean;
var
  a: TJSONArray;
  d: TJSONData;
  i: Integer;
  t: TExpertCfg;
  tm: TTeamCfg;
  seen: TStrArr;
  k: Integer;
begin
  Result := False;
  err := '';
  FExperts := nil;
  FTeams := nil;
  FMode := NewMode;

  if not EnsureLayout(err) then
    Exit;

  { --- 专家库 --- }
  if not ReadArrayFile(ExpertsPath, a, err) then
    Exit;
  try
    seen := nil;
    for i := 0 to a.Count - 1 do
    begin
      if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
        Continue;
      ExpertFromJSON(TJSONObject(a.Items[i]), t);
      if t.ID = '' then
        t.ID := MakeUniqueID(t.Name, seen);
      if t.ID = '' then
        Continue;
      if t.Name = '' then
        t.Name := t.ID;
      SetLength(FExperts, Length(FExperts) + 1);
      FExperts[High(FExperts)] := t;
      SetLength(seen, Length(seen) + 1);
      seen[High(seen)] := t.ID;
    end;
  finally
    a.Free;
  end;

  { --- 团队库 --- }
  if not ReadArrayFile(TeamsPath, a, err) then
    Exit;
  try
    seen := nil;
    for i := 0 to a.Count - 1 do
    begin
      if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
        Continue;
      TeamFromJSON(TJSONObject(a.Items[i]), tm);
      if tm.ID = '' then
        tm.ID := MakeUniqueID(tm.Name, seen);
      if tm.ID = '' then
        Continue;
      if tm.Name = '' then
        tm.Name := tm.ID;
      SetLength(FTeams, Length(FTeams) + 1);
      FTeams[High(FTeams)] := tm;
      SetLength(seen, Length(seen) + 1);
      seen[High(seen)] := tm.ID;
    end;
  finally
    a.Free;
  end;

  { --- 模式 --- }
  if FileExistsU(ModePath) then
  begin
    d := JSONTryParse(ReadFileText(ModePath));
    if (d <> nil) and (d.JSONType = jtObject) then
      try
        ModeFromJSON(TJSONObject(d));
      finally
        d.Free;
      end
    else
    begin
      if d <> nil then
        d.Free;
      AddNote('mode.json 不是合法 JSON，已按默认值处理');
      FMode := NewMode;
    end;
  end;

  { 悬空引用只提示不改（用户可能正要新建那个专家）}
  for i := 0 to High(FTeams) do
    for k := 0 to High(FTeams[i].Members) do
      if (FTeams[i].Members[k].Expert <> '') and
         (ExpertIndex(FTeams[i].Members[k].Expert) < 0) then
        AddNote(Format('团队「%s」的成员指向不存在的专家「%s」',
          [FTeams[i].Name, FTeams[i].Members[k].Expert]));

  NormMode;
  FDirty := False;
  Result := True;
end;

function TExpertStore.Save(out err: string): Boolean;
var
  a: TJSONArray;
  i: Integer;
  txt, e2, t2: string;
begin
  Result := False;
  err := '';
  if not EnsureLayout(err) then
    Exit;

  a := TJSONArray.Create;
  try
    for i := 0 to High(FExperts) do
      a.Add(ExpertJSON(FExperts[i]));
    txt := PrettyJSON(a);
  finally
    a.Free;
  end;
  if not WriteFileText(ExpertsPath, txt + #13#10) then
  begin
    err := '写入失败：' + ExpertsPath;
    Exit;
  end;

  a := TJSONArray.Create;
  try
    for i := 0 to High(FTeams) do
      a.Add(TeamJSON(FTeams[i]));
    txt := PrettyJSON(a);
  finally
    a.Free;
  end;
  if not WriteFileText(TeamsPath, txt + #13#10) then
  begin
    err := '写入失败：' + TeamsPath;
    Exit;
  end;

  if not SaveMode(err) then
    Exit;

  { 每个专家 / 团队各建一个文件夹：brief.md / system.md / notes.md /
    overrides.json / plan.md / members.json，以及各自的 runs 与 out 子目录。
    单个目录失败不整体失败 —— 配置已经写好了，目录只是副作用，
    失败原因记进 Notes（界面会显示）。 }
  for i := 0 to High(FExperts) do
  begin
    e2 := '';
    if not SyncExpertDir(FExperts[i], e2) then
      AddNote(e2);
  end;
  for i := 0 to High(FTeams) do
  begin
    t2 := '';
    if not SyncTeamDir(FTeams[i], t2) then
      AddNote(t2);
  end;

  FDirty := False;
  Result := True;
end;

function TExpertStore.SaveMode(out err: string): Boolean;
var
  o: TJSONObject;
  txt: string;
begin
  Result := False;
  err := '';
  NormMode;
  if not EnsureDir(FDir) then
  begin
    err := '无法创建配置目录：' + FDir;
    Exit;
  end;
  o := ModeJSON;
  try
    txt := PrettyJSON(o);
  finally
    o.Free;
  end;
  if not WriteFileText(ModePath, txt + #13#10) then
  begin
    err := '写入失败：' + ModePath;
    Exit;
  end;
  Result := True;
end;

function TExpertStore.SetTeamModeTo(b: Boolean; out err: string): Boolean;
var
  m: TModeCfg;
  cfgPath: string;
  d: TJSONData;
  o: TJSONObject;
  txt: string;
begin
  Result := False;
  err := '';
  m := Mode;
  if m.TeamMode = b then
  begin
    Result := True;
    Exit;
  end;
  m.TeamMode := b;
  Mode := m;
  if not SaveMode(err) then
    Exit;

  { 再同步主配置。它不一定存在（跑测试时的临时根就没有），
    不存在就只写 mode.json —— 那时也没有工具层要挂。 }
  cfgPath := PathJoin(ExtractFileDir(FDir), cxMainCfgName);
  if not FileExistsU(cfgPath) then
  begin
    Result := True;
    Exit;
  end;

  d := JSONTryParse(ReadFileText(cfgPath));
  if (d = nil) or (d.JSONType <> jtObject) then
  begin
    if d <> nil then
      d.Free;
    err := '主配置不是合法 JSON，team_mode 未同步：' + cfgPath;
    Exit;
  end;
  o := TJSONObject(d);
  try
    { fpjson 没给「原地改布尔」的简便写法：先删再按值加。
      直接加同名键会得到重复键，读的时候取哪一个是不确定的。 }
    o.Delete('team_mode');
    o.Add('team_mode', b);
    txt := PrettyJSON(o);
  finally
    o.Free;
  end;
  if not WriteFileText(cfgPath, txt + #13#10) then
  begin
    err := '写入主配置失败：' + cfgPath;
    Exit;
  end;
  Result := True;
end;

function TExpertStore.ExportReadme(out err: string): Boolean;
var
  sl: TStringList;
  i, k: Integer;
  e: TExpertCfg;
  t: TTeamCfg;
begin
  Result := False;
  err := '';
  sl := TStringList.Create;
  try
    sl.WriteBOM := True;                       // 记事本直接打开不乱码
    sl.Add('# 专家库 / 团队编排（自动生成）');
    sl.Add('');
    sl.Add('本文件由程序生成，不要手改。改配置请改同目录的 ' +
      cxExpertsFile + ' / ' + cxTeamsFile + '，或在界面里编辑。');
    sl.Add('');
    sl.Add('生成时间：' + NowStamp);
    sl.Add('');
    sl.Add('## 当前模式');
    sl.Add('');
    sl.Add('- 专家模式：' + IfStr(TrimU(FMode.ExpertMode) = '', '普通模式',
      ExpertNameOf(FMode.ExpertMode)));
    sl.Add('- 团队模式：' + IfStr(FMode.TeamMode, '已开启', '已关闭'));
    sl.Add('- 默认团队：' + IfStr(TrimU(FMode.TeamDefault) = '', '（未指定）',
      FMode.TeamDefault));
    sl.Add('- 单成员超时：' + IntToStr(FMode.MemberTimeout) + ' 秒');
    sl.Add('- 并行上限：' + IntToStr(FMode.MaxParallel));
    sl.Add('- 结果模式：' + FMode.ResultMode);
    sl.Add('');
    sl.Add('## 专家（' + IntToStr(Length(FExperts)) + ' 个）');
    sl.Add('');
    if Length(FExperts) = 0 then
      sl.Add('（空）');
    for i := 0 to High(FExperts) do
    begin
      e := FExperts[i];
      sl.Add(Format('### %s  `%s`', [e.Name, e.ID]));
      sl.Add('');
      sl.Add('- 职责：' + IfStr(TrimU(e.Brief) = '', '（未填写）', e.Brief));
      if Length(e.Skills) > 0 then
        sl.Add('- 技能：' + JoinStr(e.Skills, '、'));
      if Length(e.Tools) > 0 then
        sl.Add('- 工具：' + JoinStr(e.Tools, '、'));
      sl.Add('- 模型：' + IfStr(TrimU(e.Model) = '', '继承主引擎', e.Model));
      sl.Add('- 只读：' + IfStr(e.ReadOnly, '是', '否'));
      if e.KeyBroken then
        sl.Add('- 注意：API Key 密文在这台机器上解不开（配置从别处拷来的）');
      sl.Add('');
    end;
    sl.Add('## 团队（' + IntToStr(Length(FTeams)) + ' 个）');
    sl.Add('');
    if Length(FTeams) = 0 then
      sl.Add('（空）');
    for i := 0 to High(FTeams) do
    begin
      t := FTeams[i];
      sl.Add(Format('### %s  `%s`', [t.Name, t.ID]));
      sl.Add('');
      sl.Add('- 阶段门：' + IfStr(t.PhaseGate, '开', '关'));
      sl.Add('');
      sl.Add('| 阶段 | 成员 | 专家 ID | 角色 |');
      sl.Add('|---|---|---|---|');
      for k := 0 to High(t.Members) do
        sl.Add(Format('| %d | %s | `%s` | %s |',
          [t.Members[k].Phase, ExpertNameOf(t.Members[k].Expert),
           t.Members[k].Expert,
           IfStr(TrimU(t.Members[k].Role) = '', '-', t.Members[k].Role)]));
      sl.Add('');
      if TrimU(t.Aggregate) <> '' then
      begin
        sl.Add('- 汇总规范：' + t.Aggregate);
        sl.Add('');
      end;
    end;
    Result := WriteFileText(PathOf(cxReadmeFile), sl.Text);
  finally
    sl.Free;
  end;
  if not Result then
    err := '写入失败：' + PathOf(cxReadmeFile);
end;

function TExpertStore.SeedFromSubAgents(const mainCfgPath: string;
  out added: Integer; out err: string): Boolean;
var
  d: TJSONData;
  o: TJSONObject;
  a: TJSONArray;
  i, k: Integer;
  sub: TJSONObject;
  e: TExpertCfg;
  t: TTeamCfg;
  ids: TStrArr;
  nm: string;
begin
  Result := False;
  added := 0;
  err := '';
  if Length(FExperts) > 0 then
  begin
    Result := True;                 // 已经搬过，幂等
    Exit;
  end;
  if not FileExistsU(mainCfgPath) then
  begin
    Result := True;                 // 没有主配置也不算错
    Exit;
  end;

  d := JSONTryParse(ReadFileText(mainCfgPath));
  if (d = nil) or (d.JSONType <> jtObject) then
  begin
    if d <> nil then
      d.Free;
    err := '主配置不是合法 JSON：' + mainCfgPath;
    Exit;
  end;

  o := TJSONObject(d);
  try
    a := JArr(o, 'subagents');
    if a <> nil then
    begin
      ids := nil;
      for i := 0 to a.Count - 1 do
      begin
        if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
          Continue;
        sub := TJSONObject(a.Items[i]);
        nm := TrimU(JStr(sub, 'name'));
        if nm = '' then
          Continue;
        e := NewExpert;
        e.Name := nm;
        e.ID := MakeUniqueID(nm, ids);
        e.System := JStr(sub, 'system');
        e.Skills := StrArrFrom(JArr(sub, 'skills'));
        e.Model := JStr(sub, 'model');
        e.BaseURL := JStr(sub, 'base_url');
        e.ReadOnly := JBool(sub, 'read_only', False);
        if ObjHas(sub, 'api_key_enc') then
        begin
          if not SecretDecrypt(JStr(sub, 'api_key_enc'), e.APIKey) then
          begin
            e.KeyBroken := True;
            e.APIKey := '';
          end;
        end
        else if ObjHas(sub, 'api_key') then
          e.APIKey := JStr(sub, 'api_key');

        SetLength(FExperts, Length(FExperts) + 1);
        FExperts[High(FExperts)] := e;
        SetLength(ids, Length(ids) + 1);
        ids[High(ids)] := e.ID;
        Inc(added);
      end;

      { 有搬过来的就顺手组一个默认团队（全部放阶段 1 = 全并行）}
      if added > 0 then
      begin
        t := NewTeam;
        t.ID := 'default';
        t.Name := '默认团队';
        t.PhaseGate := True;
        SetLength(t.Members, added);
        for k := 0 to added - 1 do
        begin
          t.Members[k] := NewTeamMember;
          t.Members[k].Expert := FExperts[k].ID;
          t.Members[k].Phase := 1;
        end;
        SetLength(FTeams, Length(FTeams) + 1);
        FTeams[High(FTeams)] := t;
      end;
    end;

    { team_mode 开关也带过来：老配置开着团队模式，迁移后不该变成关 }
    if JBool(o, 'team_mode', False) then
      FMode.TeamMode := True;
    if (Length(FTeams) > 0) and (TrimU(FMode.TeamDefault) = '') then
      FMode.TeamDefault := FTeams[0].ID;
  finally
    o.Free;
  end;

  if added > 0 then
    AddNote(Format('已从旧配置的 subagents 迁移 %d 个专家（原 subagents 未改动）',
      [added]));
  FDirty := added > 0;
  Result := True;
end;

function TExpertStore.ExpertCount: Integer;
begin
  Result := Length(FExperts);
end;

function TExpertStore.TeamCount: Integer;
begin
  Result := Length(FTeams);
end;

function TExpertStore.ExpertAt(i: Integer): TExpertCfg;
begin
  if (i >= 0) and (i < Length(FExperts)) then
    Result := FExperts[i]
  else
    Result := NewExpert;
end;

function TExpertStore.TeamAt(i: Integer): TTeamCfg;
begin
  if (i >= 0) and (i < Length(FTeams)) then
    Result := FTeams[i]
  else
    Result := NewTeam;
end;

function TExpertStore.ExpertIndex(const id: string): Integer;
var
  i: Integer;
  t: string;
begin
  Result := -1;
  t := TrimU(id);
  if t = '' then
    Exit;
  for i := 0 to High(FExperts) do
    if SameText(FExperts[i].ID, t) then
      Exit(i);
end;

function TExpertStore.TeamIndex(const id: string): Integer;
var
  i: Integer;
  t: string;
begin
  Result := -1;
  t := TrimU(id);
  if t = '' then
    Exit;
  for i := 0 to High(FTeams) do
    if SameText(FTeams[i].ID, t) then
      Exit(i);
end;

function TExpertStore.ExpertById(const id: string): TExpertCfg;
var
  i: Integer;
begin
  i := ExpertIndex(id);
  if i < 0 then
    Result := NewExpert
  else
    Result := FExperts[i];
end;

function TExpertStore.TeamById(const id: string): TTeamCfg;
var
  i: Integer;
begin
  i := TeamIndex(id);
  if i < 0 then
    Result := NewTeam
  else
    Result := FTeams[i];
end;

function TExpertStore.HasExpert(const id: string): Boolean;
begin
  Result := ExpertIndex(id) >= 0;
end;

function TExpertStore.ExpertNameOf(const id: string): string;
var
  i: Integer;
begin
  i := ExpertIndex(id);
  if i < 0 then
    Result := TrimU(id)
  else
    Result := FExperts[i].Name;
end;

function TExpertStore.ExpertBriefOf(const id: string): string;
var
  i: Integer;
begin
  i := ExpertIndex(id);
  if i < 0 then
    Result := ''
  else
    Result := FExperts[i].Brief;
end;

function TExpertStore.ExpertIDs: TStrArr;
var
  i: Integer;
begin
  SetLength(Result, Length(FExperts));
  for i := 0 to High(FExperts) do
    Result[i] := FExperts[i].ID;
end;

function TExpertStore.TeamIDs: TStrArr;
var
  i: Integer;
begin
  SetLength(Result, Length(FTeams));
  for i := 0 to High(FTeams) do
    Result[i] := FTeams[i].ID;
end;

function TExpertStore.ExpertNames: TStrArr;
var
  i: Integer;
begin
  SetLength(Result, Length(FExperts));
  for i := 0 to High(FExperts) do
    Result[i] := FExperts[i].Name;
end;

function TExpertStore.TeamNames: TStrArr;
var
  i: Integer;
begin
  SetLength(Result, Length(FTeams));
  for i := 0 to High(FTeams) do
    Result[i] := FTeams[i].Name;
end;

function TExpertStore.AddExpert(const e: TExpertCfg): Integer;
var
  ids: TStrArr;
  n: TExpertCfg;
begin
  ids := ExpertIDs;
  n := e;
  if TrimU(n.ID) = '' then
    n.ID := MakeUniqueID(n.Name, ids);
  { ID 撞了也重排：界面里新建时同名会走到这里 }
  if ArrHasText(ids, n.ID) then
    n.ID := MakeUniqueID(n.ID, ids);
  if TrimU(n.Name) = '' then
    n.Name := n.ID;
  SetLength(FExperts, Length(FExperts) + 1);
  FExperts[High(FExperts)] := n;
  Result := High(FExperts);
  FDirty := True;
end;

function TExpertStore.SetExpert(i: Integer; const e: TExpertCfg): Boolean;
var
  k: Integer;
begin
  Result := False;
  if (i < 0) or (i >= Length(FExperts)) then
    Exit;
  { 改了 ID 就要防撞：撞了则拒绝，让界面提示用户换一个 }
  if not SameText(FExperts[i].ID, e.ID) then
    for k := 0 to High(FExperts) do
      if (k <> i) and SameText(FExperts[k].ID, e.ID) then
        Exit;
  FExperts[i] := e;
  FDirty := True;
  Result := True;
end;

function TExpertStore.DelExpert(i: Integer): Boolean;
var
  id: string;
  k: Integer;
begin
  Result := False;
  if (i < 0) or (i >= Length(FExperts)) then
    Exit;
  id := FExperts[i].ID;
  for k := i to High(FExperts) - 1 do
    FExperts[k] := FExperts[k + 1];
  SetLength(FExperts, Length(FExperts) - 1);
  PurgeExpertRefs(id);
  if SameText(FMode.ExpertMode, id) then
  begin
    FMode.ExpertMode := '';
    AddNote('当前专家模式引用的专家已删除，已退回普通模式');
  end;
  FDirty := True;
  Result := True;
end;

function TExpertStore.AddTeam(const t: TTeamCfg): Integer;
var
  ids: TStrArr;
  n: TTeamCfg;
begin
  ids := TeamIDs;
  n := t;
  if TrimU(n.ID) = '' then
    n.ID := MakeUniqueID(n.Name, ids);
  if ArrHasText(ids, n.ID) then
    n.ID := MakeUniqueID(n.ID, ids);
  if TrimU(n.Name) = '' then
    n.Name := n.ID;
  SetLength(FTeams, Length(FTeams) + 1);
  FTeams[High(FTeams)] := n;
  Result := High(FTeams);
  FDirty := True;
end;

function TExpertStore.SetTeam(i: Integer; const t: TTeamCfg): Boolean;
var
  k: Integer;
begin
  Result := False;
  if (i < 0) or (i >= Length(FTeams)) then
    Exit;
  if not SameText(FTeams[i].ID, t.ID) then
    for k := 0 to High(FTeams) do
      if (k <> i) and SameText(FTeams[k].ID, t.ID) then
        Exit;
  FTeams[i] := t;
  FDirty := True;
  Result := True;
end;

function TExpertStore.DelTeam(i: Integer): Boolean;
var
  id: string;
  k: Integer;
begin
  Result := False;
  if (i < 0) or (i >= Length(FTeams)) then
    Exit;
  id := FTeams[i].ID;
  for k := i to High(FTeams) - 1 do
    FTeams[k] := FTeams[k + 1];
  SetLength(FTeams, Length(FTeams) - 1);
  if SameText(FMode.TeamDefault, id) then
  begin
    FMode.TeamDefault := '';
    AddNote('默认团队已删除，已清除引用');
  end;
  FDirty := True;
  Result := True;
end;

procedure TExpertStore.PurgeExpertRefs(const expertID: string);
var
  i, k, n: Integer;
  nm: string;
begin
  if TrimU(expertID) = '' then
    Exit;
  nm := ExpertNameOf(expertID);
  for i := 0 to High(FTeams) do
  begin
    n := 0;
    for k := 0 to High(FTeams[i].Members) do
      if not SameText(FTeams[i].Members[k].Expert, expertID) then
      begin
        if n <> k then
          FTeams[i].Members[n] := FTeams[i].Members[k];
        Inc(n);
      end;
    if n <> Length(FTeams[i].Members) then
    begin
      SetLength(FTeams[i].Members, n);
      AddNote(Format('团队「%s」里已移除被删掉的专家「%s」',
        [FTeams[i].Name, nm]));
    end;
  end;
end;

function TExpertStore.PhasesOf(const t: TTeamCfg): TIntArr;
var
  i, j, n, cur: Integer;
  seen: Boolean;
begin
  SetLength(Result, 0);
  for i := 0 to High(t.Members) do
  begin
    seen := False;
    for j := 0 to High(Result) do
      if Result[j] = t.Members[i].Phase then
      begin
        seen := True;
        Break;
      end;
    if seen then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := t.Members[i].Phase;
  end;
  { 插入排序：阶段号集合很小（<=9），不值得调 SysUtils 的排序 }
  for i := 1 to High(Result) do
  begin
    cur := Result[i];
    j := i - 1;
    while (j >= 0) and (Result[j] > cur) do
    begin
      Result[j + 1] := Result[j];
      Dec(j);
    end;
    Result[j + 1] := cur;
  end;
end;

function TExpertStore.SanitizeTeam(const t: TTeamCfg;
  out err: string): TTeamCfg;
var
  i, n: Integer;
begin
  Result := t;
  err := '';
  n := 0;
  for i := 0 to High(Result.Members) do
  begin
    if TrimU(Result.Members[i].Expert) = '' then
      Continue;
    if Result.Members[i].Phase < 1 then
      Result.Members[i].Phase := 1;
    if Result.Members[i].Phase > 9 then
      Result.Members[i].Phase := 9;
    if n <> i then
      Result.Members[n] := Result.Members[i];
    Inc(n);
  end;
  if n <> Length(Result.Members) then
    SetLength(Result.Members, n);
  if n > cxMaxTeamMembers then
  begin
    SetLength(Result.Members, cxMaxTeamMembers);
    err := Format('成员超过上限，已保留前 %d 个', [cxMaxTeamMembers]);
  end;
end;

function TExpertStore.TeamUsable(const id: string; out why: string): Boolean;
var
  t: TTeamCfg;
  i: Integer;
begin
  why := '';
  t := TeamById(id);
  if t.ID = '' then
  begin
    why := '团队不存在';
    Exit(False);
  end;
  if Length(t.Members) = 0 then
  begin
    why := '团队没有成员';
    Exit(False);
  end;
  if Length(t.Members) > cxMaxTeamMembers then
  begin
    why := Format('成员过多（%d > %d）', [Length(t.Members), cxMaxTeamMembers]);
    Exit(False);
  end;
  for i := 0 to High(t.Members) do
    if not HasExpert(t.Members[i].Expert) then
    begin
      why := '成员指向不存在的专家：' + t.Members[i].Expert;
      Exit(False);
    end;
  Result := True;
end;

function TExpertStore.NewRunID: string;
begin
  Result := FormatDateTime('yyyymmdd-hhnnss', Now) + '-' +
    LowerCase(IntToHex(Random($10000), 4));
end;

function TExpertStore.SaveRun(const log: TRunLog; out err: string): Boolean;
var
  o: TJSONObject;
  ma, ea: TJSONArray;
  m, e: TJSONObject;
  i: Integer;
  path: string;
begin
  Result := False;
  err := '';
  if not EnsureDir(RunDir) then
  begin
    err := '无法创建运行记录目录：' + RunDir;
    Exit;
  end;
  o := TJSONObject.Create;
  try
    o.Add('id', log.ID);
    o.Add('team_id', log.TeamID);
    o.Add('team_name', log.TeamName);
    o.Add('task', log.Task);
    o.Add('started', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', log.Started));
    if log.Finished > 0 then
      o.Add('finished', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', log.Finished));
    o.Add('simulated', log.Simulated);

    ma := TJSONArray.Create;
    for i := 0 to High(log.Members) do
    begin
      m := TJSONObject.Create;
      m.Add('id', log.Members[i].ID);
      m.Add('name', log.Members[i].Name);
      m.Add('phase', log.Members[i].Phase);
      m.Add('state', StateKey(log.Members[i].State));
      m.Add('chars', log.Members[i].Chars);
      m.Add('elapsed_ms', log.Members[i].ElapsedMs);
      if log.Members[i].ErrMsg <> '' then
        m.Add('error', log.Members[i].ErrMsg);
      if log.Members[i].OutFile <> '' then
        m.Add('out_file', log.Members[i].OutFile);
      ma.Add(m);
    end;
    o.Add('members', ma);

    ea := TJSONArray.Create;
    for i := 0 to High(log.Events) do
    begin
      e := TJSONObject.Create;
      e.Add('at', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss.zzz', log.Events[i].At));
      e.Add('kind', StepKey(log.Events[i].Kind));
      e.Add('phase', log.Events[i].Phase);
      if log.Events[i].MemberID <> '' then
        e.Add('member_id', log.Events[i].MemberID);
      if log.Events[i].MemberName <> '' then
        e.Add('member_name', log.Events[i].MemberName);
      e.Add('text', log.Events[i].Text);
      e.Add('elapsed_ms', log.Events[i].ElapsedMs);
      ea.Add(e);
    end;
    o.Add('events', ea);
    o.Add('summary', log.Summary);

    { 按团队分目录：几百次执行后仍能一眼找到是哪支队跑的。
      log.TeamID 为空的（老记录/手工构造）退回全局 runs。 }
    if TrimU(log.TeamID) <> '' then
      path := PathJoin(TeamRunsDir(log.TeamID), log.ID + '.json')
    else
      path := PathJoin(RunDir, log.ID + '.json');
    EnsureDir(ExtractFileDir(path));
    Result := WriteFileText(path, PrettyJSON(o) + #13#10);
    if not Result then
      err := '写入失败：' + path;
  finally
    o.Free;
  end;
end;

function TExpertStore.LoadRun(const path: string; out log: TRunLog;
  out err: string): Boolean;
var
  d: TJSONData;
  o: TJSONObject;
  a: TJSONArray;
  i: Integer;
  mo: TJSONObject;
begin
  Result := False;
  err := '';
  log := NewRunLog;
  if not FileExistsU(path) then
  begin
    err := '文件不存在：' + path;
    Exit;
  end;
  d := JSONTryParse(ReadFileText(path));
  if (d = nil) or (d.JSONType <> jtObject) then
  begin
    if d <> nil then
      d.Free;
    err := '不是合法 JSON：' + path;
    Exit;
  end;
  o := TJSONObject(d);
  try
    log.ID := JStr(o, 'id', ExtractFileName(path));
    log.TeamID := JStr(o, 'team_id');
    log.TeamName := JStr(o, 'team_name');
    log.Task := JStr(o, 'task');
    log.Simulated := JBool(o, 'simulated', False);
    log.Summary := JStr(o, 'summary');

    a := JArr(o, 'members');
    if a <> nil then
      for i := 0 to a.Count - 1 do
      begin
        if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
          Continue;
        mo := TJSONObject(a.Items[i]);
        SetLength(log.Members, Length(log.Members) + 1);
        with log.Members[High(log.Members)] do
        begin
          ID := JStr(mo, 'id');
          Name := JStr(mo, 'name');
          Phase := JInt(mo, 'phase', 1);
          State := StateOfKey(JStr(mo, 'state'));
          Chars := JInt(mo, 'chars', 0);
          ElapsedMs := JInt(mo, 'elapsed_ms', 0);
          ErrMsg := JStr(mo, 'error');
          OutFile := JStr(mo, 'out_file');
        end;
      end;

    a := JArr(o, 'events');
    if a <> nil then
      for i := 0 to a.Count - 1 do
      begin
        if (a.Items[i] = nil) or (a.Items[i].JSONType <> jtObject) then
          Continue;
        mo := TJSONObject(a.Items[i]);
        SetLength(log.Events, Length(log.Events) + 1);
        with log.Events[High(log.Events)] do
        begin
          At := 0;
          Kind := StepOfKey(JStr(mo, 'kind'));
          Phase := JInt(mo, 'phase', 0);
          MemberID := JStr(mo, 'member_id');
          MemberName := JStr(mo, 'member_name');
          Text := JStr(mo, 'text');
          ElapsedMs := JInt(mo, 'elapsed_ms', 0);
        end;
      end;
  finally
    o.Free;
  end;
  Result := True;
end;

function TExpertStore.ListRuns: TStrArr;
var
  arr: TDirEntryArr;
  i, n, p, q: Integer;
  tmp: string;
  dirs: TStrArr;
  d: Integer;

  procedure ScanDir(const dir: string);
  var
    a2: TDirEntryArr;
    k: Integer;
  begin
    if not DirExistsU(dir) then
      Exit;
    a2 := ListDir(dir, False);
    for k := 0 to High(a2) do
      if (not a2[k].IsDir) and SameText(ExtractFileExt(a2[k].Name), '.json') then
      begin
        SetLength(Result, n + 1);
        Result[n] := a2[k].FullPath;
        Inc(n);
      end;
  end;

begin
  SetLength(Result, 0);
  n := 0;
  { 全局 runs 与各团队自己的 runs /teams/<id>/runs 都扫一遍：
    老记录在全局，新记录按团队分开，两边都要能列出来。 }
  ScanDir(RunDir);
  dirs := SortedDirNames(TeamsSubDir, True);
  for d := 0 to High(dirs) do
    ScanDir(PathJoin(PathJoin(TeamsSubDir, dirs[d]), 'runs'));
  { 新的在前：文件名前缀是时间戳，倒序即可 }
  if n > 1 then
    for p := 0 to n - 2 do
      for q := 0 to n - 2 - p do
        if Result[q] < Result[q + 1] then
        begin
          tmp := Result[q];
          Result[q] := Result[q + 1];
          Result[q + 1] := tmp;
        end;
end;

function TExpertStore.MarkdownOf(const log: TRunLog): string;
var
  sl: TStringList;
  i: Integer;
begin
  sl := TStringList.Create;
  try
    sl.Add('# 团队执行记录 ' + log.ID);
    sl.Add('');
    sl.Add('- 团队：' + log.TeamName + '（`' + log.TeamID + '`）');
    sl.Add('- 任务：' + log.Task);
    sl.Add('- 开始：' + FormatDateTime('yyyy-mm-dd hh:nn:ss', log.Started));
    if log.Finished > 0 then
      sl.Add('- 结束：' + FormatDateTime('yyyy-mm-dd hh:nn:ss', log.Finished));
    sl.Add('- 模式：' + IfStr(log.Simulated, '模拟', '真实'));
    sl.Add('');
    sl.Add('## 成员');
    sl.Add('');
    sl.Add('| 阶段 | 成员 | 状态 | 字数 | 耗时 |');
    sl.Add('|---|---|---|---|---|');
    for i := 0 to High(log.Members) do
      sl.Add(Format('| %d | %s | %s | %s | %s |',
        [log.Members[i].Phase, log.Members[i].Name,
         StateLabel(log.Members[i].State),
         IntToStr(log.Members[i].Chars),
         ShortDur(log.Members[i].ElapsedMs / 1000)]));
    sl.Add('');
    sl.Add('## 时间线');
    sl.Add('');
    for i := 0 to High(log.Events) do
      sl.Add(Format('- `+%s` **%s** %s',
        [ShortDur(log.Events[i].ElapsedMs / 1000),
         StepKey(log.Events[i].Kind), log.Events[i].Text]));
    sl.Add('');
    sl.Add('## 汇总');
    sl.Add('');
    sl.Add(log.Summary);
    Result := sl.Text;
  finally
    sl.Free;
  end;
end;


{ ============================ 每个专家 / 团队的独立文件夹 ============================ }

{ 目录名用「安全化的 ID」：ID 本身只允许 a-z0-9 与连字符（界面已校验），
  但手改 JSON 的人可能塞进斜杠或中文，这里再兜一层，否则会写到别处。 }
function DirNameOf(const id: string): string;
var
  s: string;
begin
  s := SafeFileName(TrimU(id));
  if s = '' then
    s := '_unknown';
  Result := s;
end;

function TExpertStore.ExpertDir(const expertID: string): string;
begin
  Result := PathJoin(ExpertsSubDir, DirNameOf(expertID));
end;

function TExpertStore.TeamDir(const teamID: string): string;
begin
  Result := PathJoin(TeamsSubDir, DirNameOf(teamID));
end;

function TExpertStore.TeamRunsDir(const teamID: string): string;
begin
  Result := PathJoin(TeamDir(teamID), 'runs');
end;

function TExpertStore.GetExpertsRoot: string;
begin
  Result := ExcludeTrailingPathDelimiter(FDir);
end;

function TExpertStore.TeamOutDir(const teamID: string): string;
begin
  Result := PathJoin(TeamDir(teamID), 'out');
end;

function TExpertStore.SyncExpertDir(const e: TExpertCfg; out err: string): Boolean;
var
  d: string;
  over: TJSONObject;
  skills, tools: TJSONArray;
  i: Integer;
begin
  Result := False;
  err := '';
  d := ExpertDir(e.ID);
  if not EnsureDir(d) then
  begin
    err := '无法创建专家目录：' + d;
    Exit;
  end;
  EnsureDir(PathJoin(d, 'out'));

  { brief.md：一句话职责 + 元信息。每次保存都重写（它是从配置生成的）。
    用户要写自己的东西请放 notes.md —— 那个不会被覆盖。 }
  WriteFileText(PathJoin(d, cxExpertBriefFile),
    '# ' + e.Name + #10 + #10 +
    '- ID: `' + e.ID + '`' + #10 +
    '- 一句话职责：' + IfStr(TrimU(e.Brief) = '', '（未填写）', e.Brief) + #10 +
    '- 模型：' + IfStr(TrimU(e.Model) = '', '继承主引擎', e.Model) + #10 +
    '- 只读：' + IfStr(e.ReadOnly, '是', '否') + #10 +
    '- 产出上限：' + IfStr(e.MaxOutputKB > 0, IntToStr(e.MaxOutputKB) + ' KB', '默认 32 KB') + #10 +
    #10 + '> 本文件由程序根据 experts.json 生成，手改会在下次保存时被覆盖。'#10 +
    '> 想写自己的说明请编辑同目录的 ' + cxExpertNotesFile + '。'#10);

  { system.md：角色提示。空则写内置模板，方便用户直接在这里改 }
  if TrimU(e.System) = '' then
    WriteFileText(PathJoin(d, cxExpertSystemFile), DefaultExpertSystem(e) + #10)
  else
    WriteFileText(PathJoin(d, cxExpertSystemFile), e.System + #10);

  { notes.md：只建一次，永不覆盖（用户的自由笔记区） }
  if not FileExistsU(PathJoin(d, cxExpertNotesFile)) then
    WriteFileText(PathJoin(d, cxExpertNotesFile),
      '# ' + e.Name + ' —— 备注'#10#10 +
      '这一区不会被程序覆盖，可以随手记这个专家的用法、坑、示例。'#10);

  { overrides.json：便于手改而不动 experts.json 的覆盖项 }
  over := TJSONObject.Create;
  try
    over.Add('id', e.ID);
    over.Add('name', e.Name);
    if e.Model <> '' then
      over.Add('model', e.Model);
    if e.BaseURL <> '' then
      over.Add('base_url', e.BaseURL);
    if e.ReadOnly then
      over.Add('read_only', True);
    if e.MaxOutputKB > 0 then
      over.Add('max_output_kb', e.MaxOutputKB);
    skills := TJSONArray.Create;
    for i := 0 to High(e.Skills) do
      skills.Add(e.Skills[i]);
    over.Add('skills', skills);
    tools := TJSONArray.Create;
    for i := 0 to High(e.Tools) do
      tools.Add(e.Tools[i]);
    over.Add('tools', tools);
    WriteFileText(PathJoin(d, cxExpertOverridesFile), PrettyJSON(over) + #10);
  finally
    over.Free;
  end;
  Result := True;
end;

function TExpertStore.SyncTeamDir(const t: TTeamCfg; out err: string): Boolean;
var
  d: string;
  sl: TStringList;
  mj: TJSONArray;
  mo: TJSONObject;
  i: Integer;
begin
  Result := False;
  err := '';
  d := TeamDir(t.ID);
  if not EnsureDir(d) then
  begin
    err := '无法创建团队目录：' + d;
    Exit;
  end;
  EnsureDir(TeamRunsDir(t.ID));
  EnsureDir(TeamOutDir(t.ID));

  { plan.md：人读的编排说明（阶段表 + 汇总规范），每次保存重写 }
  sl := TStringList.Create;
  try
    sl.WriteBOM := True;
    sl.Add('# ' + t.Name + ' —— 团队编排');
    sl.Add('');
    sl.Add('- ID：`' + t.ID + '`');
    sl.Add('- 阶段门：' + IfStr(t.PhaseGate, '开（前序失败则后续整段跳过）', '关'));
    sl.Add('- 成员数：' + IntToStr(Length(t.Members)));
    sl.Add('');
    sl.Add('| 阶段 | 成员 | 专家 ID | 角色 |');
    sl.Add('|---|---|---|---|');
    for i := 0 to High(t.Members) do
      sl.Add(Format('| %d | %s | `%s` | %s |',
        [t.Members[i].Phase, ExpertNameOf(t.Members[i].Expert),
         t.Members[i].Expert,
         IfStr(TrimU(t.Members[i].Role) = '', '-', t.Members[i].Role)]));
    sl.Add('');
    if TrimU(t.Aggregate) <> '' then
    begin
      sl.Add('## 汇总规范');
      sl.Add('');
      sl.Add(t.Aggregate);
      sl.Add('');
    end;
    sl.Add('> 本文件由程序生成，手改会在下次保存时被覆盖。');
    WriteFileText(PathJoin(d, cxTeamPlanFile), sl.Text);
  finally
    sl.Free;
  end;

  { members.json：与 teams.json 里这一条等价，单独放一份便于脚本消费 }
  mj := TJSONArray.Create;
  try
    for i := 0 to High(t.Members) do
    begin
      mo := TJSONObject.Create;
      mo.Add('expert', t.Members[i].Expert);
      mo.Add('phase', t.Members[i].Phase);
      mo.Add('role', t.Members[i].Role);
      mj.Add(mo);
    end;
    WriteFileText(PathJoin(d, cxTeamMembersFile), PrettyJSON(mj) + #10);
  finally
    mj.Free;
  end;
  Result := True;
end;

{ ============================ 单例 ============================ }

var
  GStore: TExpertStore = nil;
  GRoot: string = '';

function DefaultDataRoot: string;
begin
  Result := PathJoin(ExeDir, '.wzxp');
end;

function SharedExpertStore: TExpertStore;
var
  err: string;
  added: Integer;
begin
  if GStore = nil then
  begin
    if TrimU(GRoot) = '' then
      GRoot := DefaultDataRoot;
    GStore := TExpertStore.Create(GRoot);
    GStore.Load(err);
    { 首次：从主配置的 subagents 搬一次。搬完立刻存，别等用户去点保存。
      SeedFromSubAgents 的第三个出参是 added（搬了几个），第四个才是 err；
      少传一个参数会报 "Wrong number of parameters"。 }
    if GStore.ExpertCount = 0 then
    begin
      if GStore.SeedFromSubAgents(PathJoin(GRoot, 'wzxp.json'), added, err) then
        if GStore.ExpertCount > 0 then
          GStore.Save(err);
    end;
    GStore.ExportReadme(err);
  end;
  Result := GStore;
end;

procedure SetExpertStoreRoot(const dataRoot: string);
begin
  if GStore <> nil then
  begin
    GStore.Free;
    GStore := nil;
  end;
  GRoot := dataRoot;
end;

{ ============================ 提示词片段 ============================ }

function DefaultExpertSystem(const e: TExpertCfg): string;
begin
  Result := Format('你是「%s」，只负责一类事。', [e.Name]);
  if TrimU(e.Brief) <> '' then
    Result := Result + #10 + '职责边界：' + e.Brief;
  Result := Result + #10 +
    '只在这个职责范围内给结论。超出范围的需求，先说明这不在你的职责内，' +
    '再问是否切换专家或改用普通模式。' + #10 +
    '输出先说结论再说依据；拿不到的数据写「未覆盖」，不估算、不编造。' + #10 +
    '需要别的专长时不要自己越界扮演，交给团队模式派发，或建议用户切换专家。';
end;

function ExpertBoundaryNote(const e: TExpertCfg): string;
begin
  Result := #10#10 + '## 职责边界（这条不受上面的说明影响）'#10;
  if TrimU(e.Brief) <> '' then
    Result := Result + '- 你的职责只有一件事：' + TrimU(e.Brief) + '。'#10;
  Result := Result +
    '- 只为这一件事给结论。要求里混进了别的事，只做属于你的那部分，' +
    '其余的直接说「这不在我的职责内」，并建议改用对应专家或普通模式。'#10 +
    '- 不要为了完成请求去扮演别的角色：不写不属于你的成品、' +
    '不做不属于你的判断、不给不属于你的建议。'#10 +
    '- 拿不到依据就写「未确认」并说明缺什么，不估算、不编造、不凭印象猜。'#10 +
    '- 输出先说结论再说依据；材料里没有的信息不要补。'#10;
  if e.ReadOnly then
    Result := Result + '- 你只能读，不能改：不写文件、不执行会改系统的命令。'#10;
end;

function ExpertPromptBlock(store: TExpertStore; const expertID: string): string;
var
  e: TExpertCfg;
  s: string;
begin
  Result := '';
  if (store = nil) or (TrimU(expertID) = '') then
    Exit;
  e := store.ExpertById(expertID);
  if e.ID = '' then
    Exit;
  s := TrimU(e.System);
  if s = '' then
    s := DefaultExpertSystem(e);
  Result := #10#10 + '[EXPERT MODE]' + #10 +
    Format('本次对话以「%s」的身份进行。', [e.Name]) + #10 + s + #10;
  if Length(e.Skills) > 0 then
    Result := Result + '可用技能限于：' + JoinStr(e.Skills, '、') + '。'#10;
  if Length(e.Tools) > 0 then
    Result := Result + '可用工具限于：' + JoinStr(e.Tools, '、') + '。'#10;
  if e.ReadOnly then
    Result := Result + '本专家是只读的：不写文件、不执行会改系统的命令。'#10;
  { 边界约束放最后，压住前面可能被忽略的职责描述 }
  Result := Result + ExpertBoundaryNote(e);
end;

function ExpertOneLiners(store: TExpertStore; const onlyTeam: string): TStrArr;
var
  t: TTeamCfg;
  i, k: Integer;
  e: TExpertCfg;
  nm, br: string;
begin
  SetLength(Result, 0);
  if store = nil then
    Exit;
  t := store.TeamById(onlyTeam);
  if t.ID <> '' then
  begin
    { 只列这个团队的成员，按阶段排序 —— 模型挑人时看到的就是它该用的名单 }
    for k := 1 to 9 do
      for i := 0 to High(t.Members) do
        if t.Members[i].Phase = k then
        begin
          e := store.ExpertById(t.Members[i].Expert);
          if e.ID = '' then
            Continue;
          nm := e.Name;
          if TrimU(t.Members[i].Role) <> '' then
            nm := t.Members[i].Role;
          br := TrimU(e.Brief);
          if br = '' then
            br := '（未填写职责）';
          SetLength(Result, Length(Result) + 1);
          Result[High(Result)] := Format('- %s · %s · %s（阶段 %d）',
            [e.ID, nm, br, t.Members[i].Phase]);
        end;
  end
  else
  begin
    for i := 0 to store.ExpertCount - 1 do
    begin
      e := store.ExpertAt(i);
      br := TrimU(e.Brief);
      if br = '' then
        br := '（未填写职责）';
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Format('- %s · %s · %s', [e.ID, e.Name, br]);
    end;
  end;
end;

function TeamPromptBlock(store: TExpertStore; const teamID: string): string;
var
  tid: string;
  team: TTeamCfg;
  lines: TStrArr;
  ok: Boolean;
  why, s: string;
  i: Integer;
begin
  Result := '';
  if (store = nil) or (not store.Mode.TeamMode) then
    Exit;

  tid := TrimU(teamID);
  if tid = '' then
    tid := store.Mode.TeamDefault;

  s := #10#10 + '[TEAM MODE]' + #10 +
    '你是主理人，可以用 call_subagent / dispatch_tasks 把子任务派给成员。' +
    '成员是独立实例：看不到本对话历史、不共享上下文、一次性执行完就结束。' +
    '因此 task 必须完整自包含。' + #10;

  if tid <> '' then
  begin
    ok := store.TeamUsable(tid, why);
    team := store.TeamById(tid);
    if ok then
    begin
      s := s + Format('当前团队：%s（`%s`）', [team.Name, team.ID]) + #10;
      s := s + Format('阶段门：%s', [IfStr(team.PhaseGate,
        '开（前序未回传原文不得开工）', '关')]) + #10;
      lines := ExpertOneLiners(store, tid);
      if Length(lines) > 0 then
      begin
        s := s + '成员（可派发的专家）：' + #10;
        for i := 0 to High(lines) do
          s := s + lines[i] + #10;
      end;
      if TrimU(team.Aggregate) <> '' then
        s := s + '汇总规范：' + team.Aggregate + #10;
    end
    else
      s := s + Format('（团队「%s」当前不可用：%s。先按成员清单自行判断。）',
        [tid, why]) + #10;
  end
  else
  begin
    lines := ExpertOneLiners(store, '');
    if Length(lines) > 0 then
    begin
      s := s + '成员（可派发的专家）：' + #10;
      for i := 0 to High(lines) do
        s := s + lines[i] + #10;
    end;
  end;

  s := s + #10 +
    '什么时候开团（满足两条以上才值得）：' + #10 +
    '1) 有可并行的独立产出；2) 不同环节需要互相冲突的思维定式；' + #10 +
    '3) 单个上下文塞不下或规则会互相污染；4) 需要人工闸门。' + #10 +
    '什么时候不要开团：' + #10 +
    '- 一句话能答的，直接答，别启动团队。' + #10 +
    '- 只有一个专业环节，用专家模式或自己做完。' + #10 +
    '- 拿不到必要外部数据，停下来说缺什么，不要派成员去猜。' + #10 + #10 +
    '派发规则：' + #10 +
    '- 互不依赖就一次 dispatch_tasks 并行发出；连续多次 call_subagent 是串行的，慢一倍以上。' + #10 +
    '- 有依赖时把前一步结果全文写进下一步的 task，不要让下游自己脑补。' + #10 +
    '- 主理人不产出专业结论：只做拆阶段、调度、中转原文、验收汇总。' + #10 +
    '- 每个成员只派一件事，写清「输入是什么、要输出什么、不要做什么、什么算完成」。' + #10 + #10 +
    '汇总规则：' + #10 +
    '- 按「各自结论 → 冲突项 → 决策建议 → 未决项/缺口」四段汇总。' + #10 +
    '- 成员失败或超时，如实列出并说明影响，不要用自己补的内容顶上。' + #10 +
    '- 每阶段结束后用一句话说明谁做完、谁接手。' + #10;
  Result := s;
end;

function BuildDigest(const team: TTeamCfg; const log: TRunLog): string;
var
  sl: TStringList;
  i: Integer;
  nDone, nFail: Integer;
begin
  sl := TStringList.Create;
  try
    sl.Add('【成员结论】');
    nDone := 0;
    nFail := 0;
    for i := 0 to High(log.Members) do
    begin
      if log.Members[i].State = msDone then
      begin
        Inc(nDone);
        sl.Add(Format('- %s（阶段 %d）：已完成，%d 字，耗时 %s%s',
          [log.Members[i].Name, log.Members[i].Phase,
           log.Members[i].Chars,
           ShortDur(log.Members[i].ElapsedMs / 1000),
           IfStr(log.Members[i].OutFile = '', '',
             '，全文见 ' + log.Members[i].OutFile)]));
      end
      else if log.Members[i].State = msFailed then
      begin
        Inc(nFail);
        sl.Add(Format('- %s（阶段 %d）：失败 —— %s',
          [log.Members[i].Name, log.Members[i].Phase, log.Members[i].ErrMsg]));
      end
      else if log.Members[i].State = msTimeout then
      begin
        Inc(nFail);
        sl.Add(Format('- %s（阶段 %d）：超时', [log.Members[i].Name,
          log.Members[i].Phase]));
      end
      else if log.Members[i].State = msSkipped then
      begin
        Inc(nFail);
        sl.Add(Format('- %s（阶段 %d）：因阶段门未通过而跳过',
          [log.Members[i].Name, log.Members[i].Phase]));
      end;
    end;
    sl.Add('');
    sl.Add('【冲突项】');
    if nFail > 0 then
      sl.Add(Format('- 有 %d 个成员未产出结果，相关结论存在缺口，不能当作已覆盖。',
        [nFail]))
    else
      sl.Add('- 无');
    sl.Add('');
    sl.Add('【决策建议】');
    sl.Add('- 基于以上 ' + IntToStr(nDone) + ' 份成员结论给出；有分歧时以数据核对类成员为准。');
    sl.Add('');
    sl.Add('【未决项/缺口】');
    if nFail > 0 then
      sl.Add(Format('- %d 个成员未完成，需要补跑或换人。', [nFail]))
    else
      sl.Add('- 无');
    Result := sl.Text;
  finally
    sl.Free;
  end;
  if Length(Result) > cxDigestChars then
    Result := Copy(Result, 1, cxDigestChars) + '…（摘要已截断）';
end;

{ ============================ TTeamRun ============================ }

constructor TTeamRun.Create(store: TExpertStore; const teamID, task: string;
  simulated: Boolean);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FStore := store;
  FTeam := store.TeamById(teamID);
  FLog := NewRunLog;
  FLog.ID := store.NewRunID;
  FLog.TeamID := FTeam.ID;
  FLog.TeamName := FTeam.Name;
  FLog.Task := task;
  FLog.Started := Now;
  FLog.Simulated := simulated;
  FElapsed := 0;
  FCurPhase := 0;
  FDone := False;
  FInjectFail := False;
  FInjected := False;
  FGateOverride := FTeam.PhaseGate;

  BuildMembers;
  FPhases := store.PhasesOf(FTeam);
  SimulateDurations(task);

  Emit(rsPhase, '', '', Format('团队「%s」开始，任务：%s',
    [FTeam.Name, Copy(task, 1, 60)]));
end;

destructor TTeamRun.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TTeamRun.BuildMembers;
var
  i, k: Integer;
  e: TExpertCfg;
  nm: string;
begin
  FLog.Members := nil;
  for k := 1 to 9 do
    for i := 0 to High(FTeam.Members) do
      if FTeam.Members[i].Phase = k then
      begin
        e := FStore.ExpertById(FTeam.Members[i].Expert);
        if e.ID = '' then
          Continue;
        SetLength(FLog.Members, Length(FLog.Members) + 1);
        with FLog.Members[High(FLog.Members)] do
        begin
          ID := e.ID;
          nm := e.Name;
          if TrimU(FTeam.Members[i].Role) <> '' then
            nm := FTeam.Members[i].Role;
          Name := nm;
          Phase := k;
          State := msPending;
          Chars := 0;
          ElapsedMs := 0;
          StartedAt := 0;
          ErrMsg := '';
          OutFile := '';
        end;
      end;
end;

procedure TTeamRun.SimulateDurations(const task: string);
var
  i, k, h, span: Integer;
begin
  SetLength(FSimDur, Length(FLog.Members));
  SetLength(FSimStart, Length(FLog.Members));
  SetLength(FSimStep, Length(FLog.Members));
  span := cSimMaxMs - cSimMinMs;
  for i := 0 to High(FLog.Members) do
  begin
    h := 0;
    for k := 1 to Length(FLog.Members[i].ID) do
      h := (h * 31 + Ord(FLog.Members[i].ID[k])) and $FFFF;
    FSimDur[i] := cSimMinMs + (h mod span) + Length(task) * 8;
    FSimStep[i] := 0;
    { 不在阶段 1 的成员，开始时刻由阶段推进决定，初始 -1 }
    FSimStart[i] := -1;
  end;
end;

procedure TTeamRun.Emit(k: TRunStepKind; const memberID, memberName,
  text: string);
var
  ev: TRunEvent;
begin
  { **这里原来是个 `with FLog.Events[High(...)] do ... Text := text` 的坑**：
    记录里有同名字段 Text，`with` 打开作用域后 `Text := text` 变成了
    「字段 := 字段」的自赋值，参数永远进不去 —— 结果所有事件的 Text 都是空串，
    监控窗体的流程图与时间线只剩时间戳，看起来像「画布没画出内容」。
    因此这里不用 with，先填一个局部记录再整体写回。 }
  ev.At := Now;
  ev.Kind := k;
  ev.Phase := FCurPhase;
  ev.MemberID := memberID;
  ev.MemberName := memberName;
  ev.Text := text;
  ev.ElapsedMs := FElapsed;
  SetLength(FLog.Events, Length(FLog.Events) + 1);
  FLog.Events[High(FLog.Events)] := ev;
end;

function TTeamRun.MemberIndexOf(const expertID: string): Integer;
var
  i: Integer;
begin
  Result := -1;
  for i := 0 to High(FLog.Members) do
    if SameText(FLog.Members[i].ID, expertID) then
      Exit(i);
end;

function TTeamRun.PhaseComplete(phase: Integer): Boolean;
var
  i: Integer;
begin
  Result := True;
  for i := 0 to High(FLog.Members) do
    if FLog.Members[i].Phase = phase then
      if (FLog.Members[i].State = msPending) or
         (FLog.Members[i].State = msRunning) then
        Exit(False);
end;

function TTeamRun.PhaseFailed(phase: Integer): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to High(FLog.Members) do
    if FLog.Members[i].Phase = phase then
      if (FLog.Members[i].State = msFailed) or
         (FLog.Members[i].State = msTimeout) then
        Exit(True);
end;

function TTeamRun.PhaseIsParallel(phase: Integer): Boolean;
var
  i, n: Integer;
begin
  n := 0;
  for i := 0 to High(FLog.Members) do
    if FLog.Members[i].Phase = phase then
      Inc(n);
  Result := n > 1;
end;

function TTeamRun.PhaseIsLast(phase: Integer): Boolean;
begin
  Result := (Length(FPhases) = 0) or (phase >= FPhases[High(FPhases)]);
end;

procedure TTeamRun.Summarize;
begin
  EnterCriticalSection(FLock);
  try
    FLog.Summary := BuildDigest(FTeam, FLog);
    Emit(rsSummary, '', '', '汇总完成');
    FLog.Finished := Now;
    FDone := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TTeamRun.Advance(dtMs: Integer): Boolean;
var
  i, k, ci, prog, chars, stepNow, count0: Integer;
  startPhase, gateBlocked: Boolean;
begin
  EnterCriticalSection(FLock);
  try
  Result := False;
  if FDone then
    Exit;
  count0 := Length(FLog.Events);
  if dtMs > 0 then
    Inc(FElapsed, dtMs);

  if Length(FPhases) = 0 then
  begin
    Summarize;
    Exit(Length(FLog.Events) > count0);
  end;

  { 当前阶段 = 第一个还没跑完的阶段 }
  FCurPhase := FPhases[High(FPhases)];
  for k := 0 to High(FPhases) do
    if not PhaseComplete(FPhases[k]) then
    begin
      FCurPhase := FPhases[k];
      Break;
    end;

  { 阶段还没启动？ }
  startPhase := False;
  for i := 0 to High(FLog.Members) do
    if (FLog.Members[i].Phase = FCurPhase) and
       (FLog.Members[i].State = msPending) then
    begin
      startPhase := True;
      Break;
    end;

  if startPhase then
  begin
    { 阶段门：任一前序阶段有失败 → 本阶段整段跳过 }
    gateBlocked := False;
    if FGateOverride then
      for k := 0 to High(FPhases) do
        if FPhases[k] < FCurPhase then
          if PhaseFailed(FPhases[k]) then
            gateBlocked := True;

    if gateBlocked then
    begin
      for i := 0 to High(FLog.Members) do
        if FLog.Members[i].Phase = FCurPhase then
        begin
          FLog.Members[i].State := msSkipped;
          FLog.Members[i].ErrMsg := '阶段门未通过，跳过';
          Emit(rsFail, FLog.Members[i].ID, FLog.Members[i].Name,
            Format('%s：因前序阶段失败被阶段门跳过',
              [FLog.Members[i].Name]));
        end;
      Exit(Length(FLog.Events) > count0);
    end;

    Emit(rsPhase, '', '', Format('进入阶段 %d（%s）', [FCurPhase,
      IfStr(PhaseIsParallel(FCurPhase), '并行', '串行')]));
    for i := 0 to High(FLog.Members) do
      if (FLog.Members[i].Phase = FCurPhase) and
         (FLog.Members[i].State = msPending) then
      begin
        FLog.Members[i].State := msRunning;
        FSimStart[i] := FElapsed;
        FSimStep[i] := 0;
        Emit(rsStart, FLog.Members[i].ID, FLog.Members[i].Name,
          Format('起始 %s（阶段 %d）', [FLog.Members[i].Name, FCurPhase]));
      end;
    Exit(Length(FLog.Events) > count0);
  end;

  { 推进运行中的成员 }
  for i := 0 to High(FLog.Members) do
    if FLog.Members[i].State = msRunning then
    begin
      if (i > High(FSimStart)) or (FSimStart[i] < 0) then
        Continue;
      prog := FElapsed - FSimStart[i];
      if prog < 0 then
        prog := 0;
      FLog.Members[i].ElapsedMs := prog;

      if (FSimDur[i] > 0) and (prog >= FSimDur[i]) then
      begin
        { 完成。若注入了失败且还没注入过，让这一个失败 }
        if FInjectFail and (not FInjected) then
        begin
          FInjected := True;
          FLog.Members[i].State := msFailed;
          FLog.Members[i].ErrMsg := '模拟失败：接口返回 500（这是模拟注入，不是真错误）';
          FLog.Members[i].Chars := 0;
          Emit(rsFail, FLog.Members[i].ID, FLog.Members[i].Name,
            Format('%s 失败：%s', [FLog.Members[i].Name,
              FLog.Members[i].ErrMsg]));
        end
        else
        begin
          { 字数由成员 ID 的字符和决定，不能只用 Length —— 用长度会让
            「数据核对」「外部检索」这类等长名字算出同一个字数（实测全是 738）。
            按字符累加散列才有区分度，且同一成员每次不变。 }
          chars := 0;
          for ci := 1 to Length(FLog.Members[i].ID) do
            chars := (chars * 31 + Ord(FLog.Members[i].ID[ci])) and $7FFF;
          chars := 600 + (chars mod 2400);
          FLog.Members[i].State := msDone;
          FLog.Members[i].Chars := chars;
          { 路径与真实执行保持一致：out\<runID>\<阶段>-<专家>.md。
            模拟虽然不真写文件，但显示的路径要是真的会落在那种地方，
            否则用户顺着点过去会找不到。 }
          if TrimU(FLog.TeamID) <> '' then
            FLog.Members[i].OutFile :=
              PathJoin(PathJoin(FStore.TeamOutDir(FLog.TeamID), FLog.ID),
                FLog.Members[i].ID + '.md')
          else
            FLog.Members[i].OutFile := PathJoin(FStore.OutDir,
              FLog.ID + '.' + FLog.Members[i].ID + '.md');
          Emit(rsDone, FLog.Members[i].ID, FLog.Members[i].Name,
            Format('%s 完成：%d 字，耗时 %s', [FLog.Members[i].Name,
              chars, ShortDur(prog / 1000)]));
        end;
      end
      else if FSimDur[i] > 0 then
      begin
        { 未完成：按档位发 chunk }
        stepNow := (prog * cSimSteps) div FSimDur[i];
        if stepNow > cSimSteps then
          stepNow := cSimSteps;
        if stepNow > FSimStep[i] then
        begin
          FSimStep[i] := stepNow;
          Emit(rsChunk, FLog.Members[i].ID, FLog.Members[i].Name,
            Format('%s 进行中 %d%%', [FLog.Members[i].Name,
              (prog * 100) div FSimDur[i]]));
        end;
      end;
    end;

  { 本阶段全部完成 → 写闸门事件；最后一个阶段完成 → 汇总 }
  if PhaseComplete(FCurPhase) then
  begin
    if FGateOverride then
      Emit(rsGate, '', '', Format('阶段 %d 闸门：%s', [FCurPhase,
        IfStr(PhaseFailed(FCurPhase), '有成员未通过，后续阶段将被跳过',
          '全部通过')]));
    if PhaseIsLast(FCurPhase) then
      Summarize;
  end;

  Result := Length(FLog.Events) > count0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TTeamRun.SetRunning(const expertID: string);
var
  i: Integer;
begin
  EnterCriticalSection(FLock);
  try
    i := MemberIndexOf(expertID);
    if i < 0 then
      Exit;
    FLog.Members[i].State := msRunning;
    FLog.Members[i].StartedAt := Now;
    Emit(rsStart, FLog.Members[i].ID, FLog.Members[i].Name,
      Format('起始 %s', [FLog.Members[i].Name]));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TTeamRun.SetDone(const expertID: string; chars: Integer;
  elapsedMs: Integer; const outFile: string);
var
  i: Integer;
begin
  EnterCriticalSection(FLock);
  try
    i := MemberIndexOf(expertID);
    if i < 0 then
      Exit;
    FLog.Members[i].State := msDone;
    FLog.Members[i].Chars := chars;
    FLog.Members[i].ElapsedMs := elapsedMs;
    FLog.Members[i].OutFile := outFile;
    Emit(rsDone, FLog.Members[i].ID, FLog.Members[i].Name,
      Format('%s 完成：%d 字，耗时 %s', [FLog.Members[i].Name, chars,
        ShortDur(elapsedMs / 1000)]));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TTeamRun.SetFailed(const expertID: string; const errMsg: string);
var
  i: Integer;
begin
  EnterCriticalSection(FLock);
  try
    i := MemberIndexOf(expertID);
    if i < 0 then
      Exit;
    FLog.Members[i].State := msFailed;
    FLog.Members[i].ErrMsg := errMsg;
    Emit(rsFail, FLog.Members[i].ID, FLog.Members[i].Name,
      Format('%s 失败：%s', [FLog.Members[i].Name, errMsg]));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TTeamRun.GetElapsed: Integer;
var
  ms: Int64;
begin
  EnterCriticalSection(FLock);
  try
    if FLog.Simulated then
    begin
      Result := FElapsed;
      Exit;
    end;
    { 真跑：从开跑到现在。已经结束就用结束时间，免得计时器还在走。 }
    if FLog.Finished > 0 then
      ms := Round((FLog.Finished - FLog.Started) * MSecsPerDay)
    else
      ms := Round((Now - FLog.Started) * MSecsPerDay);
    if ms < 0 then
      ms := 0;
    if ms > High(Integer) then
      ms := High(Integer);
    Result := Integer(ms);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TTeamRun.Finished: Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := FDone;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TTeamRun.Snapshot: TRunLog;
begin
  EnterCriticalSection(FLock);
  try
    Result := FLog;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TTeamRun.EventsSince(sinceIdx: Integer;
  out fromIdx: Integer): TRunEventArr;
var
  i, n: Integer;
begin
  EnterCriticalSection(FLock);
  try
    fromIdx := Length(FLog.Events);
    SetLength(Result, 0);
    if sinceIdx < 0 then
      sinceIdx := 0;
    if sinceIdx >= Length(FLog.Events) then
      Exit;
    n := 0;
    SetLength(Result, Length(FLog.Events) - sinceIdx);
    for i := sinceIdx to High(FLog.Events) do
    begin
      Result[n] := FLog.Events[i];
      Inc(n);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

initialization
  Randomize;

end.