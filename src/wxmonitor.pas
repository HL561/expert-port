{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxmonitor;
{ 团队模式 —— 运行时（模拟）工作流程监控窗体。

  它解决的是现在团队模式最大的体验问题：点发送 → 界面卡住 → 突然一次性
  吐出一大段结果，没人知道「谁在跑、跑到哪、谁失败了、阶段怎么推进」。

  这个窗体的设计原则只有一条：**只订阅事件，不关心事件从哪来**。
  所以它能同时服务两种执行：

    模拟（本版）：TTimer 每 100ms 调 TTeamRun.Advance(100)，
                  TTeamRun 内部按成员「模拟耗时」自己产生 start/chunk/done。

    真实（以后）：外部按实际进度调 SetRunning/SetDone/SetFailed，
                  再调 Advance(0) 让阶段推进与汇总发生。
                  **本窗体一行都不用改。**

  性能关键：事件用游标（EventsSince）只取增量。若每次重绘都重扫全部事件，
  500 条事件 × 10Hz = 每秒 5000 次比较，界面会明显卡顿。

  另一个刻意的设计：模拟必须能验收编排逻辑本身，而不是画个动画。
  所以「注入一次失败」这个开关是真的会触发阶段门（前序失败 → 下游整段
  msSkipped），并在汇总的「未决项」里如实列出 —— 不接真接口就能验证
  wxexpert 的 PhaseGate 分支对不对。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, Graphics, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls,
  Dialogs, LCLType, LCLIntf, DateUtils, Clipbrd, SyncObjs,
  wxutil, wxtheme, wxi18n, wxtypes, wxprovider, wxskills, wxexpert,
  wxflowview, wxteamrun, wxtools;

{ 打开监控窗体并按模拟模式跑一遍。
  teamID 必须是一个 TeamUsable 的团队（调用方已经校验过）。 }
{ realProv 不为 nil 时走**真接口**：成员真的去调模型，进度由回调驱动；
  为 nil 时是模拟模式（旧行为），拷给演示/回归用。 }
procedure ShowMonitorDialog(AOwner: TComponent; store: TExpertStore;
  const teamID, task: string; autoRun: Boolean = False;
  gate: Boolean = True; injectFail: Boolean = False;
  realProv: TProvider = nil; skills: TSkillStore = nil;
  baseReg: TRegistry = nil);

implementation

const
  monW = 1080;
  monH = 760;
  padX = 16;
  { 定时器间隔：100ms。再快没有意义（人眼看不出），再慢进度条会一跳一跳 }
  tickMs = 100;

type
  { 真跑时工作线程往这里塞通知，主线程由 DoRealPump 排空。
    正文不搬（在 TTeamRun 的日志里），这里只记「谁、什么事件」，
    目的是让界面能立刻知道「有事发生了」，不用等下一次 100ms 轮询。 }
  TRealNote = record
    Kind: string;
    MemberID: string;
    Text: string;
  end;
  TRealNoteArr = array of TRealNote;

  TMonForm = class(TForm)
  private
    FAutoRun: Boolean;
    FAutoGate: Boolean;
    FAutoFail: Boolean;
    FStore: TExpertStore;
    FRun: TTeamRun;
    { 真实执行器。非 nil 表示本次是真跑；模拟模式下它一直是 nil。
      两者共用一个 TTeamRun：模拟派 Advance() 推进，真实派让 TRealTeamRun
      在线程里调 SetRunning/SetDone/SetFailed，界面只轮询 Snapshot。 }
    FReal: TRealTeamRun;
    FRealProv: TProvider;
    FSkills: TSkillStore;
    FBaseReg: TRegistry;
    { 跨线程通知：队列 + 一把锁。FRealPosted 表示已经排了一次
      QueueAsyncCall，避免每个事件都排一次把消息队列刷爆。 }
    FRealQ: TRealNoteArr;
    FRealQLock: TCriticalSection;
    FRealPosted: Boolean;
    FRealDirty: Boolean;
    FLastEventAt: TDateTime;
    FRealErr: string;
    FRealSummary: string;
    FTeamID: string;
    FTask: string;
    FTimer: TTimer;
    FEventCursor: Integer;
    FResSave: Boolean;

    FTaskEdit: TMemo;
    FBtnRun: TWxButton;
    FBtnStop: TWxButton;
    FChkFail: TWxCheck;
    FChkGate: TWxCheck;
    FLblElapsed: TWxText;
    FLblState: TWxText;
    { 「成员 7 · 阶段 4 · 并行 2」这类计数。放在顶栏最显眼处 ——
      用户最想一眼确认的就是「这次到底开出去几个子 AGENT」。 }
    FLblCount: TWxText;

    FFlow: TFlowView;
    FFlowScroll: TScrollBox;
    FScrolledToTop: Boolean;
    FTimeline: TFlowTimeline;
    FSummary: TMemo;
    FBtnSave: TWxButton;
    FBtnMd: TWxButton;
    FBtnDir: TWxButton;

    FShownTheme: TThemeId;
    FChkHideTimeline: TWxCheck;
    FRightP: TPanel;
    procedure BuildUI;
    procedure OnToggleTimeline(Sender: TObject);
    procedure ApplyTimelineVisible(show_: Boolean);
    procedure DoTick(Sender: TObject);
    procedure OnRun(Sender: TObject);
    procedure OnStopClick(Sender: TObject);
    procedure OnSaveRun(Sender: TObject);
    procedure OnCopyMarkdown(Sender: TObject);
    procedure OnOpenDir(Sender: TObject);
    procedure OnCloseClick(Sender: TObject);
    procedure DoKey(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnShowDlg(Sender: TObject);
    procedure DoFormResize(Sender: TObject);
    procedure DoAutoStart(Sender: TObject);
    procedure StartRun;
    procedure StopRun;
    procedure FillMembers;
    procedure RefreshMemberRows;
    procedure SyncFlowHeight;
    procedure ScrollFlowToTop(Data: PtrInt);
    procedure ScheduleScrollTop;
    procedure RefreshCounts;
    procedure AppendEvent(const ev: TRunEvent);
    procedure SetStateText(const s: string; c: TColor);
    procedure UpdateUiEnabled;
    { 真实执行的回调：工作线程里被调用，必须 Synchronize 回主线程 }
    procedure OnRealProgress(const kind, memberID, msg: string);
    procedure OnRealFinish(Sender: TObject);
    procedure DoRealPump(Data: PtrInt);
    procedure PumpRealEvents;
    function RunFinished: Boolean;
  public
    constructor CreateDlg(store: TExpertStore; const teamID, task: string;
      autoRun, gate, injectFail: Boolean; realProv: TProvider = nil;
      skills: TSkillStore = nil; baseReg: TRegistry = nil);
    destructor Destroy; override;
  end;

{ ---------------------------------------------------------------- 小工具 }

function StepLabel(k: TRunStepKind): string;
begin
  case k of
    rsStart:   Result := '起始';
    rsChunk:   Result := '进行';
    rsDone:    Result := '完成';
    rsFail:    Result := '失败';
    rsGate:    Result := '闸门';
    rsSummary: Result := '汇总';
    else       Result := '阶段';
  end;
end;

function StepColor(k: TRunStepKind): TColor;
begin
  case k of
    rsFail:    Result := clErr;
    rsDone:    Result := clOk;
    rsSummary: Result := clAccent;
    rsGate:    Result := clWarn;
    rsChunk:   Result := clDim;
    else       Result := clText2;
  end;
end;

function StateColor(s: TMemberState): TColor;
begin
  case s of
    msRunning: Result := clAccent;
    msDone:    Result := clOk;
    msFailed:  Result := clErr;
    msTimeout: Result := clWarn;
    msSkipped: Result := clMuted;
    else       Result := clDim;
  end;
end;

{ 计时显示。原来是写死的 '00:%02d.%d'，只显示分内秒数：
  真跑一次两分钟以上就会显示成 00:0x，看着像卡住。这里按量级切换。 }
function ElapsedText(ms: Integer): string;
var
  total, mm, ss: Integer;
begin
  if ms < 0 then
    ms := 0;
  total := ms div 1000;
  mm := total div 60;
  ss := total mod 60;
  if mm >= 60 then
    Result := Format('%d:%02d:%02d', [mm div 60, mm mod 60, ss])
  else if mm > 0 then
    Result := Format('%d:%02d', [mm, ss])
  else
    Result := Format('0:%02d.%d', [ss, (ms mod 1000) div 100]);
end;

{ 一个小节标题（比正文小一档、灰色，用来分段） }
function NewSect(P: TWinControl; const cap: string; x, y: Integer): TLabel;
begin
  Result := NewLabel(P, cap, x, y, clMuted);
  SetUiFont(Result.Font, 8, True);
end;

{ ---------------------------------------------------------------- 构造 }

constructor TMonForm.CreateDlg(store: TExpertStore; const teamID, task: string;
  autoRun, gate, injectFail: Boolean; realProv: TProvider;
  skills: TSkillStore; baseReg: TRegistry);
begin
  inherited CreateNew(nil);
  FAutoRun := autoRun;
  FAutoGate := gate;
  FAutoFail := injectFail;
  FStore := store;
  FTeamID := teamID;
  FTask := task;
  FRun := nil;
  FReal := nil;
  FRealProv := realProv;
  FSkills := skills;
  FBaseReg := baseReg;
  FRealQ := nil;
  FRealQLock := TCriticalSection.Create;
  FRealPosted := False;
  FRealDirty := False;
  FLastEventAt := 0;
  FRealErr := '';
  FRealSummary := '';
  FEventCursor := 0;
  FResSave := False;
  FScrolledToTop := False;
  Caption := Tr('团队运行监控 — ', 'Team run monitor — ') + store.TeamById(teamID).Name;
  BorderStyle := bsSizeable;
  Position := poScreenCenter;
  ClientWidth := monW;
  ClientHeight := monH;
  Constraints.MinWidth := 860;
  Constraints.MinHeight := 600;
  StyleForm(Self);
  KeyPreview := True;
  OnKeyDown := @DoKey;
  FShownTheme := CurrentThemeId;

  BuildUI;
  FillMembers;
  RefreshCounts;
  FChkGate.Checked := gate;
  FChkFail.Checked := injectFail;
  { 调试开关（与 WXD_MON 同类）：这个远程桌面会话里 SetCursorPos/GetCursorPos
    不生效（光标恒为 0,0），点不了勾选框，只能用环境变量驱动验证。 }
  if GetEnvironmentVariable('WXD_MON_NOTL') = '1' then
  begin
    FChkHideTimeline.Checked := True;
    ApplyTimelineVisible(False);
  end;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := tickMs;
  FTimer.Enabled := False;
  FTimer.OnTimer := @DoTick;
  OnShow := @OnShowDlg;
  { 窗口缩放后可视高度变了，要重算流程图高度（内容少时铺满、多时才滚） }
  OnResize := @DoFormResize;
end;

destructor TMonForm.Destroy;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  if FReal <> nil then
  begin
    FReal.Cancel;
    FReal.Free;          // Free 里会 WaitFor 工作线程
  end;
  if FRun <> nil then
    FRun.Free;
  FRealQLock.Free;
  inherited Destroy;
end;

procedure TMonForm.OnShowDlg(Sender: TObject);
begin
  if CurrentTheme.Dark then
    DarkenWindow(Handle);
  { 挂一个一次性定时器而不是直接调 StartRun：OnShow 时窗口还没画完，
    立即开始会让头几条事件在空白画布上滚过去。 }
  if FAutoRun then
    with TTimer.Create(Self) do
    begin
      Interval := 300;
      OnTimer := @DoAutoStart;
      Enabled := True;
    end;
end;

procedure TMonForm.DoFormResize(Sender: TObject);
begin
  SyncFlowHeight;
end;

{ 滚到顶部。**必须延迟一拍**：TScrollBox 的滚动范围要等子控件 Height 定好后
  才更新，紧接着设 Position := 0 会被随后的一次范围重算顶回去（实测
  调用后视图仍停在底部）。用 QueueAsyncCall 排到本消息处理完之后执行。 }
procedure TMonForm.ScrollFlowToTop(Data: PtrInt);
begin
  if FFlowScroll <> nil then
    FFlowScroll.VertScrollBar.Position := 0;
end;

procedure TMonForm.ScheduleScrollTop;
begin
  if FScrolledToTop then
    Exit;
  FScrolledToTop := True;
  Application.QueueAsyncCall(@ScrollFlowToTop, 0);
end;

procedure TMonForm.DoAutoStart(Sender: TObject);
begin
  if Sender is TTimer then
  begin
    TTimer(Sender).Enabled := False;
    TTimer(Sender).Free;
  end;
  StartRun;
end;

procedure TMonForm.DoKey(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_ESCAPE then
  begin
    StopRun;
    ModalResult := mrCancel;
    Key := 0;
  end;
end;

procedure TMonForm.OnCloseClick(Sender: TObject);
begin
  StopRun;
  ModalResult := mrOk;
end;

{ ---------------------------------------------------------------- 界面 }

procedure TMonForm.BuildUI;
var
  topBar, body, rightP, leftP, foot, rightBox, ctlBox, sumBox, flowCap: TPanel;
  bc: TWxButton;
begin
  { ---- 顶部控制条 ---- }
  topBar := TPanel.Create(Self);
  topBar.Parent := Self;
  topBar.Align := alTop;
  topBar.Height := 108;
  topBar.BevelOuter := bvNone;
  topBar.Color := clPanel;

  NewLabel(topBar, Tr('任务', 'Task'), padX, 12, clDim);
  FTaskEdit := TMemo.Create(topBar);
  FTaskEdit.Parent := topBar;
  { 任务框宽度由「顶栏总宽 - 左边标签 - 右边控件区」决定，
    写死 460 会在窄窗口里把右边的计数与按钮盖住（实测）。
    这里留出 620px 给右侧（按钮区 236 + 计数 210 + 状态 170），
    其余给任务框；最小 240 以免缩到看不见。 }
  FTaskEdit.ScrollBars := ssAutoVertical;
  StyleInput(FTaskEdit);
  FTaskEdit.Lines.Text := FTask;
  FTaskEdit.Anchors := [akLeft, akTop, akRight];

  { 右上两颗按钮同样用 alRight 容器，理由见底部按钮那段 }
  ctlBox := TPanel.Create(topBar);
  ctlBox.Parent := topBar;
  ctlBox.Align := alRight;
  ctlBox.Width := 236;
  ctlBox.BevelOuter := bvNone;
  ctlBox.Color := clPanel;
  FBtnRun := NewButton(ctlBox, Tr('模拟运行', 'Run'), 0, 10, 132, 28, @OnRun);
  FBtnRun.Accent := True;
  FBtnStop := NewButton(ctlBox, Tr('停止', 'Stop'), 140, 10, 88, 28, @OnStopClick);

  FChkFail := TWxCheck.Create(topBar);
  FChkFail.Parent := topBar;
  FChkFail.SetBounds(padX, 74, 200, 22);
  FChkFail.Caption := Tr('注入一次失败（验收阶段门）', 'Inject one failure');
  FChkGate := TWxCheck.Create(topBar);
  FChkGate.Parent := topBar;
  FChkGate.SetBounds(padX + 206, 74, 100, 22);
  FChkGate.Caption := Tr('阶段门', 'Phase gate');
  FChkGate.Checked := FStore.TeamById(FTeamID).PhaseGate;

  { 隐藏时间线：小屏或只想看流程图时把右栏收掉，流程图就能占满整个宽度。
    状态记在内存里（每次开窗默认显示），不做持久化 —— 它是一次性视图偏好，
    和「阶段门」那种会改变执行语义的开关不是一回事。 }
  FChkHideTimeline := TWxCheck.Create(topBar);
  FChkHideTimeline.Parent := topBar;
  FChkHideTimeline.SetBounds(padX + 312, 74, 130, 22);
  FChkHideTimeline.Caption := Tr('隐藏时间线', 'Hide timeline');
  FChkHideTimeline.OnClick := @OnToggleTimeline;

  { 第二行从左到右：两个勾选框 → 隐藏时间线 → 计数 → 耗时 → 状态。
    上一版把计数/耗时/状态也放在这一行、起点取 400/566，结果和勾选框叠在一起
    （截图里能看到「注」被切成「注成」「员 7 · 阶段 4」错位）。这里按顺序排开。 }
  FLblCount := NewText(topBar, '', padX + 452, 78, 240, 18, clAccent);
  FLblCount.Alignment := taLeftJustify;
  FLblElapsed := NewText(topBar, '00:00.0', padX + 700, 78, 80, 18, clDim);
  FLblState := NewText(topBar, Tr('未开始', 'Idle'), padX + 786, 78, 160, 18, clMuted);
  FLblState.Alignment := taLeftJustify;

  { ---- 底部按钮条 ---- }
  foot := TPanel.Create(Self);
  foot.Parent := Self;
  foot.Align := alBottom;
  foot.Height := 48;
  foot.BevelOuter := bvNone;
  foot.Color := clPanel;
  FBtnSave := NewButton(foot, Tr('保存本次记录', 'Save run'), padX, 10, 132, 28, @OnSaveRun);
  FBtnMd := NewButton(foot, Tr('复制 Markdown', 'Copy Markdown'), padX + 140, 10, 148, 28, @OnCopyMarkdown);
  FBtnDir := NewButton(foot, Tr('打开 runs 目录', 'Open runs'), padX + 296, 10, 148, 28, @OnOpenDir);
  { 关闭按钮贴右边：用 alRight 容器而不是 Anchors —— Anchors 是相对父控件
    初始化时的宽度算的，foot 刚 Create 时宽度还是 0，会算出负偏移。 }
  rightBox := TPanel.Create(foot);
  rightBox.Parent := foot;
  rightBox.Align := alRight;
  rightBox.Width := 120;
  rightBox.BevelOuter := bvNone;
  rightBox.Color := clPanel;
  bc := NewButton(rightBox, Tr('关闭', 'Close'), 12, 10, 96, 28, @OnCloseClick);
  bc.Accent := True;
  FBtnSave.Enabled := False;
  FBtnMd.Enabled := False;

  { ---- 主体：左边成员表，右边时间线 + 汇总 ---- }
  body := TPanel.Create(Self);
  body.Parent := Self;
  body.Align := alClient;
  body.BevelOuter := bvNone;
  body.Color := clBg;

  rightP := TPanel.Create(body);
  rightP.Parent := body;
  rightP.Align := alRight;
  rightP.Width := 430;
  rightP.BevelOuter := bvNone;
  rightP.Color := clBg;
  FRightP := rightP;

  leftP := TPanel.Create(body);
  leftP.Parent := body;
  leftP.Align := alClient;
  leftP.BevelOuter := bvNone;
  leftP.Color := clBg;

  { 左栏纵向分配：顶部「执行流程图」标题，中间流程图吃满剩余高度，
    底部一条固定高的汇总。用 alTop/alBottom/alClient 而不是绝对坐标 ——
    窗口一放大缩小，绝对坐标的窗口就错位了（这个窗体的前几版都栽在这上面）。 }

  NewSect(leftP, Tr('汇总（digest）', 'Digest'), padX, 10);
  { 汇总先按 alBottom 占住底部：它高度固定，流程图吃剩下的 }
  sumBox := TPanel.Create(leftP);
  sumBox.Parent := leftP;
  sumBox.Align := alBottom;
  sumBox.Height := 128;
  sumBox.BevelOuter := bvNone;
  sumBox.Color := clBg;

  FSummary := TMemo.Create(sumBox);
  FSummary.Parent := sumBox;
  FSummary.Align := alClient;
  FSummary.BorderSpacing.Left := padX;
  FSummary.BorderSpacing.Right := padX;
  FSummary.BorderSpacing.Bottom := 8;
  FSummary.ReadOnly := True;
  FSummary.ScrollBars := ssAutoVertical;
  StyleMemo(FSummary, True);

  { 流程图标题（alTop，紧贴汇总上面） }
  flowCap := TPanel.Create(leftP);
  flowCap.Parent := leftP;
  flowCap.Align := alTop;
  flowCap.Height := 22;
  flowCap.BevelOuter := bvNone;
  flowCap.Color := clBg;
  NewSect(flowCap, Tr('执行流程图', 'Execution flow'), padX, 2);

  { 流程图放在 TScrollBox 里：阶段一多（7 个成员 / 4 个阶段时高度就超过一屏），
    必须能滚。TFlowView 自己不做滚动 —— 它是「内容多高就多高」的画布，
    高度由 ScrollBox 里按 NeededHeight 设，滚轮/滚动条交给 ScrollBox。
    之前把它直接 alClient 放在面板里，超出部分被裁掉且滚不动（用户反馈）。 }
  FFlowScroll := TScrollBox.Create(leftP);
  FFlowScroll.Parent := leftP;
  FFlowScroll.Align := alClient;
  FFlowScroll.BorderStyle := bsNone;
  FFlowScroll.Color := clBg;
  FFlowScroll.HorzScrollBar.Visible := False;
  FFlowScroll.VertScrollBar.Tracking := True;
  FFlowScroll.BorderSpacing.Left := padX;
  FFlowScroll.BorderSpacing.Right := padX;
  FFlowScroll.BorderSpacing.Bottom := 6;

  FFlow := TFlowView.Create(FFlowScroll);
  FFlow.Parent := FFlowScroll;
  FFlow.SetStore(FStore);
  FFlow.Align := alTop;
  FFlow.Height := 400;

  { 右：事件时间线 }
  NewSect(rightP, Tr('事件时间线', 'Timeline'), padX, 10);
  { 时间线用自绘的 TFlowTimeline（见 wxflowview）：TMemo 与 TListBox 在这套主题下
    都出现「每行只显示前两个字」的问题（前者是宽度计算，后者是 ItemHeight 缓存与
    后改字体不一致）。自绘把行高、字体、裁剪全自己算，没有这些坑。 }
  FTimeline := TFlowTimeline.Create(rightP);
  FTimeline.Parent := rightP;
  FTimeline.SetBounds(padX, 32, 420, 604);
  SetUiFont(FTimeline.Font, 8);
  SetMonoFont(FTimeline.Font, 8);
  FTimeline.Anchors := [akLeft, akTop, akRight, akBottom];

  { 任务框宽度：顶栏宽 - 左标签 40 - 右边按钮区 236 - 余量 24 }
  FTaskEdit.SetBounds(padX + 40, 10, topBar.ClientWidth - padX - 40 - 250, 56);

  UpdateUiEnabled;
end;

procedure TMonForm.FillMembers;
begin
  { 流程图自己从 Snapshot 取数，这里只需要把「还没开始」的空状态画出来 }
  FFlow.ClearRun;
  FFlow.SetRun(NewRunLog, False, FStore.TeamById(FTeamID).Name, FTask, False);
end;

procedure TMonForm.RefreshMemberRows;
begin
  if FRun = nil then
    Exit;
  FFlow.SetRun(FRun.Snapshot, True, FStore.TeamById(FTeamID).Name,
    TrimU(FTaskEdit.Text), FRun.Finished);
  SyncFlowHeight;
end;

{ 让流程图的高度等于它的内容高度，ScrollBox 才会长出滚动条。
  取 Max(内容高, 可视高) 是为了「内容少时铺满、内容多时才滚」——
  只按内容高会在内容很少时留下一条空白。 }
procedure TMonForm.SyncFlowHeight;
var
  h: Integer;
begin
  if (FFlow = nil) or (FFlowScroll = nil) then
    Exit;
  h := FFlow.NeededHeight;
  if h < FFlowScroll.ClientHeight then
    h := FFlowScroll.ClientHeight;
  if FFlow.Height <> h then
    FFlow.Height := h;

end;

procedure TMonForm.RefreshCounts;
var
  t: TTeamCfg;
  i, k, nMembers, nPhases, maxParallel, curParallel, perPhase: Integer;
  st2: TRunLog;
  ph: TIntArr;
begin
  t := FStore.TeamById(FTeamID);
  nMembers := Length(t.Members);

  { 阶段数：成员里出现过几个不同的 phase }
  nPhases := 0;
  ph := nil;
  for i := 0 to High(t.Members) do
    if (nPhases = 0) or (ph[nPhases - 1] <> t.Members[i].Phase) then
    begin
      SetLength(ph, nPhases + 1);
      ph[nPhases] := t.Members[i].Phase;
      Inc(nPhases);
    end;

  { 并行度：同一个阶段里最多几个成员（这就是「同时开几个子 AGENT」） }
  maxParallel := 0;
  for i := 0 to High(ph) do
  begin
    perPhase := 0;
    for k := 0 to High(t.Members) do
      if t.Members[k].Phase = ph[i] then
        Inc(perPhase);
    if perPhase > maxParallel then
      maxParallel := perPhase;
  end;

  { 当前阶段还在跑几个 }
  curParallel := 0;
  if FRun <> nil then
  begin
    st2 := FRun.Snapshot;
    for i := 0 to High(st2.Members) do
      if st2.Members[i].State = msRunning then
        Inc(curParallel);
  end;

  if curParallel > 0 then
    FLblCount.Caption := Format(Tr('成员 %d · 阶段 %d · 运行中 %d',
      '%d members · %d phases · %d running'),
      [nMembers, nPhases, curParallel])
  else
    FLblCount.Caption := Format(Tr('成员 %d · 阶段 %d · 最大并行 %d',
      '%d members · %d phases · max parallel %d'),
      [nMembers, nPhases, maxParallel]);
end;

procedure TMonForm.AppendEvent(const ev: TRunEvent);
begin
  { 时间线宽度只有 420px（8pt 等宽约 4.8px/字，一行 ~85 字符）。
    原来的 "+00:04.2  完成    成稿 完成：1905 字，耗时 4.6s" 里，
    「完成」重复了两次、成员名也重复 —— 压掉冗余，一行就能读全。 }
  { 实测 TMemo 在这里只显示每行前两个字（宽度计算与中文等宽字体不配合），
    与其继续调 Memo，不如把一条事件压到很短：模拟窗看的是「顺序与节奏」，
    细节正文都在汇总里。同时避免「完成 完成」这种重复。 }
  { TFlowTimeline 自己负责时间戳与文本排版，这里只把事件推进去 }
  FTimeline.Add(ev);
end;

{ 「这次跑完了没有」。真跑看执行器，模拟看状态机。 }
function TMonForm.RunFinished: Boolean;
begin
  if FReal <> nil then
    Result := FReal.Done
  else
    Result := (FRun <> nil) and FRun.Finished;
end;

procedure TMonForm.SetStateText(const s: string; c: TColor);
begin
  FLblState.Caption := s;
  FLblState.Font.Color := c;
end;

procedure TMonForm.UpdateUiEnabled;
var
  running: Boolean;
begin
  if FReal <> nil then
    running := not FReal.Done
  else
    running := (FRun <> nil) and (not FRun.Finished);
  FBtnRun.Enabled := not running;
  FBtnStop.Enabled := running;
  FTaskEdit.ReadOnly := running;
  FChkFail.Enabled := not running;
  FChkGate.Enabled := not running;
end;

procedure TMonForm.ApplyTimelineVisible(show_: Boolean);
begin
  if FRightP = nil then
    Exit;
  FRightP.Visible := show_;
  { 隐藏右栏后流程图会自动变宽（左栏是 alClient），但 LCL 不会主动重画
    已经算好的子控件，这里推一把。 }
  if FFlow <> nil then
  begin
    if FFlow.Parent <> nil then
      FFlow.Parent.Realign;
    FFlow.Invalidate;
  end;
end;

procedure TMonForm.OnToggleTimeline(Sender: TObject);
begin
  ApplyTimelineVisible(not FChkHideTimeline.Checked);
end;

{ ---------------------------------------------------------------- 运行 }

procedure TMonForm.StartRun;
var
  err: string;
  t: TTeamCfg;
begin
  if FRun <> nil then
    FRun.Free;
  { 阶段门开关是本次运行的属性：改配置里的值不合适（那是团队本身的设计），
    这里只把它落到本次运行的团队副本上。 }
  t := FStore.TeamById(FTeamID);
  t.PhaseGate := FChkGate.Checked;

  { 真跑：TTeamRun 只做状态机（不推进），由 TRealTeamRun 的工作线程来喂。
    模拟：交给 Advance(dtMs) 自己产生事件。两者事件走同一条 AppendEvent 通道，
    所以流程图/时间线/汇总的代码一行都不用分叉。 }
  FRun := TTeamRun.Create(FStore, FTeamID, TrimU(FTaskEdit.Text),
    FRealProv = nil);
  FRun.PhaseGateOverride := t.PhaseGate;
  FRun.InjectFail := FChkFail.Checked;

  if FReal <> nil then
  begin
    FReal.Free;
    FReal := nil;
  end;
  if FRealProv <> nil then
  begin
    { 必须把界面这一份 FRun 交进去共用：否则执行器自己另建一个状态机，
      事件全写进它私有那份日志，界面永远是「全部等待」。 }
    FReal := TRealTeamRun.CreateWith(FStore, FRealProv, FRun);
    FReal.Skills := FSkills;
    FReal.BaseRegistry := FBaseReg;

    { 子 AGENT 的读取白名单：跟随宿主给的那个 Registry 的设置。

      宿主想关掉边界时（示例程序的配置里有个开关），
      只要把 baseReg.ReadScopeEnforced 设成 False，
      这里就一并放行 —— 否则宿主改了也没用，
      NewMemberReg 里照样把成员的边界打开。 }
    if FBaseReg <> nil then
      FReal.EnforceReadScope := FBaseReg.ReadScopeEnforced;
    FReal.Progress := @OnRealProgress;
    FReal.OnFinish := @OnRealFinish;
    FRealErr := '';
    FRealSummary := '';
    FRealQLock.Enter;
    try
      FRealQ := nil;
      FRealDirty := False;
      FRealPosted := False;
    finally
      FRealQLock.Leave;
    end;
  end;

  FEventCursor := 0;
  FTimeline.Clear;
  FSummary.Lines.Clear;
  FResSave := False;
  FBtnSave.Enabled := False;
  FBtnMd.Enabled := False;
  FillMembers;
  RefreshCounts;
  FScrolledToTop := False;
  SetStateText(Tr('运行中', 'Running'), clAccent);
  UpdateUiEnabled;

  if FReal <> nil then
  begin
    { 真跑：线程自己会回报进度，主线程只负责定时把新事件捞出来画 }
    SetStateText(Tr('真跑中：等待成员返回', 'Live: waiting for members'), clAccent);
    FReal.Start;
    FTimer.Enabled := True;
    PumpRealEvents;
    Exit;
  end;

  { 先把开头两条（团队开始 / 进入阶段）画出来，别让用户盯着空窗 }
  DoTick(nil);
  FTimer.Enabled := True;
end;

procedure TMonForm.StopRun;
begin
  if FTimer <> nil then
    FTimer.Enabled := False;
  { 真跑：请求取消。工作线程正在等接口返回，取消只能让它不再排队新的成员，
    已经在飞的那个请求要等它自己回来（FPC 的 TThread.WaitFor 没有超时）。 }
  if FReal <> nil then
    FReal.Cancel;
  if (FRun <> nil) and (not FRun.Finished) then
    SetStateText(Tr('已停止', 'Stopped'), clWarn);
  UpdateUiEnabled;
end;

procedure TMonForm.DoTick(Sender: TObject);
var
  evs: TRunEventArr;
  idx, i: Integer;
begin
  if FRun = nil then
    Exit;
  { 真跑时绝不调 Advance：那会把这些成员当成模拟成员，凭空造出 done 事件，
    与真实线程的回报打架。只轮询事件游标。 }
  if FReal = nil then
    FRun.Advance(tickMs);
  PumpRealEvents;
  evs := FRun.EventsSince(FEventCursor, idx);
  for i := 0 to High(evs) do
    AppendEvent(evs[i]);
  FEventCursor := idx;
  RefreshMemberRows;
  RefreshCounts;
  FLblElapsed.Caption := ElapsedText(FRun.Elapsed);
  if FRun.Finished then
  begin
    FTimer.Enabled := False;
    if (FReal <> nil) and (TrimU(FRealSummary) <> '') then
      FSummary.Lines.Text := FRealSummary
    else
      FSummary.Lines.Text := FRun.Snapshot.Summary;
    if (FReal <> nil) and (TrimU(FRealErr) <> '') then
      SetStateText(Tr('结束，但有错误：', 'Finished with error: ') + FRealErr,
        clWarn)
    else
      SetStateText(Tr('已完成', 'Finished'), clOk);
    FBtnSave.Enabled := True;
    FBtnMd.Enabled := True;
    UpdateUiEnabled;
  end;
end;

{ ------------------------------------------------------ 真实执行器回调 }

{ 工作线程里被 TRealTeamRun 调用（它有可能是成员线程）。
  LCL 的 Synchronize 只能从 TThread 内部调，这里用 Application.QueueAsyncCall
  把活推回主线程 —— 记一个标记，真正的绘制在 DoTick 的 PumpRealEvents 里做。 }
{ 工作线程里被 TRealTeamRun 调用（它跑在成员线程/主控线程上）。

  这里**不能直接碰控件**，也不能在这里 Synchronize —— 回调不是从
  TThread 的方法里发出来的，TThread.Synchronize 要求调用者就是那个线程对象。
  做法照 wxui 的惯例：事件先塞进自己的队列（FRealQ，受 FRealQLock 保护），
  再用 Application.QueueAsyncCall 把 0 长度的消息丢回主线程，
  由 DoRealPump 在主线程里一次性排空队列并重画。
  这样界面秒级响应，也不存在跨线程碰控件。 }
procedure TMonForm.OnRealProgress(const kind, memberID, msg: string);
begin
  FRealQLock.Enter;
  try
    SetLength(FRealQ, Length(FRealQ) + 1);
    FRealQ[High(FRealQ)].Kind := kind;
    FRealQ[High(FRealQ)].MemberID := memberID;
    FRealQ[High(FRealQ)].Text := msg;
    FRealDirty := True;
  finally
    FRealQLock.Leave;
  end;
  { 已经在主线程排了一次就不要再排，避免成员多时把消息队列刷爆 }
  if not FRealPosted then
  begin
    FRealPosted := True;
    Application.QueueAsyncCall(@DoRealPump, 0);
  end;
end;

{ 主线程：把队列排空，刷新流程图与计数。事件正文本身在 FRun 的日志里
  （由 SetRunning/SetDone/SetFailed 写入），DoTick 统一用 EventsSince 取，
  所以这里只需重画状态。 }
procedure TMonForm.DoRealPump(Data: PtrInt);
var
  n: Integer;
  st: TRunLog;
begin
  FRealPosted := False;
  if FReal = nil then
    Exit;

  FRealQLock.Enter;
  try
    n := Length(FRealQ);
    FRealQ := nil;
    FRealDirty := False;
  finally
    FRealQLock.Leave;
  end;
  if Data = 127 then ;   // QueueAsyncCall 回调签名要求带参数

  { 有新事件或还有成员在跑 → 重画。n = 0 也画一次，用于收尾那一下。 }
  st := FRun.Snapshot;
  FFlow.SetRun(st, True, FStore.TeamById(FTeamID).Name,
    TrimU(FTaskEdit.Text), FRun.Finished);
  SyncFlowHeight;
  RefreshCounts;
  FLblElapsed.Caption := ElapsedText(FRun.Elapsed);
  if n > 0 then
    FLastEventAt := Now;
end;

procedure TMonForm.OnRealFinish(Sender: TObject);
begin
  { 这个回调是从执行器的工作线程里发的，同样不能碰控件：
    只把结果搬到队列里，界面在 DoRealPump / DoTick 里取。 }
  if Sender is TRealTeamRun then
  begin
    FRealQLock.Enter;
    try
      FRealSummary := TRealTeamRun(Sender).Summary;
      FRealErr := TRealTeamRun(Sender).ErrMsg;
      FRealDirty := True;
    finally
      FRealQLock.Leave;
    end;
  end;
  FRealPosted := True;
  Application.QueueAsyncCall(@DoRealPump, 0);
end;

{ 保留一个名义上的泵：真跑的事件已经由 DoRealPump 主动推过来了，
  这里只在「没赶上 QueueAsyncCall」时兜个底（比如模态循环没转）。 }
procedure TMonForm.PumpRealEvents;
begin
  if FReal = nil then
    Exit;
  if FRealDirty and (not FRealPosted) then
    DoRealPump(0);
end;

procedure TMonForm.OnRun(Sender: TObject);
begin
  StartRun;
end;

procedure TMonForm.OnStopClick(Sender: TObject);
begin
  StopRun;
end;

{ ---------------------------------------------------------------- 存盘 }

procedure TMonForm.OnSaveRun(Sender: TObject);
var
  err, path: string;
  log: TRunLog;
begin
  if (FRun = nil) or (not RunFinished) then
    Exit;
  log := FRun.Snapshot;
  if not FStore.SaveRun(log, err) then
  begin
    MessageDlg(err, mtError, [mbOk], 0);
    Exit;
  end;
  { 成员产出正文：模拟模式下只有字数，写一份占位文件说明这是模拟产物，
    免得以后有人看到 out\ 里有文件却当成真实结果。 }
  path := PathJoin(FStore.RunDir, log.ID + '.json');
  FResSave := True;
  SetStateText(Tr('已保存：', 'Saved: ') + ExtractFileName(path), clOk);
  ShowMessage(Tr('已保存运行记录：', 'Run saved: ') + path);
end;

procedure TMonForm.OnCopyMarkdown(Sender: TObject);
begin
  if (FRun = nil) or (not RunFinished) then
    Exit;
  Clipboard.AsText := FStore.MarkdownOf(FRun.Snapshot);
  SetStateText(Tr('Markdown 已复制到剪贴板', 'Markdown copied'), clOk);
end;

procedure TMonForm.OnOpenDir(Sender: TObject);
var
  err: string;
begin
  if FStore.EnsureLayout(err) then
    OpenDocument(FStore.RunDir)
  else
    ShowMessage(err);
end;

{ ---------------------------------------------------------------- 入口 }

procedure ShowMonitorDialog(AOwner: TComponent; store: TExpertStore;
  const teamID, task: string; autoRun: Boolean; gate: Boolean;
  injectFail: Boolean; realProv: TProvider; skills: TSkillStore;
  baseReg: TRegistry);
var
  f: TMonForm;
begin
  f := TMonForm.CreateDlg(store, teamID, task, autoRun, gate, injectFail,
    realProv, skills, baseReg);
  try
    if AOwner is TForm then
      f.Position := poMainFormCenter;
    f.ShowModal;
  finally
    f.Free;
  end;
end;

end.