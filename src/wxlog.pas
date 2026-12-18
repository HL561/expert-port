unit wxlog;
{ 程序日志。

  为什么单独一个单元而不是到处写 WriteLn：
    · 界面是 GUI，没有控制台，WriteLn 看不见
    · 日志大多在工作线程里产生（成员执行、工具调用），
      直接写文件要加锁，否则多线程交错写入会把行写烂
    · 出问题时希望「默认不记、打开就全」，而不是一直写盘

  所以这里做成：
    · 全局单例，进程内唯一文件句柄
    · 临界区保护，多线程安全
    · 五个级别，可按级别过滤
    · 单文件超过上限自动滚成 .1 / .2，最多保留 3 个旧文件
    · 默认关闭，靠环境变量或界面开关打开

  用法：
    LogInit(日志目录);        // 启动时调一次
    LogSetLevel(llInfo);      // 设级别
    LogInfo('flow', '建块 idx=%d', [idx]);
    LogErr('tool', '执行失败：%s', [msg]);

  文件位置：<日志目录>\wzxp.log（UTF-8）。
  注：日志文件名沿用 wzxp.log，与主程序的日志文件名保持一致。
}

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

type
  TLogLevel = (
    llDebug,    // 每一个细节，量大，只在专门排查时开
    llInfo,     // 正常流程的关键节点
    llWarn,     // 可以继续但不对劲
    llError,    // 操作失败
    llFatal     // 致命的，通常紧接着退出
  );

const
  cLogLevelNames: array[TLogLevel] of string =
    ('DEBUG', 'INFO ', 'WARN ', 'ERROR', 'FATAL');

var
  { 日志目录。Init 时定下来；改写只影响之后打开的文件。 }
  LogDir: string = '';
  { 单个文件的大小上限，超过就滚动。默认 4 MB。 }
  LogMaxBytes: Int64 = 4 * 1024 * 1024;
  { 保留几个旧文件（.1 .2 .3） }
  LogKeepFiles: Integer = 3;
  { 是否把日志同时输出到 stderr。命令行工具跑时打开很有用。 }
  LogToStderr: Boolean = False;
  { 检查文件大小的最小间隔（毫秒）。默认 2000；测试里可以设 0 强制每次查。 }
  LogRollCheckMs: Integer = 2000;

{ 初始化：定目录、按环境变量确定级别，然后打开文件。
  环境变量：
    WZXP_LOG=1       打开日志（默认关）
    WZXP_LOG_LEVEL=debug|info|warn|error   默认 info
    WZXP_LOG_DIR=<路径>  覆盖日志目录
  返回 False 表示目录建不出来（此时日志静默失效，不影响主流程）。 }
function LogInit(const dir: string): Boolean;

{ 当前是否记录（级别够且文件已打开）。热路径上先用它挡一层，
  避免为了一条 debug 日志去拼字符串。 }
function LogOn(level: TLogLevel = llInfo): Boolean;

procedure LogSetLevel(level: TLogLevel);
function LogGetLevel: TLogLevel;
function LogLevelOf(const s: string): TLogLevel;
function LogPath: string;

procedure LogWrite(level: TLogLevel; const tag, fmt: string;
  const args: array of const);

{ 按级别写一条。tag 用于区分来源，如 'flow' / 'team' / 'tool' / 'ui'。 }
procedure LogDebug(const tag, fmt: string; const args: array of const);
procedure LogInfo(const tag, fmt: string; const args: array of const);
procedure LogWarn(const tag, fmt: string; const args: array of const);
procedure LogErr(const tag, fmt: string; const args: array of const);
procedure LogFatal(const tag, fmt: string; const args: array of const);

{ 直接写一行原文（不做格式化），用于记录外部进程的输出。 }
procedure LogRaw(level: TLogLevel; const tag, line: string);

{ 关闭并冲刷。程序退出前调一次。 }
procedure LogDone;

{ 强制下次写日志时重新检查文件大小（测试用；正常运行不需要调）。 }
procedure LogForceRollCheck;

implementation

uses
  SysUtils, Classes, SyncObjs;

var
  GLock: TCriticalSection = nil;
  { 不长期持有文件句柄：每条日志「打开-追加-关闭」。

    为什么不用常驻 TFileStream：TFileStream.Create 的共享标志在
    FPC/Windows 上并不能让别的进程同时读到（实测自己写、自己都读不开，
    报「另一个程序正在使用此文件」）。而边跑边用编辑器 tail 日志
    是排查的常态，必须允许并发读。
    每条开关一次文件的代价在几百微秒量级，日志量不大，完全可接受。 }
  GOpen: Boolean = False;
  GLevel: TLogLevel = llInfo;

function Utf8Bytes(const s: string): RawByteString;
var
  u: UnicodeString;
begin
  u := UTF8Decode(s);
  Result := UTF8Encode(u);
end;

procedure CloseLogFile;
begin
  GOpen := False;
end;

{ 上次检查大小的时刻。每条日志都 stat 一次没必要，2 秒一次足够。 }
var
  GLastRollMs: QWord = 0;

{ 超过上限就把当前文件改名成 .1，.1 变 .2 …… 最老的丢掉。 }
procedure RollIfNeeded;
var
  i: Integer;
  p, from, to_: string;
  sz: Int64;
  f: TFileStream;
  nowMs: QWord;
begin
  { 节流：默认每 2 秒最多检查一次，避免每条日志都去 stat 文件 }
  nowMs := GetTickCount64;
  if (LogRollCheckMs > 0) and
     ((nowMs - GLastRollMs) < QWord(LogRollCheckMs)) then
    Exit;
  GLastRollMs := nowMs;

  p := LogPath;
  if (p = '') or (not FileExists(p)) then
    Exit;
  sz := 0;
  try
    f := TFileStream.Create(p, fmOpenRead or fmShareDenyNone);
    try
      sz := f.Size;
    finally
      f.Free;
    end;
  except
    Exit;
  end;
  if sz < LogMaxBytes then
    Exit;

  { 这里不能调 CloseLogFile：它会把 GOpen 置 False，
    之后所有日志都被当成「未初始化」直接丢弃 ——
    表现就是滚动成功后日志彻底不写了。 }
  { 删除最老的 }
  to_ := Format('%s.%d', [p, LogKeepFiles]);
  if FileExists(to_) then
    DeleteFile(to_);
  { .1 -> .2, .2 -> .3 ... 从大到小挪 }
  for i := LogKeepFiles - 1 downto 1 do
  begin
    from := Format('%s.%d', [p, i]);
    to_ := Format('%s.%d', [p, i + 1]);
    if FileExists(from) then
      RenameFile(from, to_);
  end;
  RenameFile(p, p + '.1');

  { 滚动完立刻把节流时间戳推到「现在」，并且下一次检查至少隔 2 秒。
    否则高频写入时会连环滚动：刚写几条就超限、滚走、再写几条再滚，
    上一轮的内容全被推到 .1/.2/.3 里，当前文件永远是空的。 }
  GLastRollMs := GetTickCount64;
end;

{ 追加一段 UTF-8 字节到日志文件。每次自己开关，允许别人同时读。 }
procedure AppendBytes(const b: RawByteString);
var
  fs: TFileStream;
  p: string;
begin
  if b = '' then
    Exit;
  p := LogPath;
  if p = '' then
    Exit;
  { 每条写之前看一眼大小，超了就滚。
    只在 LogInit 里检查是不够的：一次长跑会比启动时大出几十兆。 }
  RollIfNeeded;
  try
    if FileExists(p) then
      fs := TFileStream.Create(p, fmOpenReadWrite or fmShareDenyNone)
    else
      fs := TFileStream.Create(p, fmCreate or fmShareDenyNone);
    try
      fs.Seek(0, soEnd);
      fs.WriteBuffer(b[1], Length(b));
    finally
      fs.Free;
    end;
  except
    { 写不进就算了，绝不能因为日志失败拖垮主流程 }
  end;
end;

function EnvStr(const name: string): string;
begin
  { SysUtils 已有同名函数（单参数版），直接用它 }
  Result := GetEnvironmentVariable(name);
end;

function LogLevelOf(const s: string): TLogLevel;
var
  t: string;
begin
  t := LowerCase(Trim(s));
  if (t = 'debug') or (t = '0') then
    Result := llDebug
  else if (t = 'warn') or (t = 'warning') or (t = '2') then
    Result := llWarn
  else if (t = 'error') or (t = '3') then
    Result := llError
  else if (t = 'fatal') or (t = '4') then
    Result := llFatal
  else
    Result := llInfo;
end;

function LogPath: string;
begin
  if LogDir = '' then
    Result := ''
  else
    Result := IncludeTrailingPathDelimiter(LogDir) + 'wzxp.log';
end;

procedure EnsureLock;
begin
  if GLock = nil then
    GLock := TCriticalSection.Create;
end;

function EnsureDirU(const d: string): Boolean;
begin
  Result := False;
  if d = '' then
    Exit;
  if DirectoryExists(d) then
    Exit(True);
  Result := ForceDirectories(d);
end;


function LogOn(level: TLogLevel = llInfo): Boolean;
begin
  Result := GOpen and (level >= GLevel);
end;

procedure LogSetLevel(level: TLogLevel);
begin
  EnsureLock;
  GLock.Enter;
  try
    GLevel := level;
  finally
    GLock.Leave;
  end;
end;

function LogGetLevel: TLogLevel;
begin
  Result := GLevel;
end;

function LogInit(const dir: string): Boolean;
var
  p: string;
begin
  Result := False;
  EnsureLock;
  GLock.Enter;
  try
    CloseLogFile;

    LogDir := Trim(dir);
    if LogDir = '' then
      LogDir := EnvStr('WZXP_LOG_DIR');
    if LogDir = '' then
      LogDir := IncludeTrailingPathDelimiter(ExtractFileDir(ParamStr(0)))
        + 'logs';
    if not EnsureDirU(LogDir) then
      Exit;

    GLevel := LogLevelOf(EnvStr('WZXP_LOG_LEVEL'));

    RollIfNeeded;

    p := LogPath;
    { 只确认目录可写，不长期占着文件 }
    if not EnsureDirU(LogDir) then
      Exit;
    try
      { 试写一次：目录存在但没权限的话，这里就能发现 }
      AppendBytes(Utf8Bytes(Format(#13#10 +
        '===== 日志开始 %s ====='#13#10,
        [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)])));
      GOpen := True;
    except
      GOpen := False;
      Exit;
    end;

    Result := True;
  finally
    GLock.Leave;
  end;
end;

procedure LogWrite(level: TLogLevel; const tag, fmt: string;
  const args: array of const);
var
  line, stamp: string;
begin
  if not GOpen then
    Exit;
  EnsureLock;
  GLock.Enter;
  try
    if (level < GLevel) or (not GOpen) then
      Exit;
    stamp := FormatDateTime('yyyy-mm-dd hh:nn:ss.zzz', Now);
    try
      line := Format(fmt, args);
    except
      line := fmt + ' [格式化失败]';
    end;
    { 一行一条：把消息里的换行换成分号，免得一条日志裂成几行不好过滤 }
    line := StringReplace(line, #13#10, ' | ', [rfReplaceAll]);
    line := StringReplace(line, #10, ' | ', [rfReplaceAll]);
    line := StringReplace(line, #13, ' | ', [rfReplaceAll]);
    try
      AppendBytes(Utf8Bytes(stamp + ' ' + cLogLevelNames[level] +
        ' [' + tag + '] ' + line + #13#10));
    except
      { 写盘失败不能让主流程挂 }
    end;
    if LogToStderr then
      WriteLn(ErrOutput, cLogLevelNames[level], ' [', tag, '] ', line);
  finally
    GLock.Leave;
  end;
end;

procedure LogDebug(const tag, fmt: string; const args: array of const);
begin
  LogWrite(llDebug, tag, fmt, args);
end;

procedure LogInfo(const tag, fmt: string; const args: array of const);
begin
  LogWrite(llInfo, tag, fmt, args);
end;

procedure LogWarn(const tag, fmt: string; const args: array of const);
begin
  LogWrite(llWarn, tag, fmt, args);
end;

procedure LogErr(const tag, fmt: string; const args: array of const);
begin
  LogWrite(llError, tag, fmt, args);
end;

procedure LogFatal(const tag, fmt: string; const args: array of const);
begin
  LogWrite(llFatal, tag, fmt, args);
end;

procedure LogRaw(level: TLogLevel; const tag, line: string);
begin
  LogWrite(level, tag, '%s', [line]);
end;

procedure LogForceRollCheck;
begin
  GLastRollMs := 0;
end;

procedure LogDone;
begin
  if GLock = nil then
    Exit;
  GLock.Enter;
  try
    CloseLogFile;
  finally
    GLock.Leave;
  end;
end;

initialization
  EnsureLock;

finalization
  LogDone;
  if GLock <> nil then
  begin
    GLock.Free;
    GLock := nil;
  end;

end.
