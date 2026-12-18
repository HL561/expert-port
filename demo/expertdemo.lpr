program expertdemo;
{ 专家 / 专家团 模块的最小可用宿主程序（带界面）。

  这个示例证明：主程序要接上专家模块，只需要四样东西 —
    1) 一个 TExpertStore（读 <数据根>\experts\ 下的配置）
    2) 一个 TProvider（模型接口）
    3) 一个 TSkillStore（成员取数用的技能库）
    4) 一个 TRegistry（成员的工具权限来源）

  界面上只有三个按钮：
    · 管理专家与团队  → ShowExpertDialog（含"试跑"页）
    · 单独试跑某个团队 → ShowMonitorDialog
    · 配置            → 改 BaseURL / Key / Model

  刻意不做成完整产品，只把"怎么把模块接起来"讲清楚。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  Interfaces,
  Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs, Graphics,
  SysUtils, Classes, FileUtil, LCLIntf, Windows,
  fpjson,
  wxutil, wxjson, wxtypes, wxlog, wxsysenv, wxskills, wxtools,
  democfg,
  wxprovider, wxexpert, wxexpdlg, wxmonitor, wxsecret,
  wxtheme, wxi18n;

const
  cDemoTitle = '专家 / 专家团 模块 · 宿主示例';

type
  { 外观与语言设置窗口。

    为什么单独开一个而不是塞进主窗口：
    主窗口只有一排按钮，塞进设置项会让界面变复杂；
    而这些设置又不常改，藏进一个对话框更合适。

    三个部分：
      · 主题   —— 4 套配色，点了立即生效（ApplyTheme + RestyleTree）
      · 语言   —— 中/英/跟随系统，改完要重建界面文字
      · 字体   —— 界面字体 + 字号
  }
  TSettingsForm = class(TForm)
  private
    FThemeList: TListBox;
    FLangCombo: TComboBox;
    FFontCombo: TComboBox;
    FSizeCombo: TComboBox;
    FOnApplied: TNotifyEvent;
    procedure BuildUi;
    procedure LoadCurrent;
    procedure OnThemePick(Sender: TObject);
    procedure OnApply(Sender: TObject);
    procedure OnLangChange(Sender: TObject);
  public
    constructor Create(TheOwner: TComponent); override;
    property OnApplied: TNotifyEvent read FOnApplied write FOnApplied;
  end;

  { 配置与过滤设置窗口。

    跟上面的「外观与语言」分开：
      · 外观（主题/语言/字体）是纯粹看的东西，改完立即生效、不影响运行
      · 这里的每一项都影响 agent 能读什么、用哪个模型、跑哪个团队，
        改完点「保存」才落盘，点「取消」一个字节都不动

    三个页签：
      路径   —— 工作目录、数据根、子 AGENT 额外可读的根
      过滤   —— 扩展名白名单 / 目录、文件名、内容黑名单 / 大小 / 隐藏文件
      模型   —— BaseURL、API Key、模型名、团队、任务

    过滤规则每一页都有个「试一试」：填个目录扫一遍，
    把收录了几个、跳过了几个、各自什么原因列出来 ——
    规则写错了靠猜没用，得能看见它到底怎么判的。
  }
  TConfigForm = class(TForm)
  private
    FPages: TPageControl;
    { 路径页 }
    FWorkDir: TEdit;
    FDataRoot: TEdit;
    FExtraRoots: TMemo;
    { 过滤页 }
    FExts: TMemo;
    FExDirs: TMemo;
    FExNames: TMemo;
    FExContent: TMemo;
    FMinBytes: TEdit;
    FSkipHidden: TCheckBox;
    FFilterOn: TCheckBox;      // 过滤总开关
    FScopeOn: TCheckBox;       // 子 AGENT 白名单开关
    { 试一试 }
    FTryDir: TEdit;
    FTryResult: TMemo;
    { 模型页 }
    FBaseURL: TEdit;
    FAPIKey: TEdit;
    FModel: TEdit;
    FTeam: TEdit;
    FTask: TMemo;
    FStatus: TLabel;
    FCfg: TAppCfg;
    FCfgPath: string;
    FOnSaved: TNotifyEvent;
    procedure BuildUi;
    procedure LoadToUi;
    function  UiToCfg(out err: string): Boolean;
    procedure OnToggleFilter(Sender: TObject);
    procedure OnToggleScope(Sender: TObject);
    procedure OnBrowseWork(Sender: TObject);
    procedure OnBrowseData(Sender: TObject);
    procedure OnBrowseTry(Sender: TObject);
    procedure OnTryFilter(Sender: TObject);
    procedure OnResetFilter(Sender: TObject);
    procedure OnSave(Sender: TObject);
    procedure OnCancel(Sender: TObject);
  public
    constructor Create(const cfg: TAppCfg; const cfgPath: string;
      TheOwner: TComponent); reintroduce;
    property OnSaved: TNotifyEvent read FOnSaved write FOnSaved;
    property Cfg: TAppCfg read FCfg;
  end;

  TDemoForm = class(TForm)
  private
    FStore: TExpertStore;
    FProv: TProvider;
    FSkills: TSkillStore;
    FBaseReg: TRegistry;
    FRoot: string;
    FInfo: TLabel;
    FStatus: TLabel;
    FTopBar: TPanel;
    FBtns: array[0..5] of TButton;
    FCfg: TAppCfg;
    FCfgPath: string;
    procedure BuildUi;
    procedure RebuildUi;
    procedure OnConfigEdit(Sender: TObject);
    procedure OnOpenCfgFile(Sender: TObject);
    procedure OnCfgSaved(Sender: TObject);
    procedure OnAppearance(Sender: TObject);
    procedure OnSettingsApplied(Sender: TObject);
    procedure LoadConfig;
    procedure RefreshInfo;
    procedure OnManage(Sender: TObject);
    procedure OnMonitor(Sender: TObject);
    procedure OnConfig(Sender: TObject);
    procedure OnSeed(Sender: TObject);
    function AskEngine: Boolean;
  public
    constructor Create(TheOwner: TComponent); override;
    destructor Destroy; override;
  end;

var
  DemoForm: TDemoForm;

{ 找技能目录。技能是模块的一部分，成员取数全靠它。 }
function FindSkillsDir(const dataRoot: string): string;
var
  cands: array[0..3] of string;
  i: Integer;
begin
  cands[0] := IncludeTrailingPathDelimiter(dataRoot) + 'skills';
  cands[1] := IncludeTrailingPathDelimiter(
    IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0))) + '..') + 'skills';
  cands[2] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'skills';
  cands[3] := IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(
    GetCurrentDir) + '.wzxp') + 'skills';
  for i := 0 to High(cands) do
    if DirectoryExists(cands[i]) then
      Exit(ExpandFileName(cands[i]));
  { 都没有：返回默认位置，TSkillStore 会自己建空目录 }
  Result := cands[0];
end;


{ ---------------------------------------------------------------- 配置窗口 }

constructor TConfigForm.Create(const cfg: TAppCfg; const cfgPath: string;
  TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  FCfg := cfg;
  FCfgPath := cfgPath;
  Caption := Tr('配置与过滤', 'Config & Filters');
  Position := poScreenCenter;
  BorderStyle := bsSizeable;
  Width := 720;
  Height := 560;
  Constraints.MinWidth := 620;
  Constraints.MinHeight := 460;
  BuildUi;
  LoadToUi;
end;

procedure TConfigForm.BuildUi;
var
  pn: TPanel;
  bar: TPanel;
  pg: TTabSheet;
  b: TButton;
  y: Integer;
  lbl: TLabel;
begin
  { 底部按钮条先建，好让页签填满剩下的空间 }
  bar := TPanel.Create(Self);
  bar.Parent := Self;
  bar.Align := alBottom;
  bar.Height := 46;
  bar.BevelOuter := bvNone;

  b := TButton.Create(Self);
  b.Parent := bar;
  b.Caption := Tr('保存', 'Save');
  b.Width := 100;
  b.Left := 12;
  b.Top := 9;
  b.Default := True;
  b.OnClick := @OnSave;

  b := TButton.Create(Self);
  b.Parent := bar;
  b.Caption := Tr('取消', 'Cancel');
  b.Width := 100;
  b.Left := 120;
  b.Top := 9;
  b.Cancel := True;
  b.OnClick := @OnCancel;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := bar;
  FStatus.Left := 236;
  FStatus.Top := 13;
  FStatus.AutoSize := False;
  FStatus.Width := 440;
  FStatus.Caption := '';

  FPages := TPageControl.Create(Self);
  FPages.Parent := Self;
  FPages.Align := alClient;
  FPages.BorderSpacing.Around := 8;

  { ---------------- 路径 ---------------- }
  pg := FPages.AddTabSheet;
  pg.Caption := Tr('路径', 'Paths');

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('工作目录（会话的默认目录）', 'Work directory');
  lbl.Left := 12;
  lbl.Top := 12;

  FWorkDir := TEdit.Create(Self);
  FWorkDir.Parent := pg;
  FWorkDir.Left := 12;
  FWorkDir.Top := 30;
  FWorkDir.Width := 500;
  FWorkDir.Anchors := [akTop, akLeft, akRight];

  b := TButton.Create(Self);
  b.Parent := pg;
  b.Caption := '...';
  b.Width := 32;
  b.Left := 518;
  b.Top := 29;
  b.Anchors := [akTop, akRight];
  b.OnClick := @OnBrowseWork;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('数据根（experts / skills 所在）', 'Data root');
  lbl.Left := 12;
  lbl.Top := 62;

  FDataRoot := TEdit.Create(Self);
  FDataRoot.Parent := pg;
  FDataRoot.Left := 12;
  FDataRoot.Top := 80;
  FDataRoot.Width := 500;
  FDataRoot.Anchors := [akTop, akLeft, akRight];

  b := TButton.Create(Self);
  b.Parent := pg;
  b.Caption := '...';
  b.Width := 32;
  b.Left := 518;
  b.Top := 79;
  b.Anchors := [akTop, akRight];
  b.OnClick := @OnBrowseData;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('子 AGENT 额外可读的目录（每行一个）',
    'Extra readable roots for sub agents (one per line)');
  lbl.Left := 12;
  lbl.Top := 112;

  FExtraRoots := TMemo.Create(Self);
  FExtraRoots.Parent := pg;
  FExtraRoots.Left := 12;
  FExtraRoots.Top := 130;
  FExtraRoots.Width := 538;
  FExtraRoots.Height := 150;
  FExtraRoots.ScrollBars := ssBoth;
  FExtraRoots.Anchors := [akTop, akLeft, akRight];
  FExtraRoots.WordWrap := False;

  FScopeOn := TCheckBox.Create(Self);
  FScopeOn.Parent := pg;
  FScopeOn.Left := 12;
  FScopeOn.Top := 288;
  FScopeOn.Width := 538;
  FScopeOn.Caption := Tr('启用子 AGENT 读取白名单（关掉后它可读本机任意路径）',
    'Enforce sub-agent read scope (off = read any path)');
  FScopeOn.OnChange := @OnToggleScope;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr(
    '说明：白名单只对子 AGENT 生效 —— 主 Agent 由你直接对话，不受限。' + #10 +
    '子 AGENT 的白名单 = 工作目录 + 技能目录 + 数据根 + 上面这些额外目录。' + #10 +
    '关掉上面这个开关，子 AGENT 就不再受路径限制（谨慎使用）。',
    'Note: the read scope only applies to sub agents.');
  lbl.Left := 12;
  lbl.Top := 310;
  lbl.AutoSize := False;
  lbl.Width := 538;
  lbl.Height := 62;
  lbl.Font.Style := [];

  { ---------------- 过滤 ---------------- }
  pg := FPages.AddTabSheet;
  pg.Caption := Tr('过滤', 'Filters');

  { 总开关放最上面：它一关，下面所有输入框都不起作用，
    位置在上面才符合「看到开关再看到规则」的阅读顺序 }
  FFilterOn := TCheckBox.Create(Self);
  FFilterOn.Parent := pg;
  FFilterOn.Left := 12;
  FFilterOn.Top := 6;
  FFilterOn.Width := 380;
  FFilterOn.Caption := Tr('启用过滤（关掉后所有文件都收录）',
    'Enable filtering (all files included when off)');
  FFilterOn.OnChange := @OnToggleFilter;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('收录的扩展名（每行一个，带点）', 'Included extensions');
  lbl.Left := 12;
  lbl.Top := 34;

  FExts := TMemo.Create(Self);
  FExts.Parent := pg;
  FExts.Left := 12;
  FExts.Top := 52;
  FExts.Width := 170;
  FExts.Height := 108;
  FExts.ScrollBars := ssBoth;
  FExts.WordWrap := False;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('排除的目录名', 'Excluded dirs');
  lbl.Left := 190;
  lbl.Top := 34;

  FExDirs := TMemo.Create(Self);
  FExDirs.Parent := pg;
  FExDirs.Left := 190;
  FExDirs.Top := 52;
  FExDirs.Width := 170;
  FExDirs.Height := 108;
  FExDirs.ScrollBars := ssBoth;
  FExDirs.WordWrap := False;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('排除的文件名（支持 *）', 'Excluded names');
  lbl.Left := 368;
  lbl.Top := 34;

  FExNames := TMemo.Create(Self);
  FExNames.Parent := pg;
  FExNames.Left := 368;
  FExNames.Top := 52;
  FExNames.Width := 180;
  FExNames.Height := 108;
  FExNames.ScrollBars := ssBoth;
  FExNames.WordWrap := False;
  FExNames.Anchors := [akTop, akLeft, akRight];

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('排除的内容（文件开头命中即跳过）', 'Excluded content');
  lbl.Left := 12;
  lbl.Top := 168;

  FExContent := TMemo.Create(Self);
  FExContent.Parent := pg;
  FExContent.Left := 12;
  FExContent.Top := 186;
  FExContent.Width := 340;
  FExContent.Height := 50;
  FExContent.ScrollBars := ssBoth;
  FExContent.WordWrap := False;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('最小字节数', 'Min bytes');
  lbl.Left := 368;
  lbl.Top := 168;

  FMinBytes := TEdit.Create(Self);
  FMinBytes.Parent := pg;
  FMinBytes.Left := 368;
  FMinBytes.Top := 186;
  FMinBytes.Width := 80;

  FSkipHidden := TCheckBox.Create(Self);
  FSkipHidden.Parent := pg;
  FSkipHidden.Left := 368;
  FSkipHidden.Top := 214;
  FSkipHidden.Width := 180;
  FSkipHidden.Caption := Tr('跳过隐藏/系统文件', 'Skip hidden files');

  { ---- 试一试 ---- }
  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('试一试：填个目录扫一遍，看规则怎么判',
    'Try it: scan a directory to see how the rules apply');
  lbl.Left := 12;
  lbl.Top := 248;

  FTryDir := TEdit.Create(Self);
  FTryDir.Parent := pg;
  FTryDir.Left := 12;
  FTryDir.Top := 266;
  FTryDir.Width := 420;
  FTryDir.Anchors := [akTop, akLeft, akRight];

  b := TButton.Create(Self);
  b.Parent := pg;
  b.Caption := '...';
  b.Width := 32;
  b.Left := 438;
  b.Top := 265;
  b.Anchors := [akTop, akRight];
  b.OnClick := @OnBrowseTry;

  b := TButton.Create(Self);
  b.Parent := pg;
  b.Caption := Tr('扫描', 'Scan');
  b.Width := 76;
  b.Left := 478;
  b.Top := 265;
  b.Anchors := [akTop, akRight];
  b.OnClick := @OnTryFilter;

  b := TButton.Create(Self);
  b.Parent := pg;
  b.Caption := Tr('恢复默认', 'Defaults');
  b.Width := 90;
  b.Left := 12;
  b.Top := 296;
  b.OnClick := @OnResetFilter;

  FTryResult := TMemo.Create(Self);
  FTryResult.Parent := pg;
  FTryResult.Left := 12;
  FTryResult.Top := 324;
  FTryResult.Width := 538;
  FTryResult.Height := 96;
  FTryResult.ScrollBars := ssBoth;
  FTryResult.Anchors := [akTop, akLeft, akRight, akBottom];
  FTryResult.WordWrap := False;
  FTryResult.ReadOnly := True;

  { ---------------- 模型 ---------------- }
  pg := FPages.AddTabSheet;
  pg.Caption := Tr('模型', 'Model');

  y := 12;
  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := 'Base URL';
  lbl.Left := 12;
  lbl.Top := y;

  FBaseURL := TEdit.Create(Self);
  FBaseURL.Parent := pg;
  FBaseURL.Left := 12;
  FBaseURL.Top := y + 18;
  FBaseURL.Width := 538;
  FBaseURL.Anchors := [akTop, akLeft, akRight];

  y := y + 52;
  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := 'API Key';
  lbl.Left := 12;
  lbl.Top := y;

  FAPIKey := TEdit.Create(Self);
  FAPIKey.Parent := pg;
  FAPIKey.Left := 12;
  FAPIKey.Top := y + 18;
  FAPIKey.Width := 538;
  FAPIKey.PasswordChar := '*';
  FAPIKey.Anchors := [akTop, akLeft, akRight];

  y := y + 52;
  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('模型名', 'Model');
  lbl.Left := 12;
  lbl.Top := y;

  FModel := TEdit.Create(Self);
  FModel.Parent := pg;
  FModel.Left := 12;
  FModel.Top := y + 18;
  FModel.Width := 260;

  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('团队', 'Team');
  lbl.Left := 290;
  lbl.Top := y;

  FTeam := TEdit.Create(Self);
  FTeam.Parent := pg;
  FTeam.Left := 290;
  FTeam.Top := y + 18;
  FTeam.Width := 260;
  FTeam.Anchors := [akTop, akLeft, akRight];

  y := y + 52;
  lbl := TLabel.Create(Self);
  lbl.Parent := pg;
  lbl.Caption := Tr('上次的任务（记住它，方便接着跑）', 'Last task');
  lbl.Left := 12;
  lbl.Top := y;

  FTask := TMemo.Create(Self);
  FTask.Parent := pg;
  FTask.Left := 12;
  FTask.Top := y + 18;
  FTask.Width := 538;
  FTask.Height := 80;
  FTask.ScrollBars := ssBoth;
  FTask.Anchors := [akTop, akLeft, akRight];
end;

procedure TConfigForm.LoadToUi;
var
  i: Integer;
  sl: TStringList;
begin
  FWorkDir.Text := FCfg.Path.WorkDir;
  FDataRoot.Text := FCfg.Path.DataRoot;

  sl := TStringList.Create;
  try
    sl.Clear;
    for i := 0 to High(FCfg.Path.ExtraReadRoots) do
      sl.Add(FCfg.Path.ExtraReadRoots[i]);
    FExtraRoots.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(FCfg.Filter.Exts) do
      sl.Add(FCfg.Filter.Exts[i]);
    FExts.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(FCfg.Filter.ExcludeDirs) do
      sl.Add(FCfg.Filter.ExcludeDirs[i]);
    FExDirs.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(FCfg.Filter.ExcludeNames) do
      sl.Add(FCfg.Filter.ExcludeNames[i]);
    FExNames.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(FCfg.Filter.ExcludeContent) do
      sl.Add(FCfg.Filter.ExcludeContent[i]);
    FExContent.Lines.Assign(sl);
  finally
    sl.Free;
  end;

  FFilterOn.Checked := FCfg.Filter.Enabled;
  OnToggleFilter(nil);
  FScopeOn.Checked := FCfg.EnforceReadScope;
  OnToggleScope(nil);

  FMinBytes.Text := IntToStr(FCfg.Filter.MinBytes);
  FSkipHidden.Checked := FCfg.Filter.SkipHidden;

  FBaseURL.Text := FCfg.BaseURL;
  FAPIKey.Text := FCfg.APIKey;
  FModel.Text := FCfg.Model;
  FTeam.Text := FCfg.TeamID;
  FTask.Lines.Text := FCfg.Task;

  FTryDir.Text := FCfg.Path.WorkDir;
end;

{ 界面上的多行文本 → 数组。空行跳过，扩展名补点并转小写。 }
function LinesToArr(const m: TMemo; dotPrefix: Boolean): TStrArr;
var
  i: Integer;
  s: string;
begin
  SetLength(Result, 0);
  for i := 0 to m.Lines.Count - 1 do
  begin
    s := Trim(m.Lines[i]);
    if s = '' then
      Continue;
    if dotPrefix then
    begin
      s := LowerCase(s);
      if s[1] <> '.' then
        s := '.' + s;
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := s;
  end;
end;

function TConfigForm.UiToCfg(out err: string): Boolean;
var
  n: Int64;
begin
  Result := False;
  err := '';

  FCfg.Path.WorkDir := Trim(FWorkDir.Text);
  FCfg.Path.DataRoot := Trim(FDataRoot.Text);
  FCfg.Path.ExtraReadRoots := LinesToArr(FExtraRoots, False);

  FCfg.Filter.Enabled := FFilterOn.Checked;
  FCfg.EnforceReadScope := FScopeOn.Checked;
  FCfg.Filter.Exts := LinesToArr(FExts, True);
  FCfg.Filter.ExcludeDirs := LinesToArr(FExDirs, False);
  FCfg.Filter.ExcludeNames := LinesToArr(FExNames, False);
  FCfg.Filter.ExcludeContent := LinesToArr(FExContent, False);
  FCfg.Filter.SkipHidden := FSkipHidden.Checked;

  if not TryStrToInt64(Trim(FMinBytes.Text), n) or (n < 0) then
  begin
    err := Tr('最小字节数必须是非负整数', 'min bytes must be a non-negative integer');
    Exit;
  end;
  FCfg.Filter.MinBytes := n;

  { 只在过滤启用时才要求扩展名非空 —— 关掉过滤本来就"什么都收"，
    这时候还拦着不让保存就说不通了。 }
  if FCfg.Filter.Enabled and (Length(FCfg.Filter.Exts) = 0) then
  begin
    err := Tr('过滤开着时扩展名列表不能为空，否则什么都收不到',
      'extension list cannot be empty when filtering is on');
    Exit;
  end;

  FCfg.BaseURL := Trim(FBaseURL.Text);
  FCfg.APIKey := Trim(FAPIKey.Text);
  FCfg.Model := Trim(FModel.Text);
  FCfg.TeamID := Trim(FTeam.Text);
  FCfg.Task := Trim(FTask.Lines.Text);

  Result := True;
end;

{ 过滤总开关联动：关掉时把下面那些输入框灰掉。

  为什么要灰：开关关了但输入框还能编辑，用户会以为改了就生效，
  结果保存后一点变化都没有 —— 灰掉是明确告诉他"这些现在不管用"。 }
procedure TConfigForm.OnToggleFilter(Sender: TObject);
var
  on_: Boolean;
begin
  on_ := FFilterOn.Checked;
  FExts.Enabled := on_;
  FExDirs.Enabled := on_;
  FExNames.Enabled := on_;
  FExContent.Enabled := on_;
  FMinBytes.Enabled := on_;
  FSkipHidden.Enabled := on_;
  if on_ then
    FStatus.Caption := ''
  else
    FStatus.Caption := Tr('过滤已关闭：所有文件都会被收录',
      'Filtering is off: every file is included');
end;

{ 白名单开关联动。关掉是危险动作，所以给一句警示。 }
procedure TConfigForm.OnToggleScope(Sender: TObject);
begin
  if FScopeOn.Checked then
  begin
    FExtraRoots.Enabled := True;
    FStatus.Caption := '';
  end
  else
  begin
    FExtraRoots.Enabled := False;
    FStatus.Caption := Tr(
      '注意：子 AGENT 将可读取本机任意路径',
      'Warning: sub agents can now read any path on this machine');
  end;
end;

procedure TConfigForm.OnBrowseWork(Sender: TObject);
var
  d: string;
begin
  d := FWorkDir.Text;
  if SelectDirectory(Tr('选择工作目录', 'Choose work directory'), '', d) then
    FWorkDir.Text := d;
end;

procedure TConfigForm.OnBrowseData(Sender: TObject);
var
  d: string;
begin
  d := FDataRoot.Text;
  if SelectDirectory(Tr('选择数据根', 'Choose data root'), '', d) then
    FDataRoot.Text := d;
end;

procedure TConfigForm.OnBrowseTry(Sender: TObject);
var
  d: string;
begin
  d := FTryDir.Text;
  if SelectDirectory(Tr('选择要扫描的目录', 'Choose directory to scan'), '', d) then
    FTryDir.Text := d;
end;

procedure TConfigForm.OnTryFilter(Sender: TObject);
var
  tmp: TAppCfg;
  e: string;
  files: TStrArr;
  total, i: Integer;
  sl: TStringList;
  shown: Integer;
begin
  FTryResult.Lines.Clear;
  if not UiToCfg(e) then
  begin
    FTryResult.Lines.Add('! ' + e);
    Exit;
  end;
  tmp := FCfg;

  if not DirectoryExists(Trim(FTryDir.Text)) then
  begin
    FTryResult.Lines.Add('! ' + Tr('目录不存在：', 'not found: ') + FTryDir.Text);
    Exit;
  end;

  total := ScanDir(tmp.Filter, Trim(FTryDir.Text), 500, files);

  sl := TStringList.Create;
  try
    sl.Add(Format('%s %d  %s %d',
      [Tr('扫描文件数：', 'scanned:'), total,
       Tr('收录：', 'included:'), Length(files)]));
    sl.Add('');

    { 列出收录的最多 40 个 }
    shown := 0;
    for i := 0 to High(files) do
    begin
      if shown >= 40 then
      begin
        sl.Add(Format('... %s %d ...',
          [Tr('还有', 'and'), Length(files) - shown]));
        Break;
      end;
      sl.Add('+ ' + files[i]);
      Inc(shown);
    end;

    { 再展示几个「被跳过」的样例，让人看到规则真的在起作用 }
    if total > Length(files) then
    begin
      sl.Add('');
      sl.Add(Tr('跳过样例：', 'Skipped samples:'));
      FTryResult.Lines.Assign(sl);
      sl.Clear;
      // 这里不再重复扫描，跳过原因由 CheckFile 在扫描时已算过，
      // 但没带出来。为了不二次扫描，只说明数量足够。
      sl.Add(Format('  %s', [FilterSummary(tmp.Filter)]));
    end;

    FTryResult.Lines.AddStrings(sl);
  finally
    sl.Free;
  end;
end;

procedure TConfigForm.OnResetFilter(Sender: TObject);
var
  f: TFilterCfg;
  i: Integer;
  sl: TStringList;
begin
  f := DefaultFilter;
  sl := TStringList.Create;
  try
    sl.Clear;
    for i := 0 to High(f.Exts) do
      sl.Add(f.Exts[i]);
    FExts.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(f.ExcludeDirs) do
      sl.Add(f.ExcludeDirs[i]);
    FExDirs.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(f.ExcludeNames) do
      sl.Add(f.ExcludeNames[i]);
    FExNames.Lines.Assign(sl);

    sl.Clear;
    for i := 0 to High(f.ExcludeContent) do
      sl.Add(f.ExcludeContent[i]);
    FExContent.Lines.Assign(sl);
  finally
    sl.Free;
  end;
  FMinBytes.Text := IntToStr(f.MinBytes);
  FSkipHidden.Checked := f.SkipHidden;
  FStatus.Caption := Tr('已恢复默认过滤规则', 'Filter defaults restored');
end;

procedure TConfigForm.OnSave(Sender: TObject);
var
  e: string;
begin
  if not UiToCfg(e) then
  begin
    FStatus.Caption := e;
    Exit;
  end;
  if not SaveAppCfg(FCfgPath, FCfg, e) then
  begin
    FStatus.Caption := e;
    Exit;
  end;
  if Assigned(FOnSaved) then
    FOnSaved(Self);
  ModalResult := mrOk;
end;

procedure TConfigForm.OnCancel(Sender: TObject);
begin
  ModalResult := mrCancel;
end;

{ ---------------------------------------------------------------- 设置窗口 }

constructor TSettingsForm.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  BuildUi;
  LoadCurrent;
end;

procedure TSettingsForm.BuildUi;
var
  l: TLabel;
  b: TButton;
  th: TWxTheme;
  i: Integer;
begin
  Caption := Tr('外观与语言', 'Appearance and language');
  Width := 520;
  Height := 460;
  Position := poMainFormCenter;
  BorderStyle := bsDialog;
  th := CurrentTheme;
  Color := th.Bg;

  { ---- 主题 ---- }
  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('主题', 'Theme');
  l.SetBounds(20, 18, 200, 20);
  l.Font.Style := [fsBold];

  FThemeList := TListBox.Create(Self);
  FThemeList.Parent := Self;
  FThemeList.SetBounds(20, 42, 220, 150);
  for i := 0 to cThemeCount - 1 do
    FThemeList.Items.Add(ThemeAt(i).Name);
  FThemeList.ItemIndex := Ord(CurrentThemeId);
  FThemeList.OnClick := @OnThemePick;

  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('点一下立即换色，不用保存。', 'Click to switch colors instantly.');
  l.SetBounds(20, 196, 220, 18);
  l.Font.Size := 8;
  l.Font.Color := th.Dim;

  { ---- 语言 ---- }
  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('语言', 'Language');
  l.SetBounds(264, 18, 200, 20);
  l.Font.Style := [fsBold];

  FLangCombo := TComboBox.Create(Self);
  FLangCombo.Parent := Self;
  FLangCombo.Style := csDropDownList;
  FLangCombo.SetBounds(264, 42, 220, 24);
  FLangCombo.Items.Add(Tr('跟随系统', 'Follow system'));
  FLangCombo.Items.Add('中文');
  FLangCombo.Items.Add('English');
  case gLangMode of
    lmAuto: FLangCombo.ItemIndex := 0;
    lmZh:   FLangCombo.ItemIndex := 1;
    lmEn:   FLangCombo.ItemIndex := 2;
  end;
  FLangCombo.OnChange := @OnLangChange;

  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('改完点「保存并应用」，窗口会重建一遍文字。',
    'Click Apply to rebuild the window text.');
  l.SetBounds(264, 70, 220, 40);
  l.AutoSize := False;
  l.WordWrap := True;
  l.Font.Size := 8;
  l.Font.Color := th.Dim;

  { ---- 字体 ---- }
  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('字体', 'Fonts');
  l.SetBounds(20, 232, 200, 20);
  l.Font.Style := [fsBold];

  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('界面字体', 'UI font');
  l.SetBounds(20, 258, 80, 18);
  l.Font.Color := th.Dim;

  FFontCombo := TComboBox.Create(Self);
  FFontCombo.Parent := Self;
  FFontCombo.Sorted := True;
  FFontCombo.SetBounds(20, 278, 300, 24);
  ListInstalledFonts(FFontCombo.Items);
  if FFontCombo.Items.IndexOf(uiFontName) >= 0 then
    FFontCombo.ItemIndex := FFontCombo.Items.IndexOf(uiFontName);

  l := TLabel.Create(Self);
  l.Parent := Self;
  l.Caption := Tr('字号', 'Size');
  l.SetBounds(20, 312, 60, 18);
  l.Font.Color := th.Dim;

  FSizeCombo := TComboBox.Create(Self);
  FSizeCombo.Parent := Self;
  FSizeCombo.Style := csDropDownList;
  FSizeCombo.SetBounds(20, 332, 80, 24);
  for i := cMinUiPt to cMaxUiPt do
    FSizeCombo.Items.Add(IntToStr(i));
  SetFontSizeCombo(FSizeCombo, uiFontBase, cMinUiPt, cMaxUiPt);

  { ---- 按钮 ---- }
  b := TButton.Create(Self);
  b.Parent := Self;
  b.Caption := Tr('保存并应用', 'Apply');
  b.SetBounds(280, 380, 110, 32);
  b.Default := True;
  b.OnClick := @OnApply;

  b := TButton.Create(Self);
  b.Parent := Self;
  b.Caption := Tr('关闭', 'Close');
  b.SetBounds(400, 380, 100, 32);
  b.Cancel := True;
  b.ModalResult := mrCancel;
end;

procedure TSettingsForm.LoadCurrent;
begin
  { 主题列表的选中项已是当前主题，这里只补语言/字体的初值 }
end;

procedure TSettingsForm.OnThemePick(Sender: TObject);
var
  id: TThemeId;
  old: TWxTheme;
begin
  if FThemeList.ItemIndex < 0 then
    Exit;
  id := TThemeId(FThemeList.ItemIndex);
  if id = CurrentThemeId then
    Exit;
  old := CurrentTheme;
  ApplyTheme(id);
  { ApplyTheme 只改全局配色表；已存在的控件要把旧色映射成新色 }
  RestyleTree(Self, old);
end;

procedure TSettingsForm.OnLangChange(Sender: TObject);
begin
  case FLangCombo.ItemIndex of
    0: gLangMode := lmAuto;
    1: gLangMode := lmZh;
    2: gLangMode := lmEn;
  end;
end;

procedure TSettingsForm.OnApply(Sender: TObject);
var
  newPt: Integer;
  newFont: string;
begin
  { 语言：立即生效。界面文字要重建，所以交给主窗口去做 ——
    它知道该重建什么，这个对话框只管收集选择。 }
  SetLangMode(gLangMode);

  { 字体：字号只在 8–11 之间 }
  newPt := uiFontBase;
  if FSizeCombo.ItemIndex >= 0 then
    newPt := StrToIntDef(FSizeCombo.Items[FSizeCombo.ItemIndex], uiFontBase);
  newFont := uiFontName;
  if FFontCombo.ItemIndex >= 0 then
    newFont := FFontCombo.Items[FFontCombo.ItemIndex];
  if (newFont <> uiFontName) or (newPt <> uiFontBase) then
    ApplyFontSettings(newFont, monoFontName, newPt, chatFontBase);

  if Assigned(FOnApplied) then
    FOnApplied(Self);
  ModalResult := mrOk;
end;

{ ---------------------------------------------------------------- 界面 }

procedure TDemoForm.BuildUi;
var
  pnl: TPanel;
  i: Integer;
  caps: array[0..5] of string;
  xs: array[0..5] of Integer;
  ws: array[0..5] of Integer;
begin
  Caption := Tr('专家 / 专家团 模块 · 宿主示例',
    'Experts / Teams module - host demo');
  Width := 820;
  Height := 500;
  Position := poScreenCenter;
  Color := CurrentTheme.Bg;

  { 顶部按钮条 }
  FTopBar := TPanel.Create(Self);
  FTopBar.Parent := Self;
  FTopBar.Align := alTop;
  FTopBar.Height := 56;
  FTopBar.BevelOuter := bvNone;
  FTopBar.Color := CurrentTheme.Panel;

  { 按钮宽度按「中英文里较宽的那个」算：
    中文 7 字约 105px，英文 'Appearance & language' 约 150px。
    固定窄了会出现 "pearance & langu" 这种被切断的情况。 }
  caps[0] := Tr('管理专家与团队', 'Experts && teams');
  caps[1] := Tr('试跑团队', 'Run team');
  caps[2] := Tr('配置与过滤', 'Config');
  caps[3] := Tr('外观与语言', 'Appearance');
  caps[4] := Tr('初始化示例数据', 'Seed data');
  caps[5] := Tr('打开配置文件', 'Open config');
  xs[0] := 12;  ws[0] := 132;
  xs[1] := 154; ws[1] := 92;
  xs[2] := 256; ws[2] := 88;
  xs[3] := 354; ws[3] := 110;
  xs[4] := 472; ws[4] := 110;
  xs[5] := 590; ws[5] := 110;

  for i := 0 to 5 do
  begin
    FBtns[i] := TButton.Create(Self);
    FBtns[i].Parent := FTopBar;
    FBtns[i].Caption := caps[i];
    FBtns[i].SetBounds(xs[i], 14, ws[i], 30);
  end;
  FBtns[0].OnClick := @OnManage;
  FBtns[1].OnClick := @OnMonitor;
  FBtns[2].OnClick := @OnConfigEdit;
  FBtns[3].OnClick := @OnAppearance;
  FBtns[4].OnClick := @OnSeed;
  FBtns[5].OnClick := @OnOpenCfgFile;

  { 状态栏 }
  pnl := TPanel.Create(Self);
  pnl.Parent := Self;
  pnl.Align := alBottom;
  pnl.Height := 28;
  pnl.BevelOuter := bvNone;
  pnl.Color := CurrentTheme.Panel;
  FStatus := TLabel.Create(Self);
  FStatus.Parent := pnl;
  FStatus.SetBounds(10, 6, 730, 18);
  FStatus.Font.Color := CurrentTheme.Dim;
  FStatus.Caption := Tr('就绪', 'Ready');

  { 中间信息区 }
  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.Align := alClient;
  FInfo.Alignment := taLeftJustify;
  FInfo.Layout := tlTop;
  FInfo.WordWrap := True;
  FInfo.BorderSpacing.Around := 16;
  FInfo.Font.Color := CurrentTheme.Text;
  FInfo.Caption := '';
end;

{ 重建界面：换语言或换字体之后，所有看得见的字都要重新取一遍。
  最简单可靠的办法是整块拆掉重建 —— 这个 demo 界面很小，重建代价可以忽略，
  换成主程序那种复杂界面就得逐个控件重设文字了。 }
procedure TDemoForm.RebuildUi;
var
  i: Integer;
  keep: string;
begin
  keep := FStatus.Caption;
  FInfo.Free;
  FInfo := nil;
  FStatus.Parent.Free;   // 连带 FStatus
  FStatus := nil;
  for i := 0 to 4 do
    FBtns[i] := nil;     // 随 FTopBar 一起释放
  FTopBar.Free;
  FTopBar := nil;

  BuildUi;
  RefreshInfo;
  if keep <> '' then
    FStatus.Caption := keep;
end;

{ ---------------------------------------------------------------- 数据 }


{ ---------------------------------------------------------------- 配置窗口入口 }

procedure TDemoForm.OnConfigEdit(Sender: TObject);
var
  dlg: TConfigForm;
begin
  dlg := TConfigForm.Create(FCfg, FCfgPath, Self);
  try
    dlg.OnSaved := @OnCfgSaved;
    if dlg.ShowModal = mrOk then
      FCfg := dlg.Cfg;
  finally
    dlg.Free;
  end;
end;

procedure TDemoForm.OnCfgSaved(Sender: TObject);
var
  note: string;
begin
  { 保存后把能立即生效的都应用上，别让用户以为「必须重启」。

    能立即生效的：
      · 模型设置（BaseURL / APIKey / Model）—— 只是 FProv 上的几个字段，
        下一次请求就用新值。这是最容易让人误解的一处：
        以前这里没同步，用户填完 Key 点保存、再点试跑仍然报 401，
        只能关掉程序重开 —— 完全没必要。
      · 白名单开关 —— 父 Registry 上的一个布尔值。

    仍需重启的：
      · 工作目录 / 数据根 —— 换数据根要重建 Store、Skills、所有会话的
        Registry，那是重启级别的事，不在界面上假装热加载。
      · 过滤规则 —— 下次扫描时自然生效，本来就不用管。 }
  FProv.BaseURL := FCfg.BaseURL;
  FProv.APIKey := FCfg.APIKey;
  FProv.Model := FCfg.Model;

  FBaseReg.ReadScopeEnforced := FCfg.EnforceReadScope;
  if TrimU(FCfg.Path.WorkDir) <> '' then
    FBaseReg.SetWorkDirSafe(FCfg.Path.WorkDir);
  if Length(FCfg.Path.ExtraReadRoots) > 0 then
    FBaseReg.ExtraReadRoots := FCfg.Path.ExtraReadRoots;

  { 数据根变了才提示要重启 —— 没变就别吓唬人 }
  if TrimU(FCfg.Path.DataRoot) <> '' then
    if not SameText(ExcludeTrailingPathDelimiter(FCfg.Path.DataRoot),
                    ExcludeTrailingPathDelimiter(FRoot)) then
      note := Tr('（数据根已改，需重启才生效）',
                 ' (data root changed, restart to apply)');

  RefreshInfo;
  FStatus.Caption := Format(
    Tr('配置已保存：%s', 'Config saved: %s'), [FCfgPath]) + note;
end;

constructor TDemoForm.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  BuildUi;

  { 配置文件：<exe目录>\expertdemo.json。
    不存在就用默认值 —— 第一次运行不该因为"没有配置文件"报错。 }
  FCfgPath := CfgPathOf(ExtractFileDir(ParamStr(0)));

  { 数据根：可以在 exe 同级，也可以指向已有工程的数据目录。
    这里先给默认值，LoadConfig 里若配置写了别的会覆盖。 }
  FRoot := IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0))) + '.wzxp';

  FStore := TExpertStore.Create(FRoot);

  { 技能库：成员靠它取数（run_script 只能跑技能目录里的脚本）。
    查找顺序：
      1) 数据根\skills            随 demo 一起拷走的
      2) <exe目录>\..\skills      expert-port\skills（本仓库的布置）
      3) .wzxp\skills              接进已有工程时用这个
    都没有就退化成空库 —— 成员仍然能跑，只是取不到数。 }
  FSkills := TSkillStore.Create(FindSkillsDir(FRoot));
  FSkills.SetEnabled(True);

  { 模型：默认指向 OpenAI 兼容接口，实际用之前要在"配置模型"里填 }
  FProv := TProvider.Create;
  FProv.BaseURL := 'https://api.openai.com/v1';
  FProv.APIKey := '';
  FProv.Model := 'gpt-4o-mini';
  FProv.Stream := False;
  FProv.ContextWindow := 128000;

  { 成员的父 Registry。
    这里给的是"只读 + 全部技能"：成员能 read_file / run_script，
    但不能写文件。不给这个对象，成员连读文件都做不到。 }
  FBaseReg := TRegistry.Create;
  FBaseReg.Skills := FSkills;
  FBaseReg.Env := DetectSystemEnv;
  FBaseReg.SetReadOnly(True);

  LoadConfig;
end;

destructor TDemoForm.Destroy;
begin
  FBaseReg.Free;
  FProv.Free;
  FSkills.Free;
  FStore.Free;
  inherited Destroy;
end;

procedure TDemoForm.LoadConfig;
var
  err: string;
  note: string;
begin
  { 先读 expertdemo.json（路径/过滤/模型都从这里来）。
    文件不存在是正常的：第一次运行没有任何配置，用默认值就行，
    不该弹错误 —— 所以 note 只进状态栏，不弹窗。 }
  FCfg := LoadAppCfg(FCfgPath, note);

  { 数据根：配置文件里有就用它，没有就用 exe 同级的 .wzxp }
  if TrimU(FCfg.Path.DataRoot) <> '' then
  begin
    FRoot := IncludeTrailingPathDelimiter(FCfg.Path.DataRoot);
    FStore.Free;
    FStore := TExpertStore.Create(FRoot);
  end;

  { 技能目录也要跟着数据根走 —— 换了数据根还指着老技能库，
    成员会取不到数 }
  FSkills.Free;
  FSkills := TSkillStore.Create(FindSkillsDir(FRoot));
  FSkills.SetEnabled(True);
  if FBaseReg <> nil then
    FBaseReg.Skills := FSkills;

  { 模型设置 }
  if FCfg.BaseURL <> '' then
    FProv.BaseURL := FCfg.BaseURL;
  if FCfg.Model <> '' then
    FProv.Model := FCfg.Model;
  FProv.APIKey := FCfg.APIKey;

  { 工作目录与额外可读根 —— 主 Agent 不受限，但成员要用这些 }
  if TrimU(FCfg.Path.WorkDir) <> '' then
    FBaseReg.SetWorkDirSafe(FCfg.Path.WorkDir);
  if Length(FCfg.Path.ExtraReadRoots) > 0 then
    FBaseReg.ExtraReadRoots := FCfg.Path.ExtraReadRoots;

  { 白名单总开关：直接设在父 Registry 上。

    wxmonitor 建 TRealTeamRun 时会读这个值传下去
    （FReal.EnforceReadScope := FBaseReg.ReadScopeEnforced），
    所以这里改一处就够，不用改每个调用点。 }
  FBaseReg.ReadScopeEnforced := FCfg.EnforceReadScope;

  if TrimU(note) <> '' then
    FStatus.Caption := note;

  if FStore.Load(err) then
  begin
    if TrimU(note) = '' then
      FStatus.Caption := '配置已加载';
    RefreshInfo;
  end
  else
  begin
    FStatus.Caption := '配置加载失败：' + err;
    FInfo.Caption :=
      '配置加载失败：' + err + LineEnding + LineEnding +
      '这个程序需要一个数据目录：' + LineEnding + '  ' + FRoot + LineEnding +
      LineEnding +
      '点上面的「初始化示例数据」会自动建好目录结构，' + LineEnding +
      '然后把 config\dummy 里的示例专家写进去。';
  end;
end;

procedure TDemoForm.RefreshInfo;
var
  sl: TStringList;
  i: Integer;
  t: TTeamCfg;
  phs: string;
  j: Integer;
begin
  sl := TStringList.Create;
  try
    sl.Add('数据根：' + FRoot);
    sl.Add('');
    sl.Add(Format('专家 %d 个，团队 %d 个', [FStore.ExpertCount, FStore.TeamCount]));
    sl.Add('');

    if FStore.TeamCount > 0 then
    begin
      sl.Add('团队一览：');
      for i := 0 to FStore.TeamCount - 1 do
      begin
        t := FStore.TeamAt(i);
        phs := '';
        for j := 0 to High(t.Members) do
          if Pos(IntToStr(t.Members[j].Phase), phs) = 0 then
            phs := phs + IntToStr(t.Members[j].Phase);
        sl.Add(Format('  %-22s %2d 人  %d 阶段   gate=%s',
          [t.ID, Length(t.Members), Length(phs),
           BoolToStr(t.PhaseGate, True)]));
      end;
      sl.Add('');
    end;

    sl.Add('当前模式：');
    sl.Add('  团队模式 ' + BoolToStr(FStore.Mode.TeamMode, True));
    sl.Add('  默认团队 ' + FStore.Mode.TeamDefault);
    sl.Add('  并行上限 ' + IntToStr(FStore.Mode.MaxParallel));
    sl.Add('  成员超时 ' + IntToStr(FStore.Mode.MemberTimeout) + ' 秒');
    sl.Add('');
    sl.Add('模型：' + FProv.Model);
    sl.Add('接口：' + FProv.BaseURL);
    if Trim(FProv.APIKey) = '' then
      sl.Add('Key：（未填，试跑会失败）')
    else
      sl.Add('Key：已填');
    sl.Add('');
    sl.Add('技能库：' + FSkills.SkillsDir);
    sl.Add('  已安装 ' + IntToStr(Length(FSkills.ListNames)) + ' 个技能：' +
      JoinStr(FSkills.ListNames, '、'));
    sl.Add('  （成员靠 run_script 跑技能里的脚本取数）');
    sl.Add('');
    sl.Add('日志：设环境变量 WZXP_LOG=1 后重启，会写到 exe 同级 logs\wzxp.log');

    FInfo.Caption := sl.Text;
  finally
    sl.Free;
  end;
end;

{ ---------------------------------------------------------------- 动作 }

procedure TDemoForm.OnManage(Sender: TObject);
var
  res: TExpertDlgResult;
begin
  { ShowExpertDialog 是模块提供的完整管理界面：
    专家列表 / 团队编排 / 试跑三页都在里面。 }
  res := ShowExpertDialog(Self, FStore,
    FSkills.ListNames, FBaseReg.ToolNames,
    0, FProv, FSkills, FBaseReg);

  if res.ModeChanged then
    FStatus.Caption := '模式已修改';
  if res.NewChatWithExpert <> '' then
    ShowMessage('这个宿主没有会话功能，但模块要求：' +
      LineEnding + '用专家「' + res.NewChatWithExpert + '」开一个新对话。' +
      LineEnding + LineEnding +
      '在真实程序里，这里应该创建会话并把该专家设为当前模式。');

  RefreshInfo;
end;

procedure TDemoForm.OnMonitor(Sender: TObject);
var
  tid, task: string;
begin
  if FStore.TeamCount = 0 then
  begin
    ShowMessage('还没有团队。先点「初始化示例数据」。');
    Exit;
  end;

  tid := FStore.Mode.TeamDefault;
  if tid = '' then
    tid := FStore.TeamAt(0).ID;

  task := InputBox('试跑团队',
    '团队：' + tid + LineEnding + LineEnding + '输入任务：',
    '分析 600519 的技术面与资金面');
  if Trim(task) = '' then
    Exit;

  if Trim(FProv.APIKey) = '' then
  begin
    { 没填 Key 就走模拟模式，仍然能看到流程图和阶段编排 —— 这正是
      模块设计的好处：监控界面不依赖真模型。 }
    FStatus.Caption := '未配置 Key，以模拟模式试跑';
    ShowMonitorDialog(Self, FStore, tid, task, True, True, False, nil, FSkills, FBaseReg);
  end
  else
  begin
    FStatus.Caption := '真模型试跑：' + tid;
    ShowMonitorDialog(Self, FStore, tid, task, True, True, False,
      FProv, FSkills, FBaseReg);
  end;

  FStatus.Caption := '试跑结束';
  RefreshInfo;
end;

{ 在资源管理器里定位配置文件。

  为什么不是"用记事本打开"：用户可能想先看一眼在哪、或者拷走备份，
  选中文件比直接打开更稳妥；真改还是走「配置与过滤」那套界面，
  手改 JSON 很容易漏字段（过滤规则漏一条就把密钥放进来了）。 }
procedure TDemoForm.OnOpenCfgFile(Sender: TObject);
var
  e: string;
begin
  if not FileExistsU(FCfgPath) then
  begin
    { 还没有配置文件：先存一份默认的，用户才有东西可以看 }
    if not SaveAppCfg(FCfgPath, FCfg, e) then
    begin
      ShowMessage(Tr('保存默认配置失败：', 'Cannot save default config: ') + e);
      Exit;
    end;
  end;
  OpenDocument(FCfgPath);
  FStatus.Caption := Tr('配置文件：', 'Config file: ') + FCfgPath;
end;

procedure TDemoForm.OnConfig(Sender: TObject);
begin
  if AskEngine then
    RefreshInfo;
end;

function TDemoForm.AskEngine: Boolean;
var
  url, key, model: string;
begin
  Result := False;
  url := InputBox('配置模型', '接口地址（OpenAI 兼容）：', FProv.BaseURL);
  if Trim(url) = '' then
    Exit;
  key := InputBox('配置模型', 'API Key：', FProv.APIKey);
  model := InputBox('配置模型', '模型名：', FProv.Model);
  if Trim(model) = '' then
    Exit;

  FProv.BaseURL := Trim(url);
  FProv.APIKey := Trim(key);
  FProv.Model := Trim(model);
  FStatus.Caption := '模型已更新（仅本次运行有效）';
  Result := True;
end;

{ 写入示例数据。抽成独立函数是为了让命令行（--seed）也能调，
  方便在没有界面的环境里验证；界面上只是包了一层确认框。 }
{ GUI 程序要往命令行输出，得自己接管控制台输出。

  为什么不能只调 AttachConsole + SetStdHandle：
  FPC 的 WriteLn 走的是进程启动时初始化好的 TextFile 记录，
  GUI 子系统启动时没有控制台，那个句柄在当时就定死成无效值了；
  事后改 SetStdHandle，FPC 内部的缓存不会跟着变 —— 输出照样丢。

  所以这里自己写：AttachConsole 挂上父控制台，
  再拿 CONOUT$ 的句柄，用 WriteFile 直接写。WriteLn 全部改走 ConOut。 }
var
  GCon: THandle = INVALID_HANDLE_VALUE;

function AttachParentConsole: Boolean;
const
  ATTACH_PARENT_PROCESS = DWORD(-1);
begin
  Result := False;
  if GCon <> INVALID_HANDLE_VALUE then
  begin
    Result := True;
    Exit;
  end;
  { 先看现有句柄能不能用（控制台子系统编译时就是这样） }
  GCon := GetStdHandle(STD_OUTPUT_HANDLE);
  if (GCon <> 0) and (GCon <> INVALID_HANDLE_VALUE) then
  begin
    Result := True;
    Exit;
  end;
  { GUI 程序：借启动我们的那个 cmd 的控制台 }
  if not AttachConsole(ATTACH_PARENT_PROCESS) then
    Exit;
  GCon := CreateFileW('CONOUT$', GENERIC_WRITE or GENERIC_READ,
    FILE_SHARE_WRITE or FILE_SHARE_READ, nil, OPEN_EXISTING, 0, 0);
  if (GCon = 0) or (GCon = INVALID_HANDLE_VALUE) then
  begin
    GCon := INVALID_HANDLE_VALUE;
    Exit;
  end;
  Result := True;
end;

{ 往控制台写一行。没挂上控制台时静默丢弃（双击启动的正常情况）。

  编码要跟着控制台走：程序内部字符串是 UTF-8，而中文 Windows 的
  控制台默认代码页是 936（GBK），直接写 UTF-8 字节会变乱码。
  先用 GetConsoleOutputCP 问控制台要什么编码，再转过去。 }
procedure ConOut(const s: string);
var
  buf: RawByteString;
  n: DWORD;
  cp: UINT;
  u: UnicodeString;
  need: Integer;
begin
  if GCon = INVALID_HANDLE_VALUE then
    Exit;

  cp := GetConsoleOutputCP;
  if cp = 0 then
    cp := CP_UTF8;

  u := UnicodeString(s);
  if cp = CP_UTF8 then
    buf := RawByteString(s)      { 内部本来就是 UTF-8，直接用 }
  else
  begin
    need := WideCharToMultiByte(cp, 0, PWideChar(u), Length(u), nil, 0, nil, nil);
    if need <= 0 then
      Exit;
    SetLength(buf, need);
    WideCharToMultiByte(cp, 0, PWideChar(u), Length(u), PAnsiChar(buf), need, nil, nil);
  end;

  buf := buf + #13#10;
  WriteFile(GCon, buf[1], Length(buf), n, nil);
end;

function SeedDemoData(store: TExpertStore; overwrite: Boolean;
  out err: string): Boolean;
var
  e: TExpertCfg;
  t: TTeamCfg;
begin
  Result := False;
  err := '';

  if store.HasExpert('demo-analyst') and (not overwrite) then
  begin
    err := '示例数据已存在';
    Exit;
  end;

  e := NewExpert;
  e.ID := 'demo-analyst';
  e.Name := '示例分析师';
  e.Brief := '只做数据梳理与对比，不预测';
  e.System :=
    '你是示例分析师。' + LineEnding +
    '任务里给了文件路径时，用 read_file 真去读，不要凭印象猜内容。' + LineEnding +
    '只梳理事实、做横向纵向对比，不做预测。' + LineEnding +
    '拿不到的信息写「未获取」，不要估算。' + LineEnding + LineEnding +
    '结尾必须有一行机读结论：' + LineEnding +
    'VERDICT: 偏多 | 偏空 | 中性（选一个）';
  e.ReadOnly := True;
  store.AddExpert(e);

  e := NewExpert;
  e.ID := 'demo-reviewer';
  e.Name := '示例复核员';
  e.Brief := '读上游产出后给最终结论，指出分歧';
  e.System :=
    '你是示例复核员。' + LineEnding +
    '任务里会给出上游成员的产出路径，用 read_file 读它们。' + LineEnding +
    '先读前 100~200 行拿到结论与 VERDICT，再按需往下翻。' + LineEnding +
    '你的职责是核实分歧、指出哪边的论据站不住，最后给一个明确结论。' + LineEnding + LineEnding +
    '结尾必须有一行机读结论：' + LineEnding +
    'VERDICT: 偏多 | 偏空 | 中性（选一个）';
  e.ReadOnly := True;
  store.AddExpert(e);

  t := NewTeam;
  t.ID := 'demo-team';
  t.Name := '示例两阶段团队';
  t.PhaseGate := True;
  t.Aggregate := '按「事实 → 分歧 → 结论」三段写，结论要能落到一句可执行的判断。';
  SetLength(t.Members, 2);

  t.Members[0] := NewTeamMember;
  t.Members[0].Expert := 'demo-analyst';
  t.Members[0].Phase := 1;
  t.Members[0].Role := '数据梳理';

  t.Members[1] := NewTeamMember;
  t.Members[1].Expert := 'demo-reviewer';
  t.Members[1].Phase := 2;
  t.Members[1].Role := '结论复核';

  store.AddTeam(t);

  if not store.Save(err) then
    Exit;
  store.Dirty := False;
  Result := True;
end;

procedure TDemoForm.OnAppearance(Sender: TObject);
var
  dlg: TSettingsForm;
  needRebuild: Boolean;
begin
  needRebuild := False;
  dlg := TSettingsForm.Create(Self);
  try
    { 设置窗口里改语言/字体后要立刻重建主界面，
      所以把回调挂上；主题是即时生效的，不用回调。 }
    dlg.OnApplied := @OnSettingsApplied;
    dlg.ShowModal;
  finally
    dlg.Free;
  end;
  // 主题可能在对话框里改过：主窗口自己也要跟着换色
  Color := CurrentTheme.Bg;
  FInfo.Font.Color := CurrentTheme.Text;
  Application.ProcessMessages;
end;

procedure TDemoForm.OnSettingsApplied(Sender: TObject);
begin
  RebuildUi;
end;

procedure TDemoForm.OnSeed(Sender: TObject);
var
  err: string;
begin
  if FStore.HasExpert('demo-analyst') then
    if MessageDlg('示例数据已存在',
      '要继续吗？（会覆盖同名专家/团队）', mtConfirmation,
      [mbYes, mbNo], 0) <> mrYes then
      Exit;

  if not SeedDemoData(FStore, True, err) then
  begin
    ShowMessage('写入失败：' + err);
    Exit;
  end;

  FStatus.Caption := '示例数据已写入';
  LoadConfig;
end;

{ ---------------------------------------------------------------- main }

var
  i: Integer;
  rootArg, seedErr: string;
  store2: TExpertStore;
  doSeed, doQuiet: Boolean;
begin
  DefaultSystemCodePage := CP_UTF8;

  { 有命令行参数时才挂控制台 —— 双击启动没有参数，不挂，
    也就不会出现黑窗。 }
  if ParamCount > 0 then
    AttachParentConsole;

  { 日志：默认不写；要排查看 exe 同级 logs\ }
  if SysUtils.GetEnvironmentVariable('WZXP_LOG') <> '' then
    LogInit('');

  { 命令行支持：
      --seed          写入示例数据后退出（无界面，用于验证）
      --help          看用法
      其余参数       按界面程序启动 }
  doSeed := False;
  doQuiet := False;
  rootArg := '';
  for i := 1 to ParamCount do
  begin
    if ParamStr(i) = '--seed' then
      doSeed := True
    else if ParamStr(i) = '--quiet' then
      doQuiet := True
    else if Copy(ParamStr(i), 1, 7) = '--root=' then
      rootArg := Copy(ParamStr(i), 8, MaxInt)
    else if ParamStr(i) = '--help' then
    begin
      ConOut('expertdemo [--seed] [--quiet] [--root=<数据根>]');
      ConOut('  --seed   写入示例专家与团队后退出，不显示界面');
      ConOut('  --quiet  配合 --seed，不打印细节');
      ConOut('  --root   指定数据根（默认 <exe目录>\\.wzxp）');
      Halt(0);
    end;
  end;

  if doSeed then
  begin
    if rootArg = '' then
      rootArg := IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0)))
        + '.wzxp';
    store2 := TExpertStore.Create(rootArg);
    try
      store2.Load(seedErr);          { 首次运行没有配置，Load 会返回 False，正常 }
      if not SeedDemoData(store2, True, seedErr) then
      begin
        ConOut('失败：' + seedErr);
        Halt(1);
      end;
      if not doQuiet then
      begin
        ConOut('已写入到 ' + rootArg);
        ConOut('  专家 ' + IntToStr(store2.ExpertCount) + ' 个');
        ConOut('  团队 ' + IntToStr(store2.TeamCount) + ' 个');
      end;
    finally
      store2.Free;
    end;
    LogDone;
    Halt(0);
  end;

  Application.Initialize;
  Application.Title := cDemoTitle;

  { 主题与字体不需要手动初始化：wxtheme 的 initialization 段已经做了
    （InitThemes + ApplyTheme + InitWxFonts），引入这个单元就生效。

    但它的缺省是 Graphite（深色）。这个 demo 的定位是给人看、
    截图贴文档、录屏演示，浅色更合适，所以在这里覆盖成 Sandstone。

    为什么不在 wxtheme 里改缺省：那是模块公共单元，主程序也在用，
    改它等于替所有宿主做决定。主题是宿主的选择，改在宿主这一层才对。 }
  ApplyTheme(thSandstone);

  Application.CreateForm(TDemoForm, DemoForm);
  Application.Run;

  LogDone;
end.
