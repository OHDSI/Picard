# Picard Design Principals

In this memo we cover the major design principals for picard. This covers the following areas:

- Repo Structure: how is a picard repo designed
- Definition of a pipeline run: 6 functions run on `main.R`
- Details on pipeline execution; branching and commits
- Cohort and Concept Set Manifests
- Major API changes for v1


## The Picard Repository Structure

For version 1 the `picard` repository structure is defined as follows:

```
<repoName>/
├── <repoName>.Rproj
├── README.md  NEWS.md  config.yml  main.R
├── egp.md                        REQUIRED — authored by analyst, source of truth 
├── AGENTS.md  .agent/                                     ← gitignored
├── .gitignore  .gitattributes
├── renv.lock  renv/
│
├── inputs/
│   ├── cohorts/{json,sql,derived,R}/
│   │   ├── cohortManifest.sqlite        SCAFFOLDED, empty but valid (D11)
│   │   └── cohortsLoad.csv                        ✦ (optional at runtime)
│   └── conceptSets/{json,R}/
│       ├── conceptSetManifest.sqlite    SCAFFOLDED, empty but valid (D11)
│       └── conceptSetsLoad.csv                    ✦ (optional at runtime)
│
├── analysis/
│   ├── tasks/                   numbered, 5-section format
│   └── src/
│
├── exec/                        ← gitignored, no .gitkeep
│   ├── logs/
│   └── results/{db}/{version}/{task}/
│
└── dissemination/
    ├── export/      REQUIRED   the data product (D6) + egp.md snapshot
    ├── pretty/      REQUIRED   scripts only — output lands in export/
    └── publish/
        ├── quarto/     OPTIONAL
        ├── deck/       OPTIONAL   pptx
        └── workbook/   OPTIONAL   xlsx
```

### Key Changes

- **`egp.md` at the root**: The egp is a document that outlines the methods and assumptions used in the pipeline in common language. The egp is now a peer of `README.md` and `NEWS.md`. The egp is authored and maintained by the analyst. During the post-processing step it is snapshoted into the `export/`. If the repo has a quarto publish it is also copied into the quarto folder as a `.qmd` file.
- **Removal of unnecessary folders and files**: previously there were other folders in the picard repo that stored documents and extra files. They have been removed to focus on folders and files that are absolutely required.
- **No version segment in the export path.** `export/merge/v{version}/` collapsed to `export/` because git already is the version store (D6).
- **`pretty/` is scripts only.** Step 4 formats the data product in place, so there is no `pretty/output/`.
- **Publish targets are opt-in** — `publishTargets` on `makeStudySettings()`, `makePublishTarget()` to add one mid-study. Each target separates sources (`<target>/R/`) from build output, so gitignoring build output is one rule, not one per target.
- **One authority per concern, not one authority total.** `listDefaultFolders()` owns the tree *every* study has; `create_publish_target_folder()` owns everything under `publish/`; `initStudyHubFiles()` authors files only. Folding publish targets into `listDefaultFolders()` would turn "the tree every study has" into "the tree this study has".
- **Some folders are created by `make*()` helpers, deliberately not by the scaffold** — `analysis/src/sql/`, `inputs/cohorts/R/sql/`.
- **`.gitattributes` at init is not cosmetic.** picard compares a stored content hash against the file on disk, so a CRLF checkout makes every input hash differently.
- **`inputs/conceptSets/` is asymmetric on purpose** — no `derived`, no `sql` route. Stated in `listDefaultFolders()`'s docstring and carried in `manifest_parity_allowlist()`.
- **Study metadata lands in `config.yml`'s `default:` block**, readable via `loadStudyMeta()`. Previously `StudyMeta` was rendered into prose and discarded, so nothing could recover what a study was initialized with.


### Config File

Every study repo carries exactly one `config.yml` at its root. It is written once by `initStudyRepo()` from `inst/templates/configHeader.txt` plus one `inst/templates/configBlock.txt` per database, and read back two ways: with the `config` package (`config::get(field, file = ...)`) where a single field is wanted, and with `yaml::read_yaml(..., eval.expr = FALSE)` where the whole structure is needed.

**Shape.** Two kinds of top-level keys: the reserved `default:` block, and one block per database. The reserved names are `c("version", "projectName", "default")`; every other top-level key is treated as a database config block (`validateConfigYaml()`, `R/validation.R`).

```yaml
# Exec Config File for Picard Study: my_study

default:
  projectName: my_study
  version: 0.0.1
  ignoreUncommittedPaths:        # optional
    - inputs
  studyTitle: ...                # study metadata, serialized via yaml::as.yaml()
  therapeuticArea: ~
  studyType: ~
  studyDescription: ~
  contributors:
    - name: ...
      email: ...
      role: ...
  studyTags: ~
  studyLinks: ~

snowflake_prod:                  # one block per database
  dbServer: snowflake_prod       # key into ~/.picard/secrets.yml
  databaseName: snowflake_prod_20260101
  databaseLabel: Snowflake Production
  cdmDatabaseSchema: omop_schema
  vocabDatabaseSchema: omop_schema
  workDatabaseSchema: work_schema
  tempEmulationSchema: temp_schema
  cohortTable: my_study_cohorts
```

**What it holds.**

- **Repo identity** — `projectName`, used to title generated files (five call sites in `R/make.R`), and `version`, the study/pipeline version in semver (`^\d+\.\d+\.\d+$`). The version is both read by `detect_pipeline_version()` and *written* by the pipeline on a version bump.
- **Study metadata** — the `StudyMeta` fields, authored by `study_meta_yaml_block()` and reconstituted by `loadStudyMeta()`. NULL fields are kept as `~` so the file documents the full shape rather than only what a given study filled in. `config.yml`, not `README.md`, is the source of truth here.
- **Execution policy** — `ignoreUncommittedPaths`, read by `getIgnoreUncommittedPaths()`, which accepts it under `default:` or at top level and is overridable per run.
- **Per-database schema wiring, and nothing else.** No credentials: those live entirely in the user-level `~/.picard/secrets.yml`, keyed by `dbServer` (which defaults to the block name). `createExecutionSettingsFromConfig()` joins the two — schemas from `config.yml` with argument overrides, `connectionDetails` from `secrets.yml`.

**Who reads it.**

- `validateConfigYaml()` requires `version` and `projectName` (top level *or* under `default:`), at least one block, and per block `dbServer`, `cdmDatabaseSchema`, `workDatabaseSchema`, `cohortTable`, `databaseName`; `databaseLabel` and `tempEmulationSchema` are optional. It is explicitly schema-only — credential keys are not expected and not accepted as a substitute.
- `validateConfigBlockCompleteness()` and the pre-flight checklist confirm the requested blocks exist, and that every distinct `dbServer` resolves in `secrets.yml`.
- `runPostProcessing()` pulls `databaseName`, `databaseLabel` and `cohortTable` per block to label merged results.
- `addBlock()` appends or replaces a block after init.

**Two pieces of known drift.** `vocabDatabaseSchema` is written by the template but is neither checked by the validator nor read by `createExecutionSettingsFromConfig()`. And the three places that mutate the file — the version bump in `R/execute.R` and `addBlock()` — do it by text surgery rather than a YAML round-trip (`addBlock()` deliberately, to preserve comments; the bump by line-matching `"  version: "`). A reformat of `config.yml` that moves `version:` to a different indent silently breaks the bump.


## What is a pipeline run in Picard

A pipeline run is based on the steps executed in the `main.R` file of the picard repo. Each step has an explicit function call in `picard`. The full set of six steps is as follows:

1. Check that the study repo is in a state fit to run | `checkStudyState()`
2. Build the study inputs | `buildStudyInputs()`
3. Generate the cohorts and execute the study tasks | `executeStudyTasks()`
4. Run post processing functions to prepare data for export | `runPostProcessing()`
5. (optional) Prepare the results for publishing | `prepareForPublish()`
6. (develop only) Promote the pipeline run as a release | `promoteRelease()`

The run has three tiers. **Steps 1 through 4 are the pipeline**: they take the repo from a verified state to the data product in `dissemination/export`, and nothing beyond step 4 is needed for that product to exist. Step 5 publishes it and is optional. Step 6 promotes the run to a release. "The picard pipeline" therefore means steps 1 through 4, and the first naming principle follows from that: the word belongs to the tier, so no individual step may claim it. The second principle is that a step is identified by its noun, not its verb. The noun is what carries the information, because it names the artifact the step owns: `state`, `inputs`, `tasks`, `post-processing`, `publish`, `release`.

Step 1 establishes that the repo is fit to run, with the pre-flight checks described below. Step 2 reconciles the input manifests and sources them, so the run has a fixed point. Step 3 generates the cohorts, then runs each task in order, for every character string in `configBlocks`, which specifies the config details to use in the `config.yml`. Step 4 merges those results into the data product. Step 5 renders that product against a dissemination standard — a quarto site, an excel workbook or a powerpoint deck — which is frequently used for QC, since an aesthetic layer makes review easier. Step 6 bumps the version and commits the export. `main.R` can be run on any branch, but it will only cut a release on `develop`.


### Step 1: Check Study State

The purpose of the checking the state of the study are:

1. Ensure that the pipeline can run end to end without failure (ie zero failure)
2. Capture the provenance of the run (ie. results from this code state in this environment with these inputs)
3. Check conditions that cover the entire run (i.e. config connection, branch state)

The following checks are included:

| # | Check | Purpose |
|---|---|---|
| 1 | Branch | Ensure the repo is not on the main branch |
| 2 | Code State | Ensure that code has not changed since the last commit |
| 3a | Environment: Lock | Check for a lock file |
| 3b | Environment: Packages | Every package referenced by `library()`/`require()`/`pkg::` in `analysis/tasks` and `analysis/src` is installed. A synced `renv.lock` does not mean loadable here |
| 3c | Environment: Drivers | A JDBC driver is available for each config block's `dbms` (`DATABASECONNECTOR_JAR_FOLDER`). Invisible to renv, fatal at connect time |
| 4a | Database Configuration: Config | Ensure there is a `config.yml` file with required fields |
| 4b | Database Configuration: Config Blocks | The config file has properly formatted blocks needed for connection |
| 4c | Database Configuration: Credentials | Connection credentials resolve from `secrets.yml` |
| 4d | Database Configuration: Connection | Test if connectivity is possible |
| 4e | Database Configuration: Access | Test read and write access to schemas |
| 5 | Structure | The repo is picard with all necessary folders and files |
| 6 | Inputs | The repo has a cohort and concept set manifest. Further checks in step 2 |
| 7a | Tasks: Files | Ensure that task files exist and are executable |
| 7b | Tasks: Indices | Ensures there are no duplicate indices or gaps, and the sort order is correct |
| 7c | Tasks: Source | Ensure that task file dependencies are loadable |
| 7d | Tasks: Change detection | Check if task files have changed |
| 7e | Tasks: Parse | Glue-substitute the placeholders with dummy values, then parse each task file. Parse only, never eval — catches a syntax error in task 07 before task 01 runs |
| 7f | Tasks: Input change | Check if the manifest hash has changed, if so rerun all tasks |
| 8a | Results: Unique | Check no collision of `exec/results` |
| 8b | Results: Pretty scripts | If `dissemination/pretty/R` holds files, each is loadable the same way a task is (parse, never eval) and its `source()` paths resolve. Skipped when the folder is empty |
| 8c | Results: Writability | `exec/results`, `exec/logs` and `dissemination/export` are writable, and free disk space is above a floor |


The function `checkStudyState()` will return a list with the results of the checks.

#### Task Tracking

In the refactor of pipeline execution, task tracking is predominantly handled at step 1 during the pre-flight checks (where as before it was not handled until step 3). The pre-flight checks already checks on the code state, environment and elements of the task files themselves (ie is the file correct, are dependencies load-able and have changes occurred). The missing component for a task to rerun is checking on whether the manifests have changed. In step 2, we check the state of the manifest to see if anything has changed. If the hashes differ then that indicates that the tasks should be rerun. Now step 3 will only record the task execution to the log.

**Task tracking splits into a plan and a record.** The plan is computed upstream and frozen; step 3 only writes rows.

| step | what it does to the plan |
|---|---|
| 1 — pre-flight | **Initializes it.** Load the ledger; hash every task file; resolve and hash the dependency closure; hash `renv.lock`; inventory which `exec/results/{db}/{version}/{task}/` folders actually hold output; read prior statuses; apply `forceRerun`. Each (config block, task) resolves to `run`, `forced`, or `pending-inputs` |
| 2 — source input builders | **Seals it.** Builders run, the manifests reconcile, both are hashed. A hash differing from the ledger's turns every `pending-inputs` into `run`; a match turns it into `skip`. Plan frozen, printed |
| 3 — execute pipeline | **Consumes it.** No decision of its own. `execute_task()` loses `checkStatus` and `shouldRerunTask()` and keeps only `recordTaskExecution()` |

The invariant worth more than the relocation itself: **step 3 decides nothing.** That is what makes "which tasks will run" a question with an answer before anything expensive starts, and it is what makes the plan printable in the pre-flight checklist.

Three decisions make the freeze possible:

1. **The version bump moves to `promoteRelease()` (step 6).** `execute_pipeline()` stops incrementing. The version is therefore stable across reruns within a branch, so ledger lookups keyed on it actually match a prior row and a skip becomes reachable in production. `pipeline_namespace` stays in the identity key — it is the namespace that keeps separate runs from reusing each other's state — it simply stops changing underneath every run.
2. **A `databaseId` column on the cohort manifest.** Database-specificity becomes *data* — each row still corresponds to one file, and a row that does not apply to the database being run is skipped at generation. The manifest therefore no longer mutates per database run, which is what lets step 2 be a single fixed point rather than N of them. The current per-block `sourceInputBuilderScripts(projectPath, configBlock, pipelineVersion)` call inside the config-block loop goes away.
3. **The manifest hash becomes per-database.** Once the manifest holds rows for every database, one global digest would move whenever *any* database's cohort changed — editing an Optum-only cohort would rerun every task on CPRD. The hash is taken over the rows with a null `databaseId` (global) union the rows for that block. All N hashes are computable at the end of step 2, so the plan still freezes in one place. The ledger needs no new column: `config_block` is already in the identity key, so `cohort_manifest_hash` holding a per-block value is what that column arguably always meant.

### Step 2: Build Study Inputs

Next, we need to establish and verify the input manifest for the pipeline. These are the cohortManifest.sqlite and conceptSetManifest.sqlite files and accompanying json and sql files in the inputs folder. The manifests are established by a series of R scripts that build the manifests. The function `buildStudyInputs()` evaluates the R scripts and records any changes to the manifest that have occurred since the last commit.

**The resolution is that step 2 is its own step and can commit.** Verify becomes **reconcile**:

```
step 2:
  1. hash both manifests                     ← the state the repo claims
  2. source the six builders
  3. hash both manifests again               ← the state the code produces
  4. if changed: commit the manifest change  ← the stable point of the run
  5. hand a frozen manifest to step 3
```

### Step 3: Execute Study Tasks

In this step we run the picard pipeline per supplied database config block. The execute step is as follows:

1. Prepare the execution environment - define the database configs and the pipeline namespace.
2. Run cohorts and tasks per database config: a) Generate the cohorts - create cohort tables in the write schema and run each cohort in the manifest b) Run the tasks in order and export results to `exec/results`

#### Cohort Generation

The first step in executing the study is to generate cohorts. Cohorts determine the individuals who satisfy cirteria for a population during a period of time. This logic is captured by sql or circe json (a standard cohort builder that serializes to a sql file). Each sql file executed writes results to a specified cohort table that contains `cohort_definition_id`, `subject_id`, `cohort_start_date` and `cohort_end_date`. This serves as the roster of patients who satisfy the criteria to be in a population of interest. With the `subject_id` and date stamps of cohort time we can use this information to join back to the clinical domains of the database and determine whether additional clinical events occurred relative to when they were in the cohort (i.e. drug exposure, condition occurrence, procedure occurrence). Every picard pipeline needs to have a completed cohort table before it begins executing tasks. Each subsequent task uses the cohort table to build a metric from the relation back to clinical domains. Hence why `executeStudyTasks()` begins with creating the cohorts.

Note that `executeStudyTasks()` takes on a pipeline namespace. A defined namespace will add a snakecase suffix to the cohort table names. For example if the namespace is `ml` then the cohort table will be the name of the cohort table in the config block and the addition of `_ml` to the name. This is important for feature branches where we test the pipeline and we do not want to dirty the cohort table with parallel runs. It also serves as a guard from analysts over-writing each other's cohort tables. On the `develop` branch with no namespace supplied, no suffix is added and the run writes to the primary cohort table named in the config block. Because concurrent develop runs therefore share one table, a lock is required rather than optional, and `checkStudyState()` is where it belongs — check 8a already reserves `exec/results` against collision, and a cohort table lease is the same guarantee one layer down.

Cohort generation takes a long time to instantiate. Pipeline reruns can occur many times and dont want to rerun cohort queries. Therefore cohorts generation is hashed to gauge changes to the file. If the file changes than the cohort query should run fresh, but if no change occurs then it should be skipped to save computation. In cohort generation the file hash is saved in the database in a checksum table. It is also possible to have dependent cohorts. These cohorts are built off an existing cohort (for example persons in cohort 1 who never had cohort 2 at baseline). We need to ensure that dependent cohorts are built after their parents have already been established in the cohort table. The cohort manifest class helps track hash changes from the local file system to the database and properly orders generation so that dependents are built after parents.

#### Task Execution

In picard, tasks are R files in the `analysis/task` folder. These files are named sequentially using a 01, 02...etc pattern. Task files have a special `!||...||!` pattern that is replaced by the current config block needed to execute the task. Task files are reviewed to ensure that this special pattern is not corrupted. The function that runs the R script is the internal `execute_task()`. This function first, replaces the special pattern with the config block; then it parses the R expressions in the file and finally evaluates the expressions in an execution environment. Currently this execution environment is the global environment but this will be ammended so that the scripts runs an isolated environment. Each task script creates an output folder that matches the task name and order where the function should save results under `exec/results`. Two features that are missing are:

- confirmation that results were saved to the output path ==> warning if a function does not save to the output path; could be a flawed function
- additional checking confirming the shape of the output ==> ensuring the script fulfills its contract with valid output. The analyst must pre-register the output shape in the pipeline.

Note that the `execute_task()` now simply records the task execution it no longer decides whether a task should run or not since this is handled by the pre flight checks.

### Step 4: Post Processing

The last formal step in a pipeline execution is the post-processing, step 4. This produces the data product which sits in dissemination/export. The post processing step takes the results made in `exec/results` and prepares them for the data product. Preparation includes merging, pretty-ing/formatting and providing information about the pipeline run. While the merge files and pretty scripts vary between each studies the export folder should look similar. A final export should include (**NOTE THIS NEEDS TO BE FORMALIZED**):

- `importAndBind()` the merging of task results across databases run in the pipeline
- sourcing of `pretty/R` files these are optional files that perform additional post-processing tasks following the merge.
- a pipeline provenance file (needs to be determined- probably a yaml with hashing of pipeline run)
- meta information about the pipeline run (manifest info, database info)
- a schema review csv that lists all fields and structure for task files in the export


**Additional Notes**

- The `dissemination/export` folder is a commited folder in the picard repo that is overwritten per pipeline run.
- Post-processing can occur on any branch (except main since it is read only). On a feature branch (not develop) the export folder is overwritten. It can be commited but this is an analyst act. If the pipeline were run on the develop branch it overwrites the results and it will be commited via step 6 the release.
- **Old way:** - before we required that a study hub be built at the end of pipeline run but this is no longer the case. Instead publishing results are now optional via `prepareForPublish()` which creates an analysts determined aesthetic layer to the results (i.e quarto, streamlit, shiny, power point, or excel book). Organizations may choose to require a publish step because it can make qc of results easier; for example a quarto study hub is built to review results from the pipeline run.
- Step 4 is the terminus because it is the point where the data is consumable. Decision not to rely on aesthetic layers so that a pipeline does not re-run because of a rendering issue.


## Details on Execution: Branching and Commits

## Manifests Overview

### Major API changes for V1

**Drop the Ulysses vocabulary.** Ulysses was the inspiration for picard but is no longer supported, and borrowed outside terms make the API harder to learn. `UlyssesStudy` → `StudyRepo` (`R/Ulysses.R` → `R/StudyRepo.R`), `initUlyssesRepo()` → `initStudyRepo()`, `git_remote_ulysses()` → `git_remote_study()`, and "Ulysses repo" → "study repo" throughout the vignettes and `inst/agent/` templates. Nothing Ulysses-named is a file or folder that validation looks for, so existing generated repos keep working — only their copied-in prose goes stale.

**Remove the test-mode shadow.** `testStudyPipeline()` and `runTestPostProcessing()` are deleted, along with the `skipInputBuilders` flag. Test mode existed as a parallel universe — its own cohort tables, result folders, version namespace, branch rules and cache behavior, two public wrappers over one `execute_pipeline()` — because the real run was not safe to re-enter. Namespacing provides the same isolation without the parallel universe: no mode flag, no duplicate functions, and a run that can be repeated.

**`pipelineVersion` → `pipelineNamespace`.** Separates two ideas the old name conflated: the study's release version, and the isolation key for cohort tables and result folders. The namespace never affects the release version, which is bumped only by `promoteRelease()`. It always fills the same two slots — a suffix on the cohort table, and the namespace folder in `exec/results/{db}/{namespace}/{taskName}/` — so nothing downstream has to ask which kind of value it received. Every namespace value is snake_cased by one rule, whether it came from a branch name or a version. Only the default varies, and the user can always set it explicitly on any branch. On `develop` there is no default: **null is the production namespace**, so no suffix is added, the run writes to the primary cohort table named in the config block, and the results land in `exec/results/{db}/1_2_0/{taskName}/`. On a feature branch the default is the branch name in snake_case, so isolation on a shared `workDatabaseSchema` cannot be forgotten. (`main` needs no rule — it is read-only and never runs a pipeline.) Null applies at the API surface only: `task_run_history.csv` records the version cut in its `pipeline_namespace` column rather than a null, both so the identity key never holds an `NA` that no comparison can match, and so the ledger says which release a skipped task inherited its result from.

**`execStudyPipeline()` → `executeStudyTasks()`.** "Pipeline" is reserved for the whole six-step process, so no single step may claim it. Step 3 generates cohorts and runs tasks; cohort generation is a prerequisite of task execution rather than a peer of it, so it belongs inside the step rather than in its name.

**`sourceInputBuilders()` → `buildStudyInputs()`.** Names the outcome rather than the mechanism, matching `runPostProcessing()`. Step 2 sources the input builder scripts in dependency order to populate the cohort and concept set manifests that `executeStudyTasks()` consumes. "Inputs" rather than "manifests" keeps step 2 distinct from manifest management, which is a separate non-pipeline activity with its own documentation.

**`preFlightChecksForStudy()` → `checkStudyState()`.** Shorter, and it names the artifact the step owns — the state of the study repo — rather than the mechanism it uses to inspect it. "Pre-flight checks" is the activity, not the thing; it survives as informal prose. The name also reuses the "state" vocabulary already in `validateCodeState()`.

**`dbIds/configBlock` → `configBlocks` across steps 1–4.** One concept currently carries two names in adjacent steps: `execStudyPipeline(configBlock)` and `runPostProcessing(dbIds)` take the identical vector of `config.yml` block names. `configBlocks` is the accurate half of that pair, because the value is the name of a block in the config file. A block is not a database: two blocks can point at the same database with different schemas. `dbIds` also collides with a concept the export already has — post-processing writes a `databaseId` column into the data product, and a repo-local lookup key should not share a name with a published identifier merely because the two coincide today (see **P9** in the pipeline execution review). This now creates for example: `runPostProcessing(configBlocks)`

**`testStudyTask()` → `executeTaskFile(taskFile, configBlock)`.** One task file, one config block. With namespacing there is no test mode left for a `test*` prefix to name — running one task on a feature branch is the same execution as a full run, narrower in scope and using the same branch namespace — so the prefix would advertise a mode that no longer exists. The new name says what the function does, pairs with `makeTaskFile()` and `validateStudyTask()`, and collides with nothing. The word "test" therefore leaves the public API entirely.
