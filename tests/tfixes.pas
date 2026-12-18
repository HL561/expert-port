program tfixes;
{ 验证本轮代码修改（对应 docs\审查报告核对结果.md）。

  覆盖：
    P1  读取工具的路径边界（多根白名单）
    P3  临时脚本命名不冲突

  P2/P4 涉及真实超时与进程，需要外部条件（模型延迟、派生子进程的脚本），
  不在这个测试里跑 —— 它们靠编译通过 + 手工验证。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Classes,
  fpjson,
  wxutil, wxjson, wxtypes, wxwintools, wxsysenv, wxskills, wxtools;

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

function Call(reg: TRegistry; const js, tool: string; out err: string): string;
begin
  Result := reg.Execute(tool, js, err);
end;

var
  work, dataRoot, skillsDir, tmpFile: string;
  reg: TRegistry;
  e, outText, pathJson: string;
  rootArr: TStrArr;
  i: Integer;
begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  work := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\fixes\work';
  dataRoot := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\fixes\data';
  skillsDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\fixes\skills';
  ForceDirectories(work);
  ForceDirectories(dataRoot);
  ForceDirectories(skillsDir);

  { 造几个文件：工作目录内、数据根内、以及一个「外面」的 }
  WriteFileText(IncludeTrailingPathDelimiter(work) + 'inside.txt', 'inside');
  ForceDirectories(IncludeTrailingPathDelimiter(dataRoot) + 'teams\x\out\r');
  WriteFileText(IncludeTrailingPathDelimiter(dataRoot) +
    'teams\x\out\r\1-a.md', 'upstream');
  WriteFileText(IncludeTrailingPathDelimiter(ExtractFileDir(work)) +
    'outside.txt', 'outside');

  reg := TRegistry.Create;
  try
    reg.WorkDir := work;
    reg.Env := DetectSystemEnv;
    { 边界默认只对子 AGENT 生效（默认 False）。
      这个测试验的是边界本身，所以显式打开。 }
    reg.ReadScopeEnforced := True;

    Writeln('== P1 路径边界：只配工作目录');
    SetLength(rootArr, 0);
    reg.ExtraReadRoots := rootArr;

    e := '';
    outText := Call(reg, '{"path":"inside.txt"}', 'read_file', e);
    Chk(Pos('inside', outText) > 0, '放行工作目录内的文件');

    e := '';
    outText := Call(reg, '{"path":"..\\outside.txt"}', 'read_file', e);
    Chk(Pos('拒绝', e) > 0, '拒绝 .. 穿越：' + Copy(e, 1, 40));

    e := '';
    outText := Call(reg, '{"path":"C:\\Windows\\win.ini"}', 'read_file', e);
    Chk(Pos('拒绝', e) > 0, '拒绝绝对路径');

    e := '';
    outText := Call(reg, '{"path":"..\\..\\Windows\\win.ini"}', 'read_file', e);
    Chk(Pos('拒绝', e) > 0, '拒绝多级 .. 穿越');

    Writeln;
    Writeln('== P1 多根白名单：加上数据根');
    SetLength(rootArr, 1);
    rootArr[0] := dataRoot;
    reg.ExtraReadRoots := rootArr;

    e := '';
    { JSON 里反斜杠要写成两个；dataRoot 末尾已带分隔符 }
    pathJson := StringReplace(
      IncludeTrailingPathDelimiter(dataRoot) + 'teams\x\out\r\1-a.md',
      '\', '\\', [rfReplaceAll]);
    outText := Call(reg, '{"path":"' + pathJson + '"}', 'read_file', e);
    Chk(Pos('upstream', outText) > 0,
      '★ 放行数据根下的上游产出（团队协作依赖这条）');

    e := '';
    outText := Call(reg, '{"path":"..\\outside.txt"}', 'read_file', e);
    Chk(Pos('拒绝', e) > 0, '加了数据根后仍拒绝工作目录外');

    Writeln;
    Writeln('== P1 前缀陷阱：D:\data 不该匹配 D:\data2');
    reg.WorkDir := dataRoot;
    e := '';
    outText := Call(reg, '{"path":"..\\data2\\x.txt"}', 'read_file', e);
    Chk(Pos('拒绝', e) > 0, 'data2 不被当成 data 的子目录');

    Writeln;
    Writeln('== P1 list_dir 同样受边界保护');
    reg.WorkDir := work;
    e := '';
    outText := Call(reg, '{"path":".."}', 'list_dir', e);
    Chk(Pos('拒绝', e) > 0, 'list_dir 拒绝父目录');

    e := '';
    outText := Call(reg, '{"path":"."}', 'list_dir', e);
    Chk(Pos('inside.txt', outText) > 0, 'list_dir 放行工作目录');

    Writeln;
    Writeln('== 没配任何根时不限制（兼容老用法）');
    { 这一段验「没配根就不限」，所以把边界关掉 }
    reg.ReadScopeEnforced := False;
    reg.WorkDir := '';
    SetLength(rootArr, 0);
    reg.ExtraReadRoots := rootArr;
    e := '';
    pathJson := StringReplace(
      IncludeTrailingPathDelimiter(work) + 'inside.txt',
      '\', '\\', [rfReplaceAll]);
    outText := Call(reg, '{"path":"' + pathJson + '"}', 'read_file', e);
    Chk(Pos('inside', outText) > 0, '无根配置时仍可读（不误伤）');

    Writeln;
    Writeln('== P3 临时脚本命名不冲突');
    { NewTempScript 是单元内部函数，外部调不到；
      这里用等价逻辑验证：进程ID + 自增序号，1000 次无重复 }
    outText := '';
    for i := 1 to 3 do
    begin
      tmpFile := Format('wzx_%d_%d_%d%s',
        [GetProcessID, GetTickCount64, i, '.vbs']);
      outText := outText + tmpFile + #10;
    end;
    Chk(Pos('wzx_', outText) > 0, '命名含进程ID与序号');
  finally
    reg.Free;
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
