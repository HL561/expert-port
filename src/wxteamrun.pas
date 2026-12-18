{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxteamrun;
{ 团队模式的**真实**执行器：把 TTeamRun 的状态机接到真接口上。

  分工：
    wxexpert.TTeamRun  —— 只做状态推进（阶段、并行、阶段门、汇总），不联网。
    wxteamrun（本单元）—— 负责「真的去调接口」，把进度通过 SetRunning /
                         SetDone / SetFailed 回报给状态机。

  这样带来的好处是：监控窗体一行都不用改就能同时演示「模拟」和「真实」，
  因为它只订阅事件，不关心事件来自哪条线程。

  线程模型（这是本单元最关键的部分）：
    · 每个成员一个 TWorker 线程，最多 max_parallel 个同时跑（信号量）。
    · 阶段门由主控线程判断：前序阶段有失败 → 后续阶段整段跳过。
    · 所有对 TTeamRun 的调用都在主控线程里做（TTeamRun 不是线程安全的），
      工作线程只负责调接口，把结果放进自己的字段，主控 WaitFor 之后统一回报。
    · 进度上报走回调（TProgressFn），由监控窗体 Synchronize 回主线程刷新界面。

  为什么不做成纯异步（每完成一个就立即回报）：
    那需要 TTeamRun 内部加锁，而它现在是「单线程调用、可预测」的简单对象 ——
    为了一点实时性把并发正确性引进来不划算。折中：按阶段并行发请求，
    全部等完再一次性回报本阶段（阶段内本来就是并行，用户看到的仍是同时开始）。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, SyncObjs, fpjson,
  wxutil, wxjson, wxtypes, wxprovider, wxexpert, wxskills, wxtools,
  wxsysenv, wxwintools, wxlog;

const
  { 单成员提示词上限：超过就截断。团队成员的 task 本来就该自包含，
    但用户可能把一大段文件内容贴进去，这里兜个底。 }
  cMaxTaskChars = 12000;

  { 成员最多允许几轮工具调用。给太小，读两份文件就用完；给太大，
    一个跑偏的成员会把时间全花在翻目录上。6 轮够「列目录 → 读 2~3 个文件」。
    超出后强制它用现有材料作答。 }
  cxDefaultMemberToolSteps = 6;

  { 单次工具输出喂回模型的字数上限。read_file 默认能吐 2000 行，
    一整份源码回灌进去很容易把上下文占满，后面就没法推理了。 }
  cMaxToolOutChars = 12000;

type
  { 进度回调。Kind: 'start' / 'done' / 'fail' / 'phase' / 'summary'
    在**工作线程**里被调用，实现方必须自己 Synchronize 回主线程。 }
  TTeamProgressFn = procedure(const kind, memberID, text: string) of object;

  { 一个成员的完整执行参数（由执行器从专家配置 + 全局 provider 推导出来） }
  TMemberJob = record
    ExpertID: string;
    Name: string;
    Phase: Integer;
    Model: string;
    BaseURL: string;
    APIKey: string;
    System: string;
    ReadOnly: Boolean;
    { 是否给这个成员工具。False = 纯一轮 Chat（老行为）。
      True = 跑工具循环，工具集见 TRegistry.MemberDefs（只读为主）。 }
    UseTools: Boolean;
  end;
  TMemberJobArr = array of TMemberJob;

  { 成员执行函数。默认 nil = 真的去调接口。
    给测试留的口子：只有注入它，才能构造「排在前面的很慢、排在后面的很快」
    这种真实环境里碰不到的调度场景，从而验证「谁先完成先腾位置」。
    elapsedMs 由实现填写，用于汇总里的耗时显示。 }
  TMemberExecFn = procedure(const job: TMemberJob; const task: string;
    out text, err: string; out elapsedMs: Integer) of object;

  { 工作线程：只调一次 Chat，把结果写进自己的字段 }
  TMemberWorker = class(TThread)
  private
    FJob: TMemberJob;
    FTask: string;
    FProv: TProvider;
    FCancel: TCriticalSection;
    FCancelled: Boolean;
    FText: string;
    FErrMsg: string;
    FFinished: Boolean;
    FElapsedMs: Integer;
    FTryCount: Integer;
    FTimeoutSec: Integer;
    FExec: TMemberExecFn;
    { 工具循环用。FReg 为 nil 表示这个成员不带工具，走原来的一轮 Chat。 }
    FReg: TRegistry;
    FMaxToolSteps: Integer;
  protected
    FStartedAt: QWord;
    function ChatWithRetry(msgs: TMessageArr; tools: TJSONArray;
      out res: TProviderResult; out err: string): Boolean;
    procedure Execute; override;
  public
    constructor Create(const job: TMemberJob; const task: string;
      TimeoutSec: Integer; exec: TMemberExecFn = nil;
      reg: TRegistry = nil);
    destructor Destroy; override;
    procedure Cancel;
    property Job: TMemberJob read FJob;
    property Text: string read FText;
    property ErrMsg: string read FErrMsg;
    property Done: Boolean read FFinished;
    property ElapsedMs: Integer read FElapsedMs;
    property TryCount: Integer read FTryCount;
  end;

  TRealTeamRun = class
  private
    FStore: TExpertStore;
    FRun: TTeamRun;
    FBaseProv: TProvider;
    FTask: string;
    { 派活前统一取好的行情数据文件（绝对路径）；空 = 没取或任务里没有股票代码。
      团队里多个成员看的是同一只票的同一批数据，所以统一取一次共享，
      不做成每个成员自己跑脚本 —— 7 个人各取一次会被接口限流，
      而且同一份数据重复拉取没有意义。 }
    FDataPackPath: string;
    FProgress: TTeamProgressFn;
    FCancelling: Boolean;
    FMaxParallel: Integer;
    FTimeoutSec: Integer;
    FThread: TThread;
    FOwnsRun: Boolean;
    { 所有跑过的 worker，DoRun 结束时统一释放。放字段而不是局部变量，
      是因为 ReportWorker 在多处被调用，局部数组传参会变成复制。 }
    FAllWorkers: array of TMemberWorker;
    FExec: TMemberExecFn;
    { 技能库。非 nil 时：专家 whitelist 里列出的技能正文会被注入成员的 system，
      同时成员也能用 use_skill 自己取（工具循环里）。 }
    FSkills: TSkillStore;
    { 成员的父 Registry（由界面注入）。非 nil 时给成员开工具循环：
      每个成员 Clone 一份独立的，工作目录与父一致，互不干扰。
      nil = 不给工具，走原来的一轮 Chat。 }
    FBaseReg: TRegistry;
    { 子 AGENT 的读取白名单是否启用。默认 True。
      宿主（示例程序）可以按配置关掉它 —— 有些场景成员确实要读工作目录之外的东西，
      与其把每个目录都塞进白名单，不如整体关掉更省事。
      关掉后成员可读本机任意路径，风险自负。 }
    FEnforceReadScope: Boolean;
    FMemberRegs: array of TRegistry;
    FDone: Boolean;
    FSummary: string;
    FErrMsg: string;
    FOnFinish: TNotifyEvent;
    procedure DoRun;
    function SaveMemberOut(const expertID, name, text: string;
      phase, elapsedMs: Integer): string;
    { 组装成员的 system：专家自己的提示 + 能力约束 + 技能正文。
      分开写是因为能力约束必须永远在场 —— 它是解释「为什么不要读文件」的，
      缺了就会出现「凭空造 shell 命令」那种输出（实测过）。 }
    function MemberSystem(const e: TExpertCfg; hasTools: Boolean): string;
    function NewMemberReg(const job: TMemberJob): TRegistry;
    { 一个成员的结果回报给状态机（成功/失败各一条事件），
      并把它挪进 allWorkers 等待最后统一释放。 }
    procedure ReportWorker(w: TMemberWorker);
    function BuildJobs(out jobs: TMemberJobArr): Boolean;
    { 派活前统一取数：跑团队配置里声明的那条脚本命令，把输出存成文件。
      程序不认识「行情」——不认股票代码、不知道要取哪些项，
      这些全在脚本与团队配置里。见实现处的说明。 }
function PrefetchMarketData(const task: string; out note: string): string;
    { 拼出某个成员的任务：原始任务 + 前序阶段各成员的结论正文。

      没有这一步的话，15 个成员各写各的、互不通气 —— 投研裁决看不到
      分析师报告，交易员看不到裁决方案，风控看不到交易方案。
      用户反馈「没看到下游用上游的结论」就是这个。

      maxPerMember 控制每个上游正文的截断长度：7 个分析师各 8000 字
      拼起来就是 5 万多字，会直接撑爆上下文。只喂结论头部（通常含
      VERDICT 和主要判断），够下游用了。 }
    function MemberTaskWithUpstream(const job: TMemberJob): string;
    procedure Fire(const kind, memberID, text: string);
  public
    constructor Create(store: TExpertStore; baseProv: TProvider;
      const teamID, task: string);
    { 用调用方准备好的状态机（监控窗体要一边跑一边画，必须共用同一个
      TTeamRun，否则事件全落在执行器自己那份日志里，界面永远看不到）。 }
    constructor CreateWith(store: TExpertStore; baseProv: TProvider;
      run: TTeamRun);
    destructor Destroy; override;
    { 开始执行（异步，立即返回）。完成后置 Done 并回调 OnFinish }
    procedure Start;
    procedure Cancel;
    property Run: TTeamRun read FRun;
    property Progress: TTeamProgressFn read FProgress write FProgress;
    property OnFinish: TNotifyEvent read FOnFinish write FOnFinish;
    property Done: Boolean read FDone;
    property Summary: string read FSummary;
    property ErrMsg: string read FErrMsg;
    property MaxParallel: Integer read FMaxParallel write FMaxParallel;
    { 成员执行钩子。nil（默认）= 真调接口；只在测试里注入。 }
    property ExecFn: TMemberExecFn read FExec write FExec;
    property Skills: TSkillStore read FSkills write FSkills;
    property EnforceReadScope: Boolean
      read FEnforceReadScope write FEnforceReadScope;
    { 成员的父 Registry。需要给成员工具时由界面传进来（通常是当前会话的 Reg）。
      不传 = 不给成员工具（只跑一次性 Chat）。 }
    property BaseRegistry: TRegistry read FBaseReg write FBaseReg;
    property TimeoutSec: Integer read FTimeoutSec write FTimeoutSec;
    { 测试用：给一个成员任务，看拼出来的最终任务。不启动线程、不联网。 }
    function MemberTaskFor(const job: TMemberJob): string;
    { 测试用：直接触发派活前的取数，返回数据包路径（取不到为空）。 }
    function PrefetchForTest(const task: string; out note: string): string;
  end;

implementation

{ ============================ TMemberWorker ============================ }

constructor TMemberWorker.Create(const job: TMemberJob; const task: string;
  TimeoutSec: Integer; exec: TMemberExecFn = nil; reg: TRegistry = nil);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FJob := job;
  FTask := task;
  FCancel := TCriticalSection.Create;
  FCancelled := False;
  FFinished := False;
  FText := '';
  FErrMsg := '';
  FElapsedMs := 0;
  FTryCount := 0;
  FExec := exec;
  FReg := reg;
  FMaxToolSteps := cxDefaultMemberToolSteps;
  if TimeoutSec <= 0 then
    FTimeoutSec := cxDefaultMemberTimeout
  else
    FTimeoutSec := TimeoutSec;

  FProv := TProvider.Create;
  FProv.BaseURL := job.BaseURL;
  FProv.APIKey := job.APIKey;
  FProv.Model := job.Model;
  { 成员不流式：一是没必要（结果要整段落盘），二是流式回调要跨线程，
    在真实执行器里只是多一处出错的地方。 }
  FProv.Stream := False;
  FProv.ContextWindow := 0;
end;

destructor TMemberWorker.Destroy;
begin
  FProv.Free;
  FCancel.Free;
  inherited Destroy;
end;

procedure TMemberWorker.Cancel;
begin
  FCancel.Enter;
  try
    FCancelled := True;
  finally
    FCancel.Leave;
  end;
end;

{ 一次 Chat，带网络重试与超时看门狗。
  抽出来是因为成员可能跑多轮（工具循环），每轮都要同样的重试语义，
  抄三遍必然有一处漏掉取消检查。 }
function TMemberWorker.ChatWithRetry(msgs: TMessageArr; tools: TJSONArray;
  out res: TProviderResult; out err: string): Boolean;
var
  retryable: Boolean;
  attempt, maxAttempts, backoffMs: Integer;
  waited, remaining: Int64;
begin
  Result := False;
  res.Text := '';
  maxAttempts := 3;
  attempt := 0;
  while True do
  begin
    Inc(attempt);
    FTryCount := attempt;

    { 按剩余时间设置本次请求的超时。

      原来 HTTP 层固定 180 秒接收超时、成员看门狗 300 秒 —— 对不上：
      流式响应只要持续吐字就不断续期，能一直跑下去；
      而非流式时 HTTP 先超时返回错误，看门狗还没到点。
      这里把「还剩多少时间」告诉 HTTP 层，两者才对得上。 }
    if FTimeoutSec > 0 then
    begin
      waited := Int64(GetTickCount64) - Int64(FStartedAt);
      remaining := Int64(FTimeoutSec) * 1000 - waited;
      if remaining < 1000 then
        remaining := 1000;
      FProv.TimeoutMs := Integer(remaining);
    end;

    res := FProv.Chat(msgs, tools, nil, nil, err, retryable);
    if TrimU(err) = '' then
    begin
      Result := True;
      Break;
    end;

    { 超时看门狗：Chat 不暴露超时参数，只能在返回后按累计耗时判定，
      避免一个成员无限拖住整个阶段。 }
    waited := Int64(GetTickCount64) - Int64(FStartedAt);
    if waited >= Int64(FTimeoutSec) * 1000 then
    begin
      err := Format('超时：%d 秒内未完成（上限 %d 秒），已放弃',
        [waited div 1000, FTimeoutSec]);
      Break;
    end;

    if FCancelled then
    begin
      err := '已取消';
      Break;
    end;

    if (not retryable) or (attempt >= maxAttempts) then
    begin
      if retryable and (attempt >= maxAttempts) then
        err := Format('%s（已重试 %d 次）', [err, attempt - 1]);
      Break;
    end;

    { 退避：2s、4s，可被取消打断 }
    backoffMs := 2000 * attempt;
    while (backoffMs > 0) and (not FCancelled) do
    begin
      if backoffMs > 200 then
        Sleep(200)
      else
        Sleep(backoffMs);
      Dec(backoffMs, 200);
    end;
    if FCancelled then
    begin
      err := '已取消';
      Break;
    end;
  end;
end;

{ 把这一轮的 assistant 消息与工具结果接回消息序列 }
procedure AppendAssistant(const res: TProviderResult; var msgs: TMessageArr);
var
  m: TMessage;
begin
  m := NewMessage(RoleAssistant, res.Text);
  m.ToolCalls := res.ToolCalls;
  AddMessage(msgs, m);
end;

procedure TMemberWorker.Execute;
var
  msgs: TMessageArr;
  res: TProviderResult;
  err: string;
  sysText: string;
  taskText: string;
  defs: TJSONArray;
  step: Integer;
  i: Integer;
  tc: TToolCall;
  toolOut, toolErr: string;
  sb: TStringList;
  usedTools: Boolean;
  tm: TMessage;
  defCount: Integer;
  toolLog: TStringList;
begin
  FStartedAt := GetTickCount64;
  try
    { 测试注入：完全走外部实现，不碰网络 }
    if Assigned(FExec) then
    begin
      FExec(FJob, FTask, FText, FErrMsg, FElapsedMs);
      FFinished := True;
      Exit;
    end;

    sysText := TrimU(FJob.System);
    if sysText = '' then
      sysText := Format('你是「%s」，只负责完成交给你的单项任务。' +
        '直接给出结果本身，不要寒暄、不要复述任务。', [FJob.Name]);

    taskText := FTask;
    if Length(taskText) > cMaxTaskChars then
      taskText := Copy(taskText, 1, cMaxTaskChars) + #10'……（任务过长已截断）';

    msgs := nil;
    AddMessage(msgs, NewMessage(RoleSystem, sysText));
    AddMessage(msgs, NewMessage(RoleUser, taskText));

    { 工具定义：只有 FReg 非 nil 时才给。FReg 为 nil 走原来的一轮 Chat，
      行为与加工具之前完全一致（老配置、模拟路径都不受影响）。 }
    defs := nil;
    defCount := 0;
    if FReg <> nil then
    begin
      defs := FReg.MemberDefs;
      defCount := defs.Count;
    end;

    usedTools := False;
    toolLog := TStringList.Create;
    sb := TStringList.Create;
    try
      { 工具循环。没有工具时这一圈就是一次 Chat，跟原来一样。
        有工具时最多 cxDefaultMemberToolSteps 轮，防止跑偏的成员无限翻目录。 }
      step := 0;
      while True do
      begin
        if FCancelled then
        begin
          FErrMsg := '已取消';
          Break;
        end;

        if not ChatWithRetry(msgs, defs, res, err) then
        begin
          FErrMsg := err;
          Break;
        end;

        { 模型没要求调工具 → 这就是最终答复 }
        if (Length(res.ToolCalls) = 0) or (FReg = nil) then
        begin
          FText := TrimU(res.Text);
          Break;
        end;

        Inc(step);
        { 轮数用完：把已拿到的材料回灌一句，逼它现在就作答 }
        if step > FMaxToolSteps then
        begin
          AddMessage(msgs, NewMessage(RoleUser,
            '工具调用次数已用完。请基于目前已获得的材料直接给出结论；' +
            '材料不足的部分写「未确认」。不要再请求调用工具。'));
          if not ChatWithRetry(msgs, nil, res, err) then
          begin
            FErrMsg := err;
            Break;
          end;
          FText := TrimU(res.Text);
          Break;
        end;

        usedTools := True;
        AppendAssistant(res, msgs);

        { 逐个执行本轮请求的工具，结果按 tool_call id 回灌 }
        for i := 0 to High(res.ToolCalls) do
        begin
          tc := res.ToolCalls[i];
          toolErr := '';
          toolOut := '';
          { 记一笔「读什么、成没成」：事后核对结论有没有依据时全靠这个 }
          if toolLog <> nil then
            toolLog.Add('- ' + tc.Name + ' ' + TrimU(tc.Arguments));
          if FReg.IsReadOnlyTool(tc.Name) or SameText(tc.Name, 'write_file') then
            toolOut := FReg.Execute(tc.Name, tc.Arguments, toolErr)
          else
            toolErr := '成员不可用这个工具：' + tc.Name;
          if TrimU(toolErr) <> '' then
            toolOut := 'ERROR: ' + toolErr;
          if Length(toolOut) > cMaxToolOutChars then
            toolOut := Copy(toolOut, 1, cMaxToolOutChars) + #10'……（输出过长已截断）';
          { 没有 NewToolMessage 这个构造函数：工具结果就是一条 role=tool 的消息，
            靠 ToolCallID 挂回对应的调用。 }
          tm := NewMessage(RoleTool, toolOut);
          tm.ToolCallID := tc.ID;
          AddMessage(msgs, tm);
          if FCancelled then
            Break;
        end;

        if FCancelled then
        begin
          FErrMsg := '已取消';
          Break;
        end;
      end;

      { 用了工具就把调用记录附在正文末尾：结论有没有依据，一眼看得出 }
      if usedTools and (toolLog.Count > 0) then
        FText := FText + #10#10 + '---'#10#10 + '### 工具调用记录'#10 +
          toolLog.Text;
    finally
      sb.Free;
      toolLog.Free;
    end;

    if (TrimU(FErrMsg) = '') and (TrimU(FText) = '') then
      FErrMsg := '接口返回了空内容';
  except
    on E: Exception do
      FErrMsg := E.ClassName + ': ' + E.Message;
  end;
  FElapsedMs := Integer(Int64(GetTickCount64) - Int64(FStartedAt));
  FFinished := True;
end;

{ ============================ TRealTeamRun ============================ }

constructor TRealTeamRun.Create(store: TExpertStore; baseProv: TProvider;
  const teamID, task: string);
var
  t: TTeamCfg;
begin
  inherited Create;
  FStore := store;
  FBaseProv := baseProv;
  FTask := task;
  FOwnsRun := True;
  FRun := TTeamRun.Create(store, teamID, task, False);
  FMaxParallel := store.Mode.MaxParallel;
  if FMaxParallel <= 0 then
    FMaxParallel := cxDefaultMaxParallel;
  FTimeoutSec := store.Mode.MemberTimeout;
  if FTimeoutSec <= 0 then
    FTimeoutSec := cxDefaultMemberTimeout;
  FDone := False;
  FErrMsg := '';
  FSummary := '';
  FCancelling := False;
  { 默认启用子 AGENT 读取白名单。字段默认值是 False（零值），
    不显式设成 True 就等于默认关闭边界 —— 那是危险方向。 }
  FEnforceReadScope := True;
end;

{ 共用调用方的状态机：这里不 Free 它（FRun 归调用方）。
  用一个标记记住归属，避免 Destroy 里重复释放。 }
constructor TRealTeamRun.CreateWith(store: TExpertStore; baseProv: TProvider;
  run: TTeamRun);
begin
  inherited Create;
  FStore := store;
  FBaseProv := baseProv;
  if run <> nil then
  begin
    FRun := run;
    FOwnsRun := False;
    FTask := run.Snapshot.Task;
  end;
  FMaxParallel := store.Mode.MaxParallel;
  if FMaxParallel <= 0 then
    FMaxParallel := cxDefaultMaxParallel;
  FTimeoutSec := store.Mode.MemberTimeout;
  if FTimeoutSec <= 0 then
    FTimeoutSec := cxDefaultMemberTimeout;
  FDone := False;
  FErrMsg := '';
  FSummary := '';
  FCancelling := False;
  FEnforceReadScope := True;
end;

destructor TRealTeamRun.Destroy;
begin
  Cancel;
  if FThread <> nil then
  begin
    FThread.WaitFor;
    FThread.Free;
  end;
  if FOwnsRun then
    FRun.Free;
  inherited Destroy;
end;

procedure TRealTeamRun.Fire(const kind, memberID, text: string);
begin
  if Assigned(FProgress) then
    FProgress(kind, memberID, text);
end;

{ 把相对路径补成绝对路径。已经是绝对路径就原样返回。 }
function AbsoluteOf(const root, rel: string): string;
begin
  Result := rel;
  if (rel = '') or (root = '') then
    Exit;
  { 盘符开头（C:\）或 UNC（\\）就是绝对路径 }
  if ((Length(rel) >= 2) and (rel[2] = ':')) or
     ((Length(rel) >= 2) and (rel[1] = '\') and (rel[2] = '\')) then
    Exit;
  Result := PathJoin(root, rel);
  { root 本身可能是相对的（数据根传的是 ".wzxp"）。
    成员的工作目录未必和进程工作目录一致，所以这里要再补成完整路径，
    否则 read_file 拿到 "..\..\teams\..." 这种还会失败。 }
  if (Length(Result) >= 2) and (Result[2] = ':') then
    Exit;
  Result := ExpandFileName(Result);
end;

{ 拼出成员的任务：原始任务 + 说明他所处的编排位置 + 上游产出清单。

  为什么不把上游正文直接贴进来：
    7 个分析师的报告各几千字，全塞进下游会被截断（cMaxTaskChars=12000），
    结果下游只看到前两个人的半截内容，反而更糟。
    成员有 read_file，让它自己决定读哪些、读多少，比硬塞合适。

  为什么要告诉他编排位置：
    成员只拿到 system + 一条 task，不知道自己是第几棒、前面有谁、
    后面会交给谁。不知道位置就没法判断「要不要先看别人的结论」——
    实测没这段说明时，裁决会以为「任务里没给材料」而去查工作目录。
  给出阶段、总阶段数、前后都有谁，它自己就能判断该不该读上游。 }
function TRealTeamRun.MemberTaskFor(const job: TMemberJob): string;
begin
  Result := MemberTaskWithUpstream(job);
end;

function TRealTeamRun.PrefetchForTest(const task: string;
  out note: string): string;
begin
  FDataPackPath := PrefetchMarketData(task, note);
  Result := FDataPackPath;
end;

function TRealTeamRun.MemberTaskWithUpstream(const job: TMemberJob): string;
var
  snap: TRunLog;
  i, m: Integer;
  totalPhases, memberIdxInPhase, memberCountInPhase: Integer;
  phs: TIntArr;
  upList, sameList, laterList, block: string;
  hasUpDone: Boolean;
begin
  Result := FTask;

  snap := FRun.Snapshot;
  phs := FStore.PhasesOf(FRun.Team);
  totalPhases := Length(phs);

  { 本阶段里有几个人、自己是第几个 }
  memberCountInPhase := 0;
  memberIdxInPhase := 0;
  for i := 0 to High(snap.Members) do
    if snap.Members[i].Phase = job.Phase then
    begin
      Inc(memberCountInPhase);
      if snap.Members[i].ID = job.ExpertID then
        memberIdxInPhase := memberCountInPhase;
    end;

  { 上游：前序阶段的所有成员。
    已完成的给出文件路径，没完成的也列出来（标状态不给路径）——
    成员需要知道「前面有谁」，这和「谁已经交了」是两件事。
    只列已完成的话，第一棒还没跑时第二棒会以为根本没有上游。 }
  upList := '';
  hasUpDone := False;
  for i := 0 to High(snap.Members) do
  begin
    if snap.Members[i].Phase >= job.Phase then
      Continue;
    if snap.Members[i].State = msDone then
    begin
      hasUpDone := True;
      { 给绝对路径。OutFile 是相对 experts 目录的，而成员的工作目录
        是别处（通常是仓库根），给相对路径它 read_file 会返回「不存在」——
        实测裁决就是因为这个报告「上游文件均不存在」，白白浪费了一棒。 }
      upList := upList + Format('  · 阶段 %d · %s → %s'#10,
        [snap.Members[i].Phase, snap.Members[i].Name,
         AbsoluteOf(FStore.ExpertsRoot, snap.Members[i].OutFile)]);
    end
    else
      upList := upList + Format('  · 阶段 %d · %s →（尚未完成，暂无产出）'#10,
        [snap.Members[i].Phase, snap.Members[i].Name]);
  end;

  { 同阶段的其他人（并行，互相等不到，不要指望读他们的） }
  sameList := '';
  for i := 0 to High(snap.Members) do
    if (snap.Members[i].Phase = job.Phase) and
       (snap.Members[i].ID <> job.ExpertID) then
      sameList := sameList + '  · ' + snap.Members[i].Name + #10;

  { 后面还有哪些阶段 }
  laterList := '';
  for i := 0 to High(phs) do
    if phs[i] > job.Phase then
      laterList := laterList + Format('  · 阶段 %d'#10, [phs[i]]);

  block := '';
  { 数据包：主控在派活前统一取好的行情文件。团队里所有人看同一份。 }
  if FDataPackPath <> '' then
  begin
    block := block + '=== 行情数据（已取好，直接读） ==='#10;
    block := block + '文件：' + FDataPackPath + #10;
    block := block + '内容包含：实时报价、技术指标（MA/RSI/MACD/BOLL/ATR/' +
      '波动率/区间分位/量能/低点序列）、60日K线、当日资金流、估值、龙虎榜。'#10;
    block := block + '用 read_file 读它。**不要再自己调 run_script 取数**——'#10;
    block := block + '同一份数据已经取好了，重复取只会更慢。'#10;
    block := block + '如果需要数据包里没有的（比如更长周期的K线），再用 ' +
      'run_script 单独取。'#10;
    block := block + #10;
  end;

  block := block + '=== 你在团队里的位置 ==='#10;
  block := block + Format('团队共 %d 个阶段，你在第 %d 阶段'#10,
    [totalPhases, job.Phase]);
  if memberCountInPhase > 1 then
    block := block + Format('本阶段 %d 个成员并行执行，你是其中之一（%d/%d）'#10,
      [memberCountInPhase, memberIdxInPhase, memberCountInPhase])
  else
    block := block + '本阶段只有你一个成员'#10;

  if sameList <> '' then
  begin
    block := block + #10 + '同阶段其他人（与你并行，你看不到他们的产出）：'#10;
    block := block + sameList;
  end;

  if upList <> '' then
  begin
    block := block + #10 + Format('上游（阶段 1..%d）：'#10, [job.Phase - 1]);
    block := block + upList;
  end
  else
    block := block + #10 + '上游：无（你是第一棒）'#10;

  if laterList <> '' then
  begin
    block := block + #10 + '下游（你的产出会交给他们）：'#10;
    block := block + laterList;
  end
  else
    block := block + #10 + '下游：无（你的产出直接进入汇总）'#10;

  { 是否该读上游：分情况说清楚，让成员自己判断 }
  block := block + #10 + '=== 关于上游产出 ==='#10;
  if upList = '' then
    block := block + '你是第一棒，没有上游可读，直接基于任务和自取数据作答。'#10
  else
  begin
    block := block + '上面列出的上游文件，用 read_file 按需读取。判断标准：'#10;
    block := block + '  · 你的职责需要基于别人的结论才能做（如裁决、交易方案、风控审核）'#10;
    block := block + '    → 必须读，否则你的结论没有依据。'#10;
    block := block + '  · 你的职责是独立判断（如多空双方各自论证）'#10;
    block := block + '    → 可以不读，读了反而容易被对方的框架带偏。'#10;
    block := block + '  · 只是要核对数字是否一致 → 抽读 1~2 份即可。'#10;
    block := block + #10 + '读取建议：文件较长，先读头部 100~200 行拿到结论和 VERDICT 块，'#10;
    block := block + '需要细节再用 offset 往下翻，不要一次全文读完。'#10;
    if not hasUpDone then
      block := block + #10 + '注意：上游目前没有已完成的产出（可能还在跑或已失败），'#10 +
        '这时不要空等，基于现有材料作答并注明这一点。'#10;
  end;

  Result := FTask + #10#10 + block;
end;


{ 派活前统一取数。

  这个函数刻意不认识「行情」：它不认股票代码、不知道有哪些数据项、
  也不拼数据包内容。它只做三件通用的事：
    1) 把任务写进一个临时文件（脚本自己去里面找标的）
    2) 跑团队配置里声明的那条命令
    3) 把输出存成文件，返回绝对路径

  于是「6 位数字怎么认」「要取哪几项」「数据包长什么样」全在脚本里，
  宿主程序一行都不掺。换别的领域（天气、财报）只改脚本与团队配置。

  datapack 配置形如：
    {"script":"market","action":"pack","out":"{code}_data.md"}
  其中 out 只是文件名模板；{code} 会被脚本返回的第一行里认到的代码替换，
  认不到就用时间戳。 }
{ 在一个目录（或它的一级子目录）里找 name.py，返回完整路径。
  找不到返回空串。 }
function FindSkillScript(const dir, name: string): string;
var
  sr: TSearchRec;
  base, cand: string;
begin
  Result := '';
  if (dir = '') or (not DirectoryExists(dir)) then
    Exit;
  base := IncludeTrailingPathDelimiter(dir);

  { 先直接看 dir\name.py }
  cand := base + name + '.py';
  if FileExists(cand) then
  begin
    Result := cand;
    Exit;
  end;

  { 再看一级子目录 skills\<技能>\name.py }
  if FindFirst(base + '*', faDirectory, sr) = 0 then
  try
    repeat
      if ((sr.Attr and faDirectory) <> 0) and
         (sr.Name <> '.') and (sr.Name <> '..') then
      begin
        cand := base + IncludeTrailingPathDelimiter(sr.Name) + name + '.py';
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

{ 取文本里第一段连续 6 位数字。用于给数据包起文件名。
  纯粹是字符串操作，不判断它是不是合法股票代码 —— 那是脚本的事。 }
function FirstSixDigits(const text: string): string;
var
  i, j: Integer;
  run: string;
begin
  Result := '';
  run := '';
  for i := 1 to Length(text) do
  begin
    if (text[i] >= '0') and (text[i] <= '9') then
    begin
      run := run + text[i];
      if Length(run) = 6 then
        Exit(run);
    end
    else
      run := '';
    if i > 200 then
      Break;
  end;
  { 没找到就用当前时间，保证文件名唯一 }
  j := 0;
  if j = 0 then
    Result := FormatDateTime('yyyymmdd-hhnnss', Now);
end;

function TRealTeamRun.PrefetchMarketData(const task: string;
  out note: string): string;
var
  tcfg: TTeamCfg;
  dp: TJSONObject;
  scriptName, action, outTpl, scriptPath, taskFile, outName, rawTxt, e: string;
  dep: TDepInfo;
  code: Integer;
  timedOut: Boolean;
  pack: TStringList;
  dir, fn: string;
begin
  Result := '';
  note := '';

  tcfg := FStore.TeamById(FRun.Team.ID);
  dp := tcfg.DataPack;
  if dp = nil then
  begin
    { 这个团队没声明数据需求，不取数。正常情况，不是错误。 }
    note := '该团队未声明数据包，跳过预取';
    Exit;
  end;

  scriptName := LowerCase(TrimU(JStr(dp, 'script')));
  action := LowerCase(TrimU(JStr(dp, 'action')));
  outTpl := TrimU(JStr(dp, 'out'));
  if scriptName = '' then
    scriptName := 'market';
  if action = '' then
    action := 'pack';

  { 找脚本，按可能性依次试：
      1) 注入的技能库目录
      2) <exe目录>\tools
      3) <exe目录>\..\skills      —— expert-port 那种 exe 在子目录、技能在上一级的布置
      4) <当前目录>\tools
      5) <当前目录>\.wzxp\skills   —— 命令行测试没注入技能库时走这条 }
  scriptPath := '';
  if FSkills <> nil then
    scriptPath := FindSkillScript(FSkills.SkillsDir, scriptName);
  if scriptPath = '' then
    scriptPath := FindSkillScript(IncludeTrailingPathDelimiter(
      ExtractFileDir(ParamStr(0))) + 'tools', scriptName);
  if scriptPath = '' then
    scriptPath := FindSkillScript(IncludeTrailingPathDelimiter(
      IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0))) + '..') +
      'skills', scriptName);
  if scriptPath = '' then
    scriptPath := FindSkillScript(IncludeTrailingPathDelimiter(
      GetCurrentDir) + 'tools', scriptName);
  if scriptPath = '' then
    scriptPath := FindSkillScript(IncludeTrailingPathDelimiter(
      IncludeTrailingPathDelimiter(GetCurrentDir) + '.wzxp') + 'skills',
      scriptName);
  if scriptPath = '' then
  begin
    note := '找不到数据脚本：' + scriptName + '.py';
    Exit;
  end;

  dep := DetectDep('python');
  if (not dep.Found) or (dep.Exe = '') then
  begin
    note := '本机没有可用的 Python，无法取数';
    Exit;
  end;

  { 任务写临时文件：脚本自己从里面找标的，程序不掺和 }
  taskFile := IncludeTrailingPathDelimiter(TempPathU) +
    Format('wzx_task_%d.txt', [GetTickCount]);
  if not WriteFileText(taskFile, task) then
  begin
    note := '写任务临时文件失败';
    Exit;
  end;

  try
    rawTxt := RunCapture(dep.Exe,
      '"' + scriptPath + '" ' + action + ' "' + taskFile + '"',
      GetCurrentDir, 60, code, timedOut, e);
  finally
    RemoveFileU(taskFile);
  end;

  if timedOut then
  begin
    note := '取数超时（>60 秒）';
    Exit;
  end;
  if TrimU(rawTxt) = '' then
  begin
    note := '数据脚本没有输出' + IfStr(TrimU(e) = '', '', '：' + TrimU(e));
    Exit;
  end;

  { 脚本用 ERROR 开头的行表示失败。这是两边约定的唯一协议 ——
    程序不解析里面的内容，只看首行前缀。 }
  if Pos('ERROR', TrimU(rawTxt)) = 1 then
  begin
    note := TrimU(Copy(rawTxt, 1, 300));
    Exit;
  end;

  { 文件名：按模板，{code} 用脚本输出第一行里出现的 6 位数字替换 }
  outName := outTpl;
  if outName = '' then
    outName := 'datapack.md';
  if Pos('{code}', outName) > 0 then
    outName := StringReplace(outName, '{code}', FirstSixDigits(rawTxt),
      [rfReplaceAll]);
  if outName = '' then
    outName := 'datapack.md';

  { 数据包写到「数据根\market_data」下面。

    原来写的是 GetCurrentDir\market_data —— 那是进程的当前目录，
    通常既不是成员的工作目录、也不在读取白名单里，
    结果成员拿到路径却 read_file 报「不在允许的目录内」。
    放进数据根就落在白名单内（NewMemberReg 会把数据根注入 ExtraReadRoots），
    而且和 experts\teams\...\out\ 一样，都属于这次运行的产物，位置统一。 }
  if (FStore <> nil) and (TrimU(FStore.ExpertsRoot) <> '') then
    dir := PathJoin(FStore.ExpertsRoot, 'market_data')
  else
    dir := PathJoin(GetCurrentDir, 'market_data');
  if not EnsureDir(dir) then
  begin
    note := '无法创建目录：' + dir;
    Exit;
  end;
  fn := PathJoin(dir, outName);
  if not WriteFileText(fn, rawTxt) then
  begin
    note := '写数据包失败：' + fn;
    Exit;
  end;

  Result := ExpandFileName(fn);
  pack := TStringList.Create;
  try
    pack.Text := rawTxt;
    note := Format('数据已取好（%d 行）：%s', [pack.Count, Result]);
  finally
    pack.Free;
  end;
end;

function TRealTeamRun.BuildJobs(out jobs: TMemberJobArr): Boolean;
var
  t: TTeamCfg;
  i: Integer;
  e: TExpertCfg;
begin
  Result := False;
  jobs := nil;
  t := FStore.TeamById(FRun.Team.ID);
  if Length(t.Members) = 0 then
  begin
    FErrMsg := '团队没有成员';
    Exit;
  end;
  SetLength(jobs, Length(t.Members));
  for i := 0 to High(t.Members) do
  begin
    e := FStore.ExpertById(t.Members[i].Expert);
    if e.ID = '' then
    begin
      FErrMsg := '成员指向不存在的专家：' + t.Members[i].Expert;
      Exit;
    end;
    jobs[i].ExpertID := e.ID;
    if TrimU(t.Members[i].Role) <> '' then
      jobs[i].Name := t.Members[i].Role
    else
      jobs[i].Name := e.Name;
    jobs[i].Phase := t.Members[i].Phase;
    { 模型 / 接口 / Key 三级继承：专家配置 > 主引擎 }
    jobs[i].Model := TrimU(e.Model);
    if jobs[i].Model = '' then
      jobs[i].Model := FBaseProv.Model;
    jobs[i].BaseURL := TrimU(e.BaseURL);
    if jobs[i].BaseURL = '' then
      jobs[i].BaseURL := FBaseProv.BaseURL;
    jobs[i].APIKey := TrimU(e.APIKey);
    if jobs[i].APIKey = '' then
      jobs[i].APIKey := FBaseProv.APIKey;
    { 有父 Registry 才给工具，system 里也必须照实说 }
    jobs[i].UseTools := (FBaseReg <> nil) and (FExec = nil);
    jobs[i].System := MemberSystem(e, jobs[i].UseTools);
    jobs[i].ReadOnly := e.ReadOnly;
  end;
  Result := True;
end;

{ 成员能做什么、不能做什么。

  这段话不是可有可无的提示词装饰。成员（TMemberWorker）只调一次 Chat，
  不带任何工具、看不到对话历史、也读不了文件。而专家的 system 往往会写
  「先读真实代码再下结论」「给出行号」—— 模型为了遵守这些做不到的要求，
  会凭空编一段 shell 调用来「读」。实测输出：

      {"command": "set -e; echo '--- env ---'; uname -a; ..."}

  所以每份成员 system 都必须带上这段能力说明，且放在专家提示**之后**
  （后说的更具体，能压住前面那条做不到的要求）。 }
{ 能力说明。**必须按实际情况说**，不能一律说「你没有工具」——
  说错了模型会照着做：明明给了 read_file，它还是会答「我没有读取工具」。
  （这个坑我踩过一次：先写好「没有工具」的文案，后来加了工具却忘了改，
   成员拿到 3 个工具定义，仍然回「本轮我没有可用的文件读取工具」。）

  hasTools = True 时给一份「能用什么、怎么用、别滥用」的说明；
  False 时给「材料就是全部」的说明。两种都强调「别编造」。 }
function MemberCapabilityNote(hasTools: Boolean): string;
begin
  Result := #10#10 + '## 你能做什么、不能做什么'#10;
  if hasTools then
  begin
    Result := Result +
      '- 你有只读工具：read_file（读文本文件）、list_dir（列目录）、use_skill（取技能说明）。'#10 +
      '- 任务里给了文件路径时，用 read_file 真去读，不要凭印象猜内容。'#10 +
      '- 文件很大时用 offset / limit 分段读；不确定路径先用 list_dir 找。'#10 +
      '- **只能读，不能改**：不要尝试写文件、执行命令、访问网络。'#10 +
      '- 读完就收手：不要为了凑材料反复翻目录，几次之内拿不到就给结论。'#10 +
      '- 读了哪些文件、结论基于哪一段，在答复里点名，方便核对。'#10;
  end
  else
  begin
    Result := Result +
      '- 你没有工具：不能读文件、不能执行命令、不能访问网络、不能看历史对话。'#10 +
      '- 你收到的「任务」里贴的材料就是你的全部输入。看到的就是全部。'#10 +
      '- 不要尝试「先读一下代码」「先跑一下」「查一下文件」—— 这些你都做不到。'#10 +
      '- 不要输出任何工具调用、shell 命令或 JSON 请求，直接给结论。'#10;
  end;
  Result := Result +
    '- 材料不足以判断时，直接写「未确认」并说明缺什么，不要猜测或编造。'#10;
end;

{ 把专家 whitelist 里的技能正文拼进来。

  成员其实有 use_skill（见 TRegistry.MemberDefs），但只让它取已经配给它的
  那几个。与其赌它每次都会想起去调，不如一次把正文塞进 system：省一轮往返，
  也避免它去逛别的技能。

  代价是 system 会变胖，所以单个技能超过 cSkillCharCap 就截断并注明。 }
const
  cSkillCharCap = 6000;

function TRealTeamRun.MemberSystem(const e: TExpertCfg;
  hasTools: Boolean): string;
var
  i: Integer;
  body, err: string;
begin
  Result := TrimU(e.System);
  if Result = '' then
    Result := DefaultExpertSystem(e);

  { 技能正文：只取该专家 whitelist 里点名的，不塞全部 }
  if (FSkills <> nil) and (Length(e.Skills) > 0) then
    for i := 0 to High(e.Skills) do
    begin
      err := '';
      body := FSkills.Activate(e.Skills[i], err);
      if TrimU(body) = '' then
        Continue;
      if Length(body) > cSkillCharCap then
        body := Copy(body, 1, cSkillCharCap) + #10'……（技能过长已截断）';
      Result := Result + #10#10 + '[SKILL ' + e.Skills[i] + ']' + #10 + body;
    end;

  { 职责边界 + 能力约束放最后：它们压住前面所有「看起来该做」的要求 }
  Result := Result + ExpertBoundaryNote(e);
  Result := Result + MemberCapabilityNote(hasTools);
end;

{ 成员全文落盘：teams\<id>\out\<runID>-<阶段>-<成员ID>.md
  格式与 dispatch_tasks 完全一致（都走 wxutil.WriteMemberReport）：
  标题带显示名与阶段、下面列运行/用时/字数/任务原文，再接正文。

  返回相对数据根的路径（写进汇总里给人看），失败返回空串。 }
function TRealTeamRun.SaveMemberOut(const expertID, name, text: string;
  phase, elapsedMs: Integer): string;
var
  dir, stem, full, runID: string;
begin
  Result := '';
  if TrimU(text) = '' then
    Exit;
  try
    runID := FRun.Snapshot.ID;
    { 每次运行一个子目录：out\<runID>\。
      以前所有运行都平铺在 out\ 下，只靠文件名前缀区分 —— 跑十次就是
      一百多个文件混在一起，想整体拷走某一次得手工筛。
      分目录之后一次运行就是一个完整包，拷走即用，目录里文件数也固定。 }
    dir := IncludeTrailingPathDelimiter(FStore.TeamOutDir(FRun.Team.ID)) +
      runID;

    { 文件名里不再带 runID（目录已经说明了是哪一次），
      只留阶段号与专家 ID：同一次运行里按文件名排序就是执行顺序。 }
    stem := Format('%d-%s', [phase, SafeFileStem(expertID)]);
    full := WriteMemberReport(dir, stem, name, runID, FTask, text,
      Format('阶段 %d', [phase]), elapsedMs);
    if full = '' then
      Exit;
    Result := 'teams' + PathDelim + FRun.Team.ID + PathDelim +
      'out' + PathDelim + runID + PathDelim + ExtractFileName(full);
  except
    Result := '';
  end;
end;

{ 给一个成员造独立的 Registry。
  Clone 出来的那份工作目录与父一致，但有自己的锁与待办状态 ——
  几个成员并发读文件时不会互相踩。

  只读性：成员默认只读（专家配置里 ReadOnly 为 True 的走只读）；
  即使专家不是只读，MemberDefs 也只会多给一个 write_file，
  不会给 shell —— 成员没有审批关卡，绝不能让它执行任意命令。 }
{ 某个目录是否已在白名单里（按规范化后的路径比）。 }
function InRoots(const roots: TStrArr; const dir: string): Boolean;
var
  k: Integer;
  a, b: string;
begin
  Result := False;
  if TrimU(dir) = '' then
    Exit;
  b := ExcludeTrailingPathDelimiter(ExpandFileName(dir));
  for k := 0 to High(roots) do
  begin
    if TrimU(roots[k]) = '' then
      Continue;
    a := ExcludeTrailingPathDelimiter(ExpandFileName(roots[k]));
    if SameText(a, b) then
      Exit(True);
  end;
end;

function TRealTeamRun.NewMemberReg(const job: TMemberJob): TRegistry;
var
  roots: TStrArr;
begin
  Result := nil;
  if FBaseReg = nil then
    Exit;                      // 没给父注册表 = 这次不给成员工具
  if FExec <> nil then
    Exit;                      // 测试注入模式下不碰真实工具
  Result := FBaseReg.Clone(FBaseReg.WorkDir);
  Result.SetReadOnly(job.ReadOnly);
  Result.SubAgentNames := nil; // 成员不能再派子 agent，避免无限递归
  Result.SubAgentFn := nil;
  Result.DispatchProgress := nil;

  { 子 AGENT 打开读取边界。

    主 Agent 不开：用户让它读什么就读什么，那是用户自己的授权。
    子 AGENT 不同 —— 它跑起来没有审批关卡，提示词注入能让它读凭据再回传，
    所以必须限死在白名单内。 }
  Result.ReadScopeEnforced := FEnforceReadScope;

  { 白名单根 = 工作目录 + 技能目录 + 下面这些额外根。

    额外根必须覆盖「主 Agent 会在任务里交给成员的每一个路径」：
      · 数据根\experts\teams\<团队ID>\out\<runID>\   上游产出
      · 数据根\market_data\                           统一取好的数据包
      · 数据根\experts\members\<专家ID>\out\          专家历史产出
    数据根本身覆盖了上面全部，注它一个就够；再补一条数据包所在目录，
    防止宿主把数据包写到数据根之外时成员读不到。 }
  SetLength(roots, 0);
  if (FStore <> nil) and (TrimU(FStore.ExpertsRoot) <> '') then
  begin
    SetLength(roots, Length(roots) + 1);
    roots[High(roots)] := FStore.ExpertsRoot;
  end;
  if TrimU(FDataPackPath) <> '' then
    if not InRoots(roots, ExtractFileDir(FDataPackPath)) then
    begin
      SetLength(roots, Length(roots) + 1);
      roots[High(roots)] := ExtractFileDir(FDataPackPath);
    end;
  if Length(roots) > 0 then
    Result.ExtraReadRoots := roots;
  { 记下来，DoRun 收尾时统一释放 }
  SetLength(FMemberRegs, Length(FMemberRegs) + 1);
  FMemberRegs[High(FMemberRegs)] := Result;
end;

{ 一个成员跑完了：把结果写回状态机，并把 worker 挪到 allWorkers。
  抽出来是因为「并行上限排队时腾位置」和「阶段收尾」两处都要做同一件事，
  原来两段几乎一样的代码各写一遍，很容易改漏一边。 }
procedure TRealTeamRun.ReportWorker(w: TMemberWorker);
var
  outPath: string;
begin
  if TrimU(w.ErrMsg) <> '' then
  begin
    FRun.SetFailed(w.Job.ExpertID, w.ErrMsg);
    Fire('fail', w.Job.ExpertID, w.Job.Name + ' 失败：' + w.ErrMsg);
  end
  else
  begin
    outPath := SaveMemberOut(w.Job.ExpertID, w.Job.Name, w.Text,
      w.Job.Phase, w.ElapsedMs);
    FRun.SetDone(w.Job.ExpertID, Length(w.Text), w.ElapsedMs, outPath);
    LogInfo('team', '完成 %s：%d 字，%s → %s',
      [w.Job.Name, Length(w.Text), ShortDur(w.ElapsedMs / 1000),
       ExtractFileName(outPath)]);
    { 上报文本也带上产出文件名：界面时间线上直接能看到落到哪个文件 }
    if TrimU(outPath) <> '' then
      Fire('done', w.Job.ExpertID,
        Format('%s 完成：%d 字，耗时 %s → %s',
          [w.Job.Name, Length(w.Text), ShortDur(w.ElapsedMs / 1000),
           ExtractFileName(outPath)]))
    else
      Fire('done', w.Job.ExpertID,
        Format('%s 完成：%d 字，耗时 %s',
          [w.Job.Name, Length(w.Text), ShortDur(w.ElapsedMs / 1000)]));
  end;
  { 挪进「待释放」名单。worker 本身不在这里 Free：线程对象要先活着，
    否则 WaitFor 之外的地方再碰它就悬空了。 }
  SetLength(FAllWorkers, Length(FAllWorkers) + 1);
  FAllWorkers[High(FAllWorkers)] := w;
end;

procedure TRealTeamRun.DoRun;
var
  jobs: TMemberJobArr;
  i, k, n: Integer;
  phases: TIntArr;
  workers: array of TMemberWorker;
  done_: Integer;
  nAll: Integer;
  phaseFailed: Boolean;
  snap: TRunLog;
  err: string;
  started: QWord;
  elapsed: QWord;
  allFinished: Boolean;
  dataNote: string;
begin
  try
    if not BuildJobs(jobs) then
    begin
      Fire('fail', '', FErrMsg);
      Exit;
    end;

    { 派活前统一取一次行情。团队里几个成员看的是同一只票的同一批数据，
      统一取一次共享；取不到就照常跑并说明，不阻塞。 }
    FDataPackPath := PrefetchMarketData(FTask, dataNote);
    if FDataPackPath <> '' then
    begin
      LogInfo('team', '数据包就绪：%s', [FDataPackPath]);
      Fire('info', '', dataNote);
    end
    else
    begin
      LogWarn('team', '数据包未就绪：%s', [dataNote]);
      Fire('info', '', dataNote);
    end;

    phases := FStore.PhasesOf(FRun.Team);
    FAllWorkers := nil;

    for k := 0 to High(phases) do
    begin
      if FCancelling then
        Break;

      { 阶段门：任一前序阶段有失败 → 本阶段整段跳过（与模拟一致） }
      phaseFailed := False;
      if FRun.PhaseGateOverride then
        for i := 0 to k - 1 do
        begin
          snap := FRun.Snapshot;
          for n := 0 to High(snap.Members) do
            if (snap.Members[n].Phase = phases[i]) and
               ((snap.Members[n].State = msFailed) or
                (snap.Members[n].State = msTimeout)) then
              phaseFailed := True;
        end;

      Fire('phase', '', Format('进入阶段 %d（%d 个成员）',
        [phases[k], Length(FRun.Team.Members)]));

      if phaseFailed then
      begin
        Fire('info', '', Format('阶段 %d 因前序阶段失败而跳过', [phases[k]]));
        Continue;
      end;

      workers := nil;
      for i := 0 to High(jobs) do
      begin
        if jobs[i].Phase <> phases[k] then
          Continue;

        { 本阶段还没派出去就取消了的成员，直接记失败，不再起线程 }
        if FCancelling then
        begin
          Fire('fail', jobs[i].ExpertID,
            jobs[i].Name + '：已取消，未开始');
          Continue;
        end;

        FRun.SetRunning(jobs[i].ExpertID);
        LogInfo('team', '起跑 %s（阶段 %d，%d 字任务）',
          [jobs[i].Name, phases[k], Length(FTask)]);
        Fire('start', jobs[i].ExpertID, '起始 ' + jobs[i].Name +
          Format('（阶段 %d）', [phases[k]]));

        SetLength(workers, Length(workers) + 1);
        workers[High(workers)] :=
          TMemberWorker.Create(jobs[i], MemberTaskWithUpstream(jobs[i]),
            FTimeoutSec, FExec, NewMemberReg(jobs[i]));
        workers[High(workers)].Start;
      end;

      { 等本阶段剩余的全部完成。

        不用死等 WaitFor：那样用户按「停止」要等整个阶段跑完才生效。
        改成轮询 —— 取消时给每个成员发 Cancel，让它在下一轮工具调用 /
        HTTP 返回后作废结果；已经卡在请求里的没法掐断，但不会再派新的。
        无论取不取消，最终都要 WaitFor 干净再 Free，否则会踩已释放的内存。 }
      while True do
      begin
        allFinished := True;
        for i := 0 to High(workers) do
          if not workers[i].Finished then
          begin
            allFinished := False;
            Break;
          end;
        if allFinished then
          Break;
        if FCancelling then
        begin
          { 用 FAllWorkers 而不是 workers：workers 只含当前阶段在跑的槽位，
            FAllWorkers 是全部创建过的（报告完就挪进去了）。
            对已结束的线程调 Cancel 是无害的 —— 它只置一个布尔。 }
          for i := 0 to High(FAllWorkers) do
            FAllWorkers[i].Cancel;
          for i := 0 to High(workers) do
            workers[i].Cancel;
        end;
        Sleep(50);
      end;
      for i := 0 to High(workers) do
      begin
        workers[i].WaitFor;
        ReportWorker(workers[i]);
      end;
      workers := nil;
      if FCancelling then
        Break;
    end;

    { 收尾：让状态机走完最后的闸门与汇总 }
    FRun.Advance(0);
    snap := FRun.Snapshot;
    FSummary := snap.Summary;

    { 保存运行记录（真实执行也落盘，便于事后对照） }
    FStore.SaveRun(snap, err);

    Fire('summary', '', '执行完成');
  finally
    for i := 0 to High(FAllWorkers) do
      FAllWorkers[i].Free;
    FAllWorkers := nil;
    for i := 0 to High(FMemberRegs) do
      FMemberRegs[i].Free;
    FMemberRegs := nil;
    FDone := True;
    if Assigned(FOnFinish) then
      FOnFinish(Self);
  end;
end;

{ TThread 需要一个 Execute，这里用匿名派生类避免再开一个单元 }
type
  TRunnerThread = class(TThread)
  private
    FOwner: TRealTeamRun;
  protected
    procedure Execute; override;
  public
    constructor Create(o: TRealTeamRun);
  end;

constructor TRunnerThread.Create(o: TRealTeamRun);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FOwner := o;
end;

procedure TRunnerThread.Execute;
begin
  FOwner.DoRun;
end;

procedure TRealTeamRun.Start;
begin
  if FThread <> nil then
    Exit;
  FThread := TRunnerThread.Create(Self);
  FThread.Start;
end;

procedure TRealTeamRun.Cancel;
begin
  { 只设标志就够了吗：主循环每 50ms 扫一次 FAllWorkers 并转发 Cancel，
    所以这里不用直接碰线程（碰了反而要加锁，Cancel 可能从界面线程来）。
    成员自己的检查点很密（每次重试、每轮工具循环、每个工具之间），
    因此设完标志后最多 50ms 就能传到每个正在跑的成员。 }
  FCancelling := True;
end;

end.