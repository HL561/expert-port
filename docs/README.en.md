# Documentation Index

[中文](README.md)

| Document | What it covers | When to read it |
|---|---|---|
| [快速上手.en.md](快速上手.en.md) | Build a runnable team in 5 minutes | **First contact — start here** |
| [config专家与团队说明.en.md](config专家与团队说明.en.md) | **All 100 experts / 30 teams described one by one** + config mechanics | Looking for "something ready to use" |
| [专家与团队模式指南.en.md](专家与团队模式指南.en.md) | Concepts / implementation / skills / creation / debugging / testing | Deep understanding or troubleshooting |
| [模块说明.en.md](模块说明.en.md) | Module composition, dependency analysis, integration checklist | Integrating into your own program |
| [../config/README.en.md](../config/README.en.md) | config layout, why skeletons, how to use templates | Copying config, or wondering "why is there no teams directory" |

## Find by problem

**Is there a ready-made expert/team I can use**
→ config专家与团队说明.en.md, chapters 3 and 4 (categorized lists of 100 experts + 30 teams)

**Why does config only have skeleton directories, no out/runs**
→ ../config/README.en.md (which files are templates, which are runtime artifacts, what the program creates automatically)

**I want to create an expert**
→ 快速上手.en.md, "Method B" step 3 (how to write the prompt)
→ 专家与团队模式指南.en.md §4.3

**I want to orchestrate a multi-phase team**
→ 快速上手.en.md, "Tweak and run again"
→ 专家与团队模式指南.en.md §4.4 (phase partitioning principles)

**A member can't get data**
→ 专家与团队模式指南.en.md §3.4 (data strategy), §5.3 problem C

**A member can't read upstream output**
→ 专家与团队模式指南.en.md §2.4 (upstream passing), §5.3 problem B

**The flow chart doesn't show**
→ 专家与团队模式指南.en.md §5.3 problem A

**One round is unusually slow**
→ 专家与团队模式指南.en.md §5.3 problem D, §6.5 (performance baseline)

**Behavior didn't change after compiling**
→ 专家与团队模式指南.en.md §5.3 problem E (a full rebuild is required)

**I want to write/change tests**
→ 专家与团队模式指南.en.md, Part 6

**I want to move this module into another program**
→ 模块说明.en.md

## Where the code is

```
src\wxexpert.pas     Config and storage (experts/teams/mode/run records)
src\wxteamrun.pas    Execution engine (phase orchestration/parallel/disk output)
src\wxexpdlg.pas     Management UI
src\wxteamflow.pas   Flow chart control
src\wxflowview.pas   Vertical view
src\wxflowstore.pas  Snapshot storage
```

## Where the data is

```
<data root>\experts\experts.json              Expert list
<data root>\experts\teams.json                Team list
<data root>\experts\mode.json                 Run mode
<data root>\experts\members\<ID>\system.md    Prompt (the real content)
<data root>\experts\teams\<ID>\out\<runID>\   Output
<data root>\skills\                           Skills
<exe dir>\logs\wzxp.log                      Log (needs WZXP_LOG=1)
```
