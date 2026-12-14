# Picard — v1 Phase Plan

**Written:** 2026-12-03 · **Against:** `develop` @ `b785379`
**Sources:** `review_pipeline_execution.md` (D1–D17, Waves E0–E4) ·
`review_manifest_classes.md` (M1–M12, Part I)
**Scope:** the four-phase sequence from here to v1. Issue-level detail stays in the two
review docs; this file is the ordering, the gates, and what has to be decided before each
phase can start.

---

## The sequence

Proposed: **1) repo structure → 2) manifest fields → 3) inputs workflow → 4) execution
workflow.** That ordering is right, and it is right for a reason worth stating: each phase
fixes a *substrate* the next phase writes against.

```
 Phase 1  repo structure   DONE the layout is final      → everything else targets it
 Phase 2  #144 fields           rows declare their db    → unblocks the loop collapse
 Phase 3  #162 → #163           builders are one pass    → step 2 of the six-step model
 Phase 4  E1 → E2 (→ E4)        the six verbs exist      → v1
```

**Phase 1 is complete** (2026-12-04, branch `ml_ulysses_struc_redo`). Eight of its nine
scope items landed; the ninth — scaffolding the two manifest `.sqlite` files — is **blocked
on #163** and has moved into Phase 3, where the creation model is actually decided. Detail
in `wave_es_issue.md`; the per-item record is in `review_pipeline_execution.md` §10 and D3.

**Two amendments to the sequence as stated.**

1. ~~A measurement comes before Phase 1.~~ **Resolved 2026-12-03 — 5.0M, measured.**
   D16's size measurement was the last outstanding external input in either review doc, and
   it came back an order of magnitude under the only threshold that mattered. Phase 1
   collapses the path as planned. **Consequence worth carrying forward:** with volume ruled
   out, repo growth is driven entirely by diffs that should not exist rather than by data
   size, so X-12 (`executionTimestamp` guaranteeing a diff on a no-op re-run) and X-13
   (`compress = TRUE` making each release a fresh binary blob) stop being *amplifiers* of a
   volume problem and become the whole problem. D16 item 6 — write-if-changed as a sync
   inside D9's staging swap — is the load-bearing half of that decision.

2. **Phase 3 is two issues, not one, and #162 goes first.** D11's sequencing note is
   explicit: #162 (evaluate builders into child environments) is the prerequisite for #163,
   because the eval refactor is independent of the loop shape and #163 changes that shape.
   Doing them in the other order means writing #163's new loop against `globalenv()` and
   then rewriting it.

---

## Gate 0 — before Phase 1 — **CLEARED**

| | |
|---|---|
| ~~**D16 measurement**~~ | **Done 2026-12-03: 5.0M** on a known-large study repo — 10x under D16's only decisive bucket (*any single file over 50 MB*). This cleared Phase 1's path collapse, which is what it was needed for, and that stands. **Superseded 2026-12-14 on the question of committing at all:** the memo settles that `dissemination/export/` is gitignored and `pipelineProvenance.yml` is the committed output (memo item 21), so option (b) — commit `export/`, git as the version store — is reversed and the external-store direction is back on, in a narrower form than the (c) fallback described. Measurement was never the argument against (b); permanence was. Phase 4b carries the change |
| **#144's open questions** | Three of four still open (below). They gate Phase 2, not Phase 1 — but they are answerable in one conversation and Phase 1 takes long enough to run that pass in parallel |
| **Katy on verify mode** | Gates Phase 3 only. Same reasoning: start the conversation now so it is not the thing Phase 3 waits on. §Open decisions |
| **Housekeeping** | `origin/issue_144` is an empty placeholder — 0 commits ahead of `develop`, 83 behind. Delete it or reset it to `develop` before Phase 2 branches off |

---

## Phase 1 — Repository structure (Wave ES, D2/D3) — **COMPLETE**

**Landed 2026-12-04.** The scope grew well beyond D3's tree as consequences surfaced; what
follows is the original plan, with what actually happened recorded against it.

**What the phase delivered**

| | |
|---|---|
| D3's tree | `listDefaultFolders()` rewritten; `extras/`, `documents/`, `export/pretty/`, `export/studyHubOutput/` gone; `exec/` without an inert `.gitkeep` |
| D6's path collapse | `export/merge/v{version}/` → `export/`, 34 references. Listed under E1 originally, done here because every other change moved paths |
| D2's EGP | root `egp.md`, plain markdown, authoritative; hub renders a marked generated copy; pre-flight covers all three root documents |
| Publish targets | opt-in via `publishTargets`, or `makePublishTarget()` mid-study; `buildStudyHub()` gained the guard it never had |
| Study metadata | into `config.yml`'s `default:` block, with `loadStudyMeta()` to read it back |
| Console output | `notification()`/`actionItem()` deleted, ~20 sites onto `cli_alert_*` |
| `projectPath` | `resolveStudyPath()` + `findStudyProjectRoot()` as the resolver, 18 call sites |
| `.gitattributes` | at init — M7's hash defect on the checkout side |
| Docs | repo-structure vignette rewritten and `inst/agent/` regenerated; X-14 fixed; #147 answered |

**Three findings worth carrying forward**

- **`reset*Manifest()` had a data-loss shape.** It built its delete targets straight from a
  `here::here()` default, so a cached root naming another study would have deleted *that*
  study's manifest, derived files, JSON and SQL. Same family as the 0.0.9 milestone. Fixed
  by the resolver, and worth its own NEWS line rather than being folded into a path commit.
- **`reviewKeyringCredentials()` was broken**, not merely old-style: it used `glue_col`
  markup inside plain `glue::glue()`, which throws for any user with an ATLAS keyring entry.
- ⚠️ **The export collapse introduced one regression.** Both lanes now write to
  `dissemination/export/`, so a test post-processing run overwrites the committed release
  export. D9's dirty-tree abort is the guard and it sits in Phase 4b. **This is the only
  place the tree is worse than before the phase**, and it is worth deciding whether to pull
  that guard forward rather than waiting.
  **Partly addressed 2026-12-04:** `runTestPostProcessing()` and `runPostProcessing()`'s
  `testMode` argument are removed, so post-processing is one function for every
  `pipelineVersion` and there is no separate test lane to guard.
  **Closed 2026-12-14:** the overwrite is no longer a regression. `dissemination/export/`
  is gitignored (memo item 21), so a run overwriting it destroys working output rather than
  a committed release — and what a release is now identified by, `pipelineProvenance.yml`,
  is committed and rewritten deliberately by step 6. D9's dirty-tree guard has nothing left
  to protect; see gate 12.

**Still open, deliberately**

- The ~40 remaining bare `fs::path_rel()` calls in `postProcess.R`, `execute.R`,
  `validation.R` and `manifest_helpers.R`. Latent rather than broken — those run with the
  study as wd — but the same hazard the resolver work fixed elsewhere.
- Nine `here::here()` defaults remain, all in pipeline and publish verbs that run *during* a
  run from the study root, where their path arguments are deliberately redirectable.

---

### Original plan, for the record

**Why first.** It is the only phase that needs no further decisions, it is self-contained,
and it is a **breaking path change** — verified 14 references to the old export paths across
`R/postProcess.R`, `R/execute.R`, `R/Ulysses.R`, `inst/templates/disseminationScript_template.R`,
two `inst/agent/` docs and two vignettes. Every phase after this one writes paths; do the
rename once, before there are more writers.

Verified unstarted: `listDefaultFolders()` (`R/Ulysses.R:1006`) still creates
`dissemination/{quarto, export/merge, export/pretty, export/studyHubOutput, documents}` and
`extras/`, exactly as the review describes.

### Scope

- **Layout.** `dissemination/{export, pretty, publish/{quarto,deck,workbook}}`. Delete
  `export/pretty/` and `export/studyHubOutput/` (X-11). Stop scaffolding `extras/` and
  `documents/`; add `extras/` to `.gitignore` as a defensive one-liner.
- **The path collapse.** `export/merge/v{version}/` → `export/` across the six signatures
  (`R/postProcess.R:41`, `:263`, `:374`, `:609`, `:913`) and the path builder at
  `R/execute.R:1773`. **Ungated** — the D16 measurement came back 5.0M (above).
- **One folder-creating authority.** Fold `initStudyHubFiles()`'s folder creation
  (`R/studyHub.R:39`) into `listDefaultFolders()`, or have it declare what it creates.
  Leave `analysis/src/sql/` and `inputs/cohorts/R/sql/` to their `make*()` helpers and say
  so in the docstring, so their absence reads as deliberate.
- **EGP to the root.** `inst/templates/EGP.qmd` becomes a scaffolded root `egp.md` (D2),
  with a pre-flight existence check. Step 4 snapshots it into `export/` — that part is
  Phase 4, but the authored file moves now.
- **Gitignore.** `publish/quarto/_site/` and `.quarto/` (X-15); the same for the other
  publish targets' build output; `<target>/R/` for sources so X-15 does not recur once per
  target. Drop `.gitkeep` under gitignored `exec/`.
- **Delete `test_main.R`** — the template, `addTestMainFile()`, and
  `inst/templates/test_main.R` (D4). `testStudyPipeline()` goes with it in Phase 4; keep
  `testStudyTask()`.
- **Pull forward from D11: scaffold both manifests.** `initUlyssesRepo()` creates
  `cohortManifest.sqlite` and `conceptSetManifest.sqlite` — empty, valid, committed. The
  *rationale* is D11 (Phase 3), but the *mechanism* is the scaffold, so it belongs here.
  Doing it now pays twice: it largely defuses #69 before Phase 3 touches the builders, and
  it means every repo Phase 2's migration runs against is stamped at the current schema
  version rather than unstamped.
- **Docs.** Regenerate `vignettes/picard_repository_structure.Rmd` and the `inst/agent/`
  files from it; fix the `.gitignore` description (X-14).

### Open inside this phase

- **The `inputs/conceptSets/` asymmetry** — no `sql/`, no `derived/`, unlike `cohorts/`.
  D3 asks for this to be confirmed as intentional and documented, because #161 otherwise
  commits the two manifests to parity. It is intentional (concept sets have no derived tier
  and no SQL source route — both already carry allowlist entries in
  `manifest_parity_allowlist()`), but it should be written down in `listDefaultFolders()`
  rather than inferred.

### Done when

A fresh `initUlyssesRepo()` produces D3's tree exactly; no code writes to a deleted path;
the two sqlite files exist and open; `devtools::check()` and the suite pass; the vignette
and `inst/agent/` tree describe what the scaffold actually makes.

---

## Phase 2 — `displayName` and `databaseId` (#144)

**Why second.** This is the keystone of the whole plan, and it is the only phase that
*unblocks* other work rather than merely preceding it:

- it answers **#163's question (c)** — collapsing the per-block builder loop — so Phase 3
  becomes a smaller decision than it looks today (D11, M8);
- it is the stated blocker on **D11's end state** and on **D13.8b**
  (`validateCohortResults()` becoming `databaseId`-aware);
- it removes the "last database wins" semantics that `R/execute.R:821`'s own comment
  documents as the current workaround.

The schema machinery is ready: `manifest_schema_registry` (`R/manifest_legacy.R:3`) carries
v0 and v1 for both tables and `manifest_migrate_schema()` (`:357`) applies each step with
its version bump in one transaction. **#144 registers v2** — the first migration to use the
registry for its intended purpose.

### What is already settled

- **`label` stays the uniqueness key.** `databaseId` is a pure generation filter, never part
  of the index. Recorded in #144 with the measurement behind it: a composite
  `(label, database_id)` unique index silently stops enforcing label uniqueness for the
  default `NULL` case, because SQL treats NULLs as distinct. M10 and principle 3 unchanged.
- **`databaseId` holds a list** (Katy, #144, 2026-10-09). JSON array in a TEXT column, the
  `depends_on` pattern; `NULL` means all databases; a scalar is accepted and wrapped.
- **`displayName` carries no uniqueness rule.** Required, never empty, defaults to `label`,
  free text for reports. Cross-database grouping identity, where a study needs it, goes in a
  **tag** — already queryable, already in `getManifestHash()`, no new constraint.

### Still open — these gate the phase

(Question 1 below is now settled; kept in place so the numbering cited elsewhere holds.)

1. ~~**Do concept sets get both fields?**~~ **Settled 2026-12-03 (Martin): both fields on
   both tables.** So v2 adds `display_name` and `database_id` to `cohort_manifest` *and*
   `concept_set_manifest`, and the parity test is satisfied by **counterpart members**, not
   by allowlist entries — every new public member on one class gets its twin on the other.
   Note `displayName` has no concept-set consumer today (nothing analogous to
   `cohortCounts.csv`); it is carried for lockstep and for the reports that will want it.
2. **Is a `databaseId` change a definition change or a metadata change?** It decides whether
   the field enters `getManifestHash()` and whether changing it marks rows `stale` and
   cascades. My read: **definition** — it changes which cohorts exist in a given database's
   cohort table, which is exactly what `stale` means. `displayName` is **metadata** —
   presentation only, and putting it in the hash would re-run every task on a label
   rewording. Note the consequence either way: adding `database_id` to
   `getManifestHash()`'s column list (`R/CohortManifest.R:1322`) moves the hash for every
   existing study, so **every task re-runs once**. That is the same one-time cost #157 took,
   and it wants the same disclosure treatment.
3. **`displayName` uniqueness.** Recommend no invariant, and at most a `validateManifest()`
   *warning* when two rows that will generate on the same database share a `displayName` —
   that case double-counts in any report keyed on it.
4. **What `databaseId` means.** picard already uses the name for two things: the
   `databaseName` *value* on `ExecutionSettings` and the *config-block name*. Recommend
   **config block name** — it is what the analyst writes in `config.yml` and what `dbIds`
   already carries. Verified cost: **`configBlock` does not exist on `ExecutionSettings`**
   (zero references in `R/ExecutionSettings.R`), so this needs plumbing onto the class and
   through `createExecutionSettingsFromConfig()`.
5. **`is_output` — uncatalogued.** @csng14 asked for a third field on this same change
   (#144, 2026-10-20): whether a manifest entry is part of a pipeline's output, for both
   cohorts and concept sets. **Neither review doc catalogues it.** Decide it *now*, include
   or reject: it is free as part of the v2 migration and expensive as a v3.
6. **#144 vs #153.** `databaseId` should ultimately be a foreign key into #153's Database
   class. Either accept that #144 ships a field #153 reshapes, or pull #153 forward. Accepting
   it is the cheaper call — the field is a filter, and #153 can narrow its domain later
   without a data migration.

### Scope once decided

- Register schema **v2** for **both** tables plus the migration: `ALTER TABLE ... ADD
  COLUMN`, backfill `display_name` from `label`, leave `database_id` NULL. Register it by
  copying v1's column vector and appending, the way v1 was registered by assignment from v0
  (`R/manifest_legacy.R:43-46`), so the two tables' lists cannot drift.
- `CohortDef` / `ConceptSetDef` gain the two fields and their accessors.
- `displayName` / `databaseId` parameters across the authoring surface — **~24 methods on
  `CohortManifest`, ~11 on `ConceptSetManifest`**. This is the bulk of the phase. The derived
  builders (`buildUnionCohort()` and the eight others) need a rule for whether a child
  inherits its parents' `databaseId`; recommend **inherit, intersecting** when unspecified,
  since a derived cohort cannot generate where its parent does not exist.
- **Load-CSV reserved columns.** `reserved_cols <- c("atlasId", "label", "category")`
  (`R/manifest_helpers.R:2896`) must gain both names. If it does not, the new columns
  silently become **tags** and land in `getManifestHash()` as study metadata — exactly the
  trap M6 caught for `file_name`.
- **Generation filter.** `executeCohortGeneration()` skips a row whose `database_id` does not
  match the connection's config block; the skip is *reported*, not silent, and is distinct
  from the hash-match skip `evaluate_cohort_skip_status()` already does.
- **`retrieveCohortCounts()` column order is hardcoded** (`R/CohortManifest.R:5543`). Adding
  `displayName` breaks any dissemination script reading `cohortCounts.csv` positionally — a
  breaking change to announce, not to absorb quietly.
- **D13.8b** — `validateCohortResults()` becomes `databaseId`-aware. It is on this issue's
  checklist, not Phase 4's.
- Parity: add the counterpart members, or add an allowlist entry with the reason.

### Done when

A v1 manifest migrates to v2 in place with `display_name` backfilled; a row with
`databaseId = ["jmdc"]` generates on `jmdc` and is reported as skipped elsewhere; a
`NULL` row generates everywhere; the parity test passes; `cohortCounts.csv` carries
`displayName`; and the one-time manifest-hash move is documented in NEWS.

---

## Phase 3 — Inputs workflow (#162 → #163, D11/D12)

**Why third, and why two issues.** #162 is mechanical and decision-free; #163 is the single
strategic decision left in the manifest track and has absorbed two other issues (#46 and #64
are both closed into it). #162 first, per D11's sequencing note.

### 3a — #162 (D12): environment hygiene — no decisions needed

**The pipeline never uses `globalenv()`.** One child env per script with
`parent.env(globalenv())` as its parent; context objects bound in that env;
`sourceSrcFile()` for helpers, with a bare `source()` in a task becoming a **validation
failure**; `validateTaskDependencies()` scanning both; four `<<-` sites removed; `env`
dropped from the pipeline path.

Two things to know:
- **The leak is not confined to the pipeline.** `inst/templates/main.R:56` calls
  `sourceInputBuilderScripts()` directly, so `inputBuilderEnv` and every object the six
  builder scripts define land in the analyst's own session, are never removed, and hold the
  **last** block's config — so a builder run by hand afterwards silently targets the wrong
  database.
- **Three test files assert the leak as intended behaviour** and have to be rewritten
  against the returned environment, not patched. `test-sourceInputBuilderScripts.R:190`
  asserts the stale leftover value explicitly.

Falls out: #119, #62. Prerequisite for D13.10's per-expression error messages.

Note this is the `inputBuilderEnv` redesign already flagged as slated for rework — #162 is
where it happens. Nothing new should be built on the globalenv-assign design in the
meantime.

### 3b — #163 (D11): the builder workflow — one decision gates it

Settled already: `skipInputBuilders` disappears (nine sites); `ensureStudyManifests()` as an
**internal** repair path; `initCohortManifest()`/`initConceptSetManifest()` kept exported and
made **quiet-idempotent** (the warn-on-every-call at `R/manifest_helpers.R:186` is the
defect, not the function — fixing it removes #163's template guards at zero API breakage);
missing-script abort kept, unexpected-script abort downgraded to a **named** warning; **#46
rejected** — the mandatory order concept sets → cohorts → derived is a correctness
requirement, and a free-form folder cannot be checked for completeness.

Unblocked by Phase 2: **collapse step 2's per-database builder loop to a single pass.**

**Inherited from Phase 1: scaffold both manifest `.sqlite` files.** D11 wants
`initUlyssesRepo()` to create them empty-but-valid and committed, because empty and absent
mean the same thing operationally. The mechanism is the scaffold, which is why it was
originally planned for Phase 1 — but the *creation model* is #163's to decide (D11's chain,
*scaffold creates → `ensureStudyManifests()` repairs → release asserts*, **is** #163's
design), and it should follow Phase 2's schema v2 rather than precede it: a repo scaffolded
before v2 lands carries v1 and needs migrating anyway. Pre-flight check 8 becoming *"N
concept sets registered"* where N may be 0 travels with it. One interaction to check rather
than assume: an empty scaffolded manifest plus definition files already on disk is exactly
the state the orphan logic reasons about (the #166 family, now defaulting to `warn`).

**Open — the one real decision: verify mode.** Katy objects directly (#163, 2026-11-21) to
treating a builder-driven manifest mutation as an error. This is a workflow-cost
disagreement, not a correctness one, so it will not be settled by arguing from
reproducibility. Three things to establish, in order:

1. **Is it already reconciled?** D11 scopes verify mode to the **release lane** only; D7's
   internal lane creates and mutates freely. If she is describing day-to-day iteration, the
   lane split already gives her the one-swoop workflow and verify mode never fires. Check
   this first — it may be a communication gap.
2. **If she means a release run**, the clean tree is a pre-existing requirement of that lane
   (pre-flight's code-state check, X-1), so "commit cohort changes first" is something
   verify mode *names* rather than *adds*. If that requirement is the objection, the argument
   is with D6.
3. **If it still does not reconcile**, offer the **definition-change-only** variant: error on
   a definition change, allow metadata-only mutations. It reuses the distinction
   `upsert_derived_cohort()` already draws (`R/CohortManifest.R:408`), so it is cheap, and it
   preserves what D10 actually needs — that the hash snapshot describes what the release
   claims — while letting an analyst retag mid-run.

**#176 is requirements input on this, not a separate chore.** Katy's own framing: *"It sounds
like there will be a major refactor of these scripts anyways."* The builder templates are
cluttered with commented-out code already out of step with the package, and
`loading_inputs.html` wants some of its guidance turned into helper functions (create the
`src` folder, emit a SQL template with the required DELETE/INSERT). Fold it into 3b's
template rewrite rather than scheduling around it.

Closes #64, largely defuses #69, closes #46 as rejected.

---

## Phase 4 — Execution workflow (Waves E1 → E2, then E4)

The largest phase and the one with the most settled detail — §10 of
`review_pipeline_execution.md` is the checklist. Three sub-waves, in order.

### 4a — E1: make `main.R` run twice (D5, D6, D8)

The blocker is **X-1**: a production run dirties `config.yml`, `README.md` and `NEWS.md` and
never commits them, so the next run fails pre-flight. Also here: remove **every**
`readline()` (X-2/X-5, closes #128); one `.computePipelineVersion()` called by step 1 with
its result passed forward (X-4); `on.exit` back to `develop` and `develop` enforced as the
release source (X-10); remove `compress` (X-13); `executionTimestamp` into the run manifest
(X-12); **create the release tag** in `promoteRelease()` (X-20) and settle D5's merge-strategy
follow-on — a squash-merged release PR orphans the tag.

### 4b — E2: the six-step API (D1, D4, D13, D14, D17)

**Build the CSV-shape scanner first.** Pull the per-file scan out of `reviewExportSchema()`
(`R/postProcess.R:263-330`) into `scanCsvShape(path)`. Three consumers must agree on it — the
disclosure guard's identifier check, `approveExportFiles()`, and `reviewExportSchema()`
itself. Build it before the guard or "what columns does this CSV have" gets three
implementations that drift the way the hash layer did in #165.

Then the six verbs under their v1 names (memo items 4–6): `checkStudyState()` exported and
standalone (closes G5), `buildStudyInputs()`, `runStudyTasks()` reduced to cohorts + tasks,
`runStudyPostProcessing()` absorbing `pretty` and gaining the disclosure guard (D17), plus new
`prepareForPublish()` and `promoteRelease()`. Each validates its own preconditions. D13's
merge rules, D14's per-block isolation, D9's staging-directory swap, and the four filed
defects (#169, #170, #171, #172) land here.

**`executeStudyPipeline()` is the seventh function and lands last in 4b** — the wrapper over
steps 1–4 (memo item 20). The name is reserved for the tier, *not* for step 3, which this
plan previously called `executeStudyPipeline()`; step 3 is `runStudyTasks()`. Build it after
the four step functions, since it needs their return types to exist before it can thread the
plan, the sealed manifest and the run identity between them. It also absorbs the cohort table
lease and connection teardown, which no individual step can own. `main.R` and `addMainFile()`
are rewritten against it, which is why the template rewrite belongs here rather than in 4a.

### 4c — E4: the durable record (D10, D15)

`runManifest.yml` replacing `qc_processMeta.csv`; named `rerunTriggers` replacing the
booleans (closes #130); per-task output hashes verified before skipping; the `dataVersion`
probe; the working-directory lock; #131's env vars.

### Open inside this phase

**D17's parameters.** `minCellCount` default, how a suppressed value is written, which columns
count as identifiers, and where the exclusion manifest lives. The *mechanism* is settled.
Decide these before 4b, not during it.

**How far the wrapper reaches.** `executeStudyPipeline()` covers steps 1–4 and owns the cohort
table lease and connection teardown for that span. Steps 5 and 6 sit outside it, so a failure
inside either is not covered by the wrapper's `on.exit`, and step 6's return-to-`develop` stays
step 6's own. Either the wrapper grows to all six — which the `closePipeline()` draft would make
natural, since that function runs on every branch — or 5 and 6 own their teardown separately.
Decidable during 4b rather than before it: the 1–4 wrapper is correct either way and nothing in
it has to be unwound to extend it.

**Settled, recorded here so it is not relitigated:** the wrapper is a *convenience*, not an
enforcement boundary. The four step functions stay exported and standalone, which keeps D4
intact. The handoff objects are un-addressable during a wrapper run because they live in its
scope, but picard cannot stop a hand-assembled run and does not claim to.

---

## Explicitly out of this plan

| | Why |
|---|---|
| **#160 / `picard.derived`** | Decision-gated on a question that is not technical: **does picard become two packages, and who owns the second one** — scope, release cadence, and who carries the dbms-platform SQL risk (#155 is the live example). Doing #160 first commits picard to an extension API with no extension behind it. It also carries a data-loss trap: an absent extension package drops its rows while the disk side keeps listing its folder, so its files become orphans — **deleted** under `orphanAction = "remove"` |
| **#145** (concept-set-based cohorts) | New capability; follows #160's registry |
| **#153** (Database class) | Unless pulled forward for #144 decision 6 |
| **#179** (checksum misses SqlRender translation) | Post-v1, and blocked on #153. The likely fix forces a one-time rebuild of every cohort in every study |
| **#174** (nine query methods return `NULL`, one a tibble) | Unmilestoned. Worth fixing — `nrow(NULL)` is `NULL`, so the obvious guard passes vacuously and the failure surfaces several calls later — but it is not v1-sequenced |

**Worth doing opportunistically, inside whichever phase touches the file:** the ~10 inline
`if`/`else` assignments outside the manifest classes (`renv.R:132`, `make.R:761`/`:944`,
`validation.R:757`/`:860`/`:929`, `cohort_builders.R:37-38`, `secrets.R:60`,
`execute.R:368`) — the same CLAUDE.md violation already cleaned up in the manifests. Phase 4
touches `validation.R` and `execute.R`; Phase 1 touches `make.R`.

**The test-coverage hole to close during Phase 2:** 37 of the suite's 39 skips are
Capr-gated, and eight call sites in `test-ConceptSetManifest-management.R` still use the
Capr fixture. This has shipped silent gaps **twice** — during #121 the concept-set half of a
lockstep fix skipped, and during #165 three assertions pinned to the old hash producer could
not fail on any machine without Capr. Phase 2 adds assertions across both manifests;
`csm_test_atlas_fixture_jsons_no_capr()` is the pattern to use.

---

## Open decisions, consolidated

The gates, in the order they are needed.

| # | Decision | Gates | Needs |
|---|---|---|---|
| 1 | ~~D16 size measurement~~ | — | **Settled 2026-12-03: 5.0M** on a known-large study. Option (b) confirmed; (c) fallback dropped; path collapse ungated |
| 2 | ~~`inputs/conceptSets/` asymmetry~~ | — | **Settled 2026-12-04: intentional.** No derived tier, no SQL source route; both already carry `manifest_parity_allowlist()` entries. Now stated in `listDefaultFolders()`'s docstring |
| 3 | ~~Do concept sets get `databaseId` / `displayName`?~~ | — | **Settled 2026-12-03: both fields on both tables**, satisfied by counterpart members rather than allowlist entries |
| 4 | **Definition or metadata?** | Phase 2 | Recommend `databaseId` = definition (stale + hash), `displayName` = metadata. Accept the one-time all-tasks re-run |
| 5 | **What `databaseId` names** | Phase 2 | Recommend config-block name; requires `configBlock` on `ExecutionSettings` |
| 6 | **`is_output` (#144, @csng14)** | Phase 2 | In or out. Free as part of v2, expensive as a v3 |
| 7 | **#144 vs #153** | Phase 2 | Recommend accepting that #144 ships a field #153 later narrows |
| 8 | **Derived `databaseId` inheritance** | Phase 2 | Recommend inherit-and-intersect from parents when unspecified |
| 9 | **Verify mode** | Phase 3b | **Katy.** Establish the lane split first; offer definition-change-only if it does not reconcile |
| 10 | **D17 parameters** | Phase 4b | `minCellCount` default, suppression representation, identifier columns, manifest location |
| 11 | **D5 merge strategy** | Phase 4a | Merge commit, or tag `main` after the merge — a squash orphans the release tag |
| 12 | ~~⚠️ **Pull D9's export guard forward?**~~ | — | **Closed 2026-12-14.** The guard protected a committed export from being overwritten by a run. With the export gitignored (memo item 21) there is no committed export to protect, and the test lane it originally guarded was already removed 2026-12-04. Nothing to pull forward |
| 13 | **Where the manifest scaffold lands** | Phase 3b | Moved out of Phase 1: the creation model is #163's to decide, and it should follow Phase 2's schema v2 rather than precede it |

---

## Milestones

Current state: **Manifest Updates** (3 open — #144, #163, #176), **Improve Production
Execution in Picard** (6 open), **0.0.9 — data loss fixes** (closed).

Suggested mapping, one milestone per phase so the phase boundary is visible in the issue
tracker:

| Phase | Milestone | Carries |
|---|---|---|
| 1 | **v1 — repository structure** — **closed** | Wave ES; X-11, X-14, X-15, #147. Issue text in `wave_es_issue.md` |
| 2 | **Manifest Updates** (existing) | #144, and #176 moves out to Phase 3 |
| 3 | **v1 — inputs workflow** | #162, #163, #176, #69, #119, #62 |
| 4 | **Improve Production Execution in Picard** (existing) | #128, #130, #131, #136, #117, #138, #169–#172 |

Four issues in either review doc are **unmilestoned and unfiled as phase work** — Wave ES
has no issue at all. Filing one for Phase 1 is the first concrete step.
