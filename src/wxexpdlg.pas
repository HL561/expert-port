{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxexpdlg;
{ 专家模式 / 团队模式 —— 独立配置设置窗体。

  **单独一个窗体，不塞进设置对话框**：wxdialogs 的 TDlgPage 已有 9 页，
  780px 宽度正好排满（每页 68~76px），再加两页要重排整个页签栏。
  另开一个窗还带来两个好处：
    - 专家表单字段多（ID/名称/职责/角色提示/技能/工具/模型/接口/Key/只读/
      产出上限），塞进设置页的右栏会挤成一团；
    - 「用这个专家开新对话」这种入口放在设置对话框里很别扭，放在独立窗里自然。

  这一层只做三件事：读 store、改 store、落盘。所有校验/规范化逻辑都在
  wxexpert.pas 里（SanitizeTeam / TeamUsable / NormMode / PurgeExpertRefs），
  本单元不重复实现 —— 移植到别的界面框架时，这些规则不用跟着搬。

  技能名与工具名由调用方注入（本单元不认识 wxskills / wxtools），
  这是「界面层不依赖宿主」的一部分：换一个宿主只要把两份名字传进来。

  编号说明：所有 var 都写在过程/函数开头的 var 段，没有用内联 var ——
  FPC 3.2.2 不支持内联 var 声明（实测 Syntax error）。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, Graphics, Controls, Forms, StdCtrls, ExtCtrls, ComCtrls,
  Dialogs, LCLType, LCLIntf, Clipbrd,
  wxutil, wxtheme, wxi18n, wxtypes, wxprovider, wxskills, wxtools, wxexpert;

type
  { 窗体返回值：主窗口据此决定要不要刷新顶栏模式指示器 }
  TExpertDlgResult = record
    ModeChanged: Boolean;
    { 要求主窗口「用这个专家开一个新会话」；空串 = 不要求 }
    NewChatWithExpert: string;
  end;

{ skillNames / toolNames：该环境里可用的技能名与工具名，用于两个多选框。
  pageIndex：0=专家 1=团队 2=试跑 }
{ realProv 传给「试跑」用的监控窗体：非 nil 就真调模型，nil 就演示模拟。 }
function ShowExpertDialog(AOwner: TComponent; store: TExpertStore;
  const skillNames, toolNames: TStrArr;
  const pageIndex: Integer = 0;
  realProv: TProvider = nil; skills: TSkillStore = nil;
  baseReg: TRegistry = nil): TExpertDlgResult;

implementation

uses
  wxmonitor;

const
  dlgW = 900;
  dlgH = 680;
  padX = 16;
  listW = 216;
  formX = padX + listW + 18;

type
  TExpDlgPage = (epExperts, epTeams, epRun);

  { 成员编辑用的临时结构（界面上改完才落盘） }
  TMemEdit = record
    Expert: string;
    Phase: Integer;
    Role: string;
  end;
  TMemEditArr = array of TMemEdit;

  TExpertForm = class(TForm)
  private
    FStore: TExpertStore;
    FRealProv: TProvider;
    FSkillStore: TSkillStore;
    FBaseRegistry: TRegistry;
    FRes: TExpertDlgResult;
    FPage: TExpDlgPage;
    FTabBtns: array[TExpDlgPage] of TWxButton;
    FPages: array[TExpDlgPage] of TPanel;
    FSkillNames: TStrArr;
    FToolNames: TStrArr;

    { ---- 模式区（三页共用，固定在顶部） ---- }
    FMoExpert: TWxSelect;
    FMoTeam: TWxCheck;
    FMoTeamSel: TWxSelect;
    FMoTimeout: TComboBox;
    FMoParallel: TComboBox;
    FMoResult: TComboBox;
    FMoHint: TLabel;

    { ---- 专家页 ---- }
    FExList: TListBox;
    FExSel: Integer;
    FExNew: Boolean;
    FExID: TEdit;
    FExName: TEdit;
    FExBrief: TEdit;
    FExSystem: TMemo;
    FExSkills: TListBox;
    FExTools: TListBox;
    FExModel: TEdit;
    FExBase: TEdit;
    FExKey: TEdit;
    FExRO: TWxCheck;
    FExKB: TEdit;
    FExMsg: TLabel;

    { ---- 团队页 ---- }
    FTmList: TListBox;
    FTmSel: Integer;
    FTmNew: Boolean;
    FTmID: TEdit;
    FTmName: TEdit;
    FTmGate: TWxCheck;
    FTmAgg: TMemo;
    FTmMembers: TListBox;
    FTmAdd: TWxSelect;
    FTmMemberIdx: TComboBox;
    FTmPhase: TComboBox;
    FTmRole: TEdit;
    FTmMsg: TLabel;
    { 团队成员的工作副本：界面上的增删改先改这个，点保存才写回 store }
    FMem: TMemEditArr;
    { 列表行号 → FMem 下标。列表按阶段排序显示，与 FMem 顺序不一致，
      所有"选中第几行"的操作都靠这张表换算，绝不靠反查。 }
    FMemRow: TIntArr;
    { 当前正在编辑的成员在 FMem 里的下标（-1 = 没选） }
    FMemSel: Integer;

    { ---- 试跑页 ---- }
    FRunTask: TMemo;
    FRunTeam: TWxSelect;
    FRunHint: TLabel;
    FBtnRunReal: TWxButton;

    { ---- 调试入口（WXD_MON）：给自动化验证用 ---- }
    FAutoTeam: string;

    procedure BuildUI;
    procedure BuildModeBar(P: TPanel);
    procedure MakeTabs(Host: TWinControl);
    procedure BuildExpertPage(P: TPanel);
    procedure BuildTeamPage(P: TPanel);
    procedure BuildRunPage(P: TPanel);
    procedure BuildFooter;

    procedure ShowPage(p: TExpDlgPage);
    procedure OnTabClick(Sender: TObject);
    function  PageTitle(p: TExpDlgPage): string;

    { 模式 }
    procedure LoadMode;
    procedure OnModeChanged(Sender: TObject);
    procedure OnTeamToggle(Sender: TObject);
    procedure SaveModeOnly(const msg: string);

    { 专家页 }
    procedure RefreshExpertList;
    procedure OnExpertPick(Sender: TObject);
    procedure OnExpertNew(Sender: TObject);
    procedure OnExpertDel(Sender: TObject);
    procedure OnExpertSave(Sender: TObject);
    procedure OnExpertNewChat(Sender: TObject);
    procedure LoadExpertForm(i: Integer);
    procedure ClearExpertForm;
    function  CollectExpert(out e: TExpertCfg; out why: string): Boolean;

    { 团队页 }
    procedure RefreshTeamList;
    procedure OnTeamPick(Sender: TObject);
    procedure OnTeamNew(Sender: TObject);
    procedure OnTeamDel(Sender: TObject);
    procedure OnTeamSave(Sender: TObject);
    procedure LoadTeamForm(i: Integer);
    procedure ClearTeamForm;
    function  CollectTeam(out t: TTeamCfg; out why: string): Boolean;
    procedure RefreshMemberList(keepSel: Integer = -1);
    procedure OnMemberPick(Sender: TObject);
    procedure OnMemberAddPick(Sender: TObject);
    procedure OnMemberExpertChanged(Sender: TObject);
    procedure OnMemberPhaseChanged(Sender: TObject);
    procedure OnMemberRoleChanged(Sender: TObject);
    procedure OnMemberDel(Sender: TObject);
    procedure OnMemberUp(Sender: TObject);
    procedure LoadMemberFields(i: Integer);

    { 试跑页 }
    procedure OnRunSimulate(Sender: TObject);
    procedure OnRunReal(Sender: TObject);
    function  RunTeamID: string;

    { 底部 }
    procedure OnOpenDir(Sender: TObject);
    procedure OnExportReadme(Sender: TObject);
    procedure OnCloseClick(Sender: TObject);
    procedure DoKey(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure OnShowDlg(Sender: TObject);
    procedure DoAutoMon(Sender: TObject);
  public
    { 试跑页的「真跑」用的引擎配置；nil 表示这次没有可用引擎（只让演示）。
      公开写，调用方拿不到它，试跑按钮就退化成模拟。 }
    property RealProvider: TProvider read FRealProv write FRealProv;
    { 真跑时把技能库交给监控窗体：成员没有 use_skill 工具，
      所以专家 whitelist 里的技能正文由执行器一次性注入 system。 }
    property SkillStore: TSkillStore read FSkillStore write FSkillStore;
    { 成员的父 Registry：非 nil 时成员才能用工具（read_file / list_dir / use_skill）。 }
    property BaseRegistry: TRegistry read FBaseRegistry write FBaseRegistry;
    constructor CreateDlg(store: TExpertStore; const skillNames, toolNames: TStrArr;
      pageIndex: Integer);
    property Res: TExpertDlgResult read FRes;
  end;

{ ---------------------------------------------------------------- 小工具 }

function ComboVal(c: TComboBox): string;
begin
  if (c.ItemIndex >= 0) and (c.ItemIndex < c.Items.Count) then
    Result := c.Items[c.ItemIndex]
  else
    Result := '';
end;

function ComboInt(c: TComboBox; const def: Integer): Integer;
var
  n: Integer;
begin
  n := StrToIntDef(TrimU(ComboVal(c)), def);
  if n < 0 then
    n := def;
  Result := n;
end;

{ 把 s 选进下拉框；值不在标准项里就临时插一项顶上，绝不把框留成空的 ——
  空框看起来像「没设」，一保存就把真实值抹了。 }
procedure SetComboText(c: TComboBox; const s: string);
var
  i, idx: Integer;
begin
  idx := -1;
  for i := 0 to c.Items.Count - 1 do
    if SameText(c.Items[i], s) then
    begin
      idx := i;
      Break;
    end;
  if idx < 0 then
  begin
    c.Items.Add(s);
    idx := c.Items.Count - 1;
  end;
  c.ItemIndex := idx;
end;

{ 一个小节标题（比正文小一档、灰色，用来分段） }
function NewSect(P: TWinControl; const cap: string; x, y: Integer): TLabel;
begin
  Result := NewLabel(P, cap, x, y, clMuted);
  SetUiFont(Result.Font, 8, True);
end;

{ ---------------------------------------------------------------- 构造 }

constructor TExpertForm.CreateDlg(store: TExpertStore;
  const skillNames, toolNames: TStrArr; pageIndex: Integer);
begin
  inherited CreateNew(nil);
  FStore := store;
  FSkillNames := skillNames;
  FToolNames := toolNames;
  FRes.ModeChanged := False;
  FRes.NewChatWithExpert := '';
  FExSel := -1;
  FExNew := False;
  FTmSel := -1;
  FTmNew := False;
  FMem := nil;
  FMemRow := nil;
  FMemSel := -1;
  Caption := Tr('专家与团队', 'Experts & Teams');
  BorderStyle := bsSizeable;
  Position := poScreenCenter;
  ClientWidth := dlgW;
  ClientHeight := dlgH;
  Constraints.MinWidth := 860;
  Constraints.MinHeight := 620;
  StyleForm(Self);
  KeyPreview := True;
  OnKeyDown := @DoKey;

  BuildUI;
  LoadMode;
  RefreshExpertList;
  RefreshTeamList;
  case pageIndex of
    1: ShowPage(epTeams);
    2: ShowPage(epRun);
    else ShowPage(epExperts);
  end;
  OnShow := @OnShowDlg;

  { 调试入口（与主窗口的 WXD_OPEN_PAGE 同类，只给自动化截图/验证用）：
      WXD_MON=<teamID>  窗体显示出来后直接打开监控窗并按模拟模式跑一遍。
      WXD_MON_GATE=0/1  覆盖阶段门勾选；WXD_MON_FAIL=1 注入一次失败。
    远程桌面里 SetCursorPos 无效、点不了按钮，只能靠这条通道驱动。 }
  if TrimU(GetEnvironmentVariable('WXD_MON')) <> '' then
  begin
    FAutoTeam := TrimU(GetEnvironmentVariable('WXD_MON'));
    with TTimer.Create(Self) do
    begin
      Interval := 600;
      OnTimer := @DoAutoMon;
      Enabled := True;
    end;
  end;
end;

procedure TExpertForm.OnShowDlg(Sender: TObject);
begin
  { 深色主题下把原生滚动条也涂暗；浅色主题下涂暗会变成一根黑条 }
  if CurrentTheme.Dark then
  begin
    DarkenWindow(Handle);
    DarkenWindow(FExSystem.Handle);
    DarkenWindow(FExSkills.Handle);
    DarkenWindow(FExTools.Handle);
    DarkenWindow(FExList.Handle);
    DarkenWindow(FTmMembers.Handle);
    DarkenWindow(FTmList.Handle);
  end;
end;

procedure TExpertForm.DoKey(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_ESCAPE then
  begin
    ModalResult := mrCancel;
    Key := 0;
  end;
end;

function TExpertForm.PageTitle(p: TExpDlgPage): string;
begin
  case p of
    epTeams: Result := Tr('团队', 'Teams');
    epRun:   Result := Tr('试跑', 'Dry run');
    else     Result := Tr('专家', 'Experts');
  end;
end;

{ ---------------------------------------------------------------- 布局 }

procedure TExpertForm.BuildUI;
var
  mo, body, pg: TPanel;
  p: TExpDlgPage;
begin
  { **alTop 的堆叠顺序**：LCL 里同是 alTop 的兄弟控件，后创建的排在更上面。
    所以这里刻意「从下往上」建：页签栏最下 → 1px 分隔线 → 模式区最上。
    按自然顺序建会得到「页签在模式区上面」，与设计图正好相反（实测过）。 }
  MakeTabs(Self);

  with TPanel.Create(Self) do
  begin
    Parent := Self;
    Align := alTop;
    Height := 1;
    BevelOuter := bvNone;
    Color := clBorder;
  end;

  mo := TPanel.Create(Self);
  mo.Parent := Self;
  mo.Align := alTop;
  mo.Height := 104;
  mo.BevelOuter := bvNone;
  mo.Color := clPanel;
  BuildModeBar(mo);

  BuildFooter;

  body := TPanel.Create(Self);
  body.Parent := Self;
  body.Align := alClient;
  body.BevelOuter := bvNone;
  body.Color := clBg;

  for p := Low(TExpDlgPage) to High(TExpDlgPage) do
  begin
    pg := TPanel.Create(Self);
    pg.Parent := body;
    pg.Align := alClient;
    pg.BevelOuter := bvNone;
    pg.Color := clBg;
    pg.Visible := False;
    FPages[p] := pg;
  end;

  BuildExpertPage(FPages[epExperts]);
  BuildTeamPage(FPages[epTeams]);
  BuildRunPage(FPages[epRun]);
end;

procedure TExpertForm.MakeTabs(Host: TWinControl);
var
  bar: TPanel;
  p: TExpDlgPage;
  x: Integer;
  b: TWxButton;
begin
  bar := TPanel.Create(Self);
  bar.Parent := Host;
  bar.Align := alTop;
  bar.Height := 44;
  bar.BevelOuter := bvNone;
  bar.Color := clPanel;

  x := padX;
  for p := Low(TExpDlgPage) to High(TExpDlgPage) do
  begin
    b := NewButton(bar, PageTitle(p), x, 8, 92, 28, @OnTabClick);
    b.Tag := Ord(p);
    FTabBtns[p] := b;
    Inc(x, 96);
  end;
end;

procedure TExpertForm.OnTabClick(Sender: TObject);
var
  p: TExpDlgPage;
begin
  { 按对象反查，不用 Tag：Tag 是 TComponent 的公开属性，别处也可能用到，
    一旦被覆盖就会出现「点专家跳试跑」这种错位。 }
  for p := Low(TExpDlgPage) to High(TExpDlgPage) do
    if FTabBtns[p] = Sender then
    begin
      ShowPage(p);
      Exit;
    end;
end;

procedure TExpertForm.ShowPage(p: TExpDlgPage);
var
  q: TExpDlgPage;
begin
  FPage := p;
  for q := Low(TExpDlgPage) to High(TExpDlgPage) do
  begin
    FPages[q].Visible := (q = p);
    if FTabBtns[q] <> nil then
      FTabBtns[q].Checked := (q = p);
  end;
end;

procedure TExpertForm.BuildFooter;
var
  foot, rightBox: TPanel;
  bc: TWxButton;
begin
  foot := TPanel.Create(Self);
  foot.Parent := Self;
  foot.Align := alBottom;
  foot.Height := 48;
  foot.BevelOuter := bvNone;
  foot.Color := clPanel;
  NewButton(foot, Tr('打开配置目录', 'Open config folder'), padX, 10, 136, 28, @OnOpenDir);
  NewButton(foot, Tr('导出 experts.md', 'Export experts.md'), padX + 144, 10, 136, 28,
    @OnExportReadme);

  { 关闭按钮贴右边。不用锚定：Anchors 是相对**父控件初始化时**的宽度算的，
    而 foot 此刻刚 Create、宽度还是 0，锚定偏移会被算成 -96，按钮跑到窗外面。
    改成一个 alRight 的容器 + 把按钮放里面，宽度就跟着窗口走了。 }
  rightBox := TPanel.Create(foot);
  rightBox.Parent := foot;
  rightBox.Align := alRight;
  rightBox.Width := 120;
  rightBox.BevelOuter := bvNone;
  rightBox.Color := clPanel;
  bc := NewButton(rightBox, Tr('关闭', 'Close'), 12, 10, 96, 28, @OnCloseClick);
  bc.Accent := True;
end;

procedure TExpertForm.BuildModeBar(P: TPanel);
var
  y: Integer;
begin
  y := 10;
  NewSect(P, Tr('模式', 'Mode'), padX, y);

  Inc(y, 20);
  NewLabel(P, Tr('专家模式', 'Expert'), padX, y + 4, clDim);
  FMoExpert := TWxSelect.Create(P);
  FMoExpert.Parent := P;
  FMoExpert.SetBounds(padX + 68, y, 210, 26);
  FMoExpert.OnPick := @OnModeChanged;

  FMoTeam := TWxCheck.Create(P);
  FMoTeam.Parent := P;
  FMoTeam.SetBounds(padX + 296, y + 2, 140, 22);
  FMoTeam.Caption := Tr('启用团队模式', 'Team mode');
  FMoTeam.OnClick := @OnTeamToggle;

  NewLabel(P, Tr('默认团队', 'Default team'), padX + 444, y + 4, clDim);
  FMoTeamSel := TWxSelect.Create(P);
  FMoTeamSel.Parent := P;
  FMoTeamSel.SetBounds(padX + 512, y, 196, 26);
  FMoTeamSel.OnPick := @OnModeChanged;

  Inc(y, 34);
  NewLabel(P, Tr('单成员超时', 'Timeout'), padX, y + 4, clDim);
  FMoTimeout := TComboBox.Create(P);
  FMoTimeout.Parent := P;
  FMoTimeout.Style := csDropDownList;
  FMoTimeout.SetBounds(padX + 76, y, 70, 24);
  StyleCombo(FMoTimeout);
  FMoTimeout.Items.Add('60');
  FMoTimeout.Items.Add('120');
  FMoTimeout.Items.Add('180');
  FMoTimeout.Items.Add('300');
  FMoTimeout.Items.Add('600');
  FMoTimeout.Items.Add('900');
  FMoTimeout.OnChange := @OnModeChanged;
  NewLabel(P, Tr('秒', 'sec'), padX + 150, y + 4, clDim);

  NewLabel(P, Tr('并行上限', 'Parallel'), padX + 186, y + 4, clDim);
  FMoParallel := TComboBox.Create(P);
  FMoParallel.Parent := P;
  FMoParallel.Style := csDropDownList;
  FMoParallel.SetBounds(padX + 246, y, 54, 24);
  StyleCombo(FMoParallel);
  FMoParallel.Items.Add('1');
  FMoParallel.Items.Add('2');
  FMoParallel.Items.Add('3');
  FMoParallel.Items.Add('4');
  FMoParallel.Items.Add('6');
  FMoParallel.Items.Add('8');
  FMoParallel.OnChange := @OnModeChanged;

  NewLabel(P, Tr('结果回传', 'Result'), padX + 318, y + 4, clDim);
  FMoResult := TComboBox.Create(P);
  FMoResult.Parent := P;
  FMoResult.Style := csDropDownList;
  FMoResult.SetBounds(padX + 382, y, 160, 24);
  StyleCombo(FMoResult);
  FMoResult.Items.Add(Tr('摘要+落盘', 'Digest'));
  FMoResult.Items.Add(Tr('全文回传', 'Full'));
  FMoResult.OnChange := @OnModeChanged;

  FMoHint := NewLabel(P, '', padX + 556, y + 4, clWarn);
  FMoHint.AutoSize := False;
  FMoHint.SetBounds(padX + 556, y + 4, 320, 18);
end;

procedure TExpertForm.BuildExpertPage(P: TPanel);
{ 专家页布局（窗口 900 宽，去掉左列表 216 与内边距后，表单区 250..884 = 634 宽）：

      250        630   640        872
      |-- 左列 380 --|   |-- 右列 232 --|
  12  ID                模型
  44  名称              接口
  76  一句话职责        Key
 108  角色提示(380x84)  （留空继承主引擎）
 200  技能[150] 工具[150]
 320  只读   产出上限
 356  [保存] [用这个专家开新对话]
 392  提示消息

  右列只放「接口覆盖」三行：这三项平时不动，摆一列不挡主流程。
  之前把技能/工具也挤在同一行，会和右列编辑框叠在一起（实测过）。 }
var
  y, colL, colR, colW, rW: Integer;
begin
  colL := formX;              // 250
  colR := formX + 390;        // 640
  colW := 380;                // 左列编辑框宽
  rW := 170;                  // 右列编辑框宽

  { ---------- 左：专家列表 ---------- }
  FExList := TListBox.Create(P);
  FExList.Parent := P;
  FExList.SetBounds(padX, 12, listW, 372);
  StyleList(FExList);
  FExList.OnClick := @OnExpertPick;
  FExList.Anchors := [akLeft, akTop];
  NewButton(P, Tr('新建', 'New'), padX, 392, 102, 28, @OnExpertNew);
  NewButton(P, Tr('删除', 'Delete'), padX + 110, 392, 102, 28, @OnExpertDel);

  { ---------- 左列 ---------- }
  y := 12;
  NewLabel(P, 'ID', colL, y + 4, clDim);
  FExID := TEdit.Create(P);
  FExID.Parent := P;
  FExID.SetBounds(colL + 78, y, colW - 78, 24);
  StyleEdit(FExID);

  Inc(y, 32);
  NewLabel(P, Tr('名称', 'Name'), colL, y + 4, clDim);
  FExName := TEdit.Create(P);
  FExName.Parent := P;
  FExName.SetBounds(colL + 78, y, colW - 78, 24);
  StyleEdit(FExName);

  Inc(y, 32);
  NewLabel(P, Tr('一句话职责', 'Brief'), colL, y + 4, clDim);
  FExBrief := TEdit.Create(P);
  FExBrief.Parent := P;
  FExBrief.SetBounds(colL + 78, y, colW - 78, 24);
  StyleEdit(FExBrief);

  Inc(y, 34);
  NewLabel(P, Tr('角色提示', 'System'), colL, y, clDim);
  FExSystem := TMemo.Create(P);
  FExSystem.Parent := P;
  FExSystem.SetBounds(colL + 78, y, colW - 78, 84);
  FExSystem.ScrollBars := ssAutoVertical;
  StyleInput(FExSystem);

  { ---------- 右列：接口覆盖 ---------- }
  y := 12;
  NewLabel(P, Tr('模型', 'Model'), colR, y + 4, clDim);
  FExModel := TEdit.Create(P);
  FExModel.Parent := P;
  FExModel.SetBounds(colR + 56, y, rW, 24);
  StyleEdit(FExModel);

  Inc(y, 32);
  NewLabel(P, Tr('接口', 'Base'), colR, y + 4, clDim);
  FExBase := TEdit.Create(P);
  FExBase.Parent := P;
  FExBase.SetBounds(colR + 56, y, rW, 24);
  StyleEdit(FExBase);

  Inc(y, 32);
  NewLabel(P, 'Key', colR, y + 4, clDim);
  FExKey := TEdit.Create(P);
  FExKey.Parent := P;
  FExKey.SetBounds(colR + 56, y, rW, 24);
  FExKey.PasswordChar := '*';
  StyleEdit(FExKey);

  Inc(y, 34);
  NewLabel(P, Tr('留空继承主引擎', 'Blank = inherit'), colR, y, clMuted);

  { ---------- 技能 / 工具（左列下方并排两格） ---------- }
  y := 200;
  NewSect(P, Tr('允许的技能（不选=全部）', 'Skills (none = all)'), colL + 78, y);
  NewSect(P, Tr('允许的工具（不选=继承）', 'Tools (none = inherit)'), colL + 238, y);
  Inc(y, 20);
  FExSkills := TListBox.Create(P);
  FExSkills.Parent := P;
  FExSkills.SetBounds(colL + 78, y, 150, 100);
  FExSkills.MultiSelect := True;
  StyleList(FExSkills);
  FExTools := TListBox.Create(P);
  FExTools.Parent := P;
  FExTools.SetBounds(colL + 238, y, 150, 100);
  FExTools.MultiSelect := True;
  StyleList(FExTools);

  { 技能/工具右侧还有 640-250-388=... 空位：把「只读 / 产出上限」放在这一行的右边 }
  NewLabel(P, '', colR, y, clMuted);   // 占位，保持视觉对齐
  FExRO := TWxCheck.Create(P);
  FExRO.Parent := P;
  FExRO.SetBounds(colR, y + 4, 120, 22);
  FExRO.Caption := Tr('只读', 'Read-only');
  NewLabel(P, Tr('产出上限', 'Max out'), colR, y + 34, clDim);
  FExKB := TEdit.Create(P);
  FExKB.Parent := P;
  FExKB.SetBounds(colR + 64, y + 30, 56, 24);
  StyleEdit(FExKB);
  NewLabel(P, 'KB', colR + 126, y + 34, clDim);

  { ---------- 操作与提示 ---------- }
  y := 330;
  NewButton(P, Tr('保存', 'Save'), colL + 78, y, 110, 30, @OnExpertSave).Accent := True;
  NewButton(P, Tr('用这个专家开新对话', 'New chat as expert'), colL + 196, y, 190, 30,
    @OnExpertNewChat);

  Inc(y, 38);
  FExMsg := NewLabel(P, '', colL + 78, y, clWarn);
  FExMsg.AutoSize := False;
  FExMsg.SetBounds(colL + 78, y, colW - 78, 36);
  FExMsg.WordWrap := True;
end;

procedure TExpertForm.BuildTeamPage(P: TPanel);
var
  y, i: Integer;
begin
  FTmList := TListBox.Create(P);
  FTmList.Parent := P;
  FTmList.SetBounds(padX, 12, listW, 372);
  StyleList(FTmList);
  FTmList.OnClick := @OnTeamPick;
  FTmList.Anchors := [akLeft, akTop];
  NewButton(P, Tr('新建', 'New'), padX, 392, 102, 28, @OnTeamNew);
  NewButton(P, Tr('删除', 'Delete'), padX + 110, 392, 102, 28, @OnTeamDel);

  y := 12;
  NewLabel(P, 'ID', formX, y + 4, clDim);
  FTmID := TEdit.Create(P);
  FTmID.Parent := P;
  FTmID.SetBounds(formX + 76, y, 200, 24);
  StyleEdit(FTmID);
  NewLabel(P, Tr('名称', 'Name'), formX + 292, y + 4, clDim);
  FTmName := TEdit.Create(P);
  FTmName.Parent := P;
  FTmName.SetBounds(formX + 336, y, 250, 24);
  StyleEdit(FTmName);

  Inc(y, 32);
  FTmGate := TWxCheck.Create(P);
  FTmGate.Parent := P;
  FTmGate.SetBounds(formX + 76, y + 2, 320, 22);
  FTmGate.Caption := Tr('阶段门（前序失败则后续整段跳过）', 'Phase gate');
  NewLabel(P, Tr('汇总规范（留空用内置四段式）', 'Aggregate (blank = built-in)'),
    formX + 76, y + 28, clMuted);

  Inc(y, 48);
  FTmAgg := TMemo.Create(P);
  FTmAgg.Parent := P;
  FTmAgg.SetBounds(formX + 76, y, 500, 46);
  FTmAgg.ScrollBars := ssAutoVertical;
  StyleInput(FTmAgg);

  Inc(y, 58);
  NewSect(P, Tr('成员（同一阶段并行）', 'Members (same phase = parallel)'),
    formX + 76, y);
  Inc(y, 20);
  FTmMembers := TListBox.Create(P);
  FTmMembers.Parent := P;
  FTmMembers.SetBounds(formX + 76, y, 370, 156);
  StyleList(FTmMembers);
  FTmMembers.OnClick := @OnMemberPick;

  FTmAdd := TWxSelect.Create(P);
  FTmAdd.Parent := P;
  FTmAdd.SetBounds(formX + 456, y, 158, 26);
  FTmAdd.Placeholder := Tr('添加成员…', 'Add member…');
  FTmAdd.OnPick := @OnMemberAddPick;

  NewButton(P, Tr('删除成员', 'Remove'), formX + 456, y + 34, 158, 26, @OnMemberDel);
  NewButton(P, Tr('上移', 'Move up'), formX + 456, y + 68, 158, 26, @OnMemberUp);

  { 选中成员的三个属性 }
  Inc(y, 168);
  NewLabel(P, Tr('成员专家', 'Expert'), formX + 76, y + 4, clDim);
  FTmMemberIdx := TComboBox.Create(P);
  FTmMemberIdx.Parent := P;
  FTmMemberIdx.Style := csDropDownList;
  FTmMemberIdx.SetBounds(formX + 140, y, 150, 24);
  StyleCombo(FTmMemberIdx);
  FTmMemberIdx.OnChange := @OnMemberExpertChanged;

  NewLabel(P, Tr('阶段', 'Phase'), formX + 302, y + 4, clDim);
  FTmPhase := TComboBox.Create(P);
  FTmPhase.Parent := P;
  FTmPhase.Style := csDropDownList;
  FTmPhase.SetBounds(formX + 338, y, 56, 24);
  StyleCombo(FTmPhase);
  for i := 1 to 9 do
    FTmPhase.Items.Add(IntToStr(i));
  FTmPhase.OnChange := @OnMemberPhaseChanged;

  NewLabel(P, Tr('角色名', 'Role'), formX + 402, y + 4, clDim);
  FTmRole := TEdit.Create(P);
  FTmRole.Parent := P;
  FTmRole.SetBounds(formX + 448, y, 166, 24);
  StyleEdit(FTmRole);
  FTmRole.OnChange := @OnMemberRoleChanged;

  Inc(y, 34);
  NewButton(P, Tr('保存', 'Save'), formX + 76, y, 110, 30, @OnTeamSave).Accent := True;

  Inc(y, 36);
  FTmMsg := NewLabel(P, '', formX + 76, y, clWarn);
  FTmMsg.AutoSize := False;
  FTmMsg.SetBounds(formX + 76, y, 560, 18);
end;

procedure TExpertForm.BuildRunPage(P: TPanel);
var
  y: Integer;
begin
  y := 14;
  NewSect(P, Tr('试跑：模拟不花钱，真跑会调接口', 'Dry run: simulated or live'),
    padX, y);
  Inc(y, 24);
  NewLabel(P, Tr('团队', 'Team'), padX, y + 4, clDim);
  FRunTeam := TWxSelect.Create(P);
  FRunTeam.Parent := P;
  FRunTeam.SetBounds(padX + 52, y, 240, 26);

  Inc(y, 40);
  NewLabel(P, Tr('任务描述', 'Task'), padX, y, clDim);
  Inc(y, 20);
  FRunTask := TMemo.Create(P);
  FRunTask.Parent := P;
  FRunTask.SetBounds(padX, y, 600, 90);
  FRunTask.ScrollBars := ssAutoVertical;
  StyleInput(FRunTask);
  FRunTask.Lines.Text := Tr('审一下这份季度报表，重点看勾稽关系和异常波动。',
    'Review this quarterly report: cross-footing and unusual swings.');

  Inc(y, 102);
  NewButton(P, Tr('模拟运行（打开监控窗）', 'Run simulation'), padX, y, 210, 32,
    @OnRunSimulate);
  FBtnRunReal := NewButton(P, Tr('真跑（调真模型）', 'Live run (real model)'),
    padX + 222, y, 190, 32, @OnRunReal);
  FBtnRunReal.Accent := True;

  Inc(y, 44);
  FRunHint := NewLabel(P, '', padX, y, clMuted);
  FRunHint.AutoSize := False;
  FRunHint.SetBounds(padX, y, 660, 130);
  FRunHint.Caption := Tr(
    '模拟：只推进状态机，不发网络请求（演示阶段门、并行、汇总都用它）。' + sLineBreak +
    '真跑：成员真的去调模型，走主引擎的模型与 Key；每个专家还能单独覆盖。' + sLineBreak +
    '  · 成员有只读工具（read_file / list_dir）：短材料贴进任务，长材料给路径。' + sLineBreak +
    '  · 成员产出的全文会存到 teams\<团队>\out\，右侧汇总里可以点开。',
    'Simulated: state machine only, no network calls.' + sLineBreak +
    'Live: members really call the model using the main engine credentials.' + sLineBreak +
    '  · members have read-only tools (read_file / list_dir): paste short material, or give paths.' + sLineBreak +
    '  · full member output is written under teams\<team>\out\.');
end;

{ ---------------------------------------------------------------- 模式区 }

procedure TExpertForm.LoadMode;
var
  ids: TStrArr;
  i: Integer;
  cur: string;
begin
  FMoExpert.Items.Clear;
  FMoExpert.Items.Add(Tr('（普通模式）', '(normal)'));
  ids := FStore.ExpertIDs;
  for i := 0 to High(ids) do
    FMoExpert.Items.Add(FStore.ExpertNameOf(ids[i]) + '  ·  ' + ids[i]);
  cur := FStore.Mode.ExpertMode;
  FMoExpert.ItemIndex := 0;
  for i := 0 to High(ids) do
    if SameText(ids[i], cur) then
    begin
      FMoExpert.ItemIndex := i + 1;
      Break;
    end;

  FMoTeamSel.Items.Clear;
  FMoTeamSel.Items.Add(Tr('（不指定）', '(none)'));
  ids := FStore.TeamIDs;
  for i := 0 to High(ids) do
    FMoTeamSel.Items.Add(FStore.TeamNames[i] + '  ·  ' + ids[i]);
  cur := FStore.Mode.TeamDefault;
  FMoTeamSel.ItemIndex := 0;
  for i := 0 to High(ids) do
    if SameText(ids[i], cur) then
    begin
      FMoTeamSel.ItemIndex := i + 1;
      Break;
    end;

  FMoTeam.Checked := FStore.Mode.TeamMode;
  SetComboText(FMoTimeout, IntToStr(FStore.Mode.MemberTimeout));
  SetComboText(FMoParallel, IntToStr(FStore.Mode.MaxParallel));
  if SameText(FStore.Mode.ResultMode, 'full') then
    FMoResult.ItemIndex := 1
  else
    FMoResult.ItemIndex := 0;

  { 静默失效提示：团队开关开着但一个专家都没有 }
  if FStore.Mode.TeamMode and (FStore.ExpertCount = 0) then
  begin
    FMoHint.Caption := Tr('已开团队模式，但还没有专家', 'Team mode on, no experts yet');
    FMoHint.Font.Color := clWarn;
  end
  else
    FMoHint.Caption := '';

  { 试跑页的团队下拉 }
  if FRunTeam <> nil then
  begin
    FRunTeam.Items.Clear;
    ids := FStore.TeamIDs;
    for i := 0 to High(ids) do
      FRunTeam.Items.Add(FStore.TeamNames[i] + '  ·  ' + ids[i]);
    if FRunTeam.Items.Count > 0 then
    begin
      i := FStore.TeamIndex(FStore.Mode.TeamDefault);
      if i < 0 then
        i := 0;
      FRunTeam.ItemIndex := i;
    end;
  end;
end;

procedure TExpertForm.SaveModeOnly(const msg: string);
var
  err: string;
  m: TModeCfg;
  ids: TStrArr;
begin
  m := FStore.Mode;
  ids := FStore.ExpertIDs;
  if (FMoExpert.ItemIndex > 0) and (FMoExpert.ItemIndex - 1 <= High(ids)) then
    m.ExpertMode := ids[FMoExpert.ItemIndex - 1]
  else
    m.ExpertMode := '';
  ids := FStore.TeamIDs;
  if (FMoTeamSel.ItemIndex > 0) and (FMoTeamSel.ItemIndex - 1 <= High(ids)) then
    m.TeamDefault := ids[FMoTeamSel.ItemIndex - 1]
  else
    m.TeamDefault := '';
  m.TeamMode := FMoTeam.Checked;
  m.MemberTimeout := ComboInt(FMoTimeout, cxDefaultMemberTimeout);
  m.MaxParallel := ComboInt(FMoParallel, cxDefaultMaxParallel);
  if FMoResult.ItemIndex = 1 then
    m.ResultMode := 'full'
  else
    m.ResultMode := 'digest';
  FStore.Mode := m;
  if not FStore.SaveMode(err) then
  begin
    FMoHint.Caption := Tr('保存失败：', 'Save failed: ') + err;
    FMoHint.Font.Color := clErr;
    Exit;
  end;
  FRes.ModeChanged := True;
  if TrimU(msg) <> '' then
  begin
    FMoHint.Caption := msg;
    FMoHint.Font.Color := clOk;
  end;
end;

procedure TExpertForm.OnModeChanged(Sender: TObject);
begin
  SaveModeOnly(Tr('已保存', 'Saved'));
end;

procedure TExpertForm.OnTeamToggle(Sender: TObject);
begin
  if FMoTeam.Checked and (FStore.ExpertCount = 0) then
  begin
    FMoHint.Caption := Tr('先建至少一个专家，团队才有成员可派',
      'Create an expert first');
    FMoHint.Font.Color := clWarn;
  end;
  SaveModeOnly('');
end;

{ ---------------------------------------------------------------- 专家页 }

procedure TExpertForm.RefreshExpertList;
var
  i: Integer;
  e: TExpertCfg;
  md: string;
begin
  FExList.Items.BeginUpdate;
  try
    FExList.Items.Clear;
    for i := 0 to FStore.ExpertCount - 1 do
    begin
      e := FStore.ExpertAt(i);
      if TrimU(e.Model) = '' then
        md := Tr('（继承主引擎）', '(inherit)')
      else
        md := e.Model;
      FExList.Items.Add(Format('%s  ·  %s', [e.Name, md]));
    end;
  finally
    FExList.Items.EndUpdate;
  end;
  if FExSel >= FStore.ExpertCount then
    FExSel := FStore.ExpertCount - 1;
  if (FExSel >= 0) and (FExSel < FExList.Items.Count) then
    FExList.ItemIndex := FExSel;
end;

procedure TExpertForm.ClearExpertForm;
begin
  FExID.Text := '';
  FExName.Text := '';
  FExBrief.Text := '';
  FExSystem.Text := '';
  FExModel.Text := '';
  FExBase.Text := '';
  FExKey.Text := '';
  FExRO.Checked := False;
  FExKB.Text := '';
  FExSkills.ClearSelection;
  FExTools.ClearSelection;
end;

procedure TExpertForm.OnExpertPick(Sender: TObject);
begin
  FExSel := FExList.ItemIndex;
  FExNew := False;
  LoadExpertForm(FExSel);
end;

procedure TExpertForm.OnExpertNew(Sender: TObject);
begin
  ClearExpertForm;
  FExNew := True;
  FExSel := -1;
  FExList.ItemIndex := -1;
  FExID.Enabled := True;
  FExID.Text := MakeUniqueID('new-expert', FStore.ExpertIDs);
  FExMsg.Caption := Tr('填好后点「保存」', 'Fill in, then Save');
  FExMsg.Font.Color := clMuted;
  FExName.SetFocus;
end;

procedure TExpertForm.OnExpertDel(Sender: TObject);
var
  err, nm: string;
begin
  if (FExSel < 0) or (FExSel >= FStore.ExpertCount) then
    Exit;
  nm := FStore.ExpertAt(FExSel).Name;
  if MessageDlg(Format(Tr('删除专家「%s」？团队里对它的引用会一并摘掉。',
      'Delete expert "%s"? Team references will be removed too.'), [nm]),
      mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
    Exit;
  FStore.DelExpert(FExSel);
  if not FStore.Save(err) then
  begin
    FExMsg.Caption := Tr('保存失败：', 'Save failed: ') + err;
    FExMsg.Font.Color := clErr;
    Exit;
  end;
  FStore.ExportReadme(err);
  FExSel := -1;
  ClearExpertForm;
  RefreshExpertList;
  RefreshTeamList;
  LoadMode;
  FExMsg.Caption := Tr('已删除', 'Deleted');
  FExMsg.Font.Color := clOk;
end;

procedure TExpertForm.LoadExpertForm(i: Integer);
var
  e: TExpertCfg;
  k: Integer;
begin
  if (i < 0) or (i >= FStore.ExpertCount) then
    Exit;
  e := FStore.ExpertAt(i);
  FExID.Text := e.ID;
  FExID.Enabled := False;
  FExName.Text := e.Name;
  FExBrief.Text := e.Brief;
  FExSystem.Text := e.System;
  FExModel.Text := e.Model;
  FExBase.Text := e.BaseURL;
  FExKey.Text := e.APIKey;
  FExRO.Checked := e.ReadOnly;
  if e.MaxOutputKB > 0 then
    FExKB.Text := IntToStr(e.MaxOutputKB)
  else
    FExKB.Text := '';

  FExSkills.ClearSelection;
  for k := 0 to FExSkills.Items.Count - 1 do
    if ArrHasText(e.Skills, FExSkills.Items[k]) then
      FExSkills.Selected[k] := True;
  FExTools.ClearSelection;
  for k := 0 to FExTools.Items.Count - 1 do
    if ArrHasText(e.Tools, FExTools.Items[k]) then
      FExTools.Selected[k] := True;

  if e.KeyBroken then
  begin
    FExMsg.Caption := Tr('这个 Key 在本机解不开（配置从别处拷来的），请重填一次',
      'This key cannot be decrypted here; please re-enter it');
    FExMsg.Font.Color := clWarn;
  end
  else
    FExMsg.Caption := '';
end;

function TExpertForm.CollectExpert(out e: TExpertCfg; out why: string): Boolean;
var
  i: Integer;
begin
  Result := False;
  why := '';
  e := NewExpert;
  e.ID := TrimU(FExID.Text);
  e.Name := TrimU(FExName.Text);
  if e.ID = '' then
  begin
    why := Tr('ID 不能为空', 'ID is required');
    Exit;
  end;
  if SlugID(e.ID) <> e.ID then
  begin
    why := Tr('ID 只能用 a-z 0-9 与连字符', 'ID: a-z 0-9 and dashes only');
    Exit;
  end;
  if e.Name = '' then
  begin
    why := Tr('名称不能为空', 'Name is required');
    Exit;
  end;
  e.Brief := TrimU(FExBrief.Text);
  e.System := FExSystem.Text;
  e.Model := TrimU(FExModel.Text);
  e.BaseURL := TrimU(FExBase.Text);
  e.APIKey := TrimU(FExKey.Text);
  e.ReadOnly := FExRO.Checked;
  e.MaxOutputKB := StrToIntDef(TrimU(FExKB.Text), 0);
  if e.MaxOutputKB < 0 then
    e.MaxOutputKB := 0;
  SetLength(e.Skills, 0);
  for i := 0 to FExSkills.Items.Count - 1 do
    if FExSkills.Selected[i] then
    begin
      SetLength(e.Skills, Length(e.Skills) + 1);
      e.Skills[High(e.Skills)] := FExSkills.Items[i];
    end;
  SetLength(e.Tools, 0);
  for i := 0 to FExTools.Items.Count - 1 do
    if FExTools.Selected[i] then
    begin
      SetLength(e.Tools, Length(e.Tools) + 1);
      e.Tools[High(e.Tools)] := FExTools.Items[i];
    end;
  Result := True;
end;

procedure TExpertForm.OnExpertSave(Sender: TObject);
var
  e: TExpertCfg;
  why, err: string;
  idx: Integer;
begin
  if not CollectExpert(e, why) then
  begin
    FExMsg.Caption := why;
    FExMsg.Font.Color := clErr;
    Exit;
  end;
  if FExNew then
  begin
    idx := FStore.AddExpert(e);
    FExNew := False;
    FExSel := idx;
  end
  else
  begin
    if (FExSel < 0) or (FExSel >= FStore.ExpertCount) then
    begin
      FExMsg.Caption := Tr('先选一个专家，或点「新建」', 'Select an expert or click New');
      FExMsg.Font.Color := clErr;
      Exit;
    end;
    if not SameText(FStore.ExpertAt(FExSel).ID, e.ID) then
    begin
      { ID 改动被界面禁掉了，这里再兜一层：真改了就当新建，避免团队引用断掉 }
      FExSel := FStore.AddExpert(e);
    end
    else if not FStore.SetExpert(FExSel, e) then
    begin
      FExMsg.Caption := Tr('ID 与已有专家重复', 'ID already exists');
      FExMsg.Font.Color := clErr;
      Exit;
    end;
  end;
  if not FStore.Save(err) then
  begin
    FExMsg.Caption := Tr('保存失败：', 'Save failed: ') + err;
    FExMsg.Font.Color := clErr;
    Exit;
  end;
  FStore.ExportReadme(err);
  FExID.Enabled := False;
  RefreshExpertList;
  LoadMode;
  FExMsg.Caption := Tr('已保存', 'Saved');
  FExMsg.Font.Color := clOk;
end;

procedure TExpertForm.OnExpertNewChat(Sender: TObject);
begin
  if (FExSel < 0) or (FExSel >= FStore.ExpertCount) then
  begin
    FExMsg.Caption := Tr('先保存这个专家', 'Save this expert first');
    FExMsg.Font.Color := clErr;
    Exit;
  end;
  FRes.NewChatWithExpert := FStore.ExpertAt(FExSel).ID;
  ModalResult := mrOk;
end;

{ ---------------------------------------------------------------- 团队页 }

procedure TExpertForm.RefreshTeamList;
var
  i: Integer;
  t: TTeamCfg;
begin
  FTmList.Items.BeginUpdate;
  try
    FTmList.Items.Clear;
    for i := 0 to FStore.TeamCount - 1 do
    begin
      t := FStore.TeamAt(i);
      FTmList.Items.Add(Format('%s  ·  %d %s', [t.Name, Length(t.Members),
        Tr('人', 'members')]));
    end;
  finally
    FTmList.Items.EndUpdate;
  end;
  if FTmSel >= FStore.TeamCount then
    FTmSel := FStore.TeamCount - 1;
  if (FTmSel >= 0) and (FTmSel < FTmList.Items.Count) then
    FTmList.ItemIndex := FTmSel;
end;

procedure TExpertForm.ClearTeamForm;
begin
  FTmID.Text := '';
  FTmName.Text := '';
  FTmGate.Checked := True;
  FTmAgg.Text := '';
  FMem := nil;
  FMemRow := nil;
  FMemSel := -1;
  FTmMembers.Items.Clear;
end;

procedure TExpertForm.OnTeamPick(Sender: TObject);
begin
  FTmSel := FTmList.ItemIndex;
  FTmNew := False;
  LoadTeamForm(FTmSel);
end;

procedure TExpertForm.OnTeamNew(Sender: TObject);
begin
  ClearTeamForm;
  FTmNew := True;
  FTmSel := -1;
  FTmList.ItemIndex := -1;
  FTmID.Enabled := True;
  FTmID.Text := MakeUniqueID('new-team', FStore.TeamIDs);
  FTmMsg.Caption := Tr('加成员后点「保存」', 'Add members, then Save');
  FTmMsg.Font.Color := clMuted;
end;

procedure TExpertForm.OnTeamDel(Sender: TObject);
var
  err, nm: string;
begin
  if (FTmSel < 0) or (FTmSel >= FStore.TeamCount) then
    Exit;
  nm := FStore.TeamAt(FTmSel).Name;
  if MessageDlg(Format(Tr('删除团队「%s」？', 'Delete team "%s"?'), [nm]),
      mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
    Exit;
  FStore.DelTeam(FTmSel);
  if not FStore.Save(err) then
  begin
    FTmMsg.Caption := Tr('保存失败：', 'Save failed: ') + err;
    FTmMsg.Font.Color := clErr;
    Exit;
  end;
  FStore.ExportReadme(err);
  FTmSel := -1;
  ClearTeamForm;
  RefreshTeamList;
  LoadMode;
  FTmMsg.Caption := Tr('已删除', 'Deleted');
  FTmMsg.Font.Color := clOk;
end;

procedure TExpertForm.LoadTeamForm(i: Integer);
var
  t: TTeamCfg;
  k: Integer;
begin
  if (i < 0) or (i >= FStore.TeamCount) then
    Exit;
  t := FStore.TeamAt(i);
  FTmID.Text := t.ID;
  FTmID.Enabled := False;
  FTmName.Text := t.Name;
  FTmGate.Checked := t.PhaseGate;
  FTmAgg.Text := t.Aggregate;
  { 把团队成员的永久记录拷进工作副本：界面上增删改先改 FMem，
    点「保存」才写回 store。这样误点了删除也不会直接毁掉配置。 }
  SetLength(FMem, Length(t.Members));
  for k := 0 to High(t.Members) do
  begin
    FMem[k].Expert := t.Members[k].Expert;
    FMem[k].Phase := t.Members[k].Phase;
    FMem[k].Role := t.Members[k].Role;
  end;
  FMemSel := -1;
  RefreshMemberList(-1);
  FTmMsg.Caption := '';
end;

procedure TExpertForm.RefreshMemberList(keepSel: Integer);
var
  i, k: Integer;
  nm, ro: string;
  rowOf: Integer;
begin
  FTmMembers.Items.BeginUpdate;
  try
    FTmMembers.Items.Clear;
    SetLength(FMemRow, 0);
    { 按阶段排序显示，与真正执行顺序一致 —— 用户看到的第 1 行就是第一个跑的 }
    for k := 1 to 9 do
      for i := 0 to High(FMem) do
        if FMem[i].Phase = k then
        begin
          nm := FStore.ExpertNameOf(FMem[i].Expert);
          ro := TrimU(FMem[i].Role);
          if ro = '' then
            ro := '-';
          FTmMembers.Items.Add(Format('阶段 %d  ·  %s  ·  %s', [k, nm, ro]));
          SetLength(FMemRow, Length(FMemRow) + 1);
          FMemRow[High(FMemRow)] := i;
        end;
  finally
    FTmMembers.Items.EndUpdate;
  end;
  if (keepSel >= 0) and (keepSel < FTmMembers.Items.Count) then
    FTmMembers.ItemIndex := keepSel;

  { 两个下拉的候选：专家名清单 }
  FTmAdd.Items.Clear;
  FTmMemberIdx.Items.Clear;
  for i := 0 to FStore.ExpertCount - 1 do
  begin
    FTmAdd.Items.Add(FStore.ExpertNames[i]);
    FTmMemberIdx.Items.Add(FStore.ExpertNames[i]);
  end;
  rowOf := 0;
end;

procedure TExpertForm.LoadMemberFields(i: Integer);
var
  k: Integer;
begin
  FMemSel := i;
  if (i < 0) or (i > High(FMem)) then
    Exit;
  for k := 0 to FTmMemberIdx.Items.Count - 1 do
    if SameText(FTmMemberIdx.Items[k], FStore.ExpertNameOf(FMem[i].Expert)) then
    begin
      FTmMemberIdx.ItemIndex := k;
      Break;
    end;
  SetComboText(FTmPhase, IntToStr(FMem[i].Phase));
  FTmRole.Text := FMem[i].Role;
end;

procedure TExpertForm.OnMemberPick(Sender: TObject);
var
  r: Integer;
begin
  r := FTmMembers.ItemIndex;
  if (r < 0) or (r > High(FMemRow)) then
  begin
    FMemSel := -1;
    Exit;
  end;
  LoadMemberFields(FMemRow[r]);
end;

procedure TExpertForm.OnMemberAddPick(Sender: TObject);
var
  idx, row: Integer;
begin
  idx := FTmAdd.ItemIndex;
  FTmAdd.ItemIndex := -1;          // 还原占位「添加成员…」
  if (idx < 0) or (idx >= FStore.ExpertCount) then
    Exit;
  SetLength(FMem, Length(FMem) + 1);
  FMem[High(FMem)].Expert := FStore.ExpertIDs[idx];
  { 新成员默认跟最后一个成员同阶段（并行），符合「先并行采集、再串行成稿」的直觉 }
  if Length(FMem) > 1 then
    FMem[High(FMem)].Phase := FMem[High(FMem) - 1].Phase
  else
    FMem[High(FMem)].Phase := 1;
  FMem[High(FMem)].Role := '';
  RefreshMemberList(-1);
  { 找到新成员在列表里的行，选中它并载入右侧字段 }
  for row := 0 to High(FMemRow) do
    if FMemRow[row] = High(FMem) then
    begin
      FTmMembers.ItemIndex := row;
      LoadMemberFields(High(FMem));
      Break;
    end;
  FTmMsg.Caption := Tr('已加入，记得点「保存」', 'Added — remember to Save');
  FTmMsg.Font.Color := clMuted;
end;

procedure TExpertForm.OnMemberExpertChanged(Sender: TObject);
var
  row: Integer;
begin
  row := FTmMembers.ItemIndex;
  if (FMemSel < 0) or (FMemSel > High(FMem)) then
    Exit;
  if (FTmMemberIdx.ItemIndex < 0) or (FTmMemberIdx.ItemIndex >= FStore.ExpertCount) then
    Exit;
  FMem[FMemSel].Expert := FStore.ExpertIDs[FTmMemberIdx.ItemIndex];
  RefreshMemberList(row);
  FTmMsg.Caption := Tr('已修改，记得点「保存」', 'Changed — remember to Save');
  FTmMsg.Font.Color := clMuted;
end;

procedure TExpertForm.OnMemberPhaseChanged(Sender: TObject);
var
  row: Integer;
begin
  if (FMemSel < 0) or (FMemSel > High(FMem)) then
    Exit;
  FMem[FMemSel].Phase := ComboInt(FTmPhase, 1);
  { 阶段一改，行的位置就变了：重排后按「仍在同一 FMem 下标」重新选中 }
  RefreshMemberList(-1);
  for row := 0 to High(FMemRow) do
    if FMemRow[row] = FMemSel then
    begin
      FTmMembers.ItemIndex := row;
      Break;
    end;
  FTmMsg.Caption := Tr('已修改，记得点「保存」', 'Changed — remember to Save');
  FTmMsg.Font.Color := clMuted;
end;

procedure TExpertForm.OnMemberRoleChanged(Sender: TObject);
begin
  if (FMemSel < 0) or (FMemSel > High(FMem)) then
    Exit;
  { 角色名只影响显示，不改变排序，所以不重排列表（否则每敲一个字光标都会跳） }
  FMem[FMemSel].Role := TrimU(FTmRole.Text);
end;

procedure TExpertForm.OnMemberDel(Sender: TObject);
var
  i, k: Integer;
begin
  i := FMemSel;
  if (i < 0) or (i > High(FMem)) then
    Exit;
  for k := i to High(FMem) - 1 do
    FMem[k] := FMem[k + 1];
  SetLength(FMem, Length(FMem) - 1);
  FMemSel := -1;
  RefreshMemberList(-1);
  FTmMsg.Caption := Tr('已移除，记得点「保存」', 'Removed — remember to Save');
  FTmMsg.Font.Color := clMuted;
end;

procedure TExpertForm.OnMemberUp(Sender: TObject);
var
  i: Integer;
  tmp: TMemEdit;
begin
  i := FMemSel;
  if (i <= 0) or (i > High(FMem)) then
    Exit;
  tmp := FMem[i];
  FMem[i] := FMem[i - 1];
  FMem[i - 1] := tmp;
  FMemSel := i - 1;
  RefreshMemberList(-1);
end;

function TExpertForm.CollectTeam(out t: TTeamCfg; out why: string): Boolean;
var
  err: string;
  i: Integer;
begin
  Result := False;
  why := '';
  t := NewTeam;
  if not FTmNew then
    t.ID := FStore.TeamAt(FTmSel).ID
  else
    t.ID := TrimU(FTmID.Text);
  t.Name := TrimU(FTmName.Text);
  t.PhaseGate := FTmGate.Checked;
  t.Aggregate := FTmAgg.Text;
  if t.ID = '' then
  begin
    why := Tr('ID 不能为空', 'ID is required');
    Exit;
  end;
  if SlugID(t.ID) <> t.ID then
  begin
    why := Tr('ID 只能用 a-z 0-9 与连字符', 'ID: a-z 0-9 and dashes only');
    Exit;
  end;
  if t.Name = '' then
  begin
    why := Tr('名称不能为空', 'Name is required');
    Exit;
  end;
  SetLength(t.Members, Length(FMem));
  for i := 0 to High(FMem) do
  begin
    t.Members[i].Expert := FMem[i].Expert;
    t.Members[i].Phase := FMem[i].Phase;
    t.Members[i].Role := FMem[i].Role;
  end;
  t := FStore.SanitizeTeam(t, err);
  if TrimU(err) <> '' then
    why := err;
  Result := True;
end;

procedure TExpertForm.OnTeamSave(Sender: TObject);
var
  t: TTeamCfg;
  why, err: string;
  idx: Integer;
begin
  if not CollectTeam(t, why) then
  begin
    FTmMsg.Caption := why;
    FTmMsg.Font.Color := clErr;
    Exit;
  end;
  if Length(t.Members) = 0 then
  begin
    FTmMsg.Caption := Tr('团队至少要有一个成员', 'A team needs at least one member');
    FTmMsg.Font.Color := clErr;
    Exit;
  end;
  if FTmNew then
  begin
    idx := FStore.AddTeam(t);
    FTmNew := False;
    FTmSel := idx;
    FTmID.Enabled := False;
  end
  else if not FStore.SetTeam(FTmSel, t) then
  begin
    FTmMsg.Caption := Tr('保存失败', 'Save failed');
    FTmMsg.Font.Color := clErr;
    Exit;
  end;
  if not FStore.Save(err) then
  begin
    FTmMsg.Caption := Tr('保存失败：', 'Save failed: ') + err;
    FTmMsg.Font.Color := clErr;
    Exit;
  end;
  FStore.ExportReadme(err);
  RefreshTeamList;
  LoadMode;
  FTmMsg.Caption := Tr('已保存', 'Saved');
  FTmMsg.Font.Color := clOk;
end;

{ ---------------------------------------------------------------- 试跑页 }

{ 试跑页两个按钮共用的前置检查：选出这次要跑的团队并确认它可用。
  返回空串表示不通过（原因已经显示在 FRunHint 上）。 }
function TExpertForm.RunTeamID: string;
var
  why: string;
  i: Integer;
begin
  Result := '';
  i := FRunTeam.ItemIndex;
  if (i >= 0) and (i < FStore.TeamCount) then
    Result := FStore.TeamIDs[i];
  if Result = '' then
  begin
    if FStore.TeamCount = 0 then
    begin
      FRunHint.Caption := Tr('还没有团队，先去「团队」页建一个',
        'No teams yet — create one on the Teams tab');
      FRunHint.Font.Color := clErr;
      Exit;
    end;
    Result := FStore.TeamIDs[0];
  end;
  if not FStore.TeamUsable(Result, why) then
  begin
    FRunHint.Caption := Tr('这个团队还不能跑：', 'Cannot run: ') + why;
    FRunHint.Font.Color := clErr;
    Result := '';
  end;
end;

procedure TExpertForm.OnRunSimulate(Sender: TObject);
var
  tid: string;
begin
  tid := RunTeamID;
  if tid = '' then
    Exit;
  FRunHint.Font.Color := clMuted;
  FRunHint.Caption := Tr('模拟运行（不联网）', 'Simulated (no network)');
  ShowMonitorDialog(Self, FStore, tid, FRunTask.Text);
end;

{ 真跑：把主引擎的 provider 传下去，成员会真的去调模型。
  没配 Key 时不做无谓等待，直接说清楚。 }
procedure TExpertForm.OnRunReal(Sender: TObject);
var
  tid: string;
begin
  tid := RunTeamID;
  if tid = '' then
    Exit;
  if FRealProv = nil then
  begin
    FRunHint.Caption := Tr('没有可用引擎（先在「设置」里填 API Key）',
      'No engine available — set an API key in Settings');
    FRunHint.Font.Color := clErr;
    Exit;
  end;
  if TrimU(FRunTask.Text) = '' then
  begin
    FRunHint.Caption := Tr('真跑要先写任务：成员只有只读工具，任务里要说清看什么、要什么结论',
      'Write a task first — say what to read and what conclusion you want');
    FRunHint.Font.Color := clErr;
    Exit;
  end;
  FRunHint.Font.Color := clOk;
  FRunHint.Caption := Tr('真跑：成员会真的调用模型', 'Live run: members call the model');
  ShowMonitorDialog(Self, FStore, tid, FRunTask.Text, False, True, False,
    FRealProv, FSkillStore, FBaseRegistry);
end;

{ ---------------------------------------------------------------- 底部 }

procedure TExpertForm.OnOpenDir(Sender: TObject);
var
  err: string;
begin
  if FStore.EnsureLayout(err) then
    OpenDocument(FStore.Dir)
  else
    MessageDlg(err, mtError, [mbOk], 0);
end;

procedure TExpertForm.OnExportReadme(Sender: TObject);
var
  err: string;
begin
  if FStore.ExportReadme(err) then
    MessageDlg(Tr('已生成：', 'Written: ') + PathJoin(FStore.Dir, cxReadmeFile),
      mtInformation, [mbOk], 0)
  else
    MessageDlg(err, mtError, [mbOk], 0);
end;

procedure TExpertForm.OnCloseClick(Sender: TObject);
begin
  ModalResult := mrOk;
end;

procedure TExpertForm.DoAutoMon(Sender: TObject);
var
  g, fl: string;
  tid: string;
  taskSrc: string;
begin
  if Sender is TTimer then
  begin
    TTimer(Sender).Enabled := False;
    TTimer(Sender).Free;
  end;
  tid := FAutoTeam;
  if tid = '' then
    tid := FStore.Mode.TeamDefault;
  if tid = '' then
    Exit;
  { 任务也能从环境变量给：真跑时任务必须自带材料，自动化里塞不进去就废了。
    给的是文件路径就读文件 —— 任务里常带引号、尖括号、换行，
    直接塞进环境变量会被 cmd 拆坏。 }
  if TrimU(GetEnvironmentVariable('WXD_MON_TASK')) <> '' then
  begin
    taskSrc := GetEnvironmentVariable('WXD_MON_TASK');
    if FileExistsU(taskSrc) then
      FRunTask.Lines.Text := ReadFileText(taskSrc)
    else
      FRunTask.Lines.Text := taskSrc;
  end;
  g := GetEnvironmentVariable('WXD_MON_GATE');
  fl := GetEnvironmentVariable('WXD_MON_FAIL');
  { WXD_MON_REAL=1：同一个入口验证「真跑」。自动化里点不了鼠标，
    只能靠这个开关把真跑这条路径走一遍。 }
  if GetEnvironmentVariable('WXD_MON_REAL') = '1' then
    ShowMonitorDialog(Self, FStore, tid, FRunTask.Text, True, g <> '0',
      fl = '1', FRealProv, FSkillStore, FBaseRegistry)
  else
    ShowMonitorDialog(Self, FStore, tid, FRunTask.Text, g <> '0', fl = '1');
end;

{ ---------------------------------------------------------------- 入口 }

function ShowExpertDialog(AOwner: TComponent; store: TExpertStore;
  const skillNames, toolNames: TStrArr; const pageIndex: Integer;
  realProv: TProvider; skills: TSkillStore;
  baseReg: TRegistry): TExpertDlgResult;
var
  f: TExpertForm;
begin
  f := TExpertForm.CreateDlg(store, skillNames, toolNames, pageIndex);
  f.RealProvider := realProv;
  f.SkillStore := skills;
  f.BaseRegistry := baseReg;
  try
    if AOwner is TForm then
      f.Position := poMainFormCenter;
    if f.ShowModal = mrOk then
      Result := f.Res
    else
    begin
      Result.ModeChanged := f.Res.ModeChanged;
      Result.NewChatWithExpert := '';
    end;
  finally
    f.Free;
  end;
end;

end.