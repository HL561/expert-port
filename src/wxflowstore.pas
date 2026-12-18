{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxflowstore;
{ 流程图状态的持久化。

  为什么单独存一份：一次 dispatch_tasks 可能跨好几条消息，流程图不属于
  任何单条消息 —— 挂在 TMessage 上会错位。所以按会话另存 flow.json，
  回放历史时再把它们补成图块追加到末尾（用户要的是「能看到那次分工」，
  不要求和原始位置逐像素一致）。

  为什么要存：RenderHistory 以前只认文字和图片，重启后历史里那次团队的
  分工过程就彻底消失，只剩一句「我并行派了 4 路」。

  为什么不依赖 wxteamflow：那个单元要 LCL（TTeamFlow 是控件），
  而读写配置不该把 GUI 拖进来 —— 命令行工具和小测试也要能用。

  状态存成整数（与 wxteamflow.TFlowState 的 Ord 值一致），不在这里
  另立一套枚举：两处各定义一份会导致类型不兼容，赋值时报
  Incompatible types。调用方按自己的枚举转换。

  格式（flow.json，数组，按时间顺序）：
    [
      { "at": "2026-12-10T15:26:52",
        "title": "团队任务监控",
        "group": "任务组（4 个子 AGENT 并行）",
        "sink": "汇总", "sink_sub": "等全部返回后合并", "sink_state": 2,
        "note": "",
        "nodes": [ {"id":"senior-dev","title":"...","sub":"...","state":2,"badge":""} ],
        "links": [ {"from":0,"to":-1} ] }
    ] }
{$mode objfpc}{$H+}{$codepage utf8}

interface

uses
  SysUtils, Classes, fpjson,
  wxutil, wxjson;

const
  { 状态的整数取值。跟 wxteamflow.TFlowState 的顺序严格一致，
    改任何一边都要同步改另一边（有单测盯着）。 }
  cFlowStatePending = 0;
  cFlowStateRunning = 1;
  cFlowStateDone    = 2;
  cFlowStateFailed  = 3;
  cFlowStateTimeout = 4;
  cFlowStateSkipped = 5;

type
  TFlowNodeRec = record
    ID: string;
    Title: string;
    Sub: string;
    State: Integer;
    Badge: string;
    { 该成员跑了多久。回放时直接显示，不用（也不能）现算 ——
      当时起跑的时刻早就过去了。0 = 未记录（老会话没有这个字段）。 }
    ElapsedMs: Integer;
  end;
  TFlowNodeRecArr = array of TFlowNodeRec;

  TFlowLinkRec = record
    FromIdx: Integer;
    ToIdx: Integer;
  end;
  TFlowLinkRecArr = array of TFlowLinkRec;

  { 一张图的完整快照。与 wxteamflow.SetGraph 的参数一一对应。 }
  TFlowSnapshot = record
    At: TDateTime;
    Title: string;
    GroupTitle: string;
    SinkTitle: string;
    SinkSub: string;
    SinkState: Integer;
    FootNote: string;
    { 整轮总耗时。同上，回放时直接显示。 }
    SinkElapsedMs: Integer;
    Nodes: TFlowNodeRecArr;
    Links: TFlowLinkRecArr;
  end;
  TFlowSnapshotArr = array of TFlowSnapshot;

function NewFlowSnapshot: TFlowSnapshot;
function FlowSnapToJSON(const s: TFlowSnapshot): TJSONObject;
function FlowSnapFromJSON(o: TJSONObject): TFlowSnapshot;
function FlowSnapsToText(const arr: TFlowSnapshotArr): string;
function FlowSnapsFromText(const txt: string): TFlowSnapshotArr;

implementation

{ 认不出的状态值一律当 pending：配置文件被手改坏了不该让整个回放挂掉 }
function ClampState(i: Integer): Integer;
begin
  if (i < cFlowStatePending) or (i > cFlowStateSkipped) then
    Result := cFlowStatePending
  else
    Result := i;
end;

function NewFlowSnapshot: TFlowSnapshot;
begin
  Result.At := Now;
  Result.Title := '';
  Result.GroupTitle := '';
  Result.SinkTitle := '';
  Result.SinkSub := '';
  Result.SinkState := cFlowStatePending;
  Result.FootNote := '';
  SetLength(Result.Nodes, 0);
  SetLength(Result.Links, 0);
end;

function FlowSnapToJSON(const s: TFlowSnapshot): TJSONObject;
var
  na, la: TJSONArray;
  i: Integer;
  n: TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('at', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', s.At));
  if s.Title <> '' then
    Result.Add('title', s.Title);
  if s.GroupTitle <> '' then
    Result.Add('group', s.GroupTitle);
  if s.SinkTitle <> '' then
    Result.Add('sink', s.SinkTitle);
  if s.SinkSub <> '' then
    Result.Add('sink_sub', s.SinkSub);
  if s.SinkState <> cFlowStatePending then
    Result.Add('sink_state', s.SinkState);
  if s.FootNote <> '' then
    Result.Add('note', s.FootNote);
  if s.SinkElapsedMs > 0 then
    Result.Add('total_ms', s.SinkElapsedMs);

  na := TJSONArray.Create;
  for i := 0 to High(s.Nodes) do
  begin
    n := TJSONObject.Create;
    n.Add('id', s.Nodes[i].ID);
    if s.Nodes[i].Title <> '' then
      n.Add('title', s.Nodes[i].Title);
    if s.Nodes[i].Sub <> '' then
      n.Add('sub', s.Nodes[i].Sub);
    if s.Nodes[i].State <> cFlowStatePending then
      n.Add('state', s.Nodes[i].State);
    if s.Nodes[i].Badge <> '' then
      n.Add('badge', s.Nodes[i].Badge);
    if s.Nodes[i].ElapsedMs > 0 then
      n.Add('ms', s.Nodes[i].ElapsedMs);
    na.Add(n);
  end;
  Result.Add('nodes', na);

  { 没有显式连线就是「每人连到汇总」（wxteamflow 的默认行为），不用存 }
  if Length(s.Links) > 0 then
  begin
    la := TJSONArray.Create;
    for i := 0 to High(s.Links) do
    begin
      n := TJSONObject.Create;
      n.Add('from', s.Links[i].FromIdx);
      n.Add('to', s.Links[i].ToIdx);
      la.Add(n);
    end;
    Result.Add('links', la);
  end;
end;

function FlowSnapFromJSON(o: TJSONObject): TFlowSnapshot;
var
  na, la: TJSONArray;
  i: Integer;
  n: TJSONObject;
  d: TJSONData;
  s: string;
begin
  Result := NewFlowSnapshot;
  if o = nil then
    Exit;
  s := JStr(o, 'at');
  if s <> '' then
  begin
    { 解析失败就用 Now，别让一条坏记录毁掉整个历史 }
    if not TryStrToDateTime(StringReplace(s, 'T', ' ', [rfReplaceAll]), Result.At) then
      Result.At := Now;
  end;
  Result.Title := JStr(o, 'title');
  Result.GroupTitle := JStr(o, 'group');
  Result.SinkTitle := JStr(o, 'sink');
  Result.SinkSub := JStr(o, 'sink_sub');
  Result.FootNote := JStr(o, 'note');
  d := o.Find('sink_state');
  if d <> nil then
    Result.SinkState := ClampState(d.AsInteger);
  d := o.Find('total_ms');
  if d <> nil then
    Result.SinkElapsedMs := d.AsInteger;

  d := o.Find('nodes');
  if (d <> nil) and (d.JSONType = jtArray) then
  begin
    na := TJSONArray(d);
    SetLength(Result.Nodes, na.Count);
    for i := 0 to na.Count - 1 do
    begin
      Result.Nodes[i] := Default(TFlowNodeRec);
      if na.Items[i].JSONType <> jtObject then
        Continue;
      n := TJSONObject(na.Items[i]);
      Result.Nodes[i].ID := JStr(n, 'id');
      Result.Nodes[i].Title := JStr(n, 'title');
      Result.Nodes[i].Sub := JStr(n, 'sub');
      Result.Nodes[i].Badge := JStr(n, 'badge');
      d := n.Find('ms');
      if d <> nil then
        Result.Nodes[i].ElapsedMs := d.AsInteger;
      d := n.Find('state');
      if d <> nil then
        Result.Nodes[i].State := ClampState(d.AsInteger);
    end;
  end;

  d := o.Find('links');
  if (d <> nil) and (d.JSONType = jtArray) then
  begin
    la := TJSONArray(d);
    SetLength(Result.Links, la.Count);
    for i := 0 to la.Count - 1 do
    begin
      Result.Links[i] := Default(TFlowLinkRec);
      if la.Items[i].JSONType <> jtObject then
        Continue;
      n := TJSONObject(la.Items[i]);
      Result.Links[i].FromIdx := n.Get('from', -1);
      Result.Links[i].ToIdx := n.Get('to', -1);
    end;
  end;
end;

function FlowSnapsToText(const arr: TFlowSnapshotArr): string;
var
  a: TJSONArray;
  i: Integer;
begin
  a := TJSONArray.Create;
  try
    for i := 0 to High(arr) do
      a.Add(FlowSnapToJSON(arr[i]));
    Result := PrettyJSON(a);
  finally
    a.Free;
  end;
end;

function FlowSnapsFromText(const txt: string): TFlowSnapshotArr;
var
  d: TJSONData;
  a: TJSONArray;
  i: Integer;
begin
  SetLength(Result, 0);
  if TrimU(txt) = '' then
    Exit;
  d := JSONTryParse(txt);
  if d = nil then
    Exit;
  try
    if d.JSONType <> jtArray then
      Exit;
    a := TJSONArray(d);
    SetLength(Result, a.Count);
    for i := 0 to a.Count - 1 do
    begin
      if a.Items[i].JSONType = jtObject then
        Result[i] := FlowSnapFromJSON(TJSONObject(a.Items[i]))
      else
        Result[i] := NewFlowSnapshot;
    end;
  finally
    d.Free;
  end;
end;

end.