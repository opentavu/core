# CLAUDE.md

Guide for AI coding agents (Claude Code, GitHub Copilot, others) and for humans working in this repository. Read it before changing anything. If something here disagrees with the code, the code wins; fix this file in the same change.

## What this repository is

OpenTavu is an open-source (MIT) AI-first CRM **framework** for small and mid-sized professional-services firms, built on Microsoft Power Platform (Dataverse, model-driven app, C# plugins and Custom APIs, PCF controls, Power Automate). Call it a "framework", never a "platform".

The AI gateway (Azure Functions, .NET 8) lives in a separate public repo: `github.com/opentavu/gateway`. Nothing from the gateway goes into this repo.

## Repository map

```
src/
  Solution/               Unpacked Dataverse solution "OpenTavu" (OpenTavu Core). Schema source of truth.
  Solution.Integrations/  Unpacked solution "OpenTavuIntegrations" (optional flows: email, Forms, OneDrive).
  Plugins/                One project per plugin assembly: Pl.<Short>.<Action>
  _Shared/Common/         PluginBase.cs, LocalPluginContext.cs (plugin base contract), OpenTavu.snk
  _Shared/AI/             Provider-agnostic AI layer (IAIProvider, Azure OpenAI, OpenAI, Gateway)
  Controls/               PCF controls: Ctrl.<Area>.<Name>
  WebResources/js/        Form scripts: tavu_<table>_form.js
templates/                dotnet new templates (opentavu-plugin)
tools/                    sync-solution.ps1, release-smoke.ps1, export-config.ps1, import-config.ps1
tests/                    OpenTavu.Plugins.Tests: Core plugin unit tests (net462, in-memory Dataverse fake)
docs/                     Living product documentation (see "Docs map")
```

## Schema: where the truth is

- Tables, columns, choices, forms, views, Custom APIs, plugin steps and flows are authored in the **development environment** and mirrored into `src/Solution` and `src/Solution.Integrations` with `tools/sync-solution.ps1` (Solution Packager format, package type Both).
- **Before using a table or column name, look it up in `src/Solution/Entities/<Table>/Entity.xml` or `src/Solution/OptionSets/`.** Do not guess logical names and do not trust names in older docs. When docs and `src/Solution` disagree, `src/Solution` wins and the doc gets fixed.
- Do not hand-edit unpacked XML expecting it to reach Dataverse. Make the change in the dev environment, then run the sync and review the diff.
- If `src/Solution` looks older than the feature you are working on, say so and ask for a sync before writing code against it.
- **Known export noise.** The export writes the platform's default Spanish (3082) text for the labels and descriptions of system columns (statecode, statuscode, activity columns), for example "Razón para el estado", although the environment holds ours ("Motivo del estado"; read it with the Web API to confirm). The same text appears in the status reason cell of `_managed` card forms. Never commit it: the managed Core zip is packed from `src/Solution`, so a release would ship the platform text to clients. `tools/sync-solution.ps1` now handles this itself (its Spanish system label guard, after the secret guard): in each modified `Entity.xml` it puts back the repository's 3082 labels and descriptions of system columns (`IsCustomField` 0: the column's own and its option set's, not the option labels), and the 3082 label of the statuscode and statecode cells of `_managed` forms, comparing with `HEAD`. It stops (exit 1, listing them) on a 3082 label the export dropped that it cannot confirm; it restores only the confirmed drops listed in the script. A deliberate change to a system column's 3082 label never arrives through the export: after making it in dev, edit it by hand in `src/Solution` (as `c35d582` did for Sales Target) and commit it; the guard keeps it from then on. The rest of the noise is still reverted by hand: flows' `StateCode`/`StatusCode` (below), empty `ImpersonatingUserIdName`, dependency version stamps and Formulas line endings. When the export drops a 3082 label, restore it from the repo only after the Web API shows either that the environment holds it, or that it equals the 1033 text and a managed install also lacks it (for example the CC column of the activity tables: "CC" in both languages, missing in a clean install too). Otherwise it is a real gap: stop and report. Flows: the export writes each flow's on/off state in the dev environment (`StateCode`, `StatusCode` in `Workflows/*.json.data.xml`); keep the repo's state. The two Core daily flows stay off in dev until they leave in v1.4.0, and the Integrations flows stay off in dev because it has no connections.

## Naming conventions (never invent a pattern)

| Artifact | Pattern | Examples |
|---|---|---|
| Cloud flows | `Fl.<Area>.<Purpose>` (PascalCase) | `Fl.Lead.WebToLead`, `Fl.CaseInteraction.SendEmail` |
| Plugins | `Pl.<Short>.<Action>` | `Pl.Lead.Triage`, `Pl.Case.Categorize`, `Pl.Setup.Initialize` |
| Custom APIs, tables, columns, choices | `tavu_<name>` | `tavu_PromoteLead`, `tavu_lead`, `tavu_aitaskconfiguration` |
| PCF controls | `Ctrl.<Area>.<Name>` | `Ctrl.Case.SlaCountdown`, `Ctrl.Forecast.Dashboard` |
| Form scripts | `tavu_<table>_form.js` | `tavu_opportunity_form.js` |

Before naming anything, list the existing siblings in `src/Solution` (or `src/Plugins`) and mirror the closest one.

## Plugins

Before creating any component (plugin, Custom Workflow Activity, web resource, `.snk` setup), check for an existing template, script or convention in this repo. There usually is one.

### New plugin project: always the template

Run from `src\Plugins`, always with `-n`:

```powershell
cd src\Plugins
dotnet new opentavu-plugin -n Pl.<Short>.<Action> --entityName <tavu_table> --actionName <Action> --entityShortName <Short>
```

Non-negotiable (skipping any of these produces a broken project):

- `-n` is mandatory and names both the project and its folder. Without it, `dotnet new` uses the current folder name and dumps files there (run from `src\` you get `src.csproj`, `namespace src` and broken `_Shared\Common\` paths). `--entityShortName` does not drive the folder name.
- Run it from `src\Plugins\`, so the project lands two levels below `src\` as the template's relative paths assume.
- The generated `.csproj` resolves `Microsoft.Xrm.Sdk` / `Microsoft.Crm.Sdk.Proxy` through `HintPath` into `packages\Microsoft.CrmSdk.CoreAssemblies.<version>\`, coupled to the template's `packages.config`. A `CS0246` on SDK types means the restore or HintPath is wrong, not the code.
- If the template's own files change (`.csproj`, `Action.cs`, `template.json`), refresh the installed copy: `dotnet new install .\templates\opentavu-plugin --force`.

Full details: `templates/README.md`. Strong-name key and shared folder convention: `src/_Shared/Common/README.md`. Custom Workflow Activities: an `opentavu-cwa` template is planned, not built yet; when needed it follows the same pattern.

### Base contract

Read `src/_Shared/Common/PluginBase.cs` and `src/_Shared/Common/LocalPluginContext.cs` (namespace `OpenTavu.Dataverse.Common`) before writing or changing plugin logic. Do not guess signatures or property names.

- Inherit `OpenTavu.Dataverse.Common.PluginBase`; business logic only in `ExecuteInternal(LocalPluginContext localContext)`. `PluginBase` handles service extraction, error handling and `MaxDepth` (1 by default, aborts recursion).
- `LocalPluginContext` exposes `PluginExecutionContext`, `UserService`, `SystemService`, `TracingService` and `Trace(...)`.
- `UserService` for anything that must respect the caller's privileges. `SystemService` only when a bypass is justified (reading configuration tables such as `tavu_salesstage`, writing derived or audit fields the user cannot touch). A wrong choice causes silent failures for low-privilege users, imports and integrations.
- Trace with `localContext.Trace(...)` (it prepends message, stage and depth), never `TracingService.Trace` directly.

### Plugin pattern

Mirror the existing plugins (`Pl.Opportunity.LifecycleTracker`, `Pl.Opportunity.CustomerSync`, `Pl.Opportunity.CloseOrchestrator`, `Pl.Proposal.LifecycleTracker`, `Pl.Proposal.CloneVersion`, `Pl.ProposalLine.Calculator`).

- Schema constants at the top of the class.
- Router pattern: private handlers that decide for themselves whether the current change concerns them.
- Pre-Operation by default (modify Target in place: no extra Update, no recursion).
- Group by functional category: if new logic shares a trigger or lifecycle point with an existing plugin, add a handler there instead of a new assembly.
- Plugins target **net462** (Dataverse sandbox). Libraries that need modern .NET (PDF rendering, long-running orchestration, agent loops) belong in the gateway, not in a plugin.

## Design rules (apply to every change)

1. **Pain-point driven.** Every field, table or feature must map to a documented pain point (VISION.md, section 3). Classificatory metadata and "every CRM has it" are reasons to cut, not to add.
2. **AI-first, not AI-bolted-on.** AI proposes and decides with confidence thresholds; humans review exceptions. A manual MVP feature must have an explicit path to its AI version in the roadmap.
3. **Simplicity.** Fewer fields than Dynamics out of the box. The burden of proof is on adding a field.
4. **Configuration over code.** Anything that varies per firm (stages, case types, tiers, SLAs, business lines, prompts, models) lives in a `tavu_*` configuration table, never in `statuscode` values or code. Company Profile (`tavu_companyprofile`) says who the firm is; System Settings (`tavu_systemsettings`) says how OpenTavu behaves.

## Form layout rules

Apply when creating or changing any model-driven form (main, quick create, quick view).

- **Yes/No columns render as a toggle**, never as radio buttons or a dropdown (form control: Toggle).
- **Long text gets room.** Multi-line text columns meant for descriptions or free text show at least 5 rows on the form, not 1.
- **No section label over a grid.** When a section contains only subgrids (one or several), hide the section label and give each subgrid its own label. The grid title is enough.
- **Labels in both languages.** Every new tab, section and field label carries English (1033) and Spanish (3082). When updating an existing form through the API, rebuild it from the copy in `src/Solution` so existing Spanish labels are kept.

## AI rules

- Every AI task is a row in `tavu_aitaskconfiguration` (model, temperature, confidence threshold, max tokens, prompt). Never hardcode a prompt or a model name in code.
- Call AI only through the provider-agnostic layer in `src/_Shared/AI` (direct mode or gateway mode). No keys in code, in solution files or in environment variable default values.
- AI-generated text is written in the language of its source input (transcript, email, case).
- Every AI call records which grounding sources were available and which were used.
- Autonomy vocabulary L0 to L3: everything live today is an L1 "AI task". Do not call anything an "agent" unless it meets L2.

## Setup routine and seed data

- A managed solution carries no rows. Reference data is created after import by the Custom API `tavu_InitializeConfiguration` (`Pl.Setup.Initialize`; modes `full`, `periods`, `diagnose`; outputs `Summary`, `Report` (JSON), `Complete`), exposed as the "Verify and complete configuration" button in System Settings. Design: `docs/setup-initialize-design.md`.
- Seed file: `src/Plugins/Pl.Setup.Initialize/Seed/opentavu-seed.json` (embedded in the assembly). Bump its version on every change.
- Seed rules: match existing rows by code or name, never by GUID; only fill empty fields; never overwrite what the firm changed; never recreate a row the firm deactivated; tables that firms rename get a `tavu_code`.
- Demo data is never part of the solution or the seed.

## Writing style

- Never use em dashes (the long dash) anywhere: code strings, comments, prompts, docs, commit messages. Use commas, periods, colons or parentheses.
- Everything persisted is in English: docs, file and folder names, code, comments, commit messages, and briefs for agents, in this repo and anywhere under `C:\Code`. Chat with Gustavo can be in Spanish; what gets written to disk cannot. The only Spanish allowed is UI strings, which follow the localization plan (LCID 3082).
- Present capabilities in commercial lifecycle order (sales first, then service), not by module number.

## Definition of done

A feature (plugin, Custom API, AI task, flow, table) is done only when, in the same change:

1. The schema change is synced into `src/Solution` (or `src/Solution.Integrations`) and committed with the code.
2. The living docs in `docs/` describe the implemented behavior.
3. The public capability surfaces are updated where the capability changed: `README.md` (AI modules and project status), `VISION.md` (functional coverage) and the site (`../site/index.html`, separate folder).

## What agents may and may not do

- May: read and edit code and docs; run `dotnet build` and tests; run read-only `pac` commands; run `tools/sync-solution.ps1` against the development environment; commit on branches; push a working branch (never `main`) and open a pull request whose text holds no private path, tenant URL, firm wording, personal data or secret; make additive metadata changes in the development environment (new tables, columns, choice values, and forms or views for them) followed by `tools/sync-solution.ps1`; deploy a branch for testing when the maintainer asks.
- Must not, without explicit human approval in the conversation: change `main` other than through a reviewed pull request the maintainer merges; create or delete repos or releases; make destructive metadata changes (delete, rename, type change, removing a choice value); edit AI prompts, agent texts or other configuration data in any environment; run `pac solution import` against any environment other than a disposable test environment; change Azure resources other than a deploy for testing; or commit anything containing a secret, a tenant URL default, or a key.

## Release checklist

1. Commit all code; run `tools/sync-solution.ps1` and review the diff.
2. Check custom tables for an orphaned system `transactioncurrencyid` still referenced by a view (breaks managed import on a clean org).
3. Build the managed Core zip once by packing `src/Solution` with `pac solution pack --packagetype Managed`, never by exporting it from the development environment: the dev export ships the platform's Spanish (3082) status labels over ours (see "Known export noise"). Check the packed zip before testing it: the expected Custom APIs are present, there are no flows (`Workflows/`), and no label holds a garbled character (U+FFFD). A solution unchanged since the previous release is not rebuilt: reuse that release's asset, the same file (as Integrations 1.0.0.0 did in v1.4.0). Run `tools/release-smoke.ps1 -GatewayAppId <app id>` against a freshly created or reset disposable environment. It must end with 0 errors in the diagnose and 0 failed steps in the least-privilege check of the "OpenTavu Gateway" role (run as the application user of that app, which holds only that role). `-SkipRoleCheck` is never used for a release.
   Never keep a local process waiting on a long import (a local run was killed for low memory twice). Start each import asynchronously on the server, check its progress with short single calls a few minutes apart, and once the import has succeeded run `release-smoke.ps1` with `-SkipImport`.
4. Upload to the GitHub release the exact zips the smoke test imported (rename them, never rebuild). Bump a solution's version before packing it whenever it changed; never ship a lower version than the previous release.
5. Update release notes, `docs/installation.md` asset names (they must match the uploaded files exactly), README and VISION.

## Docs map

- `docs/architecture.md`: data model, plugins, integration points.
- `docs/sales-model.md`, `docs/opportunity-close-dialog.md`, `docs/proposal-lifecycle.md`: sales cycle.
- `docs/service-model.md`: case lifecycle and SLA.
- `docs/forecasting-*.md`: forecasting phase 1 (deterministic, no AI).
- `docs/module3-*.md`, `docs/teams-sync-wizard-design.md`, `docs/web-to-lead.md`: lead triage and activity capture.
- `docs/setup-initialize-design.md`: setup routine and diagnostics.
- `docs/installation.md`, `docs/configuration.md`: what a new installer follows.
- `docs/view-definitions.md`, `docs/localization-build-plan.md`, `docs/roadmap-phase2.md`.

Private, maintainer-only notes go in `CLAUDE.local.md` (gitignored).
