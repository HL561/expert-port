{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxtools;
{ 工具层。
   内置：shell / vbs / ps / python / node / read_file / write_file / list_dir /
         proc_list / reg_read / disk_usage / browser_* / use_skill / run_script /
         memory_* / memo_*
   vbs、ps、python、node 都是「本机实测到才注册」—— 系统里没有解释器就不摆这个工具，
   否则模型一调只会拿到「不是内部或外部命令」，白烧一轮。
   外部：mcp__<server>__<tool>（由 wxmcp 提供）
   每个会话有自己的一份 Registry（Clone），只共享记忆/技能/MCP/环境这些进程级资源。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, SyncObjs, fpjson, wxutil, wxjson, wxtypes, wxmemory, wxmemo,
  wxskills, wxwintools, wxsysenv, wxmcp, wxi18n, wxhttp, wxlog;

const
  maxMemoToolOutput = 30000;

type
  TToolInfo = record
    Name: string;
    Description: string;
    ReadOnly: Boolean;
  end;
  TToolInfoArr = array of TToolInfo;

  { 用户选择回调：模型调 ask_user 时由工具层调起。
    回调在**工作线程**里被调，实现方要自己 Synchronize 回主线程显示选择块
    并等到用户点完 —— 和 TApproveFn 的约束一样，绝不能在非主线程碰 LCL。
    返回 True = 用户选了（answer 为选中文本）；False = 取消/超时。 }
  TChoiceFn = function(const question: string; const options: TStrArr;
    out answer: string): Boolean of object;

  { 子 AGENT 调用：由 Hub 实现（按配置构造独立 provider / 技能子集跑一轮），
    工具层只负责转发。回调在**工作线程**里执行，实现方不要碰 LCL。 }
  TSubAgentFn = function(const name, task: string; out err: string): string of object;

  { dispatch_tasks 的取消钩子。

    为什么需要它：dispatch_tasks 是**一次工具调用**，里面 WaitFor 等所有
    成员线程。Agent 的 Stopped 标志只在「步与步之间」检查，卡在这个工具里
    时根本轮不到检查 —— 用户点「停止」后要等所有成员跑完才生效，
    十几分钟也停不下来。所以给工具层单独一条取消通路。

    ShouldCancel 由 Agent 注入（返回 True 表示用户已请求停止）。
    成员线程开跑前检查一次，等待循环每 100ms 检查一次。 }
  TShouldCancelFn = function: Boolean of object;

  { dispatch_tasks 的进度通知。
    在**工作线程**里被调用（主控线程在等 WaitFor，成员线程在跑），
    实现方必须自己把活搬回主线程，绝不能在这里碰 LCL 控件。
    idx/总数为 1 基；text 是给人看的一句话。 }
  TDispatchProgressFn = procedure(idx, total: Integer;
    const name, kind, text: string) of object;

  TRegistry = class
  private
    FLock: TCriticalSection;
    FWorkDir: string;
    FReadOnly: Boolean;
    FMem: TMemoryStore;
    FSkills: TSkillStore;
    FMCP: TMCPManager;
    FMemo: TMemoStore;
    FEnv: TSystemEnv;
    FPendImages: TStrArr;
    FChoiceFn: TChoiceFn;
    { 读取工具的额外白名单根目录。

      只给 WorkDir 做边界是不够的：团队成员要读上游产出，那些文件在
      数据根 \experts\teams\<ID>\out\<runID>\ 下面，而成员的工作目录
      通常是项目根 —— 两者完全可以不在同一棵树里（数据根允许配在别处）。
      实测过：单根方案会把合法的跨目录读取一并挡死，团队协作直接断掉。

      所以用「多根白名单」：工作目录 + 技能目录 + 宿主注入的额外根。 }
    FExtraReadRoots: TStrArr;
    { 是否启用读取路径边界。

      默认 False —— 主 Agent 不受限：用户让它读哪个文件就读哪个，
      那是用户自己的授权。只在「子 AGENT」上打开（NewMemberReg 里设 True），
      因为子 AGENT 跑起来没有审批关卡，提示词注入能让它读凭据再回传。 }
    FReadScopeEnforced: Boolean;
    { 子 AGENT：名称清单用于生成工具说明，Fn 由 Hub 注入。
      两个都空 = 团队模式没开或没配子 agent，工具根本不注册。 }
    FSubAgentNames: TStrArr;
    FSubAgentFn: TSubAgentFn;
    FDispatchProgress: TDispatchProgressFn;
    FShouldCancel: TShouldCancelFn;
    function HasVBS: Boolean;
    function HasPS: Boolean;
    function HasPy: Boolean;
    function HasNode: Boolean;
    function MemoStore: TMemoStore;
    function ExecShell(const argsJSON: string; out err: string): string;
    function ExecShellAsync(const argsJSON: string; out err: string): string;
    function ExecCallSubAgent(const argsJSON: string; out err: string): string;
    function ExecDispatchTasks(const argsJSON: string; out err: string): string;
    function ExecVBS(const argsJSON: string; out err: string): string;
    function ExecPS(const argsJSON: string; out err: string): string;
    function ExecInterp(const kind, argsJSON: string; out err: string): string;
    function InterpDesc(const kind: string): string;
    function ReadFileTool(const argsJSON: string; out err: string): string;
    function WriteFileTool(const argsJSON: string; out err: string): string;
    function ListDirTool(const argsJSON: string; out err: string): string;
    function ProcListTool(const argsJSON: string; out err: string): string;
    function RegReadTool(const argsJSON: string; out err: string): string;
    function DiskUsageTool(const argsJSON: string; out err: string): string;
    function UseSkillTool(const argsJSON: string; out err: string): string;
    function MemoryAddTool(const argsJSON: string; out err: string): string;
    function MemoryListTool(out err: string): string;
    function MemoryDeleteTool(const argsJSON: string; out err: string): string;
    function MemoAddTool(const argsJSON: string; out err: string): string;
    function MemoListTool(const argsJSON: string; out err: string): string;
    function MemoDeleteTool(const argsJSON: string; out err: string): string;
    function ScreenshotTool(const argsJSON: string; out err: string): string;
    function ReadImageTool(const argsJSON: string; out err: string): string;
    { ---- 行情数据 ----
      成员自己没有联网能力，通过 run_script 执行技能目录里的数据脚本取数。
      注意 run_script 不是通用 shell：只能跑找到的脚本，参数只允许字母数字，
      防止成员把任意命令塞进来。动作白名单由脚本 --list-actions 自报。 }
    function RunScriptTool(const argsJSON: string; out err: string): string;
    { ---- 数据脚本的通用支持 ----
      程序不硬编码「行情有哪些动作」：动作白名单由脚本自己用
      --list-actions 报出来。这两个方法只管「找脚本」和「问能力」，
      不关心脚本是行情、天气还是别的什么。 }
    function FindDataScript(const name: string): string;
    function DataScriptActions(const name, path: string): TJSONObject;
    function AskUserTool(const argsJSON: string; out err: string): string;
    { 上面两个工具把「要给模型看的图」攒在这里，由 agent 取走后挂到消息上。
      工具返回值只能是字符串，装不下图片；走 tool 消息塞 data URI 又会
      破坏 OpenAI 协议（tool 角色的 content 必须是纯文本）。所以另开一条道：
      agent 在工具结果之后补一条带图的 user 消息，模型下一步就看到了。 }
    procedure PendImage(const path: string);
  public
    constructor Create;
    destructor Destroy; override;
    property WorkDir: string read FWorkDir write FWorkDir;
    property Mem: TMemoryStore read FMem write FMem;
    property Skills: TSkillStore read FSkills write FSkills;
    { 子 AGENT 名称清单 + 执行回调（Hub 在 Clone 之后注入） }
    property SubAgentNames: TStrArr read FSubAgentNames write FSubAgentNames;
    property SubAgentFn: TSubAgentFn read FSubAgentFn write FSubAgentFn;
    { dispatch_tasks 的进度回调。nil（默认）= 不通知，行为与原来完全一致。 }
    property DispatchProgress: TDispatchProgressFn
      read FDispatchProgress write FDispatchProgress;
    { 取消钩子。nil（默认）= 不可取消，行为与原来完全一致。
      注入后 dispatch_tasks 会在成员开跑前和等待循环里检查它。 }
    property ShouldCancel: TShouldCancelFn
      read FShouldCancel write FShouldCancel;
    property MCP: TMCPManager read FMCP write FMCP;
    property Memo: TMemoStore read FMemo write FMemo;
    property Env: TSystemEnv read FEnv write FEnv;
    { 宿主注入：读取工具额外允许的根目录（如数据根）。
      不注入 = 只能读写工作目录与技能目录。 }
    property ExtraReadRoots: TStrArr
      read FExtraReadRoots write FExtraReadRoots;
    { 打开读取路径边界。只给子 AGENT 用；主 Agent 保持 False。 }
    property ReadScopeEnforced: Boolean
      read FReadScopeEnforced write FReadScopeEnforced;
    { 判断 path 是否落在读取白名单内。
      NormPath 返回规范化后的绝对路径（调用方另开变量接，不要传同一个变量进来）。 }
    function AllowedReadRoots: TStrArr;
    function PathAllowed(const path: string; out NormPath: string): Boolean;

    procedure SetReadOnly(b: Boolean);
    procedure SetChoiceFn(fn: TChoiceFn);
    function IsReadOnly: Boolean;
    function GetWorkDir: string;
    procedure SetWorkDirSafe(const d: string);
    { 取走待发图片（取完即清空）。没有就返回空数组。 }
    function TakePendingImages: TStrArr;
    function Clone(const aWorkDir: string): TRegistry;

    function Defs: TJSONArray;
    { 团队成员专用的极小工具集：只读、无副作用。
      和 Defs 分开是因为成员是「一个跑一轮的子 AGENT」：
      给它 shell / write_file 风险太大（它没有审批关卡），
      而它真正需要的只是「打开一个文件看看」。
      目前给：read_file / list_dir / use_skill。 }
    function MemberDefs: TJSONArray;
    function Infos: TToolInfoArr;
    function IsReadOnlyTool(const name: string): Boolean;
    function Execute(const name, argsJSON: string; out err: string): string;
    function ToolNames: TStrArr;
  end;

implementation

uses
  wxbrowser, wxvision;


{ 临时脚本文件名。

  为什么不能只用 GetTickCount：精度 1 毫秒，而且团队并行跑成员时，
  两个成员完全可能在同一毫秒内调用 —— 拿到同一个文件名，
  A 写、B 覆盖、A 执行时跑的其实是 B 的脚本。这是正确性 bug，不是资源泄漏。

  加进程 ID（跨进程不撞）和原子自增（同进程不撞）。 }
var
  GTmpSeq: LongInt = 0;

function NewTempScript(const ext: string): string;
begin
  Result := PathJoin(TempPathU,
    Format('wzx_%d_%d_%d%s',
      [GetProcessID, GetTickCount64, InterlockedIncrement(GTmpSeq), ext]));
end;

{ 是否是绝对路径。Windows 下三种形态：
    C:\x、\\server\share\x、以及 /x（少见但合法）。 }
function PathIsAbsolute(const p: string): Boolean;
begin
  Result := False;
  if p = '' then
    Exit;
  { C:\x }
  if (Length(p) >= 2) and (p[2] = ':') then
    Exit(True);
  { \\server\share\x }
  if (Length(p) >= 2) and (p[1] = PathDelim) and (p[2] = PathDelim) then
    Exit(True);
  { /x }
  if (p[1] = '/') or (p[1] = PathDelim) then
    Exit(True);
end;

{ 读取工具允许访问的根目录集合。

  三个来源：
    1. 工作目录  —— 用户当前在操作的目录
    2. 技能目录  —— skill.md / market.py 之类的说明与脚本
    3. 宿主注入  —— 通常是数据根，团队成员靠它读上游产出
}
function TRegistry.AllowedReadRoots: TStrArr;
var
  n, i: Integer;
begin
  SetLength(Result, 0);
  if TrimU(FWorkDir) <> '' then
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := FWorkDir;
  end;
  if FSkills <> nil then
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := FSkills.SkillsDir;
  end;
  if Length(FExtraReadRoots) > 0 then
  begin
    n := Length(Result);
    SetLength(Result, n + Length(FExtraReadRoots));
    for i := 0 to High(FExtraReadRoots) do
      Result[n + i] := FExtraReadRoots[i];
  end;
end;

{ 判断 path 是否落在白名单根内，落在里面就把规范化后的绝对路径写进 full。

  为什么要 ExpandFileName：`..\..\Windows\win.ini` 只有规范化之后
  才看得出已经跑出去了，直接比字面量挡不住。

  为什么前缀比较要带 PathDelim：否则 D:\data2 会被当成 D:\data 的子目录。 }
function TRegistry.PathAllowed(const path: string; out NormPath: string): Boolean;
var
  roots: TStrArr;
  i: Integer;
  r, norm: string;
begin
  Result := False;

  { 没开边界 = 不做限制。主 Agent 走这条：
    用户让它读什么就读什么，那是用户自己的授权；
    子 AGENT 没有审批关卡才需要边界，由 NewMemberReg 打开。 }
  if not FReadScopeEnforced then
  begin
    if PathIsAbsolute(path) then
      NormPath := ExcludeTrailingPathDelimiter(ExpandFileName(path))
    else
      NormPath := ExcludeTrailingPathDelimiter(
        ExpandFileName(IncludeTrailingPathDelimiter(FWorkDir) + path));
    Result := True;
    Exit;
  end;

  { 先算到局部变量：out 参数在函数入口就被视为未初始化，
    调用方若用同一个变量兼作 in/out，path 会被清空。 }
  { 相对路径要按工作目录解析，不能按进程当前目录。

    ExpandFileName 用的是进程 CWD，而工具调用里的 path 是相对工作目录写的
    （比如 read_file("a.txt") 指的就是 WorkDir\a.txt）。
    直接 ExpandFileName 会把相对路径展开成进程目录下的路径，
    检查"是否在白名单内"就永远失败。

    去掉尾部分隔符：list_dir 传工作目录自身时带斜杠，
    前缀比较会差一位。 }
  if PathIsAbsolute(path) then
    norm := ExcludeTrailingPathDelimiter(ExpandFileName(path))
  else
    norm := ExcludeTrailingPathDelimiter(
      ExpandFileName(IncludeTrailingPathDelimiter(FWorkDir) + path));
  NormPath := norm;
  roots := AllowedReadRoots;
  if Length(roots) = 0 then
  begin
    { 没配任何根：不限制。这是为了不破坏老代码里没设 WorkDir 的用法，
      真要收紧边界必须显式设 WorkDir。 }
    Result := True;
    Exit;
  end;
  for i := 0 to High(roots) do
  begin
    if TrimU(roots[i]) = '' then
      Continue;
    r := ExcludeTrailingPathDelimiter(ExpandFileName(roots[i]));
    { 三种放行情况：
        1) norm 就是根自己（list_dir 传工作目录时）
        2) norm 在根下面，且紧跟分隔符（防 D:\data2 冒充 D:\data）
        3) 根是盘符根（C:\），此时已经没有分隔符可比 }
    if SameText(norm, r) then
    begin
      Result := True;
      Exit;
    end;
    if (Length(norm) > Length(r)) and
       SameText(Copy(norm, 1, Length(r)), r) and
       (norm[Length(r) + 1] = PathDelim) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

constructor TRegistry.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FWorkDir := '';
  FReadOnly := False;
  FMem := nil;
  FSkills := nil;
  FMCP := nil;
  FMemo := nil;
end;

destructor TRegistry.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

procedure TRegistry.SetReadOnly(b: Boolean);
begin
  FLock.Enter;
  try
    FReadOnly := b;
  finally
    FLock.Leave;
  end;
end;

procedure TRegistry.SetChoiceFn(fn: TChoiceFn);
begin
  FChoiceFn := fn;
end;

function TRegistry.IsReadOnly: Boolean;
begin
  FLock.Enter;
  try
    Result := FReadOnly;
  finally
    FLock.Leave;
  end;
end;

function TRegistry.GetWorkDir: string;
begin
  FLock.Enter;
  try
    Result := FWorkDir;
  finally
    FLock.Leave;
  end;
  if Result = '' then
    Result := SysUtils.GetCurrentDir;
end;

procedure TRegistry.SetWorkDirSafe(const d: string);
begin
  FLock.Enter;
  try
    FWorkDir := d;
  finally
    FLock.Leave;
  end;
end;

function TRegistry.Clone(const aWorkDir: string): TRegistry;
begin
  Result := TRegistry.Create;
  Result.FWorkDir := aWorkDir;
  Result.FReadOnly := IsReadOnly;
  Result.FMem := FMem;
  Result.FSkills := FSkills;
  Result.FMCP := FMCP;
  Result.FEnv := FEnv;
  Result.FChoiceFn := FChoiceFn;
  Result.FSubAgentNames := FSubAgentNames;
  Result.FSubAgentFn := FSubAgentFn;
  Result.FDispatchProgress := FDispatchProgress;
  Result.FShouldCancel := FShouldCancel;
  Result.FMemo := nil;
end;

function TRegistry.MemoStore: TMemoStore;
begin
  Result := FMemo;
end;

function TRegistry.HasVBS: Boolean;
begin
  Result := (FEnv.Caps.CScript) or (FEnv.Version = '');
end;

function TRegistry.HasPS: Boolean;
begin
  Result := FEnv.Caps.PowerShell;
end;

{ Python / Node 的可用性以启动时实测的 TSystemEnv 为准：PATH、注册表、运行目录
  四路都试过。只有「真的拿到了 exe 路径」才算可用 —— 光有一个版本号字符串没法执行 }
function TRegistry.HasPy: Boolean;
begin
  Result := FEnv.Caps.Python and (FEnv.Caps.PythonPath <> '');
end;

function TRegistry.HasNode: Boolean;
begin
  Result := FEnv.Caps.Node and (FEnv.Caps.NodePath <> '');
end;

{ 工具描述里带上实测到的解释器路径与版本：模型据此判断能不能用，也不用猜命令名 }
function TRegistry.InterpDesc(const kind: string): string;
var
  exe, ver: string;
begin
  if kind = 'node' then
  begin
    exe := FEnv.Caps.NodePath;
    ver := FEnv.Caps.NodeVersion;
  end
  else
  begin
    exe := FEnv.Caps.PythonPath;
    ver := FEnv.Caps.PythonVersion;
  end;
  Result := '本机' + DepTitle(kind);
  if ver <> '' then
    Result := Result + ' ' + ver;
  if exe <> '' then
    Result := Result + '（' + exe + '）';
end;

// ------------------------------------------------------------------ 工具定义

function MakeTool(const name, desc, params: string): TJSONObject;
var
  fn: TJSONObject;
  pd: TJSONData;
begin
  Result := TJSONObject.Create;
  Result.Add('type', 'function');
  fn := TJSONObject.Create;
  fn.Add('name', name);
  fn.Add('description', desc);
  pd := JSONTryParse(params);
  if pd = nil then
  begin
    pd := TJSONObject.Create;
    TJSONObject(pd).Add('type', 'object');
  end;
  fn.Add('parameters', pd);
  Result.Add('function', fn);
end;

function TRegistry.Defs: TJSONArray;
var
  ms: string;
begin
  Result := TJSONArray.Create;
  { ask_user：需要用户拍板时主动问，给出的问题与选项在对话区显示成按钮。
    只在有界面挂了 TChoiceFn 时才真正能用（Execute 里会检查）。 }
  Result.Add(MakeTool('ask_user',
    Tr('向用户提问并给出 2~8 个选项，让用户点选。对话区会把选项显示成按钮，用户点击后你就立刻拿到选择结果。' +
       '拿不准用户偏好、要在几个方案里选一个、需要确认某个有歧义的要求时用这个，不要自己猜。' +
       'question 写清楚要问什么，options 是每个选项的简短文字（不要带 A/B 编号，界面会自己排）。',
       'Ask the user a question with 2~8 options; they appear as buttons in the chat and you get the choice back immediately. ' +
       'Use this when you genuinely need the user to decide between options or clarify an ambiguous request, instead of guessing. ' +
       'Put the question in question and short option texts in options (no A/B numbering - the UI adds that).'),
    '{"type":"object","properties":{' +
    '"question":{"type":"string","description":"要问用户的问题"},' +
    '"options":{"type":"array","items":{"type":"string"},"description":"2~8 个选项文本"}},' +
    '"required":["question","options"]}'));

  { ---- 子 AGENT（团队模式）----
    只有 Hub 注入了名称清单才注册：没配子 agent / 没开团队模式时，模型
    连这两个工具都看不到，行为与原来完全一致。 }
  if (Length(FSubAgentNames) > 0) and Assigned(FSubAgentFn) then
  begin
    Result.Add(MakeTool('call_subagent',
      '把一项任务交给指定的子 AGENT 执行，等它跑完返回最终答复。' +
      '子 AGENT 有自己的接口 / 模型 / 技能集，适合需要不同专长的子任务。' +
      '可用的子 AGENT：' + JoinStr(FSubAgentNames, '、') + '。' +
      '子 AGENT 看不到当前对话历史，task 要写完整、自包含。',
      '{"type":"object","properties":{' +
      '"name":{"type":"string","description":"子 AGENT 名称"},' +
      '"task":{"type":"string","description":"交给它的完整任务描述"}},' +
      '"required":["name","task"]}'));
    Result.Add(MakeTool('dispatch_tasks',
      '把多个任务**并行**派发出去，每个任务指定一个子 AGENT，全部完成后按顺序汇总返回。' +
      '适合几个互不依赖的子任务（各查一块、各写一部分）。有依赖关系时改用多次 call_subagent。' +
      '可用的子 AGENT：' + JoinStr(FSubAgentNames, '、') + '。',
      '{"type":"object","properties":{"tasks":{"type":"array","items":{"type":"object",' +
      '"properties":{"name":{"type":"string"},"task":{"type":"string"}},' +
      '"required":["name","task"]}}},' +
      '"required":["tasks"]}'));
  end;
  Result.Add(MakeTool('shell_execute',
    '同步执行一条 DOS 命令（cmd.exe /c），等它跑完并返回 stdout/stderr；超过 90 秒会超时并强制结束进程。' +
    '适用于 dir、type、copy、del、ren、tasklist、systeminfo、ipconfig、net、reg 等能快速结束的系统操作。' +
    '这是 cmd 语法：用 && 串联命令、用 > 重定向、用 | 管道；不支持 bash 的 $() 与单引号。' +
    '不要用它启动服务器、ngrok 这类不会自行退出的长命令——那种用 shell_async。',
    '{"type":"object","properties":{"command":{"type":"string","description":"要执行的 DOS 命令"}},"required":["command"]}'));
  Result.Add(MakeTool('shell_async',
    '在后台启动一条长时间运行的命令（服务器、监听器、ngrok、守护进程等不会自行退出的进程），' +
    '立即返回 PID，不返回任何输出。适合「启动后就不用管、只需要它一直在跑」的场景。' +
    '重要：不要在命令末尾自己加 & 或 start —— 后台化由本工具自动处理，加了反而变成 cmd 的命令分隔符或另起一层壳，行为不可控。' +
    '如果命令会很快结束并需要它的输出，请改用 shell_execute。返回的 PID 可用于之后 taskkill /PID <pid> /F 停止它。',
    '{"type":"object","properties":{"command":{"type":"string","description":"要后台运行的 DOS 命令（不要加 & 或 start）"}},"required":["command"]}'));
  if HasVBS then
    Result.Add(MakeTool('vbs',
      '执行 VBScript 脚本并返回输出。用于 DOS 做不到的事：MsgBox 弹窗、WMI 查询硬件/系统信息、创建快捷方式、操作注册表与文件、启动程序等。' +
      '脚本会以 cscript //nologo //E:vbscript 运行，支持中文（内部按 UTF-16 保存）。',
      '{"type":"object","properties":{"script":{"type":"string","description":"完整 VBScript 源码"},"args":{"type":"string","description":"可选的命令行参数（空格分隔）"}},"required":["script"]}'));
  if HasPS then
    Result.Add(MakeTool('ps',
      '执行 PowerShell 脚本并返回输出（powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File）。' +
      '适合解析 JSON/XML、结构化数据处理、复杂条件判断；简单文件与进程操作优先用 shell。脚本以 UTF-8 保存，可用中文。',
      '{"type":"object","properties":{"script":{"type":"string","description":"完整 PowerShell 脚本源码"},"args":{"type":"string","description":"可选的命令行参数（空格分隔）"}},"required":["script"]}'));
  { 只有实测到 Python / Node.js 才注册这两个工具：没装的时候摆个「python」按钮，
    模型一调就是「不是内部或外部命令」，白白浪费一轮 }
  if HasPy then
    Result.Add(MakeTool('python',
      '用本机的 ' + InterpDesc('python') + ' 执行 Python 代码并返回输出。' +
      '适合数据处理、JSON/CSV/正则、批量改文件、算法计算、调用标准库或已装的第三方库。' +
      'code 会写成临时 .py 按 UTF-8 执行，工作目录即本会话工作目录；stdout 与 stderr 一并返回。' +
      '用 file 可以直接跑磁盘上已有的脚本（此时 code 留空）。',
      '{"type":"object","properties":{' +
      '"code":{"type":"string","description":"完整 Python 源码；用 file 时留空"},' +
      '"file":{"type":"string","description":"可选。要执行的 .py 路径，相对路径按工作目录解析"},' +
      '"args":{"type":"string","description":"可选。传给脚本的命令行参数（空格分隔）"}},"required":[]}'));
  if HasNode then
    Result.Add(MakeTool('node',
      '用本机的 ' + InterpDesc('node') + ' 执行 Node.js 脚本并返回输出。' +
      '适合跑 JavaScript 小工具、JSON 处理、爬取已下载页面、调用本地 npm 包。' +
      'code 会写成临时 .js 按 UTF-8 执行，工作目录即本会话工作目录；stdout 与 stderr 一并返回。' +
      '用 file 可以直接跑已有的 .js（此时 code 留空）。',
      '{"type":"object","properties":{' +
      '"code":{"type":"string","description":"完整 JavaScript 源码；用 file 时留空"},' +
      '"file":{"type":"string","description":"可选。要执行的 .js 路径，相对路径按工作目录解析"},' +
      '"args":{"type":"string","description":"可选。传给脚本的命令行参数（空格分隔）"}},"required":[]}'));
  Result.Add(MakeTool('read_file',
    Tr('读取文本文件内容，支持按行偏移与行数限制。中文 GBK 文件会自动转成 UTF-8。只能读文本：图片请用 read_image，二进制文件会被拒绝。',
      'Read a text file, with line offset and limit. GBK Chinese files are converted to UTF-8 automatically. Text only: use read_image for pictures, binary files are refused.'),
    '{"type":"object","properties":{"path":{"type":"string","description":"文件路径"},"offset":{"type":"integer","description":"从第几行开始（0 基，默认 0）"},"limit":{"type":"integer","description":"最多返回多少行（默认 2000）"}},"required":["path"]}'));
  Result.Add(MakeTool('write_file',
    '写入文本文件（覆盖）。内容以 UTF-8 保存。',
    '{"type":"object","properties":{"path":{"type":"string","description":"文件路径"},"content":{"type":"string","description":"完整内容"}},"required":["path","content"]}'));
  Result.Add(MakeTool('list_dir',
    '列出目录中的文件与子目录（名称、大小、修改时间）。',
    '{"type":"object","properties":{"path":{"type":"string","description":"目录路径，默认当前目录"}}}'));
  Result.Add(MakeTool('proc_list',
    '直接枚举本机进程（Win32 API，不经过 tasklist/cmd）。按内存降序返回 PID、父 PID、线程数、工作集、名称。',
    '{"type":"object","properties":{"filter":{"type":"string","description":"按进程名子串过滤，如 chrome"},"limit":{"type":"integer","description":"最多返回多少条，默认 40"},"sortBy":{"type":"string","description":"mem（默认，按内存降序）/ pid / name"}}}'));
  Result.Add(MakeTool('reg_read',
    '读取注册表键并列出它的值与子键（Win32 API，不经过 reg.exe）。路径示例：HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion。',
    '{"type":"object","properties":{"path":{"type":"string","description":"注册表路径，根键可用 HKLM/HKCU/HKCR/HKU/HKCC"},"depth":{"type":"integer","description":"展开子键的层数，0（默认）只列当前层，最多 3"}},"required":["path"]}'));
  Result.Add(MakeTool('disk_usage',
    '看磁盘占用。不给 path 时列出所有盘符的容量/可用/已用百分比；给 path 时递归统计该目录，按子项大小从大到小列出。',
    '{"type":"object","properties":{"path":{"type":"string","description":"可选。目录或文件路径；留空则列所有盘符"}}}'));

  { 视觉工具只在「开关打开 + 当前模型不是明确不支持看图」时才注册。
    模型换回来之后 Defs 每步重新生成，工具自己就回来了，不用重启。 }
  if VisionUsable then
  begin
    Result.Add(MakeTool('screenshot',
      Tr('截屏并直接把图片交给你看（不是只存个文件）。' +
         'mode=screen 截整个屏幕（多显示器为整块虚拟屏）；' +
         'mode=window 按标题片段截某个窗口（被别的窗口挡住也能截到）；' +
         'mode=region 截屏幕上的一块矩形，用 region 传 "x,y,w,h"。' +
         '截完图会自动附到下一轮对话里，不需要再调用一次读图工具；' +
         '图片会按上限自动压缩，大屏截图也不会撑爆上下文。',
         'Take a screenshot and hand the image to you (not just save a file). ' +
         'mode=screen captures the whole desktop (all monitors as one virtual screen); ' +
         'mode=window captures a window by title fragment, even if it is covered; ' +
         'mode=region captures a rectangle given as "x,y,w,h". ' +
         'The image is attached to your next turn automatically - do not call an image-reading tool afterwards. ' +
         'Images are compressed to fit the size limit.'),
      '{"type":"object","properties":{' +
      '"mode":{"type":"string","description":"screen（默认）/ window / region"},' +
      '"window":{"type":"string","description":"mode=window 时用：窗口标题片段，不区分大小写"},' +
      '"region":{"type":"string","description":"mode=region 时用：\"x,y,w,h\"，屏幕像素坐标"},' +
      '"path":{"type":"string","description":"可选。另存一份到这个路径；留空只存到会话图片目录"}},"required":[]}'));
    Result.Add(MakeTool('read_image',
      Tr('读取本机图片文件并交给你看（png / jpg / jpeg / gif / bmp）。' +
         '超过单张上限会先在你这边缩尺寸、降质量再发，原图不动。' +
         '用户贴了一条图片路径、或让他看看某个截图/照片时用它；' +
         'read_file 只能读文本，遇到图片会直接拒绝。',
         'Load a local image file and hand it to you (png / jpg / jpeg / gif / bmp). ' +
         'Anything over the per-image limit is downscaled and re-encoded before sending; the original file is untouched. ' +
         'Use it when the user pastes an image path or asks you to look at a screenshot or photo. ' +
         'read_file only reads text and refuses images.'),
      '{"type":"object","properties":{' +
      '"path":{"type":"string","description":"图片文件路径（可相对工作目录）"},' +
      '"note":{"type":"string","description":"可选。想让模型重点看什么，会附在图片前面"}},"required":["path"]}'));
  end;

  if BrowserAvailable then
  begin
    Result.Add(MakeTool('browser_open',
      '启动（或复用）本机 Chrome/Edge 并打开网址，等到页面加载完成，返回标题。第一次调用会真的拉起一个浏览器窗口。',
      '{"type":"object","properties":{"url":{"type":"string","description":"网址，省略协议时按 https 处理"},"headless":{"type":"boolean","description":"无头模式，不显示窗口，默认 false"}},"required":["url"]}'));
    Result.Add(MakeTool('browser_eval',
      '在当前页面里执行 JavaScript 并返回结果。取数据、点击、滚动、等待、提交表单都能用它。返回 Promise 时把 await 设为 true。',
      '{"type":"object","properties":{"js":{"type":"string","description":"要执行的 JS 表达式或 IIFE"},"await":{"type":"boolean","description":"是否为 Promise 等待结果，默认 false"}},"required":["js"]}'));
    Result.Add(MakeTool('browser_click',
      '点击 CSS 选择器匹配的第一个元素（会先滚动到可见区）。元素不存在时返回明确错误。',
      '{"type":"object","properties":{"selector":{"type":"string","description":"CSS 选择器，如 #submit、button.primary"}},"required":["selector"]}'));
    Result.Add(MakeTool('browser_text',
      '取页面可见文本；给 selector 则只取该元素。用于读正文、列表、表格内容。',
      '{"type":"object","properties":{"selector":{"type":"string","description":"可选。CSS 选择器，留空取整页"},"limit":{"type":"integer","description":"最多返回多少字符，默认 4000"}}}'));
    Result.Add(MakeTool('browser_shot',
      '截取当前页面保存为 JPEG，返回文件路径。',
      '{"type":"object","properties":{"path":{"type":"string","description":"保存路径，留空则存到临时目录"},"fullPage":{"type":"boolean","description":"是否整页（含滚动区域），默认只截可视区"}}}'));
  end;

  { 注册条件看 Enabled 而不只是「对象存在」：关掉开关后 FSkills / FMem 这两个
    对象仍在（程序生命周期内一直存在，--no-skills / --no-memory 也只是
    SetEnabled(False)），只判 nil 的话工具会一直留在 tools 里 —— 模型看得见、
    会去调，然后拿到「已关闭」的错误。少发三个工具定义也更省 token。 }
  if (FSkills <> nil) and FSkills.Enabled then
  begin
    ms := '加载某个技能的完整说明后再照着执行。';
    if Length(FSkills.ListNames) > 0 then
      ms := ms + '当前可用技能：' + JoinStr(FSkills.ListNames, ', ')
    else
      ms := ms + '（当前没有可用技能）';
    Result.Add(MakeTool('use_skill', ms,
      '{"type":"object","properties":{"name":{"type":"string","description":"技能名称"}},"required":["name"]}'));
  end;

  if (FMem <> nil) and FMem.Enabled then
  begin
    Result.Add(MakeTool('memory_add',
      '把一条值得长期记住的事实/偏好写入全局记忆（跨会话生效，不限长度）。用户明确说「记住…」或透露长期偏好时调用。',
      '{"type":"object","properties":{"memory":{"type":"string","description":"要记住的事实，可以是一段完整的说明"}},"required":["memory"]}'));
    Result.Add(MakeTool('memory_list',
      Tr('列出全部全局记忆及其索引。全局记忆已随系统提示每轮注入，这里主要用来核对索引（删除前）或确认某条是否真的写进去了。',
        'List all global memories with indexes. They are already injected every turn; use this to check indexes before deleting or to confirm an entry was saved.'),
      '{"type":"object","properties":{}}'));
    Result.Add(MakeTool('memory_delete', '按索引删除全局记忆，可一次传多个索引。',
      '{"type":"object","properties":{"indices":{"type":"array","items":{"type":"integer"},"description":"要删除的索引列表"}},"required":["indices"]}'));
  end;

  if MemoStore <> nil then
  begin
    Result.Add(MakeTool('memo_add',
      '把本会话的进展/结论追加到「会话摘要记忆」（保存在当前工作目录的 .wzxp/memo 下）。每完成一个阶段、得出一个结论就写一条。',
      '{"type":"object","properties":{"memory":{"type":"string","description":"简短但完整的结论或进展"}},"required":["memory"]}'));
    Result.Add(MakeTool('memo_list',
      Tr('列出本会话的工作目的、结论摘要与对话流水（带原始索引，可直接用于 memo_delete）。' +
         '需要回忆之前聊到哪、查看工作目的或接续未完成工作时按需调用，不必每轮调用；' +
         '流水很多时可传 kind=log 与 limit 只看最近几条。',
        'List this conversation''s goal, conclusions and turn log (original indexes, usable by memo_delete). ' +
        'Call on demand to recall where the discussion left off or resume unfinished work; no need every turn. ' +
        'Use kind=log and limit when the log is long.'),
      '{"type":"object","properties":{"kind":{"type":"string","description":"可选：goal / note / log / all，默认 all；log 是每轮自动记的对话流水"},"limit":{"type":"integer","description":"可选：只看最近 N 条，0 或省略表示全部"}}}'));
    Result.Add(MakeTool('memo_delete', '按索引删除本会话的摘要记忆。',
      '{"type":"object","properties":{"indices":{"type":"array","items":{"type":"integer"},"description":"要删除的索引列表"}},"required":["indices"]}'));
  end;

  if FMCP <> nil then
    FMCP.AppendToolDefs(Result);
end;

{ 成员工具集。注意这里的三条描述都刻意写得很「窄」：
  成员没人盯着，能少做一件事就少做一件事。
  尤其 use_skill —— 只让它取已经配给它的技能，不去逛整个技能库。 }
function TRegistry.MemberDefs: TJSONArray;
begin
  Result := TJSONArray.Create;

  Result.Add(MakeTool('read_file',
    '读取一个文本文件的内容。中文 GBK 文件会自动转成 UTF-8。' +
    '只能读文本，二进制文件会被拒绝。文件很大时用 offset / limit 分段读，' +
    '不要一次把几万行全读出来。',
    '{"type":"object","properties":{' +
    '"path":{"type":"string","description":"文件路径"},' +
    '"offset":{"type":"integer","description":"从第几行开始（0 基，默认 0）"},' +
    '"limit":{"type":"integer","description":"最多返回多少行（默认 2000）"}},' +
    '"required":["path"]}'));

  Result.Add(MakeTool('list_dir',
    '列出一个目录里的文件与子目录（名称、大小、修改时间）。' +
    '不确定文件在哪时先用它找，不要瞎猜路径。',
    '{"type":"object","properties":{' +
    '"path":{"type":"string","description":"目录路径"}}}'));

  Result.Add(MakeTool('use_skill',
    '取一个技能的完整说明。只在需要确认某套做法时用。',
    '{"type":"object","properties":{' +
    '"name":{"type":"string","description":"技能名称"}},' +
    '"required":["name"]}'));

  { 行情取数脚办。给成员一个「只能跑指定脚本」的口子，
    而不是 shell —— 它没有通用执行能力，只能跑 tools 目录里白名单内的脚本。 }
  Result.Add(MakeTool('run_script',
    '执行技能目录里的数据脚本并返回输出。' +
    'script 是脚本名（不含 .py），action 是该脚本支持的动作，' +
    'symbol/n 是可选参数。可用哪些动作由脚本自己定义，' +
    '拿不到时会返回以 ERROR 开头的原因。',
    '{"type":"object","properties":{' +
    '"script":{"type":"string","description":"脚本名，如 market"},' +
    '"action":{"type":"string","description":"该脚本支持的动作"},' +
    '"symbol":{"type":"string","description":"标的代码（可选）"},' +
    '"n":{"type":"string","description":"天数或条数（可选）"}},' +
    '"required":["script","action"]}'));

  { 只读模式：成员不能写文件。要写东西由主 Agent 做，或者让它把提案写进答复。 }
  if FReadOnly then
    Exit;

  { 非只读时额外给 write_file —— 但默认不开放：
    成员写文件没有审批关卡，一旦路径写错就是不可逆的破坏。
    需要时由主控显式把 ReadOnly 设成 False 才会走到这里。 }
  Result.Add(MakeTool('write_file',
    '写入文本文件（覆盖已有内容）。只在确实需要产出文件时用。',
    '{"type":"object","properties":{' +
    '"path":{"type":"string","description":"文件路径"},' +
    '"content":{"type":"string","description":"完整内容"}},' +
    '"required":["path","content"]}'));
end;

function TRegistry.Infos: TToolInfoArr;
var
  i: Integer;
  mt: TMCPToolArr;

  procedure Add1(const n, d: string; ro: Boolean);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)].Name := n;
    Result[High(Result)].Description := d;
    Result[High(Result)].ReadOnly := ro;
  end;

begin
  Result := nil;
  Add1('ask_user', Tr('向用户提问并让其在对话区点选', 'Ask the user a question with clickable options'), True);
  Add1('shell_execute', Tr('同步执行 DOS 命令并返回输出（90 秒超时）', 'Run a DOS command and return output (90s timeout)'), False);
  Add1('shell_async', Tr('后台启动长命令，立即返回 PID、不收输出', 'Start a long-running command in the background (returns PID, no output)'), False);
  if HasVBS then
    Add1('vbs', Tr('执行 VBScript（cscript //nologo）', 'Run VBScript (cscript //nologo)'), False);
  if HasPS then
    Add1('ps', Tr('执行 PowerShell 脚本', 'Run a PowerShell script'), False);
  if HasPy then
    Add1('python', Tr('执行 Python 代码或已有 .py 脚本', 'Run Python code or an existing .py file'), False);
  if HasNode then
    Add1('node', Tr('执行 Node.js 代码或已有 .js 脚本', 'Run Node.js code or an existing .js file'), False);
  Add1('read_file', Tr('读取文本文件（GBK 自动转 UTF-8）', 'Read a text file (GBK auto-converted to UTF-8)'), True);
  Add1('write_file', Tr('写入文本文件（UTF-8）', 'Write a text file (UTF-8)'), False);
  Add1('list_dir', Tr('列出目录内容', 'List folder contents'), True);
  Add1('proc_list', Tr('枚举进程（Win32 API，按内存降序）', 'List processes (Win32 API, by memory)'), True);
  Add1('reg_read', Tr('读取注册表键的子键与值', 'Read registry subkeys and values'), True);
  Add1('disk_usage', Tr('磁盘容量与目录占用统计', 'Disk capacity and folder usage'), True);
  if VisionUsable then
  begin
    Add1('screenshot', Tr('截屏（整屏 / 窗口 / 区域）直接给模型看', 'Screenshot (screen / window / region) for the model to see'), True);
    Add1('read_image', Tr('读取本地图片给模型看', 'Load a local image for the model to see'), True);
  end;
  if BrowserAvailable then
  begin
    Add1('browser_open', Tr('启动浏览器并打开网址', 'Open a URL in the browser'), False);
    Add1('browser_eval', Tr('在页面里执行 JavaScript', 'Run JavaScript in the page'), False);
    Add1('browser_click', Tr('按选择器点击元素', 'Click an element by selector'), False);
    Add1('browser_text', Tr('取页面或元素文本', 'Get page or element text'), True);
    Add1('browser_shot', Tr('页面截图存为 JPEG', 'Save a page screenshot as JPEG'), False);
  end;
  if (FSkills <> nil) and FSkills.Enabled then
    Add1('use_skill', Tr('按名称加载技能全文', 'Load a skill''s full text by name'), True);
  Add1('run_script', Tr('执行白名单数据脚本（行情取数）',
    'Run a whitelisted data script (market data)'), True);
  if (FMem <> nil) and FMem.Enabled then
  begin
    Add1('memory_add', Tr('写入一条跨会话全局记忆（不限长度）', 'Add a cross-conversation memory'), True);
    if (Length(FSubAgentNames) > 0) and Assigned(FSubAgentFn) then
    begin
      Add1('call_subagent', Tr('交给指定子 AGENT 执行一项任务', 'Run a task on a sub-agent'), False);
      Add1('dispatch_tasks', Tr('并行派发多个子任务并汇总', 'Dispatch tasks in parallel'), False);
    end;
    Add1('memory_list', Tr('列出全部全局记忆及索引（内容已每轮注入）', 'List all global memories with indexes (already injected)'), True);
    Add1('memory_delete', Tr('按索引删除全局记忆', 'Delete global memories by index'), False);
  end;
  if MemoStore <> nil then
  begin
    Add1('memo_add', Tr('写入本会话摘要记忆', 'Add a note for this conversation'), True);
    Add1('memo_list', Tr('按需列出本会话的工作目的、摘要与流水', 'List this conversation''s goal, notes and turn log on demand'), True);
    Add1('memo_delete', Tr('按索引删除本会话摘要记忆', 'Delete a note for this conversation'), False);
  end;
  if FMCP <> nil then
  begin
    mt := FMCP.Tools;
    for i := 0 to High(mt) do
      Add1(mt[i].WireName, 'MCP[' + mt[i].Server + '] ' + mt[i].Description, mt[i].ReadOnly);
  end;
end;

function TRegistry.ToolNames: TStrArr;
var
  tl: TToolInfoArr;
  i: Integer;
begin
  tl := Infos;
  SetLength(Result, Length(tl));
  for i := 0 to High(tl) do
    Result[i] := tl[i].Name;
end;

function TRegistry.IsReadOnlyTool(const name: string): Boolean;
var
  i: Integer;
  mt: TMCPToolArr;
begin
  if StartsWith(name, 'mcp__') then
  begin
    if FMCP <> nil then
    begin
      mt := FMCP.Tools;
      for i := 0 to High(mt) do
        if mt[i].WireName = name then
          Exit(mt[i].ReadOnly);
    end;
    Exit(False);
  end;
  Result := (name = 'ask_user') or (name = 'read_file') or (name = 'list_dir') or
    (name = 'use_skill') or (name = 'run_script') or
    (name = 'memory_add') or (name = 'memory_list') or
    (name = 'memo_add') or (name = 'memo_list') or
    (name = 'proc_list') or (name = 'reg_read') or (name = 'disk_usage') or
    (name = 'browser_text') or (name = 'screenshot') or (name = 'read_image');
end;

// -------------------------------------------------------------------- 执行

function TRegistry.Execute(const name, argsJSON: string; out err: string): string;
begin
  Result := '';
  err := '';
  if IsReadOnly and (not IsReadOnlyTool(name)) then
  begin
    err := Format('当前处于只读模式，已拒绝执行 %s（可在界面关闭只读模式）', [name]);
    Exit;
  end;
  if name = 'call_subagent' then
  begin
    Result := ExecCallSubAgent(argsJSON, err);
    Exit;
  end;
  if name = 'dispatch_tasks' then
  begin
    Result := ExecDispatchTasks(argsJSON, err);
    Exit;
  end;
  if name = 'ask_user' then
  begin
    Result := AskUserTool(argsJSON, err);
    Exit;
  end;
  if StartsWith(name, 'mcp__') then
  begin
    if FMCP = nil then
    begin
      err := 'MCP 未启用';
      Exit;
    end;
    Result := FMCP.Execute(name, argsJSON, err);
    Exit;
  end;
  if (name = 'shell_execute') or (name = 'shell') then
    Result := ExecShell(argsJSON, err)      { shell 是旧名，保留兼容 }
  else if name = 'shell_async' then
    Result := ExecShellAsync(argsJSON, err)
  else if name = 'vbs' then
  begin
    if not HasVBS then
      err := '本机没有 cscript.exe（Windows Script Host 不可用），vbs 工具未启用'
    else
      Result := ExecVBS(argsJSON, err);
  end
  else if name = 'ps' then
  begin
    if not HasPS then
      err := '本机未检测到 PowerShell，ps 工具未启用'
    else
      Result := ExecPS(argsJSON, err);
  end
  else if name = 'python' then
  begin
    if not HasPy then
      err := '本机未检测到 Python，python 工具未启用'
    else
      Result := ExecInterp('python', argsJSON, err);
  end
  else if name = 'node' then
  begin
    if not HasNode then
      err := '本机未检测到 Node.js，node 工具未启用'
    else
      Result := ExecInterp('node', argsJSON, err);
  end
  else if name = 'read_file' then
    Result := ReadFileTool(argsJSON, err)
  else if name = 'write_file' then
    Result := WriteFileTool(argsJSON, err)
  else if name = 'list_dir' then
    Result := ListDirTool(argsJSON, err)
  else if name = 'proc_list' then
    Result := ProcListTool(argsJSON, err)
  else if name = 'reg_read' then
    Result := RegReadTool(argsJSON, err)
  else if name = 'disk_usage' then
    Result := DiskUsageTool(argsJSON, err)
  else if name = 'browser_open' then
    Result := BrowserOpenTool(argsJSON, err)
  else if name = 'browser_eval' then
    Result := BrowserEvalTool(argsJSON, err)
  else if name = 'browser_click' then
    Result := BrowserClickTool(argsJSON, err)
  else if name = 'browser_text' then
    Result := BrowserTextTool(argsJSON, err)
  else if name = 'browser_shot' then
    Result := BrowserShotTool(argsJSON, GetWorkDir, err)
  else if name = 'use_skill' then
    Result := UseSkillTool(argsJSON, err)
  else if name = 'run_script' then
    Result := RunScriptTool(argsJSON, err)
  else if name = 'memory_add' then
    Result := MemoryAddTool(argsJSON, err)
  else if name = 'memory_list' then
    Result := MemoryListTool(err)
  else if name = 'memory_delete' then
    Result := MemoryDeleteTool(argsJSON, err)
  else if name = 'memo_add' then
    Result := MemoAddTool(argsJSON, err)
  else if name = 'memo_list' then
    Result := MemoListTool(argsJSON, err)
  else if name = 'memo_delete' then
    Result := MemoDeleteTool(argsJSON, err)
  else if name = 'screenshot' then
    Result := ScreenshotTool(argsJSON, err)
  else if name = 'read_image' then
    Result := ReadImageTool(argsJSON, err)
  else
    err := '未知工具: ' + name;
end;

function ArgsObj(const argsJSON: string): TJSONObject;
begin
  Result := JParseObj(argsJSON);
end;

{ 装包命令才用较长的 depTimeoutSec，其余脚本/命令一律 toolTimeoutSec。
  按 cmd 的 & && | || ( ) ; 分段，只看每段开头的命令词：
  这样 echo pip install、路径里带 pip/install 都不会被误判成装包。 }
procedure SplitCmdTokens(const seg: string; out toks: TStrArr);
var
  p, n: Integer;
  t: string;
begin
  SetLength(toks, 0);
  n := 0;
  p := 1;
  while p <= Length(seg) do
  begin
    while (p <= Length(seg)) and (seg[p] = ' ') do Inc(p);
    if p > Length(seg) then Break;
    t := '';
    while (p <= Length(seg)) and (seg[p] <> ' ') do
    begin
      t := t + seg[p];
      Inc(p);
    end;
    t := LowerCase(TrimU(t));
    if (Length(t) > 1) and ((t[1] = '"') or (t[1] = '''')) then
      Delete(t, 1, 1);
    if Length(t) > 0 then
      if (t[Length(t)] = '"') or (t[Length(t)] = '''') or (t[Length(t)] = ',') then
        Delete(t, Length(t), 1);
    if t <> '' then
    begin
      Inc(n);
      SetLength(toks, n);
      toks[n - 1] := t;
    end;
  end;
end;

function CmdBase(const t: string): string;
var
  p: Integer;
begin
  Result := LowerCase(t);
  p := LastDelimiter('\/', Result);
  if p > 0 then
    Result := Copy(Result, p + 1, Length(Result) - p);
  if Copy(Result, Length(Result) - 3, 4) = '.exe' then
    SetLength(Result, Length(Result) - 4)
  else if Copy(Result, Length(Result) - 3, 4) = '.cmd' then
    SetLength(Result, Length(Result) - 4)
  else if Copy(Result, Length(Result) - 3, 4) = '.bat' then
    SetLength(Result, Length(Result) - 4);
end;

function TokIs(const t: string; const words: array of string): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to High(words) do
    if t = words[i] then Exit(True);
end;

function IsDepInstallCommand(const command: string): Boolean;
var
  s, base: string;
  parts, toks: TStrArr;
  i, j, first, n: Integer;
begin
  Result := False;
  s := LowerCase(command);
  for i := 1 to Length(s) do
    if s[i] in ['&', '|', '(', ')', ';', #10, #13] then
      s[i] := #1;
  parts := SplitStr(s, #1);
  for i := 0 to High(parts) do
  begin
    SplitCmdTokens(parts[i], toks);
    n := Length(toks);
    if n = 0 then Continue;
    first := 0;
    while (first < n) and TokIs(toks[first], ['@', 'call', 'start', '/wait', '/b', '/min']) do
      Inc(first);
    if first >= n then Continue;
    base := CmdBase(toks[first]);
    if TokIs(base, ['pip', 'pip3', 'pipx']) and (first + 1 < n) and
       (toks[first + 1] = 'install') then Exit(True);
    { python -m pip install / py -3 -m pip install }
    for j := first to n - 3 do
      if (toks[j] = '-m') and (toks[j + 1] = 'pip') and (toks[j + 2] = 'install') then
        Exit(True);
    if first + 1 >= n then Continue;
    if TokIs(base, ['npm', 'yarn', 'pnpm']) and
       TokIs(toks[first + 1], ['install', 'i', 'ci', 'add']) then Exit(True);
    if TokIs(base, ['winget', 'choco', 'scoop', 'gem', 'cargo', 'brew',
                    'apt', 'apt-get', 'yum', 'dnf', 'apk']) and
       TokIs(toks[first + 1], ['install', 'add']) then Exit(True);
    if (base = 'composer') and TokIs(toks[first + 1], ['require', 'install']) then Exit(True);
    if (base = 'pacman') and (toks[first + 1] = '-s') then Exit(True);
    if (base = 'msiexec') and TokIs(toks[first + 1], ['/i', '-i']) then Exit(True);
    if (base = 'dotnet') and (toks[first + 1] = 'add') then Exit(True);
  end;
end;

function TRegistry.ExecShell(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  cmd: string;
  timeoutSec: Integer;
  timedOut: Boolean;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    cmd := JStr(o, 'command');
  finally
    o.Free;
  end;
  if TrimU(cmd) = '' then
  begin
    err := 'command 不能为空';
    Exit;
  end;
  timeoutSec := toolTimeoutSec;
  if IsDepInstallCommand(cmd) then
    timeoutSec := depTimeoutSec;
  Result := RunShellCommand(cmd, GetWorkDir, timeoutSec, timedOut, err);
  Result := TruncateU(Result, maxToolOutput);
  if timedOut then
    err := Format('命令超时（> %d 秒）', [timeoutSec])
  else if err = '' then
    err := '';
end;

{ 后台启动：不等、不收输出，只把 PID 报回去。
  和 ExecShell 共用参数解析与只读/审批口径，区别只在执行原语。 }
{ ---- 子 AGENT 调用 ---- }

function TRegistry.ExecCallSubAgent(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  nm, task: string;
begin
  Result := '';
  err := '';
  if not Assigned(FSubAgentFn) then
  begin
    err := '子 AGENT 未启用（团队模式关闭或没有配置子 AGENT）';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    nm := TrimU(JStr(o, 'name'));
    task := JStr(o, 'task');
  finally
    o.Free;
  end;
  if nm = '' then
  begin
    err := 'name 不能为空';
    Exit;
  end;
  if TrimU(task) = '' then
  begin
    err := 'task 不能为空';
    Exit;
  end;
  Result := FSubAgentFn(nm, task, err);
end;

type
  { 并行派发用的小线程：只持有回调 + 入参，结果写回自己的字段 }
  { 并行派发用的小线程：只持有回调 + 入参，结果写回自己的字段。
    每个线程跑完自己上报一次进度 —— 这样界面不用等全部 WaitFor 结束
    才知道「第 3 个已经做完了」。 }
  TDispatchThread = class(TThread)
  public
    Fn: TSubAgentFn;
    Name, Task, Res, Err: string;
    Idx, Total: Integer;
    OnDone: TDispatchProgressFn;
    ShouldCancel: TShouldCancelFn;
    StartedAt: QWord;
    ElapsedMs: Integer;
    { 每个成员一跑完就自己落盘：进程被杀时至少已完成的那几份还在。
      原来所有结果只在内存里，ExecDispatchTasks 全部 WaitFor 完才拼成
      一个字符串返回给模型 —— 中途被杀就全没了。 }
    OutDir: string;
    RunID: string;
    OutFile: string;
    procedure SaveOut;
    procedure Execute; override;
  end;

{ 把这一路的结果写成一个 md。文件名带上序号与名字（名字里的非法字符换掉），
  目录不存在就建。写失败不影响主流程 —— 落盘是保险，不是功能依赖。 }
procedure TDispatchThread.SaveOut;
begin
  { 落盘格式统一到 wxutil.WriteMemberReport：与团队试跑页同一套，
    以后加字段（比如 token 数）只改一处。 }
  OutFile := WriteMemberReport(OutDir,
    Format('%.2d-%s', [Idx, SafeFileStem(Name)]),
    Name, RunID, Task, Res, Format('%d/%d', [Idx, Total]), ElapsedMs);
end;

procedure TDispatchThread.Execute;
var
  t0: QWord;
begin
  Res := '';
  Err := '';
  t0 := GetTickCount64;
  StartedAt := t0;

  { 用户已经按了停止：还没开跑的这一路直接不跑。
    已经跑起来的没法从中途掐断（HTTP 请求在阻塞中），
    但它们跑完会把结果丢掉，见下面的 Done 判定。 }
  if Assigned(ShouldCancel) and ShouldCancel() then
  begin
    Res := '';
    Err := '已取消（未开始）';
    ElapsedMs := 0;
    if Assigned(OnDone) then
      OnDone(Idx, Total, Name, 'fail', Name + '：已取消，未开始');
    Exit;
  end;

  try
    Res := Fn(Name, Task, Err);
  except
    on E: Exception do
      Err := E.ClassName + ': ' + E.Message;
  end;

  { 跑的过程中被取消了：结果作废。
    不落盘也不上报「完成」—— 半路掐断的结论如果当成正常产出，
    汇总里会把一份不完整的东西当结论用。 }
  if Assigned(ShouldCancel) and ShouldCancel() then
  begin
    Err := '已取消';
    Res := '';
    ElapsedMs := Integer(GetTickCount64 - t0);
    if Assigned(OnDone) then
      OnDone(Idx, Total, Name, 'fail', Name + '：已取消');
    Exit;
  end;
  ElapsedMs := Integer(GetTickCount64 - t0);
  { 先落盘再上报：上报的文本里要带上产出路径，用户能直接点开看 }
  if TrimU(Err) = '' then
    SaveOut;
  { 上报放在这里（成员线程自己发），不是等主控 WaitFor 完再统一发。
    这样慢的那个还在跑时，快的几个已经在界面上变成「完成」了。 }
  if Assigned(OnDone) then
  begin
    if TrimU(Err) <> '' then
      OnDone(Idx, Total, Name, 'fail', Format('%s 失败：%s', [Name, Err]))
    else
    begin
      if TrimU(OutFile) <> '' then
        OnDone(Idx, Total, Name, 'done',
          Format('%s 完成：%d 字，耗时 %s → %s',
            [Name, Length(Res), FloatToStrF(ElapsedMs / 1000, ffFixed, 6, 1),
             ExtractFileName(OutFile)]))
      else
        OnDone(Idx, Total, Name, 'done',
          Format('%s 完成：%d 字，耗时 %s',
            [Name, Length(Res), FloatToStrF(ElapsedMs / 1000, ffFixed, 6, 1)]));
    end;
  end;
end;

function TRegistry.ExecDispatchTasks(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  arr: TJSONArray;
  i, n, k: Integer;
  threads: array of TDispatchThread;
  sl: TStringList;
  item: TJSONObject;
  runID, outDir: string;
  cancelled, allDone: Boolean;
begin
  Result := '';
  err := '';
  if not Assigned(FSubAgentFn) then
  begin
    err := '子 AGENT 未启用（团队模式关闭或没有配置子 AGENT）';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    arr := JArr(o, 'tasks');
    if (arr = nil) or (arr.Count = 0) then
    begin
      err := 'tasks 不能为空';
      Exit;
    end;
    n := arr.Count;

    { 本次派发的落盘目录：<工作目录>\dispatch\<时间戳>
      每个成员一跑完就写进这里，进程被杀时已完成的那几份还在。 }
    runID := FormatDateTime('yyyymmdd-hhnnss', Now);
    outDir := IncludeTrailingPathDelimiter(GetWorkDir) +
      'dispatch' + PathDelim + runID;

    SetLength(threads, n);
    for i := 0 to n - 1 do
    begin
      threads[i] := TDispatchThread.Create(True);
      threads[i].FreeOnTerminate := False;
      threads[i].Fn := FSubAgentFn;
      threads[i].Idx := i + 1;
      threads[i].Total := n;
      threads[i].OnDone := FDispatchProgress;
      threads[i].ShouldCancel := FShouldCancel;
      threads[i].OutDir := outDir;
      threads[i].RunID := runID;
      if (arr.Items[i] <> nil) and (arr.Items[i].JSONType = jtObject) then
      begin
        item := TJSONObject(arr.Items[i]);
        threads[i].Name := TrimU(JStr(item, 'name'));
        threads[i].Task := JStr(item, 'task');
      end;
    end;

    { 先统一起跑，再逐个报「起始」：调度和上报分开，
      免得某个线程跑得太快，在后面的线程还没 Start 时就报完成，
      界面看到的顺序会莫名其妙。 }
    for i := 0 to n - 1 do
      threads[i].Start;
    LogInfo('dispatch', '开始派发 %d 个子任务，输出目录 %s', [n, outDir]);
    if Assigned(FDispatchProgress) then
      for i := 0 to n - 1 do
        FDispatchProgress(i + 1, n, threads[i].Name, 'start',
          Format('%s 起跑（%d/%d）', [threads[i].Name, i + 1, n]));
    { 全部等完再汇总：顺序按请求顺序，方便模型对照。

      不用 WaitFor 死等：dispatch_tasks 是一次工具调用，Agent 的 Stopped
      标志在工具返回之前根本轮不到检查，死等就意味着用户按「停止」也要
      等到所有成员跑完才生效。改成 100ms 轮一次，中途发现取消就把
      还没结束的线程标记掉（它们跑完会自己发现 ShouldCancel 并作废结果）。 }
    cancelled := False;
    repeat
      allDone := True;
      for i := 0 to n - 1 do
        if not threads[i].Finished then
        begin
          allDone := False;
          Break;
        end;
      if allDone then
        Break;
      if Assigned(FShouldCancel) and FShouldCancel() then
      begin
        cancelled := True;
        Break;
      end;
      Sleep(100);
    until False;

    sl := TStringList.Create;
    try
      { 被取消时先说清楚，否则模型会把「已取消」的几条当成失败去反复重试，
        或者拿半截结果硬凑结论。 }
      if cancelled then
      begin
        sl.Add(Tr('（用户已中断本次派发，下面是已跑完的部分）',
          '(Dispatch interrupted by user; only the finished parts are below)'));
        sl.Add('');
      end;

      { 先告诉模型「东西落在哪」：它看到路径才能在做后续判断时引用，
        用户也能顺着路径去点开看。一路都没写成功就不提这句，免得给假路径。 }
      for i := 0 to n - 1 do
        if TrimU(threads[i].OutFile) <> '' then
        begin
          sl.Add(Tr('产出目录：', 'Output folder: ') + outDir);
          sl.Add('');
          Break;
        end;

      for i := 0 to n - 1 do
      begin
        sl.Add(Format('===== [%d] %s =====', [i + 1, threads[i].Name]));
        if TrimU(threads[i].OutFile) <> '' then
          sl.Add(Tr('文件：', 'File: ') + ExtractFileName(threads[i].OutFile));
        if TrimU(threads[i].Err) <> '' then
          sl.Add(Tr('（失败）', '(failed) ') + threads[i].Err)
        else
        begin
          k := Length(threads[i].Res);
          if k > 12000 then
          begin
            { 截断时一定要说清「全文在哪」：以前截了就没了，
              模型只能拿到前 12000 字，后面的结论直接丢。
              现在全文已经落盘，截断的只是喂给模型的那一份。 }
            if TrimU(threads[i].OutFile) <> '' then
              sl.Add(Format(Tr('（结果 %d 字，此处只贴前 %d 字；全文见 %s）',
                '(result %d chars, first %d shown; full text in %s)'),
                [k, 12000, ExtractFileName(threads[i].OutFile)]))
            else
              sl.Add(Format(Tr('（结果 %d 字，此处只贴前 %d 字）',
                '(result %d chars, first %d shown)'), [k, 12000]));
            sl.Add(Copy(threads[i].Res, 1, 12000));
          end
          else
            sl.Add(threads[i].Res);
        end;
        sl.Add('');
      end;
      Result := sl.Text;
    finally
      sl.Free;
    end;
  finally
    { 先等线程真的结束再释放：取消时会提前跳出等待循环，
      此时线程可能还在跑（HTTP 请求卡在阻塞里），直接 Free 会踩已释放的内存。 }
    for i := 0 to High(threads) do
      if threads[i] <> nil then
        threads[i].WaitFor;
    for i := 0 to High(threads) do
      threads[i].Free;
    o.Free;
  end;
end;

function TRegistry.ExecShellAsync(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  cmd: string;
  pid: DWORD;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    cmd := JStr(o, 'command');
  finally
    o.Free;
  end;
  if TrimU(cmd) = '' then
  begin
    err := 'command 不能为空';
    Exit;
  end;
  { 用户可能习惯性在结尾带 & 或 start，这里剥掉：后台化是本工具的职责，
    留着 & 会让 cmd 把它当命令分隔符，反而起不到后台作用。 }
  cmd := TrimU(cmd);
  while (Length(cmd) > 1) and (cmd[Length(cmd)] = '&') do
  begin
    SetLength(cmd, Length(cmd) - 1);
    cmd := TrimU(cmd);
  end;
  if RunDetached(cmd, GetWorkDir, pid, err) then
    Result := Format('已在后台启动（PID %d）。该进程在后台独立运行，本工具不返回它的输出；' +
      '需要停止时用 shell_execute 执行 taskkill /PID %d /F。', [pid, pid]);
end;

function TRegistry.ExecVBS(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  script, extra, tmp: string;
  timedOut: Boolean;
  code: Integer;
  body: RawByteString;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    script := JStr(o, 'script');
    extra := JStr(o, 'args');
  finally
    o.Free;
  end;
  if TrimU(script) = '' then
  begin
    err := 'script 不能为空';
    Exit;
  end;
  tmp := NewTempScript('.vbs');
  body := EncodeUTF16LEBOM(script);
  if not WriteFileText(tmp, string(body)) then
  begin
    err := '写临时脚本失败';
    Exit;
  end;
  try
    Result := RunCapture(CscriptPath, '//nologo //E:vbscript "' + tmp + '" ' + extra,
      GetWorkDir, toolTimeoutSec, code, timedOut, err);
    Result := TruncateU(Result, maxToolOutput);
    if timedOut then
      err := Format('VBS 执行超时（> %d 秒）', [toolTimeoutSec]);
  finally
    RemoveFileU(tmp);
  end;
end;

function TRegistry.ExecPS(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  script, extra, tmp, ps: string;
  timedOut: Boolean;
  code: Integer;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    script := JStr(o, 'script');
    extra := JStr(o, 'args');
  finally
    o.Free;
  end;
  if TrimU(script) = '' then
  begin
    err := 'script 不能为空';
    Exit;
  end;
  tmp := NewTempScript('.ps1');
  // UTF-8 BOM：PowerShell 才会按 UTF-8 读
  if not WriteFileText(tmp, #$EF#$BB#$BF + script) then
  begin
    err := '写临时脚本失败';
    Exit;
  end;
  ps := FEnv.Caps.PowerShellPath;
  if ps = '' then
    ps := 'powershell.exe';
  try
    Result := RunCapture(ps, '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
      tmp + '" ' + extra, GetWorkDir, toolTimeoutSec, code, timedOut, err);
    // 老版本 PowerShell 不认 -ExecutionPolicy，去掉重试一次
    if (not timedOut) and (err <> '') and (Pos('executionpolicy', LowerCase(Result)) > 0) then
      Result := RunCapture(ps, '-NoProfile -NonInteractive -File "' + tmp + '" ' + extra,
        GetWorkDir, toolTimeoutSec, code, timedOut, err);
    Result := TruncateU(Result, maxToolOutput);
    if timedOut then
      err := Format('PowerShell 执行超时（> %d 秒）', [toolTimeoutSec]);
  finally
    RemoveFileU(tmp);
  end;
end;

function TRegistry.ExecInterp(const kind, argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  code, extra, fileArg, run, exe, ext, tmp: string;
  timedOut, useTmp: Boolean;
  exitCode: Integer;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    code := JStr(o, 'code');
    extra := JStr(o, 'args');
    fileArg := TrimU(JStr(o, 'file'));
  finally
    o.Free;
  end;

  if kind = 'node' then
  begin
    exe := FEnv.Caps.NodePath;
    ext := '.js';
  end
  else
  begin
    exe := FEnv.Caps.PythonPath;
    ext := '.py';
  end;
  if exe = '' then
  begin
    err := '本机没有可用的 ' + DepTitle(kind) + ' 解释器，' + kind + ' 工具不可用';
    Exit;
  end;

  useTmp := False;
  if fileArg <> '' then
  begin
    { 相对路径按工作目录解析：子进程的 cwd 就是工作目录，但这里要先确认文件在不在，
      否则只会拿到「找不到文件」的含糊报错 }
    run := fileArg;
    if not FileExistsU(run) then
      run := PathJoin(GetWorkDir, fileArg);
    if not FileExistsU(run) then
    begin
      err := '脚本不存在：' + fileArg;
      Exit;
    end;
  end
  else
  begin
    if TrimU(code) = '' then
    begin
      err := 'code 与 file 至少要给一个';
      Exit;
    end;
    { 无 BOM 的 UTF-8：Python 3 与 Node 都按 UTF-8 读源码。
      Python 2 需要在脚本第一行自己写 # -*- coding: utf-8 -*- }
    tmp := NewTempScript(ext);
    if not WriteFileText(tmp, code) then
    begin
      err := '写临时脚本失败：' + tmp;
      Exit;
    end;
    run := tmp;
    useTmp := True;
  end;

  try
    Result := RunCapture(exe, '"' + run + '" ' + extra, GetWorkDir, toolTimeoutSec,
      exitCode, timedOut, err);
    Result := TruncateU(Result, maxToolOutput);
    if timedOut then
      err := Format('%s 执行超时（> %d 秒），进程已结束', [DepTitle(kind), toolTimeoutSec])
    else if TrimU(Result) = '' then
      Result := Format('（%s 执行完成，退出码 %d，无输出）', [DepTitle(kind), exitCode])
    else if exitCode <> 0 then
      Result := Result + Format(#10'（%s 退出码 %d）', [DepTitle(kind), exitCode]);
  finally
    if useTmp then
      RemoveFileU(tmp);
  end;
end;

{ ---------------------------------------------------------------- 数据脚本 }


{ 只接受纯数字与字母构成的短 token，其余一律拒绝。
  成员传来的参数会拼进命令行，不加约束就能塞 && 或 | 执行任意命令。 }

function SafeToken(const s: string; maxLen: Integer): Boolean;
var
  i: Integer;
begin
  Result := False;
  if (s = '') or (Length(s) > maxLen) then
    Exit;
  for i := 1 to Length(s) do
    if not (((s[i] >= '0') and (s[i] <= '9')) or
            ((s[i] >= 'a') and (s[i] <= 'z')) or
            ((s[i] >= 'A') and (s[i] <= 'Z'))) then
      Exit;
  Result := True;
end;


{ 找数据脚本：先在 <技能目录>\*\name.py 下找，其次 <exe>\tools\name.py。

  脚本跟着技能走，技能自包含 —— 拷走或删掉一个技能目录，
  它能用的脚本也跟着走，不会在 tools 里留孤儿文件。 }
function TRegistry.FindDataScript(const name: string): string;
var
  sr: TSearchRec;
  base, cand: string;
  found: Boolean;
begin
  Result := '';

  { 1) 技能目录下的各个子目录里找 }
  if FSkills <> nil then
  begin
    base := FSkills.SkillsDir;
    if DirectoryExists(base) then
    begin
      found := FindFirst(IncludeTrailingPathDelimiter(base) + '*',
        faDirectory, sr) = 0;
      if found then
      try
        repeat
          if ((sr.Attr and faDirectory) <> 0) and
             (sr.Name <> '.') and (sr.Name <> '..') then
          begin
            cand := IncludeTrailingPathDelimiter(base) +
              IncludeTrailingPathDelimiter(sr.Name) + name + '.py';
            if FileExists(cand) then
            begin
              Result := cand;
              Exit;
            end;
          end;
        until FindNext(sr) <> 0;
      finally
        FindClose(sr);
      end;
    end;
  end;

  { 2) 兼容旧部署：exe 目录与当前目录下的 tools\ }
  cand := IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0))) +
    'tools' + PathDelim + name + '.py';
  if FileExists(cand) then
  begin
    Result := cand;
    Exit;
  end;
  cand := IncludeTrailingPathDelimiter(GetCurrentDir) +
    'tools' + PathDelim + name + '.py';
  if FileExists(cand) then
    Result := cand;
end;

{ 问脚本它支持哪些动作：跑 <script> --list-actions，解析返回的 JSON。

  为什么让脚本自报：行情有哪些动作是脚本自身的能力，改脚本就该生效；
  写死在宿主里则加一个动作要改两处、还得重编译。
  返回 nil 表示脚本没有自报能力（老脚本或跑不起来）。 }
function TRegistry.DataScriptActions(const name, path: string): TJSONObject;
var
  dep: TDepInfo;
  raw, e: string;
  code: Integer;
  timedOut: Boolean;
  d: TJSONData;
begin
  Result := nil;

  dep := DetectDep('python');
  if (not dep.Found) or (dep.Exe = '') then
    Exit;

  e := '';
  raw := RunCapture(dep.Exe, '"' + path + '" --list-actions', GetCurrentDir,
    20, code, timedOut, e);
  if timedOut or (TrimU(raw) = '') then
    Exit;

  d := JSONTryParse(raw);
  if (d = nil) or (d.JSONType <> jtObject) then
  begin
    if d <> nil then
      d.Free;
    Exit;
  end;
  Result := TJSONObject(d);
  if name = '' then ;
end;

{ 跑 tools 目录下的白名单脚本。

  为什么给成员这个而不是 shell：成员要数据，但给它一个通用 shell 等于
  把整台机器交出去 —— 它可能 rm、可能跑任意程序、可能把 Key 打出来。
  这里只放一个受控入口：脚本名必须命中白名单，每个参数都要过 SafeToken，
  拼接时用引号包住，不经过 cmd 的解释器。

  目前白名单只有 market（行情取数）。要加新脚本就在这张表里补一行，
  同时补上它允许的动作。 }
function TRegistry.RunScriptTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  script, action, symbol, n, path, exe, args: string;
  actions: TJSONObject;
  ad: TJSONData;
  aobj: TJSONObject;
  dep: TDepInfo;
  code: Integer;
  timedOut: Boolean;
  needSym: Boolean;
begin
  Result := '';
  err := '';

  o := ArgsObj(argsJSON);
  try
    script := LowerCase(TrimU(JStr(o, 'script')));
    action := LowerCase(TrimU(JStr(o, 'action')));
    symbol := TrimU(JStr(o, 'symbol'));
    n := TrimU(JStr(o, 'n'));
  finally
    o.Free;
  end;

  if script = '' then
    script := 'market';

  { 脚本名只允许字母数字：既防路径穿越，也够用 }
  if not SafeToken(script, 24) then
  begin
    err := '脚本名只能由字母数字组成，收到：' + script;
    Exit;
  end;

  path := FindDataScript(script);
  if path = '' then
  begin
    err := '找不到数据脚本：' + script + '.py';
    Exit;
  end;

  { 动作白名单来自脚本自己（--list-actions），程序里不写死。
    行情有哪些动作是脚本的能力，改脚本就该生效；写在宿主里则要改两处重编译。 }
  actions := DataScriptActions(script, path);
  if actions = nil then
  begin
    err := '脚本 ' + script + ' 没有自报能力（--list-actions 无输出），不能调用';
    Exit;
  end;
  try
    ad := actions.Find(action);
    if (ad = nil) or (ad.JSONType <> jtObject) then
    begin
      err := '不支持的 action：' + action;
      Exit;
    end;
    aobj := TJSONObject(ad);
    needSym := JBool(aobj, 'need_sym', True);
  finally
    actions.Free;
  end;

  { 参数一律过 SafeToken：只允许字母数字、长度受限。
    这两条是防注入的主要手段，与脚本自报的动作表无关。 }
  if needSym or (symbol <> '') then
  begin
    if not SafeToken(symbol, 12) then
    begin
      err := 'symbol 只能是字母数字（长度 ≤12），收到：' + symbol;
      Exit;
    end;
  end;
  if needSym and (symbol = '') then
  begin
    err := 'action ' + action + ' 需要 symbol';
    Exit;
  end;

    if n <> '' then
  begin
    if not SafeToken(n, 4) then
    begin
      err := 'n 只能是数字，收到：' + n;
      Exit;
    end;
  end;

  { 用依赖探测找解释器，比在代码里猜路径可靠 }
  dep := DetectDep('python');
  exe := dep.Exe;
  if (not dep.Found) or (exe = '') then
  begin
    err := '本机没有可用的 Python，数据脚本无法运行';
    Exit;
  end;

  args := action;
  if symbol <> '' then
    args := args + ' ' + symbol;
  if n <> '' then
    args := args + ' ' + n;

  LogInfo('script', '执行 %s：%s', [ExtractFileName(path), args]);
  Result := RunCapture(exe, '"' + path + '" ' + args, GetCurrentDir, 45,
    code, timedOut, err);
  if timedOut then
  begin
    err := '数据脚本超时（>45 秒），可能是网络不通';
    Result := '';
    Exit;
  end;
  if TrimU(Result) = '' then
  begin
    if err = '' then
      err := '数据脚本没有返回内容';
    Exit;
  end;
  Result := TruncateU(Result, maxToolOutput);
end;

function TRegistry.ReadFileTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  path, text, fullPath: string;
  raw: RawByteString;
  offset, limit, i, end_: Integer;
  lines: TStrArr;
  kind: TSniffKind;
  sb: string;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    path := JStr(o, 'path');
    offset := JInt(o, 'offset', 0);
    limit := JInt(o, 'limit', 2000);
  finally
    o.Free;
  end;
  if path = '' then
  begin
    err := 'path 不能为空';
    Exit;
  end;

  { 路径边界：规范化后必须落在白名单根内。
    成员是跑一轮的子 AGENT，没有审批关卡，读到的内容会直接进模型上下文 ——
    不加边界时提示词注入能让它读凭据文件再回传。 }
  if not PathAllowed(path, fullPath) then
  begin
    err := Format('拒绝读取：%s 不在允许的目录内。允许：%s',
      [path, JoinStr(AllowedReadRoots, ' / ')]);
    Exit;
  end;
  path := fullPath;

  if not FileExistsU(path) then
  begin
    err := '文件不存在：' + path;
    Exit;
  end;
  raw := ReadFileText(path);
  kind := SniffBytes(raw);
  if kind.Binary then
  begin
    { 图片单独说一句：模型看到「二进制文件」往往就放弃了，
      而这里其实有 read_image 可以直接看 —— 前提是这个会话真能看图。 }
    if IsImageFile(path) and VisionUsable then
      err := Format('%s 是图片（%s，%s）。要看内容请改用 read_image 工具，它会把图直接交给你看。',
        [path, kind.Kind, HumanBytes(Length(raw))])
    else if IsImageFile(path) then
      err := Format('%s 是图片（%s，%s）。当前模型不支持视觉理解，读进来也看不懂；' +
        '可以在设置里换成支持看图的模型后重试，或用 disk_usage 查看它的大小。',
        [path, kind.Kind, HumanBytes(Length(raw))])
    else
      err := Format('%s 是二进制文件（%s，%s），read_file 只能读文本。要查大小用 disk_usage',
        [path, kind.Kind, HumanBytes(Length(raw))]);
    Exit;
  end;
  if kind.Kind = 'UTF-16 LE 文本' then
    text := UTF16BytesToUTF8(raw, False)
  else if kind.Kind = 'UTF-16 BE 文本' then
    text := UTF16BytesToUTF8(raw, True)
  else
    text := AnsiToUTF8(raw);

  lines := SplitLinesU(text);
  if limit <= 0 then
    limit := 2000;
  if offset < 0 then
    offset := 0;
  if offset >= Length(lines) then
  begin
    err := Format('offset %d 超出文件行数 %d', [offset, Length(lines)]);
    Exit;
  end;
  end_ := offset + limit;
  if end_ > Length(lines) then
    end_ := Length(lines);
  sb := '';
  for i := offset to end_ - 1 do
  begin
    sb := sb + lines[i];
    if i <> end_ - 1 then
      sb := sb + #10;
  end;
  Result := TruncateU(sb, maxToolOutput);
end;

function TRegistry.WriteFileTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  path, content: string;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    path := JStr(o, 'path');
    content := JStr(o, 'content');
  finally
    o.Free;
  end;
  if path = '' then
  begin
    err := 'path 不能为空';
    Exit;
  end;
  EnsureDir(ExtractFileDir(path));
  if not WriteFileText(path, content) then
  begin
    err := '写入失败：' + path;
    Exit;
  end;
  Result := Format('已写入 %s（%d 字节）', [path, Length(content)]);
end;

function TRegistry.ListDirTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  dir, sb, kind, fullPath: string;
  e: TDirEntryArr;
  i: Integer;
begin
  Result := '';
  err := '';
  o := ArgsObj(argsJSON);
  try
    dir := JStr(o, 'path');
  finally
    o.Free;
  end;
  if dir = '' then
    dir := GetWorkDir;

  { 和 read_file 同一套边界：列目录同样能泄露文件结构 }
  if not PathAllowed(dir, fullPath) then
  begin
    err := Format('拒绝访问：%s 不在允许的目录内', [dir]);
    Exit;
  end;
  dir := fullPath;

  if not DirExistsU(dir) then
  begin
    err := '目录不存在：' + dir;
    Exit;
  end;
  e := ListDir(dir, False);
  sb := dir + #10;
  for i := 0 to High(e) do
  begin
    if e[i].IsDir then
      kind := 'D '
    else
      kind := '  ';
    sb := sb + kind + Format('%-10d', [e[i].Size]) +
      FormatDateTime('mm-dd hh:nn', e[i].Modified) + '  ' + e[i].Name + #10;
    if Length(sb) > maxToolOutput then
    begin
      sb := sb + '...(目录过大，已截断)';
      Break;
    end;
  end;
  Result := sb;
end;

function TRegistry.ProcListTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  filter, sortBy: string;
  limit: Integer;
begin
  err := '';
  o := ArgsObj(argsJSON);
  try
    filter := JStr(o, 'filter');
    sortBy := JStr(o, 'sortBy', 'mem');
    limit := JInt(o, 'limit', 40);
  finally
    o.Free;
  end;
  Result := ProcListText(filter, sortBy, limit);
end;

function TRegistry.RegReadTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  path: string;
  depth: Integer;
begin
  err := '';
  o := ArgsObj(argsJSON);
  try
    path := JStr(o, 'path');
    depth := JInt(o, 'depth', 0);
  finally
    o.Free;
  end;
  Result := RegReadText(path, depth, err);
end;

function TRegistry.DiskUsageTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  path: string;
begin
  err := '';
  o := ArgsObj(argsJSON);
  try
    path := JStr(o, 'path');
  finally
    o.Free;
  end;
  Result := DiskUsageText(path, err);
end;

function TRegistry.UseSkillTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  nm: string;
begin
  Result := '';
  err := '';
  if FSkills = nil then
  begin
    err := '技能系统未启用';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    nm := JStr(o, 'name');
  finally
    o.Free;
  end;
  Result := FSkills.Activate(nm, err);
  Result := TruncateU(Result, maxToolOutput);
end;

function TRegistry.MemoryAddTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  m: string;
begin
  Result := '';
  err := '';
  if FMem = nil then
  begin
    err := '记忆系统未启用';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    m := JStr(o, 'memory');
  finally
    o.Free;
  end;
  Result := FMem.Add(m, err);
end;

function TRegistry.MemoryListTool(out err: string): string;
var
  entries: TMemoryEntryArr;
  i: Integer;
  sb: string;
begin
  err := '';
  if FMem = nil then
  begin
    err := '记忆系统未启用';
    Exit('');
  end;
  entries := FMem.List;
  if Length(entries) = 0 then
    Exit('（还没有任何全局记忆）');
  sb := '';
  for i := 0 to High(entries) do
    sb := sb + Format('[%d] (%s) %s'#10, [i, entries[i].Date, entries[i].Memory]);
  Result := sb;
end;

function TRegistry.MemoryDeleteTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  arr: TJSONArray;
  idx: array of Integer;
  i: Integer;
  d: TJSONData;
begin
  Result := '';
  err := '';
  if FMem = nil then
  begin
    err := '记忆系统未启用';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    arr := JArr(o, 'indices');
    if arr <> nil then
      SetLength(idx, arr.Count)
    else
      SetLength(idx, 0);
    for i := 0 to Length(idx) - 1 do
      idx[i] := arr.Items[i].AsInteger;
    d := o.Find('index');
    if d <> nil then
    begin
      SetLength(idx, Length(idx) + 1);
      idx[High(idx)] := d.AsInteger;
    end;
  finally
    o.Free;
  end;
  Result := FMem.DeleteEntry(idx, err);
end;

function TRegistry.MemoAddTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  m, k: string;
  st: TMemoStore;
begin
  Result := '';
  err := '';
  st := MemoStore;
  if st = nil then
  begin
    err := '摘要记忆不可用（工作目录未设置或会话未就绪）';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    m := JStr(o, 'memory');
    k := JStr(o, 'kind');
  finally
    o.Free;
  end;
  Result := st.Add(m, k, err);
end;

function TRegistry.MemoListTool(const argsJSON: string; out err: string): string;
var
  st: TMemoStore;
  entries: TMemoEntryArr;
  o: TJSONObject;
  idxs: array of Integer;
  i, n, lim, base: Integer;
  filter, kind, sb: string;
begin
  err := '';
  st := MemoStore;
  if st = nil then
  begin
    err := Tr('摘要记忆不可用（工作目录未设置或会话未就绪）',
      'Session notes unavailable (no working folder or session not ready)');
    Exit('');
  end;

  { 按需查询：kind 过滤类型，limit 只看最近若干条。输出仍用 List 的原始下标，
    这样 memo_delete 拿到的数字和这里看到的完全一致。 }
  filter := 'all';
  lim := 0;
  o := ArgsObj(argsJSON);
  try
    kind := LowerCase(TrimU(JStr(o, 'kind')));
    if (kind = memoKindGoal) or (kind = memoKindNote) or (kind = memoKindLog) then
      filter := kind;
    lim := JInt(o, 'limit', 0);
  finally
    o.Free;
  end;
  if lim < 0 then
    lim := 0;

  entries := st.List;
  SetLength(idxs, 0);
  for i := 0 to High(entries) do
    if (filter = 'all') or (filter = entries[i].Kind) then
    begin
      SetLength(idxs, Length(idxs) + 1);
      idxs[High(idxs)] := i;
    end;
  if Length(idxs) = 0 then
    Exit(Tr('（没有匹配的摘要记忆）', '(no matching notes)'));

  base := 0;
  if (lim > 0) and (Length(idxs) > lim) then
    base := Length(idxs) - lim;
  sb := Tr('工作目录：', 'Notes folder: ') + st.Root + #10;
  sb := sb + Tr('格式：[索引] 类型 (日期) 内容；索引可直接用于 memo_delete',
    'Format: [index] kind (date) text; indexes work with memo_delete') + #10;
  if base > 0 then
    sb := sb + Format(Tr('（更早的 %d 条已省略，需要时把 limit 调大或不传）',
      '(%d older entries omitted; raise limit or omit it to see them)'), [base]) + #10;
  for n := base to High(idxs) do
  begin
    i := idxs[n];
    if entries[i].Kind = memoKindGoal then
      kind := Tr('目的', 'goal')
    else if entries[i].Kind = memoKindLog then
      kind := Tr('流水', 'log')
    else
      kind := Tr('摘要', 'note');
    sb := sb + Format('[%d] %s (%s) %s'#10,
      [i, kind, entries[i].Date, entries[i].Memory]);
  end;
  Result := sb;
end;

function TRegistry.MemoDeleteTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  arr: TJSONArray;
  idx: array of Integer;
  i: Integer;
  st: TMemoStore;
begin
  Result := '';
  err := '';
  st := MemoStore;
  if st = nil then
  begin
    err := '摘要记忆不可用（工作目录未设置或会话未就绪）';
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    arr := JArr(o, 'indices');
    if arr <> nil then
      SetLength(idx, arr.Count)
    else
      SetLength(idx, 0);
    for i := 0 to Length(idx) - 1 do
      idx[i] := arr.Items[i].AsInteger;
  finally
    o.Free;
  end;
  Result := st.Delete(idx, err);
end;

// ------------------------------------------------------------------ 视觉工具

procedure TRegistry.PendImage(const path: string);
var
  n: Integer;
begin
  if TrimU(path) = '' then
    Exit;
  FLock.Enter;
  try
    n := Length(FPendImages);
    SetLength(FPendImages, n + 1);
    FPendImages[n] := path;
  finally
    FLock.Leave;
  end;
end;

function TRegistry.TakePendingImages: TStrArr;
begin
  FLock.Enter;
  try
    Result := FPendImages;
    FPendImages := nil;
  finally
    FLock.Leave;
  end;
end;

function TRegistry.ScreenshotTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  mode, win, region, saveAs, path, shotErr: string;
begin
  Result := '';
  err := '';
  if not VisionUsable then
  begin
    err := Tr('当前模型不支持视觉理解，截图发过去也看不懂。可换一个支持看图的模型，或先在设置里打开图片上传。',
      'The current model does not understand images. Switch to a vision-capable model, or enable image upload in Settings.');
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    mode := JStr(o, 'mode');
    win := JStr(o, 'window');
    region := JStr(o, 'region');
    saveAs := JStr(o, 'path');
  finally
    o.Free;
  end;
  { saveAs 为空时由 CaptureScreen 存到 <工作目录>/.wzxp/images，
    模型拿到的是一条真实路径，用户回头也能在目录里翻到。
    刻意不藏宿主主窗口：这条路由模型触发，用户此刻多半正看着界面等结果，
    窗口一闪一闪反而碍事；界面上那个「截图」按钮才会先把自己藏起来。 }
  if not CaptureScreen(mode, win, region, saveAs, GetWorkDir, path, shotErr) then
  begin
    err := shotErr;
    Exit;
  end;
  PendImage(path);
  Result := Format(Tr('截图已就绪：%s（%s）。图片已附在本轮对话里，你下一步就能看到，不需要再调用读图工具。',
    'Screenshot ready: %s (%s). It is attached to this turn; you will see it in your next step, no need to call an image tool.'),
    [path, HumanKB(FileSizeU(path))]);
end;

function TRegistry.ReadImageTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  path, note, uri, mime, vErr: string;
  w, h, nb, rawSize: Integer;
begin
  Result := '';
  err := '';
  if not VisionUsable then
  begin
    err := Tr('当前模型不支持视觉理解，图片发过去也看不懂。可换一个支持看图的模型，或先在设置里打开图片上传。',
      'The current model does not understand images. Switch to a vision-capable model, or enable image upload in Settings.');
    Exit;
  end;
  o := ArgsObj(argsJSON);
  try
    path := JStr(o, 'path');
    note := JStr(o, 'note');
  finally
    o.Free;
  end;
  if TrimU(path) = '' then
  begin
    err := Tr('path 不能为空', 'path is required');
    Exit;
  end;
  if not FileExistsU(path) then
  begin
    err := Tr('图片不存在：', 'Image not found: ') + path;
    Exit;
  end;
  if not IsImageFile(path) then
  begin
    err := Tr('不是支持的图片格式（png / jpg / jpeg / gif / bmp）：',
      'Unsupported image format (png / jpg / jpeg / gif / bmp): ') + path;
    Exit;
  end;
  rawSize := FileSizeU(path);
  { 在这里先压一次不是为了取 data URI 用，而是为了：
     1) 立刻知道压不压得下来 —— 压不动现在就报错，别等发请求时才 400；
     2) 顺手把结果放进 wxvision 的缓存，真正发请求那一步直接命中，
        工具循环里每一步重发 messages 时不会重复解码重压。 }
  if not VisionDataURIOfFile(path, VisionLimitBytes, uri, mime, w, h, nb, vErr) then
  begin
    err := vErr;
    Exit;
  end;
  PendImage(path);
  Result := Format(Tr('已把图片交给模型：%s（%d×%d，%s，%s；原图 %s）',
    'Image handed to the model: %s (%dx%d, %s, %s; original %s)'),
    [path, w, h, mime, HumanKB(nb), HumanKB(rawSize)]);
  if vErr <> '' then
    Result := Result + #10 + vErr;
  if TrimU(note) <> '' then
    Result := Result + #10 + Tr('模型会重点看：', 'Focus: ') + note;
end;

{ ask_user：把问题与选项交给界面显示成按钮，同步等用户点一个。
  注册成工具是为了让模型主动用 —— 需要澄清时直接问，而不是猜。
  返回选中文本作为 tool 结果，模型下一轮就明确知道用户选了什么。 }
function TRegistry.AskUserTool(const argsJSON: string; out err: string): string;
var
  o: TJSONObject;
  arr: TJSONArray;
  question, answer: string;
  opts: TStrArr;
  i, n: Integer;
begin
  Result := '';
  err := '';
  o := JParseObj(argsJSON);
  try
    question := TrimU(JStr(o, 'question'));
    arr := JArr(o, 'options');
    n := 0;
    if arr <> nil then
      n := arr.Count;
    if (question = '') or (n = 0) then
    begin
      err := Tr('ask_user 需要 question 和至少一个 options',
        'ask_user needs question and at least one option');
      Exit;
    end;
    SetLength(opts, n);
    for i := 0 to n - 1 do
      if arr.Items[i].JSONType = jtString then
        opts[i] := arr.Items[i].AsString
      else
        opts[i] := '';
    if n > 8 then
      SetLength(opts, 8);    // 屏幕上放不下太多按钮，多了也没人点
  finally
    o.Free;
  end;

  if not Assigned(FChoiceFn) then
  begin
    err := Tr('当前没有界面接收用户选择（无界面模式不可用 ask_user）',
      'No UI to receive a user choice (ask_user unavailable in headless mode)');
    Exit;
  end;
  if not FChoiceFn(question, opts, answer) then
  begin
    err := Tr('用户取消或未选择', 'User cancelled or did not choose');
    Exit;
  end;
  Result := Format(Tr('用户选择：%s（问题：%s）', 'User chose: %s (question: %s)'),
    [answer, question]);
end;

end.
