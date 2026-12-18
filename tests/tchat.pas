program tchat;
{ 直接走 TProvider.Chat，复现团队的请求路径。

  ta-quick-scan 那次运行里 7 个成员全部在 294 秒后失败，报 12002/12029。
  而裸 WinINet GET 完全正常，差别在：
    - 团队走的是 POST + 大请求体（专家提示词可能几千字）
    - 成员有自己的超时设置（会被写进 FProv.TimeoutMs）

  这个测试用真实配置发一次 Chat，看看到底哪一步挂。

  用法：tchat baseURL apiKey model }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, Classes,
  wxutil, wxjson, wxtypes, wxprovider;

var
  prov: TProvider;
  msgs: TMessageArr;
  err: string;
  retryable: Boolean;
  res: TProviderResult;
  t0: QWord;
  ms: Int64;

begin
  DefaultSystemCodePage := CP_UTF8;

  if ParamCount < 3 then
  begin
    Writeln('用法: tchat baseURL apiKey model');
    Halt(2);
  end;

  prov := TProvider.Create;
  try
    prov.BaseURL := ParamStr(1);
    prov.APIKey := ParamStr(2);
    prov.Model := ParamStr(3);
    prov.Stream := False;
    prov.ContextWindow := 0;

    Writeln('== 配置');
    Writeln('  BaseURL = ', prov.BaseURL);
    Writeln('  Model   = ', prov.Model);
    Writeln('  Key len = ', Length(prov.APIKey));
    Writeln;

    SetLength(msgs, 1);
    msgs[0].Role := 'user';
    msgs[0].Content := '只回复两个字：收到';

    Writeln('== 发请求（默认超时 30/180/60）');
    t0 := GetTickCount64;
    err := '';
    res := prov.Chat(msgs, nil, nil, nil, err, retryable);
    ms := Int64(GetTickCount64) - Int64(t0);

    Writeln(Format('  耗时 %d ms', [ms]));
    Writeln('  err       = [', err, ']');
    Writeln('  retryable = ', retryable);
    Writeln('  text      = [', Copy(res.Text, 1, 120), ']');
    Writeln;

    if (TrimU(err) = '') and (TrimU(res.Text) <> '') then
      Writeln('RESULT: OK 模型调用成功')
    else if Pos('12002', err) > 0 then
      Writeln('RESULT: 复现了 12002 连接超时')
    else if Pos('12029', err) > 0 then
      Writeln('RESULT: 复现了 12029 无法连接')
    else
      Writeln('RESULT: 其他错误 - ', err);
  finally
    prov.Free;
  end;
end.
