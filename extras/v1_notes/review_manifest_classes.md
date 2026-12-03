# Picard — Manifest Classes: Decisions and Findings

**Reviewed:** 2026-11-17 · **Revised:** 2026-12-02 (lockstep closed, #161 done; delete
path closed, #177 done)
**Against:** `ml_manifest_work` @ `9e03111`, plus `ml_manifest_work_delete_177`
**Code read:** `R/CohortManifest.R`, `R/ConceptSetManifest.R`, `R/CohortDef.R`,
`R/ConceptSetDef.R`, `R/manifest_helpers.R`, `R/manifest_hash.R`,
`R/manifest_legacy.R`, `R/cohort_builders.R`, `R/WebApi.R`
(`R/migrateCohortManifest.R` and `R/migrateConceptSetManifest.R` were retired by #157)
**Related:** `review_pipeline_execution.md` (the execution track — its **D11** settles #163
and its **D12** settles #162, both of which sit in the Manifest Updates milestone)

Supersedes `manifest_class_review.md` and `notes_v1_pathway.md`.

---

## How to read it

Three parts.

- **Part I — what remains.** The current state, the remaining work in order, the open
  decisions that block it, and what is not yet filed. **Start here.**
- **Part II — reference.** How the code works today, with file:line references: the
  three-layer model (§1), the two classes (§2, §3), path handling (§4), hashing (§5),
  input builders and the #163 decision (§6, §6.1), and Katy's review input (§7).
- **Part III — completed.** The record of work already landed, kept for the reasoning
  rather than the status: the delete path (§3.2, #177), the lockstep alignment (§3.1,
  #161), #173 (§6.2), #167 (§6.3),
  #121 (§6.4), #166 (§6.5), the hash layer and schema baseline (§5.2, #157 + #165),
  renderer provenance and #179 (§5.3), the withdrawn H7 and H5 findings and the demoted
  H6 (§5.1), and the original F1–F8 / H1–H8 disposition.

Section numbers are stable — they are cited throughout and in commit messages, so
completed sections keep their original numbers even though they now sit at the back.
Decision records are **M1–M12**, in Part II.

---

# PART I — WHAT REMAINS

## Where this stands

**0.0.9 is closed.** Every issue in the milestone is done: #158, #69, #173, #139, #121,
#166, #167. Nothing in that milestone is open.

**The gate is closed.** #157 and #165 are both done — the v0 schema baseline, the
migration runner, the single hash producer, the hash-format transition, and renderer
provenance. Everything that was waiting on them is now unblocked. §5.2, §5.3.

**#165 is closeable.** Every scope item is complete, including the documentation item that
was checked off early — the vignettes still carried the "MD5" claim and two false
behavioural claims until §5.3. The one piece that remains is filed as **#179** (post-v1).

**Lockstep is closed.** #161 is done and merged (PR #180, `9e03111`) — the two classes are
aligned, the shared mechanics moved to `manifest_helpers.R`, and `test-manifest-parity.R`
now fails the build when a member is added to one class without a counterpart or an
allowlist entry. §3.1.

**#177 is done** on `ml_manifest_work_delete_177` — the delete ordering reversed, the two
false-success paths closed, the concept-set refresh added, and the refresh-after-write rule
it inherited from #161 written into CLAUDE.md. Two further defects were found while fixing
it and are in the same pass. §3.2.

**Nothing in the milestone is code-ready any more.** Everything that remains — **#144**,
**#163**, **#160** — is waiting on a decision. #160's code blocker went with #161, but it
is the prerequisite for **splitting the derived builders into a second R package**, so it
cannot start before that split is agreed; it sits in *Decision-gated* alongside #144 and
#163.

| | |
|---|---|
| **Next real work** | **None without a decision first.** #177 (§3.2), #161 (§3.1) and #159 (§5.5) are all done. The three issues left in the milestone each need an answer before code: #144's four questions, #163's workflow, #160's package split |
| **Strategic blocker** | **#163** — how input builder scripts are sourced. Three open questions, Katy objecting on one. Do not implement around it — §6.1 |
| **Blocking the execution track** | **#144** — exec D11's builder-loop collapse and D13.8b both wait on it. Three of four questions still open |
| **Open review input** | Katy objects to exec D11's verify mode (#163); #176 is further input on #163(a). §7 |
| **Newly landed** | **#161** — the two manifests aligned, shared mechanics extracted to `manifest_helpers.R`, lockstep enforced by `test-manifest-parity.R`. Three live bugs fixed along the way, incl. concept-set indexes that could never be rescoped. §3.1. Before it: **renderer provenance** — the surviving half of H2, a CirceR/SqlRender fingerprint per run with attribution in both the rerun decision and the generation summary. §5.3 |
| **Newly filed, post-v1** | **#179** — the cohort checksum covers CirceR rendering but **not** SqlRender translation, so a SqlRender upgrade silently *skips* regeneration and leaves tables built by the old translator. The inverse of H2 and worse. §5.3 |

---

## The work remaining, in order

### Now — needs nothing from anybody

**Empty.** #177 was the last of these and is done (§3.2). Everything left in the milestone
is waiting on a decision rather than on code.

### Decision-gated, not dependency-gated

**#144**, **#163** and **#160**. All three sit late because of open questions, not missing
code.

**#144 → #163.** One inversion worth knowing: **#144 answers #163's question (c)** —
collapsing the per-block builder loop — so landing #144 makes #163 a smaller decision. The
dependency runs #144 → #163, not the reverse.

**#160 is a packaging decision, not a refactor.** Its code blockers are gone — #157, #159
and #161 all rewrote the ground it sits on, and that is finished. But the registry is not
wanted for its own sake: the issue opens *"Prerequisite for moving the derived cohort
builders into a separate add-on package."* The registry exists so that **`picard.derived`**
— nine builder methods and ten `inst/sql/` templates, on its own release cadence and its
own cross-platform test suite — can register types picard core has never heard of. Doing
#160 without that split commits picard to an extension API with no extension, and the shape
of the API follows from the split's terms (free functions rather than an R6 subclass is
already forced, because `loadCohortManifest()` constructs `CohortManifest` directly, so a
subclass would make the dependency circular). So the question to answer first is not *how
does the registry work* but **does picard become two packages, and who owns the second
one** — scope, release cadence, and who carries the dbms-platform SQL risk (#155 is the
live example of that risk). Until that is settled, #160 is premature, and it carries a
data-loss trap on top — see *Open decisions*.

### Not v1-sequenced

**#145** (concept-set-based cohorts) — new capability, easier after #160's registry.
**#162** is mechanically independent but rewrites `sourceInputBuilderScripts()`'s
signature, the same function #163 restructures — hold it with #163.
**#153** (Database class) is the one cross-milestone coupling.
**#174** (nine query methods return `NULL`, one returns a tibble) — unmilestoned, and a
real footgun: `nrow(NULL)` is `NULL`, so the obvious guard passes vacuously and the
failure surfaces several calls later.
**#179** (checksum does not cover SqlRender translation) — unmilestoned, post-v1. Blocked
on a decision that wants **#153** settled first; the likely fix forces a one-time rebuild
of every cohort in every study, so it needs #157's disclosure treatment. §5.3.

### The dependency graph

```
 0.0.9  ──  CLOSED  (#158, #69, #173, #139, #121, #166, #167)
              │
 Gate  ──  CLOSED  (#157 + #165 — schema baseline, migration runner, hash layer)
              │
 Lockstep ─ CLOSED  (#159 done §5.5 ── #161 done §3.1)
              │
 Code  ───────┴── #177   DONE §3.2  (one of its five scope items had already
                                     landed in #161; two more defects found
                                     while fixing it)

 Decisions ─┬── #144 ── #163        (#144 answers #163(c))
            └── #160                (gated on the picard.derived package split,
                                     not on code — then #145 follows its registry)
```

**The dependency chain is empty, and so is the code-ready queue.** Everything left needs a
decision: #144 and #163 on the input-builder workflow, #160 on whether picard splits into
two packages. #145 is a new capability that follows #160's registry rather than v1 work.
Independent of the graph entirely: nothing left — #168 is done (§5.4) and the renderer
item is now #179.

---

## Open decisions

These block code. Everything in *The work remaining* above is independent of them.

| | Needs |
|---|---|
| ~~**#177** — refresh after write~~ | **Settled and recorded** in CLAUDE.md (§3.2): a method that changes a manifest row leaves `.manifest` in agreement with the db, by refreshing or by maintaining the list inline, with the three exemptions named. Kept here for the measurement behind it. **Inherited from #161, which closed without recording it.** #161's parity test diffs *member names*, so it cannot see a method that writes and forgets to refresh — the omission is symmetric across both classes. Re-measured as of `9e03111` by walking every method that executes an `INSERT`/`UPDATE`/`DELETE` against a manifest table: **`deleteConceptSet()` is the only public writer left that does not refresh.** The other three categories are all exempt for a reason, which is what makes the rule writable. `syncManifest()` — the one the issue names — is **not** an omission: it mutates `.manifest` inline as it walks and resyncs from the db only on rollback (`CohortManifest.R:5202`, `ConceptSetManifest.R:3175`), and its row writes go through `soft_delete_row()` / `refresh_*_hash()`, which are private and called only from there. `cleanCohortTable()` flips `deleted` → `purged`, a transition between two states that are already absent from `.manifest`. `executeCohortGeneration()` changes DBMS state, not rows. So the rule to write down is narrower than #177 assumed: **every method that changes a manifest *row* leaves `.manifest` in agreement with the db — inline or by reload.** §6.3 |
| **#163** — verify mode | **Katy objects** (§7). Exec D11 made it default-on in the release lane; she wants to edit builders and re-run in one pass |
| **#163** — script organization | #46 closed *into* #163: is the builder set a fixed six, or analyst-organized? Changes the shape of the code, not a default. **#176 is requirements input on this from the person who uses the templates** — §6.1 |
| **#144** — three questions | ~~scalar vs. array~~ answered: a list (Katy, §7). Still open: whether concept sets get both fields; whether a `databaseId` change is definition or metadata; `displayName` uniqueness |
| **#144** — `databaseId` meaning | picard already uses the name for two things (`databaseName` value vs. config-block name). Recommend **config block name**, which needs `configBlock` plumbed onto `ExecutionSettings` |
| **#144 vs #153** | `databaseId` should ultimately be a foreign key into #153's Database class. Either accept that #144 ships a field #153 reshapes, or pull #153 forward |
| **#179** — how to act on the fingerprint | Four options in the issue, none chosen. The honest obstacle: the obvious fix (hash post-translate SQL) drags `getManifestHash()` into being dialect-dependent, since it folds in `getSqlHash()`. The two options that avoid that both want the checksum table to be migratable and owned — which is **#153**, so settle that first. Post-v1 |
| ⚠️ **#160** — does picard become two packages? | **The decision the issue is a prerequisite for, and it is not a code question.** #160's registry exists so `picard.derived` can register cohort types core has never heard of — nine builders and ten `inst/sql/` templates moving out, on their own release cadence. Needs: is the split agreed; who owns and releases the second package; who carries the dbms-platform SQL risk (#155 is the live example); and does the add-on surface stay free functions (already forced — `loadCohortManifest()` constructs `CohortManifest` directly, so an R6 subclass in a dependent package is circular). Doing #160 first commits picard to an extension API with no extension behind it, and the API's shape follows from the split's terms |
| ⚠️ **#160** — unknown types | Must a manifest open when it references a `cohort_type` whose package is absent? **Not only about opening.** Items 4–10 of the layout table move to an extension package, and all seven render into `derived/`, which core still globs because `custom_derived` lives there. An absent extension drops them from the row side while the disk side keeps listing their folder, so their files become orphans — reported under `orphanAction = "warn"`, **deleted** under `"remove"`. Verified by simulation. **Rule: an undeclared `cohort_type` must put its folder out of scope, never make its files orphans.** §6.5 |

---

## Not yet filed

| | |
|---|---|
| **Capr-gated fixtures** | 37 of the suite's 39 skips are Capr-gated, and eight call sites in `test-ConceptSetManifest-management.R` still use the Capr fixture. Concept-set behaviour tested only through it is untested wherever Capr is absent — which, with no CI running tests, means everywhere but a developer's machine. **Hit twice now.** During #121 the concept-set half of a lockstep fix silently skipped. During #165 three of the six test assertions pinned to the old hash producer sat inside Capr-gated tests, so they could not fail on any machine without Capr — the hash-format change would have shipped with those assertions silently un-run. `csm_test_atlas_fixture_jsons_no_capr()` is the pattern to prefer; the #165 tests use it throughout |
| **Inline `if`/`else` assignments** | ~10 outside the manifest classes: `renv.R:132`, `make.R:761`/`:944`, `validation.R:757`/`:860`/`:929`, `cohort_builders.R:37-38`, `secrets.R:60`, `execute.R:368`. Same CLAUDE.md violation already cleaned up in the manifests |
| **`deparse(body(...))` assertions** | `test-renv.R:103` — a source-text assertion rather than a behavioural one. The two in the manifest tests came in with PR #175 and were removed; this one predates it, so the pattern was already in the codebase |

---

## Walkthrough script

`hidden/misc/syncManifest_walkthrough.R` builds a disposable study repo under `tempdir()`
carrying one of every case `syncManifest()` can hit — healthy row, hash drift, missing
file, parent with a derived child, a row soft-deleted with its file left behind, orphans at
top level and in subfolders, and a directory named like a definition file. Sourcing it
defines helpers and runs nothing; section 7 is a step-through script.

---

# PART II — REFERENCE: how the manifests work today

## Decisions at a glance

| | Decision | Outcome |
|---|---|---|
| **M1** | Where a registered definition file lives | **Staged inside the repo.** `add*()` copies the caller's file into `inputs/` and registers the copy; a row can never point outside the study repo. Done in #158 |
| **M2** | How a staged file is named | From the **label**, via `manifest_label_to_filename()` = `snakecase::to_snake_case()` — the package-wide convention (9 other call sites). The label fixes the name at **first registration only** |
| **M3** | ATLAS filenames | **Unchanged.** `saveName` (carrying the ATLAS id) still wins; only the previously-unsanitized label fallback routes through M2 |
| **M4** | Filename collisions | **Abort before any disk write.** `to_snake_case()` is not injective, so two legal labels can collide; a verbose error naming both is the remedy. No auto-disambiguation |
| **M5** | Existing files on upgrade | **No migration.** The derived upsert already pins its destination to the registered file, so "new registrations only" is free. Case-only renames are hazardous on case-insensitive filesystems and `getManifestHash()` excludes `file_path`, so there is no correctness gain |
| **M6** | `file_name` in the load CSVs | **Rejected with an error**, not ignored. Unrecognized load columns become *tags*, so merely unreserving it would have put it in `getManifestHash()` as study metadata |
| **M7** | Generated vs staged file writes | Generated content uses `readr::write_lines()` (always LF); staged content is a **byte-exact `fs::file_copy()`**. Base `writeLines()` emitted CRLF on Windows, so one cohort hashed differently per platform |
| **M8** | Input-builder workflow (#163) | **Settled in exec D11**, not here: `skipInputBuilders` removed, both manifests scaffolded by `initUlyssesRepo()`, init functions made quiet-idempotent. ⚠️ **Verify mode is contested** — Katy objects (§7); treat it as open |
| **M9** | Script evaluation (#162) | **Settled in exec D12**: the pipeline never uses `globalenv()`; one child env per script |
| **M11** | What an unregistered file means | **Not a defect, so not deleted.** A row with no file is broken — it claims an input that is not there. A file with no row is *inert*: never hashed, never generated, never exported, so nothing needs enforcing. `syncManifest()` reports it; `cleanupOrphans()` removes it only when called. The 1 row = 1 file invariant binds rows, not files. §6.5 |
| **M12** | Where the manifest's files live | **Top level of `json/`, `sql/`, `derived/` only.** Registered destinations are always flat (`fs::path(dir, label_filename, ext)`), so a nested path is by construction *not* a manifest file — it is builder support material. The orphan glob therefore goes **non-recursive**, which is a correct description of scope rather than an ignore convention. §6.5 |
| **M10** | What identifies a manifest row | **`label`, uniformly.** `atlasId` is an **API locator**, meaningful only on the ATLAS route and absent everywhere else — it is never promoted to an identity. #121's rename works by consulting it *only* when the label lookup misses and the caller passed `stopIfExists = FALSE`. §6.4 |

---

## 1. The three-layer model

Every manifest is the same three things kept in agreement:

```
   R6 object (in memory)        SQLite table              files on disk
   ─────────────────────        ────────────              ─────────────
   private$.manifest            cohort_manifest           inputs/cohorts/json/*.json
   = list of CohortDef          one row per file          inputs/cohorts/sql/*.sql
                                                          inputs/cohorts/derived/*.sql
```

Four invariants, genuinely enforced in code:

1. **1 row ⇄ 1 file.** The row is metadata *about* a file; the file is the definition.
   `syncManifest()` is the reconciler.
2. **One manifest to rule them all.** A single sqlite per input kind, for the whole study,
   across every database. (What #144's `databaseId` is meant to preserve.)
3. **Uniqueness by `label`** — a partial unique index plus R-level validators.
4. **Upsert keyed on `label`,** gated by `stopIfExists`.

The R6 object is a **cache, not the source of truth**: every method opens its own
short-lived connection (`DBI::dbConnect` … `on.exit(dbDisconnect)`) rather than holding one
open, and each *mutating* method ends by calling `private$load_manifest_from_db()`.

This is a *connection* pattern, not a *write* pattern — a steady-state load is a pure read,
measured byte-stable. That is why **#132 was closed**: the diff-on-every-run reports are
#139 (concept-set JSON refetched non-canonically → `syncManifest()` corrects the hash →
sqlite bytes move), not the connection pattern. A `mode=ro` URI would not have prevented
either real write, and would break `init_manifest()`.

---

## 2. `CohortManifest` (`R/CohortManifest.R`)

### Schema — `init_manifest()` (`:45`)

| Column | Notes |
|---|---|
| `id` | INTEGER PRIMARY KEY, assigned `MAX(id)+1`, **never reused** (see F6) |
| `label` | NOT NULL, unique among registered rows — the analyst's key |
| `category` | NOT NULL, free text |
| `tags` | JSON object string, nullable |
| `file_path` | NOT NULL, repo-root-relative, unique among registered rows |
| `hash` | NOT NULL, `rlang::hash()` of raw file contents |
| `source_type` | `atlas` \| `capr` \| `circe` \| `sql` \| `derived` |
| `cohort_type` | `circe` \| `custom` \| `subset` \| `union` \| `complement` \| `composite` \| `oprior` \| `tprior` \| `censor` \| `custom_derived` |
| `depends_on` | JSON int array of parent ids, nullable |
| `dependency_rule` | JSON object of build parameters, nullable |
| `status` | `active` \| `stale` \| `deleted` \| `purged` |
| `created_at` / `updated_at` / `deleted_at` | |

Two partial unique indexes on `label` and `file_path`, scoped `WHERE status IN
('active','stale')`. `ensure_registered_index()` (`:110`) drops and recreates them on load
when the stored definition differs — how older `status='active'`-only indexes widen. It
degrades to a warning rather than an abort if widening would violate uniqueness.

> **Schema evolution now runs through `R/manifest_legacy.R`** (#157, §5.2): a versioned
> schema registry, a `picard_meta` version stamp, column-based detection for unstamped
> databases, and a migration runner that applies each step with its version bump in one
> transaction. This replaced `CREATE TABLE IF NOT EXISTS` plus the one-shot
> `migrateCohortManifest()`, which dropped and rebuilt and refused to run twice — and
> which could not see a stale column list at all, because `IF NOT EXISTS` keys on the
> table *name* only. #144's new fields are the first migration to register here.

### Status lifecycle

```
  (insert) ──> active ──────────────────────────────> deleted ──> purged
                 ▲  │                                   ▲
                 │  │ definition changed                │ file vanished (syncManifest)
                 │  ▼ (own or a parent's)               │ deleteCohort()
                 └─ stale  ──(regenerated in DBMS)──────┘
```

- `stale` rows are **still registered** — they own their label and file path, count as valid
  parents, appear in `tabulateManifest(filter="active")`, and stay in memory so
  `executeCohortGeneration()` can regenerate them.
- Staleness is *per study*, clearing is *per database* — the flag clears when **this**
  database's checksum table is up to date. Already a single-manifest/many-databases
  compromise, and directly relevant to #144.
- `cascadeStaleDownstream()` (`manifest_helpers.R:1907`) propagates to transitive
  dependents; `findTransitiveDependents()` (`:1842`) is the walker.
- Soft delete only; `cleanCohortTable()` (`:5134`) purges DBMS rows then flips
  `deleted` → `purged`.

### Where the invariants live

Read the private layer first: `validate_label_unique()` (`:253`),
`resolve_derived_upsert()` (`:307`), `destination_for()` (`:377`),
`upsert_derived_cohort()` (`:408`), `validate_filepath_unique()` (`:538`),
`validate_parent_cohorts_exist()` (`:567`), `insert_cohort()` (`:946`),
`update_cohort_def()` (`:1034`).

Note `validate_filepath_unique()` is called from **one** place. The one-row-per-file
invariant is currently enforced three different ways — a `cli` validator on the CIRCE route,
an inline comparison on the SQL route, and the DB index everywhere else (a raw DBI error,
*after* the file is written). Consolidating that is #161's business.

### Derived-cohort upsert — the subtlest logic in the class

`upsert_derived_cohort()` (`:408`) distinguishes **definition change** from **metadata
change**:

- *definition* = file hash, resolved file path, `depends_on`, `dependency_rule`
  → marks `stale` **and** cascades downstream.
- *metadata* = `category`, `tags` → updates in place, generation status untouched.
- *neither* → logs "nothing to do" and does **not** touch `updated_at`.

That last branch is load-bearing: builder scripts are re-sourced on every pipeline run, so
an idempotent re-run must not invalidate generated cohorts or dirty the sqlite.
`manifestValueUnchanged()` (`manifest_helpers.R:1816`) serves the same purpose in
`update_cohort_def()`.

`resolve_derived_upsert()` (`:307`) refuses to: upsert when `stopIfExists=TRUE`, convert a
source cohort into a derived one, change `cohort_type` under an existing label, or introduce
a dependency cycle. It keys on **label** — which is why M4's destination check had to be
added separately, and why a collision used to destroy a file before failing.

### Generation — `executeCohortGeneration()` (`:5294`)

1. `validateExecutionSettings()`; connect (disconnect only if we opened it).
2. `checkCohortTables()` → create missing ones.
3. `build_dependency_graph()` → `validate_no_cycles()` → `topological_sort()`
   (`cohort_builders.R:85`) — parents always before children.
4. Per cohort, `evaluate_cohort_skip_status()` (`cohort_builders.R:326`) compares the
   cohort's hash (or `compute_dependency_hash()`, `:254`, for derived) against the DBMS
   checksum table. Skip → clear `stale`; otherwise generate.
5. First error aborts the remainder, reported as `"Not generated"`.

`retrieveCohortCounts()` (`:5543`) then joins `label` + `tags` back from the in-memory
`CohortDef`s. **Column order is hardcoded** — #144 adds `displayName` here, so any
dissemination script reading `cohortCounts.csv` positionally breaks.

---

## 3. `ConceptSetManifest` (`R/ConceptSetManifest.R`)

Same shape, smaller: no derived tier, so no `depends_on`, no `cohort_type`, no `stale`.
Schema: `id, label, category, tags, file_path, hash, status, created_at, updated_at,
deleted_at`.

It owns vocabulary tooling with no cohort analogue: `combineConceptSets()` (`:1959`),
`extractSourceCodes()` (`:3077`), `extractIncludedCodes()`, `grabConceptInfoFromSet()`.

### Lockstep drift — #161

`CLAUDE.md` says the two are maintained in parallel; nothing enforces it. **Correct
deviations** (do not "align" these): the derived tier, DBMS generation, the SQL/CIRCE source
routes and the `stale` status tier are cohort-only because concept sets have no dependency
graph and no DBMS artifact. Vocabulary tooling and `combineConceptSets()` are concept-set
only.

**Unintentional drift** — every `→ #161` row below is **closed**; see §3.1 for what each
became:

| | |
|---|---|
| `migrate_schema()` exists only on `ConceptSetManifest` (`:218`) | → #157, **done** (§5.2) |
| no R-level `file_path` uniqueness check on the concept-set side | → #161, **done** |
| label uniqueness **inline-duplicated 4×** vs. one `validate_label_unique()` | → #161, **done** — seven copies, not four |
| `load_manifest_from_db()` has no `ORDER BY` in `CohortManifest` (`:148`); the concept-set one has `ORDER BY id` (`:71`) | → #161, **done** |
| concept-set indexes are plain `IF NOT EXISTS`, so can never be widened | → #161, **done** |
| naming: `resolve_path`/`resolve_file_path`, `insert_cohort`/`insert_concept_set`, `find_registered_*`/`find_active_*` | → #161, **done** |
| `print`, `statusReport`, `reloadFromDb`, entry-tibble resolvers are cohort-only | → #161, **done** |
| **`deleteConceptSet()` never refreshes `.manifest`** — a literal `TODO` in the source. `deleteCohort()` refreshed. The write-side half of the missing `reloadFromDb` above | → **#177**, **done** (§3.2). #161 had already shipped `ConceptSetManifest$reloadFromDb()`, so only the write side remained |
| both deletes print `cli_alert_success` after a *failed* status UPDATE — the `tryCatch` handler only alerts, so execution falls through. The concept-set handler's `return(invisible(NULL))` is inside the handler and returns from it, not from the method (F5's family, missed because the review only grepped the two `load_manifest_from_db()` cases) | → **#177**, **done** (§3.2). Symmetric across both classes, so #161's parity test could never have caught it — and the file was deleted *before* the UPDATE, which is the half with a persistent consequence |
| `viewManifest()` signatures diverge materially (`tagDelimiter` vs `tags_format`) | → #161, **done** — and the renderers diverged too, not just the arguments |
| `insert_concept_set()` relativizes *inside* the insert (`:151`); `insert_cohort()` expects the caller to have done it | → #161, **done** |
| ~~`addConceptSetFile()` never checked label uniqueness~~ — `addCirceCohort()` always called `validate_label_unique()` before staging; the concept-set side had no check, so a duplicate label surfaced as #158's *filename* collision instead | **fixed** (`b601bb5`) — §6.4 |
| the label lookup sits in different places: `ConceptSetManifest` looks it up unconditionally then branches on `stopIfExists`; `CohortManifest` looks it up only inside `if (!stopIfExists)` and relies on `validate_label_unique()` afterwards. Same outcomes, different control flow in the function #121 just touched | → #161, **done** — both now route through one shared lookup |
| `loadConceptSetManifest()` not root-aware | → #159, **done** (§5.5) |

**Make lockstep enforceable:** a test diffing the two member sets against an explicit
allowlist of intentional deviations. The allowlist becomes the decision record. **Done —
§3.1.**

---

## 4. Path handling — #159 (**done**, §5.5)

`file_path` is stored **relative to the study repo root**. Three helpers own it:

- `findStudyProjectRoot()` (`manifest_helpers.R:27`) — walks up; cached once in
  `private$.projectRoot`.
- `manifest_path_relative()` (`:70`) → `private$to_manifest_path()` — the **write** form.
- `resolve_manifest_path()` (`:101`) → `private$resolve_path()` — the **read** form.

`CohortDef`/`ConceptSetDef` always hold an **absolute** path internally, with
`getDisplayPath(root)` for display. That boundary is deliberate and should survive #159.

### The problem: one signature, two jobs

`resolve_manifest_path()` serves both "resolve a path read out of a sqlite row" (should be
one convention, pure string composition) and "resolve a caller-supplied input path" (where
absolute is legitimate). Because one function does both, it has to guess — hence the disk
probe, *"try each candidate, the first that exists wins"*.

Only **one** of its three tiers is legacy:

| Tier | Form | Status |
|---|---|---|
| 1 | absolute | **load-bearing** — input paths are often absolute |
| 2 | repo-root-relative | **current** — the only form new rows get |
| 3 | manifest-folder-relative (`json/x.json`) | **pre-v1 only** |

#158 landed the guard that makes every *new* row tier 2 by construction (a staged path
cannot escape the repo). #157's stamp — now in place — is what makes tier 3 safe to
delete, so #159 is unblocked. Then:
`resolve_stored_path()` / `resolve_input_path()`, `validate_filepath_unique()` becomes raw
string comparison, the `file_path` unique index becomes sound rather than decorative, and
`normalize_manifest_paths()` (`:806`) plus its two exported wrappers retire.

`manifest_resolve_destination()` (`:191`) already splits these two jobs internally as
`input_path()` / `stored_path()` — a miniature of what #159 should do globally.

---

## 5. Hashing and change detection — #165

Three distinct hashes. Get them straight before touching the schema.

| Hash | Over what | Stored | Used for |
|---|---|---|---|
| `manifest.hash` column | raw file bytes | sqlite row | `syncManifest()` drift detection |
| `CohortDef$getSqlHash()` | **rendered SQL**, line endings normalized | per-database `<cohortTable>_checksum` | skip/regenerate a cohort |
| `getManifestHash()` (`:1499`) | id, label, category, tags, cohort_type, source_type, depends_on, dependency_rule, + each `getSqlHash()`, ordered by id | `exec/logs/task_run_history.csv` | `shouldRerunTask()` → task rerun |

Two deliberate properties of `getManifestHash()`: `file_path` is **excluded** (path
normalization must not force reruns — which is also why M5 declines to rename files), and
JSON columns are canonicalized via `manifest_canonical_json()`
(`manifest_helpers.R:450`), which as of #165 sorts object keys recursively as well as
normalizing whitespace — array order stays significant.

**Consequence for #144:** a field that can change the analysis must enter
`getManifestHash()`, or editing it will silently fail to rerun tasks. Both new fields
qualify. And both must enter `list_tags_in_row()`'s reserved list
(`manifest_helpers.R:2202`) or they become
*tags* — and then get hashed twice.

Note the hash stays global, so a change to a cohort gated to `db_a` will also rerun `db_b`'s
tasks. Conservative and acceptable; called out in NEWS.

The eight defects in this layer were **H1–H8**. All are now closed — H1/H3/H4/H8 by
implementation, H5 and H7 withdrawn as wrong, H6 demoted to a cleanup and done, H2
dissolved. §5.2 has the record. The rest of this section describes the layer as it now is.

### One producer

Every hash picard persists comes from `R/manifest_hash.R`. Nothing else calls a hash
function — the point being that the `hash` column has several writers (the `add*()` paths,
the ATLAS refresh paths, `syncManifest()`'s reconciler) and a value written by one is
compared against a value written by another, so their agreement has to be structural
rather than a convention that holds until someone adds a call site.

| Producer | Over what | Normalized? |
|---|---|---|
| `manifest_file_hash(path)` | the file's raw bytes, read binary | no — byte-exact, so drift detection sees a CRLF rewrite |
| `manifest_sql_hash(sql)` | rendered SQL, domain-tagged `"sql"` | yes — CRLF and lone CR to LF |
| `manifest_content_hash(text, domain)` | an in-memory string | no |

Two things in there are load-bearing. `digest::digest(..., serialize = FALSE)`, because the
default hashes R's *serialization* of the string rather than the string, which would
re-couple the value to a serialization version. And `digest(file = path)` for the column,
so the value cannot shift with the encoding a `readr::read_file()` string carries — which
also makes a picard file hash reproducible by `sha256sum`, the first time anything outside
R could verify one.

### Self-describing values, not a stamp

Hashes are stored prefixed (`sha256:<hex>`). An unprefixed value is pre-transition
`rlang::hash()`. This was chosen over a `picard_meta` hash-version row because picard
persists hashes to three places and controls the metadata of only one: the manifest sqlite
has a row to stamp, but `exec/logs/task_run_history.csv` and the per-database
`<cohortTable>_checksum` table do not. A value that declares its own format needs no side
table.

The payoff is the `*_matches()` family: a legacy stored value is re-derived *the legacy
way* and compared, so an unchanged definition is recognized rather than assumed stale.
`syncManifest()` therefore has three outcomes instead of two — unchanged, `hash_updated`
(real drift, cascades), and `hash_rebaselined` (format only: rewrite the value, cascade
nothing, report separately). `manifest_hash_legacy_content()` is the retained legacy
producer; delete it one release after the transition.

### What an upgrade costs

Spared: circe and sql cohort regeneration, and any staleness cascade. Paid once: derived
cohorts regenerate, because a dependency hash is computed over its parents' hashes plus
its own SQL hash, so recognizing a legacy value would mean maintaining a parallel legacy
hash tree through `generateCohorts()`; and every task reruns, because `getManifestHash()`
is an aggregate and cannot be compared across formats. Note the re-baseline itself
contributes nothing to the task rerun — `getManifestHash()` does not read the `hash`
column.

### The renderer — attributable now, and only partly covered

For a JSON cohort `getSqlHash()` hashes CirceR's output, so it tracks the **renderer**, not
just the file. A CirceR upgrade that changes generated SQL moves every cohort's hash with
no file change, regenerating every cohort and rerunning every task. Correct, and now
explained rather than silent — §5.3.

What the checksum does *not* cover is the rest of the chain. `SqlRender::render()` and
`SqlRender::translate()` run at generation time, after the hashed value, so a SqlRender
upgrade moves no hash and every cohort is **skipped** — leaving tables built by the old
translator, with no signal. That is **#179**, post-v1.

---

---

## 6. Input builders — see exec D11

`sourceInputBuilderScripts()` (`R/execute.R`) sources exactly **six** scripts in a fixed,
hardcoded order (concept sets before cohorts, base before derived), aborting if one is
missing or if either `R/` folder holds another `.R` file.

Its per-config-block re-sourcing loop is **today's workaround for the problem `databaseId`
exists to solve** — the comment in the loop is explicit that builders may make
database-specific manifest changes that the next block's builders overwrite (last database
wins).

Everything about this is settled in the execution track, not here: **exec D11** (#163) and
**exec D12** (#162). The manifest-side consequence is that **D11's end state is blocked on
#144**, which makes collapsing the loop safe.

⚠️ `loadCohortManifest(autoSync = TRUE)` — the default — runs `syncManifest(strict_mode =
TRUE)`, which **`unlink()`s** unregistered `.json`/`.sql` under `inputs/cohorts/{json,sql}`,
recursively. Merely loading the manifest can delete files. That is **#166**.

---

## 6.1 #163 is a major decision point, not a task

**#163 decides how input builder scripts are sourced.** It is the one item in this plan that
is a design question rather than a defect or a default, and it has absorbed two other issues
(#46 and #64 are both closed into it). It should be settled deliberately, in conversation
with Katy, and not implemented around.

Three questions, each of which changes the code rather than a parameter:

| | Question | Status |
|---|---|---|
| **a** | **What is the script set?** A fixed, hardcoded six in a mandatory order, or analyst-organized files discovered at runtime? | open — #46's navigability concern, closed into #163, **plus #176** (below) |
| **b** | **May a run mutate the manifest?** Verify mode default-on in the release lane, or opt-in, or definition-changes-only | open — **Katy objects** (§7) |
| **c** | **How many times do builders run?** Once, or once per config block? | **forced by #144**, not by #163 — see Part I |

**#176 belongs here** (@katy-sadowski, 2026-11-28 — filed after this document's last
revision and otherwise uncatalogued). The builder templates are cluttered with
commented-out code that is already out of step with the package, and
`loading_inputs.html` is hard to follow; she suggests some of its guidance should be
helper functions instead (create the `src` folder, emit a SQL template with the required
DELETE/INSERT). Her own framing is the reason it is not a separate task:
*"It sounds like there will be a major refactor of these scripts anyways."* That refactor
is #163(a). Treat #176 as **requirements input on (a) from the person who uses the
templates**, not as a docs chore to schedule around it.

Why each is load-bearing:

- **(a)** is the assumption under `sourceInputBuilderScripts()`'s validation, its mandatory
  source order, and its "no other `.R` file in these folders" abort. Changing it is a
  rewrite, not a flag. It also interacts with exec **D12** (#162), which restructures the
  same function.
- **(b)** is what #64's reproducibility guarantee now rests on, so it is not merely a
  convenience default — but it is also the thing a working analyst feels on every run,
  which is why Katy's objection carries weight that a correctness argument does not answer.
- **(c)** is already decided elsewhere: exec D1/D4's six-step model makes collapsing the
  loop mandatory, and D11 says it is unsafe until rows declare their own `databaseId`.
  **So this one is answered by landing #144, not by deciding #163.**

**Consequence.** (c) resolves itself once #144 lands. (a) and (b) need a conversation. None
of the remaining manifest-class work depends on any of the three — the four files this plan
is about contain *zero* references to the builder machinery. So #163 can stay open without
holding anything up.

---

---

## 7. Review comments from Katy — open input

Four comments from @katy-sadowski bear on this plan. Recorded here because three of them
change a decision and one closes a question.

### Verify mode — a direct objection (#163, 2026-11-21)

Posted the day *after* exec D11 settled verify mode as default-on:

> I do not agree with this. I should be able to make changes to my builder scripts and then
> re-run the pipeline in one swoop, not needing there to be 2 separate steps. It would be
> very inconvenient to need to isolate and commit cohort changes before running the pipeline.

This is the strongest open disagreement in either track, and it is about workflow cost, not
correctness — so it will not be settled by argument from reproducibility alone.

**Where the two positions may already reconcile.** D11 scopes verify mode to the **release
lane** only; D7's internal lane creates and mutates freely. If Katy is describing day-to-day
iteration, the two-lane split already gives her the one-swoop workflow and verify mode never
fires. Worth establishing first, because it may be a communication gap rather than a design
conflict.

**Where they genuinely conflict.** If she means a *release* run, D11 and D6 both require a
clean tree anyway — pre-flight's code-state check already rejects uncommitted changes
(exec X-1), so "commit cohort changes before running" is a pre-existing requirement of the
release lane that verify mode merely names. If that requirement is itself the objection,
the argument is with D6, not D11.

**Options if it does not reconcile:**

| | |
|---|---|
| opt-in for one release | what #163 originally proposed and D11 closed. Lowest friction, defers the guarantee |
| error only on a *definition* change | metadata-only mutations pass. Uses the distinction `upsert_derived_cohort()` already draws (`:408`), so it is cheap. Narrower guarantee, much lower friction |
| keep default-on | relies on the lane split answering her. Needs her agreement, not just the rationale |

My read: offer the **definition-change-only** variant. It preserves what D10 actually needs
— that the hash snapshot describes what the release claims — while letting an analyst
retag or recategorize mid-run. Needs Martin and Katy to agree, not a technical fix.

### `databaseId` holds a list — answered (#144, 2026-10-09)

> Only change is to clarify, I think databaseId should be able to hold a list of databases.

This **closes** the load-bearing #144 question. `database_id` is a JSON array in a TEXT
column (the `depends_on` pattern), `NULL` meaning all databases, with a scalar accepted and
wrapped. It also kills the duplicate-label workaround (FILD-US-1, FILD-US-2) that a scalar
would have forced.

### #46 — retired into #163 (#46, 2026-10-09)

> I still think we should consider it down the road. For studies with lots of cohorts the
> files become hard to read & navigate.

**#46 is closed and rerouted into #163** (2026-11-24), as #64 was. So #163 now owns two
questions, not one:

| | |
|---|---|
| **verify mode** | should a release run treat a manifest mutation as an error? Katy objects (above) |
| **script organization** | is the builder set a fixed, hardcoded six, or analyst-organized files? #46's navigability concern |

These belong together — they are the same conversation about what the builder workflow *is*
— but note they are different *kinds* of question. Verify mode is a default; script
organization changes the shape of the code, since #163's validation, its mandatory source
order and its per-block loop are all built on the fixed-six assumption.

**Consequence for sequencing:** #163 is now the single strategic blocker for the builder
workflow, and it has grown rather than shrunk. Nothing else in this plan should wait on it
— see Part I.

### #64 — her remaining-work list is done (#64, 2026-08-28)

> This should be the one remaining cohort builder to fix: #61, and this concept set builder:
> #81

Both are **closed**, and verified in current code: `buildStratifiedCohorts()` takes
`stopIfExists` (`CohortManifest.R:3158`) and so does `combineConceptSets()`
(`ConceptSetManifest.R:1963`).

So #64's *stated* remaining scope was complete, and **#64 has since been closed** as
retired into #163 (2026-11-24). Its reproducibility guarantee now lives entirely in #163's
verify mode — which means the guarantee is held up by the contested decision above. Noted
so that "reproducibility is handled" is not mistaken for "reproducibility is shipped".

---

---

# PART III — COMPLETED

Kept for the reasoning, not the status. Every issue below is closed.

## 3.2 The delete path — #177 (**done**, branch `ml_manifest_work_delete_177`)

Four defects in two functions, plus the rule the first of them broke. The issue had five
scope items; one (`ConceptSetManifest$reloadFromDb()`) had already landed in #161, and one
defect was found while fixing the others and is not in the issue.

### The ordering was the substantive fix, not the refresh

Both deletes removed the file **before** the status UPDATE, and reported success whatever
the UPDATE did. So the failure left the one state that persists past the session: **the
file gone and the row still registered.** That is an entry claiming an input that is not
there, which is what breaks on the next load — while the inverse, a file with no row, is
**inert** by M11: never hashed, generated or exported, reported by `syncManifest()` and
removed only when `cleanupOrphans()` is called. The orders are not symmetric, so the fix
is not a matter of taste: write the row first, and a failure leaves the manifest exactly
as it was.

This is why the third bullet of #177's scope — *"reconsider the file-delete-before-UPDATE
ordering"* — turned out to be the item worth doing first, rather than the refresh it was
filed under.

### The four defects

| | |
|---|---|
| **false success** | The `tryCatch` handler around the UPDATE only alerted, so execution fell through to `cli_alert_success()`. The concept-set handler's `return(invisible(NULL))` returns from the *handler closure*. Now the handler's value is **read** — `rows_updated`, with the handler returning `0L` — and the method returns early on `< 1`. A `return()` inside a handler is fine; a `return()` whose value nothing consumes is the bug |
| **stale `.manifest`** | `deleteConceptSet()` never refreshed, so `nConceptSets()` / `getManifest()` / `getConceptSetById()` kept reporting the entry while the SQLite-backed readers reported it gone. The refresh now sits between the UPDATE and the file delete — the row has left the registered set, so the object must stop reporting it before anything touches disk |
| **not-found fell through** | *Not in the issue.* `deleteConceptSet()`'s not-found branch was a bare `invisible(NULL)` with no `return()`, so an unknown id carried on with `label`/`file_path` as `NA`, ran the UPDATE against no row, and printed success. Same family as F5 and as the `statusReport()` bug §3.1 fixed — the third instance of "a `return()` that is not there" in these two classes |
| **DBMS drop ignored failure** | *Not in the issue.* `deleteCohort(dropFromDBMS = TRUE)` iterated the full requested id set, so a cohort whose row failed to flip still had its CDM rows and checksum deleted — the manifest then claims a generated cohort the CDM no longer holds. It now iterates only the ids that actually flipped |

### Two things that changed in passing, both load-bearing

- **`unlink()` → `fs::file_delete()`.** `unlink()` reports failure with a return code and
  raises nothing, so the `tryCatch` wrapped around it — and its "Could not delete file"
  warning — **could never fire**. The warning existed and was unreachable. CLAUDE.md
  already asks for `fs::` here; in this case base R was also silently wrong.
- **Both deletes now return the ids they marked**, invisibly: a vector deepest-dependent
  first for `deleteCohort()`, the single id for `deleteConceptSet()`, `integer(0)` when
  nothing was deleted. They returned `invisible(NULL)`, and the concept-set method
  *documented* a `TRUE`/`FALSE` it never returned. With `cascade = TRUE` the answer is a
  set, not a flag, so this is the useful-invisible-return rule rather than tidying.

`deleteCohort()`'s closing message also stopped naming the target unconditionally: with
`cascade = TRUE` a dependent can fail while the target succeeds, so the partial case
reports the count and the ids instead.

### The refresh-after-write rule, as recorded

The decision #177 inherited from #161. Written into CLAUDE.md next to the lockstep rule:

> **Every method that changes a manifest row leaves `private$.manifest` in agreement with
> the database** — by refreshing at the end, or by maintaining the in-memory list inline
> as it goes.

The exemptions are named rather than left to judgement: `executeCohortGeneration()`
changes DBMS state, not rows; `cleanCohortTable()` moves rows between two states already
absent from memory (`deleted` → `purged`); `syncManifest()` maintains the list inline and
resyncs from the db only when its transaction rolls back. The audit the scope item asked
for found `deleteConceptSet()` to be the **only** real omission — so the rule is a
description of the code as it now stands, not an aspiration. And it is stated in CLAUDE.md
rather than enforced by a test on purpose: the parity test diffs member names, and a
missing refresh is typically symmetric across both classes, so it is structurally outside
what that test can see.

### Tests

Five, in the two `-management.R` files, following the existing split by concern:

- a delete leaves no reader disagreeing with the database — the memory-backed readers, the
  SQLite-backed ones, and the same manifest reopened, all three compared
- a failed UPDATE reports failure and leaves the entry registered **with its file on
  disk** — the regression test for the ordering, on both classes
- an unknown id changes nothing
- `deleteCohort()` returns the cascade set, deepest dependent first

The failure is produced by making the sqlite file unwritable (`fs::file_chmod(db, "a-w")`,
restored by `withr::defer()`), so the UPDATE fails for real rather than being stubbed.
Following §6.4's lesson, the cascade test is built from circe fixtures rather than
`cm_test_seed_parent_with_union()`, which needs Capr — the existing cascade test next to it
is Capr-gated and therefore runs nowhere without Capr.

The issue's closing note — that
`test-ConceptSetManifest-management.R` works around the stale-memory defect by reopening
the manifest — no longer applied: #161's rewrite of that file had already removed the
workaround, and its delete tests read through `find_registered_id()`, which is
SQLite-backed.

---

## 3.1 Lockstep alignment — #161 (**done**, PR #180)

Closed by PR #180, merged as `9e03111`. Nine commits on
`ml_manifest_work_alignment_161`, +2228/−710 across 18 files. The shape of the diff is the
point: `R/manifest_helpers.R` +784/−15 as duplicated class logic moved into it,
`R/CohortManifest.R` +180/−459 as it stopped carrying its own copies. The net line count
of the two classes fell while the shared layer grew — which is what distinguishes this from
having written the missing concept-set methods by hand.

### What the parity test can and cannot see — read this before trusting it

`test-manifest-parity.R` diffs **member names**, normalized so `addCohortTag` and
`addConceptSetTag` read as one member (`manifest_parity_normalize()`), against
`manifest_parity_allowlist()`. Two directions both fail: a member on one class with no
counterpart and no allowlist entry, and an allowlist entry for something that no longer
deviates — so the allowlist cannot rot into a list of excuses.

**It is a structural check, not a behavioural one.** Three consequences worth stating,
because each has already caused a wrong assumption:

1. **Same-named methods with different bodies are invisible to it.** That is why the
   per-item definition-hash asymmetry — the cohort side hashing rendered SQL, the
   concept-set side canonicalized JSON — **did not become an allowlist entry**, contrary
   to what *The work remaining* expected. It is not a member-set deviation. It is recorded
   where it actually lives instead: the domain-tagging rationale in `R/manifest_hash.R`
   (`:31`, `:47`, `:89`) plus §5.1 here, which is the fourth time the asymmetry has been
   written down and the first time it sits next to the code that implements it.
2. **A symmetric defect is invisible to it.** Both classes reporting success after a
   failed UPDATE passes parity cleanly — it is present on both sides. §6.3, → #177.
3. **A missing refresh is invisible to it.** Same reason. This is the decision #177
   inherited; see *Open decisions*.

The allowlist's six groups, as merged: `cohort_derived_tier` (16 members),
`cohort_dbms_generation` (8), `cohort_source_routes` (4),
`concept_set_file_registration` (1), `concept_set_composition` (2),
`concept_set_vocabulary_tooling` (4).

### What was fixed, by kind

**Real defects, not just alignment** — the part worth remembering, because "align the two
classes" sounds cosmetic and three of these were live bugs:

| | |
|---|---|
| `ConceptSetManifest` indexes could never be rescoped | `CREATE UNIQUE INDEX IF NOT EXISTS` is a no-op against an existing index of that name **whatever predicate it carries**, so a manifest kept whatever scoping it was created with and could never be widened or corrected. Both classes now build their `label` and `file_path` indexes through one shared mechanism that rewrites an index whose definition has drifted and backfills a missing one — and touches nothing when the definitions match, so a load does not dirty the sqlite |
| no R-level `file_path` check on the concept-set side | The item §5.5 flagged to carry over. A duplicate path reached the partial index and surfaced as a raw `UNIQUE constraint failed` **after** the file had been staged, naming nothing. Now `validate_filepath_unique()` alongside `validate_label_unique()`, the pair the cohort side had |
| `CohortManifest$statusReport()` errored on an empty manifest | Its empty branch built a tibble and never returned it — the same "a `return()` that is not there" family as F5. Execution fell through to the `depends_on` parse and assigned a list into a column of a zero-row frame |
| `ConceptSetManifest$tabulateManifest(tags_format = "nested")` errored on a JSON `null` tag | Built `tag_value` with `unlist()`, which drops a `NULL`, so the value column came back shorter than the name column. The cohort side already mapped per-value; both now share one reshaper |
| `initConceptSetManifest()` / `loadConceptSetManifest()` only worked from the repo root | F2's fallback, filed against #159 and landed here: both now discover the root with `findStudyProjectRoot()` and rebuild the folder path from it, the shape the cohort pair already had |

**Alignment proper.** `ConceptSetManifest` gained `statusReport()`, `print()`,
`reloadFromDb()` and the entry-tibble resolvers; `tabulateManifest()` gained a `status`
column; `viewManifest()` became one signature and one renderer (`DT::datatable()`) on both
sides, where the concept-set version had been opening `utils::View()`;
`combineConceptSets()` gained the `conceptSetEntries` route with the same deprecation
warning shape the cohort builders use. The "label is already in use" abort had **seven**
copies — the drift table said four — and is now written once, with an `excludeId` so a
rename and an add ask the same question through the same query.

**Convention.** `cascadeStaleDownstream()` / `findTransitiveDependents()` renamed to
snake_case and their forwarding private wrappers deleted; `CohortManifest$print()` moved
from `cat()` to `cli`'s `cat_*()`.

### The rule that came out of it, and is now in CLAUDE.md

Shared mechanics live in `R/manifest_helpers.R` as free functions over
`(dbPath | conn, table, ...)`, not as duplicated methods — `manifest_tabulate()`,
`manifest_status_report()`, `manifest_print_summary()`, `find_registered_id_by()`,
`manifest_ensure_index()`, `manifest_resolve_entry_id()`. Two sub-rules keep that from
re-introducing the drift it was meant to remove:

- **Derive per-table differences inside the helper; do not pass them in.**
  `manifest_registered_statuses(table)` is the single source for which statuses count as
  registered (`c("active", "stale")` for cohorts, `"active"` alone for concept sets, which
  have no stale tier) and `manifest_table_labels(table)` for the user-facing wording. A
  `statuses` argument puts that rule in two places, which is how it diverges.
- **Do not wrap a helper in a private method that only forwards to it.** A wrapper earns
  its place only when it binds arguments across many call sites (`find_registered_id`, 11)
  or branches (`find_atlas_registration_row`).

Also recorded there, from the renames: proving a rename in these classes is complete takes
`codetools::findGlobals()` over the namespace plus checking every `private$<name>` against
`R6ClassGenerator$private_methods`. Several renames have shipped with a call site left
behind, and `devtools::document()` creates new `man/*.Rd` but never deletes the orphans.

### Test coverage added

`test-manifest-parity.R` (221 lines, new) and ~400 lines in
`test-ConceptSetManifest-management.R` for the newly-shared surface. Plus four tests in
`test-manifest-legacy.R` (+135) pinning the index-rewrite path, including the two cases
that make it safe to run on every load: *rescoping is skipped when the indexes already
match* (so a load does not rewrite the sqlite) and *a pre-existing duplicate keeps the
narrower index rather than losing it* (so widening degrades to a warning instead of
dropping the constraint). Following §6.4's lesson, the new concept-set tests use
`csm_test_atlas_fixture_jsons_no_capr()` rather than the Capr fixture, so they run on a
machine without Capr.

---

## 0.0.9 — the closed milestone

| # | What | Landed |
|---|---|---|
| **#158** | `add*()` stages the caller's file into `inputs/` and registers the copy | `4260771` |
| **#69** | builder free functions created a table-less sqlite; `safe_connect()` guard | `659c458`, `cdd45db` |
| **#173** | split `resetCohortManifest()`, extract `clearDerivedCohorts()` | `caa78b8`, `548f68f` · §6.2 |
| **#139** | normalize JSON object key order on ATLAS import | `8d49426`, `918df68` · §5.1 |
| **#121** | ATLAS rename on re-import; `label` is the identity, `atlasId` a locator | `b601bb5`, `5dcbf0d` · §6.4 |
| **#166** | `syncManifest()` warns instead of deleting; `cleanupOrphans()`; all ten cohort types reconciled | `51962da`, `c696f33` · §6.5 |
| **#167** | private-layer hardening — parameter binding, early returns, transactional id allocation | **PR #175** (@chenyangsu), merged `e747817` + `8b71360` · §6.3 |

**On #167 and PR #175.** An outside contributor's PR closed it, and it was a **superset** of
the local attempt: the same F4/F5/F6 fixes plus **twelve sites the review had missed** —
ten interpolated tag queries and two `remove*Tag()` fall-throughs that reported success for
a removal that never happened. The local attempt was parked unpushed on `ml-167-local` and
retired. The merge conflict was purely both-sides-appended tests, with one trap: deleting
the conflict markers leaves a file that does not parse, because git matches the shared
trailing `})` as common context. Full account in §6.3.


---

## Transactional `syncManifest()` — the `conn`-threading work (**done**, unfiled)

Never filed as an issue: it was found and closed inside the §6.5 refactor, and the draft
that described it has been deleted. Recorded here because the constraint is not obvious
from the diff.

**The problem.** `syncManifest()`'s row loop writes three kinds of row — soft-delete a
missing cohort, soft-delete its cascaded dependents, update a drifted hash — with nothing
wrapping them, so a failure partway left the manifest half-synced.

**Why the obvious fix did not work.** `findTransitiveDependents()`
(`manifest_helpers.R`) and `cascadeStaleDownstream()` each opened their **own** connection
by path, and the loop calls both. Under a write transaction on the caller's connection the
nested write fails — reproduced, not inferred:

```
nested write FAILED: database is locked
```

So the transaction could not simply be wrapped; the helpers had to become composable
first. Both now take `conn = NULL`: supplied means reuse and do not close, `NULL` means
open-and-close as before — which keeps the standalone route in `cohort_builders.R`
working. `cascadeStaleDownstream()` passes its connection down to
`findTransitiveDependents()` on *both* paths, so even the self-opening route now uses one
connection instead of two.

**The constraint is broader than those two helpers.** `assert_manifest_db()`
(`manifest_helpers.R:182`) also opens its own connection, to check the table exists. It is
only reached on the `conn == NULL` path today, but anything added inside the transaction
that calls it would deadlock the same way. Recorded in a comment above the transaction in
both classes.

**Rollback covers memory too.** `dbWithTransaction()` restores the *database*, but the loop
has already removed entries from `private$.manifest`. Both classes now resync from disk
via `on.exit` when the transaction did not complete, so a failed sync leaves the object
agreeing with the rows rather than ahead of them.

**What atomicity does and does not cover.** The hash branch sits inside a per-row
`tryCatch` that reports and continues, so a row-level failure there is logged and the
transaction still commits. Atomicity therefore covers the soft-delete/cascade path but not
the hash path. That is per-row resilience traded against all-or-nothing, left as it was —
**an open policy question, not an oversight.** It also means a future deadlock inside that
branch would surface as a cli message with the sync still reporting success, which is why
two of the tests assert on the absence of `"database is locked"` and `"Error checking"`
rather than on behaviour alone.

---

## 6.2 `resetCohortManifest()` — the scope split (#173, **done**)

**Context.** #69's real reproduction runs through this function. A manifest object holds a
*path*, not a handle, so when `resetCohortManifest(scope = "manifest")` calls
`file.remove(dbPath)` (`manifest_helpers.R:759`) the caller's live object is left pointing
at nothing. Before `private$safe_connect()` (added for #69), the next method call recreated
the file as a **table-less** database and failed with `no such table: cohort_manifest` —
after which the bogus file passed `loadCohortManifest()`'s own existence check, so the
failure moved deeper rather than being reported. Reproduced and now closed.

### The asymmetry that exposed it

| Scope | sqlite file | live object | OMOP tables |
|---|---|---|---|
| `"derived"` | **survives** (derived rows deleted, `derived/` cleared) | **handled** — calls `manifest$reloadFromDb()` | untouched |
| `"manifest"` | **deleted** (`json/`, `sql/` archived) | nothing | untouched |
| `"full"` | **deleted** (+ `json/`, `sql/`, `cohortsLoad.csv`) | nothing | **dropped** |

The one scope that keeps the file refreshes the object; the two that delete it do nothing.
That is a good sign the author was thinking about staleness, but only in the branch where
staleness was the whole problem.

Note `manifest` is a **parameter** of `resetCohortManifest()` — required for `"derived"`,
optional for the other two. So it is optional in exactly the two scopes that would need it.

### Decision: `safe_connect()` is the fix, not object invalidation

Three options were weighed:

| | |
|---|---|
| **(a) guard on connect** — **chosen** | The object fails loudly on next use. Does not depend on reset knowing anything, so it also covers deletion reset cannot see: a `git checkout`, a manual `fs::file_delete`, a synced folder, another R session. Implemented as `private$safe_connect()` across 51 sites in the two classes |
| (b) reset marks the object invalid | R6 is reference semantics, so reset *could* set an `.invalidated` flag and get a better message. But `manifest` is optional for both deleting scopes, so it fires only when the caller happened to pass it. A nicety on top of (a), never a replacement |
| (c) truncate instead of delete | Arguably the truest reading of "reset", and no dangling state could exist. Rejected: it contradicts documented behaviour ("Deletes the SQLite database"), the `archive = TRUE` flow is built around deletion, `"full"` deliberately drops the OMOP tables too, and it still would not cover deletion by other means |

### Proposed split — extract the authoring verb, keep `reset` for teardown

The three scopes are not three intensities of one operation; they are three different
operations that happen to share a confirmation prompt.

| Today | Proposed | What it is |
|---|---|---|
| `scope = "derived"` | **`clearDerivedCohorts()`** | Not a reset at all. The manifest survives, base cohorts survive, only the derived tier is dropped so it can be rebuilt with new parameters. An **authoring-loop** operation, run repeatedly and routinely |
| `scope = "manifest"` | **`resetCohortManifest(scope = "manifest")`** | Unchanged. `reset` keeps its name and owns teardown; it loses only the `"derived"` value from `scope` |
| `scope = "full"` | **`resetCohortManifest(scope = "full")`** | Unchanged. Kept as a scope value rather than flags: it differs on two independent axes (`cohortsLoad.csv`, and dropping the OMOP tables), which `dropCohortTables=` + `deleteLoadFile=` would not make clearer |

Why this is worth doing rather than leaving one function with a `scope`:

- **The requirements differ, and the signature cannot express that.** `"derived"` requires a
  live `manifest`; the teardowns only need a path. `"full"` requires `executionSettings`;
  the others ignore it. One signature carrying `manifest`, `cohortsFolderPath`, `scope`,
  `executionSettings`, `archive` and `confirm` makes every argument conditionally required,
  which is why the documentation has to spell out the matrix.
- **The blast radius differs by orders of magnitude**, but the only thing standing between
  them is one string literal. `scope = "full"` instead of `scope = "derived"` is a typo that
  drops your OMOP cohort tables.
- **It separates the authoring loop from the destructive path.** Dropping and rebuilding
  derived cohorts is normal iteration. Deleting the manifest is not. They should not share
  a name, and exec **D11** already places teardown in the authoring lane only.
- **`archive` only applies to one scope**, which a dedicated verb can make a first-class
  argument rather than a footnote.

**Open question for the split.** Should the derived verb *also* remove the generated SQL in
`inputs/cohorts/derived/`, or only the manifest rows? Today `"derived"` does both. Since
#158 the filenames are label-derived and an upsert restages over the registered file, so
leaving the files is now harmless — the rebuild overwrites them. Dropping only the rows
would make the operation non-destructive on disk, which is a better fit for something run
routinely.

### Resolved while filing: the `archive` documentation was wrong, not the default

`archive = FALSE` in the signature (`manifest_helpers.R:632`) while the roxygen claimed
*"if **TRUE (default)**, archives source files… and **can be restored**"* (`:618`, `:598`,
and the concept-set copy at `:1365`). With the real default the `else` branch `unlink()`s
`derived/`, `json/` and `sql/` outright.

**Decided: the default stays `FALSE`** — deleting is the intended behaviour and archiving
is the opt-in. The documentation was corrected instead, in `caa78b8`: both `@param` blocks
and both `@section Scope options` blocks now describe deletion, with `archive = TRUE` as
the opt-in that copies to `_archive/<timestamp>/` first. The interactive prompt was always
accurate; the help page was not, which mattered for scripted callers passing
`confirm = FALSE`, where no prompt is shown.

So **#173 Part 1 is closed** and #173 now covers Part 2 only — the split.

### Outcome (`548f68f`)

Landed with three deliberate departures from the plan above: the extracted verb is a
**method** (`CohortManifest$clearDerivedCohorts()`) rather than an exported free function,
so it uses the class's guarded `safe_connect()`; there is **no deprecation window** —
`scope = "derived"` was removed outright; and the **`manifest` argument was dropped** from
both reset functions, which this section had not proposed. `scope` now defaults to
`"manifest"`, so a bare `resetCohortManifest()` is a teardown — accepted, with the
confirmation prompt as the guard and `confirm = FALSE` as the exposure.

Removing `"derived"` from `match.arg()` also exposed three unreachable branches and three
stale doc references, now gone.

**Sequencing (as planned).** The split is a breaking API change on an exported function, so it belongs with
the other v1 breaks rather than in 0.0.9 — the `safe_connect()` guard already removes the
data-loss consequence, which is what made it urgent. It also touches no manifest-class
internals, so it is independent of #157/#159/#161 and can land whenever. Worth confirming
against exec **D3**'s repository structure first, since teardown semantics and what the
scaffold creates are two halves of the same question (D11 already moved manifest creation
into `initUlyssesRepo()`).

---

## 6.3 Private-layer hardening — F4/F5/F6 (#167, **done** via PR #175)

**Status: not ours to land.** #167 is closed by **PR #175** from @chenyangsu, an outside
contributor. A local attempt was written first, then set aside once the PR was compared
against it: the PR does the same three fixes and **twelve sites more**, including one
user-visible bug neither #167 nor this review had found. A rebase onto `ml_manifest_work`
has been requested; the recipe for taking it is at the end of this section.

The local attempt is preserved on the branch `ml-167-local`, **never pushed**, so
`origin/ml_manifest_work` still ends at `5f40457` — which is what the contributor rebases
onto. Their rebase therefore sees none of it and lands clean.

### What both sides did identically

| | The fix |
|---|---|
| **F4** | `validate_parent_cohorts_exist()` generates a `?` placeholder list and binds `as.list(as.integer(cohortIds))`, matching the pattern already at `CohortManifest.R:5895` and three sites in `manifest_helpers.R` |
| **F4+** | Both independently added a `length(cohortIds) == 0` guard that neither #167 nor this review asked for — an empty placeholder list makes the `IN` clause a SQL syntax error rather than a vacuous truth |
| **F5** | `return(invisible(NULL))` in both `load_manifest_from_db()` empty cases |
| **F6** | Id allocation and the insert run inside `DBI::dbWithTransaction()` in both `insert_cohort()` and `insert_concept_set()`, with the hashing and JSON serialization hoisted *above* the transaction — they touch disk and must not hold the write lock |

Two places the implementations differ, and the PR is better in the one that matters:

- **F6's value plumbing.** The PR writes `next_id <- DBI::dbWithTransaction(conn, { …; id_val })`,
  taking the transaction's return value. The local attempt pre-declared `next_id` and
  assigned *inside* the block, which works only because `dbWithTransaction()` evaluates its
  body in the caller's frame — true, but non-obvious enough that it had to be verified
  empirically before being relied on. **Prefer the PR's idiom; it depends on nothing
  surprising.**
- **Test style.** The local tests are behavioural; the PR's assert on implementation shape
  (`with_mocked_bindings` over `DBI::dbGetQuery`, then matching the SQL string against
  `"WHERE id IN \\(\\?(, \\?)*\\)"`). One PR test is weaker than that: it deparses
  `load_manifest_from_db()`'s body and greps the source text for
  `return(invisible(NULL))`, which now passes on the tail return regardless of whether the
  empty-case guard works. **Worth asking for a behavioural assertion there** — it is the
  one substantive review note on the PR.

### The twelve sites the review missed — and why

> **This is a correction.** §3's F4 row previously claimed
> `validate_parent_cohorts_exist()` was *"the only interpolated query in the manifest
> private layer."* **That was wrong.** The claim rested on a grep that could not have found
> the others: it searched the four lines *preceding* each `dbGetQuery(`/`dbExecute(` call
> for a `paste`, and in every missed case the `paste0()` sits on the line *after*, as the
> SQL argument. Any future audit of this kind has to match the multi-line call form, where
> the statement is the second argument on a following line.

**Eleven interpolated queries, not one.** Ten more, five per class, all the same shape:

```r
paste0("SELECT tags FROM cohort_manifest WHERE id = ", cohortId, " AND status IN ('active', 'stale')")
```

`CohortManifest.R:3942`, `:3986`, `:4032`, `:4065`, `:4092` and
`ConceptSetManifest.R:2145`, `:2189`, `:2235`, `:2268`, `:2295`.

**Four no-op early returns, not two** — and the two extra ones are *not* cosmetic, which is
what makes this the PR's best catch. At `CohortManifest.R:3955` (and
`ConceptSetManifest.R:2158`), `removeCohortTag()` warns that the tag is absent, falls
through, writes the unchanged tags back via `updateCohortTags()` — bumping `updated_at` for
nothing — and then prints `"Removed tag 'X' from cohort N"`. **It reports success for a
removal that never happened.** F5 was filed as a tidiness issue; in these two functions the
same defect is a lying success message plus a spurious write.

The lesson is the same one §5.1 already recorded for H7, in the opposite direction: that
finding was withdrawn because the review over-claimed a defect; this one was undercounted
because the review over-trusted its own grep. **Neither F4's "only instance" nor F5's "two
cases" was an audit — both were a single pattern match reported as a census.**

### Two things to know about what this does and does not fix

**F6 under SQLite's default locking is a narrower guarantee than it looks.**
`dbWithTransaction()` issues a deferred `BEGIN`, which starts as a read transaction and
only upgrades to a write on the `INSERT`. Two processes can therefore still both read
`MAX(id) = 5`; the second one then fails on `SQLITE_BUSY` or on the primary key rather than
writing a duplicate. That is a clean failure instead of a silent id collision — which is
the actual data-loss concern — but it is **not** serialization. True serialization needs
`BEGIN IMMEDIATE`, so the second writer blocks at `BEGIN` and reads `MAX(id) = 6`. That was
left out deliberately: RSQLite's `dbBegin()` has no `immediate` argument, so it means
either a raw `BEGIN IMMEDIATE` outside DBI's transaction tracking or a nested-savepoint
workaround. If concurrent registration ever becomes a real workflow rather than a
theoretical one, that is the follow-up — and the right place for it is #157's schema work,
where the manifest's connection handling is already being touched.

**No concurrency test was written**, per the issue's own guidance. What is asserted instead
is the invariant the transaction protects: sequential registrations get distinct ids, and a
soft-deleted id is never reissued (`MAX(id)` still sees the `status = 'deleted'` row). Plus
a rollback test driving a primary-key collision directly against the manifest database.

### Found while testing: the unrefreshed concept-set delete (→ #161)

`ConceptSetManifest$deleteConceptSet()` soft-deletes the row in SQLite and deletes the file
from disk, but never calls `load_manifest_from_db()`. The gap is marked in the source: a
bare `# Remove from in-memory manifest TODO` at `ConceptSetManifest.R:1951`.
`CohortManifest$deleteCohort()` refreshes at `CohortManifest.R:6054`.

§3's drift table already noted that `reloadFromDb()` is cohort-only. This is the write-side
half of the same gap, and the reason the pair matters more than either alone: the delete
leaves `.manifest` stale **and** there is no public method to clear it. The object cannot
be made correct again — only discarded.

**Measured blast radius.** The same object answers the same question two ways, because the
readers split by backing store:

| Reader | Backed by | After `deleteConceptSet(2)` on a 2-entry manifest |
|---|---|---|
| `nConceptSets()`, `getManifest()`, `getConceptSetById()`, `getConceptSetsByTag()`, `getConceptSetsByLabel()` | `private$.manifest` | **2 — wrong** |
| `tabulateManifest()`, `viewManifest()`, every `query*()` | SQLite | 1 — correct |
| `getManifestHash()` | **hybrid** | correct, and identical to a freshly reopened object's |

Two things that follow, both worth knowing before anyone sizes this:

- **Task-rerun detection is not affected.** `getManifestHash()` takes its row set from
  SQLite and only reaches into `.manifest` for definition hashes keyed by those rows, so a
  stale entry with no surviving row is simply never read. Verified: the post-delete hash
  equals the hash from a reopened manifest. This is *not* a hash-correctness bug, and it
  does not belong anywhere near #157's migration.
- **The sharp edge is a dangling `ConceptSetDef`.** `getConceptSetById(2)` still returns a
  live object whose `filePath` no longer exists on disk — verified. Anything that gets a
  def from the manifest and then reads its file gets a file-not-found on an entry the
  manifest just said was there.

**Severity is interactive-only.** Nothing in `R/` or `inst/templates/` consumes the
memory-backed readers; the only reference is `picard_repository_structure.Rmd:488`, which
documents them as analyst-facing. So this bites someone deleting a concept set and then
querying in the same R session — not a pipeline run.

The F5 concept-set test in `test-ConceptSetManifest-management.R` works around it by
reopening the manifest on the same sqlite file, with a comment pointing here.

### What has to be settled before fixing it

*Re-sized against `9e03111` after #161 merged. Two of the three parts below changed.*
**All of it is now done — see §3.2 for what shipped;** this section is kept for the
sizing, which is what made the ordering fix rather than the refresh the first move.

1. **Add `private$load_manifest_from_db()` to `deleteConceptSet()`.** Mechanical, no
   decision, and safe on its own — it is the one part that could land immediately.
   **Still open** (`ConceptSetManifest.R:2199`, where the bare `TODO` still sits).
2. ~~**Add a public `reloadFromDb()` to `ConceptSetManifest`.**~~ **Done in #161** —
   `ConceptSetManifest.R:892`, copied from the cohort signature and returning
   `invisible(self)` so it chains, with coverage in
   `test-ConceptSetManifest-management.R:1330`. This was the part gated on the allowlist
   existing, and it landed with the allowlist rather than after it. #177 starts with one
   fewer scope item than it was filed with.
3. **Decide whether "refresh after every write" is an invariant or a habit.** Still the
   real question, but **it did not get answered in #161 and is now #177's to settle** —
   the parity test diffs member names, so a symmetric omission is structurally outside
   what it can see. The re-measurement narrows it a long way, though: `syncManifest()` is
   **not** an omission (it maintains `.manifest` inline and resyncs only on rollback),
   `cleanCohortTable()` moves rows between two states already absent from `.manifest`,
   and `executeCohortGeneration()` writes DBMS state rather than rows — leaving
   `deleteConceptSet()` as the single real gap. So the pass is small and the rule is
   writable: **a method that changes a manifest row leaves `.manifest` in agreement with
   the db, inline or by reload.** Record it in CLAUDE.md next to the lockstep rule #161
   put there.

The false-success-on-failed-UPDATE row in §3's table is a third, independent fix in the
same function, and it affects both classes — worth doing in the same pass. **Still present
in both** at `9e03111` (`ConceptSetManifest.R:2196`, `CohortManifest.R:6063`); the cohort
handler does not even have the misleading `return()`, it simply alerts and falls through.

**One more defect in the same function, not in the issue.** `deleteConceptSet()`'s
not-found branch (`ConceptSetManifest.R:2147`) is a bare `invisible(NULL)` with no
`return()` — so deleting an id that does not exist prints "not found", then carries on
with `label` and `file_path` as `NA`, runs the `UPDATE` against nothing, and reports
success. Same family as F5 and as the `statusReport()` bug §3.1 fixed, and it is a
CLAUDE.md explicit-return violation besides. Fold it into #177's pass.

---

### Taking PR #175 — the git recipe

**State as of this writing.** `ml_manifest_work` ends at `5f40457`, matching
`origin/ml_manifest_work`. The local #167 attempt sits on `ml-167-local` (one commit,
`fix max int plus 1 to be in transaction`), unpushed. Nothing about #167 is on the working
branch, which is deliberate: the contributor rebases onto the pushed tip, so there is
nothing of ours for their rebase to collide with.

**Why it was moved rather than kept.** With the local commit on `ml_manifest_work`, a trial
merge of the PR produced **seven conflict regions across four files** — every R/ one being
the same two lines, `private$safe_connect()` (ours, from `cdd45db`/#69, absent on `main`)
versus the PR's `DBI::dbConnect(RSQLite::SQLite(), private$.dbPath)`, plus the two
`dbWithTransaction` idioms. Keeping both would have meant resolving the same fix against
itself eleven times and risked silently reverting #69's guard in every function the PR
touches. Parking the duplicate makes the contributor's rebase a clean apply and gives them
the credit.

**It was never stashed.** A stash would have been strictly worse than the commit it
replaced: no named ref, invisible to `git branch` and `git log --all`, and one
`git stash drop` from unrecoverable. A branch pointer costs the same and loses nothing.

#### When the rebase lands

```bash
git fetch origin pull/175/head:pr175 && git log --oneline 5f40457..pr175
```

Confirm it is based on `5f40457` or later and that `safe_connect()` survived — the one
thing to actually check, since the PR was authored against `main` where it does not exist:

```bash
git grep -c "safe_connect()" pr175 -- R/CohortManifest.R R/ConceptSetManifest.R
```

Expect the same counts as `ml_manifest_work` (33 and 21). A lower number means the rebase
resolved a conflict the wrong way and reintroduced raw `DBI::dbConnect()` calls — reject
and ask again rather than fixing it locally, so their branch stays the source of truth.

Then merge, verify, and retire the parked branch:

```bash
git checkout ml_manifest_work && git merge --no-ff pr175
```

```bash
Rscript -e 'devtools::load_all(quiet = TRUE); testthat::test_dir("tests/testthat")'
```

```bash
git branch -D ml-167-local pr175 pr175-review
```

#### If the contributor does not follow through

```bash
git cherry-pick ml-167-local
```

Then close the gap the local attempt left — the ten tag queries and the two `remove*Tag`
fall-throughs listed above. Without those, cherry-picking alone closes #167's letter and
leaves its substance: F4 fixed in the one place that was never reachable, and unfixed in
the five per class that are.

#### Either way

The `removeCohortTag()`/`removeConceptSetTag()` false success is the only **user-visible**
defect in #167's whole set, it is two lines, and it sits in functions the PR's SQL-binding
hunks also touch but does not conflict with. If #175 stalls, that one is worth taking on
its own rather than waiting.

---

## 6.4 `atlasId` is a locator, not an identity (#121, **done**)

`b601bb5` + `5dcbf0d`. Katy's report: re-running `importAtlasConceptSets()` with a concept
set whose **label had changed**, already passing `stopIfExists = FALSE`, aborted with
*"ATLAS concept set 5104 is already registered as concept set 44 (Class GLP-1 receptor
agonists)."*

### Root cause: two dispatch keys, disagreeing

| Step | Keyed on |
|---|---|
| `importAtlasConceptSets()` classifies new-vs-registered, via `check_which_atlas_exist()` (`manifest_helpers.R:2040`) | **`atlasId`** — and the `left_join` keeps the *load file's* label |
| it then delegates to `addAtlasConceptSet()`, which resolves the row to update | **`label`** — misses, because the label moved |
| execution falls through to the duplicate guard | **`atlasId`** — finds the row, aborts |

The wrapper said "this is an update", the callee said "this is a new row", and the guard
then correctly refused to register one ATLAS asset twice. Every individual check was
right; the disagreement was the bug. `stopIfExists = FALSE` could not help — it only gated
the *label-collision* branch, while the `atlasId` guard was unconditional.

**Both error-message remedies were dead ends**, which is why the report had no workaround:
*"call `addAtlasConceptSet()` with that label"* means the **old** label, so a rename was
impossible; and `updateAtlasConceptSets()` only ever writes `hash` and `updated_at`
(`ConceptSetManifest.R:2691`) — it never touches a label. Both now say what actually works.

### M10 — the decision

**`label` remains the manifest's identity, uniformly. `atlasId` is an API locator, not an
identity.** It is meaningful only on the ATLAS route and does not exist on any other, so it
earns no standing outside the functions that talk to ATLAS.

This was explicitly chosen over the tempting alternative — making `atlasId` the primary
lookup in `addAtlas*()` — which would have promoted it to a de facto identity for every row
that ever passed through ATLAS and left two classes of row behaving differently forever.

The fix is therefore narrow: `label` stays the primary lookup, and the `atlasId` fallback
fires only when **both** the label lookup missed **and** `stopIfExists = FALSE` — i.e. only
inside the ATLAS route, and only once the caller has already asked for an in-place update.

```r
existing_id <- private$find_active_id_by_label(label)   # identity, unchanged

renamed_from <- NA_character_
if (is.na(existing_id) && !stopIfExists) {
  prior <- private$find_active_atlas_registration(atlasId)
  if (nrow(prior) > 0) {
    existing_id  <- as.integer(prior$id[1])
    renamed_from <- as.character(prior$label[1])
  }
}
```

That drops into the existing upsert path, so the identity guard, the temp-file write, the
unchanged-definition short-circuit and the hash comparison all still apply. The only other
change is passing `label` into the metadata refresh — `update_concept_set_def()` /
`update_cohort_def()` already exclude self from their uniqueness check, so re-passing an
unchanged label is a no-op and a changed one lands.

### It was a lockstep bug, and the issue only reported half of it

`CohortManifest$addAtlasCohort()` had the identical defect, reached identically, because
`importAtlasCohorts()` calls the **same** `check_which_atlas_exist()` helper. Renaming an
ATLAS *cohort* failed exactly the same way. Fixed in both — note this is not drift: the two
classes agreed, sharing one design and one helper, so there was no precedent to copy from
one side to the other.

The remaining seam: `check_which_atlas_exist()` still classifies by `atlasId` while
`add*()` resolves by `label`. After the fix they agree on outcomes rather than
contradicting, so there is no bug — but two keys are still live in one flow. Left alone
deliberately rather than tidied under a bug fix.

### Found while testing: Capr-gated fixtures silently delete concept-set coverage

The three concept-set tests **skipped on first run**: `csm_test_atlas_fixture_jsons()`
builds its fake ATLAS payloads with `Capr::writeConceptSet()`, and `{Capr}` is not installed
in this environment. The cohort mirror ran, the concept-set half did not — a lockstep fix
half-verified, with nothing in the output to say so beyond a `SKIP` line.

A CIRCE concept-set expression is exactly the inner `expression` object of a cohort's
`ConceptSets` entry, so `csm_test_atlas_fixture_jsons_no_capr()` now extracts one from the
existing `ckd.json` / `t2d.json` fixtures — verified that `ConceptSetDef` accepts both. The
three tests run; that file went from 19 skips to 16.

**This is worth its own issue.** 37 of the suite's 39 skips are Capr-gated, and eight more
call sites in `test-ConceptSetManifest-management.R` still use the Capr fixture. Any
concept-set behaviour tested only through it is untested wherever Capr is absent — which,
with no CI running R CMD check, means untested everywhere but a developer's own machine.
New concept-set tests should prefer the Capr-free helper.

---

## 6.5 `syncManifest()` — the three-step refactor (#166, **done**)

`syncManifest()` enforces **1 row = 1 file** between the SQLite manifest and
`inputs/cohorts/`. The invariant is right; three things about the implementation
are not. Split into three steps so each is independently reviewable and
revertable.

### What was wrong

| | |
|---|---|
| **Destructive by default on a read** | `loadCohortManifest()` hardcodes `strict_mode = TRUE` (`manifest_helpers.R:563`, and `:1269` for concept sets), so loading a manifest `unlink()`s every unregistered `.json`/`.sql`. The recursive glob reached subfolders, so `sql/src/helpers.sql` and `sql/scratch/wip.sql` went too — measured, four planted files destroyed by a bare `loadCohortManifest()`. Only `helpers.R` survived, and only because `.R` is not in the glob |
| **Blind to 7 of 10 cohort types** | the disk glob covered `json/` + `sql/`; the row query covered `circe`, `custom`, `custom_derived`. The seven builder-generated types and the whole `derived/` folder were invisible **in both directions**: a deleted derived file left the row `active`, absent from the results entirely, and a stale derived artifact was never reported |
| **Old base-R throughout** | 10 base-R file/path calls against 4 `fs`, five `rbind(results, data.frame(...))` appends in loops, and a double search in the in-memory update |

### Step 1 — `fs` conversion and code hygiene (**done**, behaviour-preserving)

Both classes. New shared `manifest_input_files()` (`manifest_helpers.R`) replaces
the `dir.exists()` + `list.files()` pairs; `fs::file_exists()`,
`fs::file_delete()`, `fs::path_ext_remove(fs::path_file())` replace their base
equivalents; the `path_norm(path_abs(...))` post-step and the `on_disk <- c()`
accumulator disappear because `fs::dir_ls()` already returns normalized absolute
paths. Plus three fixes: `fs::path_rel()` anchored to `private$.projectRoot`
(it defaulted to the working directory, so every orphan message and the `label`
in the results frame were wrong from anywhere but the repo root), one
`dplyr::bind_rows()` instead of five in-loop `rbind`s, and a single
`which(vapply(...))` instead of a walk followed by a re-index. Suite unchanged
at 939/0/39.

Two deliberate non-conversions: the `fs::dir_exists()` guard **stays**, because
`fs::dir_ls()` warns on a missing directory even with `fail = FALSE` where
`list.files()` was silent — and a study with no SQL cohorts has no `sql/` folder.
And `type = "file"` is a small behavioural *improvement*: a directory named
`foo.json` was previously an orphan candidate that `unlink()` then silently
failed to remove.

**The transaction was dropped from this step, with cause.** Wrapping step 1's row
loop in `DBI::dbWithTransaction()` deadlocks: `findTransitiveDependents()` and
`cascadeStaleDownstream()` open their **own** connections by path
(`manifest_helpers.R:1838`, `:1905`) and are called from inside that loop, so the
nested write hits `database is locked` — reproduced, not inferred. Fixing it
means threading a connection through both helpers across seven call sites; that
is its own issue, drafted but unfiled.

### Step 2 — one declaration, both lists exhaustive

The glob and the `cohort_type` filter are two hand-maintained lists 20 lines
apart that must agree. Replace them with one table pairing every `cohort_type`
to the folder and extension it is written to — `circe` → `json/*.json`,
`custom` → `sql/*.sql`, the other eight → `derived/*.sql` — and derive both
lists from it. Consistency by construction, and the natural home for #160's
registry to own.

**The two lists must widen together.** Adding `derived/` to the glob alone makes
every builder-generated file a file-with-no-row, which under `strict_mode = TRUE`
is a mass deletion of files the manifest has rows for. `showStep2Hazard()` in the
walkthrough script prints exactly that set.

Verified safe first: all six write sites in `CohortManifest.R` pair every write
into `inputs/` with a row insert or upsert; the two unpaired writes go to
`tempfile()` and to an already-registered file. `buildStratifiedCohorts()` writes
*n* files but upserts *n* rows (6 rows / 6 files / zero orphans when run), and its
SQL template comes from `system.file()`, not the repo.

Concept sets need none of this: one folder, no type column, so their lists are
already exhaustive.

#### The #160 seam — and the trap in it

Under #160 the **seven builder-generated types move to an extension package**
(`subset`, `union`, `complement`, `composite`, `oprior`, `tprior`, `censor`),
leaving `circe`, `custom` and `custom_derived` in core. #160's registry has to
contribute the moved rows back into this table.

**If it does not, sync reacquires this bug and escalates it.** The failure is
specific: all seven render into `derived/`, which core still globs because
`custom_derived` lives there too. So an absent extension drops those types from
the *row* side while the *disk* side keeps listing their folder — and every file
those cohorts own becomes a file-with-no-row. Reported under
`orphanAction = "warn"`; **deleted** under `"remove"`.

Simulated against a real manifest (core three declared, `derived/` still
globbed):

```
ℹ declared types: circe, custom, custom_derived
ℹ derived/ still globbed: TRUE
! derived/derived_union.sql - HAS A ROW -> deleted under orphanAction='remove'
```

It is the same "widen one list only" hazard that makes the glob and the filter a
matched pair, except triggered by a package **not being installed** rather than
by a code change. So #160's open question — must a manifest open when it
references a `cohort_type` whose package is absent? — is not only about opening
the manifest. Answering *"yes, degrade gracefully"* without also teaching sync to
leave undeclared types alone converts a missing dependency into data loss.

**Rule for whoever implements #160:** an undeclared `cohort_type` must make sync
treat its folder as **out of scope**, never treat its files as orphans. Recorded
in the comment above `manifest_cohort_layout()`.

Note this trap is a *consequence of the package split*, not of the registry — it only
fires when an extension that owns declared types is **not installed**, which is a state
that cannot exist until there is a second package. That is the other reason #160 sits
behind the split decision rather than ahead of it: the hazard's shape depends on how the
split apportions the types, and the seven listed above are the current proposal, not a
settled list.

### Step 3 — warn by default, deletion becomes a verb

1. **Extract `cleanupOrphans()`** onto both classes, mirroring the existing
   `cleanupMissing()` (`CohortManifest.R:6591`, `ConceptSetManifest.R:2768`) —
   one repairs rows with no file, the other files with no row. The code already
   exists as `syncManifest()`'s strict branch, so this is net *less* code: one
   path instead of two, and `syncManifest()` becomes a pure reporter.
2. **`orphanAction = c("warn", "remove")`** replacing `strict_mode`, threaded
   through both loaders instead of hardcoded. `"remove"` stays for automation but
   is not the advertised route — pointing the warning at a flag on a *read* would
   re-create the conflation this is undoing.
3. **Rewrite the hint.** It currently ends *"Set `strict_mode = TRUE` to
   auto-remove these files"*, which as a default-path message is advice to
   destroy your own work. An orphan has **three** remedies and only the analyst
   knows which: register it, move it into a subfolder, or delete it. Name all
   three.
4. **Glob non-recursive** (M12).
5. **Filter to live statuses** — `('active', 'stale')` for cohorts, `('active')`
   for concept sets. See below.
6. **Docs.** Four places currently assert the opposite and all need changing:
   `vignettes/loading_inputs.Rmd:180` ("treated as an orphan and deleted"), its
   generated twin `inst/agent/04-loading-inputs.md:175`, and both ATLAS import
   templates (`inst/templates/loadScript_cohorts_importAtlas.R:120`,
   `loadScript_conceptSets_importAtlas.R:119`). `NEWS.md:221` records the old
   behaviour as a feature. Vignette-first, then regenerate.

### The deleted-row case, resolved

Not a cohort/concept-set divergence — that reading was wrong. The cohort query
has no `status` filter and the concept-set one says
`status IN ('active', 'deleted')`, but `purged` is written only by
`cleanCohortTable()`, which is cohort-only, so both queries include **every row
in their table**. One question, both classes.

Measured: a row soft-deleted with its file left on disk gets **rehashed and
`UPDATE`d** on every sync and reported as `hash_updated` beside live cohorts —
and its path counts as registered, so the file is **never** reported as an
orphan. That hides precisely the case that most needs reporting: `deleteCohort()`
removes the file *before* soft-deleting the row and only warns if the removal
fails (`CohortManifest.R:5985`), so a failed delete leaves exactly this state,
and the mechanism that would tell you is blinded by the very row that was
supposed to be gone. The same ordering hazard as #177, seen from the other side.

Hence step 3.5. Under M11 the consequence is only that the leftover is
*reported*, which is why this stopped being a difficult decision.

### Note on ordering

Step 3 landing before (or with) step 2 is the safer sequence: widening the glob
while `strict_mode = TRUE` is still the default means stale `derived/` artifacts
in existing repos are deleted on the next load. They are genuinely garbage and
deleting them is the intended semantics, but it is a surprise arriving as a side
effect of an upgrade.

---

---

## 5.1 The three findings that did not survive measurement — H7, H5, H6

Three of the eight H findings were established by comparing code shapes rather than by
following a call path to a measurement. All three were wrong or overstated: **H7 and H5
were withdrawn, H6 demoted.** Recorded here rather than deleted, because each was acted on
or planned for before being checked, and because two of them are the *same* mistake about
the *same* asymmetry.

### H7 — withdrawn

**H7 as filed was wrong**, and the error was repeated through §5 and the issue map of this
document and in #165. Recording it here rather than quietly deleting it, because the wrong
version was acted on for a week.

**The claim:** *"`getCohortDefinition()` applies `formatCohortExpression()`;
`getConceptSetDefinition()` has no equivalent — there is no `formatConceptSetExpression()`
in the package. Cohorts are canonicalized on the way in from ATLAS; concept sets are
not."*

**The reality:** `pluckConceptSetExpression()` calls
`canonicalize_concept_set_expression()` at `WebApi.R:333`. There is no function *named*
`formatConceptSetExpression` — which is what the audit pattern-matched on — but the
canonicalization is applied inline. It landed in `8d49426` (2026-08-30), five weeks after
#139 was filed, and it is what fixed Katy's reported churn.

### The asymmetry is correct, not drift

Worth stating so nobody "aligns" it later. The two WebAPI endpoints have different shapes:

| | Endpoint(s) | Returns |
|---|---|---|
| cohort | `/cohortdefinition/{id}` | one object whose `expression` is a JSON **string**, re-parsed with `RJSONIO::fromJSON` |
| concept set | `/conceptset/{id}` **and** `/conceptset/{id}/expression` | metadata and expression from **two separate calls** |

`formatCohortExpression()` exists to rebuild a circe cohort's **top-level envelope** —
eleven named slots in a fixed sequence. A concept set expression has no envelope; it is
`{items: [...]}`. There is nothing for a `formatConceptSetExpression()` to reorder, so its
absence is the right design.

### What was actually still broken, and is now fixed

Neither path normalized the key order *inside* each node. `formatCohortExpression()` pinned
the top level and nothing below it; `canonicalize_concept_set_expression()` ordered the
`items` array and nothing within each item. Measured before the fix:

```
concept-set path stable under concept key reorder?  FALSE
cohort path stable under concept key reorder?       FALSE
cohort path stable under TOP-LEVEL reorder?         TRUE   <- formatCohortExpression's job
```

WebAPI appears to serialize a concept from a hash-ordered map — the key order in the wild is
alphabetical except for the two `VALID_*_DATE` fields, which is the signature of a map
rather than a declared field order — and is therefore free to vary between calls.

Closed with `canonicalize_json_keys()`, a recursive object-key sort applied to both paths.
Two details that matter: it is applied **per-slot** in `formatCohortExpression()` (via
`lapply`) so the deliberate circe slot order survives, and it leaves **unnamed lists**
alone, since a JSON array's order is meaning and `items` is one.

**This did not rewrite existing manifest file hashes** on its own: canonicalization is
applied when an ATLAS definition is fetched and written, so it affects task-cache inputs
rather than the persisted per-file hash column.

### H5 — withdrawn, and it is H7's mistake a second time

**The claim:** *"the concept-set side canonicalizes before hashing its definition, the
cohort side does not. So `ConceptSetManifest$getManifestHash()` is immune to a JSON
reformat and `CohortManifest$getManifestHash()` is not, because `getSqlHash()` is raw.
Same layer, opposite philosophies."*

**The consequence is not true.** Measured against the `ckd.json` fixture:

```
file hash stable under whitespace reformat?  FALSE   <- correct, it is byte-exact
SQL  hash stable under whitespace reformat?  TRUE    <- H5 predicts FALSE
SQL  hash stable under key reorder?          TRUE    <- H5 predicts FALSE
```

`load_sql_from_file()` renders through `CirceR::buildCohortQuery()` (`CohortDef.R:79`),
which parses the JSON into an object and builds SQL from the object. Whitespace and key
order are gone before any SQL exists: **rendering is canonicalization.** Calling
`getSqlHash()` "raw" is accurate about the hash call and wrong about the property, because
its input has already been normalized by the renderer.

Both classes have the same reformat-immunity, by different mechanisms:

| | per-item component of `getManifestHash()` | immune because |
|---|---|---|
| `CohortManifest` | hash of rendered SQL (`:1518`) | the renderer discards JSON cosmetics |
| `ConceptSetManifest` | hash of canonicalized expression JSON (`:783`) | canonicalized explicitly |

A concept set has no renderer — its definition *is* its JSON — so canonicalizing is the
only way to get the property. **This is exactly H7's error:** a required, domain-forced
asymmetry between the cohort and concept-set paths, read as lockstep drift because the two
code paths look different. It is the second time this same asymmetry has been filed as a
defect, which is why #161's parity test needs it on the intentional-deviation allowlist.

Genuinely broken: the documentation only. `ConceptSetManifest` described its manifest hash
as covering *"(`ConceptSetDef$getHash()`)"* while the code computed
`digest(manifest_canonical_json(cs$getJson()))`, and §5.2's H8 work made that doubly wrong
by repointing `getHash()` at the byte-exact file hash. Corrected, with the asymmetry and
its measurement recorded in the roxygen so nobody aligns it later.

### H6 — demoted: duplication, not a defect

**The claim:** the hand-appended `"\n"` mimicking `readr::write_lines()` means *"if the
write path changes, the comparison silently inverts … the #132 symptom, manufactured by
the fetch path."*

**No inversion existed.** The simulation and write-then-read agree on every input
constructed to break them:

```
no trailing newline      sim == file? TRUE      two trailing newlines   TRUE
trailing newline         TRUE                   embedded newline        TRUE
trailing CRLF            TRUE
```

Correct by construction, not luck: `write_lines(x, f)` writes `x` then `"\n"`, and the
simulation is `paste0(x, "\n")` — the same bytes for any `x`. So H6 contributed nothing to
#132; that attribution belongs entirely to #139.

What the finding was *actually* about is a divergence between two paths in the same class,
with the correct idiom already sitting next to the hand-rolled one:

| Method | Idiom as found |
|---|---|
| `addAtlasCohort()` / `addAtlasConceptSet()` | writes a temp file, hashes **the file** ✅ |
| `checkAtlasCohorts()` / `checkAtlasConceptSets()` | simulated the write ❌ |
| `updateAtlasCohorts()` / `updateAtlasConceptSets()` | simulated the write ❌ |

Done anyway, since the cost is nil and it removes a coupling to one function's behaviour
from four places. `updateAtlas*` now writes the registered file first and hashes it
(`CohortManifest.R:4805`, `ConceptSetManifest.R:2918`); `checkAtlas*`, being read-only,
hashes a throwaway copy made by the real write call (`:4667`, `:2781`). No hash value and
no user-visible behaviour changed, so no NEWS entry.

### Lesson, now with three data points

H7, H5 and H6 were all reached by pattern-matching code shapes — a function-name grep, a
"these two look different" comparison, a "this looks fragile" read — rather than by
measuring. All three were wrong or overstated, and the two substantive ones were wrong
about *the same asymmetry in the same two classes*.

The five findings that were measured (H1, H2, H3, H4, H8) were all correct. The rule that
falls out: **a lockstep claim about these two classes is not a finding until it is a
measurement**, because the cohort and concept-set paths are legitimately asymmetric — one
has a renderer and the other does not — and that asymmetry will keep looking like drift to
anyone reading shapes.

---

---

## 5.2 The hash layer and the schema baseline (#157 + #165, **done**)

The gate. Landed in `a1fd998` → `a1f3d30` plus the H2/H5/H6 follow-up.

### #157 — the schema baseline

`R/manifest_legacy.R` now holds a versioned schema registry for both manifest tables, a
`picard_meta` key/value table carrying `picard_manifest_version` and
`picard_manifest_migration_id`, column-based detection for unstamped databases, and a
migration runner that commits each step with its version bump in one transaction. Both
`migrate*.R` converters are retired (−581 lines, de-exported).

The recommendation in *Open decisions* was `PRAGMA user_version` to branch on plus a
`picard_meta` row for provenance. What landed uses the `picard_meta` row for both. Better
for provenance, and it keeps all schema metadata in one inspectable place.

### #165 — the hash layer

See §5 for how it works. The ordering insight was that **H8 is the vehicle**: it has no
effect on stored values by itself, but it is the single place through which H1 (line-ending
normalization) and H3 (explicit SHA-256) can land at all. Doing H1 or H3 against eight
inlined copies of the hash computation would have meant eight chances to get it wrong, with
the failure mode being that the column and the in-memory objects disagree — which presents
as every sync reporting every row as drift. Converting first made the rest mechanical.

Counts: 13 `rlang::hash` call sites in the manifest layer converted to the producer (8
inlined column computations, 2 `Def` classes, 4 ATLAS sites, 1 dependency hash — the
ATLAS and dependency sites had to convert even though they belong to H6, because they
write into and compare against the same column and leaving them would have mixed formats);
11 comparison sites moved to the `*_matches()` family; 3 "MD5" doc claims corrected and
`md5Hash` renamed.

### H4 and H8 were marked complete in error

Worth recording, because the misreading is instructive and both were listed as done in
this document for a week.

- **H4** was marked done on the strength of `canonicalize_json_keys()`, which *is* a
  correct recursive object-key sort — but it lives in `WebApi.R` with two call sites, both
  on the ATLAS fetch path, and is unreachable from the hash layer. It was written for the
  **H7 correction** (§5.1). H4 is about `manifest_canonical_json()`, applied to the sqlite
  JSON *columns* while computing `getManifestHash()`. Different function, different data,
  different layer. `git log -L` on `manifest_canonical_json()` returned exactly one commit
  — the one that created it — so it had never been touched. The fix was to call the sort
  that already existed, which is also why the package now has one definition of "recursive
  object-key sort" rather than two.
- **H8** was read as the hash column's **DDL** — `hash = "TEXT NOT NULL"`, now stated once
  in the schema registry instead of repeated across `CREATE TABLE` statements. Useful work,
  and the right foundation for #157, but H8 is about the eight copies of the **value
  producer**, as the finding says: *"eight independent restatements of what the `hash`
  column means."* All eight were still present.

The tell in both cases was that the "done" note described a different artifact than the
finding. The two tests Martin committed in `99b47c9` encoded H4 correctly and were sitting
**red** in the suite the whole time — which is the cheapest possible signal that a
completion claim is wrong, and worth looking for before trusting one.

---

---

## 5.3 Renderer provenance — the second half of H2 (**done**) and #179

H2's recorded converse — *"nothing records which CirceR produced a stored checksum"* —
turned out to be two problems, only one of which H2 described.

### What landed

`.getRendererVersions()` (`R/taskTracking.R`) returns a one-line fingerprint —
`"CirceR 1.3.3; SqlRender 1.19.5"` — recorded per run in a new `renderer_versions` column
in `exec/logs/task_run_history.csv`. Old history files back-fill it to `"unrecorded"`
through the existing `.ensureHistoryColumns()` pattern, because `""` would compare as a
change and attribute every first-run-after-upgrade to the renderer.

**The fingerprint is deliberately not folded into any hash.** This was the open placement
question, and the answer is "nowhere near the hash". Today a hash moves only when the
rendered SQL actually differs, so a CirceR patch release that leaves the SQL templates
alone costs nothing. Folding the version in would force a full rebuild on every upgrade,
including the ones that change nothing — strictly worse than the status quo. The
checksum-table column was ruled out separately: no migration machinery exists for
work-schema tables, and provenance is a *run*-level question, not a per-row one.

Attribution in two places, both read-only:

- `shouldRerunTask()` appends an explanation when a hash moved *and* the fingerprint
  differs. **Never a trigger of its own** — the manifest hash already decided, and it moved
  because the SQL really is different. A renderer change with every hash steady reruns
  nothing; there is a test pinning exactly that.
- `executeCohortGeneration()` emits one summary line (not one per cohort) when leaf
  cohorts regenerate with no definition file edited.

The generation-time inference needs no new storage: a checksum exists for this database, it
no longer matches, and the manifest row is `active` rather than `stale` — an edit would have
moved the `hash` column and cascaded staleness. Worth noting it is only trustworthy
*because* of §5.2's legacy matcher; before that, picard's own format change produced
exactly this signature. There is a test for that case.

### What is now #179

Checking what the fingerprint should cover exposed a gap in the opposite direction. The
checksum is over `cohort$getSql()`, which is **pre-render, pre-translate** CirceR output:

| Stage | Package | In the checksum? |
|---|---|---|
| CIRCE JSON → templated SQL | `CirceR::buildCohortQuery` | **yes** |
| → parameter substitution | `SqlRender::render` | no |
| → dialect SQL | `SqlRender::translate` | no |

So a SqlRender upgrade that changes translation leaves every checksum intact, every cohort
is skipped, and the tables keep rows built by the old translator. Three things verified
rather than assumed: `renv.lock` *does* trigger a task rerun, but the task then skips every
cohort independently, so the rerun does nothing; there is no force-regenerate argument
anywhere; and `is_stale` does not override `should_skip` — a stale cohort whose checksum
matches is skipped and the flag *cleared*. The only current way to rebuild is dropping the
checksum table by hand.

H2 is correct behaviour with a bad explanation. **#179 is incorrect behaviour with no
signal at all**, and it is a reproducibility hole: a study cannot rebuild cohorts that
match its own pinned toolchain. The fingerprint already records SqlRender, so whichever
option #179 takes, the provenance format does not need revisiting.

### The docs carried the defect #165 fixed in the code

Found while checking whether #165 was closeable. `vignettes/manifest_management.Rmd` — the
authoritative long-form doc, and the source `inst/agent/05-manifest-management.md` is
generated from — still said:

1. *"MD5 of the file contents"* and *"Every cohort file has an MD5 hash"* — **H3 verbatim**,
   and an explicit #165 scope item. Fixed in `R/` weeks before the doc.
2. *"`generateCohorts()` compares the current file hash to the stored hash"* — it does not;
   it compares rendered SQL against the per-database checksum. **H2's two-hash confusion
   stated as fact**, in the sentence most likely to mislead someone reasoning about
   regeneration.
3. *"Stale cohorts bypass the hash check and are always re-executed"*, said twice — false,
   as #179's investigation established. Also the first thing anyone would reach for as a
   force-rebuild workaround.

All three were live in `inst/agent/`, i.e. shipped into every generated study repo, where
an agent would read them as ground truth. Rewritten with a two-hash table, the per-database
consequence, the real stale behaviour, and the mass-regeneration explanation; agent docs
regenerated via `sync_agent_docs_from_vignettes()`. A fourth "MD5" in
`vignettes/loading_inputs.Rmd` fixed too.

**Lesson, and it generalizes past #165.** A scope item reading "fix the documentation" was
checked off against the roxygen alone. Nothing in the code review surfaced the vignettes,
because the audit read `R/`. For a package whose own CLAUDE.md names the vignettes as the
source of truth and auto-generates agent instructions from them, **a doc-defect finding is
not closed until the vignette is checked** — the roxygen is the less-read copy.

---

---

## 5.4 The ATLAS import index — F7 / #168 (**done**)

`importAtlasCohorts()` computed the atlasId → row lookup once at `:2315`, discarded it,
then had each `addAtlasCohort()` re-derive it by full scan and a JSON parse of every row's
tags — twice per add, at the rename check and the duplicate guard. Importing n assets cost
on the order of n² parses. Same shape on the concept-set side.

Fixed by building the lookup once (`manifest_atlas_index()` in `manifest_helpers.R`, a
private `build_atlas_index()` on each class) and threading it through
`addAtlas*(atlasIndex = )`. Measured on a 40-row import: **one scan, down from ~80.**

### The structural option was withdrawn — `atlasId` stays a tag

The issue proposed promoting `atlasId` to an indexed column, riding #144's schema event.
Declined, on three grounds:

- **The stated root cause was wrong.** The quadratic behaviour is the loop structure, not
  the storage format — the same loop over an indexed column still issues n queries. A
  prebuilt map is an O(1) hash hit; an index is O(log n) *plus a query per row*. So keeping
  it in tags is **faster** for this path. A column only wins for a single ad-hoc lookup.
- **The argument for the column was a misreading.** The issue cited `atlasId`'s presence in
  `list_tags_in_row()`'s reserved list as evidence it was "column-shaped". That list governs
  which *load-file CSV columns* are structural parameters versus free-form tags; where
  `atlasId` lands is explicit at `CohortManifest.R:2247` — `tags$atlasId <- ...`. (The
  issue's quote of that list was also stale, still naming `file_name`, retired by M6.)
- **It would contradict M10.** An indexed column beside `label` is exactly the promotion to
  an identity that M10 refuses, and #121 was the bug born of two dispatch keys disagreeing.
  The column would also be NULL for four of five `source_type` values.

This also removed #168's only dependency: it was sequenced behind #144 purely for the
column.

### The guard the index made necessary

A prebuilt lookup is a snapshot taken before the first insert, so a second load row sharing
an `atlasId` would not see the row the first one registered — it would register a
duplicate. The full scan caught that incidentally, by re-reading the table every time.

So `assert_no_duplicate_atlas_load_rows()` rejects a repeated `atlasId` **or** `label`
before any write. The label half was not in the issue: the existing collision check
compares new labels against *registered* ones and never against each other, so two new rows
sharing a label previously got as far as the uniqueness index or an M4 filename collision —
in both cases after earlier rows had been written. Breaking change, in NEWS.

### Sizing, corrected

The issue's framing ("at 500 it is thousands of redundant JSON parses") is true and not the
bottleneck. Measured: CIRCE rendering is ~0.106s per cohort, so a 40-row import spends ~4.2s
of 13.4s in `CirceR::buildCohortQuery()` alone, and the lookup was never dominant.
Extrapolated to n=500 the quadratic term is ~10s against ~53s of rendering — real, ~15%, not
a headline. **The fix removes a latent scaling cliff and a duplicate-registration hazard; it
is not a visible speedup.** Worth recording so nobody benchmarks it expecting one.

The regression guard is therefore a scan *count*, not a timing assertion: it fails if the
per-add scan returns (count 0, since the helper would not be called) and if the
`atlasIndex` passthrough is dropped (count 1 + n).

### Audited and left alone

`find_registered_id_by_label()` and both concept-set counterparts are already parameterized
indexed `SELECT`s against the partial unique index on `label` — not quadratic, nothing to
change. That closes the issue's "also check" item.

---

---

## 5.5 Path handling — #159 (**done**)

Three corrections came out of reviewing it before coding, and two of them changed what the
work was.

### The sizing was right, the reach was not

`resolve_manifest_path()` costs **929 µs per call** — the `fs::` calls dominate, not the
stat. `validate_filepath_unique()` resolved every stored path on every add, so:

```
n= 40      780 resolve calls  ~  0.7s
n=200    19900 resolve calls  ~ 18.5s
n=500   124750 resolve calls  ~115.9s
```

~116 s at n=500 against ~10 s for #168's scan, so the review's "the costlier half of F7"
call was right — about 11× costlier. **But it has one caller**, `addCirceCohort()`, so it
never fires during an ATLAS import. F7 was filed as "O(n²) ATLAS import" with two hot
spots; only #168's was actually in the ATLAS path.

### Deleting tier 3 was the substantive part, not the split

The issue said the reverse. Tier 1 (absolute) is an early return that never probes, so the
probe existed **only** to disambiguate tier 2 from tier 3. Dropping tier 3 is what makes
resolution pure string composition — which is what buys the 116 s, the disk-independent
meaning of a stored value, and a sound `file_path` index. The split is clarity on top, and
was mostly already written: `manifest_resolve_destination()` carried both functions as
local closures, which is what got hoisted.

### The issue contradicted itself, and #157 settled it

Step 2 said error out and tell the analyst to run `normalizeCohortManifestPaths()`; step 3
said retire those wrappers *"once normalization runs automatically as part of schema
migration"*. Both cannot land in one pass.

Resolved by **auto-migrate**, which #157's machinery made possible: #159 registers the
first real migration, v0 → v1, rewriting `file_path` on open. Two things that made it
cheap — the runner needed no contract change, because `DBI::dbGetInfo(conn)$dbname` lets
the migration derive the project root itself; and v1 is **assigned from** v0's column list
rather than retyped, since path normalization changes no columns.
`manifest_detect_schema_version()` already picks the oldest version matching a layout, so
an unstamped legacy database is detected as v0 and the migration still runs — behaviour
written for exactly this case.

Safe to do silently because `getManifestHash()` excludes `file_path` (M5 already
established a path change neither moves a hash nor marks a cohort stale). A row whose file
cannot be found under any convention is left alone: a broken row is already broken, and
refusing to open the manifest over one is worse than opening it.

### What the deliberate loss of tolerance broke in the tests

Worth recording, because four tests failed and **none of them was a regression** — each
encoded the old contract:

| Test | Was asserting | Now |
|---|---|---|
| `lifecycle:261` | manifest-folder-relative resolves on load | that path is a broken row in a v1 manifest; split into an absolute-path test and a test pinning the *removal* |
| `taskTracking:103` | a path-convention change does not move the manifest hash | still true, but re-expressed with the two conventions that still resolve. The old form now makes the row broken, which moves the hash via the `"<missing>"` sentinel — correct, for a different reason |
| `manifest-legacy:48` | a fresh manifest stamps `"0"` | stamps `manifest_schema_current_version()`, and the future-version guard is computed rather than hardcoded |
| 3 × `normalize*Paths()` | the exported wrappers | replaced by migration tests: a pre-v1 manifest normalizes on open, runs once, leaves broken rows alone |

The tolerance itself moved into `manifest_resolve_legacy_path()`, inside the migration —
the right home for it, since it exists to remove the need for itself.

### Net

~95 lines of R added against ~250 deleted (`normalize_manifest_paths()` 154, the two
wrappers 37, tier 3 and the probe, two `man/` pages, two NAMESPACE exports, two
`_pkgdown.yml` entries), plus the vignette's manual-normalization block. Net negative
before tests. Suite 1198 → **1213**.

`manifest_dir` fell out of `manifest_resolve_destination()`'s signature once `stored_path()`
stopped needing it, and the implicit returns in `manifest_path_relative()` and
`validate_filepath_unique()` were fixed in passing.

### One thing to carry to #161 — **carried, and done**

`ConceptSetManifest` had **no `file_path` uniqueness validator at all** — the cohort side
validated at R level, the concept-set side relied solely on the partial unique index. Fixed
in #161: `validate_filepath_unique()` now exists on both classes and both resolve a `label`
or a `file_path` to an id through one shared lookup. §3.1.

---

---

## Defects, and what was filed

Eight findings (**F1–F8**) came from the class review and eight (**H1–H8**) from the hash
layer. Disposition:

| | Status |
|---|---|
| **F1** `runPreflightChecks()` bypassed `get_current_branch()` | **fixed** in code |
| **F2** `loadConceptSetManifest()` not root-aware | → #159 (fallback: #161) — **done** in #161, §3.1 |
| **F3** `CohortManifest` has no incremental migration | → **#157**, **done** (§5.2) |
| **F4** SQL string interpolation in `validate_parent_cohorts_exist()` | → #167 → **PR #175**. The review undercounted: **eleven** interpolated queries, not one — §6.3 |
| **F5** no-op `invisible(NULL)` early returns in both classes | → #167 → **PR #175**. The review found two; there are **four**, and the two it missed are user-visible — §6.3 |
| **F6** `MAX(id)+1` outside a transaction | → #167 → **PR #175** |
| **F7** O(n²) ATLAS import | → **#168**, **done** (§5.4). The structural half was withdrawn: `atlasId` stays a tag. #159 still carries the costlier `validate_filepath_unique()` half |
| **F8** `syncManifest(strict_mode=TRUE)` deletes files on load | → **#166** |
| **H1** `getSqlHash()` documents normalized line endings but does not normalize them | **Done** (§5.2). CRLF/CR → LF in `manifest_sql_hash()`; file hashes stay byte-exact |
| **H2** `.fileHash == .sqlHash` for `.sql` cohorts | **Dissolved,** not decided (§5.1/§5.2). H1's normalization separated them in substance: a CRLF flip now moves the file hash and not the SQL hash. Documented on `CohortDef`. ⚠️ **The converse survives and is unfiled** — the SQL hash tracks the CirceR renderer with no provenance recorded. §5 |
| **H3** hashes depend on `rlang::hash()`'s algorithm; MD5 docs are wrong ×3 | **Done** (§5.2). Explicit `digest::digest(algo = "sha256", serialize = FALSE)`, prefixed `sha256:` so values are self-describing; 3 doc claims fixed |
| **H4** `manifest_canonical_json()` did not sort keys | **Done** (§5.2) — ~~was marked done in error on the strength of the H7 fix, which is a different function in a different layer~~ |
| ~~**H5** two competing concept-set definition hashes~~ | **wrong — withdrawn.** Both classes are reformat-immune; the mechanism differs because a concept set has no renderer. H7's error, repeated. Only the doc was wrong. §5.1 |
| **H6** ATLAS comparison hash is a hand-rolled write simulation ×4 | **Demoted and done.** The simulation was exact in every measured case; the real content was two idioms in one class. §5.1 |
| ~~**H7** concept sets get no canonicalization on fetch~~ | **wrong — withdrawn.** They are canonicalized, at `WebApi.R:333`. See §5.1 |
| **H8** the hash column's definition inlined 8× | **Done** (§5.2) — ~~was marked done in error, having been read as the column's DDL rather than its value producer~~ |

**What the transition actually cost.** Recorded because the planning estimate was wrong in
both directions. Cheaper than expected: the self-describing `sha256:` prefix plus a legacy
compare meant no staleness cascade, no circe/sql cohort regeneration, and a silent
re-baseline of the stored column (`hash_rebaselined`) instead of a repo-wide phantom edit —
and it covers the two surfaces a `picard_meta` stamp cannot reach. More expensive than
expected: the per-database `<cohortTable>_checksum` table was not in the original scope at
all, and it is the one surface where a wrong answer costs hours per database rather than
local compute. Paid once regardless: derived-cohort regeneration and a full task rerun,
neither of which can be compat-compared — a dependency hash would need a parallel legacy
hash tree, and `getManifestHash()` is an aggregate.

---
