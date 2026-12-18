# demo — GUI Sample Host Program

[中文](README.md)

Shows how to wire the expert/team modules in `..\src` into a program.

## Contents

```
demo\
├─ expertdemo.lpr      Source (single file, ~800 lines)
├─ expertdemo.lpi      Lazarus project file (openable in the Lazarus IDE)
├─ expertdemo.exe      Pre-compiled program
├─ build-demo.bat      Build script
├─ reset-demo.bat      Clear data and rebuild the sample
├─ .wzxp\              Runtime data (next to the exe, created on first run)
└─ logs\               Logs (only populated with WZXP_LOG=1)
```

## Three ways to run

**① Run the compiled program directly**

```bat
expertdemo.exe
```

**② Use the Lazarus IDE**

Double-click `expertdemo.lpi` and press F9. The project already includes all
26 units under `../src`.

**③ Build with the script**

```bat
build-demo.bat
```

**Reset to initial state** (to restore after changing data):

```bat
reset-demo.bat
```

This deletes `.wzxp\` and `logs\`, then rebuilds sample data with `--seed`.

## Command line

```bat
expertdemo.exe --seed                write sample experts and teams (2 experts + 1 team)
expertdemo.exe --seed --quiet        quiet
expertdemo.exe --seed --root=D:\data specify data root
expertdemo.exe --help                usage
```

`--seed` shows no UI, suitable for environments without a display or for
automated verification.

## The UI

Five buttons:

| Button | Purpose |
|---|---|
| Manage experts & teams | The module's built-in management UI (experts / teams / trial run, three tabs) |
| Trial run a team | Team monitor window with flow chart, phase gates, parallel orchestration |
| Configure model | Enter BaseURL / Key / Model (valid for this run only, not persisted) |
| Appearance & language | Theme (4 presets) / language (Chinese-English / follow system) / font and size |
| Initialize sample data | Write 2 experts + 1 two-phase team, overwriting same-named items |

**Works without a Key**: a trial run goes through simulation mode — flow chart,
phase gates and parallel orchestration still run, just without calling the
model and without writing output files.

---

## Generated files

Running produces the following. **The exe creates them on first run**; they're
documented here so you know what can and can't be deleted.

### `.wzxp\experts\` — expert and team config

```
.wzxp\experts\
├─ experts.json        Expert list
├─ teams.json          Team list
├─ mode.json           Run mode (team switch, parallelism cap, timeout)
├─ members\<expertID>\ One directory per expert
│   ├─ system.md        System prompt (the real prompt is here, not in JSON)
│   ├─ brief.md         One-line responsibility
│   ├─ notes.md         Notes
│   ├─ overrides.json   Per-expert model/endpoint override
│   └─ out\             This expert's historical output
├─ teams\<teamID>\     One directory per team
│   ├─ plan.md          Team description
│   ├─ members.json     Member orchestration (phase number, role name)
│   ├─ runs\            Run records
│   └─ out\<runID>\     Member output
└─ runs\               Global run records
```

**Why prompts are in .md rather than JSON**: prompts are often thousands of
characters; stuffing them into JSON means escaping newlines and painful edits.
`system.md` can be edited directly, and a restart applies it.

### What the sample data looks like

After running `--seed`:

```
members\demo-analyst\system.md    sample analyst (phase 1, organizes facts only, no judgments)
members\demo-reviewer\system.md   sample reviewer (phase 2, reads upstream then concludes)
teams\demo-team\plan.md           two-phase team description
teams\demo-team\members.json      2 members, phase 1 / phase 2
```

Both experts carry a machine-readable verdict line
`VERDICT: 偏多 | 偏空 | 中性` — downstream members use this line to get the
upstream stance quickly without reading the whole text.

### Output from a real run

After entering an API Key and doing a trial run, you additionally get:

```
.wzxp\experts\teams\demo-team\out\20261214-145214-683d\
├─ 1-demo-analyst.md     phase 1 output
└─ 2-demo-reviewer.md    phase 2 output
```

Filename form: `<phase>-<expertID>.md`. A phase 2 member's task contains the
**absolute path** of the phase 1 output so it can `read_file` it.

### `logs\` — logs

**Not written by default**. To enable:

```bat
set WZXP_LOG=1
set WZXP_LOG_LEVEL=debug
expertdemo.exe
```

Produces `logs\wzxp.log`. Tail it while running:

```bat
powershell -NoProfile -Command "Get-Content logs\wzxp.log -Wait -Tail 20"
```

### What can be deleted

| Path | Deletable? | Note |
|---|---|---|
| `.wzxp\` | Yes | Rebuilt automatically on next run; use `--seed` to restore sample data |
| `logs\` | Yes | Pure logs |
| `expertdemo.exe` | Yes | `build-demo.bat` rebuilds it |
| `..\lib\` | Yes | Intermediate build output, regenerated on rebuild |

### What must not be deleted

| Path | Why |
|---|---|
| `..\src\` | Module source |
| `..\skills\` | All member data access depends on it; without it members can't work |

---

## Default theme is Sandstone

The demo starts with **Sandstone** (light sand); the module's own default is
Graphite (dark).

```pascal
{ wxtheme's initialization section already initializes the theme, default Graphite.
  This demo is meant for people to look at, screenshot into docs, and record,
  so a light palette fits better — override once at the host entry point. }
ApplyTheme(thSandstone);
```

**Why not change the default in `wxtheme`**: that's a public unit also used by
the main program; changing it decides for every host. The theme is the host's
choice and should be set at the host layer.

To see other palettes, click "Appearance & language" — all 4 can be tried
(Graphite / Sandstone / Porcelain / Midnight), applied on one click.

## What this demo demonstrates

| Demonstration | Where to look |
|---|---|
| How the module initializes (Store / Provider / Skills / Registry) | `TDemoForm.Create` |
| Where member tool permissions come from | `FBaseReg.SetReadOnly(True)` |
| How to invoke the management UI | `OnManage` → `ShowExpertDialog` |
| How a team runs and how to see progress | `OnMonitor` → `ShowMonitorDialog` |
| Writing sample data | `SeedDemoData` (shared by UI and `--seed`) |
| Changing theme | `TSettingsForm.OnThemePick` → `ApplyTheme` + `RestyleTree` |
| Rebuilding UI after language change | `TDemoForm.RebuildUi` |
| How the skill directory is found | `FindSkillsDir` |

## What's not included

This is a **host sample**, not a full product:

- No session management, no conversation history
- Model config isn't persisted (re-enter it on every start)
- No tool calls (demonstrates teams, not conversation)
- Theme/language choices aren't remembered (`wxtheme` / `wxi18n` support storing config, not wired up here)

For the full integration, see `../docs/模块说明.en.md` and the main project's
`..\..\src\wxui.pas`.

---

## Config file and filter settings

`expertdemo.exe` reads `<exe dir>\expertdemo.json` at startup. If the file
doesn't exist, defaults are used with no error — there is no config on first
run anyway.

### UI entry points

Second row of buttons in the main window:

| Button | Purpose |
|---|---|
| **Config & filters** | Open the settings window (paths / filters / model, three tabs) |
| **Open config file** | Locate `expertdemo.json` in Explorer |

Nothing is written to disk until you click "Save" in the settings window;
"Cancel" changes not a single byte.

### Config file structure

```json
{
  "base_url": "https://api.openai.com/v1",
  "api_key_enc": "dpapi1:AQAAANCMnd8BFdERjHoAwE/Cl+sBAAAA...",
  "model": "gpt-4o-mini",
  "team": "demo-team",
  "task": "分析 600519",

  "enforce_read_scope": true,

  "paths": {
    "work_dir": "D:\\proj",
    "data_root": "D:\\proj\\.wzxp",
    "extra_read_roots": ["D:\\data\\shared"]
  },

  "filter": {
    "enabled": true,
    "exts": [".md", ".markdown", ".txt", ".log", ".csv", ".tsv",
             ".json", ".html", ".htm", ".pdf", ".docx", ".chm",
             ".doc", ".rtf", ".c", ".h", ".cpp", ".pas", ".py",
             ".hpp", ".cc", ".java", ".js", ".lpr", ".lpi"],
    "exclude_dirs": [".git", ".svn", ".hg", "node_modules", "__pycache__",
                     ".wzxp", ".idea", ".vscode", "obj", "bin",
                     "$recycle.bin", "system volume information"],
    "exclude_names": [".env", ".env.*", "*.key", "*.pem", "*.pfx", "*.p12",
                      "id_rsa*", "*.kdbx", "*密码*", "*密钥*", "*口令*",
                      "*证件*", "*.ovpn", "*身份证*"],
    "exclude_content": ["BEGIN RSA PRIVATE KEY",
                        "BEGIN OPENSSH PRIVATE KEY",
                        "BEGIN PRIVATE KEY"],
    "min_bytes": 1,
    "skip_hidden": true
  }
}
```

### Field reference

**paths** — which directories the agent can touch

| Field | Description |
|---|---|
| `work_dir` | Working directory. Default directory for sessions; relative paths in tools resolve against it |
| `data_root` | Data root. Holds `experts/`, `skills/`; empty falls back to `<exe>\.wzxp` |
| `extra_read_roots` | Additional readable roots for sub-agents |

**`enforce_read_scope`** — whitelist master switch, default `true`

| Value | Behavior |
|---|---|
| `true` | Sub-agents can only read paths inside the whitelist |
| `false` | **Sub-agents can read any path on the machine** (use with care) |

The main Agent is unaffected by this switch — you talk to it directly, so it
is unrestricted by design.

> **The read boundary applies only to sub-agents.** The main Agent is directly
> conversed with and unrestricted; sub-agents have no approval gate, so they
> need to be confined to the whitelist.
> A sub-agent's whitelist = work dir + skills dir + data root + `extra_read_roots`.

**filter** — which files get included in context

| Field | Description |
|---|---|
| `enabled` | Filter master switch, default `true`; `false` = include every file |
| `exts` | Extensions to include (with dot, case-insensitive) |
| `exclude_dirs` | Directory names to skip, matched against each path segment |
| `exclude_names` | Filenames to skip, supports `*` and `?` |
| `exclude_content` | Skip if these strings appear in the first 4 KB of the file |
| `min_bytes` | Skip files smaller than this; 1 = skip only empty files |
| `skip_hidden` | Skip hidden / system-attribute files |

**Decision order: filename → directory → extension → size → content.**

Filename and directory are checked first so the rejection reason is accurate —
`.env` and `id_rsa` don't have "an included extension" anyway; checking the
extension first would report "extension not in list", which looks like a config
omission when it's actually a security rule deliberately blocking it. Putting
these first allows saying "matched an exclusion rule" directly.

**Model portion** — `base_url` / `api_key` / `model` are the last used endpoint
settings; `team` and `task` remember the last thing run, for convenient
continuation.

### Try it: see how the rules decide, then save

At the bottom of the filter tab there's a "Try it" section:

1. Enter a directory (or click `...` to pick)
2. Click "Scan"
3. Below it lists: how many files scanned, how many included, which ones

Guessing doesn't help when rules are wrong — you need to see how they actually
decide.

The "Restore defaults" button resets all five rule groups to defaults at once.

### API Key storage

**Not stored in plaintext.** What's saved is DPAPI-encrypted ciphertext:

```json
"api_key_enc": "dpapi1:AQAAANCMnd8BFdERjHoAwE/Cl+sBAAAA..."
```

Using Windows' built-in DPAPI (`wxsecret.pas`), the ciphertext is bound to
**the current user + this machine**:

- Same machine, same account → decryptable
- Copied to another machine / different account → not decryptable

**Handling when decryption fails** (important):

| Case | Behavior |
|---|---|
| Ciphertext decrypts | Plaintext read normally |
| Ciphertext won't decrypt | `KeyBroken = True`, plaintext left empty, **but ciphertext preserved as-is** |
| Only plaintext `api_key` (old config) | Read out, auto-encrypted on next save |

The third row covers backups: a config copied from an old machine is
temporarily unusable but **works again back on the original machine** — so
never clear the ciphertext just because decryption failed.

The field name was deliberately changed from `api_key` to `api_key_enc`:
plaintext `api_key` in old configs is recognized and migrated on read.

### Two master switches

The settings window has two switches; turning them off changes behavior
noticeably:

#### Filter switch (top of filter tab)

When off:

- Files of all extensions are included (`exts` ignored)
- `.git` / `node_modules` and similar directories are no longer skipped
- `.env` / `*.key` and similar files are no longer excluded
- No private-key header check in content, no size check

In the UI the input boxes below are **greyed out** — if the switch were off but
the boxes still editable, users would think their edits take effect while
nothing changes after saving.

> Hidden files are still skipped: that's at the traversal level, not rule filtering.

#### Whitelist switch (bottom of paths tab)

When off:

- Sub-agents can read any path on the machine
- The "additional readable directories for sub-agents" box is greyed out
- The status bar shows a warning

Turning it off sets `FBaseReg.ReadScopeEnforced := False`; `wxmonitor` reads
that value when creating `TRealTeamRun` and passes it down
(`FReal.EnforceReadScope`), so it **takes effect immediately**, no restart.

> This switch affects sub-agents only. The main Agent is never restricted.

### When changes take effect

| Changed | Takes effect |
|---|---|
| Filter rules | Next scan |
| Work dir / data root | Program restart |
| Model settings | Next model call |

No pretending to hot-reload in the UI: changing the data root rebuilds every
session's Registry, which is restart-level work.

---

## Building and running

### Build

```bat
build-demo.bat
```

Outputs `expertdemo.exe` in the same directory.

**The build script finds the compiler automatically**, in this order:
1. Environment variables `FPC_EXE` / `LAZ_DIR`
2. `E:\lazarus`, `D:\lazarus`, `C:\lazarus`
3. `fpc` in `PATH`

If none is found it tells you exactly which variable to set:

```bat
set FPC_EXE=C:\lazarus\fpc\3.2.2\bin\i386-win32\fpc.exe
set LAZ_DIR=C:\lazarus
build-demo.bat
```

> Earlier this script hardcoded the FPC path as `E:\lazarus\...`, which
> inevitably failed on another machine. Now it probes + allows env overrides.

During compilation only **errors and the statistics line** are shown; 140+
warnings go into `build.log` (deleted on success). For full output, call `fpc`
directly.

### No black console window

The exe is built for the **GUI subsystem** (`-WG`), so double-clicking doesn't
pop a black window.

But command-line features like `--seed` still need output. The solution is to
attach to the parent console on demand at runtime:

```pascal
if ParamCount > 0 then
  AttachParentConsole;
```

- **Double-click launch** (no args) → no attach → no black window
- **Command line with args** → `AttachConsole(ATTACH_PARENT_PROCESS)` borrows cmd's console

> Why `AttachConsole` + `SetStdHandle` alone isn't enough:
> FPC's `WriteLn` goes through a `TextFile` record initialized at process
> startup; with the GUI subsystem there's no console, so that handle is fixed
> as invalid at that moment. Changing `SetStdHandle` later doesn't update
> FPC's internal buffer, so output is still lost. Hence command-line output
> goes through `ConOut`, which writes `CONOUT$` directly with `WriteFile`.

Verify the subsystem:

```python
# Read the PE header, Subsystem 2 = GUI, 3 = Console
import struct
b = open('expertdemo.exe','rb').read()
pe = struct.unpack_from('<I', b, 0x3C)[0]
print(struct.unpack_from('<H', b, pe+24+68)[0])
```

### Command-line usage

```bat
expertdemo.exe                          REM open the UI
expertdemo.exe --help                   REM usage
expertdemo.exe --seed                   REM write sample data then exit
expertdemo.exe --seed --root=D:\data\.wzxp
expertdemo.exe --seed --quiet           REM no detailed output
```
