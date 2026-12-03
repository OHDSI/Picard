# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repository is

`picard` is an R package (OHDSI/Boehringer Ingelheim) for building and running reproducible, pipeline-based real-world evidence (RWE) studies. It does two distinct things:

1. **Scaffolds study repositories** ("Ulysses" repos) — a standardized folder structure, config files, manifests, and starter scripts for an individual research study.
2. **Provides the runtime library** those generated study repos depend on — manifest management, execution settings, task tracking/validation, post-processing, and dissemination helpers.

This repo is the *package* — not a study repo. Study repos are what `UlyssesStudy$initUlyssesRepo()` generates elsewhere on disk (see `tests/testthat/helper-init.R` for the pattern used in tests).

Note: the files under `inst/agent/` (`AGENTS.md`, the numbered reference docs, and `skills/`) are **templates copied into generated study repos**, not documentation of this package itself — they're written as instructions for an AI agent helping an analyst inside a study repo (with `{{placeholder}}` variables, a restricted code-execution policy, OMOP CDM guidance, etc.). Don't confuse those constraints (e.g. "never execute the pipeline") with constraints on working in *this* repo. `initUlyssesRepo()`/`initAgentMode()` install them as `AGENTS.md` + `.agent/` in the study repo, alongside the Capr package's `capr-cohort-generation` skill bundle when Capr is installed.

## Common commands

This is a standard R package using `devtools`/`testthat`/`roxygen2`. There is no CI workflow for R CMD check/tests (only `.github/workflows/pkgdown.yml` for docs) — validate locally.

```r
devtools::load_all()          # load package for interactive dev
devtools::document()          # regenerate NAMESPACE/man/*.Rd from roxygen comments — run after any @export or param change
devtools::test()              # run full testthat suite
devtools::test_active_file()  # run just the currently open test file
testthat::test_file("tests/testthat/test-CohortManifest-query.R")  # run one test file directly
devtools::check()             # full R CMD check
pkgdown::build_site()         # rebuild docs/ site (vignettes + reference)
```

Roxygen uses markdown (`Roxygen: list(markdown = TRUE)` in DESCRIPTION) — always run `devtools::document()` after touching roxygen comments, never hand-edit `man/*.Rd` or `NAMESPACE`.

## Architecture

### R6 classes are the core abstraction

Almost all stateful behavior lives in R6 classes (`R/*.R`), with plain exported functions as thin, user-facing constructors/wrappers around them (e.g. `makeStudyMeta()` wraps `StudyMeta$new()`, `makeBlock()` wraps `DbConfigBlock$new()`). When adding a feature, check whether it belongs as a method on an existing class before adding a free function.

- **`UlyssesStudy`** (`R/Ulysses.R`) — orchestrates `initUlyssesRepo()`: creates the folder structure, README/NEWS/config.yml, Quarto study hub scaffold, `main.R`, agent-skill files, and initializes git. This is the entry point for "create a new study."
- **`ExecutionSettings`** (`R/ExecutionSettings.R`) — wraps a DB connection (or `ConnectionDetails`) plus schema/table names (`cdmDatabaseSchema`, `workDatabaseSchema`, `tempEmulationSchema`, `cohortTable`, `databaseName`). Must provide exactly one of `connectionDetails` or `connection`, never both. Built either directly (`createExecutionSettings()`) or from a `config.yml` block (`createExecutionSettingsFromConfig()`).
- **`DbConfigBlock`** — one database's worth of config (feeds into `config.yml` blocks and `ExecutionSettings`).
- **`CohortManifest`** / **`ConceptSetManifest`** (`R/CohortManifest.R`, `R/ConceptSetManifest.R` — the two largest files, 4500 and 2200 lines) — track cohort/concept-set definitions as rows in a SQLite database (`inputs/cohorts/cohortManifest.sqlite`, `inputs/conceptSets/conceptSetManifest.sqlite`). Each entry has an id, label, tags, file path, content hash (for change detection), type, timestamp, and soft-delete status. `CohortDef`/`ConceptSetDef` are the corresponding single-item value objects. `R/manifest_helpers.R` provides top-level wrapper functions (`initCohortManifest()`, `loadCohortManifest()`, etc.) plus query/visualization utilities over these classes. `R/manifest_legacy.R` defines manifest schemas by Picard version and validates or migrates each SQLite manifest automatically during initialization.
- **`R/cohort_builders.R`** — dependency-graph logic for derived cohorts (subset/union/complement) that depend on other cohorts in the manifest.
- **Task execution** (`R/execute.R`, `R/taskTracking.R`, `R/validation.R`) — a study's `analysis/tasks/*.R` files follow a mandatory 5-section format (A. Meta, B. Dependencies, C. Connection Settings, D. Task Settings, E. Script) enforced by `validateStudyTask()`. `shouldRerunTask()` decides whether to re-run a task based on file hash, dependency hashes, manifest hash, and version changes, recording history in `exec/logs/task_run_history.csv`. Tasks are numbered (`01_`, `02_`...) and executed in order by `execStudyPipeline()`/`testStudyPipeline()`.
- **Post-processing/dissemination** (`R/postProcess.R`, `R/disseminate.R`, `R/studyHub.R`) — `runPostProcessing()` orchestrates the merge, calling `importAndBind()` per task to combine per-database, per-version result CSVs from `exec/results/` into `dissemination/export/merge/v{version}/`, alongside reference and QC files (`databaseInfo.csv`, `cohortManifestSnapshot.csv`, `schema_review.csv`, `qc_*.csv`). Formatting is separate and optional: `sourceDisseminationScripts()` runs the numbered scripts in `dissemination/pretty/R/`. `studyHub.R` builds the Quarto-based "Study Hub" website from README/NEWS + exported result files.
- **`R/secrets.R`** — all DB/Atlas credentials live in a *user-level* `secrets.yml` (default `~/.picard/secrets.yml`), never in the study repo. Supports `!expr` YAML tags (e.g. `Sys.getenv()`, `keyring::key_get()`) resolved via `resolveSecretValue()`.
- **`R/git.R`** — git workflow helpers (`saveWork()`, `agentSaveWork()`, `createAgentBranch()`, `createPullRequest()`, `validateCodeState()`) built on `gert`, used both by humans and by agent-driven workflows to enforce branch discipline (never commit/push directly to `main`).
- **`R/renv.R`** — renv setup/snapshot/restore helpers for reproducible study environments.
- **`R/WebApi.R`** — `WebApiConnection` R6 class + helpers for importing cohorts/concept sets from an OHDSI ATLAS instance.
- **`R/make.R`** — the bulk of the file-generation helpers (`makeTaskFile()`, `makeSrcFile()`, `makeBlock()`, `makeDisseminationScript()`, etc.) used both during `initUlyssesRepo()` and afterward as analysts add new tasks/cohorts.

### Manifest storage pattern (important when touching CohortManifest/ConceptSetManifest)

Both manifests follow the same shape: an R6 class wraps a SQLite table, connections are opened/closed per-operation (`DBI::dbConnect` ... `on.exit(DBI::dbDisconnect(conn))`), rows carry a content hash used to detect drift between the manifest and the on-disk cohort/concept-set files, and soft-deletes use a `status`/`deleted_at` column rather than row removal. Tags are stored as a single serialized string (`"key: value | key2: value2"`) and parsed back out via `expandManifestTags()`/`parseTagsString()`.

**The two classes are maintained in lockstep, and `tests/testthat/test-manifest-parity.R` enforces it.** That file is the source of truth for what may differ: it diffs the two classes' member sets (after normalizing type-specific names, so `addCohortTag` and `addConceptSetTag` read as one member) against `manifest_parity_allowlist()`, an explicit list of the deviations that are correct — the cohort derived tier, DBMS generation and source routes; concept-set vocabulary tooling, composition and file registration. A new method on one class with no counterpart and no allowlist entry fails the test, as does an allowlist entry for something that no longer deviates.

So when you add or change a member on one manifest:

1. **Add the counterpart to the other class** — that is the default, and the test assumes it.
2. **Or add an allowlist entry with the reason** if the thing has no counterpart *by nature* (no dependency graph for concept sets, nothing generated into the CDM for them). Read the groups already there before adding a new one.

**Every method that changes a manifest row leaves `private$.manifest` in agreement with the database** — either by refreshing at the end (`private$load_manifest_from_db()`, which is what the `add*`/`update*`/`delete*` methods do) or by maintaining the in-memory list inline as it goes (which is what `syncManifest()` does, resyncing from the db only when its transaction rolls back). The R6 object is a cache, and the readers split by backing store: `nConceptSets()`/`getManifest()`/`get*ById()` answer from memory while `tabulateManifest()` and the `query*()` methods answer from SQLite, so a skipped refresh makes one object give two answers to the same question. The exceptions are methods that change *DBMS* state rather than manifest rows (`executeCohortGeneration()`) or that move rows between two states already absent from memory (`cleanCohortTable()`, `deleted` → `purged`). Note the parity test cannot catch a violation: it diffs member names, and a missing refresh is usually symmetric across both classes.

**Shared mechanics live in `R/manifest_helpers.R` as free functions taking `(dbPath | conn, table, ...)`, not as duplicated methods.** This is the established pattern — `manifest_tabulate()`, `manifest_status_report()`, `manifest_print_summary()`, `find_registered_id_by()`, `manifest_ensure_index()`, `report_orphan_files()`, `manifest_resolve_entry_id()`. Two rules keep it honest:

- **Derive per-table differences inside the helper, don't pass them in.** `manifest_registered_statuses(table)` is the single source for which statuses count as registered (`c("active", "stale")` for cohorts, `"active"` for concept sets — concept sets have no stale tier), and `manifest_table_labels(table)` for the user-facing wording. Adding a `statuses` argument back to a helper puts that rule in two places.
- **Don't wrap a helper in a private method that only forwards to it.** Call the free function from the class directly. A private wrapper earns its place only when it binds arguments across many call sites (`find_registered_id`, 11 sites) or branches (`find_atlas_registration_row`).

Renaming anything in these classes needs a sweep, not a find-and-replace: call sites in both classes, the tests, and any orphaned `man/*.Rd` (which `devtools::document()` creates anew but never deletes). `codetools::findGlobals()` over the namespace, plus checking every `private$<name>` against `R6ClassGenerator$private_methods`, is what proves a rename is complete — several have shipped with a call site left behind.

### Naming conventions used throughout `R/`

- Task-level/user-facing functions: camelCase (`generateCohorts`, `validateStudyTask`). Internal snake_case helpers exist too (e.g. `check_git_status`, `build_dependency_graph`) — snake_case signals "internal implementation detail," camelCase signals "public API."
- Package functions are namespaced explicitly (`dplyr::filter()`, `checkmate::assert_string()`) rather than attached via `library()`.
- R6 private fields are prefixed with a leading dot (`private$.dbPath`, `private[[".repoName"]]`).

### Code style requirements

These are requirements, not preferences. Match them when adding or editing code in `R/`.

**Function exits.** Every function exits formally, via `return(x)` for a value or
`return(invisible(x))` for a side-effect function. Never rely on R's implicit
"value of the last expression". When the returned value is an object, **build the object
first, then return it** — never nest construction inside the exit:

```r
# yes
ll <- list(path = dest, action = action)
return(ll)

# no
return(list(path = dest, action = action))   # nested construction
list(path = dest, action = action)           # implicit return
```

`ll` is the house name for a returned list (see `shouldRerunTask()`,
`sourceInputBuilderScripts()`); use a descriptive name for anything else (`prefix`,
`outputFolder`, `folders`). Early returns follow the same shape.

**Invisible returns.** Per the tidyverse design guide,
[*Side-effect functions should return invisibly*](https://design.tidyverse.org/out-invisible.html):
a function called primarily for its side effect still returns a **useful** value, just
invisibly, so it can sit mid-pipeline without interrupting the data flowing through.
Invisible does not mean unusable — it only suppresses auto-printing at the console.

- **Return something useful, not `NULL`.** `invisible(NULL)` discards what a caller may
  want. Prefer what the function actually produced: the path it wrote, the ids it
  changed, the rows it merged.
- **No obvious output? Return the first argument.** That is what makes a side-effect
  call pipe-safe — `readr::write_csv()` invisibly returns its data frame,
  `purrr::walk()` its input.
- **An R6 method called for its side effect returns `invisible(self)`** so calls chain.
  That is the first-argument rule applied to a class.
- **Modifying global state? Invisibly return the previous value**, so a caller can
  restore it — the contract `options()` and `par()` follow.
- Return **visibly** when inspecting the value is the point of the call: a query, a
  getter, a predicate, a report.

Much existing code still ends in `invisible(NULL)`. That is debt, not a pattern to copy —
give new functions a useful invisible return.

This is orthogonal to the exit rule above. `return()` controls *when the function exits*;
`invisible()` controls *whether the value auto-prints*. The two compose: a side-effect
function exits via `return(invisible(x))`. `invisible(x)` on its own does not exit — it
evaluates and is discarded unless it is the last expression — so it cannot serve an early
return.

**`if` / `else` blocks.** Always braced, never on one line, and assignments happen
*inside* the block rather than via an inline `if`/`else` expression. Standard spacing:
a space after `if`, braces on the same line as the condition, `} else {` on one line.

```r
# yes
action <- "write"
if (same_source) {
  action <- "noop"
}

# no
if (same_source) action <- "noop"                      # unbraced, single line
action <- if (same_source) "noop" else "write"         # inline if/else expression
```

Note `ifelse()` is a *vectorized* function, not a control-flow construct — do not use it
to pick between two scalars.

**Package choices.** Prefer the tidyverse-adjacent package over base R, namespaced
explicitly:

| Use | Not | Why |
|---|---|---|
| `fs::` | `file.path()`, `dir.create()`, `file.exists()`, `basename()`, `unlink()` | consistent path objects and predictable normalization |
| `readr::read_file()` / `readr::write_lines()` | `readLines()`, `writeLines()`, `cat()` | **base `writeLines()` opens a text-mode connection and emits CRLF on Windows.** Since content hashes are computed by reading files back, that makes the same input hash differently per platform. `readr` always writes `\n` |
| `cli::cli_alert_*()`, `cli::cli_abort()`, `cli::cli_bullets()` | `message()`, `warning()`, `stop()`, `print()` | all user-facing messaging goes through `cli` |
| `glue::glue()` | `paste()`, `paste0()`, `sprintf()` | readable interpolation (`cli` already glue-interpolates its own strings) |
| `dplyr::` / `tidyr::` | `subset()`, `merge()`, `apply()`, `[`-heavy wrangling | data wrangling reads as a pipeline |
| `checkmate::assert_*()` | hand-rolled `if (!is.character(x)) stop(...)` | at the top of every exported function |

`paste0()` remains acceptable for trivial string concatenation where `glue()` would add
noise (e.g. building a filename from a stem and an extension), but anything
interpolating more than one value should use `glue()`.

## Tests

Tests live in `tests/testthat/`, run via `testthat::test_check("picard")` (see `tests/testthat.R`). Helpers:
- `helper-init.R` — `make_test_repo_for_file_creation()` builds a full temp Ulysses repo (via the real `initUlyssesRepo()` flow) for tests that need a realistic repo on disk.
- `helper-Manifest.R` — `cm_test_make_manifest_paths()` / `cm_test_new_manifest()` build an isolated temp `inputs/cohorts` tree + fresh `CohortManifest` for manifest tests, avoiding cross-test state.
- `test_files/` — fixture cohort/concept-set JSON and SQL files used by manifest tests.
- `test-manifest-parity.R` — enforces the CohortManifest/ConceptSetManifest lockstep convention and holds `manifest_parity_allowlist()`, the decision record for which differences between them are intentional. See "Manifest storage pattern" above.

Test files are split by class/concern (`test-CohortManifest-builders.R`, `-lifecycle.R`, `-management.R`, `-query.R`, `-review.R`), not one file per source file — follow that split (by behavior, not by file) when adding cohort-manifest tests rather than creating a new `test-CohortManifest-<newfeature>.R` per source file.

## Documentation source of truth

The vignettes in `vignettes/*.Rmd` are the authoritative long-form docs (repository structure, launching a study, loading inputs, developing/running the pipeline, post-processing, EGP). `inst/agent/*.md` files are auto-generated from these vignettes for consumption inside generated study repos — note the `<!-- AUTO-GENERATED FILE. DO NOT EDIT DIRECTLY -->` header in files like `inst/agent/01-repository-structure.md`. If you need to update guidance that's duplicated between a vignette and an `inst/agent/` file, edit the vignette and regenerate, not the other way around.
