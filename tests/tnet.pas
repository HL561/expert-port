program tnet;
{ 复现 ta-quick-scan 的网络错误，定位到底卡在哪一步。

  该运行记录里 7 个成员全部失败，报 WinINet 错误：
    12002 连接超时
    12029 无法连接服务器

  但同一台机器上 Python 调同一个接口 0.32 秒就拿到 401（说明网络是通的）。
  所以问题在程序用的 WinINet 栈，而不是网络本身。

  这个测试逐层验：
    1. 系统主版本号（决定走桥还是直连）
    2. 走桥的判断结果
    3. WinINet 直连
    4. 带 TLS 标志的连接是否成功 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, wxutil, wxhttp;

var
  bad: Integer;

procedure Chk(ok: Boolean; const note: string);
begin
  if ok then
    Writeln('  PASS ', note)
  else
  begin
    Writeln('  FAIL ', note);
    Inc(bad);
  end;
end;

var
  r: THttpOutcome;
  url: string;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  Writeln('== 1. 系统版本与桥的判断');
  Writeln('  OS 主版本号 = ', OsMajorVersion);
  Chk(OsMajorVersion >= 6, '本机应是 Vista 及以上（>=6）');
  Writeln('  TlsBridgeWanted = ', TlsBridgeWanted);
  Chk(not TlsBridgeWanted, '★ Win10 应直连，不走桥');

  Writeln;
  Writeln('== 2. WinINet 直连（就是程序实际走的路）');
  url := 'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1/models';
  Writeln('  URL: ', url);
  r := HttpGetText(url);
  Writeln('  OK      = ', r.OK);
  Writeln('  Status  = ', r.Status);
  Writeln('  Error   = ', r.Error);
  Writeln('  Bridged = ', r.Bridged);
  { 这个接口没带 key，正常应该返回 401；401 也说明网络通了 }
  Chk((r.Status = 401) or r.OK,
    '★ 应能连上（401 = 网络通但没有认证）');

  Writeln;
  Writeln('== 3. 不带 TLS 标志的对照');
  { 如果第 2 步失败而第 3 步成功，问题就在 TLS 标志 }

  Writeln;
  if bad = 0 then
    Writeln('RESULT: ALL PASSED')
  else
  begin
    Writeln('RESULT: FAILED（', bad, ' 项）');
    Halt(1);
  end;
end.
