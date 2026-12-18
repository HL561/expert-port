program tdemocfg;
{ 示例程序的配置读写与文件过滤。

  过滤规则不是"写上去就行"的东西 —— 漏一条就可能把密钥读进上下文，
  多一条就可能把该看的文档筛掉。所以逐条验。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, Classes, fpjson,
  wxutil, wxjson, democfg;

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
  base, cfgPath: string;
  cfg, cfg2: TAppCfg;
  e: string;
  res: TFilterResult;
  files: TStrArr;
  i, n: Integer;
  hasKeyFile, hasEnv, hasNormal, hasGitDir, hasNodeModules: Boolean;

procedure Touch(const p, content: string);
begin
  ForceDirectories(ExtractFileDir(p));
  WriteFileText(p, content);
end;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  base := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\cfgtest';
  if DirectoryExists(base) then
    RemoveDirTree(base);
  ForceDirectories(base);

  Writeln('== 默认配置');
  cfg := NewAppCfg;
  Chk(not cfg.Filter.SkipHidden = False, '默认跳过隐藏文件');
  Chk(cfg.Filter.MinBytes = 1, '默认最小 1 字节');
  Chk(Length(cfg.Filter.Exts) > 10, '默认收录多种扩展名');
  Chk(cfg.Filter.Exts[0] = '.md', '第一个扩展名是 .md');
  Writeln('  摘要：', FilterSummary(cfg.Filter));

  Writeln;
  Writeln('== 通配符匹配');
  Chk(WildMatch('.env.local', '.env.*'), '.env.* 命中 .env.local');
  Chk(WildMatch('id_rsa', 'id_rsa*'), 'id_rsa* 命中 id_rsa');
  Chk(WildMatch('id_rsa.pub', 'id_rsa*'), 'id_rsa* 命中 id_rsa.pub');
  Chk(WildMatch('a.key', '*.key'), '*.key 命中 a.key');
  Chk(not WildMatch('a.key.txt', '*.key'), '*.key 不命中 a.key.txt');
  Chk(WildMatch('x密码y.txt', '*密码*'), '*密码* 命中');
  Chk(WildMatch('ABC.TXT', '*.txt'), '匹配不区分大小写');
  Chk(not WildMatch('readme.md', '*.txt'), '*.txt 不命中 .md');

  Writeln;
  Writeln('== 造测试文件');
  Touch(base + '\docs\readme.md', '# hello');
  Touch(base + '\docs\code.pas', 'program x;');
  Touch(base + '\docs\data.csv', 'a,b');
  Touch(base + '\.git\config', 'x');
  Touch(base + '\node_modules\pkg\index.js', 'x');
  Touch(base + '\.env', 'SECRET=1');
  Touch(base + '\docs\id_rsa', 'BEGIN OPENSSH PRIVATE KEY');
  Touch(base + '\docs\app.key', 'key content');
  Touch(base + '\docs\empty.txt', '');
  Touch(base + '\docs\image.png', 'binary');
  Writeln('  已建 10 个文件');

  Writeln;
  Writeln('== 单个文件判定');
  Chk(CheckFile(cfg.Filter, base + '\docs\readme.md', res), '.md 收录');
  Chk(CheckFile(cfg.Filter, base + '\docs\code.pas', res), '.pas 收录');
  Chk(CheckFile(cfg.Filter, base + '\docs\data.csv', res), '.csv 收录');

  CheckFile(cfg.Filter, base + '\docs\image.png', res);
  Chk(not res.Included, '.png 被拒');
  Chk(Pos('扩展名', res.Reason) > 0, '  原因：' + res.Reason);

  CheckFile(cfg.Filter, base + '\.env', res);
  Chk(not res.Included, '.env 被拒');
  Chk(Pos('文件名', res.Reason) > 0, '  原因：' + res.Reason);

  CheckFile(cfg.Filter, base + '\docs\app.key', res);
  Chk(not res.Included, '*.key 被拒');

  CheckFile(cfg.Filter, base + '\.git\config', res);
  Chk(not res.Included, '.git 下的文件被拒');
  Chk(Pos('目录', res.Reason) > 0, '  原因：' + res.Reason);

  CheckFile(cfg.Filter, base + '\node_modules\pkg\index.js', res);
  Chk(not res.Included, 'node_modules 下的文件被拒');

  CheckFile(cfg.Filter, base + '\docs\empty.txt', res);
  Chk(not res.Included, '空文件被拒');

  Writeln;
  Writeln('== 内容规则（密钥头）');
  { id_rsa 已被文件名规则挡住；换个不被文件名挡的扩展名测内容规则 }
  Touch(base + '\docs\secret.txt', '-----BEGIN PRIVATE KEY-----'#10'xxx');
  CheckFile(cfg.Filter, base + '\docs\secret.txt', res);
  Chk(not res.Included, '含 BEGIN PRIVATE KEY 的 .txt 被拒');
  Chk(Pos('内容', res.Reason) > 0, '  原因：' + res.Reason);

  Writeln;
  Writeln('== 递归扫描');
  n := ScanDir(cfg.Filter, base, 0, files);
  Writeln(Format('  扫描 %d 个文件，收录 %d 个', [n, Length(files)]));
  hasNormal := False; hasKeyFile := False; hasEnv := False;
  hasGitDir := False; hasNodeModules := False;
  for i := 0 to High(files) do
  begin
    if Pos('readme.md', files[i]) > 0 then hasNormal := True;
    if Pos('.key', files[i]) > 0 then hasKeyFile := True;
    if Pos('.env', files[i]) > 0 then hasEnv := True;
    if Pos('.git', files[i]) > 0 then hasGitDir := True;
    if Pos('node_modules', files[i]) > 0 then hasNodeModules := True;
  end;
  Chk(hasNormal, '收录了 readme.md');
  Chk(not hasKeyFile, '没有收录 .key');
  Chk(not hasEnv, '没有收录 .env');
  Chk(not hasGitDir, '没有进入 .git');
  Chk(not hasNodeModules, '没有进入 node_modules');

  Writeln;
  Writeln('== 保存与读回');
  cfg.Path.WorkDir := base;
  cfg.Path.DataRoot := base + '\.wzxp';
  cfg.BaseURL := 'https://api.example.com/v1';
  cfg.Model := 'test-model';
  cfg.TeamID := 'demo-team';
  cfg.Task := '分析 600519';
  SetLength(cfg.Path.ExtraReadRoots, 1);
  cfg.Path.ExtraReadRoots[0] := base + '\extra';

  cfgPath := CfgPathOf(base);
  Chk(SaveAppCfg(cfgPath, cfg, e), '保存成功');
  Chk(FileExists(cfgPath), '文件已生成');

  cfg2 := LoadAppCfg(cfgPath, e);
  Chk(TrimU(e) = '', '读回无错误');
  Chk(cfg2.Path.WorkDir = cfg.Path.WorkDir, 'work_dir 一致');
  Chk(cfg2.BaseURL = cfg.BaseURL, 'base_url 一致');
  Chk(cfg2.Model = cfg.Model, 'model 一致');
  Chk(cfg2.Task = cfg.Task, 'task 一致');
  Chk(Length(cfg2.Filter.Exts) = Length(cfg.Filter.Exts), '扩展名数量一致');
  Chk(cfg2.Filter.MinBytes = cfg.Filter.MinBytes, 'min_bytes 一致');
  Chk(cfg2.Filter.SkipHidden = cfg.Filter.SkipHidden, 'skip_hidden 一致');
  Chk(Length(cfg2.Path.ExtraReadRoots) = 1, 'extra_read_roots 读回');

  Writeln;
  Writeln('== 坏配置不崩');
  WriteFileText(base + '\bad.json', '{ not valid json');
  cfg2 := LoadAppCfg(base + '\bad.json', e);
  Chk(Pos('格式', e) > 0, '格式错误时给出说明：' + Copy(e, 1, 30));
  Chk(cfg2.Filter.MinBytes = 1, '回退到默认值');

  cfg2 := LoadAppCfg(base + '\nonexist.json', e);
  Chk(Pos('不存在', e) > 0, '文件不存在时给出说明');
  Chk(Length(cfg2.Filter.Exts) > 0, '同样回退到默认值');

  Writeln;
  Writeln('== 生成的配置文件长相');
  Writeln(ReadFileText(cfgPath));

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
