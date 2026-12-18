program tmainagent;
{ 主 Agent 与子 Agent 的读取边界差异。

  设计约定（用户明确要求）：
    · 主 Agent     —— 不受限。用户让它读什么就读什么，那是用户自己的授权
    · 子 AGENT     —— 受限。它没有审批关卡，提示词注入能让它读凭据再回传
    · 而且：主 Agent 在任务里交给子 AGENT 的每一个路径，都必须落在
      子 AGENT 的白名单内 —— 给了路径却读不到，等于白搭一棒 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Classes, fpjson,
  wxutil, wxjson, wxtypes, wxsysenv, wxskills, wxtools;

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

function RootsOf(reg: TRegistry): string;
var
  r: TStrArr;
  i: Integer;
begin
  Result := '';
  r := reg.AllowedReadRoots;
  for i := 0 to High(r) do
    Result := Result + ' [' + r[i] + ']';
  if Result = '' then
    Result := ' (无)';
end;

function TryRead(reg: TRegistry; const path: string; out err: string): Boolean;
var
  outText, js: string;
begin
  js := '{"path":"' + StringReplace(path, '\', '\\', [rfReplaceAll]) + '"}';
  err := '';
  outText := reg.Execute('read_file', js, err);
  Result := (TrimU(err) = '') and (TrimU(outText) <> '');
end;

var
  workDir, dataRoot, outsideDir: string;
  reg: TRegistry;
  skills: TSkillStore;
  e: string;
  roots: TStrArr;
  upstream, packFile: string;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  workDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\scope\work';
  dataRoot := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\scope\data';
  outsideDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\scope\outside';
  ForceDirectories(workDir);
  ForceDirectories(IncludeTrailingPathDelimiter(dataRoot) + 'teams\x\out\r');
  ForceDirectories(IncludeTrailingPathDelimiter(dataRoot) + 'market_data');
  ForceDirectories(outsideDir);

  WriteFileText(IncludeTrailingPathDelimiter(workDir) + 'w.txt', 'W');
  upstream := IncludeTrailingPathDelimiter(dataRoot) + 'teams\x\out\r\1-a.md';
  WriteFileText(upstream, 'UPSTREAM');
  packFile := IncludeTrailingPathDelimiter(dataRoot) + 'market_data\600519_data.md';
  WriteFileText(packFile, 'PACK');
  WriteFileText(IncludeTrailingPathDelimiter(outsideDir) + 'o.txt', 'O');

  skills := TSkillStore.Create(IncludeTrailingPathDelimiter(GetCurrentDir) +
    'skills');
  try
    Writeln('== 主 Agent：不受限（ReadScopeEnforced = False）');
    reg := TRegistry.Create;
    try
      reg.Env := DetectSystemEnv;
      reg.Skills := skills;
      reg.SetWorkDirSafe(workDir);
      { 主 Agent 不打开边界 }
      Chk(not reg.ReadScopeEnforced, '默认不启用边界');

      Chk(TryRead(reg, IncludeTrailingPathDelimiter(workDir) + 'w.txt', e),
        '能读工作目录内');
      Chk(TryRead(reg, upstream, e), '★ 能读数据根下的团队产出');
      Chk(TryRead(reg, packFile, e), '★ 能读数据包');
      Chk(TryRead(reg, IncludeTrailingPathDelimiter(outsideDir) + 'o.txt', e),
        '★ 能读白名单外的目录（主 Agent 不受限）');
    finally
      reg.Free;
    end;

    Writeln;
    Writeln('== 子 AGENT：受限（ReadScopeEnforced = True + 注入数据根）');
    reg := TRegistry.Create;
    try
      reg.Env := DetectSystemEnv;
      reg.Skills := skills;
      reg.SetWorkDirSafe(workDir);
      reg.ReadScopeEnforced := True;
      SetLength(roots, 1);
      roots[0] := dataRoot;
      reg.ExtraReadRoots := roots;
      Writeln('  白名单根 =', RootsOf(reg));

      Chk(TryRead(reg, IncludeTrailingPathDelimiter(workDir) + 'w.txt', e),
        '能读工作目录内');
      Chk(TryRead(reg, upstream, e),
        '★ 能读上游产出（主 Agent 会在任务里给这个路径）');
      Chk(TryRead(reg, packFile, e),
        '★ 能读数据包（同上）');
      Chk(not TryRead(reg, IncludeTrailingPathDelimiter(outsideDir) + 'o.txt', e),
        '★ 读不到白名单外');
      Chk(not TryRead(reg, 'C:\Windows\win.ini', e), '读不到系统文件');
      Chk(Pos('拒绝', e) >= 0, '拒绝时有错误信息');
    finally
      reg.Free;
    end;

    Writeln;
    Writeln('== 边界关闭时 PathAllowed 恒真');
    reg := TRegistry.Create;
    try
      reg.SetWorkDirSafe(workDir);
      reg.ReadScopeEnforced := False;
      { 即使设了白名单根，没开开关也不限制 }
      SetLength(roots, 1);
      roots[0] := workDir;
      reg.ExtraReadRoots := roots;
      Chk(TryRead(reg, 'C:\Windows\win.ini', e) or (e = ''),
        '关掉开关后不再拦截（可能是文件不存在，但不是"拒绝"）');
      Chk(Pos('拒绝读取', e) = 0, '错误信息里没有"拒绝读取"');
    finally
      reg.Free;
    end;
  finally
    skills.Free;
  end;

  Writeln;
  if bad = 0 then
    Writeln('RESULT: ALL PASSED')
  else
  begin
    Writeln('RESULT: FAILED（', bad, ' 项）');
    Halt(1);
  end;
end.
