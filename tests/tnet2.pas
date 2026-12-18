program tnet2;
{ 复现 ta-quick-scan 的并发失败。

  已知：
    · 单线程 WinINet 调该接口 0.3 秒拿到 401（网络是通的）
    · 程序跑团队时 7 个成员并发，294 秒后同时报 12002/12029

  怀疑：WinINet 对同一个服务器有并发连接数限制（默认 2），
  7 个成员同时请求 -> 5 个在栈内部排队 -> 排队时间超过连接超时 -> 12002。

  这个测试用 N 个线程同时打同一个接口，看多线程下会不会失败。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Classes,
  wxutil, wxhttp;

const
  cURL = 'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1/models';

type
  TWorker = class(TThread)
  private
    FIdx: Integer;
    FStatus: Integer;
    FError: string;
    FMs: Int64;
  protected
    procedure Execute; override;
  public
    property Idx: Integer read FIdx write FIdx;
    property Status: Integer read FStatus;
    property ErrMsg: string read FError;
    property ElapsedMs: Int64 read FMs;
  end;

procedure TWorker.Execute;
var
  r: THttpOutcome;
  t0: QWord;
begin
  t0 := GetTickCount64;
  try
    r := HttpGetText(cURL);
    FStatus := r.Status;
    FError := r.Error;
  except
    on E: Exception do
      FError := E.ClassName + ': ' + E.Message;
  end;
  FMs := Int64(GetTickCount64) - Int64(t0);
end;

var
  workers: array of TWorker;
  i, n, okCnt, failCnt: Integer;
  t0: QWord;
  totalMs: Int64;

begin
  DefaultSystemCodePage := CP_UTF8;

  n := StrToIntDef(ParamStr(1), 7);
  Writeln(Format('== 开 %d 个线程同时请求', [n]));
  Writeln('  URL: ', cURL);
  Writeln;

  SetLength(workers, n);
  t0 := GetTickCount64;
  for i := 0 to n - 1 do
  begin
    workers[i] := TWorker.Create(True);
    workers[i].Idx := i;
    workers[i].FreeOnTerminate := False;
    workers[i].Start;
  end;
  for i := 0 to n - 1 do
    workers[i].WaitFor;

  totalMs := Int64(GetTickCount64) - Int64(t0);

  okCnt := 0;
  failCnt := 0;
  Writeln('  #  耗时       状态  错误');
  Writeln('  -  ---------  -----  ----');
  for i := 0 to n - 1 do
  begin
    Write(Format('  %d  %7d ms  %5d  ', [i, workers[i].ElapsedMs, workers[i].Status]));
    if workers[i].ErrMsg = '' then
    begin
      Writeln('(无)');
      if workers[i].Status > 0 then
        Inc(okCnt)
      else
        Inc(failCnt);
    end
    else
    begin
      Writeln(workers[i].ErrMsg);
      Inc(failCnt);
    end;
  end;

  Writeln;
  Writeln(Format('  总耗时 %d ms   成功 %d   失败 %d', [totalMs, okCnt, failCnt]));

  for i := 0 to n - 1 do
    workers[i].Free;

  Writeln;
  if failCnt = 0 then
    Writeln('RESULT: 全部成功（并发不是问题）')
  else
    Writeln(Format('RESULT: %d 个失败 —— 并发确实是问题', [failCnt]));
end.
