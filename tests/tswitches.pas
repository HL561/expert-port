program tswitches;
{ 两个总开关：过滤、子 AGENT 白名单。

  验的重点是「关掉后行为真的变了」，而不是只存了个字段 ——
  json 里能读到 True/False 但逻辑没接上，是最容易出的错。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, Classes, fpjson,
  wxutil, wxjson, wxsecret, democfg;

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

procedure Touch(const p, content: string);
begin
  ForceDirectories(ExtractFileDir(p));
  WriteFileText(p, content);
end;

var
  base, cfgPath, e, raw: string;
  c, c2: TAppCfg;
  res: TFilterResult;
  files: TStrArr;
  n, i: Integer;
  gotPng, gotEnv, gotGit, gotMd: Boolean;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  base := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\swtest';
  if DirectoryExists(base) then
    RemoveDirTree(base);
  ForceDirectories(base);
  cfgPath := IncludeTrailingPathDelimiter(base) + 'cfg.json';

  Touch(base + '\a.md', '# doc');
  Touch(base + '\b.png', 'PNGDATA');
  Touch(base + '\.env', 'SECRET=1');
  Touch(base + '\.git\cfg', 'x');

  Writeln('== 默认值');
  c := NewAppCfg;
  Chk(c.Filter.Enabled, '过滤默认开启');
  Chk(c.EnforceReadScope, '白名单默认开启');

  Writeln;
  Writeln('== 过滤开着：按规则筛');
  Chk(not CheckFile(c.Filter, base + '\b.png', res), '.png 被拒');
  Chk(not CheckFile(c.Filter, base + '\.env', res), '.env 被拒');
  n := ScanDir(c.Filter, base, 0, files);
  Writeln(Format('  扫描 %d 个，收录 %d 个', [n, Length(files)]));
  Chk(Length(files) = 1, '只收录 1 个（a.md）');

  Writeln;
  Writeln('== 过滤关掉：什么都收');
  c.Filter.Enabled := False;
  Chk(CheckFile(c.Filter, base + '\b.png', res), '.png 也收录');
  Chk(CheckFile(c.Filter, base + '\.env', res), '.env 也收录');

  n := ScanDir(c.Filter, base, 0, files);
  Writeln(Format('  扫描 %d 个，收录 %d 个', [n, Length(files)]));
  gotPng := False; gotEnv := False; gotGit := False; gotMd := False;
  for i := 0 to High(files) do
  begin
    if Pos('.png', files[i]) > 0 then gotPng := True;
    if Pos('.env', files[i]) > 0 then gotEnv := True;
    if Pos('.git', files[i]) > 0 then gotGit := True;
    if Pos('a.md', files[i]) > 0 then gotMd := True;
  end;
  Chk(gotMd, '收录 a.md');
  Chk(gotPng, '★ 收录 .png（过滤已关）');
  Chk(gotEnv, '★ 收录 .env（过滤已关）');
  Chk(gotGit, '★ 进了 .git 目录（目录剪枝也关了）');
  Chk(Pos('过滤已关闭', FilterSummary(c.Filter)) > 0, '摘要说明已关闭');

  Writeln;
  Writeln('== 两个开关都能存进 JSON 并读回');
  c.Filter.Enabled := False;
  c.EnforceReadScope := False;
  c.APIKey := 'sk-test-xyz';
  Chk(SaveAppCfg(cfgPath, c, e), '保存成功：' + e);
  raw := ReadFileText(cfgPath);
  Chk(Pos('"enabled" : false', raw) > 0, 'filter.enabled = false 已写入');
  Chk(Pos('"enforce_read_scope" : false', raw) > 0, 'enforce_read_scope = false 已写入');
  Chk(Pos('sk-test-xyz', raw) = 0, 'API Key 仍是加密的');

  c2 := LoadAppCfg(cfgPath, e);
  Chk(not c2.Filter.Enabled, '读回过滤关闭');
  Chk(not c2.EnforceReadScope, '读回白名单关闭');
  Chk(c2.APIKey = 'sk-test-xyz', 'Key 解密正常');

  Writeln;
  Writeln('== 打开状态同样能存读');
  c2.Filter.Enabled := True;
  c2.EnforceReadScope := True;
  Chk(SaveAppCfg(cfgPath, c2, e), '保存成功');
  c2 := LoadAppCfg(cfgPath, e);
  Chk(c2.Filter.Enabled, '读回过滤开启');
  Chk(c2.EnforceReadScope, '读回白名单开启');

  Writeln;
  Writeln('== 老配置没这两个字段时按开启处理');
  WriteFileText(cfgPath, '{"base_url":"https://x/v1","filter":{"exts":[".md"]}}');
  c2 := LoadAppCfg(cfgPath, e);
  Chk(c2.Filter.Enabled, '★ 缺 enabled 字段 → 默认开启');
  Chk(c2.EnforceReadScope, '★ 缺 enforce_read_scope → 默认开启');

  Writeln;
  Writeln('== 关掉过滤时允许空扩展名列表');
  c := NewAppCfg;
  c.Filter.Enabled := False;
  SetLength(c.Filter.Exts, 0);
  Chk(SaveAppCfg(cfgPath, c, e), '空扩展名也能保存');
  c2 := LoadAppCfg(cfgPath, e);
  Chk(Length(c2.Filter.Exts) = 0, '读回空列表');
  Chk(not c2.Filter.Enabled, '关闭状态保持');

  RemoveDirTree(base);
  Writeln;
  if bad = 0 then
    Writeln('RESULT: ALL PASSED')
  else
  begin
    Writeln('RESULT: FAILED（', bad, ' 项）');
    Halt(1);
  end;
end.
