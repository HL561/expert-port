program tkeyenc;
{ API Key 加密存盘。

  要验的是三件事：
    1) 存到磁盘上的不是明文
    2) 同一台机器、同一个用户能解回来
    3) 解不开时不清掉密文（用户换回原机器还能用） }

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

var
  base, cfgPath, raw, fake: string;
  c, c2: TAppCfg;
  e: string;
  d: TJSONData;
  o: TJSONObject;
  encKey: string;
begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  base := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\keytest';
  if DirectoryExists(base) then
    RemoveDirTree(base);
  ForceDirectories(base);
  cfgPath := IncludeTrailingPathDelimiter(base) + 'cfg.json';

  Writeln('== DPAPI 可用性');
  Chk(SecretReady, '本机 DPAPI 可用');

  Writeln;
  Writeln('== 加密后存盘');
  c := NewAppCfg;
  c.BaseURL := 'https://api.example.com/v1';
  c.Model := 'test-model';
  c.APIKey := 'sk-secret-value-12345';

  Chk(SaveAppCfg(cfgPath, c, e), '保存成功：' + e);
  raw := ReadFileText(cfgPath);

  Chk(Pos('sk-secret-value-12345', raw) = 0,
    '★ 文件里找不到明文 API Key');
  Chk(Pos('api_key_enc', raw) > 0, '写的是 api_key_enc 字段');
  Chk(Pos('dpapi1:', raw) > 0, '密文带 dpapi1: 前缀');

  Writeln;
  Writeln('== 读回来能解密');
  c2 := LoadAppCfg(cfgPath, e);
  Chk(TrimU(e) = '', '读回无错误');
  Chk(c2.APIKey = 'sk-secret-value-12345', '★ API Key 解密后与原文一致');
  Chk(not c2.KeyBroken, '没有标记为损坏');
  Chk(c2.BaseURL = c.BaseURL, 'base_url 一致');

  Writeln;
  Writeln('== 解不开时不清密文');
  { 造一个格式对但解不开的密文（模拟从别的机器拷来的） }
  d := JSONTryParse(raw);
  o := TJSONObject(d);
  encKey := JStr(o, 'api_key_enc');
  fake := 'dpapi1:' + 'AAAAAAAAAAAAAAAAAAAAAA==';
  o.Strings['api_key_enc'] := fake;
  WriteFileText(cfgPath, o.FormatJSON);
  d.Free;

  c2 := LoadAppCfg(cfgPath, e);
  Chk(c2.KeyBroken, '★ 解不开时标记 KeyBroken');
  Chk(TrimU(c2.APIKey) = '', '读不出明文（符合预期）');

  { 关键：密文必须还在文件里，没被清掉 }
  raw := ReadFileText(cfgPath);
  Chk(Pos(fake, raw) > 0, '★ 解不开也不清掉密文（换回原机还能用）');

  Writeln;
  Writeln('== 老配置兼容：顶层明文 api_key');
  WriteFileText(cfgPath,
    '{"base_url":"https://x/v1","api_key":"sk-old-plain","model":"m"}');
  c2 := LoadAppCfg(cfgPath, e);
  Chk(c2.APIKey = 'sk-old-plain', '能读老的明文 api_key');
  Chk(not c2.KeyBroken, '不算损坏');

  { 再存一次，应该自动升成密文 }
  Chk(SaveAppCfg(cfgPath, c2, e), '重新保存成功');
  raw := ReadFileText(cfgPath);
  Chk(Pos('sk-old-plain', raw) = 0, '★ 再保存时明文被加密，不再明文落盘');

  Writeln;
  Writeln('== 空 Key 不写密文');
  c := NewAppCfg;
  c.APIKey := '';
  Chk(SaveAppCfg(cfgPath, c, e), '保存成功');
  raw := ReadFileText(cfgPath);
  Chk(Pos('dpapi1:', raw) = 0, '没有 Key 时不生成密文');

  Writeln;
  Writeln('== 生成的文件（密文部分）');
  c := NewAppCfg;
  c.APIKey := 'sk-demo-key-abcdefg';
  SaveAppCfg(cfgPath, c, e);
  Writeln(Copy(ReadFileText(cfgPath), 1, 320));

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
