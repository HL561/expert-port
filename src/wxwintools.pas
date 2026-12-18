{ Copyright (c) 2026 WZXP
  SPDX-License-Identifier: MIT
  Licensed under the MIT License; see the LICENSE file at the repository root. }

unit wxwintools;
{ 不经过 cmd 的 Windows 原生工具实现。
   - RunCapture：CreateProcess + 管道，带超时、隐藏窗口、GBK→UTF-8
   - ProcList：Toolhelp 快照 + 工作集，按内存降序
   - RegRead：RegEnumKey/Value，支持深度展开
   - DiskUsage：盘符容量 + 目录递归占用
   - Sniff：判断二进制 / UTF-16，避免把图片当文本读进上下文 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, SyncObjs, Windows, wxutil;

const
  maxToolOutput = 30000;
  { 超时默认值（秒）：脚本/命令一律 90，只有装包命令放宽到 300。
    配置文件可用 tool_timeout_sec / dep_timeout_sec 覆盖，见 SetToolTimeouts。 }
  defaultToolTimeoutSec = 90;
  defaultDepTimeoutSec = 300;

var
  toolTimeoutSec: Integer = defaultToolTimeoutSec;   // shell / vbs / ps / python / node
  depTimeoutSec: Integer = defaultDepTimeoutSec;     // 仅装包命令（如 pip/npm install）

procedure SetToolTimeouts(cmdSec, depSec: Integer);

type
  TWinProcess = record
    PID: DWORD;
    ParentPID: DWORD;
    Threads: DWORD;
    WorkingSet: Int64;
    Name: string;
  end;
  TWinProcessArr = array of TWinProcess;

  TSniffKind = record
    Kind: string;
    Binary: Boolean;
  end;

function RunCapture(const exe, args, workdir: string; timeoutSec: Integer;
  out exitCode: Integer; out timedOut: Boolean; out errText: string): string;
function RunShellCommand(const command, workdir: string; timeoutSec: Integer;
  out timedOut: Boolean; out errText: string): string;

{ 后台启动一条命令：CreateProcess 后立刻返回，不等待、不收输出。
  stdout/stderr 接到 NUL，所以长时间运行的进程（服务器、ngrok、监听器）
  不会因为管道没人读而阻塞，也不会把输出塞回本程序。
  返回 True 时 pid 是子进程（cmd.exe）的 PID；关掉句柄不影响它继续跑，
  进程退出后系统自动回收（Windows 没有 Unix 的僵尸进程问题）。
  detached 只能「启动」，没有停止/查询接口：要停请另行 taskkill /PID。
  注意 command 是直接给 cmd.exe /c 的，调用方不要自己加 & 或 start ——
  & 在 cmd 里是命令分隔符，不是后台化符号；后台化由本函数负责。 }
function RunDetached(const command, workdir: string; out pid: DWORD;
  out errText: string): Boolean;

{ ---- 后台任务计数（进程级，跨会话统一） ----
  RunDetached 启动的进程 PID 登记在这里，界面每两秒刷新一次数量显示。
  这些进程不归本程序管（没有句柄、没有停止接口），能知道的只有「还活着没」：
  BackgroundCount 会顺手把已退出的 PID 从列表里清掉，返回当前存活数。
  登记表加锁，因为 shell_async 在工作线程跑、界面在主线程读。 }
function BackgroundCount: Integer;
{ 某个 PID 是否还活着（返回 False 也涵盖「没权限查 / 已退出」） }
function ProcessAlive(pid: DWORD): Boolean;

function AnsiToUTF8(const raw: RawByteString): string;
function UTF16BytesToUTF8(const raw: RawByteString; BigEndian: Boolean): string;
function EncodeUTF16LEBOM(const s: string): RawByteString;
function IsValidUTF8(const s: RawByteString): Boolean;
function SniffBytes(const raw: RawByteString): TSniffKind;
function HumanBytes(n: Int64): string;
function TruncateU(const s: string; n: Integer): string;

function SnapshotProcesses: TWinProcessArr;
function ProcListText(const filter, sortBy: string; limit: Integer): string;
function RegReadText(const path: string; depth: Integer; out err: string): string;
function DiskUsageText(const path: string; out err: string): string;
function CscriptPath: string;
function FindBrowser: string;

{ 在资源管理器里打开一个文件夹（技能页的「打开技能目录」用它）。
   走 ShellExecuteW('open')，等价于双击 —— 不经过 cmd，也不会多开黑窗口。 }
function OpenFolderWin(const dir: string): Boolean;

{ 把 exe 里的一块 RCDATA 资源整块读进内存（「关于」窗口的打赏二维码用它）。
  资源类型必须按**整数 10** 查：fpcres 把 RCDATA 存成 ID 10，用字符串 'RCDATA'
  查会返回 ERROR_RESOURCE_TYPE_NOT_FOUND(1813) —— TResourceStream 就是这么挂的。
  找不到 / 空资源返回 False，data 置空。 }
function ReadRcDataResource(const name: string; out data: RawByteString): Boolean;

implementation

{ ---- 后台任务登记（见 interface 里 BackgroundCount 的说明） ---- }
var
  BgLock: SyncObjs.TCriticalSection;   // 懒建，见 BgLockEnsure（全局默认 nil）
  BgPids: array of DWORD;

{ 懒建锁：单元初始化阶段不一定能安全建同步对象，第一次用时再建 }
procedure BgLockEnsure;
begin
  if BgLock = nil then
    BgLock := SyncObjs.TCriticalSection.Create;
end;

procedure BgAdd(pid: DWORD);
begin
  if pid = 0 then
    Exit;
  BgLockEnsure;
  BgLock.Enter;
  try
    SetLength(BgPids, Length(BgPids) + 1);
    BgPids[High(BgPids)] := pid;
  finally
    BgLock.Leave;
  end;
end;

function ProcessAlive(pid: DWORD): Boolean;
var
  h: THandle;
  code: DWORD;
begin
  Result := False;
  if pid = 0 then
    Exit;
  { PROCESS_QUERY_LIMITED_INFORMATION 在 XP 上没有（那是 Vista+ 的），
    但本项目跑在较新的 Windows 上；查不到就当作已退出，只是计数少一点，
    不影响功能。 }
  h := OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid);
  if h = 0 then
    Exit;
  try
    code := 0;
    Result := GetExitCodeProcess(h, code) and (code = STILL_ACTIVE);
  finally
    CloseHandle(h);
  end;
end;

function BackgroundCount: Integer;
var
  i, n: Integer;
begin
  Result := 0;
  if BgLock = nil then
    Exit;
  BgLock.Enter;
  try
    n := 0;
    for i := 0 to High(BgPids) do
      if ProcessAlive(BgPids[i]) then
      begin
        if n <> i then
          BgPids[n] := BgPids[i];
        Inc(n);
      end;
    SetLength(BgPids, n);
    Result := n;
  finally
    BgLock.Leave;
  end;
end;

procedure SetToolTimeouts(cmdSec, depSec: Integer);
begin
  { 配置文件里写了（>0）才覆盖，没写保持默认；上限 3600 秒防止误填天文数字 }
  if cmdSec > 0 then
  begin
    if cmdSec > 3600 then cmdSec := 3600;
    toolTimeoutSec := cmdSec;
  end;
  if depSec > 0 then
  begin
    if depSec > 3600 then depSec := 3600;
    depTimeoutSec := depSec;
  end;
end;

type
  TProcessEntry32W = record
    dwSize: DWORD;
    cntUsage: DWORD;
    th32ProcessID: DWORD;
    th32DefaultHeapID: PtrUInt;
    th32ModuleID: DWORD;
    cntThreads: DWORD;
    th32ParentProcessID: DWORD;
    pcPriClassBase: LongInt;
    dwFlags: DWORD;
    szExeFile: array[0..259] of WideChar;
  end;

  TProcessMemoryCounters = record
    cb: DWORD;
    PageFaultCount: DWORD;
    PeakWorkingSetSize: PtrUInt;
    WorkingSetSize: PtrUInt;
    QuotaPeakPagedPoolUsage: PtrUInt;
    QuotaPagedPoolUsage: PtrUInt;
    QuotaPeakNonPagedPoolUsage: PtrUInt;
    QuotaNonPagedPoolUsage: PtrUInt;
    PagefileUsage: PtrUInt;
    PeakPagefileUsage: PtrUInt;
  end;

const
  TH32CS_SNAPPROCESS = $00000002;
  PROC_QUERY_INFORMATION = $0400;
  PROC_VM_READ = $0010;

function CreateToolhelp32Snapshot(dwFlags, th32ProcessID: DWORD): THandle;
  stdcall; external 'kernel32' name 'CreateToolhelp32Snapshot';
function Process32FirstW(hSnapshot: THandle; var lppe: TProcessEntry32W): BOOL;
  stdcall; external 'kernel32' name 'Process32FirstW';
function Process32NextW(hSnapshot: THandle; var lppe: TProcessEntry32W): BOOL;
  stdcall; external 'kernel32' name 'Process32NextW';
function OpenProcessHandle(dwDesiredAccess: DWORD; bInheritHandle: BOOL;
  dwProcessId: DWORD): THandle; stdcall; external 'kernel32' name 'OpenProcess';
function GetProcessMemoryInfo(Process: THandle; var Counters: TProcessMemoryCounters;
  cb: DWORD): BOOL; stdcall; external 'psapi' name 'GetProcessMemoryInfo';

// ---------------------------------------------------------------- Job Object
// 用来把进程及其派生进程绑在一起，超时时整组终止。
// 这些符号在部分 FPC 版本的 Windows 单元里没有导出，自己声明保证可用。
type
  TJobObjectBasicLimitInformation = record
    PerProcessUserTimeLimit: Int64;
    PerJobUserTimeLimit: Int64;
    LimitFlags: DWORD;
    MinimumWorkingSetSize: NativeUInt;
    MaximumWorkingSetSize: NativeUInt;
    ActiveProcessLimit: DWORD;
    Affinity: NativeUInt;
    PriorityClass: DWORD;
    SchedulingClass: DWORD;
  end;

  TJobObjectExtendedLimitInformation = record
    BasicLimitInformation: TJobObjectBasicLimitInformation;
    IoInfo: record
      ReadOperationCount: Int64;
      WriteOperationCount: Int64;
      OtherOperationCount: Int64;
      ReadTransferCount: Int64;
      WriteTransferCount: Int64;
      OtherTransferCount: Int64;
    end;
    ProcessMemoryLimit: NativeUInt;
    JobMemoryLimit: NativeUInt;
    PeakProcessMemoryUsed: NativeUInt;
    PeakJobMemoryUsed: NativeUInt;
  end;

const
  JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = $00002000;
  JobObjectExtendedLimitInformation = 9;

function CreateJobObjectW(lpJobAttributes: Pointer; lpName: PWideChar): THandle;
  stdcall; external 'kernel32' name 'CreateJobObjectW';
function AssignProcessToJobObject(hJob, hProcess: THandle): BOOL;
  stdcall; external 'kernel32' name 'AssignProcessToJobObject';
function SetInformationJobObject(hJob: THandle; JobObjectInformationClass: Integer;
  lpJobObjectInformation: Pointer; cbJobObjectInformationLength: DWORD): BOOL;
  stdcall; external 'kernel32' name 'SetInformationJobObject';
function TerminateJobObject(hJob: THandle; uExitCode: LongWord): BOOL;
  stdcall; external 'kernel32' name 'TerminateJobObject';

// ---------------------------------------------------------------- 编码处理

function IsValidUTF8(const s: RawByteString): Boolean;
var
  i, n, j, need: Integer;
  c: Byte;
begin
  Result := False;
  i := 1;
  n := Length(s);
  while i <= n do
  begin
    c := Byte(s[i]);
    if c < $80 then
      Inc(i)
    else if (c and $E0) = $C0 then
      need := 1
    else if (c and $F0) = $E0 then
      need := 2
    else if (c and $F8) = $F0 then
      need := 3
    else
      Exit;
    if c >= $80 then
    begin
      Inc(i);
      for j := 1 to need do
      begin
        if (i > n) or ((Byte(s[i]) and $C0) <> $80) then
          Exit;
        Inc(i);
      end;
    end;
  end;
  Result := True;
end;

function CodePageToUTF8(const raw: RawByteString; cp: UINT): string;
var
  n: Integer;
  w: WideString;
begin
  Result := '';
  if raw = '' then
    Exit;
  n := MultiByteToWideChar(cp, 0, PChar(raw), Length(raw), nil, 0);
  if n <= 0 then
    Exit(string(raw));
  SetLength(w, n);
  MultiByteToWideChar(cp, 0, PChar(raw), Length(raw), PWideChar(w), n);
  Result := WideToU(PWideChar(w));
end;

function AnsiToUTF8(const raw: RawByteString): string;
begin
  if raw = '' then
    Exit('');
  if IsValidUTF8(raw) then
    Exit(string(raw));
  Result := CodePageToUTF8(raw, CP_ACP);
end;

function UTF16BytesToUTF8(const raw: RawByteString; BigEndian: Boolean): string;
var
  i, n, start_: Integer;
  w: WideString;
  lo, hi: Byte;
begin
  Result := '';
  start_ := 1;
  if (Length(raw) >= 2) and (Byte(raw[1]) = $FF) and (Byte(raw[2]) = $FE) then
    start_ := 3
  else if (Length(raw) >= 2) and (Byte(raw[1]) = $FE) and (Byte(raw[2]) = $FF) then
    start_ := 3;
  n := (Length(raw) - start_ + 1) div 2;
  if n <= 0 then
    Exit;
  SetLength(w, n);
  for i := 0 to n - 1 do
  begin
    lo := Byte(raw[start_ + i * 2]);
    hi := Byte(raw[start_ + i * 2 + 1]);
    if BigEndian then
      w[i + 1] := WideChar((Word(lo) shl 8) or hi)
    else
      w[i + 1] := WideChar((Word(hi) shl 8) or lo);
  end;
  Result := WideToU(PWideChar(w));
end;

function EncodeUTF16LEBOM(const s: string): RawByteString;
var
  w: WideString;
  i: Integer;
begin
  w := UToWide(s);
  SetLength(Result, 2 + Length(w) * 2);
  Result[1] := #$FF;
  Result[2] := #$FE;
  for i := 1 to Length(w) do
  begin
    Result[2 + (i - 1) * 2 + 1] := Char(Ord(w[i]) and $FF);
    Result[2 + (i - 1) * 2 + 2] := Char((Ord(w[i]) shr 8) and $FF);
  end;
end;

function SniffBytes(const raw: RawByteString): TSniffKind;
var
  i, n, ctrl: Integer;
  c: Byte;
begin
  Result.Kind := '文本';
  Result.Binary := False;
  n := Length(raw);
  if n = 0 then
    Exit;
  if (n >= 2) and (Byte(raw[1]) = $FF) and (Byte(raw[2]) = $FE) then
  begin
    Result.Kind := 'UTF-16 LE 文本';
    Exit;
  end;
  if (n >= 2) and (Byte(raw[1]) = $FE) and (Byte(raw[2]) = $FF) then
  begin
    Result.Kind := 'UTF-16 BE 文本';
    Exit;
  end;
  ctrl := 0;
  for i := 1 to n do
  begin
    c := Byte(raw[i]);
    if c = 0 then
    begin
      Result.Binary := True;
      Result.Kind := '含 NUL 字节';
      Exit;
    end;
    if (c < 32) and (c <> 9) and (c <> 10) and (c <> 13) then
      Inc(ctrl);
  end;
  if ctrl * 100 div n > 10 then
  begin
    Result.Binary := True;
    Result.Kind := '控制字符过多';
  end;
end;

function HumanBytes(n: Int64): string;
begin
  if n < 1024 then
    Result := IntToStr(n) + ' B'
  else if n < 1024 * 1024 then
    Result := FormatFloat('0.0', n / 1024) + ' KB'
  else if n < 1024 * 1024 * 1024 then
    Result := FormatFloat('0.0', n / 1048576) + ' MB'
  else
    Result := FormatFloat('0.00', n / 1073741824) + ' GB';
end;

function TruncateU(const s: string; n: Integer): string;
var
  cut: Integer;
begin
  if Length(s) <= n then
    Exit(s);
  cut := n;
  while (cut > 0) and (cut < Length(s)) and ((Byte(s[cut + 1]) and $C0) = $80) do
    Dec(cut);
  if cut = 0 then
    cut := n;
  Result := Copy(s, 1, cut) + #10'...(已截断)';
end;

// -------------------------------------------------------------- 进程执行

function RunCapture(const exe, args, workdir: string; timeoutSec: Integer;
  out exitCode: Integer; out timedOut: Boolean; out errText: string): string;
var
  sa: TSecurityAttributes;
  hRead, hWrite: THandle;
  si: TStartupInfoW;
  pi: TProcessInformation;
  cmd, wexe, wdir: WideString;
  buf: array[0..8191] of Byte;
  avail, rd: DWORD;
  acc: RawByteString;
  startTick: DWORD;
  waitRes: DWORD;
  hJob: THandle;
  jobInfo: TJobObjectExtendedLimitInformation;

  procedure Drain;
  begin
    repeat
      avail := 0;
      if not PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) then
        Break;
      if avail = 0 then
        Break;
      rd := 0;
      if not ReadFile(hRead, buf[0], SizeOf(buf), rd, nil) then
        Break;
      if rd = 0 then
        Break;
      if Length(acc) < 512 * 1024 then
      begin
        SetLength(acc, Length(acc) + Integer(rd));
        Move(buf[0], acc[Length(acc) - Integer(rd) + 1], rd);
      end;
    until False;
  end;

begin
  Result := '';
  exitCode := -1;
  timedOut := False;
  errText := '';
  acc := '';
  hJob := 0;

  FillChar(sa, SizeOf(sa), 0);
  sa.nLength := SizeOf(sa);
  sa.bInheritHandle := True;
  if not CreatePipe(@hRead, @hWrite, @sa, 8192) then
  begin
    errText := Format('创建管道失败（错误 %d）', [GetLastError]);
    Exit;
  end;
  try
    SetHandleInformation(hRead, HANDLE_FLAG_INHERIT, 0);

    FillChar(si, SizeOf(si), 0);
    si.cb := SizeOf(si);
    si.dwFlags := STARTF_USESTDHANDLES or STARTF_USESHOWWINDOW;
    si.wShowWindow := SW_HIDE;
    si.hStdInput := 0;
    si.hStdOutput := hWrite;
    si.hStdError := hWrite;

    wexe := UToWide(exe);
    if (args <> '') and (Pos(' ', exe) > 0) then
      cmd := '"' + wexe + '" ' + UToWide(args)
    else if args <> '' then
      cmd := wexe + ' ' + UToWide(args)
    else
      cmd := wexe;
    wdir := UToWide(workdir);

    { Job Object：把进程和它派生的所有子进程绑在一起。

      超时只 TerminateProcess(pi.hProcess) 的话，脚本自己再 fork 出来的
      进程（Python 的 subprocess、pip、node worker）会成为孤儿继续跑。
      绑进 Job 之后 TerminateJobObject 一次干掉整组。

      先 CREATE_SUSPENDED 再 AssignProcessToJobObject 然后 Resume：
      否则进程可能在绑进去之前就已经 fork 了子进程。 }
    hJob := CreateJobObjectW(nil, nil);
    if hJob <> 0 then
    begin
      FillChar(jobInfo, SizeOf(jobInfo), 0);
      jobInfo.BasicLimitInformation.LimitFlags :=
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
      SetInformationJobObject(hJob, JobObjectExtendedLimitInformation,
        @jobInfo, SizeOf(jobInfo));
    end;

    FillChar(pi, SizeOf(pi), 0);
    if not CreateProcessW(PWideChar(wexe), PWideChar(cmd), nil, nil, True,
      CREATE_NO_WINDOW or (DWORD(CREATE_SUSPENDED) * DWORD(Ord(hJob <> 0))),
      nil, PWideChar(wdir), si, pi) then
    begin
      errText := Format('无法启动进程（错误 %d）', [GetLastError]);
      if hJob <> 0 then
        CloseHandle(hJob);
      Exit;
    end;
    if hJob <> 0 then
    begin
      AssignProcessToJobObject(hJob, pi.hProcess);
      ResumeThread(pi.hThread);
    end;
    try
      CloseHandle(hWrite);
      hWrite := 0;
      startTick := GetTickCount;
      repeat
        avail := 0;
        if PeekNamedPipe(hRead, nil, 0, nil, @avail, nil) and (avail > 0) then
        begin
          rd := 0;
          if not ReadFile(hRead, buf[0], SizeOf(buf), rd, nil) then
            Break;
          if rd > 0 then
          begin
            if Length(acc) < 512 * 1024 then
            begin
              SetLength(acc, Length(acc) + Integer(rd));
              Move(buf[0], acc[Length(acc) - Integer(rd) + 1], rd);
            end;
          end;
        end
        else
        begin
          waitRes := WaitForSingleObject(pi.hProcess, 5);
          if waitRes = WAIT_OBJECT_0 then
          begin
            Drain;
            Break;
          end;
          if (timeoutSec > 0) and (GetTickCount - startTick > DWORD(timeoutSec * 1000)) then
          begin
            timedOut := True;
            if hJob <> 0 then
              TerminateJobObject(hJob, 1)   // 连子进程一起
            else
              TerminateProcess(pi.hProcess, 1);
            WaitForSingleObject(pi.hProcess, 3000);
            Break;
          end;
          Sleep(5);
        end;
      until False;

      GetExitCodeProcess(pi.hProcess, DWORD(exitCode));
    finally
      CloseHandle(pi.hThread);
      CloseHandle(pi.hProcess);
      if hJob <> 0 then
        CloseHandle(hJob);
    end;
  finally
    if hWrite <> 0 then
      CloseHandle(hWrite);
    CloseHandle(hRead);
  end;

  Result := AnsiToUTF8(acc);
end;

function RunShellCommand(const command, workdir: string; timeoutSec: Integer;
  out timedOut: Boolean; out errText: string): string;
var
  code: Integer;
  comspec: string;
begin
  comspec := SysUtils.GetEnvironmentVariable('COMSPEC');
  if comspec = '' then
    comspec := 'cmd.exe';
  Result := RunCapture(comspec, '/c ' + command, workdir, timeoutSec, code, timedOut, errText);
  if (not timedOut) and (errText = '') and (code <> 0) then
    errText := Format('命令退出码 %d', [code]);
end;

{ 后台启动命令：CreateProcess 后立刻放手，不等进程、不收输出。
  和 RunCapture 的区别只在「收尾」：这里没有管道、没有 WaitForSingleObject、
  没有超时杀进程 —— 子进程活着就让它活着。 }
function RunDetached(const command, workdir: string; out pid: DWORD;
  out errText: string): Boolean;
var
  sa: TSecurityAttributes;
  si: TStartupInfoW;
  pi: TProcessInformation;
  hNul: THandle;
  comspec, cmd, wdir: WideString;
begin
  Result := False;
  pid := 0;
  errText := '';
  if Trim(command) = '' then
  begin
    errText := 'command 不能为空';
    Exit;
  end;

  { stdout/stderr 接 NUL：长时间运行的进程一直往控制台写日志，如果接的是
    管道而没人读，管道缓冲写满后子进程会卡住（这正是「后台启动后进程假死」
    的常见原因）。接到 NUL 等于把输出丢掉，子进程永远写得进去。 }
  FillChar(sa, SizeOf(sa), 0);
  sa.nLength := SizeOf(sa);
  sa.bInheritHandle := True;
  hNul := CreateFileW('NUL', GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE,
    @sa, OPEN_EXISTING, 0, 0);
  if hNul = INVALID_HANDLE_VALUE then
    hNul := 0;

  try
    FillChar(si, SizeOf(si), 0);
    si.cb := SizeOf(si);
    si.dwFlags := STARTF_USESHOWWINDOW;
    si.wShowWindow := SW_HIDE;
    if hNul <> 0 then
    begin
      si.dwFlags := si.dwFlags or STARTF_USESTDHANDLES;
      si.hStdInput := 0;
      si.hStdOutput := hNul;
      si.hStdError := hNul;
    end;

    comspec := SysUtils.GetEnvironmentVariable('COMSPEC');
    if comspec = '' then
      comspec := 'cmd.exe';
    wdir := UToWide(workdir);
    cmd := comspec + ' /c ' + UToWide(command);

    FillChar(pi, SizeOf(pi), 0);
    { CREATE_NEW_PROCESS_GROUP：让它自成一个进程组，将来要 Ctrl+Break
      或整组结束时有抓手；CREATE_NO_WINDOW 不起控制台窗口。
      注意不要加 CREATE_BREAKAWAY_FROM_JOB —— 本程序通常在正常桌面会话里，
      加了反而在作业对象环境下会失败。 }
    if not CreateProcessW(nil, PWideChar(cmd), nil, nil,
      (hNul <> 0), CREATE_NO_WINDOW or CREATE_NEW_PROCESS_GROUP,
      nil, PWideChar(wdir), si, pi) then
    begin
      errText := Format('无法启动进程（错误 %d）', [GetLastError]);
      Exit;
    end;
    try
      { 直接用 CreateProcess 填好的 dwProcessId：GetProcessId 在本项目里
        和 syswin.inc 的同名声明冲突（大小写不敏感），不值得为它绕 }
      pid := pi.dwProcessId;
      BgAdd(pid);          // 登记进后台任务表，界面据此显示数量
      Result := True;
    finally
      { 关闭句柄只是本程序不再持有它，子进程照常运行。不关会泄漏句柄。 }
      CloseHandle(pi.hThread);
      CloseHandle(pi.hProcess);
    end;
  finally
    if hNul <> 0 then
      CloseHandle(hNul);
  end;
end;

function CscriptPath: string;
var
  root: string;
begin
  root := SysUtils.GetEnvironmentVariable('SystemRoot');
  if root = '' then
    root := 'C:\Windows';
  Result := PathJoin(PathJoin(root, 'System32'), 'cscript.exe');
  if not FileExistsU(Result) then
    Result := 'cscript.exe';
end;

function ReadRcDataResource(const name: string; out data: RawByteString): Boolean;
var
  hMod: THandle;
  hRes, hGlob: THandle;
  p: Pointer;
  sz: DWORD;
begin
  data := '';
  Result := False;
  hMod := GetModuleHandleW(nil);
  hRes := FindResourceW(hMod, PWideChar(WideString(name)), PWideChar(PtrUInt(10)));
  if hRes = 0 then
    Exit;                              // 1813：类型写成字符串就会走到这儿
  sz := SizeofResource(hMod, hRes);
  if sz = 0 then
    Exit;
  hGlob := LoadResource(hMod, hRes);
  if hGlob = 0 then
    Exit;
  p := LockResource(hGlob);
  if p = nil then
    Exit;
  SetLength(data, sz);
  Move(p^, data[1], sz);
  Result := True;
end;

// ---------------------------------------------------------------- 进程枚举

function SnapshotProcesses: TWinProcessArr;
var
  snap: THandle;
  pe: TProcessEntry32W;
  pmc: TProcessMemoryCounters;
  ph: THandle;
  wp: TWinProcess;
begin
  Result := nil;
  snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if snap = INVALID_HANDLE_VALUE then
    Exit;
  try
    pe.dwSize := SizeOf(pe);
    if not Process32FirstW(snap, pe) then
      Exit;
    repeat
      wp.PID := pe.th32ProcessID;
      wp.ParentPID := pe.th32ParentProcessID;
      wp.Threads := pe.cntThreads;
      wp.WorkingSet := 0;
      wp.Name := WideToU(@pe.szExeFile[0]);
      ph := OpenProcessHandle(PROC_QUERY_INFORMATION or PROC_VM_READ, False, pe.th32ProcessID);
      if ph <> 0 then
      begin
        FillChar(pmc, SizeOf(pmc), 0);
        pmc.cb := SizeOf(pmc);
        if GetProcessMemoryInfo(ph, pmc, SizeOf(pmc)) then
          wp.WorkingSet := Int64(pmc.WorkingSetSize);
        CloseHandle(ph);
      end;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := wp;
    until not Process32NextW(snap, pe);
  finally
    CloseHandle(snap);
  end;
end;

function ProcListText(const filter, sortBy: string; limit: Integer): string;
var
  list: TWinProcessArr;
  i, j, n, matched: Integer;
  tmp: TWinProcess;
  lowFilter, lowSort: string;
  sb: string;
begin
  list := SnapshotProcesses;
  n := Length(list);
  if n = 0 then
    Exit('（无法枚举进程）');
  lowFilter := LowerCase(TrimU(filter));
  lowSort := LowerCase(TrimU(sortBy));
  for i := 0 to n - 2 do
    for j := 0 to n - 2 - i do
    begin
      if lowSort = 'pid' then
      begin
        if list[j].PID > list[j + 1].PID then
        begin
          tmp := list[j];
          list[j] := list[j + 1];
          list[j + 1] := tmp;
        end;
      end
      else if lowSort = 'name' then
      begin
        if LowerCase(list[j].Name) > LowerCase(list[j + 1].Name) then
        begin
          tmp := list[j];
          list[j] := list[j + 1];
          list[j + 1] := tmp;
        end;
      end
      else if list[j].WorkingSet < list[j + 1].WorkingSet then
      begin
        tmp := list[j];
        list[j] := list[j + 1];
        list[j + 1] := tmp;
      end;
    end;

  if limit <= 0 then
    limit := 40;
  sb := Format('PID     父PID   线程  内存       进程（共 %d 个）'#10, [n]);
  matched := 0;
  for i := 0 to High(list) do
  begin
    if (lowFilter <> '') and (Pos(lowFilter, LowerCase(list[i].Name)) = 0) then
      Continue;
    sb := sb + Format('%-7d %-7d %-5d %-10s %s'#10,
      [list[i].PID, list[i].ParentPID, list[i].Threads,
       HumanBytes(list[i].WorkingSet), list[i].Name]);
    Inc(matched);
    if matched >= limit then
    begin
      sb := sb + Format('...(已到 %d 条上限)'#10, [limit]);
      Break;
    end;
  end;
  if matched = 0 then
    sb := sb + '（没有匹配的进程）'#10;
  Result := sb;
end;

// ---------------------------------------------------------------- 注册表

function RootKeyOf(const path: string; out rest: string): HKEY;
var
  p: Integer;
  head: string;
begin
  Result := 0;
  p := Pos('\', path);
  if p = 0 then
  begin
    head := UpperCase(path);
    rest := '';
  end
  else
  begin
    head := UpperCase(Copy(path, 1, p - 1));
    rest := Copy(path, p + 1, Length(path));
  end;
  if head = 'HKLM' then
    Result := HKEY_LOCAL_MACHINE
  else if head = 'HKCU' then
    Result := HKEY_CURRENT_USER
  else if head = 'HKCR' then
    Result := HKEY_CLASSES_ROOT
  else if head = 'HKU' then
    Result := HKEY_USERS
  else if head = 'HKCC' then
    Result := HKEY_CURRENT_CONFIG;
end;

function RegTypeName(t: DWORD): string;
begin
  case t of
    REG_SZ: Result := 'REG_SZ';
    REG_EXPAND_SZ: Result := 'REG_EXPAND_SZ';
    REG_BINARY: Result := 'REG_BINARY';
    REG_DWORD: Result := 'REG_DWORD';
    REG_MULTI_SZ: Result := 'REG_MULTI_SZ';
    REG_QWORD: Result := 'REG_QWORD';
  else
    Result := 'REG_' + IntToStr(t);
  end;
end;

function RegValueText(typ, cb: DWORD; data: PByte): string;
var
  s: string;
begin
  Result := '';
  case typ of
    REG_SZ, REG_EXPAND_SZ:
      Result := WideToU(PWideChar(data));
    REG_DWORD:
      if cb >= 4 then
        Result := IntToStr(PDWORD(data)^);
    REG_QWORD:
      if cb >= 8 then
        Result := IntToStr(PInt64(data)^);
    REG_MULTI_SZ:
      begin
        s := WideToU(PWideChar(data));
        Result := StringReplace(s, #0, ' | ', [rfReplaceAll]);
      end;
  else
    Result := Format('(%d 字节)', [cb]);
  end;
end;

procedure WriteRegKey(L: TStrings; h: HKEY; const keyLabel: string; depth, level: Integer);
var
  idx: DWORD;
  nameBuf: array[0..511] of WideChar;
  nameLen: DWORD;
  dataBuf: array[0..8191] of Byte;
  dataLen, typ: DWORD;
  sub: HKEY;
  valName: string;
  pad: string;
  subCount, valCount: DWORD;
begin
  pad := StringOfChar(' ', level * 2);
  subCount := 0;
  valCount := 0;
  RegQueryInfoKeyW(h, nil, nil, nil, @subCount, nil, nil, @valCount, nil, nil, nil, nil);
  L.Add(Format('%s[%s]  子键 %d / 值 %d', [pad, keyLabel, subCount, valCount]));

  idx := 0;
  while idx < 400 do
  begin
    nameLen := 511;
    dataLen := SizeOf(dataBuf);
    typ := 0;
    if RegEnumValueW(h, idx, @nameBuf[0], nameLen, nil, @typ, @dataBuf[0], @dataLen) <> ERROR_SUCCESS then
      Break;
    valName := WideToU(@nameBuf[0]);
    if valName = '' then
      valName := '(默认)';
    L.Add(Format('%s  %s = %s  [%s]', [pad, valName,
      RegValueText(typ, dataLen, @dataBuf[0]), RegTypeName(typ)]));
    Inc(idx);
  end;
  if idx >= 400 then
    L.Add(pad + '  ...(值过多，已截断)');

  if level >= depth then
    Exit;
  idx := 0;
  while idx < 200 do
  begin
    nameLen := 511;
    if RegEnumKeyExW(h, idx, @nameBuf[0], nameLen, nil, nil, nil, nil) <> ERROR_SUCCESS then
      Break;
    if RegOpenKeyExW(h, @nameBuf[0], 0, KEY_READ, @sub) = ERROR_SUCCESS then
    begin
      try
        WriteRegKey(L, sub, WideToU(@nameBuf[0]), depth, level + 1);
      finally
        RegCloseKey(sub);
      end;
    end;
    Inc(idx);
  end;
  if idx >= 200 then
    L.Add(pad + '  ...(子键过多，已截断)');
end;

function RegReadText(const path: string; depth: Integer; out err: string): string;
var
  root: HKEY;
  rest: string;
  h: HKEY;
  L: TStringList;
begin
  Result := '';
  err := '';
  if TrimU(path) = '' then
  begin
    err := 'path 不能为空';
    Exit;
  end;
  root := RootKeyOf(TrimU(path), rest);
  if root = 0 then
  begin
    err := '不认识的根键（可用 HKLM/HKCU/HKCR/HKU/HKCC）：' + path;
    Exit;
  end;
  if depth < 0 then
    depth := 0;
  if depth > 3 then
    depth := 3;
  h := 0;
  if rest = '' then
    h := root
  else if RegOpenKeyExW(root, PWideChar(UToWide(rest)), 0, KEY_READ, @h) <> ERROR_SUCCESS then
  begin
    err := '无法打开注册表键：' + path;
    Exit;
  end;
  L := TStringList.Create;
  try
    try
      WriteRegKey(L, h, TrimU(path), depth, 0);
    finally
      if h <> root then
        RegCloseKey(h);
    end;
    Result := L.Text;
  finally
    L.Free;
  end;
end;

// ---------------------------------------------------------------- 磁盘占用

function DriveTypeName(t: DWORD): string;
begin
  case t of
    DRIVE_FIXED: Result := '本地磁盘';
    DRIVE_REMOVABLE: Result := '可移动';
    DRIVE_REMOTE: Result := '网络';
    DRIVE_CDROM: Result := '光驱';
    DRIVE_RAMDISK: Result := '内存盘';
  else
    Result := '其它';
  end;
end;

function SumDir(const dir: string): Int64;
var
  e: TDirEntryArr;
  i: Integer;
begin
  Result := 0;
  e := ListDir(dir, False);
  for i := 0 to High(e) do
  begin
    if e[i].IsDir then
      Result := Result + SumDir(e[i].FullPath)
    else
      Result := Result + e[i].Size;
  end;
end;

function DiskUsageText(const path: string; out err: string): string;
var
  sb: string;
  drives: TStrArr;
  i, j: Integer;
  freeBytes, totalBytes, availBytes: Int64;
  e: TDirEntryArr;
  sizes: array of Int64;
  order: array of Integer;
  tmpI: Integer;
  used: Int64;
  rootPath: string;
begin
  Result := '';
  err := '';
  if TrimU(path) = '' then
  begin
    drives := LogicalDrives;
    sb := '盘符  类型      总容量      可用        已用%'#10;
    for i := 0 to High(drives) do
    begin
      rootPath := drives[i];
      totalBytes := 0;
      freeBytes := 0;
      availBytes := 0;
      if GetDiskFreeSpaceExW(PWideChar(UToWide(rootPath)), @availBytes, @totalBytes, @freeBytes) then
      begin
        used := totalBytes - freeBytes;
        if totalBytes > 0 then
          sb := sb + Format('%-5s %-9s %-11s %-11s %d%%'#10,
            [rootPath, DriveTypeName(GetDriveTypeW(PWideChar(UToWide(rootPath)))),
             HumanBytes(totalBytes), HumanBytes(freeBytes),
             Integer(used * 100 div totalBytes)])
        else
          sb := sb + Format('%-5s %-9s %s'#10,
            [rootPath, DriveTypeName(GetDriveTypeW(PWideChar(UToWide(rootPath)))), '（无介质）']);
      end
      else
        sb := sb + Format('%-5s %s（无法读取容量）'#10,
          [rootPath, DriveTypeName(GetDriveTypeW(PWideChar(UToWide(rootPath))))]);
    end;
    Result := sb;
    Exit;
  end;

  if not DirExistsU(path) then
  begin
    if FileExistsU(path) then
      Exit('文件 ' + path + ' 大小 ' + HumanBytes(FileSizeU(path)));
    err := '路径不存在：' + path;
    Exit;
  end;

  e := ListDir(path, False);
  SetLength(sizes, Length(e));
  for i := 0 to High(e) do
  begin
    if e[i].IsDir then
      sizes[i] := SumDir(e[i].FullPath)
    else
      sizes[i] := e[i].Size;
  end;
  SetLength(order, Length(e));
  for i := 0 to High(e) do
    order[i] := i;
  for i := 0 to High(order) - 1 do
    for j := 0 to High(order) - 1 - i do
      if sizes[order[j]] < sizes[order[j + 1]] then
      begin
        tmpI := order[j];
        order[j] := order[j + 1];
        order[j + 1] := tmpI;
      end;
  used := 0;
  for i := 0 to High(sizes) do
    used := used + sizes[i];
  sb := '目录 ' + path + ' 合计 ' + HumanBytes(used) + #10;
  for i := 0 to High(order) do
  begin
    if i >= 50 then
    begin
      sb := sb + '...(只列前 50 项)'#10;
      Break;
    end;
    if e[order[i]].IsDir then
      sb := sb + Format('D %-10s %s'#10, [HumanBytes(sizes[order[i]]), e[order[i]].Name])
    else
      sb := sb + Format('  %-10s %s'#10, [HumanBytes(sizes[order[i]]), e[order[i]].Name]);
  end;
  Result := sb;
end;

// ---------------------------------------------------------------- 浏览器

function FindBrowser: string;
var
  cands: array[0..8] of string;
  i: Integer;
  pf, pf86, pf64, local: string;
begin
  pf := SysUtils.GetEnvironmentVariable('ProgramFiles');
  pf86 := SysUtils.GetEnvironmentVariable('ProgramFiles(x86)');
  local := SysUtils.GetEnvironmentVariable('LOCALAPPDATA');
  { 本程序是 32 位的：读 ProgramFiles 会被 WOW64 重定向到「Program Files (x86)」，
    于是 64 位 Chrome / Edge 装在 C:\Program Files 时反而找不到 —— 表现就是
    「本机明明有浏览器，browser_* 工具却不出现」。用 ProgramW6432 取真正的
    64 位目录；老系统没有这个变量时退回硬编码路径。 }
  pf64 := SysUtils.GetEnvironmentVariable('ProgramW6432');
  if pf64 = '' then
    pf64 := 'C:\Program Files';

  cands[0] := PathJoin(PathJoin(pf64, 'Google\Chrome\Application'), 'chrome.exe');
  cands[1] := PathJoin(PathJoin(pf, 'Google\Chrome\Application'), 'chrome.exe');
  cands[2] := PathJoin(PathJoin(pf86, 'Google\Chrome\Application'), 'chrome.exe');
  cands[3] := PathJoin(PathJoin(local, 'Google\Chrome\Application'), 'chrome.exe');
  cands[4] := PathJoin(PathJoin(pf64, 'Microsoft\Edge\Application'), 'msedge.exe');
  cands[5] := PathJoin(PathJoin(pf86, 'Microsoft\Edge\Application'), 'msedge.exe');
  cands[6] := PathJoin(PathJoin(pf64, 'Chromium\Application'), 'chrome.exe');
  cands[7] := PathJoin(PathJoin(local, 'Chromium\Application'), 'chrome.exe');
  cands[8] := PathJoin(PathJoin(local, 'Microsoft\Edge\Application'), 'msedge.exe');
  for i := 0 to High(cands) do
    if (cands[i] <> '') and FileExistsU(cands[i]) then
      Exit(cands[i]);
  Result := '';
end;

// ---------------------------------------------------------------- 打开文件夹

{ shellapi 那个包不一定装了，这里按名字直接链 shell32（wxwintools 里其它
  Win32 调用也都是这么声明的）。返回 HINSTANCE，> 32 才算成功。 }
function ShellExecuteW(hWnd: THandle; lpOperation, lpFile, lpParameters,
  lpDirectory: PWideChar; nShowCmd: Integer): THandle;
  stdcall; external 'shell32' name 'ShellExecuteW';

function OpenFolderWin(const dir: string): Boolean;
const
  SW_SHOWNORMAL = 1;
var
  w: WideString;
begin
  Result := False;
  if (dir = '') or (not DirExistsU(dir)) then
    Exit;
  w := dir;
  Result := PtrInt(ShellExecuteW(0, 'open', PWideChar(w), nil, nil, SW_SHOWNORMAL)) > 32;
end;

end.
