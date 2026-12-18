# expert-port

[中文](README.md)

**Expert / Expert Team** module, shipped with a **runnable GUI demo**.

## Layout

```
expert-port\
├─ src\      26 .pas files (6 core + 20 dependencies, 28074 lines / 839 KB)
├─ skills\   4 skills (members depend on these for data access)
├─ config\   Config templates (100 experts / 30 teams)
│   ├─ experts.json / teams.json / mode.json
│   ├─ members-skeleton\  100 expert directory skeletons
│   ├─ teams-skeleton\     30 team directory skeletons
│   └─ README.md           Why skeletons, how to use the templates
├─ demo\     GUI sample host program (source + build script)
├─ docs\     Documentation
├─ tests\    11 test sources
├─ build.bat Compile verification script
├─ LICENSE   MIT
└─ README.md / README.en.md
```

## Documentation

| Document | What it covers |
|---|---|
| `docs\快速上手.en.md` | **Build a runnable team in 5 minutes** (start here) |
| `docs\config专家与团队说明.en.md` | All 100 experts / 30 teams described one by one |
| `docs\专家与团队模式指南.en.md` | Concepts / implementation / skills / creation / debugging / testing |
| `docs\模块说明.en.md` | Module composition, dependency analysis, integration checklist |

`docs\README.en.md` is a problem-oriented index.

## Compile verification

```bat
build.bat
```

It compiles the 6 core units in sequence. All passing means the code is complete and all dependencies are present.

## Running the demo

```bat
cd demo
build-demo.bat       REM build expertdemo.exe (exe not shipped)
expertdemo.exe
```

Five buttons on the window:

| Button | Purpose |
|---|---|
| Manage experts & teams | Opens the module's full management UI (experts / teams / trial run, three tabs) |
| Trial run a team | Opens the team monitor window with the flow chart and phase orchestration |
| Configure model | Enter BaseURL / Key / Model (valid for this run only) |
| Appearance & language | Theme (4 presets) / language (Chinese-English / follow system) / font and size |
| Initialize sample data | Writes 2 experts + 1 two-phase team |

### Appearance & language

The demo showcases two UI capabilities built into the module:

**Themes** (`wxtheme`): 4 palettes — Graphite / Sandstone /
Porcelain / Midnight. The demo defaults to **Sandstone** (light, good for
screenshots in docs); the module itself defaults to Graphite. One click applies
immediately, no saving needed:

```pascal
old := CurrentTheme;
ApplyTheme(id);          // change the global palette
RestyleTree(Self, old);  // remap existing controls from the old colors
```

`ApplyTheme` only changes the palette table — controls already painted do not
update automatically, so you must call `RestyleTree` to map each old color to
the new one.

**Language** (`wxi18n`): `Tr('中文', 'English')` keeps both languages together:

```pascal
Caption := Tr('管理专家与团队', 'Experts && teams');
```

Three modes: follow system / Chinese / English. `lmAuto` decides from the
system language, so Chinese Windows defaults to Chinese and English systems
to English.

**Fonts**: `ApplyFontSettings(uiFont, monoFont, basePt, dialogPt)`.
Point size ranges 8–11 (`cMinUiPt`..`cMaxUiPt`).

After changing language or font, every visible string must be fetched again.
The demo's `RebuildUi` tears down and rebuilds the whole block — cheapest for
small UIs; a complex UI like the main program must reset text per control, or
let the controls respond themselves.

**Note**: `wxtheme` already calls `InitThemes` / `ApplyTheme` / `InitWxFonts`
in its initialization section. Merely using the unit applies them; do not call
them again manually (those two functions live in the implementation section
and are not reachable from outside).

**Works without a Key**: a trial run goes through simulation mode — flow
chart, phase gates and parallel orchestration still run, just without calling
the model. With a Key it is a real run, and output lands in
`.wzxp\experts\teams\demo-team\out\<runID>\`.

Sample data can also be written from the command line (no UI needed):

```bat
expertdemo.exe --seed                 REM write sample experts and teams
expertdemo.exe --seed --quiet         REM quiet
expertdemo.exe --seed --root=D:\data  REM specify data root
expertdemo.exe --help
```

## Skills: the prerequisite for member data access

Members have **no** shell / python; the only way to fetch data is `run_script`,
which can only execute scripts inside skill directories. So the skills must be
shipped together.

```
skills\
├─ wzxp-market-data\   Market data (market.py) ★ required by stock teams
├─ wzxp-create-expert\ Rules for creating experts/teams
├─ wzxp-team-member\   Member prompt conventions
└─ pdf\                PDF handling (referenced by some experts)
```

Verify the skills work:

```bat
cd skills\wzxp-market-data
python market.py --list-actions      REM prints the action list as JSON
python market.py quote 600519        REM prints a live quote
```

The action whitelist is **self-reported by the script** (`--list-actions`),
not hardcoded in the program — adding an action only changes the script, with
no recompilation.

## Minimal port (team execution only, no UI)

12 required units:

```
wxexpert.pas     Expert/team config
wxteamrun.pas    Execution engine
wxprovider.pas   Model calls
wxtools.pas      Tool layer
wxskills.pas     Skill library
wxutil.pas       Basic utilities
wxjson.pas       JSON
wxtypes.pas      Common types
wxlog.pas        Logging
wxsecret.pas     Key encryption
wxhttp.pas       HTTP
wxsysenv.pas     Environment detection
```

UI units can be dropped: `wxteamflow / wxflowview / wxflowstore / wxexpdlg / wxmonitor`.

At minimum ship `wzxp-market-data` (or your own data script) among the skills.

## Minimal code to launch a team

```pascal
uses wxexpert, wxprovider, wxteamrun, wxskills, wxtools, wxsysenv, wxlog;

var
  store: TExpertStore;
  prov: TProvider;
  reg: TRegistry;
  skills: TSkillStore;
  run: TRealTeamRun;
  err: string;
begin
  LogInit('');

  // 1. Config: data root\experts\ needs experts.json / teams.json / mode.json
  store := TExpertStore.Create('D:\data\.wzxp');
  if not store.Load(err) then
  begin
    WriteLn('Config load failed: ', err);
    Halt(1);
  end;

  // 2. Model
  prov := TProvider.Create;
  prov.BaseURL := 'https://api.example.com/v1';
  prov.APIKey  := 'sk-...';
  prov.Model   := 'your-model';
  prov.Stream  := False;
  prov.ContextWindow := 128000;

  // 3. Skills — members fetch data through this; wrong path means no data
  skills := TSkillStore.Create('D:\data\.wzxp\skills');
  skills.SetEnabled(True);

  // 4. Parent Registry for members — without it members lack even read_file
  reg := TRegistry.Create;
  reg.Skills := skills;
  reg.Env := DetectSystemEnv;
  reg.SetReadOnly(True);

  // 5. Run
  run := TRealTeamRun.Create(store, prov, 'ta-debate', '分析 600519');
  try
    run.Skills := skills;
    run.BaseRegistry := reg;
    run.Start;
    while not run.Done do
      Sleep(200);
    WriteLn(run.Summary);
  finally
    run.Free;
  end;
end;
```

## Data strategy: shared or per-member

| Case | What to do |
|---|---|
| Several members need the **same** data | Main controller fetches once before dispatching, writes to disk, members use `read_file` |
| Members need **different** data | Let each member call `run_script` |

Declared in the team config with `datapack`:

```json
"datapack": {"script":"market","action":"pack","out":"{code}_data.md"}
```

Teams without `datapack` (e.g. code review) do not fetch data.

Don't let 7 members each make their own request — slow, and you'll hit API
rate limits.

## Enable logging for troubleshooting

```bat
set WZXP_LOG=1
set WZXP_LOG_LEVEL=debug
expertdemo.exe
```

Log at `<exe dir>\logs\wzxp.log`; tail it while running:

```bat
powershell -NoProfile -Command "Get-Content logs\wzxp.log -Wait -Tail 20"
```

Instrumented tags: `app` / `hub` / `agent` / `dispatch` / `script` / `team` / `flow`.

## Notes

- **Windows-only compilation**: `wxwintools` (Win32 API), `wxsecret` (DPAPI),
  `wxhttp` (WinINet), `wxtheme` (Windows font metrics) are all Windows-specific.
  A cross-platform port needs these 4 units rewritten, roughly 40% of the work.
- The demo only shows "how to wire the module up", it is not a full product:
  no sessions, no conversation history, config is not persisted to disk.
