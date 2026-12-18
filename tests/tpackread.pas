program tpackread;
{ 回归测试：改动 P1 路径边界后，成员还能不能读到数据包。

  背景：加了读取白名单之后，数据包原来写在 GetCurrentDir\market_data，
  那个位置不在任何白名单根里，成员拿到路径 read_file 报
  「不在允许的目录内」，白白浪费一棒，还会退化成自己 run_script 重取。
  已改为写到数据根下，这个测试守住它。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, Classes, fpjson,
  wxutil, wxjson, wxtypes, wxwintools, wxsysenv, wxskills, wxtools,
  wxprovider, wxexpert, wxteamrun;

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
  root, dataRoot, packPath, e: string;
  store: TExpertStore;
  prov: TProvider;
  run: TRealTeamRun;
  reg: TRegistry;
  skills: TSkillStore;
  note, outText: string;
  roots: TStrArr;

{ 建一个最小团队：2 个专家 + 1 个带 datapack 的团队。 }
procedure CreateDemoTeam(store: TExpertStore; out err: string);
var
  ex: TExpertCfg;
  tm: TTeamCfg;
  dp: TJSONObject;
begin
  ex := NewExpert;
  ex.ID := 'p1';
  ex.Name := '分析师';
  ex.System := '你是分析师。';
  ex.ReadOnly := True;
  store.AddExpert(ex);

  ex := NewExpert;
  ex.ID := 'p2';
  ex.Name := '复核员';
  ex.System := '你是复核员。';
  ex.ReadOnly := True;
  store.AddExpert(ex);

  tm := NewTeam;
  tm.ID := 'demo-team';
  tm.Name := '测试团队';
  tm.PhaseGate := True;
  SetLength(tm.Members, 2);
  tm.Members[0] := NewTeamMember;
  tm.Members[0].Expert := 'p1';
  tm.Members[0].Phase := 1;
  tm.Members[0].Role := '分析';
  tm.Members[1] := NewTeamMember;
  tm.Members[1].Expert := 'p2';
  tm.Members[1].Phase := 2;
  tm.Members[1].Role := '复核';

  dp := TJSONObject.Create;
  dp.Add('script', 'market');
  dp.Add('action', 'pack');
  dp.Add('out', '{code}_data.md');
  tm.DataPack := dp;

  store.AddTeam(tm);
  err := '';
end;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  { 造一个独立的数据根，不动现有 demo 的数据 }
  root := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\packread';
  dataRoot := IncludeTrailingPathDelimiter(root) + '.wzxp';
  if DirectoryExists(root) then
    RemoveDirTree(root);
  ForceDirectories(dataRoot);

  store := TExpertStore.Create(dataRoot);
  try
    store.Load(e);

    { 必须有团队且声明了 datapack，否则 PrefetchForTest 会跳过 }
    CreateDemoTeam(store, e);
    if not store.Save(e) then
    begin
      Writeln('保存配置失败：', e);
      Halt(1);
    end;
    prov := TProvider.Create;
    try
      prov.Model := 'stub';

      run := TRealTeamRun.Create(store, prov, 'demo-team',
        '分析 600519');
      try
        Writeln('== 数据包应落在数据根下');
        packPath := run.PrefetchForTest('分析 600519', note);
        Writeln('  note: ', note);
        Chk(packPath <> '', '取到了数据包');
        if packPath <> '' then
        begin
          Chk(Pos(ExpandFileName(dataRoot), ExpandFileName(packPath)) = 1,
            '路径在数据根下：' + packPath);
          Chk(FileExists(packPath), '文件存在');
        end;

        Writeln;
        Writeln('== 成员用这个路径能读到（关键：白名单要放行）');
        { 模拟成员的 Registry：WorkDir 设成别处，只靠注入的数据根放行 }
        reg := TRegistry.Create;
        try
          reg.WorkDir := IncludeTrailingPathDelimiter(root) + 'work';
          ForceDirectories(reg.WorkDir);
          reg.Env := DetectSystemEnv;
          reg.ReadScopeEnforced := True;  { 验边界，得显式打开 }

          { 注入数据根——这正是 NewMemberReg 做的事 }
          SetLength(roots, 1);
          roots[0] := dataRoot;
          reg.ExtraReadRoots := roots;

          e := '';
          outText := reg.Execute('read_file',
            '{"path":"' + StringReplace(packPath, '\', '\\', [rfReplaceAll]) +
            '","limit":5}', e);
          Chk(TrimU(e) = '', 'read_file 无错误：' + Copy(e, 1, 60));
          Chk(TrimU(outText) <> '', 'read_file 有内容');
        finally
          reg.Free;
        end;

        Writeln;
        Writeln('== 不注入数据根时应当被拒绝（确认边界仍在）');
        reg := TRegistry.Create;
        try
          reg.WorkDir := IncludeTrailingPathDelimiter(root) + 'work';
          reg.Env := DetectSystemEnv;
          { 边界默认只对子 AGENT 启用，这里验边界本身，显式打开 }
          reg.ReadScopeEnforced := True;
          SetLength(roots, 0);
          reg.ExtraReadRoots := roots;

          e := '';
          outText := reg.Execute('read_file',
            '{"path":"' + StringReplace(packPath, '\', '\\', [rfReplaceAll]) +
            '"}', e);
          Chk(Pos('拒绝', e) > 0, '未注入数据根时被拒绝');
        finally
          reg.Free;
        end;
      finally
        run.Free;
      end;
    finally
      prov.Free;
    end;
  finally
    store.Free;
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
