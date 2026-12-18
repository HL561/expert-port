# config Directory

[中文](README.md)

`config\` is the **config template library** shipped with expert-port, for
copying, reference and extension. At runtime the program reads the data root
(`<exe dir>\.wzxp\experts\`), not this directory.

## Contents

```
config\
├─ experts.json        100 experts (metadata + full prompts)
├─ teams.json           30 teams (member orchestration + phases + aggregation rules)
├─ mode.json            Run mode template
├─ members-skeleton\   100 expert directory skeletons
│   └─ <expertID>\
│       ├─ system.md      system prompt
│       └─ brief.md       one-line responsibility
└─ teams-skeleton\      30 team directory skeletons
    └─ <teamID>\
        ├─ plan.md        orchestration notes (human-readable)
        └─ members.json   member orchestration (machine-readable)
```

## Why `*-skeleton` instead of `members\` / `teams\`

A directory for an **actually running** expert/team contains more:

```
Runtime directory structure
<data root>\experts\
├─ members\<expertID>\
│   ├─ system.md
│   ├─ brief.md
│   ├─ notes.md           ← notes (grows with use)
│   ├─ overrides.json     ← per-expert model/endpoint override
│   └─ out\               ← this expert's historical output (possibly hundreds of files)
└─ teams\<teamID>\
    ├─ plan.md
    ├─ members.json
    ├─ runs\              ← run records (.json, a few KB, for review)
    └─ out\<runID>\       ← output text of each run (.md, possibly large)
```

`out\` and `runs\` are **runtime artifacts** — the user's own data, which
shouldn't live in a template library. So only the "config" itself is kept here,
renamed to `*-skeleton` to make its nature explicit.

### What `out\` and `runs\` each hold

These two are easy to confuse; the difference is **output vs. record**:

| Directory | Holds | File form | Created by |
|---|---|---|---|
| `out\` | The **body text** a member wrote | `.md`, human-readable | `TRealTeamRun.SaveMemberOut` |
| `runs\` | The **metadata** of this run | `.json`, machine-readable | `TExpertStore.SaveRun` |

#### `out\` — body output

```
teams\<teamID>\out\<runID>\
├─ 1-ta-bull.md            phase 1 · bull
├─ 1-ta-bear.md            phase 1 · bear
└─ 2-ta-researchmgr.md     phase 2 · verdict
```

Filename form: `<phase>-<expertID>.md`.

**This is what downstream members read.** The verdict in phase 3 gets a path
like `...\out\20261212-134348-6c8a\1-ta-bull.md` (absolute) and uses
`read_file` on it.

There is also a top-level `experts\out\`, for **single-expert mode** output
(no team involved):

```
experts\out\
└─ <runID>.<expertID>.md
```

#### `runs\` — run records

```
teams\<teamID>\runs\
└─ 20261212-134348-6c8a.json
```

A structured record:

```json
{
  "id": "20261212-134348-6c8a",
  "team_id": "ta-debate",
  "team_name": "多空辩论专项",
  "task": "分析600519",
  "started":   "2026-12-12T13:43:48",
  "finished":  "2026-12-12T13:45:27",
  "simulated": false,
  "members": [
    {
      "id": "ta-bull",
      "name": "多头",
      "phase": 1,
      "state": "done",
      "chars": 10856,
      "elapsed_ms": 58766,
      "out_file": "teams\ta-debate\out\20261212-134348-6c8a\1-ta-bull.md"
    }
  ],
  "events": [ ... ],
  "summary": "【成员结论】\n- 多头（阶段 1）：已完成，10856 字，耗时 59 秒..."
}
```

**It's for retrospective review**:

- Shows each member's char count, duration, state, output path
- `events` is the full event timeline (phase entry, start, finish, phase gates)
- `summary` is the aggregated text
- The monitor window's "Copy Markdown" button regenerates from this record

The top-level `experts\runs\` similarly holds **single-expert mode** run records.

> ⚠️ The monitor's "Open runs directory" button opens the **top-level**
> `experts\runs\`, not `teams\<teamID>\runs\`. A team's own records must be
> opened manually in that directory.
> (Code: `TMonForm.OnOpenDir` in `wxmonitor.pas`, using `FStore.RunDir`.)

#### Why split into two places

| | `out\` | `runs\` |
|---|---|---|
| Data volume | Large (body text often tens of thousands of chars) | Small (a few KB) |
| Needs human reading | Yes (the final deliverable) | Occasionally (during review) |
| If deleted | Output gone, records remain | Review info gone, output remains |

The benefit of separate storage: when freeing disk you can delete only `out\`
and keep `runs\` (records tell you what ran when), or vice versa, delete only
old `runs\`.

## Will missing `out\` and `runs\` cause problems

**No.** The program fills them in automatically at startup and on save:

| Directory | Created by |
|---|---|
| Data root top level (`experts\`, `runs\`, `out\`) | `TExpertStore.EnsureLayout` |
| Each expert directory + `out\` | `TExpertStore.SyncExpertDir` |
| Each team directory + `runs\` + `out\` | `TExpertStore.SyncTeamDir` |

So copy the contents of `config\` to the data root and **no subdirectory needs
to be created manually** — the structure is complete after the first
`Load` + `Save`.

The files in `members-skeleton` / `teams-skeleton` are **samples for you to
read**, not required by the program — the authoritative data is `experts.json`
and `teams.json`.

## `plan.md` and `members.json` are derived

Their contents come entirely from `teams.json`:

```json
{
  "id": "ta-debate",
  "members": [
    {"expert": "ta-bull",  "phase": 1, "role": "多头"},
    {"expert": "ta-bear",  "phase": 1, "role": "空头"},
    {"expert": "ta-researchmgr", "phase": 2, "role": "裁决"}
  ],
  "phase_gate": true,
  "aggregate": "按「多方最强论据 → 空方最强论据 → ...」汇总"
}
```

The first line of `plan.md` says:

> This file is generated by the program; manual edits are overwritten on the next save.

**To change a team, edit `teams.json` (or use the UI), not these two files.**

## How to use these templates

### Method 1: copy everything

```bat
copy config\experts.json  <data root>\experts\
copy config\teams.json    <data root>\experts\
copy config\mode.json     <data root>\experts\
```

Start the program; it creates all subdirectories automatically.

### Method 2: take only part

Pick the entries you need from `experts.json` / `teams.json`, and also copy the
corresponding `members-skeleton\<ID>\system.md`.

Note: **experts and teams come in pairs**. Every expert ID referenced by a team
must exist, otherwise the team shows as unavailable in the UI (`TeamUsable`
returns False).

### Method 3: edit then use

`members-skeleton\<ID>\system.md` is plain Markdown — edit it directly in an
editor. Copy it to the data root and restart the program to take effect.

## When changes take effect

Config is **not hot-reloaded**. After editing:

- Changed in the UI → click Save to apply (some items need a new session)
- Edited JSON directly → restart the program

Because all sessions' Registries (tool permissions, skill whitelists) must be
rebuilt.

## Validating config health

```bat
REM Run the TA-series integrity check (requires an existing data root)
tests\ttaverify.exe .wzxp
```

Manual checks:

| Check | How |
|---|---|
| Referenced experts exist | Every `expert` value in `teams.json` must be findable in `experts.json` |
| Duplicate expert IDs | `id` is unique in `experts.json` |
| Contiguous phase numbers | `members[].phase` should be contiguous 1..N, no gaps |
| Empty prompts | Every expert has a non-empty `system` |
| Team size limit | No more than 50 per team (`cxMaxTeamMembers`) |

## What's included

- **100 experts** in 19 categories: review, coding, research, equity research,
  writing, workplace, compliance, learning, product, healthcare, finance,
  legal, ops, data, office, teaching, life, operations, decision-making
- **30 teams** in 8 categories, 3 of them with `datapack` (equity research
  teams fetch market data automatically)

See `docs\config专家与团队说明.en.md` for the item-by-item descriptions.
