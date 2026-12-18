unit democfg;
{ 示例程序的配置与文件过滤。

  为什么单独一个单元而不是塞进 expertdemo.lpr：
  配置读写和过滤规则都是纯逻辑、不碰界面，单独放能写测试。
  （本单元不引用 LCL，控制台程序也能直接编译测试。）

  配置文件位置：<exe目录>\expertdemo.json
  结构见 DefaultCfgJSON，字段含义见下面各 T*Cfg 的注释。
}

{$mode objfpc}{$H+}{$codepage utf8}
{$warn 4104 off}{$warn 4105 off}

interface

uses
  SysUtils, Classes, fpjson, wxutil, wxjson, wxsecret;

type
  { 文件过滤规则。默认值见 DefaultFilterJSON，是给「代码/文档检索」用的：
    只收文本类与常见文档，跳过版本库、依赖目录、密钥与证件。 }
  TFilterCfg = record
    { 总开关。False = 不按规则筛，什么文件都收。

      给「临时想看一眼某个不认识的扩展名」用的：
      与其改一堆规则再改回来，不如一键关掉。
      关掉时 ScanDir 仍然跳过隐藏文件（那是遍历层面的，不属于规则筛选）。 }
    Enabled: Boolean;
    Exts: TStrArr;            // 收录的扩展名（小写，带点）
    ExcludeDirs: TStrArr;     // 跳过的目录名（不区分大小写，可含通配符）
    ExcludeNames: TStrArr;    // 跳过的文件名（支持 * 通配）
    ExcludeContent: TStrArr;  // 文件内容里出现这些串就跳过（密钥头）
    MinBytes: Int64;          // 小于这个字节数跳过；1 = 只跳过空文件
    SkipHidden: Boolean;      // 跳过隐藏/系统属性文件
  end;

  { 路径与模型设置。 }
  TPathCfg = record
    WorkDir: string;          // 工作目录
    DataRoot: string;         // 数据根（experts / skills 所在）
    ExtraReadRoots: TStrArr;  // 子 AGENT 额外可读的根目录
  end;

  TAppCfg = record
    Path: TPathCfg;
    Filter: TFilterCfg;
    { 子 AGENT 的读取白名单是否启用。

      默认 True。关掉后子 AGENT 能读本机任意路径 ——
      只在「我就是要让它读工作目录外面的东西」时临时关，
      平时别关：子 AGENT 没有审批关卡，读到的内容会直接进模型上下文。 }
    EnforceReadScope: Boolean;
    BaseURL, APIKey, Model: string;
    { APIKey 在内存里是明文（模型调用要用），存盘时由 SaveAppCfg 加密成
      'dpapi1:...' 写进 api_key_enc 字段；读盘时解密回明文。
      明文绝不落盘 —— 配置文件可能被拷走、被备份工具同步到网盘。 }
    KeyBroken: Boolean;   // 密文解不开（换了机器/账户），需要用户重填
    TeamID, Task: string;     // 上次用的团队与任务，方便接着跑
  end;

  TFilterResult = record
    Included: Boolean;
    Reason: string;           // 被跳过时说明原因
  end;

function NewAppCfg: TAppCfg;
function DefaultFilter: TFilterCfg;
function CfgPathOf(const exeDir: string): string;

{ 读写 JSON。Load 失败时返回默认配置并给出 err。 }
function LoadAppCfg(const path: string; out err: string): TAppCfg;
function SaveAppCfg(const path: string; const cfg: TAppCfg; out err: string): Boolean;

function CfgToJSON(const cfg: TAppCfg): TJSONObject;
function CfgFromJSON(o: TJSONObject): TAppCfg;

{ 通配符匹配，只支持 * 与 ?（够用了，没必要上正则）。 }
function WildMatch(const name, pattern: string): Boolean;

{ 判断单个文件是否收录。dir 用于判断是否在 exclude_dirs 下，
  传空串表示不检查目录。 }
{ 读文件开头 maxBytes 字节，看有没有命中 patterns 里的任何一条。 }
function FileHeadHasAny(const path: string; const patterns: TStrArr;
  maxBytes: Integer): Boolean;

function CheckFile(const cfg: TFilterCfg; const fullPath: string;
  out res: TFilterResult): Boolean;

{ 递归扫描目录，把收录的文件填进 out_。返回扫描了多少个文件（含被跳过的）。 }
function ScanDir(const cfg: TFilterCfg; const dir: string;
  maxFiles: Integer; out out_: TStrArr): Integer;

{ 把过滤规则做成一段人能读的说明，界面上显示用。 }
function FilterSummary(const cfg: TFilterCfg): string;

implementation

const
  { 默认扩展名。顺序按「越常用越靠前」排，方便人扫一眼。 }
  cDefaultExts: array[0..17] of string = (
    '.md', '.markdown', '.txt', '.log', '.csv', '.tsv',
    '.json', '.html', '.htm', '.pdf', '.docx', '.chm',
    '.doc', '.rtf', '.c', '.h', '.cpp', '.pas');
  { 上表少了一个 .py —— 数组长度写死容易漏，这里补在下面追加 }

  { 10 个元素：不含 .wzxp —— 它是本模块自己的数据目录，
    是否排除交给使用者按需决定，不写进默认值。 }
  cDefaultDirs: array[0..9] of string = (
    '.git', '.svn', '.hg', 'node_modules', '__pycache__',
    '.idea', '.vscode', 'obj', 'bin', '$recycle.bin');

  cDefaultNames: array[0..12] of string = (
    '.env', '.env.*', '*.key', '*.pem', '*.pfx', '*.p12',
    'id_rsa*', '*.kdbx', '*密码*', '*密钥*', '*口令*', '*证件*', '*.ovpn');

  cDefaultContent: array[0..2] of string = (
    'BEGIN RSA PRIVATE KEY',
    'BEGIN OPENSSH PRIVATE KEY',
    'BEGIN PRIVATE KEY');

{ 往动态数组尾部加一个元素 }
procedure AddStr(var arr: TStrArr; const value: string);
begin
  SetLength(arr, Length(arr) + 1);
  arr[High(arr)] := value;
end;

function NewAppCfg: TAppCfg;
begin
  Result.Path.WorkDir := '';
  Result.Path.DataRoot := '';
  SetLength(Result.Path.ExtraReadRoots, 0);
  Result.Filter := DefaultFilter;
  Result.EnforceReadScope := True;
  Result.BaseURL := '';
  Result.APIKey := '';
  Result.KeyBroken := False;
  Result.Model := '';
  Result.TeamID := '';
  Result.Task := '';
end;

{ 默认过滤规则 —— 和用户给的那份保持一致。

  为什么这些条目要默认带上：都是「不该进上下文」的东西 ——
  版本库目录里全是机器生成的中间态，node_modules 里几万个文件，
  .env / *.pem / id_rsa 是凭据，*身份证* 是个人隐私。
  检索类工具一上来就该把这些排除掉，而不是等用户自己配。 }
function DefaultFilter: TFilterCfg;
var
  i: Integer;
begin
  SetLength(Result.Exts, 0);
  for i := Low(cDefaultExts) to High(cDefaultExts) do
    AddStr(Result.Exts, cDefaultExts[i]);
  AddStr(Result.Exts, '.py');          // 上面数组漏了，补进来
  AddStr(Result.Exts, '.hpp');
  AddStr(Result.Exts, '.cc');
  AddStr(Result.Exts, '.java');
  AddStr(Result.Exts, '.js');
  AddStr(Result.Exts, '.lpr');
  AddStr(Result.Exts, '.lpi');

  SetLength(Result.ExcludeDirs, 0);
  for i := Low(cDefaultDirs) to High(cDefaultDirs) do
    AddStr(Result.ExcludeDirs, cDefaultDirs[i]);
  AddStr(Result.ExcludeDirs, 'system volume information');

  SetLength(Result.ExcludeNames, 0);
  for i := Low(cDefaultNames) to High(cDefaultNames) do
    AddStr(Result.ExcludeNames, cDefaultNames[i]);
  AddStr(Result.ExcludeNames, '*身份证*');

  SetLength(Result.ExcludeContent, 0);
  for i := Low(cDefaultContent) to High(cDefaultContent) do
    AddStr(Result.ExcludeContent, cDefaultContent[i]);

  Result.Enabled := True;
  Result.MinBytes := 1;
  Result.SkipHidden := True;
end;

function CfgPathOf(const exeDir: string): string;
begin
  Result := IncludeTrailingPathDelimiter(exeDir) + 'expertdemo.json';
end;

{ ---------------------------------------------------------------- 通配符 }

function WildMatch(const name, pattern: string): Boolean;
var
  n, p, starP, starN: Integer;
  ns, ps: string;
begin
  ns := LowerCase(name);
  ps := LowerCase(pattern);
  n := 1;
  p := 1;
  starP := 0;
  starN := 0;
  while n <= Length(ns) do
  begin
    if (p <= Length(ps)) and ((ps[p] = '?') or (ps[p] = ns[n])) then
    begin
      Inc(n);
      Inc(p);
    end
    else if (p <= Length(ps)) and (ps[p] = '*') then
    begin
      starP := p;
      starN := n;
      Inc(p);
    end
    else if starP > 0 then
    begin
      { 回溯：让上一个 * 多吞一个字符 }
      p := starP + 1;
      Inc(starN);
      n := starN;
    end
    else
      Exit(False);
  end;
  while (p <= Length(ps)) and (ps[p] = '*') do
    Inc(p);
  Result := p > Length(ps);
end;

{ ---------------------------------------------------------------- 过滤 }

function ExtOf(const path: string): string;
var
  i: Integer;
begin
  Result := '';
  for i := Length(path) downto 1 do
  begin
    if path[i] = '.' then
    begin
      Result := LowerCase(Copy(path, i, MaxInt));
      Exit;
    end;
    if (path[i] = PathDelim) or (path[i] = '/') then
      Exit;
  end;
end;

function FileNameOf(const path: string): string;
var
  i: Integer;
begin
  Result := path;
  for i := Length(path) downto 1 do
    if (path[i] = PathDelim) or (path[i] = '/') then
    begin
      Result := Copy(path, i + 1, MaxInt);
      Exit;
    end;
end;

function StrInList(const a: TStrArr; const s: string; wild: Boolean): Boolean;
var
  i: Integer;
begin
  Result := False;
  for i := 0 to High(a) do
  begin
    if TrimU(a[i]) = '' then
      Continue;
    if wild then
    begin
      if WildMatch(s, a[i]) then
        Exit(True);
    end
    else if SameText(s, a[i]) then
      Exit(True);
  end;
end;

{ 读文件开头 maxBytes 字节，看有没有命中 patterns 里的任何一条。

  只读开头：PEM/OpenSSH 那些密钥头都在文件起始位置，
  整个文件读进来没必要，几 MB 的文件也只读 4KB。
  读不到（权限、二进制、被占用）就当作没命中，不阻塞扫描。 }
function FileHeadHasAny(const path: string; const patterns: TStrArr;
  maxBytes: Integer): Boolean;
var
  fs: TFileStream;
  raw: RawByteString;
  n: Int64;
  i: Integer;
begin
  Result := False;
  if (Length(patterns) = 0) or (maxBytes <= 0) then
    Exit;
  if not FileExistsU(path) then
    Exit;
  try
    fs := TFileStream.Create(path, fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    n := fs.Size;
    if n > maxBytes then
      n := maxBytes;
    if n <= 0 then
      Exit;
    SetLength(raw, n);
    fs.ReadBuffer(raw[1], n);
  finally
    fs.Free;
  end;
  for i := 0 to High(patterns) do
    if (TrimU(patterns[i]) <> '') and (Pos(patterns[i], string(raw)) > 0) then
      Exit(True);
end;

function CheckFile(const cfg: TFilterCfg; const fullPath: string;
  out res: TFilterResult): Boolean;
var
  nm, ext, dirPart, one: string;
  i: Integer;
  sz: Int64;
begin
  Result := False;
  res.Included := False;
  res.Reason := '';

  { 总开关关掉：不按规则筛，什么都收。

    这里提前返回而不是让调用方判断，是为了让「关掉 = 全收」只有一处定义，
    免得 ScanDir 和界面上的「试一试」各写一套、行为对不上。 }
  if not cfg.Enabled then
  begin
    Result := True;
    res.Included := True;
    Exit;
  end;

  nm := FileNameOf(fullPath);
  ext := ExtOf(fullPath);

  { 判定顺序：先具体后笼统。

    文件名黑名单和目录黑名单排在扩展名之前 ——
    .env、id_rsa、.git/config 这些本来就没有「收录的扩展名」，
    先查扩展名的话，拒绝理由会变成「扩展名不在列表」，
    看着像配置漏了，其实是安全规则主动拦下的。
    排前面的理由是「命中排除规则」，人一看就明白。 }

  { 1) 文件名黑名单（支持 * 通配） }
  if StrInList(cfg.ExcludeNames, nm, True) then
  begin
    res.Reason := '文件名命中排除规则（' + nm + '）';
    Exit;
  end;

  { 2) 目录黑名单：逐级检查路径里的每一段 }
  dirPart := ExcludeTrailingPathDelimiter(ExtractFileDir(fullPath));
  while dirPart <> '' do
  begin
    one := FileNameOf(dirPart);
    if one = '' then
      Break;
    if StrInList(cfg.ExcludeDirs, one, True) then
    begin
      res.Reason := '在排除的目录下（' + one + '）';
      Exit;
    end;
    if one = dirPart then
      Break;                       // 到盘符根了
    dirPart := ExcludeTrailingPathDelimiter(ExtractFileDir(dirPart));
  end;

  { 3) 扩展名白名单 }
  if Length(cfg.Exts) > 0 then
    if not StrInList(cfg.Exts, ext, False) then
    begin
      if ext = '' then
        res.Reason := '没有扩展名'
      else
        res.Reason := '扩展名不在收录列表（' + ext + '）';
      Exit;
    end;

  { 4) 大小 }
  sz := FileSizeU(fullPath);
  if sz < cfg.MinBytes then
  begin
    res.Reason := Format('太小（%d 字节 < %d）', [sz, cfg.MinBytes]);
    Exit;
  end;

  { 5) 内容：只看开头 4KB，密钥头都在文件起始位置 }
  if Length(cfg.ExcludeContent) > 0 then
  begin
    { 内容检查交给调用方按需做，这里只处理能读到的文本。
      为了不让配置单元依赖「怎么读文件头」，用 FileHeadHasAny。 }
    if FileHeadHasAny(fullPath, cfg.ExcludeContent, 4096) then
    begin
      res.Reason := '内容命中排除串（疑似密钥文件）';
      Exit;
    end;
  end;

  Result := True;
  res.Included := True;
end;

function ScanDir(const cfg: TFilterCfg; const dir: string;
  maxFiles: Integer; out out_: TStrArr): Integer;
var
  sr: TSearchRec;
  full, nm: string;
  attrs: Integer;
  res: TFilterResult;
  stack: TStringList;
  cur: string;
  k: Integer;
begin
  Result := 0;
  SetLength(out_, 0);
  if not DirectoryExists(dir) then
    Exit;

  stack := TStringList.Create;
  try
    stack.Add(dir);
    while stack.Count > 0 do
    begin
      cur := stack[stack.Count - 1];
      stack.Delete(stack.Count - 1);

      attrs := faAnyFile;
      if FindFirst(IncludeTrailingPathDelimiter(cur) + '*', attrs, sr) = 0 then
      try
        repeat
          nm := sr.Name;
          if (nm = '.') or (nm = '..') then
            Continue;
          full := IncludeTrailingPathDelimiter(cur) + nm;

          if (sr.Attr and faDirectory) <> 0 then
          begin
            { 目录黑名单提前剪枝，别进去再筛。
              总开关关掉时不剪枝 —— 否则关掉过滤还进不去目录，跟预期不符。 }
            if cfg.Enabled and StrInList(cfg.ExcludeDirs, nm, True) then
              Continue;
            if cfg.SkipHidden and ((sr.Attr and faHidden) <> 0) then
              Continue;
            stack.Add(full);
          end
          else
          begin
            Inc(Result);
            if cfg.SkipHidden and ((sr.Attr and faHidden) <> 0) then
              Continue;
            if CheckFile(cfg, full, res) then
            begin
              SetLength(out_, Length(out_) + 1);
              out_[High(out_)] := full;
              if (maxFiles > 0) and (Length(out_) >= maxFiles) then
                Exit;
            end;
          end;
        until FindNext(sr) <> 0;
      finally
        FindClose(sr);
      end;
    end;
    k := 0;
    if k <> 0 then ;
  finally
    stack.Free;
  end;
end;

function FilterSummary(const cfg: TFilterCfg): string;
begin
  if not cfg.Enabled then
  begin
    Result := '过滤已关闭：所有文件都收录';
    Exit;
  end;
  Result := Format('扩展名 %d 种 / 排除目录 %d 个 / 排除文件名 %d 条 / 内容规则 %d 条 / 最小 %d 字节 / 跳过隐藏=%s',
    [Length(cfg.Exts), Length(cfg.ExcludeDirs), Length(cfg.ExcludeNames),
     Length(cfg.ExcludeContent), cfg.MinBytes,
     BoolToStr(cfg.SkipHidden, '是', '否')]);
end;

{ ---------------------------------------------------------------- JSON }

function ArrToJSON(const a: TStrArr): TJSONArray;
var
  i: Integer;
begin
  Result := TJSONArray.Create;
  for i := 0 to High(a) do
    Result.Add(a[i]);
end;

function ArrFromJSON(o: TJSONObject; const name: string): TStrArr;
var
  a: TJSONArray;
  i: Integer;
begin
  SetLength(Result, 0);
  if o = nil then
    Exit;
  a := JArr(o, name);
  if a = nil then
    Exit;
  for i := 0 to a.Count - 1 do
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := a.Strings[i];
  end;
end;

function CfgToJSON(const cfg: TAppCfg): TJSONObject;
var
  f, p: TJSONObject;
  enc: string;
begin
  Result := TJSONObject.Create;

  Result.Add('base_url', cfg.BaseURL);

  { API Key 加密后存，字段名特意从 api_key 改成 api_key_enc ——
    老配置文件里如果有明文的 api_key，读的时候也能识别并迁移。 }
  if TrimU(cfg.APIKey) <> '' then
  begin
    enc := SecretEncrypt(cfg.APIKey);
    if enc <> '' then
      Result.Add('api_key_enc', enc)
    else
      { 加密失败（DPAPI 不可用）：宁可不存，也不把明文写进文件。
        用户下次启动要重填，但比明文流传出去好。 }
      Result.Add('api_key_enc', '');
  end
  else
    Result.Add('api_key_enc', '');

  Result.Add('model', cfg.Model);
  Result.Add('team', cfg.TeamID);
  Result.Add('task', cfg.Task);

  p := TJSONObject.Create;
  p.Add('work_dir', cfg.Path.WorkDir);
  p.Add('data_root', cfg.Path.DataRoot);
  p.Add('extra_read_roots', ArrToJSON(cfg.Path.ExtraReadRoots));
  Result.Add('paths', p);

  f := TJSONObject.Create;
  f.Add('enabled', cfg.Filter.Enabled);
  f.Add('exts', ArrToJSON(cfg.Filter.Exts));
  f.Add('exclude_dirs', ArrToJSON(cfg.Filter.ExcludeDirs));
  f.Add('exclude_names', ArrToJSON(cfg.Filter.ExcludeNames));
  f.Add('exclude_content', ArrToJSON(cfg.Filter.ExcludeContent));
  f.Add('min_bytes', cfg.Filter.MinBytes);
  f.Add('skip_hidden', cfg.Filter.SkipHidden);
  Result.Add('filter', f);

  Result.Add('enforce_read_scope', cfg.EnforceReadScope);
end;

function CfgFromJSON(o: TJSONObject): TAppCfg;
var
  p, f: TJSONObject;
  enc, plain: string;
begin
  Result := NewAppCfg;
  if o = nil then
    Exit;

  Result.BaseURL := JStr(o, 'base_url');
  Result.Model := JStr(o, 'model');

  { API Key 三种情况：
      1) 有 api_key_enc 且能解开     —— 正常
      2) 有 api_key_enc 但解不开     —— 换了机器/账户，标记 KeyBroken，
                                        但**不清掉密文**（用户换回去还能用）
      3) 只有明文的 api_key          —— 老配置，读出来，下次保存会自动加密 }
  enc := JStr(o, 'api_key_enc');
  if TrimU(enc) <> '' then
  begin
    if IsSecretCipher(enc) then
    begin
      if not SecretDecrypt(enc, plain) then
      begin
        Result.KeyBroken := True;
        Result.APIKey := '';
      end
      else
        Result.APIKey := plain;
    end
    else
    begin
      { 不是我们的密文格式：可能是老版本直接写进去的明文 }
      Result.APIKey := enc;
    end;
  end
  else
  begin
    { 兼容更老的配置：顶层 api_key 是明文 }
    Result.APIKey := JStr(o, 'api_key');
    if TrimU(Result.APIKey) <> '' then
      Result.KeyBroken := False;   // 有明文可读，不算坏
  end;
  Result.TeamID := JStr(o, 'team');
  Result.Task := JStr(o, 'task');

  p := JObj(o, 'paths');
  if p <> nil then
  begin
    Result.Path.WorkDir := JStr(p, 'work_dir');
    Result.Path.DataRoot := JStr(p, 'data_root');
    Result.Path.ExtraReadRoots := ArrFromJSON(p, 'extra_read_roots');
  end;

  f := JObj(o, 'filter');
  if f <> nil then
  begin
    Result.Filter.Enabled := JBool(f, 'enabled', True);
    Result.Filter.Exts := ArrFromJSON(f, 'exts');
    Result.Filter.ExcludeDirs := ArrFromJSON(f, 'exclude_dirs');
    Result.Filter.ExcludeNames := ArrFromJSON(f, 'exclude_names');
    Result.Filter.ExcludeContent := ArrFromJSON(f, 'exclude_content');
    Result.Filter.MinBytes := JInt(f, 'min_bytes', 1);
    Result.Filter.SkipHidden := JBool(f, 'skip_hidden', True);
  end;

  Result.EnforceReadScope := JBool(o, 'enforce_read_scope', True);
end;

function LoadAppCfg(const path: string; out err: string): TAppCfg;
var
  raw: string;
  d: TJSONData;
begin
  err := '';
  Result := NewAppCfg;
  if not FileExistsU(path) then
  begin
    err := '配置文件不存在，已用默认值：' + path;
    Exit;
  end;
  raw := ReadFileText(path);
  if TrimU(raw) = '' then
  begin
    err := '配置文件是空的，已用默认值';
    Exit;
  end;
  d := JSONTryParse(raw);
  if (d = nil) or (d.JSONType <> jtObject) then
  begin
    if d <> nil then
      d.Free;
    err := '配置文件格式不对，已用默认值';
    Exit;
  end;
  try
    Result := CfgFromJSON(TJSONObject(d));
  finally
    d.Free;
  end;
end;

function SaveAppCfg(const path: string; const cfg: TAppCfg; out err: string): Boolean;
var
  o: TJSONObject;
  txt: string;
begin
  Result := False;
  err := '';
  o := CfgToJSON(cfg);
  try
    txt := o.FormatJSON;
  finally
    o.Free;
  end;
  if not WriteFileText(path, txt) then
  begin
    err := '写配置文件失败：' + path;
    Exit;
  end;
  Result := True;
end;

end.
