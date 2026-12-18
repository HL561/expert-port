program tpath;
{ 子 AGENT 生成文件的路径是怎么定的。

  完整链路：
    <数据根>\experts\teams\<团队ID>\out\<runID>\<阶段号>-<专家ID>.md

  这个测试把每一段都验一遍，重点是两个「清洗」函数：
  专家 ID 里的非法字符会被替换，而中文专家 ID 会整个落空 ——
  后者是历史 bug（原来用 TrimU 判断"是不是空的"，永远不成立）。 }

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

uses
  SysUtils, Classes,
  wxutil, wxjson, wxtypes, wxexpert;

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
  root, e, got: string;
  store: TExpertStore;
  t: TTeamCfg;
  ex: TExpertCfg;

begin
  DefaultSystemCodePage := CP_UTF8;
  bad := 0;

  root := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\pathtest\.wzxp';
  if DirectoryExists(root) then
    RemoveDirTree(ExtractFileDir(root));
  ForceDirectories(root);

  store := TExpertStore.Create(root);
  try
    store.Load(e);

    Writeln('== 数据根与各层目录');
    Writeln('  ExpertsRoot = ', store.ExpertsRoot);
    { 构造函数里 FDir := dataRoot + 'experts'：
      传进去的是「数据根」，ExpertsRoot 是它下面的 experts 子目录。
      产出、配置都在 ExpertsRoot 下面。 }
    Chk(Pos(PathDelim + 'experts', store.ExpertsRoot) > 0,
      '★ ExpertsRoot = 传入root + experts（多一层）');

    Writeln('  OutDir      = ', store.OutDir);
    Chk(Pos(PathDelim + 'out', store.OutDir) > 0, '单专家产出目录在 out\');

    Writeln('  TeamDir     = ', store.TeamDir('ta-debate'));
    Chk(Pos('teams', store.TeamDir('ta-debate')) > 0, '团队目录在 teams\ 下');

    Writeln('  TeamOutDir  = ', store.TeamOutDir('ta-debate'));
    Chk(Pos(PathDelim + 'out', store.TeamOutDir('ta-debate')) > 0,
      '团队产出目录在 out\ 下');

    Writeln('  TeamRunsDir = ', store.TeamRunsDir('ta-debate'));
    Chk(Pos(PathDelim + 'runs', store.TeamRunsDir('ta-debate')) > 0,
      '运行记录在 runs\ 下');

    Writeln;
    Writeln('== runID 格式（yyyymmdd-hhnnss-xxxx）');
    got := store.NewRunID;
    Writeln('  ', got);
    Chk(Length(got) = 20, '长度 20');
    Chk(got[9] = '-', '第 9 位是 -');
    Chk(got[16] = '-', '第 16 位是 -');

    Writeln;
    Writeln('== 专家 ID 清洗（目录名）');
    Chk(store.TeamDir('ta-bull') <> store.TeamDir('..'), '.. 不会穿越');
    { SafeFileName('') 返回 'session'，所以 DirNameOf 里那句
      「if s = '' then s := '_unknown'」其实走不到 —— 记录在案 }
    Writeln('  TeamDir('''') = ', store.TeamDir(''));
    Chk(Pos('session', store.TeamDir('')) > 0,
      '空 ID → session（SafeFileName 的兜底值）');
    Chk(Pos('a_b', store.TeamDir('a/b')) > 0, '/ 被换成 _');
    Chk(Pos('a_b', store.TeamDir('a:b')) > 0, ': 被换成 _');

    Writeln;
    Writeln('== 文件名主干清洗（SafeFileStem）');
    Chk(SafeFileStem('ta-bull') = 'ta-bull', '英文 ID 原样保留');
    Chk(SafeFileStem('1-a_b') = '1-a_b', '数字下划线原样保留');
    Chk(SafeFileStem('中文专家') = '', '★ 纯中文 → 空（→ 调用方回落 member）');
    Chk(SafeFileStem('..') = '', '★ .. → 空（防目录穿越）');
    Chk(SafeFileStem('.') = '', '★ . → 空');
    Chk(SafeFileStem('a b') = 'a_b', '空格 → 下划线');
    Chk(SafeFileStem('a/b') = 'a_b', '/ → 下划线');
  finally
    store.Free;
  end;

  Writeln;
  Writeln('== 实际落盘路径（WriteMemberReport）');
  root := IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK\pathtest\out';
  got := WriteMemberReport(
    IncludeTrailingPathDelimiter(root) + '20261215-120000-abcd',
    '1-ta-bull', '多头研究员', '20261215-120000-abcd', '分析 600519',
    '正文内容', '阶段 1', 58766);
  Writeln('  ', got);
  Chk(got <> '', '写盘成功');
  Chk(Pos('20261215-120000-abcd', got) > 0, '路径含 runID');
  Chk(Pos('1-ta-bull.md', got) > 0, '文件名是 <阶段号>-<专家ID>.md');
  Chk(FileExistsU(got), '文件真的存在');

  Writeln;
  Writeln('== 文件内容头（可溯源）');
  Writeln(ReadFileText(got));

  Writeln('== 空正文不写盘');
  got := WriteMemberReport(root, 'x', 'x', 'r', 't', '', '', 0);
  Chk(got = '', '空正文返回空串，不生成文件');

  Writeln('== 中文专家 ID 回落到 member');
  got := WriteMemberReport(root, SafeFileStem('中文专家'), '中文专家',
    'run1', 't', 'body', '', 0);
  Writeln('  ', got);
  Chk(Pos('member.md', got) > 0, '★ 中文 ID 落成 member.md 而不是一串下划线');

  RemoveDirTree(IncludeTrailingPathDelimiter(GetCurrentDir) + 'WORK');
  Writeln;
  if bad = 0 then
    Writeln('RESULT: ALL PASSED')
  else
  begin
    Writeln('RESULT: FAILED（', bad, ' 项）');
    Halt(1);
  end;
end.
