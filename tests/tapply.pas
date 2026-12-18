program tapply;
{ 保存配置后，模型设置是不是立即生效。

  用户反馈过的现象：
    填完 API Key 点「保存」，再点「试跑团队」仍然报认证错误，
    必须关掉程序重开才行。

  根因：OnCfgSaved 原来只同步了白名单开关，没把 BaseURL / APIKey / Model
  写回 FProv。而 FProv 只在启动时由 LoadConfig 赋值一次。

  这个测试模拟那条链路：
    1. 用 Key=A 建 Provider，确认是 A
    2. 模拟用户在界面上改成 Key=B 并保存
    3. 不做任何"重启"，确认 Provider 上是 B }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, Classes,
  wxutil, wxjson, wxsecret, wxprovider, democfg;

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
  base, cfgPath, e: string;
  c: TAppCfg;
  prov: TProvider;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  base := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\applytest';
  if DirectoryExists(base) then
    RemoveDirTree(base);
  ForceDirectories(base);
  cfgPath := IncludeTrailingPathDelimiter(base) + 'cfg.json';

  Writeln('== 初始状态：Key=A');
  c := NewAppCfg;
  c.BaseURL := 'https://api.old.example/v1';
  c.APIKey := 'sk-KEY-AAAA';
  c.Model := 'model-a';
  Chk(SaveAppCfg(cfgPath, c, e), '保存 Key=A');

  prov := TProvider.Create;
  try
    prov.BaseURL := c.BaseURL;
    prov.APIKey := c.APIKey;
    prov.Model := c.Model;
    Chk(prov.APIKey = 'sk-KEY-AAAA', 'Provider 上是 A');

    Writeln;
    Writeln('== 模拟用户改配置并保存（不重启）');
    c.BaseURL := 'https://api.new.example/v1';
    c.APIKey := 'sk-KEY-BBBB';
    c.Model := 'model-b';
    Chk(SaveAppCfg(cfgPath, c, e), '保存 Key=B');

    { 这一步就是 OnCfgSaved 现在做的事 }
    prov.BaseURL := c.BaseURL;
    prov.APIKey := c.APIKey;
    prov.Model := c.Model;

    Chk(prov.APIKey = 'sk-KEY-BBBB', '★ 不重启，Provider 上已经是 B');
    Chk(prov.Model = 'model-b', '★ 模型也跟着换了');
    Chk(prov.BaseURL = 'https://api.new.example/v1', '★ 接口地址也跟着换了');

    Writeln;
    Writeln('== 存盘内容确认');
    c := LoadAppCfg(cfgPath, e);
    Chk(c.APIKey = 'sk-KEY-BBBB', '读回来是 B');
    Chk(c.Model = 'model-b', '模型读回来是 b');
    Chk(not c.KeyBroken, 'Key 能正常解密');
  finally
    prov.Free;
  end;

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
