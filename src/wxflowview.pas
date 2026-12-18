unit wxflowview;
{ 团队执行流程图（自绘控件）+ 事件时间线。

  一块画布把「主理人 → 阶段 1（并行成员）→ 阶段 2 → … → 汇总」画成纵向流程图，
  每个节点显示三行：角色名（谁）、分工（做什么，来自专家 brief）、状态（做到哪了）。
  节点用状态色区分等待 / 运行中 / 完成 / 失败 / 跳过。

  为什么单独一个单元：它只依赖 TTeamRun 的 Snapshot 与 TExpertStore 的 brief，
  换一个宿主（另一版的执行引擎）只要提供同样的 TRunLog + brief 查询就能复用。

  坐标体系：所有位置在 Paint 里按当前 ClientWidth 现算，不做缓存。
  一张图最多 9 个阶段 × 50 个成员 = 450 个节点，现算成本仍可忽略
  （每节点只是几次加减）；而缓存布局
  会在窗口缩放、字体变化时引出「位置对不上」这类难查的问题。

  两个踩过的坑（写在这里省得以后再踩）：
   1) 不要设 Canvas.Clipping := True —— 在 Paint 里首次设置会把裁剪区
      初始化为空，整张图都被裁掉（表现为「流程图区域一片空白」）。
   2) 不要用 Ellipsize 依赖 TextWidth 判断宽度 —— 在这个自绘控件里
      TextWidth 返回的值远大于实际字宽，会把握不住的文字截成空串。
      固定像素宽 + 让控件自身裁剪更可靠。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, Graphics, Controls, LCLType, Types,
  wxutil, wxtheme, wxi18n, wxdraw, wxexpert;

{ 事件类型 → 颜色。放在界面层，因为 wxexpert 不认识 TColor。 }
function StepColorOf(k: TRunStepKind): TColor;

{ 三次贝塞尔曲线。导出给测试用（验证它真能画出弯）。 }
procedure BezierTo(cv: TCanvas; x0, y0, x1, y1: Integer; c: TColor);
{ 两个节点之间的曲线连接。同样导出给测试。 }
procedure CurveLink(cv: TCanvas; x0, y0, x1, y1: Integer; c: TColor;
  yA, yB: Integer);

{ 汇流排连线三段：源竖直下到汇聚线、汇聚线+主干、分发线竖落到目标。 }
procedure BusLink(cv: TCanvas; x0, y0, busY: Integer; c: TColor);
procedure BusDrop(cv: TCanvas; x, fromY, toY: Integer; c: TColor);
procedure BusBar(cv: TCanvas; busY, busL, busR, stemX, stemTo: Integer;
  c: TColor);

type
  { 一行节点（同一 Top 视为一行）。分层画总线要用。
    放在 interface 是因为测试要通过 LastLayerRect 问它。 }
  TLayer = record
    Top, Bottom, L, R: Integer;
  end;
  TLayerArr = array of TLayer;

type
  TFlowView = class(TCustomControl)
  private
    { 成员的一句话职责存在专家库里，不在 TRunLog 里（运行记录只记状态与产出）。
      所以流程图要一个 store 才能把「分工」画出来。 }
    FStore: TExpertStore;
    FLog: TRunLog;
    FHasLog: Boolean;
    FTeamName: string;
    FTask: string;
    FDone: Boolean;
    { RenderTo 期间的临时画布与尺寸。nil / 0 表示按控件自身画。 }
    FRenderCv: TCanvas;
    FRenderW, FRenderH: Integer;
    { 最后一次渲染用的宽度。RenderTo 结束后 FRenderW 会清零，
      但 NeededHeight 还要按那个宽度算行数 —— 缓存一份。 }
    FLastW: Integer;
    { 最近一次绘制时各节点的矩形，供测试查询 }
    FBoxes: array of TRect;
    FLastLayers: TLayerArr;
    FLastTrunkX: Integer;
    FLastSink: TRect;
    function PhaseCountOf: Integer;
    function ContentHeight: Integer;
    function NodeColor(st: TMemberState): TColor;
    function NodeTextColor(st: TMemberState): TColor;
    procedure DrawNode(cv: TCanvas; const r: TRect; st: TMemberState;
      const title, duty, sub: string);
    procedure DrawArrow(cv: TCanvas; x, y1, y2: Integer; c: TColor);
  protected
    procedure Paint; override;
  public
    constructor Create(AOwner: TComponent); override;
    procedure SetStore(st: TExpertStore);
    { 每次状态变化由监控窗体推进来。hasLog=False 表示还没开始（画空图） }
    procedure SetRun(const log: TRunLog; hasLog: Boolean;
      const teamName, task: string; done: Boolean);
    procedure ClearRun;
    { 按内容算需要的高度（外层用它决定是否要滚动条） }
    function NeededHeight: Integer;
    { 把整张图渲染到给定画布。给测试与导出图片用 ——
      正常显示走 Paint，这里只是把同一个 Paint 逻辑搬到一个
      指定尺寸的临时画布上，避免测试去点窗口。 }
    procedure RenderTo(cv: TCanvas; w, h: Integer);
    { 最后一次绘制时每个成员的节点矩形（与 FLog.Members 同序）。
      测试要用它来验「连线接没接上」—— 硬编码坐标会在布局一改就失效，
      问控件自己最可靠。 }
    function NodeRectAt(idx: Integer; out r: TRect): Boolean;
    function LastBoxCount: Integer;
    { 最后一次绘制的分层信息，测试用 }
    function LastLayerCount: Integer;
    function LastLayerRect(idx: Integer; out r: TRect): Boolean;
    function LastTrunkX: Integer;
    function LastSinkRect: TRect;
  end;

type
  { 一行事件：左侧时间戳，右侧文字。
    自绘而不是 TMemo/TListBox：两者在这套主题 + 中文等宽字体下都出现
    「每行只显示前两个字」的显示问题（TMemo 是宽度计算，TListBox 是
    ItemHeight 缓存与后改字体不一致）。自绘把行高、字体、裁剪全自己算。 }
  TFlowTimeline = class(TCustomControl)
  private
    FEvents: TRunEventArr;
    FScrollTop: Integer;
    procedure DoWheel(Sender: TObject; Shift: TShiftState;
      WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
    function LineHeight: Integer;
    function VisibleRows: Integer;
  protected
    procedure Paint; override;
  public
    constructor Create(AOwner: TComponent); override;
    procedure Clear;
    procedure Add(const ev: TRunEvent);
    procedure ScrollToEnd;
  end;

implementation

const
  { 节点几何。76 高是为了放下三行：角色名 / 分工 / 状态。 }
  cNodeW = 196;
  cNodeH = 76;
  cNodeGapX = 16;      // 同阶段并行节点之间的横向间隔
  { 阶段之间的纵向间隔。连线改成正交折线（汇流排）之后不再需要
    弯曲线空间，96 足以放下「汇聚横线 + 竖主干 + 分发横线」三段的
    高度，同时把上下三个阶段的距离拉开，看着不挤。 }
  cNodeGapY = 96;
  { 同一阶段内换行的行距。这个值和 cNodeGapY 是两回事：
    前者是同一阶段里第 2 行与第 1 行的距离，后者是阶段之间的空隙。
    以前为了让弯曲的连线有地方弯，把它加到 110 —— 结果同一阶段的
    节点之间也拉开一大片空白（截图里激进/保守/中性风控之间那道空
    就是它）。现在走折线，24 就够，节点成组看起来才紧凑。 }
  cRowGapY = 24;
  cPadY = 18;
  cHeadH = 62;         // 主理人节点高度
  cArrowLen = 18;

type
  { 画连接线要先把所有节点的位置攒齐 —— 线必须画在节点**下面**，
    否则曲线会盖住节点里的文字。所以 Paint 分两趟：
    先算几何并记下来，再统一画线，最后画节点。
    以前是边画边连竖线，只能画一条主干，接不了「多对多」。 }
  TNodeBox = record
    R: TRect;
    Phase: Integer;
  end;
  TNodeBoxArr = array of TNodeBox;

{ ============================ TFlowView ============================ }

constructor TFlowView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  ControlStyle := ControlStyle + [csOpaque];
  DoubleBuffered := True;
  FHasLog := False;
  FLog := NewRunLog;
  FStore := nil;
  SetUiFont(Font, 9);
  ParentColor := False;
  Color := clBg;
end;

procedure TFlowView.SetStore(st: TExpertStore);
begin
  FStore := st;
  Invalidate;
end;

procedure TFlowView.RenderTo(cv: TCanvas; w, h: Integer);
begin
  if (cv = nil) or (w <= 0) or (h <= 0) then
    Exit;
  FRenderCv := cv;
  FRenderW := w;
  FRenderH := h;
  FLastW := w;
  try
    Paint;
  finally
    FRenderCv := nil;
    FRenderW := 0;
    FRenderH := 0;
  end;
end;

function TFlowView.NodeRectAt(idx: Integer; out r: TRect): Boolean;
begin
  Result := (idx >= 0) and (idx < Length(FBoxes));
  if Result then
    r := FBoxes[idx]
  else
    r := Rect(0, 0, 0, 0);
end;

function TFlowView.LastBoxCount: Integer;
begin
  Result := Length(FBoxes);
end;

function TFlowView.LastLayerCount: Integer;
begin
  Result := Length(FLastLayers);
end;

function TFlowView.LastLayerRect(idx: Integer; out r: TRect): Boolean;
begin
  Result := (idx >= 0) and (idx < Length(FLastLayers));
  if Result then
    r := Rect(FLastLayers[idx].L, FLastLayers[idx].Top,
      FLastLayers[idx].R, FLastLayers[idx].Bottom)
  else
    r := Rect(0, 0, 0, 0);
end;

function TFlowView.LastTrunkX: Integer;
begin
  Result := FLastTrunkX;
end;

function TFlowView.LastSinkRect: TRect;
begin
  Result := FLastSink;
end;

procedure TFlowView.ClearRun;
begin
  FHasLog := False;
  FLog := NewRunLog;
  Invalidate;
end;

procedure TFlowView.SetRun(const log: TRunLog; hasLog: Boolean;
  const teamName, task: string; done: Boolean);
begin
  FLog := log;
  FHasLog := hasLog;
  FTeamName := teamName;
  FTask := task;
  FDone := done;
  Invalidate;
end;

function TFlowView.PhaseCountOf: Integer;
var
  i: Integer;
  last: Integer;
begin
  Result := 0;
  last := -1;
  for i := 0 to High(FLog.Members) do
    if FLog.Members[i].Phase <> last then
    begin
      last := FLog.Members[i].Phase;
      Inc(Result);
    end;
end;

function TFlowView.NodeColor(st: TMemberState): TColor;
begin
  case st of
    msRunning: Result := MixColor(clAccent, clBg, 78);
    msDone:    Result := MixColor(clOk, clBg, 82);
    msFailed:  Result := MixColor(clErr, clBg, 82);
    msSkipped: Result := MixColor(clMuted, clBg, 86);
    msTimeout: Result := MixColor(clWarn, clBg, 82);
    else       Result := clPanel2;
  end;
end;

function TFlowView.NodeTextColor(st: TMemberState): TColor;
begin
  case st of
    msRunning: Result := clAccent;
    msDone:    Result := clOk;
    msFailed:  Result := clErr;
    msSkipped: Result := clMuted;
    msTimeout: Result := clWarn;
    else       Result := clDim;
  end;
end;

procedure TFlowView.DrawNode(cv: TCanvas; const r: TRect; st: TMemberState;
  const title, duty, sub: string);
var
  bg, fg, bd: TColor;
  ty, dy, sy, lh: Integer;
  t, dutyTxt: string;
begin
  bg := NodeColor(st);
  fg := NodeTextColor(st);
  if st = msPending then
    bd := clBorder2
  else
    bd := fg;

  FillRound(cv, r, 6, bg);
  StrokeRound(cv, r, 6, bd);
  cv.Brush.Style := bsClear;

  { 第 1 行：角色名（谁在做） }
  SetUiFont(cv.Font, 9, st = msRunning);
  if st = msPending then
    cv.Font.Color := clDim
  else
    cv.Font.Color := clText;
  ty := r.Top + 6;
  t := Ellipsize(cv, title, r.Right - r.Left - 16);
  cv.TextOut(r.Left + 8, ty, t);
  lh := cv.TextHeight('国Ag');

  { 第 2 行：分工（做什么）。暗一档，不抢主信息 }
  SetUiFont(cv.Font, 8);
  cv.Font.Color := clMuted;
  dy := ty + lh + 2;
  if duty = '' then
    dutyTxt := Tr('（未填写职责）', '(no brief)')
  else
    dutyTxt := duty;
  cv.TextOut(r.Left + 8, dy, Ellipsize(cv, dutyTxt, r.Right - r.Left - 16));

  { 第 3 行：状态（做到哪了） }
  if sub <> '' then
  begin
    cv.Font.Color := fg;
    sy := dy + cv.TextHeight('国Ag') + 2;
    cv.TextOut(r.Left + 8, sy, Ellipsize(cv, sub, r.Right - r.Left - 16));
  end;
end;

{ 三次贝塞尔上参数 t 处的点。

  为什么自己采点而不调 GDI 的 PolyBezier：Windows 9x 那批老系统上
  PolyBezier 的行为不一致，而这个控件要求 XP 也能跑。18 段折线肉眼看
  和真曲线没区别，兼容性却稳。 }
procedure BezierAt(const p: array of TPoint; t: Double; out x, y: Integer);
var
  u, uu, tt, a, b, cc, d: Double;
begin
  u := 1 - t;
  uu := u * u;
  tt := t * t;
  a := uu * u;
  b := 3 * uu * t;
  cc := 3 * u * tt;
  d := tt * t;
  x := Round(a * p[0].X + b * p[1].X + cc * p[2].X + d * p[3].X);
  y := Round(a * p[0].Y + b * p[1].Y + cc * p[2].Y + d * p[3].Y);
end;

{ 从 (x0,y0) 画一条 S 形曲线到 (x1,y1)。

  两个控制点都取水平方向，所以出线是水平的、入线也是水平的 ——
  多条线汇向同一个节点时呈放射状，不会叠成一条直线。
  竖直相邻且同 x 时退化成直线，那种情况曲线没意义。 }
procedure BezierTo(cv: TCanvas; x0, y0, x1, y1: Integer; c: TColor);
const
  cSteps = 18;
var
  p: array[0..3] of TPoint;
  i, px, py, lx, ly, dx: Integer;
begin
  if (Abs(x1 - x0) < 2) then
  begin
    VLine(cv, x0, y0, y1, c);
    Exit;
  end;
  dx := (x1 - x0) div 2;
  if Abs(dx) < 24 then
  begin
    if x1 > x0 then
      dx := 24
    else
      dx := -24;
  end;
  p[0] := Point(x0, y0);
  p[1] := Point(x0 + dx, y0);
  p[2] := Point(x1 - dx, y1);
  p[3] := Point(x1, y1);

  { 必须显式设 Pen.Style := psSolid：FillBox（VLine/HLine 都走它）
    会把 Pen.Style 设成 psClear 且不恢复，紧接着调 LineTo 就画不出东西 ——
    实测表现是「整条曲线消失」，只留下前后的竖线，看着像直线。
    这个坑很难从代码上看出，因为 Pen.Color 是设了对的。 }
  cv.Pen.Style := psSolid;
  cv.Pen.Mode := pmCopy;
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

{ 某一行第一个节点的起始 X（让整行水平居中）。

  rowIdx 是该阶段内的第几行，total 是本阶段成员总数，
  perRow 是每行最多几个，viewW 是可用宽度。
  最后一行可能不满 perRow，按实际个数算宽度 —— 不然 7 个成员
  排成 4+3 时，第二行的 3 个会贴左边，看着很别扭。 }
function RowStartX(rowIdx, total, perRow, viewW: Integer): Integer;
var
  inThisRow, rowW: Integer;
begin
  inThisRow := total - rowIdx * perRow;
  if inThisRow > perRow then
    inThisRow := perRow;
  if inThisRow < 1 then
    inThisRow := 1;
  rowW := inThisRow * cNodeW + (inThisRow - 1) * cNodeGapX;
  Result := (viewW - rowW) div 2;
  if Result < 8 then
    Result := 8;
end;

function Max1(v: Integer): Integer;
begin
  if v < 1 then
    Result := 1
  else
    Result := v;
end;

{ 两个节点之间的一条曲线：竖直引导 + S 形过渡 + 竖直引导。

  为什么要有竖直引导段：直接两点画贝塞尔、控制点取水平方向时，
  曲线在端点附近是水平的 —— 从节点底边中点水平离开会擦着节点边框走。
  加一小段竖直引导，线先直着往下，离节点远了再转弯。

  yA/yB 是引导段结束处，也是曲线真正的两个端点。
  yA >= yB 说明层间太挤，退化成折线，不硬画曲线。 }
{ 一条从 (x0,y0) 到 (x1,y1) 的斜向曲线，两端各画一个圆点。

  为什么去掉竖直引导段：原来先在节点底边竖直往下走一小段再转曲线，
  主理人要连 4 个节点时起点全在同一个 x，那几段竖线叠在一起，
  看上去就是一条长竖线贯穿整个图 —— 观感很差。
  现在曲线直接从端点斜着出发，起点虽然相同但立刻朝各自方向散开，
  不会叠成一条。

  控制点取「两端各向外水平偏移」，曲线中段接近水平、两头是斜的，
  走向自然。y0 >= y1 时不画（那是同一行内部，没有上下关系）。
  两端圆点表示「从这里接出去」，比直角折点好认。 }
procedure CurveLink(cv: TCanvas; x0, y0, x1, y1: Integer; c: TColor;
  yA, yB: Integer);
var
  p: array[0..3] of TPoint;
  tipPts: array[0..2] of TPoint;
  i, px, py, lx, ly, dx: Integer;
begin
  { yA/yB 保留形参只是为了不动调用处，实际不再用竖直引导 }
  if y1 <= y0 + 2 then
    Exit;

  dx := (x1 - x0) div 2;
  if Abs(dx) < 30 then
  begin
    { 两端差不多同一列：给点侧偏，避免画成一条竖线 }
    if x1 >= x0 then
      dx := 30
    else
      dx := -30;
  end;
  p[0] := Point(x0, y0);
  p[1] := Point(x0 + dx, y0 + (y1 - y0) div 3);
  p[2] := Point(x1 - dx, y1 - (y1 - y0) div 3);
  p[3] := Point(x1, y1);

  { Pen.Style 必须显式设：FillBox（圆点要用）会把它改成 psClear 且不恢复 }
  cv.Pen.Style := psSolid;
  cv.Pen.Mode := pmCopy;
  cv.Pen.Color := c;
  cv.Pen.Width := 1;

  BezierAt(p, 0, lx, ly);
  cv.MoveTo(lx, ly);
  for i := 1 to 20 do
  begin
    BezierAt(p, i / 20, px, py);
    cv.LineTo(px, py);
  end;

  { 起点画圆点（从节点上「接出去」的接头），
    终点画箭头（指向目标节点，表示「喂给谁」）。

    为什么终点用箭头而不是圆点：圆点只说明「连到这里」，看不出方向；
    箭头能让人一眼顺出流程往下走的顺序。 }
  cv.Brush.Style := bsSolid;
  cv.Brush.Color := c;
  cv.Pen.Style := psClear;
  cv.Ellipse(x0 - 2, y0 - 2, x0 + 3, y0 + 3);

  { 箭头画在终点，尖朝下（目标在下方）。
    颜色必须显式设成 c：上面画圆点时把 Brush 设成了 c，但 Polygon
    用的是 Brush + Pen，若 Pen 还是 psClear，边缘会缺一条；
    这里统一设回来，箭头才是实心的、和连线同色。 }
  cv.Brush.Color := c;
  cv.Pen.Color := c;
  tipPts[0] := Point(x1 - 5, y1 - 9);
  tipPts[1] := Point(x1 + 5, y1 - 9);
  tipPts[2] := Point(x1, y1);
  cv.Polygon(tipPts);

  cv.Pen.Style := psSolid;
  cv.Brush.Style := bsClear;
end;

{ 某一行里最差的状态。汇流排的颜色取它 —— 只要这一层有一个失败，
  整条汇流就是红的，一眼能看出这段出了问题。 }
function WorstStateOf(layerIdx: Integer; const log: TRunLog;
  const boxes: TNodeBoxArr; const layerOf: TIntArr): TMemberState;
var
  i: Integer;
  st: TMemberState;
begin
  Result := msDone;
  for i := 0 to High(boxes) do
    if (i <= High(layerOf)) and (layerOf[i] = layerIdx) and
       (i <= High(log.Members)) then
    begin
      st := log.Members[i].State;
      if Ord(st) > Ord(Result) then
        Result := st;
    end;
end;

{ 一个源节点竖直下到「汇聚线」，只画这一段。 }
procedure BusLink(cv: TCanvas; x0, y0, busY: Integer; c: TColor);
begin
  if busY <= y0 + 2 then
    Exit;
  cv.Pen.Style := psSolid;
  cv.Pen.Mode := pmCopy;
  cv.Pen.Color := c;
  cv.Pen.Width := 1;
  cv.MoveTo(x0, y0);
  cv.LineTo(x0, busY);
  FillBox(cv, Rect(x0 - 2, y0 - 2, x0 + 3, y0 + 3), c);
end;

{ 水平汇聚线 + 中间竖主干。多个源汇到同一条横线，再从中心往下。 }
procedure BusBar(cv: TCanvas; busY, busL, busR, stemX, stemTo: Integer;
  c: TColor);
begin
  if busR < busL then
    Exit;
  FillBox(cv, Rect(busL, busY, busR + 1, busY + 1), c);
  if stemTo > busY + 1 then
  begin
    cv.Pen.Style := psSolid;
    cv.Pen.Mode := pmCopy;
    cv.Pen.Color := c;
    cv.Pen.Width := 1;
    cv.MoveTo(stemX, busY);
    cv.LineTo(stemX, stemTo);
  end;
end;

{ 从分发线竖直落到目标节点顶边，末端画箭头。 }
procedure BusDrop(cv: TCanvas; x, fromY, toY: Integer; c: TColor);
var
  tipPts: array[0..2] of TPoint;
begin
  if toY <= fromY + 4 then
    Exit;
  cv.Pen.Style := psSolid;
  cv.Pen.Mode := pmCopy;
  cv.Pen.Color := c;
  cv.Pen.Width := 1;
  cv.MoveTo(x, fromY);
  cv.LineTo(x, toY - 8);

  tipPts[0] := Point(x - 4, toY - 9);
  tipPts[1] := Point(x + 4, toY - 9);
  tipPts[2] := Point(x, toY);
  cv.Brush.Style := bsSolid;
  cv.Brush.Color := c;
  cv.Pen.Style := psSolid;
  cv.Pen.Color := c;
  cv.Polygon(tipPts);
  cv.Brush.Style := bsClear;
end;

{ 小箭头，画在 (x,y) 处指向下方。曲线终点用它收尾。 }
procedure DrawTip(cv: TCanvas; x, y: Integer; c: TColor);
var
  pts: array[0..2] of TPoint;
begin
  cv.Brush.Color := c;
  cv.Brush.Style := bsSolid;
  cv.Pen.Style := psClear;
  pts[0] := Point(x - 4, y - 6);
  pts[1] := Point(x + 4, y - 6);
  pts[2] := Point(x, y);
  cv.Polygon(pts);
  cv.Pen.Style := psSolid;
  cv.Brush.Style := bsClear;
end;

{ 连接线颜色：跟着源头节点的状态走。
  这样一眼能看出「哪一路卡住了，下游在等它」。 }
function LinkColorOf(st: TMemberState): TColor;
begin
  case st of
    msDone:    Result := MixColor(clBg, clOk, 70);
    msRunning: Result := MixColor(clBg, clAccent, 72);
    msFailed:  Result := MixColor(clBg, clErr, 70);
    msTimeout: Result := MixColor(clBg, clWarn, 70);
    msSkipped: Result := MixColor(clBg, clMuted, 65);
    else       Result := MixColor(clBg, clBorder2, 60);
  end;
end;

{ 取某个几何盒对应的成员状态。
  几何盒是按「阶段 + 顺序」收集的，和 FLog.Members 里的顺序一致
  （上面的收集循环就是照 Members 顺序走的），所以能按下标对应。 }
function StateAt(boxIdx: Integer; const log: TRunLog): TMemberState;
begin
  if (boxIdx >= 0) and (boxIdx < Length(log.Members)) then
    Result := log.Members[boxIdx].State
  else
    Result := msPending;
end;

{ 上一个阶段号。没有更小的就返回自己（调用方据此判断「是第一层」）。 }
function PrevPhase(const ph: TIntArr; p: Integer): Integer;
var
  i: Integer;
begin
  Result := p;
  for i := High(ph) downto 0 do
    if ph[i] < p then
      Exit(ph[i]);
end;

{ 竖直线 + 箭头。给「主理人 → 阶段 1」这种单链用。 }
procedure TFlowView.DrawArrow(cv: TCanvas; x, y1, y2: Integer; c: TColor);
begin
  VLine(cv, x, x, y2 - 5, c);
  DrawTip(cv, x, y2, c);
end;

function TFlowView.ContentHeight: Integer;
var
  i, k, perRow, y, nInRow, rowIdx, phase, phCount: Integer;
  ph: TIntArr;
  viewW: Integer;
begin
  if (not FHasLog) or (Length(FLog.Members) = 0) then
    Exit(50 + cHeadH + cPadY * 2);

  { 阶段集合（成员已按 phase 升序排好） }
  ph := nil;
  phCount := 0;
  for i := 0 to High(FLog.Members) do
    if (phCount = 0) or (ph[phCount - 1] <> FLog.Members[i].Phase) then
    begin
      SetLength(ph, phCount + 1);
      ph[phCount] := FLog.Members[i].Phase;
      Inc(phCount);
    end;

  { viewW 必须先算出来：这里原来漏了赋值，viewW 是 0，
    perRow 被夹成 1，于是每个节点各占一行 —— 高度算出来是实际的
    两倍多，界面下方一大片空白。 }
  if FRenderW > 0 then
    viewW := FRenderW
  else if FLastW > 0 then
    viewW := FLastW
  else
    viewW := ClientWidth;
  if viewW < 100 then
    viewW := 100;

  perRow := (viewW - 32) div (cNodeW + cNodeGapX);
  if perRow < 1 then
    perRow := 1;
  if perRow > 4 then
    perRow := 4;

  { 与 Paint 用同一套推进规则算总高。改一处必须同步改另一处。
    这里曾经用 cArrowLen + 10 当作层间距，而 Paint 用 cNodeGapY ——
    两处不一致时图画得出来但高度算少，底部会被裁掉。 }
  y := 50 + (cHeadH - 12) + 96;
  for k := 0 to phCount - 1 do
  begin
    phase := ph[k];
    Inc(y, 14);                       // 阶段标签
    rowIdx := 0;
    nInRow := 0;
    for i := 0 to High(FLog.Members) do
    begin
      if FLog.Members[i].Phase <> phase then
        Continue;
      if nInRow >= perRow then
      begin
        nInRow := 0;
        Inc(rowIdx);
      end;
      Inc(nInRow);
    end;
    Inc(y, (rowIdx + 1) * (cNodeH + cRowGapY) + cNodeGapY);
  end;
  { 汇总节点：顶边 + 节点高 - 6（与 Paint 里一致），再留 16 底部空隙 }
  Inc(y, 30 + 22 + cNodeH - 6 + 16);
  Result := y;
end;

function TFlowView.NeededHeight: Integer;
begin
  Result := ContentHeight;
end;

procedure TFlowView.Paint;
var
  cv: TCanvas;
  i, k, y, phase, perRow, nInRow, rowIdx, curX, arrowX, nPhases: Integer;
  ph: TIntArr;
  r, rr: TRect;
  title, sub, duty, teamTxt: string;
  ms: Integer;
  boxes: TNodeBoxArr;
  headBox: TRect;
  prevBottom, curTop: Integer;
  busY, sumY, sx, segL, segR, n_, intLink: Integer;
  layers: TLayerArr;
  chY, chL, chR, hx, tx, gapY, leadY: Integer;
  nSrc, nDst, srcIdx, dstIdx, nPhaseTotal, viewW: Integer;
  headX, headW, sumTopY: Integer;
  busCol: TColor;
  busL, busR, dstL, dstR, busTopY, busBotY, stemX: Integer;
  sinkRect, dummyR: TRect;
  layerOf: TIntArr;
  nLayers, cx: Integer;
  li: TLayer;
begin
  { FRenderCv 非 nil 时用外部画布（RenderTo），否则用控件自身画布。
    这样 Paint 的绘制代码只有一份，测试与导出都能复用。 }
  if FRenderCv <> nil then
    cv := FRenderCv
  else
    cv := Canvas;
  if FRenderW > 0 then
  begin
    viewW := FRenderW;
    FillBox(cv, Rect(0, 0, FRenderW, FRenderH), clBg);
  end
  else
  begin
    viewW := ClientWidth;
    FillBox(cv, ClientRect, clBg);
  end;

  { ---- 标题区：团队名 + 成员/阶段计数 ---- }
  cv.Brush.Style := bsClear;
  SetUiFont(cv.Font, 9, True);
  cv.Font.Color := clText;
  teamTxt := Tr('团队：', 'Team: ') + IfThenStr(FTeamName = '', '—', FTeamName);
  if FHasLog and (Length(FLog.Members) > 0) then
    teamTxt := teamTxt + Format(Tr('   ｜ %d 个子 AGENT · %d 个阶段',
      '   | %d agents · %d phases'), [Length(FLog.Members), PhaseCountOf]);
  cv.TextOut(16, 12, teamTxt);

  SetUiFont(cv.Font, 8);
  cv.Font.Color := clMuted;
  if FTask <> '' then
    cv.TextOut(16, 30, Tr('任务：', 'Task: ') + FTask);

  if not FHasLog then
  begin
    cv.Font.Color := clDim;
    SetUiFont(cv.Font, 9);
    cv.TextOut(16, 60, Tr('点「模拟运行」开始，这里会画出执行流程与分工。',
      'Press "Run" — the flow and division of labour will be drawn here.'));
    Exit;
  end;

  { ---- 主理人节点（水平居中） ---- }
  y := 50;
  headW := cNodeW + 60;
  headX := (viewW - headW) div 2;
  if headX < 8 then
    headX := 8;
  r := Rect(headX, y, headX + headW, y + cHeadH - 12);
  FillRound(cv, r, 6, clPanel3);
  StrokeRound(cv, r, 6, clAccent);
  cv.Brush.Style := bsClear;
  SetUiFont(cv.Font, 9, True);
  cv.Font.Color := clAccent;
  cv.TextOut(r.Left + 10, r.Top + 8, Tr('主理人（本会话）', 'Orchestrator (this chat)'));
  SetUiFont(cv.Font, 8);
  cv.Font.Color := clMuted;
  cv.TextOut(r.Left + 10, r.Top + 28,
    Tr('拆阶段 · 调度 · 中转原文 · 验收汇总', 'plan · dispatch · relay · aggregate'));

  { ---- 阶段集合 ---- }
  ph := nil;
  nPhases := 0;
  for i := 0 to High(FLog.Members) do
    if (nPhases = 0) or (ph[nPhases - 1] <> FLog.Members[i].Phase) then
    begin
      SetLength(ph, nPhases + 1);
      ph[nPhases] := FLog.Members[i].Phase;
      Inc(nPhases);
    end;

  if FRenderW > 0 then
    perRow := (FRenderW - 32) div (cNodeW + cNodeGapX)
  else
    perRow := (ClientWidth - 32) div (cNodeW + cNodeGapX);
  if perRow < 1 then
    perRow := 1;
  if perRow > 4 then
    perRow := 4;

  { ---- 第一趟：算每个节点的位置，先不画 ----
    连线要压在节点下面，所以必须先把所有位置定下来再画线。
    以前边算边画，只能画一条主干竖线，接不了「多对多」。 }
  boxes := nil;
  headBox := r;
  y := r.Bottom + 96;
  arrowX := 16 + (cNodeW + 60) div 2;

  if FRenderW > 0 then
    perRow := (FRenderW - 32) div (cNodeW + cNodeGapX)
  else
    perRow := (ClientWidth - 32) div (cNodeW + cNodeGapX);
  if perRow < 1 then
    perRow := 1;
  if perRow > 4 then
    perRow := 4;

  for k := 0 to nPhases - 1 do
  begin
    phase := ph[k];
    nInRow := 0;
    for i := 0 to High(FLog.Members) do
      if FLog.Members[i].Phase = phase then
        Inc(nInRow);
    Inc(y, 14);                      // 阶段标签占高

    { 本阶段成员总数，用来把每行居中 }
    nPhaseTotal := 0;
    for i := 0 to High(FLog.Members) do
      if FLog.Members[i].Phase = phase then
        Inc(nPhaseTotal);

    nInRow := 0;
    rowIdx := 0;
    curX := RowStartX(0, nPhaseTotal, perRow, viewW);
    for i := 0 to High(FLog.Members) do
    begin      if FLog.Members[i].Phase <> phase then
        Continue;
      if nInRow >= perRow then
      begin
        nInRow := 0;
        Inc(rowIdx);
        curX := RowStartX(rowIdx, nPhaseTotal, perRow, viewW);
      end;
      rr := Rect(curX, y + rowIdx * (cNodeH + cRowGapY),
        curX + cNodeW, y + rowIdx * (cNodeH + cRowGapY) + cNodeH);
      SetLength(boxes, Length(boxes) + 1);
      boxes[High(boxes)].R := rr;
      boxes[High(boxes)].Phase := phase;
      Inc(curX, cNodeW + cNodeGapX);
      Inc(nInRow);
    end;

    Inc(y, (rowIdx + 1) * (cNodeH + cRowGapY) + cNodeGapY);
  end;

  { 汇总节点的位置在第一趟就定下来 —— 连线要用它，画节点也要用它，
    两处必须用同一个值。原来连线时引用 curTop，而 curTop 要到连线
    循环末尾才赋值，拿到的是上一阶段的值，线就断在半空了。 }
  if Length(boxes) > 0 then
  begin
    sumTopY := 0;
    for i := 0 to High(boxes) do
      if boxes[i].R.Bottom > sumTopY then
        sumTopY := boxes[i].R.Bottom;
    sumTopY := sumTopY + 96;            { 与最后一行留 44 的空隙 }
    sinkRect := Rect(headX, sumTopY, headX + headW, sumTopY + cNodeH - 6);
  FLastSink := sinkRect;
  end
  else
    sinkRect := Rect(headX, y, headX + headW, y + cNodeH - 6);

  { 把几何存一份给测试查（NodeRectAt） }
  SetLength(FBoxes, Length(boxes));
  for i := 0 to High(boxes) do
    FBoxes[i] := boxes[i].R;

  { ---- 第二趟：画连接线（逐行链式，S 形曲线） ----

    连线规则：**行与行**依次相连，不是阶段与阶段直接连。

    为什么按行而不是按阶段：一个阶段人多时会折成多行（7 个分析师
    排成 4+3）。若让主理人直接连第二行的节点，线会从第一行的节点
    身上穿过去 —— 实测就是这个毛病，图上出现几根贯穿全图的长竖线。
    按行连之后每层只跨一个行间距，永远不会穿模：

        主理人 → 第 1 行 → 第 2 行 → … → 最后一行 → 汇总

    这也不丢信息：同阶段的两行连起来表示「它们是一批的」，
    下一阶段的输入就是这一批的全部结论，语义正确。

    曲线走法：源底边竖向引导 10% → S 形贝塞尔 → 竖直进入目标顶边。
    起点沿底边按目标数错开、终点按源数错开，多条线不会叠成一根。 }
  cv.Pen.Width := 1;

  nLayers := 0;
  SetLength(layers, 0);
  for i := 0 to High(boxes) do
  begin
    k := -1;
    for n_ := 0 to nLayers - 1 do
      if layers[n_].Top = boxes[i].R.Top then
      begin
        k := n_;
        Break;
      end;
    if k < 0 then
    begin
      SetLength(layers, nLayers + 1);
      k := nLayers;
      layers[k].Top := boxes[i].R.Top;
      layers[k].Bottom := boxes[i].R.Bottom;
      layers[k].L := boxes[i].R.Left;
      layers[k].R := boxes[i].R.Right;
      Inc(nLayers);
    end
    else
    begin
      if boxes[i].R.Bottom > layers[k].Bottom then
        layers[k].Bottom := boxes[i].R.Bottom;
      if boxes[i].R.Left < layers[k].L then
        layers[k].L := boxes[i].R.Left;
      if boxes[i].R.Right > layers[k].R then
        layers[k].R := boxes[i].R.Right;
    end;
  end;
  for n_ := 0 to nLayers - 2 do
    for k := n_ + 1 to nLayers - 1 do
      if layers[k].Top < layers[n_].Top then
      begin
        li := layers[n_]; layers[n_] := layers[k]; layers[k] := li;
      end;

  SetLength(layerOf, Length(boxes));
  for i := 0 to High(boxes) do
  begin
    layerOf[i] := 0;
    for n_ := 0 to nLayers - 1 do
      if layers[n_].Top = boxes[i].R.Top then
      begin
        layerOf[i] := n_;
        Break;
      end;
  end;

  SetLength(FLastLayers, nLayers);
  for n_ := 0 to nLayers - 1 do
    FLastLayers[n_] := layers[n_];
  FLastTrunkX := 0;

  { 相邻两行之间逐对全连接 }
  for n_ := 0 to nLayers - 2 do
  begin
    nSrc := 0;
    nDst := 0;
    for i := 0 to High(boxes) do
    begin
      if layerOf[i] = n_ then Inc(nSrc);
      if layerOf[i] = n_ + 1 then Inc(nDst);
    end;
    if (nSrc = 0) or (nDst = 0) then
      Continue;

    { 汇流排：本层全部汇到一条横线，再从中心分发到下一层。
      原来是逐对全连接（4×3 = 12 条），必然全部交叉、图上一团乱。 }
    busCol := LinkColorOf(WorstStateOf(n_, FLog, boxes, layerOf));
    busL := MaxInt;
    busR := -MaxInt;
    for i := 0 to High(boxes) do
      if layerOf[i] = n_ then
      begin
        cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
        if cx < busL then busL := cx;
        if cx > busR then busR := cx;
      end;
    dstL := MaxInt;
    dstR := -MaxInt;
    for i := 0 to High(boxes) do
      if layerOf[i] = n_ + 1 then
      begin
        cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
        if cx < dstL then dstL := cx;
        if cx > dstR then dstR := cx;
      end;

    gapY := layers[n_ + 1].Top - layers[n_].Bottom;
    busTopY := layers[n_].Bottom + gapY div 3;
    busBotY := layers[n_].Bottom + (gapY * 2) div 3;

    for i := 0 to High(boxes) do
      if layerOf[i] = n_ then
      begin
        cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
        BusLink(cv, cx, boxes[i].R.Bottom, busTopY,
          LinkColorOf(StateAt(i, FLog)));
      end;

    stemX := (busL + busR + dstL + dstR) div 4;
    BusBar(cv, busTopY, busL, busR, stemX, busBotY, busCol);
    if dstR >= dstL then
      FillBox(cv, Rect(dstL, busBotY, dstR + 1, busBotY + 1), busCol);

    for i := 0 to High(boxes) do
      if layerOf[i] = n_ + 1 then
      begin
        cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
        BusDrop(cv, cx, busBotY, boxes[i].R.Top - 4, busCol);
      end;
  end;

  { 主理人 -> 第一行 }
  if nLayers > 0 then
  begin
    nDst := 0;
    for i := 0 to High(boxes) do
      if layerOf[i] = 0 then Inc(nDst);
    if nDst > 0 then
    begin
      dstL := MaxInt;
      dstR := -MaxInt;
      for i := 0 to High(boxes) do
        if layerOf[i] = 0 then
        begin
          cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
          if cx < dstL then dstL := cx;
          if cx > dstR then dstR := cx;
        end;
      hx := (headBox.Left + headBox.Right) div 2;
      busBotY := headBox.Bottom +
        (layers[0].Top - headBox.Bottom) div 2;
      FillBox(cv, Rect(dstL, busBotY, dstR + 1, busBotY + 1),
        LinkColorOf(msRunning));
      BusLink(cv, hx, headBox.Bottom, busBotY, LinkColorOf(msRunning));
      for i := 0 to High(boxes) do
        if layerOf[i] = 0 then
        begin
          cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
          BusDrop(cv, cx, busBotY, boxes[i].R.Top - 4,
            LinkColorOf(msRunning));
        end;
    end;
  end;

  { 最后一行 -> 汇总节点。

    先把汇总节点的顶边算出来，再画线 —— 原来 sumTopY 引用 curTop，
    而 curTop 要到循环末尾才赋值，实际用的是上一阶段的值，
    于是线画到半空就停了，和节点之间留一段空隙。 }
  if nLayers > 0 then
  begin
    sumY := sinkRect.Top;
    nSrc := 0;
    for i := 0 to High(boxes) do
      if layerOf[i] = nLayers - 1 then Inc(nSrc);
    if nSrc > 0 then
    begin
      busCol := LinkColorOf(WorstStateOf(nLayers - 1, FLog, boxes, layerOf));
      busL := MaxInt;
      busR := -MaxInt;
      for i := 0 to High(boxes) do
        if layerOf[i] = nLayers - 1 then
        begin
          cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
          if cx < busL then busL := cx;
          if cx > busR then busR := cx;
        end;
      gapY := sinkRect.Top - layers[nLayers - 1].Bottom;
      busTopY := layers[nLayers - 1].Bottom + gapY div 3;
      busBotY := layers[nLayers - 1].Bottom + (gapY * 2) div 3;

      for i := 0 to High(boxes) do
        if layerOf[i] = nLayers - 1 then
        begin
          cx := (boxes[i].R.Left + boxes[i].R.Right) div 2;
          BusLink(cv, cx, boxes[i].R.Bottom, busTopY,
            LinkColorOf(StateAt(i, FLog)));
        end;

      stemX := (headBox.Left + headBox.Right) div 2;
      BusBar(cv, busTopY, busL, busR, stemX, busBotY, busCol);
      FillBox(cv, Rect(stemX, busBotY, stemX + 1, busBotY + 1), busCol);
      BusDrop(cv, stemX, busBotY, sinkRect.Top - 4, busCol);
    end;
  end
  else
    curTop := y;

  y := curTop;

  { ---- 第三趟：画阶段标签与节点 ----
    节点最后画，盖住连线的根部，边缘才干净。 }
  y := headBox.Bottom + 96;
  for k := 0 to nPhases - 1 do
  begin
    phase := ph[k];
    cv.Brush.Style := bsClear;
    SetUiFont(cv.Font, 8, True);
    cv.Font.Color := clDim;
    nInRow := 0;
    for i := 0 to High(FLog.Members) do
      if FLog.Members[i].Phase = phase then
        Inc(nInRow);
    if nInRow > 1 then
      cv.TextOut(16, y, Format(Tr('阶段 %d（%d 个成员并行）', 'Phase %d (%d in parallel)'),
        [phase, nInRow]))
    else
      cv.TextOut(16, y, Format(Tr('阶段 %d（串行）', 'Phase %d (serial)'), [phase]));
    Inc(y, 14);

    { 与第一趟（算几何）用同一套居中规则，否则画出来的位置和记下来的
      boxes 对不上，连线会接到错误的地方。 }
    nPhaseTotal := 0;
    for i := 0 to High(FLog.Members) do
      if FLog.Members[i].Phase = phase then
        Inc(nPhaseTotal);

    nInRow := 0;
    rowIdx := 0;
    curX := RowStartX(0, nPhaseTotal, perRow, viewW);
    for i := 0 to High(FLog.Members) do
    begin
      if FLog.Members[i].Phase <> phase then
        Continue;
      if nInRow >= perRow then
      begin
        nInRow := 0;
        Inc(rowIdx);
        curX := RowStartX(rowIdx, nPhaseTotal, perRow, viewW);
      end;

      title := FLog.Members[i].Name;
      duty := '';
      if FStore <> nil then
        duty := TrimU(FStore.ExpertBriefOf(FLog.Members[i].ID));

      if FLog.Members[i].State = msDone then
        sub := Format(Tr('完成 · %d 字 · %s', 'done · %d chars · %s'),
          [FLog.Members[i].Chars, ShortDur(FLog.Members[i].ElapsedMs / 1000)])
      else if FLog.Members[i].State = msRunning then
      begin
        ms := FLog.Members[i].ElapsedMs;
        if (FLog.Members[i].StartedAt > 0) and (not FLog.Simulated) then
          ms := Round((Now - FLog.Members[i].StartedAt) * MSecsPerDay);
        if ms < 0 then
          ms := 0;
        sub := Format(Tr('运行中 · %s', 'running · %s'), [ShortDur(ms / 1000)]);
      end
      else if FLog.Members[i].State = msFailed then
        sub := Tr('失败', 'failed')
      else if FLog.Members[i].State = msSkipped then
        sub := Tr('已跳过（阶段门）', 'skipped (gate)')
      else if FLog.Members[i].State = msTimeout then
        sub := Tr('超时', 'timeout')
      else
        sub := Tr('等待', 'waiting');

      rr := Rect(curX, y + rowIdx * (cNodeH + cRowGapY),
        curX + cNodeW, y + rowIdx * (cNodeH + cRowGapY) + cNodeH);
      DrawNode(cv, rr, FLog.Members[i].State, title, duty, sub);
      Inc(curX, cNodeW + cNodeGapX);
      Inc(nInRow);
    end;

    Inc(y, (rowIdx + 1) * (cNodeH + cRowGapY) + cNodeGapY);
  end;

  y := curTop;

  { ---- 汇总节点 ----
    位置直接用第一趟算好的 sinkRect —— 连线接的也是它的 Top，
    两处必须是同一个值，否则线会断在节点上方。 }
  rr := sinkRect;
  if FDone then
  begin
    FillRound(cv, rr, 6, MixColor(clAccent, clBg, 84));
    StrokeRound(cv, rr, 6, clAccent);
  end
  else
  begin
    FillRound(cv, rr, 6, clPanel2);
    StrokeRound(cv, rr, 6, clBorder2);
  end;
  cv.Brush.Style := bsClear;
  SetUiFont(cv.Font, 9, FDone);
  if FDone then
    cv.Font.Color := clAccent
  else
    cv.Font.Color := clDim;
  cv.TextOut(rr.Left + 10, rr.Top + 8,
    Tr('汇总（四段式 digest）', 'Digest (4 sections)'));
  SetUiFont(cv.Font, 8);
  cv.Font.Color := clMuted;
  if FDone then
    cv.TextOut(rr.Left + 10, rr.Top + 28, Tr('已完成，见下方汇总面板', 'done — see the Digest panel'))
  else
    cv.TextOut(rr.Left + 10, rr.Top + 28, Tr('等待各阶段完成', 'waiting for phases'));
end;

{ ============================ TFlowTimeline ============================ }

constructor TFlowTimeline.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  ControlStyle := ControlStyle + [csOpaque];
  DoubleBuffered := True;
  FEvents := nil;
  FScrollTop := 0;
  ParentColor := False;
  Color := clPanel2;
  OnMouseWheel := @DoWheel;
end;

function TFlowTimeline.LineHeight: Integer;
begin
  Canvas.Font.Assign(Font);
  Result := Canvas.TextHeight('国Ag') + 3;
end;

function TFlowTimeline.VisibleRows: Integer;
var
  lh: Integer;
begin
  lh := LineHeight;
  if lh <= 0 then
    Exit(0);
  Result := ClientHeight div lh;
end;

procedure TFlowTimeline.Clear;
begin
  FEvents := nil;
  FScrollTop := 0;
  Invalidate;
end;

procedure TFlowTimeline.Add(const ev: TRunEvent);
begin
  SetLength(FEvents, Length(FEvents) + 1);
  FEvents[High(FEvents)] := ev;
  ScrollToEnd;
end;

procedure TFlowTimeline.ScrollToEnd;
var
  maxTop: Integer;
begin
  maxTop := Length(FEvents) - VisibleRows;
  if maxTop < 0 then
    maxTop := 0;
  FScrollTop := maxTop;
  Invalidate;
end;

procedure TFlowTimeline.DoWheel(Sender: TObject; Shift: TShiftState;
  WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
var
  maxTop: Integer;
begin
  maxTop := Length(FEvents) - VisibleRows;
  if maxTop < 0 then
    maxTop := 0;
  if WheelDelta > 0 then
    Dec(FScrollTop, 3)
  else
    Inc(FScrollTop, 3);
  if FScrollTop < 0 then
    FScrollTop := 0;
  if FScrollTop > maxTop then
    FScrollTop := maxTop;
  Invalidate;
  Handled := True;
end;

procedure TFlowTimeline.Paint;
var
  cv: TCanvas;
  i, y, lh, last, tw: Integer;
  txt, ts: string;
begin
  cv := Canvas;
  FillBox(cv, ClientRect, clPanel2);
  lh := LineHeight;
  if lh <= 0 then
    Exit;

  last := FScrollTop + VisibleRows;
  if last > Length(FEvents) then
    last := Length(FEvents);

  for i := FScrollTop to last - 1 do
  begin
    y := (i - FScrollTop) * lh;

    { 时间戳列用固定像素宽 68，不调 TextWidth 判宽 ——
      这个自绘控件里 TextWidth 返回偏大，会把文字挤成 0 宽只剩时间戳。 }
    SetMonoFont(cv.Font, 8);
    cv.Font.Color := clMuted;
    ts := Format('+%d.%ds', [FEvents[i].ElapsedMs div 1000,
      (FEvents[i].ElapsedMs mod 1000) div 100]);
    cv.TextOut(6, y, ts);
    tw := 68;

    SetUiFont(cv.Font, 8);
    cv.Font.Color := StepColorOf(FEvents[i].Kind);
    txt := FEvents[i].Text;
    cv.TextOut(tw, y, txt);
  end;

  if Length(FEvents) = 0 then
  begin
    SetUiFont(cv.Font, 8);
    cv.Font.Color := clDim;
    cv.TextOut(6, 4, Tr('（还没有事件）', '(no events yet)'));
  end;
end;

function StepColorOf(k: TRunStepKind): TColor;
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

end.