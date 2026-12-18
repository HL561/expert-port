{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxteamflow;
{ 团队任务监控流程图（可嵌进对话流的那种）。

  和 wxflowview 的区别（两者都留着，各管一处）：

    wxflowview.TFlowView   —— 「团队运行监控」窗体里的执行流程图。
                              纵向按阶段排，直线箭头，节点多时往下滚动。
    wxteamflow.TTeamFlow   —— 对话内容区里的任务监控图（本单元）。
                              左侧是并行成员分组，右侧是汇合节点，
                              曲线全连接；每个节点带状态徽标。

  为什么单独一个单元：这张图要能跟着「专家/团队」功能一起搬到别的项目去。
  所以它只依赖 wxutil + wxtheme + wxi18n，不碰 wxexpert / wxteamrun，
  数据用本单元自己的 TFlowNode / TFlowLink，由调用方喂进来。

  布局（对照参考图）：

       ┌─ 阶段 1 ────────┐
       │ [成员 A  完成]  │──╮
       │ [成员 B  运行中]│──┼──→ ( 汇合·汇总 )
       │ [成员 C  等待]  │──╯         │
       └─────────────────┘           ↓
                                  [ 产出 ]

  连接线用**三次贝塞尔曲线**：从节点右侧出发，先水平外伸一段，
  再弯向目标左侧。这样多条线汇向同一点时不会叠成一条直线，
  看起来像一束，跟参考图一致。 }
{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, Graphics, Controls, Types, Math,
  wxutil, wxtheme, wxdraw, wxi18n;

type
  { 节点状态。跟 TRunMember 的 msPending..msSkipped 一一对应，
    但这里不引用 wxexpert，映射由调用方做（见 StateOfMember）。 }
  TFlowState = (fsPending, fsRunning, fsDone, fsFailed,
    fsTimeout, fsSkipped);

  TFlowNode = record
    ID: string;
    Title: string;      // 主标题（角色名）
    Sub: string;        // 副行（职责 / 结果摘要）
    State: TFlowState;
    Badge: string;      // 徽标文字，空则按 State 取默认
    { 耗时。ElapsedMs > 0 = 已结束，显示定值；= 0 且 State=fsRunning
      = 还在跑，显示从 StartedAt 起算的实时秒数（看图自己被重绘的节奏）。
      StartedAt 用 GetTickCount64 的毫秒值，不存绝对时间：
      这里只需要差值，而且 GetTickCount64 不受系统改时间影响。 }
    ElapsedMs: Integer;
    StartedAt: QWord;
  end;
  TFlowNodeArr = array of TFlowNode;

  { 一条连接。FromIdx 指向 Nodes 下标；ToIdx = -1 表示连到「汇合节点」。 }
  TFlowLink = record
    FromIdx: Integer;
    ToIdx: Integer;
  end;
  TFlowLinkArr = array of TFlowLink;

  TTeamFlow = class(TCustomControl)
  private
    FNodes: TFlowNodeArr;
    FLinks: TFlowLinkArr;
    FGroupTitle: string;
    FSinkTitle: string;
    FSinkSub: string;
    FSinkState: TFlowState;
    { 汇总节点的总耗时（毫秒）。0 = 不算/还没跑完，不显示。
      由调用方在 SetGraph / SetSinkElapsed 时给 —— 图自己不知道整体跑了多久。 }
    FSinkElapsedMs: Integer;
    FFootNote: string;
    FLastW: Integer;
    { 当前绘制用的宽度。RenderTo 期间有效 —— 几何全按它算，
      而不是 ClientWidth，这样脱离窗口也能渲染（测试要用）。 }
    FDrawW: Integer;
    FOx, FOy: Integer;     // 当前落笔偏移，RenderTo 期间有效
    procedure DrawNode(cv: TCanvas; const r: TRect; const n: TFlowNode);
    procedure DrawSink(cv: TCanvas; const r: TRect);
    function NodeRect(i, y0: Integer): TRect;
    function SinkRect: TRect;
    procedure PaintLinks(cv: TCanvas);
    function BadgeOf(st: TFlowState): string;
    function BadgeBg(st: TFlowState): TColor;
    function BadgeFg(st: TFlowState): TColor;
    function NodeBg(st: TFlowState): TColor;
    function NodeBd(st: TFlowState): TColor;
    function StateInk(st: TFlowState): TColor;
  protected
    procedure Paint; override;
    procedure Resize; override;
  public
    { 把整张图画到任意画布上，宽高由调用方给。
      Paint 只是 RenderTo(Canvas, ClientWidth, ClientHeight) 的薄包装 ——
      这样测试可以脱离窗口句柄渲染（PaintTo 在没有句柄时是空操作，
      踩过一次：测试出来整张白图）。 }
    { ox/oy 是画布上的落笔原点。调用方把图嵌在别的控件里时传进去，
      内部所有绘制自动加上这个偏移。
      不用 SetWindowOrgEx：实测 LCL 的缓冲画布不认 GDI 窗口原点
      （设置后 GetWindowOrgEx 报告已变，但 Pixels[0,0] 仍写在 0,0）。 }
    procedure RenderTo(cv: TCanvas; AWidth, AHeight: Integer;
      ox: Integer = 0; oy: Integer = 0);
    constructor Create(AOwner: TComponent); override;
    { 整体替换数据。节点顺序就是显示顺序（横向按序号排，每行 cPerCol 个） }
    procedure SetGraph(const nodes: TFlowNodeArr; const links: TFlowLinkArr;
      const groupTitle, sinkTitle, sinkSub: string; sinkState: TFlowState;
      const footNote: string);
    { 只改一个节点的状态与副行：运行中刷新用，避免整图重建 }
    procedure UpdateNode(const id, sub: string; st: TFlowState);
    { 汇总节点显示的总耗时。0 = 不显示。
      单独一个方法而不是塞进 SetGraph：进度刷新时每次都传一遍没必要，
      而且这个值通常是最后一次才确定的。 }
    procedure SetSinkElapsed(ms: Integer);
    procedure Clear;
    { 这张图需要多高（宽度变了要重算，所以是函数不是属性） }
    function NeededHeight(AWidth: Integer): Integer;
    { 图底部的一行说明（不是 TControl.Hint 那个悬停提示） }
    property FootNote: string read FFootNote write FFootNote;
    { 某状态下的节点底色。绘制用，测试也用它定位「图到底画在哪」——
      硬编码 clWhite 会因主题不同而失效。 }
    function NodeBgColor(st: TFlowState): TColor;
  end;

const
  cfNodeW = 196;        // 成员节点宽
  cfNodeH = 58;         // 成员节点高
  cfGapY = 18;          // 节点纵向间距（留出曲线走线的空间）
  cfGroupPadX = 14;     // 分组虚线框内边距（左右）
  cfGroupPadY = 12;     // 分组虚线框内边距（上下）
  cfGroupHeadH = 24;    // 分组标题占高
  cfSinkW = 200;        // 汇合节点宽
  cfSinkH = 78;         // 三行：标题 / 副行 / 总耗时
  cfGutterX = 130;      // 分组框到汇合框之间的水平留白（曲线在此弯）
  cfMargin = 16;        // 整图外边距

implementation

{ ---------------------------------------------------------------- 配色 }

function TTeamFlow.NodeBg(st: TFlowState): TColor;
begin
  case st of
    fsRunning: Result := MixColor(clAccent, clBg, 92);
    fsDone:    Result := MixColor(clOk, clBg, 92);
    fsFailed:  Result := MixColor(clErr, clBg, 92);
    fsSkipped: Result := MixColor(clMuted, clBg, 94);
    fsTimeout: Result := MixColor(clWarn, clBg, 92);
    else       Result := clPanel2;
  end;
end;

function TTeamFlow.NodeBgColor(st: TFlowState): TColor;
begin
  Result := NodeBg(st);
end;

function TTeamFlow.NodeBd(st: TFlowState): TColor;
begin
  case st of
    fsRunning: Result := clAccent;
    fsDone:    Result := MixColor(clOk, clBg, 55);
    fsFailed:  Result := clErr;
    fsTimeout: Result := clWarn;
    fsSkipped: Result := clBorder2;
    else       Result := clBorder2;
  end;
end;

function TTeamFlow.StateInk(st: TFlowState): TColor;
begin
  case st of
    fsRunning: Result := clAccent;
    fsDone:    Result := clOk;
    fsFailed:  Result := clErr;
    fsTimeout: Result := clWarn;
    fsSkipped: Result := clMuted;
    else       Result := clDim;
  end;
end;

function TTeamFlow.BadgeOf(st: TFlowState): string;
begin
  case st of
    fsRunning: Result := Tr('运行中', 'running');
    fsDone:    Result := Tr('完成', 'done');
    fsFailed:  Result := Tr('失败', 'failed');
    fsTimeout: Result := Tr('超时', 'timeout');
    fsSkipped: Result := Tr('跳过', 'skipped');
    else       Result := Tr('等待', 'waiting');
  end;
end;

function TTeamFlow.BadgeBg(st: TFlowState): TColor;
begin
  case st of
    fsRunning: Result := clAccent;
    fsDone:    Result := clOk;
    fsFailed:  Result := clErr;
    fsTimeout: Result := clWarn;
    fsSkipped: Result := clMuted;
    else       Result := MixColor(clMuted, clBg, 70);
  end;
end;

function TTeamFlow.BadgeFg(st: TFlowState): TColor;
begin
  { 徽标是实心色块，文字用背景色反白最清楚；等待态浅底配深字 }
  if st = fsPending then
    Result := clText2
  else
    Result := clBg;
end;

{ ---------------------------------------------------------------- 生命周期 }

constructor TTeamFlow.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  ControlStyle := ControlStyle + [csOpaque];
  DoubleBuffered := True;
  ParentColor := False;
  Color := clBg;
  FNodes := nil;
  FLinks := nil;
  FGroupTitle := '';
  FSinkTitle := '';
  FSinkSub := '';
  FSinkState := fsPending;
  FSinkElapsedMs := 0;
  FFootNote := '';
  FLastW := -1;
end;

procedure TTeamFlow.SetSinkElapsed(ms: Integer);
begin
  if FSinkElapsedMs = ms then
    Exit;
  FSinkElapsedMs := ms;
  Invalidate;
end;

procedure TTeamFlow.Clear;
begin
  FNodes := nil;
  FLinks := nil;
  FGroupTitle := '';
  FSinkTitle := '';
  FSinkSub := '';
  FSinkState := fsPending;
  Invalidate;
end;

procedure TTeamFlow.SetGraph(const nodes: TFlowNodeArr;
  const links: TFlowLinkArr; const groupTitle, sinkTitle, sinkSub: string;
  sinkState: TFlowState; const footNote: string);
begin
  FNodes := Copy(nodes);
  FLinks := Copy(links);
  FGroupTitle := groupTitle;
  FSinkTitle := sinkTitle;
  FSinkSub := sinkSub;
  FSinkState := sinkState;
  FFootNote := footNote;
  FLastW := -1;
  Invalidate;
end;

procedure TTeamFlow.UpdateNode(const id, sub: string; st: TFlowState);
var
  i: Integer;
begin
  for i := 0 to High(FNodes) do
    if SameText(FNodes[i].ID, id) then
    begin
      FNodes[i].Sub := sub;
      FNodes[i].State := st;
      Invalidate;
      Exit;
    end;
end;

procedure TTeamFlow.Resize;
begin
  inherited Resize;
  if ClientWidth <> FLastW then
  begin
    FLastW := ClientWidth;
    Invalidate;
  end;
end;

{ ---------------------------------------------------------------- 几何 }

{ 每行放几个成员。参考图是左侧一列竖着排，但成员多时一列太窄太高，
  所以两列起排；宽度够就三列。 }
function PerColOf(AWidth: Integer): Integer;
var
  usable: Integer;
begin
  usable := AWidth - cfMargin * 2 - cfGutterX - cfSinkW;
  Result := usable div (cfNodeW + cfGapY);
  if Result < 1 then
    Result := 1;
  if Result > 3 then
    Result := 3;
end;

procedure GridOf(const nodes: TFlowNodeArr; AWidth: Integer;
  out perCol, nRows: Integer);
begin
  perCol := PerColOf(AWidth);
  if Length(nodes) = 0 then
    nRows := 1
  else
    nRows := (Length(nodes) + perCol - 1) div perCol;
end;

function TTeamFlow.NodeRect(i, y0: Integer): TRect;
var
  perCol, col, row: Integer;
begin
  perCol := PerColOf(FDrawW);
  if perCol < 1 then
    perCol := 1;
  col := i mod perCol;
  row := i div perCol;
  Result.Left := cfMargin + cfGroupPadX + col * (cfNodeW + cfGapY);
  Result.Top := y0 + row * (cfNodeH + cfGapY);
  Result.Right := Result.Left + cfNodeW;
  Result.Bottom := Result.Top + cfNodeH;
end;

function TTeamFlow.SinkRect: TRect;
var
  perCol, nRows, col, x, y: Integer;
begin
  perCol := PerColOf(ClientWidth);
  GridOf(FNodes, FDrawW, perCol, nRows);
  if nRows < 1 then
    nRows := 1;
  col := perCol;
  if col < 1 then
    col := 1;
  x := cfMargin + cfGroupPadX + col * (cfNodeW + cfGapY) - cfGapY + cfGutterX;
  y := cfMargin + cfGroupHeadH + cfGroupPadY +
    ((nRows * (cfNodeH + cfGapY) - cfGapY) - cfSinkH) div 2;
  if y < cfMargin then
    y := cfMargin;
  Result.Left := x;
  Result.Top := y;
  Result.Right := x + cfSinkW;
  Result.Bottom := y + cfSinkH;
end;

function TTeamFlow.NeededHeight(AWidth: Integer): Integer;
var
  perCol, nRows: Integer;
begin
  GridOf(FNodes, AWidth, perCol, nRows);
  if nRows < 1 then
    nRows := 1;
  Result := cfMargin + cfGroupHeadH + cfGroupPadY +
    nRows * (cfNodeH + cfGapY) - cfGapY + cfGroupPadY + cfMargin;
  if Result < cfMargin * 2 + cfSinkH then
    Result := cfMargin * 2 + cfSinkH;
end;

{ ---------------------------------------------------------------- 连接线 }

{ 三次贝塞尔曲线上参数 t 处的点。
  P(t) = (1-t)³P0 + 3(1-t)²t·P1 + 3(1-t)t²·P2 + t³P3 }
procedure BezierAt(const p: array of TPoint; t: Double; out x, y: Integer);
var
  u, uu, tt, a, b, c, d: Double;
begin
  u := 1 - t;
  uu := u * u;
  tt := t * t;
  a := uu * u;
  b := 3 * uu * t;
  c := 3 * u * tt;
  d := tt * t;
  x := Round(a * p[0].X + b * p[1].X + c * p[2].X + d * p[3].X);
  y := Round(a * p[0].Y + b * p[1].Y + c * p[2].Y + d * p[3].Y);
end;

{ 从 (x0,y0) 到 (x1,y1) 画一条 S 形曲线：两个控制点都取水平方向，
  所以出线是水平的、入线也是水平的 —— 多条线汇向同一点时呈放射状，
  不会叠成一条直线。 }
procedure BezierTo(cv: TCanvas; x0, y0, x1, y1: Integer; c: TColor);
const
  cSteps = 18;
var
  p: array[0..3] of TPoint;
  i, px, py, lx, ly: Integer;
  dx: Integer;
begin
  dx := (x1 - x0) div 2;
  if dx < 28 then
    dx := 28;
  p[0] := Point(x0, y0);
  p[1] := Point(x0 + dx, y0);
  p[2] := Point(x1 - dx, y1);
  p[3] := Point(x1, y1);

  { 采样成折线：Windows GDI 的 PolyBezier 在 9x 上不可靠，
    自己采点兼容性最好，18 段肉眼看不出与真曲线的区别。 }
  cv.Pen.Color := c;
  cv.Pen.Width := 1;
  BezierAt(p, 0, lx, ly);
  cv.MoveTo(lx, ly);
  for i := 1 to cSteps do
  begin
    BezierAt(p, i / cSteps, px, py);
    cv.LineTo(px, py);
  end;
end;

procedure TTeamFlow.PaintLinks(cv: TCanvas);
var
  i: Integer;
  a, b: TRect;
  nRows, perCol: Integer;
  y0: Integer;
  sink: TRect;
  c: TColor;
begin
  GridOf(FNodes, FDrawW, perCol, nRows);
  y0 := cfMargin + cfGroupHeadH + cfGroupPadY;
  sink := SinkRect;
  OffsetRect(sink, FOx, FOy);

  { 没有显式连线时，默认「每个成员连到汇合点」—— 这是最常见的情形，
    调用方不必为它构造 Links。 }
  if Length(FLinks) = 0 then
  begin
    for i := 0 to High(FNodes) do
    begin
      a := NodeRect(i, y0);
      OffsetRect(a, FOx, FOy);
      if FNodes[i].State = fsPending then
        c := MixColor(clBorder2, clBg, 55)
      else if FNodes[i].State = fsRunning then
        c := MixColor(clAccent, clBg, 60)
      else
        c := MixColor(clOk, clBg, 70);
      BezierTo(cv, a.Right, (a.Top + a.Bottom) div 2,
        sink.Left, (sink.Top + sink.Bottom) div 2, c);
    end;
    Exit;
  end;

  for i := 0 to High(FLinks) do
  begin
    if (FLinks[i].FromIdx < 0) or (FLinks[i].FromIdx > High(FNodes)) then
      Continue;
    a := NodeRect(FLinks[i].FromIdx, y0);
    OffsetRect(a, FOx, FOy);
    if FLinks[i].ToIdx < 0 then
      b := sink
    else if FLinks[i].ToIdx <= High(FNodes) then
    begin
      b := NodeRect(FLinks[i].ToIdx, y0);
      OffsetRect(b, FOx, FOy);
    end
    else
      Continue;
    if FNodes[FLinks[i].FromIdx].State = fsPending then
      c := MixColor(clBorder2, clBg, 55)
    else if FNodes[FLinks[i].FromIdx].State = fsRunning then
      c := MixColor(clAccent, clBg, 60)
    else
      c := MixColor(clOk, clBg, 70);
    BezierTo(cv, a.Right, (a.Top + a.Bottom) div 2,
      b.Left, (b.Top + b.Bottom) div 2, c);
  end;
end;

{ ---------------------------------------------------------------- 节点 }

{ 耗时文本。

  已结束 -> 「12.3s」；还在跑 -> 「12.3s…」（带省略号，一眼区分）。
  不足 0.1 秒给「<0.1s」，不显示成 0.0s —— 那看着像没跑。
  超过 1 分钟改用「1m23s」，比「83.4s」好读。 }
function ElapsedText(ms: Integer; running: Boolean): string;
var
  totalSec: Double;
  m, sec: Integer;
begin
  if ms < 0 then
    ms := 0;
  totalSec := ms / 1000;
  if totalSec < 60 then
  begin
    if totalSec < 0.1 then
      Result := '<0.1s'
    else
      Result := Format('%.1fs', [totalSec]);
  end
  else
  begin
    m := ms div 60000;
    sec := (ms div 1000) mod 60;
    Result := Format('%dm%ds', [m, sec]);
  end;
  if running then
    Result := Result + '…';
end;

{ 这个节点当前该显示多少毫秒：
  已结束用 ElapsedMs；在跑就用 now - StartedAt 现算。 }
function NodeElapsedMs(const n: TFlowNode): Integer;
var
  now_: QWord;
begin
  if n.ElapsedMs > 0 then
    Exit(n.ElapsedMs);
  if (n.State = fsRunning) and (n.StartedAt > 0) then
  begin
    now_ := GetTickCount64;
    if now_ > n.StartedAt then
      Exit(Integer(now_ - n.StartedAt));
  end;
  Result := 0;
end;

procedure TTeamFlow.DrawNode(cv: TCanvas; const r: TRect; const n: TFlowNode);
var
  bg, bd, ink: TColor;
  badge: string;
  bw, bh, bx, by: Integer;
  t, etxt: string;
  lh, tw, subRight: Integer;
begin
  bg := NodeBg(n.State);
  bd := NodeBd(n.State);
  ink := StateInk(n.State);

  { 圆角卡片 + 1px 边框。Pen.Width 在 9x 上只能 1，所以「加粗边框」
    这一版不做，靠底色与徽标区分状态。 }
  cv.Brush.Style := bsSolid;
  cv.Brush.Color := bg;
  cv.Pen.Color := bd;
  cv.Pen.Width := 1;
  cv.RoundRect(r.Left, r.Top, r.Right, r.Bottom, 8, 8);

  { 左侧状态圆点：一眼看出在跑 / 完成 / 等待 }
  cv.Brush.Color := ink;
  cv.Pen.Color := ink;
  cv.Ellipse(r.Left + 10, r.Top + 10, r.Left + 17, r.Top + 17);

  { 徽标（右上）：实心色块 + 反白字 }
  badge := TrimU(n.Badge);
  if badge = '' then
    badge := BadgeOf(n.State);
  SetUiFont(cv.Font, 8, False);
  bw := cv.TextWidth(badge) + 12;
  bh := cv.TextHeight(badge) + 4;
  bx := r.Right - bw - 8;
  by := r.Top + 6;
  cv.Brush.Color := BadgeBg(n.State);
  cv.Pen.Color := BadgeBg(n.State);
  cv.RoundRect(bx, by, bx + bw, by + bh, bh, bh);
  cv.Brush.Style := bsClear;
  cv.Font.Color := BadgeFg(n.State);
  cv.TextOut(bx + 6, by + 2, badge);

  { 标题 }
  SetUiFont(cv.Font, 9, True);
  if n.State = fsPending then
    cv.Font.Color := clDim
  else
    cv.Font.Color := clText;
  lh := cv.TextHeight('国Ag');
  { 标题右边要让出徽标的位置 }
  t := Ellipsize(cv, n.Title, (bx - 8) - (r.Left + 22));
  cv.TextOut(r.Left + 22, r.Top + 5, t);

  { 耗时：画在徽标下方、右对齐。

    为什么放这儿：副行（职责/结果摘要）很长，右边这块是空的；
    耗时短（「12.3s」），放右上角不用挤副行，也和状态徽标挨着一起读。
    等待中的节点不显示 —— 还没开始计时，写个 0.0s 会让人以为它跑过。 }
  if n.State <> fsPending then
  begin
    etxt := ElapsedText(NodeElapsedMs(n), n.State = fsRunning);
    if etxt <> '' then
    begin
      SetUiFont(cv.Font, 8, False);
      cv.Font.Color := clDim;
      tw := cv.TextWidth(etxt);
      { 纵向：紧贴徽标下沿；横向右对齐 }
      cv.TextOut(r.Right - tw - 9, by + bh + 3, etxt);
    end;
  end;

  { 副行：职责或结果摘要。右边要给耗时留位置，否则长副行会压到时间上 }
  if TrimU(n.Sub) <> '' then
  begin
    SetUiFont(cv.Font, 8, False);
    if n.State = fsPending then
      cv.Font.Color := clMuted
    else
      cv.Font.Color := MixColor(clText, clBg, 30);
    if n.State = fsPending then
      subRight := r.Right - 10
    else
      subRight := r.Right - 62;      // 给耗时让出 ~52px
    cv.TextOut(r.Left + 10, r.Top + 5 + lh + 4,
      Ellipsize(cv, n.Sub, subRight - (r.Left + 10)));
  end;
end;

procedure TTeamFlow.DrawSink(cv: TCanvas; const r: TRect);
var
  bg, bd, ink: TColor;
  badge, t: string;
  bw, bh, bx, by, lh: Integer;
begin
  bg := NodeBg(FSinkState);
  bd := NodeBd(FSinkState);
  ink := StateInk(FSinkState);

  cv.Brush.Style := bsSolid;
  cv.Brush.Color := bg;
  cv.Pen.Color := bd;
  cv.RoundRect(r.Left, r.Top, r.Right, r.Bottom, 10, 10);

  cv.Brush.Color := ink;
  cv.Pen.Color := ink;
  cv.Ellipse(r.Left + 12, r.Top + 12, r.Left + 21, r.Top + 21);

  badge := BadgeOf(FSinkState);
  SetUiFont(cv.Font, 8, False);
  bw := cv.TextWidth(badge) + 12;
  bh := cv.TextHeight(badge) + 4;
  bx := r.Right - bw - 8;
  by := r.Top + 8;
  cv.Brush.Color := BadgeBg(FSinkState);
  cv.Pen.Color := BadgeBg(FSinkState);
  cv.RoundRect(bx, by, bx + bw, by + bh, bh, bh);
  cv.Brush.Style := bsClear;
  cv.Font.Color := BadgeFg(FSinkState);
  cv.TextOut(bx + 6, by + 2, badge);

  SetUiFont(cv.Font, 9, True);
  if FSinkState = fsPending then
    cv.Font.Color := clDim
  else
    cv.Font.Color := clText;
  lh := cv.TextHeight('国Ag');
  t := Ellipsize(cv, FSinkTitle, (bx - 8) - (r.Left + 26));
  cv.TextOut(r.Left + 26, r.Top + 7, t);

  { 总耗时：放在汇合节点副行下面。
    用「总计 12.3s」而不是光一个数字 —— 这个框里已经有「汇总」标题，
    单摆一个时间是给谁计的，看不出来。 }
  if FSinkElapsedMs > 0 then
  begin
    SetUiFont(cv.Font, 8, False);
    cv.Font.Color := clDim;
    cv.TextOut(r.Left + 12, r.Top + 7 + lh + 5 + lh + 2,
      Tr('总计 ', 'total ') + ElapsedText(FSinkElapsedMs, FSinkState = fsRunning));
  end;

  if TrimU(FSinkSub) <> '' then
  begin
    SetUiFont(cv.Font, 8, False);
    cv.Font.Color := clMuted;
    cv.TextOut(r.Left + 12, r.Top + 7 + lh + 5,
      Ellipsize(cv, FSinkSub, r.Right - r.Left - 24));
  end;
end;

{ ---------------------------------------------------------------- 绘制 }

procedure TTeamFlow.Paint;
begin
  RenderTo(Canvas, ClientWidth, ClientHeight);
end;


procedure TTeamFlow.RenderTo(cv: TCanvas; AWidth, AHeight: Integer;
  ox: Integer = 0; oy: Integer = 0);
var
  perCol, nRows, i: Integer;
  y0, gy0, gy1, gx0, gx1: Integer;
  r, sink, grp: TRect;
  sinkState: TFlowState;
begin
  FDrawW := AWidth;
  FOx := ox;
  FOy := oy;
  cv.Brush.Color := Color;
  cv.Brush.Style := bsSolid;
  cv.FillRect(Rect(ox, oy, ox + AWidth, oy + AHeight));
  cv.Brush.Style := bsClear;

  if Length(FNodes) = 0 then
  begin
    SetUiFont(cv.Font, 9, False);
    cv.Font.Color := clDim;
    cv.TextOut(ox + cfMargin, oy + cfMargin,
      Tr('（还没有子 AGENT）', '(no sub-agents yet)'));
    Exit;
  end;

  GridOf(FNodes, FDrawW, perCol, nRows);
  y0 := cfMargin + cfGroupHeadH + cfGroupPadY;

  { 分组虚线框：把并行成员圈在一起，标题写在上沿 }
  gx0 := cfMargin;
  gy0 := cfMargin;
  gx1 := cfMargin + cfGroupPadX * 2 + perCol * (cfNodeW + cfGapY) - cfGapY;
  gy1 := y0 + nRows * (cfNodeH + cfGapY) - cfGapY + cfGroupPadY;
  grp := Rect(ox + gx0, oy + gy0, ox + gx1, oy + gy1);
  cv.Pen.Color := MixColor(clBorder2, clBg, 40);
  cv.Pen.Style := psDash;
  cv.Pen.Width := 1;
  cv.Brush.Style := bsClear;
  cv.RoundRect(grp.Left, grp.Top, grp.Right, grp.Bottom, 10, 10);
  cv.Pen.Style := psSolid;
  if TrimU(FGroupTitle) <> '' then
  begin
    SetUiFont(cv.Font, 8, False);
    cv.Font.Color := clMuted;
    cv.TextOut(grp.Left + 10, grp.Top + 5, FGroupTitle);
  end;

  { 先画线再画节点：线从节点边缘出发，节点盖住线的根部更干净 }
  PaintLinks(cv);

  for i := 0 to High(FNodes) do
  begin
    r := NodeRect(i, y0);
    OffsetRect(r, ox, oy);
    DrawNode(cv, r, FNodes[i]);
  end;

  { 汇合节点：状态取「全部完成才算完成」，由调用方在 SetGraph 时算好 }
  sink := SinkRect;
  OffsetRect(sink, ox, oy);
  sinkState := FSinkState;
  DrawSink(cv, sink);

  { 汇合到产出的小箭头，表示「汇总后给出结论」 }
  if TrimU(FFootNote) <> '' then
  begin
    SetUiFont(cv.Font, 8, False);
    cv.Font.Color := clDim;
    cv.TextOut(ox + cfMargin, grp.Bottom + 6,
      Ellipsize(cv, FFootNote, AWidth - cfMargin * 2));
  end;
end;

end.