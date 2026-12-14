# Picard Design Principals

In this memo we cover the major design principals for picard. This covers the following areas:

- Repo Structure: how is a picard repo designed
- Definition of a pipeline run: 6 functions run on `main.R`
- Cohort and Concept Set Manifests
- Major API changes for v1


## The Picard Repository Structure

For version 1 the `picard` repository structure is defined as follows:


```
<repoName>/
├── <repoName>.Rproj
├── README.md  NEWS.md  config.yml  main.R  study.yml
├── egp.md                        REQUIRED — authored by analyst, source of truth 
├── AGENTS.md  .agent/                                     ← gitignored
├── .gitignore  .gitattributes
├── renv.lock  renv/
│
├── inputs/
│   ├── cohorts/{json,sql,derived,R}/
│   │   ├── cohortManifest.sqlite        SCAFFOLDED, empty but valid
│   │   └── cohortsLoad.csv                        ✦ (optional at runtime)
│   └── conceptSets/{json,R}/
│       ├── conceptSetManifest.sqlite    SCAFFOLDED, empty but valid
│       └── conceptSetsLoad.csv                    ✦ (optional at runtime)
│
├── analysis/
│   ├── tasks/                   numbered, 5-section format
│   └── src/
│
├── exec/                        ← gitignored, no .gitkeep
│   ├── logs/
│   └── results/{db}/{namespace}/{task}/
│
└── dissemination/
    ├── export/      REQUIRED   the data product (D6) + egp.md snapshot
    ├── pretty/      REQUIRED   scripts only — output lands in export/
    └── publish/
        ├── quarto/     OPTIONAL
        ├── deck/       OPTIONAL   pptx
        └── workbook/   OPTIONAL   xlsx
```

The `picard` repository is initalized by the `initStudyRepo()` method from the `StudyRepo` R6 class which provides the base settings of the picard study.

**Key Changes for V1**

- **`egp.md` at the root**: The egp is a document that outlines the methods and assumptions used in the pipeline in common language. The egp is now a peer of `README.md` and `NEWS.md`. The egp is authored and maintained by the analyst. During the post-processing step it is snapshoted into the `export/`. If the repo has a quarto publish it is also copied into the quarto folder as a `.qmd` file.
- **Removal of unnecessary folders and files**: previously there were other folders in the picard repo that stored documents and extra files. They have been removed to focus on folders and files that are absolutely required.
- **Changes to dissemination folder**
  - **No version segment in the export path.** `export/merge/v{version}/` collapsed to `export/` because git already is the version store.
  - **`pretty/` is scripts only.** used as additional post-processing steps to prepare date for the data product.
  - **Publish targets are opt-in**: it is no longer required to have a publish target like quarto. It is optional to add a publish end point such as quarto, excel or powerpoint. Publish targets can be envoked at repo init or mid-cycle. 
- **`.gitattributes` at init is not cosmetic.** picard compares a stored content hash against the file on disk, so a CRLF checkout makes every input hash differently.
- **manifests initialized with repo**: the cohort and concept set manifests sqlite files are created on repo initialization. 
- **Picard Repo Identifiability**: A picard repo is identified by the presence of the following: `study.yml`, `config.yml`, `analysis/`, `inputs/`, and `dissemination/`. Since a user can clone a picard repo, we must list items that are essential and would not be ignored. 


### Details on key aspects of picard repo

Below we give more details on the key folders and files.  

#### `inputs/`

This folder holds all inputs that are a part of the study pipeline: the cohort and concept set definitions and the two manifests that register them. It is committed in full because a key principal is that there must by sync between the manifest row and the definition file (bound by a hash). 

This folder is initialized by `initStudyRepo()` creating the sub-folders: `cohorts/{json,sql,derived,R}` and `conceptSets/{json,R}` and scaffolds both manifests — `cohortManifest.sqlite` and `conceptSetManifest.sqlite`. Note the the sub-folders each have a `.gitkeep` so git retains the empty tree. 

Starting with cohorts, there are three folders that hold cohort files:

- `json`: This folder holds json files that contain cohort logic using [circe](https://github.com/ohdsi/circe-be). This json is seralized to standard sql that executes a query on the database. Cohorts in the json folder must have a `.json` format and must be `circe` compliant (which is checked within the manifest and during execution). These cohorts can only be created under the conditions of the OMOP CDM. Note that cohorts in the json folder can be added either via ATLAS (a web-api for creating OHDSI cohorts) or using `Capr` an R package that programatically designs `circe` based cohorts. 
- `derived`: These are cohorts that depend on other cohorts to be built. They take the form of sql files that are typically built using templates. Currently picard has a suite of builder functions to make derived cohorts but this will be retired and moved to an extension package. 
- `sql`: This is the least structured type of cohort and are based on custom sql with no dependency to existing cohorts.

Next concept sets has one `json` folder that holds circe based concept set files. These files can be created either via atlas or capr. Concept sets do not have a `sql` or `derived` path. 

The `R` folder of each input type holds the scripts that register content in the manifests. **These are not scaffolded at init — the folders start empty.** A study adds one with `makeInputBuilder()`, which writes a script declaring the *contract* it fulfils:

```r
makeInputBuilder(type = "caprCohort", name = "exposures")
```

There are eight contracts, and they are the ways an input can enter a study — each source route crossed with the kind of thing it registers:

| Contract | Registers |
|---|---|
| `circeConceptSet` | a circe concept set file imported into the file system |
| `atlasConceptSet` | a concept set imported from an ATLAS instance |
| `caprConceptSet` | a concept set built with Capr |
| `circeCohort` | a circe cohort file imported into the file system |
| `atlasCohort` | cohorts imported from ATLAS |
| `caprCohort` | cohorts built with Capr |
| `sqlCohort` | a hand-written SQL cohort |
| `derivedCohort` | cohorts derived from cohorts already registered |

The circe, Capr and ATLAS routes all write to the `json` folder because they are `circe` compliant definitions. Cohorts have two additional routes `sql` and `derived` which write sql files. 

The contract determines three things, so the analyst states only one of them. It determines the **folder**: a concept set contract lands under `conceptSets/R/`, a cohort contract under `cohorts/R/`. It determines the **phase** in which the script runs, which is why ordering cannot be got wrong — concept sets are registered before the cohorts that reference them, and derived cohorts after the cohorts they are built from, because the contracts are ordered and a script inherits its position from the contract it claims. And it determines what picard **validates**: an ATLAS builder needs a connection and a load file, a Capr builder needs a Capr object, a SQL builder needs a path and a label.

Scripts of the same contract run in alphabetical order, which keeps the run deterministic without asking the analyst to number anything. Ordering within a contract is only meaningful for `derivedCohort`, where one derived cohort may be built from another, and even there it rarely arises — a study has one derived builder, since the extension package registers its cohorts in a single call and sorts its own dependency graph. An analyst who does split them across files can order them by name.

Nothing about this is positional. A study with no ATLAS instance has no ATLAS builder rather than an empty one it must keep, a study with forty Capr cohorts can split them across as many files as it likes, and a new source route is a new contract in picard's registry rather than a new filename every repo has to be regenerated to receive. 

**Load File**: There is a function `createBlankCohortsLoadFile()` (and its complement for concept sets) which creates an empty `cohortsLoad.csv`. This file can used to assist in loading cohorts from ATLAS into the picard repo. Once the user makes the blank file they can fill it out and then a function (`importAtlasCohorts()`) will load the json files into the inputs folder. The process is the same for concept sets. 

**R script Helpers**: Sometimes the import builders require sourcing of files with functions and sql templates to help run the build. Each R folder can have another subfolder called `src` which contains helper scripts. They may also have a subfolder called `sql` which has templated sql used to create custom or derived cohort definitions. `inputs/cohorts/R/src` -- for helper scripts and `inputs/cohorts/R/src/sql` -- for sql templates. 


#### `analysis/`

The analysis folder holds the study code needed for the pipeline: task (under `tasks/`) and task helpers (under `src/`); the folders are initialized by `initStudyRepo` and are held in place by `.gitkeep`. The folder is commited in full. Task files are created using the `makeTaskFile()` function during the development cycle. This function initializes the task files in a numbered format (`01_`, `02_`, …) to keep the order in the file system. The make function also pulls a task template that carries `!||...||!` placeholders that are substituted with the config block at run time. Task files are checked for attributes so they can not be any ordinary R file. Often times the task can not be fully scripted in one file and requires helper R functions or sql files. These helper files are stored in `src` and called within the task file. The `src` root holds R files and any sql scripts are found in `src/sql/` which can be templated using `make*()` helpers. Nothing in `analysis/` is generated by a pipeline run — it is authored, which is why change detection hashes these files to decide what reruns.


#### `exec/`

This folder is the scratch space where crude results from a pipeline run are written before merging across databases. This folder is **entirely gitignored**. When initialized with the picard repo it creates two folders: `logs/` and `results/`. Files created in the pipeline write to the `results/` folder by a constant distinguishing pattern per database, namespace and task: `exec/results/{db}/{namespace}/{taskName}/`. `logs/` holds `task_run_history.csv`, the ledger that records which tasks ran under which namespace. Nothing here is reviewed and nothing here is shared — it is per-analyst, per-branch working output, which is what lets two analysts run concurrently without colliding in git.


#### `dissemination/`

This folder holds the data product and its optional presentation layers. Init creates `export/` and `pretty/`, both committed. `export/` is the terminus of the pipeline: step 4 writes the merged results, the reference and QC files, and the `egp.md` snapshot into it, and it is overwritten on every run — one layer, no version folders, because git is the version store. `pretty/` holds optional formatting scripts only; they format the product in place, so there is no output folder beside them. `publish/` is created in cycle and only on request — `makePublishTarget()` adds a target, each with its own `R/` for sources — and its build output is gitignored, so `quarto/_site/` and `.quarto/` never enter review.

#### Other Important files

- README.md: cover-page of the repo — title, study id, status badge and the study metadata, generated at init from `StudyMeta` and carried into the published study hub.
- study.yml: a required study file that stores key meta information for a study (similar to a DESCRIPTION file in R)
- config.yml: the one place per-database wiring lives — schemas, cohort table and database labels per block, plus the study's version, `projectName` and metadata. No credentials: those resolve from the user-level `~/.picard/secrets.yml`. Written at init, and mutated in cycle by `addBlock()` and edited by a version bump through `promoteRelease`.
- NEWS.md: describes any changes that have occurred during the life-cycle of the repo
- egp.md: document that outlines the methods and assumptions used in the pipeline in common language. Authored and maintained by the analyst, a peer of README.md and NEWS.md, and snapshotted into `export/` at step 4 so a data product always ships with the plan it was run against.
- main.R: this file is what runs the pipeline end to end. Sourcing this file will trigger a pipeline run
- git files: `.gitignore` keeps `exec/`, `extras/`, the agent files and publish build output out of review. `.gitattributes` is not cosmetic — picard compares a stored content hash against the file on disk, so a CRLF checkout would make every input hash differently.
- renv files: `renv.lock` and `renv/` pin the package environment, so a run is reproducible on another machine. The lock file is hashed as part of change detection, since an environment change can change results.
- `<repoName>.Rproj`: makes the repo an RStudio project, which is what lets `here::here()` resolve paths from any script regardless of working directory.


### More on `study.yml`

Below is an example shape of the study.yml file. 

```yaml
# Study: my_study
projectName: my_study
version: 0.0.1

studyTitle: Risk of X among new users of Y
studyTags:                         # free-form
  - therapeuticArea: oncology
  - studyType: [characterization, prevalence]
  - region: US
  - claims
  - forecasting

contributors:
  - role: Principal Investigator
    name: Jane Doe
  - role: Analyst
    name: Martin Lavallee
```

`study.yml` is the study's DESCRIPTION file. It records what the study *is* — identity, version, title, who did the work, and how it is tagged — and it is authored by the analyst. The only field a picard function writes is `version`, bumped by `promoteRelease()` at step 6 of a pipeline run. Four fields are required: `projectName`, `version`, `studyTitle` and `contributors`. Everything else is a tag.

**Why it is separate from `config.yml`.** The two files have different lifecycles. `study.yml` is written once by hand and read by the *generators* — the README, NEWS and task file templates draw their headers from it. `config.yml` is written repeatedly by `addBlock()` and `updateBlock()` and read by *execution*. Splitting them also frees study metadata from the `default:` block, which existed only because the `config` package requires that structure for inheritance; it was never a design choice. With metadata in its own file, `version` sits at the top level, where an anchored `^version:` write is unambiguous and survives a reformat of the file.

**Study metadata is leaner in v1.** `therapeuticArea` and `studyType` are no longer fields — they are tags. Neither is essential to what a study *is*, and as fields they forced every study to answer two questions that not every study has an answer to. As tags they cost nothing when absent, carry more than one value when a study is several things at once, and sit beside whatever else a given study cares to record without picard having to anticipate it. `studyLinks` and `studyDescription` are removed entirely: nothing read them but the README, and prose belongs in the README where the analyst can edit it directly.

**Tags are `name: value`.** This is the same convention the cohort and concept set manifests use, in a different encoding — a manifest serializes tags into one SQLite column, while YAML carries them natively. Naming a tag lets a template render a labeled line by title-casing the key, so `region: US` becomes `- Region: US` in the README. Authoring stays loose and the reader normalizes, so every consumer sees one shape — a map of key to value — and never has to branch on how a tag was written. Three rules cover it: a named value becomes its key's value; a key written more than once merges into a vector, the same way `studyType` holds one; and values written with no key collect into a `keywords` bucket.

**`contributors` is a typed list of `role` and `name`, and picard does not handle email.** Role and name are the provenance: they answer who led the study and who ran it, which matters when a data product is handed to a partner. Email addresses are deliberately absent on init, because `study.yml` is committed and an email address written here would persist in git history permanently, unretractable from a shared study repo. An analyst who wants contact details in the README can add them by hand, and git already records authorship per commit more accurately than any hand-maintained list.

**Ability to add reserved keys to yaml** it is likely that picard adds features such as defining the save location for the data product or determining the type of publish route the repo supports (quarto, excel, pptx etc). The one key it used to carry, `ignoreUncommittedPaths`, is removed in v1: analysts used it to work around the code-state check, and that check now scopes itself to authored paths (see *Code state* under Step 1). Gives picard a means of scaling without interupting the commit history of the config file. 

**`projectName` Cross-reference** `projectName` appears in both files, which is a cross-reference rather than duplication: it ties a set of connection blocks to the study they belong to. Step 1 checks that the two agree and fails when they do not, so a `config.yml` copied from another repo to reuse its connection wiring cannot silently run one study's blocks under another study's version and metadata.

### More on `config.yml`

Below is an example file shape of the `config.yml`


```yaml
# Exec Config File for Picard Study: my_study

default:
  projectName: my_study            # the only shared field — ties this file to study.yml

omop_a:
  dbServer: db_prod         # key into ~/.picard/secrets.yml
  databaseName: omop_a
  databaseLabel: OMOP DB A
  cdmDatabaseSchema: omop_202610   # the cut — rotates, via updateBlock()
  workDatabaseSchema: work_schema
  tempEmulationSchema: temp_schema # optional
  cohortTable: my_study_cohorts

omop_b:
  dbServer: db_prod
  databaseName: omop_b
  databaseLabel: OMOP DB B
  cdmDatabaseSchema: cprd_omop_202610
  workDatabaseSchema: cprd_work
  cohortTable: my_study_cohorts
```

`config.yml` is required: a picard repo without one cannot run. Since study metadata moved to `study.yml`, this file has a single job — it tells the pipeline how to reach each database. Step 3 (task and cohort execution) of a pipeline run cycles through the blocks named in `configBlocks`, opening a connection per block, generating that block's cohorts and running its tasks before moving to the next.

**Shape.** One reserved top-level key, `default:`, and one top-level key per database. Everything that is not `default:` is a config block. `default:` carries only `projectName`, which ties the file to its `study.yml`. The top-level `default:` is needed for the `config` R package. Every schema field is stated per block rather than inherited, so reading one block tells you the whole wiring for that database without mentally merging two levels. That matters because the block is what the export records as provenance: a block that resolves nothing from elsewhere is a transcript of what the run actually used.

**Three kinds of reader.** The file is read for three different reasons, and it is worth keeping them distinct because they fail differently.

- **Execution.** `createExecutionSettingsFromConfig()` builds an `ExecutionSettings` object per block, joining the schemas from here with the credentials from `secrets.yml`. This is the reader that matters at run time, and a task file reaches it through the `!||...||!` placeholder that is substituted with the block being run.
- **Validation.** `validateConfigYaml()` checks the file's shape — at least one block, and per block `dbServer`, `databaseName`, `cdmDatabaseSchema`, `workDatabaseSchema` and `cohortTable`, with `databaseLabel` and `tempEmulationSchema` optional. `validateConfigBlockCompleteness()` then confirms the blocks a run actually requested exist and that each `dbServer` resolves in `secrets.yml`. Both run in step 1, before anything connects.
- **Labeling.** `runPostProcessing()` pulls `databaseName`, `databaseLabel` and `cohortTable` per block to label the merged results, so the names in this file are the names a reader of the data product sees.

Mechanically there are two access idioms: `config::get(field, config = block)` where a single field is wanted, and `yaml::read_yaml(..., eval.expr = FALSE)` where the whole structure is needed. The `config` package route is used to select blocks for execution and the `yaml` route is used to evaluate the secrets file. 

**Two kinds of writer.** `initStudyRepo()` creates the file; after that two functions maintain it.

- `addBlock()` adds a database to the study, or replaces an existing block.
- `updateBlock()` changes a field within a block. This exists because the common edit is routine rather than exceptional: a database cut rotates on a schedule, `omop_202604` becoming `omop_202610`, and the pipeline must read from the new schema. Routing that through a function gives picard one place to validate the new schema, to record that the data the study reads has changed, and to prompt the release that change implies — a new cut is a new release, not a rerun.

Both write by text surgery rather than a YAML round-trip, which is deliberate: a round-trip would discard the comments that document each block. It is strongly recommended that files are not to be edited by hand to avoid unintended consequences. Uses should use the supported function since hey validate as they write and leave a record of the change, while a hand edit is legal and will work but is unchecked until step 1, so a typo surfaces as a failed pre-flight rather than at the point of the mistake.

#### Secrets

No credentials appear in `config.yml`. They live in a user-level `secrets.yml`, by default `~/.picard/secrets.yml`, outside the repo entirely — which is what makes `config.yml` safe to commit, and therefore able to serve as a provenance record at all.

The two files join on `dbServer`: a block names a server, and `secrets.yml` holds a top-level entry per server name with the connection details for it (`dbms`, `user`, `password` and so on), plus an optional `atlas` entry for a WebAPI instance. A value may be given as an `!expr` tag — `Sys.getenv("DB_PASSWORD")` or `keyring::key_get("db", "user")` — which is read as a raw string and evaluated only when a connection is opened, so a lockfile or a backup never contains a resolved password.

Because the file is per user, the same study repo runs on a colleague's machine with no change to anything committed: they supply their own `secrets.yml` keyed by the same server names. Step 1 confirms every distinct `dbServer` a run needs resolves there before any connection is attempted.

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

**No step ever prompts.** Every one of the six is non-interactive by contract: no `readline()`, no `askYesNo()`, no "continue? (yes/no)". `main.R` has to be runnable unattended — from a scheduler, a CI job, or an agent — and a prompt makes a run unreproducible, because what happened depends on what somebody typed and nothing records it. It also makes failure worse, since a run that stops halfway waiting for an answer nobody is there to give holds whatever it was holding.

Where a step would otherwise ask, it decides and says so. A condition serious enough to warrant a question is a condition step 1 should have caught, which is why the pre-flight checks are a separate step rather than a prologue: everything that needs a human judgment is settled before the run starts, and after that the run either proceeds or aborts with a reason. Anything genuinely optional is an argument, not a prompt.

This applies to the pipeline, not to the package. An analyst-facing helper may well prompt — `saveWork()` asks before committing, and should — but nothing `main.R` calls does.

### Branching Logic

The run is the same six steps on every branch. **The branch decides three things: whether a release can be cut, what the pipeline namespace is, and whether uncommitted code may run.** Nothing about the analysis differs — there is no second template, no second set of functions and no mode flag.

| | `main` | `develop` | feature branch | `release/*` |
|---|---|---|---|---|
| steps 1–5 | hard fail | identical | identical | hard fail |
| step 6 `promoteRelease()` | — | cuts the release | does not run | — |
| default namespace | — | null (the production namespace) | the branch name, snake_cased | — |
| commits the export | — | yes, via step 6 | no | — |
| uncommitted authored code | — | hard fail | allowed, recorded | — |
| `on.exit` | — | back to `develop` | stays where it started | — |

**`main` is read-only.** It holds merged release candidates and nothing else, and it is never a working branch. Check 1 rejects it before anything runs.

**`develop` is where releases are cut.** A run there goes through all six steps: step 6 cuts a `release/x.y.z` branch, bumps the version, commits the export, tags it and opens the PR into `main`, then returns to `develop` via `on.exit` on every exit path, success or failure. Because `develop` has no namespace, the run writes to the primary cohort table and the results land under the version cut — which is also why concurrent `develop` runs need a cohort table lease.

**A feature branch is where development happens.** All five pipeline steps run and the export is written, but step 6 does not run, so **the export is never committed by picard**. The namespace defaults to the branch name, so a feature run cannot collide with anyone else's cohort tables or results. Uncommitted code may run here: fixing a task and rerunning it does not require a commit first, and the run records what was uncommitted rather than refusing it.

#### The export cannot be merged into `develop`

An analyst may commit the export on their own branch — it is their branch, and the file is right there. What they cannot do is carry it into `develop`, where it would conflict with every other feature branch's copy of the same CSVs and would land results `develop` never produced.

That guard has to be **server-side**, and it is the one rule picard cannot enforce in R. Everything local can be bypassed: a `.gitattributes` merge driver needs `git config merge.ours.driver true` in every clone, so on a fresh clone it silently does nothing; repo-provided hooks need `core.hooksPath` set locally; and a user can always merge locally and push. So the enforcement is a required check on pull requests into `develop` that fails when the diff touches `dissemination/export/`. It must inspect the **PR diff** rather than individual commits, because a squash merge collapses the branch into one commit while still carrying the export changes.

`createPullRequest()` pre-checks the same condition locally, so the answer arrives before the push rather than from a red CI run. Two layers: local advisory, remote authoritative. And because committing the export locally is permitted, `dropExportFromBranch()` removes it from a branch and commits the removal, so a branch that has one is not stuck.

#### The reserved `release/` prefix

`release/*` belongs to picard rather than to the analyst. It is created by `promoteRelease()` and by nothing else. An analyst never makes one, so running `main.R` on one is always wrong — but for two different reasons, and the error should say which. The common case is a release that did not finish: `on.exit` returns to `develop` even on failure, so the usual aftermath is an orphaned release branch and an analyst standing safely on `develop`, but a hard interrupt can leave them on the branch itself. That is a recovery situation and the message should name it, say how to get back to `develop`, and say what to do with the leftover. The other case is a branch somebody named `release/something` by hand, which is a plain rejection: the prefix is reserved. Erroring beats treating it as a feature branch, which would derive `release_1_2_0` as a namespace and then reject it for looking like a version — a confusing complaint about a choice the analyst never made.


### Step 1: Check Study State

The purpose of the checking the state of the study are:

1. Ensure that the pipeline can run end to end without failure (ie zero failure)
2. Capture the provenance of the run (ie. results from this code state in this environment with these inputs)
3. Check conditions that cover the entire run (i.e. config connection, branch state)

The following checks are included:

| # | Check | Purpose |
|---|---|---|
| 1 | Branch | Ensure the repo is not on the main branch |
| 2 | Code State | Authored code is committed. Only authored paths count, never files picard writes itself. Uncommitted changes are a hard fail on `develop` and are allowed, warned and recorded on a feature branch — see *Code state* below |
| 3 | Database State | Check if there is a change to any cdmDatabaseSchema in the `config.yml` means using a different data cut |
| 4a | Environment: Lock | Check for a lock file |
| 4b | Environment: Packages | Every package referenced by `library()`/`require()`/`pkg::` in `analysis/tasks` and `analysis/src` is installed. A synced `renv.lock` does not mean loadable here |
| 4c | Environment: Drivers | A JDBC driver is available for each config block's `dbms` (`DATABASECONNECTOR_JAR_FOLDER`). Invisible to renv, fatal at connect time |
| 5a | Database Configuration: Config | Ensure there is a `config.yml` file with required fields |
| 5b | Database Configuration: Config Blocks | The config file has properly formatted blocks needed for connection |
| 5c | Database Configuration: Credentials | Connection credentials resolve from `secrets.yml` |
| 5d | Database Configuration: Connection | Test if connectivity is possible |
| 5e | Database Configuration: Access | Test read and write access to schemas |
| 6 | Structure | The repo is picard with all necessary folders and files |
| 7a | Inputs: Manifests | The repo has a cohort and concept set manifest. Further checks in step 2 |
| 7b | Inputs: Builders present | At least one builder script exists. Empty `R/` folders mean nothing will be registered, so step 2 would hand step 3 an empty manifest and every task expecting a cohort table would fail later, further from the cause |
| 7c | Inputs: Contracts | Every builder declares a contract picard knows. A script with a missing or misspelled contract is worse than one that errors — it is silently skipped, or runs in the wrong phase. The header only, never the body: a `caprCohort` script that contains no Capr object declares a valid contract and fails in step 2 |
| 8a | Tasks: Files | Ensure that task files exist and are executable |
| 8b | Tasks: Indices | Ensures there are no duplicate indices or gaps, and the sort order is correct |
| 8c | Tasks: Source | Ensure that task file dependencies are loadable |
| 8d | Tasks: Change detection | Check if task files have changed |
| 8e | Tasks: Parse | Glue-substitute the placeholders with dummy values, then parse each task file. Parse only, never eval — catches a syntax error in task 07 before task 01 runs |
| 8f | Tasks: Input change | Check if the manifest hash has changed, if so rerun all tasks |
| 9a | Results: Unique | Check no collision of `exec/results` |
| 9b | Results: Pretty scripts | If `dissemination/pretty/` holds files, each is loadable the same way a task is (parse, never eval) and its `source()` paths resolve. Skipped when the folder is empty |
| 9c | Results: Writability | `exec/results`, `exec/logs` and `dissemination/export` are writable, and free disk space is above a floor |


The function `checkStudyState()` will return a list with the results of the checks.

#### Code state

Check 2 protects one claim: the commit recorded in `pipelineProvenance.yml` is the code that produced the results. That claim matters when results leave the analyst — a release on `develop` is tagged, shipped, and reached `develop` through a reviewed pull request. It does not matter on a feature branch, where picard never commits the export, the export cannot be merged, and rerun decisions already rest on file hashes rather than commits. Requiring a clean tree everywhere meant every fix-and-rerun cycle needed a commit first, which is the pressure that produced test mode and the `ignoreUncommittedPaths` workaround. So the check is scoped two ways.

**By path: only authored code counts.** Picard owns the list, so it is the same in every repo and needs no configuration.

| Counted — authored by the analyst | Never counted — written by picard |
|---|---|
| `analysis/` | `inputs/cohorts/cohortManifest.sqlite`, `inputs/conceptSets/conceptSetManifest.sqlite` |
| `inputs/*/R/`, including `src/` | definition files the builders write: `inputs/cohorts/{json,sql,derived}/`, `inputs/conceptSets/json/` |
| `inputs/*/*Load.csv` | `dissemination/export/` |
| `dissemination/pretty/` | publish sources regenerated by step 5 |
| `main.R`, `config.yml`, `study.yml`, `renv.lock`, `egp.md` | `NEWS.md`, `README.md` (written and committed by step 6) |

The right-hand column is produced *from* the left-hand one — the manifests and definition files by step 2, the export by step 4 — so counting it would fail a run on files picard itself had just written. Step 2 updates the manifest without committing it, and under the old rule that alone failed the next run's pre-flight.

**By branch: strict only where a release is cut.**

| | feature branch | `develop` |
|---|---|---|
| uncommitted authored code | allowed — warned and recorded | hard fail |
| rerun decisions | file hashes | file hashes |

On `develop` the rule is unchanged: code arrives through a pull request, and uncommitted code there would ship unreviewed inside a tagged release whose tag points at code that did not produce it. On a feature branch the run proceeds, and the check records what it saw instead of blocking — `HEAD`, a `dirty` flag, and each uncommitted authored file with its hash — in the ledger and in `pipelineProvenance.yml`, so a result from uncommitted code is distinguishable from one from a clean commit. Rerun decisions are unaffected either way: a fixed task file has a new hash and reruns whether or not it has been committed.

This is the convention most pipeline tools follow. Kedro, Sacred and MLflow record the commit and a dirty flag rather than refusing to run, and a clean tree is enforced on the release path — CI checking out a commit, nf-core running a tagged revision — rather than during development.

#### Task Tracking

In the refactor of pipeline execution, task tracking is predominantly handled at step 1 during the pre-flight checks (where as before it was not handled until step 3). The pre-flight checks already checks on the code state, environment and elements of the task files themselves (ie is the file correct, are dependencies load-able and have changes occurred). The missing component for a task to rerun is checking on whether the manifests have changed. In step 2, we check the state of the manifest to see if anything has changed. If the hashes differ then that indicates that the tasks should be rerun. Now step 3 will only record the task execution to the log.

**Task tracking splits into a plan and a record.** The plan is computed upstream and frozen; step 3 only writes rows.

| step | what it does to the plan |
|---|---|
| 1 — pre-flight | **Initializes it.** Load the ledger; hash every task file; resolve and hash the dependency closure; hash `renv.lock`; inventory which `exec/results/{db}/{namespace}/{task}/` folders actually hold output; read prior statuses; apply `forceRerun`. Each (config block, task) resolves to `run`, `forced`, or `pending-inputs` |
| 2 — source input builders | **Seals it.** Builders run, the manifests reconcile, both are hashed. A hash differing from the ledger's turns every `pending-inputs` into `run`; a match turns it into `skip`. Plan frozen, printed |
| 3 — execute pipeline | **Consumes it.** No decision of its own. `execute_task()` loses `checkStatus` and `shouldRerunTask()` and keeps only `recordTaskExecution()` |

The invariant worth more than the relocation itself: **step 3 decides nothing.** That is what makes "which tasks will run" a question with an answer before anything expensive starts, and it is what makes the plan printable in the pre-flight checklist.

Three decisions make the freeze possible:

1. **The version bump moves to `promoteRelease()` (step 6).** `execute_pipeline()` stops incrementing. The version is therefore stable across reruns within a branch, so ledger lookups keyed on it actually match a prior row and a skip becomes reachable in production. `pipeline_namespace` stays in the identity key — it is the namespace that keeps separate runs from reusing each other's state — it simply stops changing underneath every run.
2. **A `databaseId` column on the cohort manifest.** Database-specificity becomes *data* — each row still corresponds to one file, and a row that does not apply to the database being run is skipped at generation. The manifest therefore no longer mutates per database run, which is what lets step 2 be a single fixed point rather than N of them. The current per-block `buildStudyInputs(projectPath, configBlock, pipelineVersion)` call inside the config-block loop goes away.
3. **A per-block digest over the applicable rows.** Rerun decisions need a quantity that moves when *this* database's inputs change and stays put when another's do. One digest over the whole manifest fails that: editing an Optum-only cohort would move it and rerun every task on CPRD. So the manifest's own hash is not what gates a rerun — a derived quantity is. Three hashes exist, at three levels, and it is worth keeping them apart:

    - **Row.** Each manifest row already carries a content hash of its `json` or `sql` file. This is what detects drift between the manifest and what is on disk, and it is unchanged by any of this.
    - **Block.** `cohortRowsHash` is a roll-up over the *row* hashes that apply to one config block — the rows with a null `databaseId`, which apply everywhere, together with the rows carrying that block's id. The rows are ordered deterministically before rolling up, so adding a cohort for another database does not move this block's value. This is the quantity that gates reruns.

    All N block digests come from one pass at the end of step 2, so nothing is hashed twice and the plan still freezes in one place. The ledger needs no new column either: `config_block` is already in the identity key, so the column holding a per-block value is what it arguably always meant. It is renamed `cohort_rows_hash` to match the `cohortRowsHash` the provenance file records, since the two are the same quantity and a second name for it would read as a second quantity.

### Step 2: Build Study Inputs

Next, we need to establish and verify the input manifest for the pipeline. These are the cohortManifest.sqlite and conceptSetManifest.sqlite files and accompanying json and sql files in the inputs folder. The manifests are established by a series of R scripts that build the manifests. While the manifest is the object that enters the pipeline, the R scripts serve as the source of truth for how the manifest is built. The manifest should never be edited by hand and built using the manifest API to register cohorts and concept sets. Therefore the step `buildStudyInputs()` is integral for ensuring that the manifest is ready to hand off to the execution phase of the pipeline. The `buildStudyInputs()` abide by the following inputs. 

| # | Principle |
|---|---|
| P1 | **The builder scripts are the source of truth.** The manifest is produced from them, never edited by hand. |
| P2 | **Bootstrap.** If there is no manifest, create it, then run the builders. |
| P3 | **Reconcile, don't rebuild.** If a manifest exists, step 2 verifies and reconciles it using the existing sync and upsert behavior: a definition in the repo but not in the manifest is added; one in the manifest but not in the repo is marked stale; one in both is skipped. |
| P4 | **Seal.** When step 2 finishes, the manifest is locked and handed to step 3. Nothing changes it after that. |
| P5 | **No commit.** Step 2 never runs git. |
| P6 | **No comparison with the committed manifest.** The builders reproduce the manifest, so the committed copy doesn't need to be checked. |

The function `buildStudyInputs()` evaluates the R scripts and records any changes to the manifest that have occurred since the last commit.

**The resolution is that step 2 is its own step and can commit.** Verify becomes **reconcile**:

```
step 2:
  1. hash both manifests                     ← the state the repo claims
  2. source the six builders
  3. hash both manifests again               ← the state the code produces
  4. if changed: commit the manifest change  ← the stable point of the run
  5. hand a frozen manifest to step 3
```

**Why freezing matters.** Builder scripts are ordinary code and they change between commits — a concept set gets a new code, an ATLAS cohort is re-imported, a derived definition is adjusted. Execution cannot tolerate that happening underneath it. If the manifest moved partway through step 3, the cohorts generated for the first database would answer to one definition and those for the second to another, and nothing in the results would say so. So step 2 exists to make the inputs a *fixed point*: it runs the builders, reconciles whatever they produced against what the repo claimed, commits the difference if there is one, and only then hands over. After step 2 returns, the manifest does not move for the rest of the run.

This is also why the commit belongs here rather than at the end. The manifest change is part of the run's provenance — the results are attributable to *these* definitions — and a commit at step 2 is what makes that attributable at all. A run whose inputs were never committed cannot say which definitions produced it.

**How the builders are evaluated.** `buildStudyInputs()` sources the builder scripts the same way `execute_task()` handles a task file: read the lines, parse the expressions, then evaluate them. Parsing before evaluating means a syntax error in the last builder is caught before the first one runs, rather than halfway through populating a manifest.

Evaluation happens in a dedicated **input builder environment**, not in the global environment. A builder script that assigns a variable, loads a package or defines a helper leaves nothing behind in the analyst's session, and two builders cannot quietly depend on each other through a shared global. It also means the environment is disposable: whatever a builder created is gone when step 2 returns, and the only thing that persists is what it wrote to the manifest.

**What the builders are, and how they are ordered.** A builder script declares the contract it fulfils, and there are six: concept sets from ATLAS or Capr, cohorts from ATLAS, Capr or hand-written SQL, and derived cohorts. The contract is what picard knows how to validate, and it is also what orders the run — the six are themselves ordered, so a script inherits its phase from the contract it claims rather than from its name or its position in a folder. Concept sets are registered before the cohorts that reference them and derived cohorts after their parents, and an analyst cannot get that wrong because they never state it.

A study may have any number of scripts per contract, or none. Scripts sharing a contract run in alphabetical order, which makes the sequence deterministic — manifest ids are assigned as one more than the highest, so registration order decides which definition gets which id, and a stable order is cheaper to guarantee than to explain. Ordering within a contract matters only for derived cohorts, and rarely even there, since the extension package that builds them registers its batch in one call with its own graph already sorted.

This is why ordering is a stronger guarantee than it was. It used to rest on sorting file basenames, which made the sequence the whole run depends on incidental to how someone happened to name a file. Now the authority is the contract registry, which picard owns, and alphabetical order is demoted to a tiebreaker inside a phase where it carries no meaning.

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
- sourcing of `pretty/` files these are optional files that perform additional post-processing tasks following the merge. Note the `pretty/` folder only holds R scripts.
- `pipelineProvenance.yml`, the provenance record of the run (see below)
- meta information about the pipeline run (manifest info, database info)
- a schema review csv that lists all fields and structure for task files in the export


#### Provenance: `pipelineProvenance.yml`, and what `NEWS.md` says instead

Provenance has two audiences and therefore two artifacts, with one source of truth between them.

`pipelineProvenance.yml` is written by step 4 into `dissemination/export/`, and it is a **snapshot**: absolute values, complete, no history. It answers *what exactly produced this?* `NEWS.md` is written at step 6 and is a **diff**: what changed since the last release, and why. It answers *what changed?* Both will mention the CDM cut, and that is not redundant — the provenance file states `omop_202610` as a fact, NEWS says "re-run on the 202610 cut" as the reason this release exists.

The rule that keeps them honest is that **no fact is authored twice.** Where a value appears in both, step 6 generates the NEWS provenance stanza from the provenance file rather than the analyst typing it; the analyst writes the prose around it. A hand-typed schema name in NEWS that disagrees with the one the run actually used is worse than no note at all.

It **replaces `qc_processMeta.csv`**. That file is the same idea in a shape that cannot express per-database nesting — it can hold `databaseCount: 2` but not which cut each of those two databases was read from. Provenance is also not a quality check, so it loses the `qc_` prefix: it is the record, not a test of the record.

Its shape follows the provenance quadruple — code state, environment, inputs, data:

```yaml
picard: 1.0.0
generated: 2026-12-10T14:22:05Z

study:
  projectName: my_study
  version: 1.2.0
  tag: v1.2.0
  branch: release/1.2.0
  commit: 9f3c1ab
  dirty: false                   # always false on develop; a feature run lists its uncommitted files

environment:
  rVersion: 4.4.1
  renvLockHash: 3b9f...

inputs:                          # the whole manifest — the fixed point step 2 sealed
  cohortManifestHash: a41c...
  conceptSetManifestHash: 77de...
  cohortCount: 14
  conceptSetCount: 9

databases:                       # one entry per config block
  - configBlock: omop_a
    databaseName: omop_a
    databaseLabel: OMOP DB A
    dbms: snowflake
    cdmDatabaseSchema: omop_202610     # the cut
    cohortTable: my_study_cohorts
    namespace: 1_2_0
    cohortRowsHash: 9b22...            # digest of the rows applying to this block:
                                       # null databaseId (global) + this block's id
    tasks:
      - name: 01_cohort_counts
        status: run
        files: 2
      - name: 02_baseline
        status: skipped
        inheritedFrom: 1.1.0

files:                           # merged result files only
  - path: cohort_counts.csv
    sha256: 5c1e...
  - path: baseline_characteristics.csv
    sha256: e907...
```

The `files:` block hashes the **merged result files only** — not the reference, QC or provenance files, which carry timestamps by construction and would change on every run regardless of the data. It cannot hash itself, so it records every merged file but is the one file in the export that nothing verifies. Because hashes can only be taken once every file is final, writing it is the **last** action of step 4, after `importAndBind()` and after the `pretty` scripts have formatted the product in place.

The hashes exist to make step 6's release-integrity check real: without them, "the export matches what step 4 produced" is an assertion rather than a test. `export/` is a committed folder an analyst can edit, and nothing else distinguishes a file picard wrote from one that was opened and corrected by hand. They also answer the question a new data cut raises — whether re-running on `omop_202610` changed anything — by comparison rather than by reading a diff of merged CSVs.

> **Open question.** What does step 6 do when a hash does not match? A hard exit is right for a release lane: the export no longer corresponds to any run, so the release would be unprovenanced. But it blocks an analyst who legitimately hand-patched a value, and tells them to re-run step 4 instead — which is arguably the correct outcome and should be chosen deliberately rather than discovered. The alternative, warning and proceeding, makes the provenance file advisory, and an advisory provenance record is not one.

**One manifest, N digests.** There is a single cohort manifest for the whole study — database-specificity is a `databaseId` column on each row, which is what lets step 2 be one fixed point rather than N of them. What varies by database is the *digest*, not the file: a block's hash is taken over the rows with a null `databaseId` together with the rows carrying that block's id, so editing an Optum-only cohort does not rerun every task on CPRD. All N digests come from one pass at the end of step 2, so there is no rehashing — just N subset hashes instead of one total. The provenance file records both: `inputs.cohortManifestHash` is the whole file as step 2 sealed it, and each block's `cohortRowsHash` is the slice that actually governed its run.

Three properties that shape buys. **Per-database nesting is the point** — the cut, the cohort table, the namespace and the manifest hash all vary by block, which is exactly what a flat row cannot carry. **`status` and `inheritedFrom` make skips auditable**: a release contains results for tasks that did not run in it, and the provenance file says which earlier release produced them, so the question the ledger answers inside the repo has an answer outside it too. **It travels with the export**, so a partner who receives only `dissemination/export/` still holds the full provenance — which is why it lives there rather than at the root beside `NEWS.md`.

**Additional Notes**

- The `dissemination/export` folder is a commited folder in the picard repo that is overwritten per pipeline run.
- Post-processing can occur on any branch (except main since it is read only). On a feature branch (not develop) the export folder is overwritten. It can be commited but this is an analyst act. If the pipeline were run on the develop branch it overwrites the results and it will be commited via step 6 the release.
- **Old way:** - before we required that a study hub be built at the end of pipeline run but this is no longer the case. Instead publishing results are now optional via `prepareForPublish()` which creates an analysts determined aesthetic layer to the results (i.e quarto, streamlit, shiny, power point, or excel book). Organizations may choose to require a publish step because it can make qc of results easier; for example a quarto study hub is built to review results from the pipeline run.
- Step 4 is the terminus because it is the point where the data is consumable. Decision not to rely on aesthetic layers so that a pipeline does not re-run because of a rendering issue.

### Step 5: Prepare for Publish

Step 5 is optional and it is the only step that is not about correctness. The pipeline is finished at step 4 — the export is the data product, and it is consumable as it stands. Step 5 is the aesthetic layer on top of it: how that product is *presented*, whether as a Quarto site, a Shiny app, an Excel workbook or a slide deck. Nothing downstream depends on it, which is deliberate, because a release should never be blocked or re-run over a rendering problem.

A study declares which publish types it wants, and each type gets its own folder under `dissemination/publish/` with its sources separated from its build output, so gitignoring build output is one rule rather than one rule per target. Each type also has structural requirements picard can check and scaffold: a Quarto target needs a `_quarto.yml` and a set of `.qmd` files in the shape the study hub already uses, a workbook needs its sheet-building scripts, a deck needs its layout. `makePublishTarget()` initializes that structure, and step 5 verifies it is intact before running anything.

**What picard supplies, and what the analyst supplies.** Picard brings the scaffolding and the checks. The analyst brings the code that turns an export into something worth looking at — which tables become which figures, how a result is labeled, what belongs on a slide. That division is unavoidable: the aesthetic layer is study-specific in a way the merge is not, and picard cannot guess the presentation a given study wants. Expect to write the formatting; expect picard to have set the folder up and to tell you when something required is missing.

Both `pretty` and a publish target's `R/` hold analyst-written formatting code, and the line between them is whether the change belongs in the data product: `pretty/` runs inside step 4 and shapes what the export *is*, so every consumer gets it, while a target's scripts run in step 5 and shape only how one presentation reads. A column rounded to two decimals because that is the reported precision is `pretty`; the same column rendered as a bar chart is the Quarto target's.

Step 5 reads the export and never writes to it. That matters more than it sounds: `pipelineProvenance.yml` hashes the merged result files at the end of step 4, so anything step 5 changed inside `export/` would make those hashes stale and the step 6 integrity check fail. Formatting output belongs under the publish target, not back in the data product.

This step is the least developed part of v1 and is expected to grow. Steps 1 through 4 and step 6 are what v1 is about — they decide whether a run is correct, reproducible and releasable. Step 5 decides whether it is pleasant to read, which is worth doing well but not worth holding the release tier for. Organizations that want a presentation layer required can make it required for themselves; picard's position is that it stays optional, and that the set of publish types it understands will widen over time.

### Step 6: Promote Release

Step 6 is the only step with a branch precondition: it runs on `develop` and nowhere else. On a feature branch steps 1 through 5 are identical and step 6 simply does not run, so nothing about the analysis differs by branch — the branch decides one thing only, whether a release can be cut.

It is also the only step that commits the data product. Step 4 *writes* `dissemination/export/` on every branch; step 6 is what puts it in git under a version. That is why git can serve as the version store: `git show v1.2.0:dissemination/export/...` retrieves a past release, and the tag step 6 creates is the handle that makes it reachable.

```
       cut            commit              tag           open
develop ──► release/1.2.0 ──► export + NEWS ──► v1.2.0 ──► PR ──► main
   ▲                           + study.yml                         (read-only)
   │
   └──────────── on.exit: back to develop, success or failure ─────
```

The step in order:

1. **Verify the release can be cut** — on `develop`, the export present and matching what step 4 produced, nothing hand-edited since. This is a release-integrity check rather than a QC pass; the QC of the results themselves happened in step 4, and step 5 is where a human reviews them.
2. **Cut `release/x.y.z` from `develop`.**
3. **Bump the version** in `study.yml`, before the commit rather than after it, so the version the release claims is the version the release contains.
4. **Update `NEWS.md`** with the changes in this release and a summary of the run's provenance — the code state, the environment, the inputs, and the CDM cut each database was read from. A new cut is a new release, so which cut produced these results belongs in the release notes.
5. **Commit** the export, `NEWS.md`, `README.md` and `study.yml` to the release branch. `pipelineProvenance.yml` is already inside the export.
6. **Tag** the commit `v{version}`.
7. **Open a draft PR** from the release branch into `main`.
8. **Return to `develop`** via `on.exit`, on every exit path, success or failure.

The whole sequence is wrapped so that a failure anywhere leaves the analyst back on `develop` rather than stranded on a half-built release branch.

## Manifests Overview

### What a manifest is

A manifest is one idea kept in three places at once:

```
   R6 object (in memory)        SQLite table              files on disk
   ─────────────────────        ────────────              ─────────────
   private$.manifest            cohort_manifest           inputs/cohorts/json/*.json
   = list of CohortDef          one row per file          inputs/cohorts/sql/*.sql
```

The **file** is the definition — a CIRCE JSON or a SQL query that describes who belongs to a cohort, or which concepts belong to a set. The **row** is metadata *about* that file: its label, its category, its tags, where it lives, and a hash of its contents. The **R6 object** is a working copy of those rows, loaded when the manifest is opened.

Four properties hold the three layers together.

- **One row for one file.** The row never contains the definition, only a description of it and a hash by which drift can be detected. `syncManifest()` is the reconciler that brings the three layers back into agreement when a file is edited, moved or deleted outside picard.
- **One manifest for the whole study.** A single SQLite file per input kind, covering every database. Database-specificity is a column on the row, not a separate manifest.
- **Labels are unique.** The label is the analyst's key — the name they use to refer to a cohort — and uniqueness is enforced both by a partial index in SQLite and by validators in R. Registering an entry is an upsert keyed on label.
- **The R6 object is a cache, not the source of truth.** SQLite is. Every method opens a short-lived connection and closes it, and every method that changes a row refreshes the in-memory copy before returning, so the object and the database cannot disagree about what the manifest holds.

Entries are never deleted outright. A row moves through a status lifecycle, so the manifest records history rather than overwriting it:

```
  (insert) ──> active ──────────────────────────────> deleted ──> purged
                 ▲  │                                   ▲
                 │  │ definition changed                │ file vanished (syncManifest)
                 │  ▼                                   │ deleteCohort()
                 └─ stale ──(regenerated in database)────┘
```

A `stale` row is still registered — it owns its label and file path and is still a valid reference — it simply no longer matches what was built in the database. `purged` means the row's artifacts have been cleaned out of the database as well.

### Cohorts and concept sets

Both manifests are the same mechanism with the same storage pattern, the same label rules and the same lifecycle. They differ in what their contents *do*, and the differences are deliberate rather than gaps.

A cohort is **instantiated in the database**: its definition becomes SQL, the SQL is run, and the result is a roster of people and date ranges in a cohort table. So `CohortManifest` owns everything to do with that artifact — creating cohort tables, generating cohorts into them, retrieving counts, detecting when a definition has drifted from what was built. It also carries a derived tier, where a cohort is defined in terms of other cohorts, which means its rows can depend on one another and generation has an order.

A concept set is **a list of vocabulary concepts**. Nothing is built in the database, so `ConceptSetManifest` has no generation, no cohort table and no `stale` tier: a concept set is either registered or it is not. What it has instead is vocabulary tooling with no cohort counterpart — combining sets, and extracting source or included codes from the vocabulary.

### Structure

`cohort_manifest`:

| Column | Notes |
|---|---|
| `id` | primary key, assigned once and never reused |
| `label` | the analyst's key; unique among registered rows |
| `display_name` | human-readable name for reports and exports |
| `category` | free text grouping |
| `tags` | JSON object of `name: value` pairs |
| `database_id` | which databases the cohort applies to; a list, empty meaning all of them |
| `file_path` | repo-root-relative, unique among registered rows |
| `hash` | hash of the file's contents, for drift detection |
| `source_type` | where the definition came from |
| `cohort_type` | what kind of cohort it is, including derived kinds |
| `depends_on` | parent ids, for a derived cohort |
| `dependency_rule` | the parameters by which it was derived |
| `status` | `active`, `stale`, `deleted` or `purged` |
| `created_at`, `updated_at`, `deleted_at` | |

`concept_set_manifest` is the same table without the cohort-only columns — no `source_type`, `cohort_type`, `depends_on` or `dependency_rule`, and no `stale` status:

| Column | Notes |
|---|---|
| `id`, `label`, `display_name`, `category`, `tags` | as above |
| `database_id` | as above |
| `file_path`, `hash` | as above |
| `status` | `active`, `deleted` or `purged` |
| `created_at`, `updated_at`, `deleted_at` | |

`display_name` and `database_id` are new in v1. `display_name` separates the key the analyst types from the name a reader of the data product sees, so a label can stay short and stable while the published name is readable. `database_id` is what makes one manifest serve every database: a row that does not apply to the database being run is skipped rather than requiring a manifest of its own, which is what allows step 2 to be a single fixed point for the whole run.

### The methods that matter

Grouped by what they are for, rather than by class — most have a counterpart in both manifests.

Most methods exist on both classes under a type-specific name — `addCohortTag()` and `addConceptSetTag()` are one member, read twice. The **scope** column marks the exceptions.

| Job | Methods | Scope |
|---|---|---|
| **Register an entry** | `addAtlasCohort()` / `addAtlasConceptSet()`, `addCaprCohort()` / `addCaprConceptSet()`, `importAtlasCohorts()` / `importAtlasConceptSets()` | both |
| | `addSqlCohort()`, `addCirceCohort()` | cohorts |
| | `addConceptSetFile()` | concept sets |
| **Reconcile the three layers** | `syncManifest()`, `validateManifest()`, `reloadFromDb()`, `getManifestHash()` | both |
| **Query the database** | `query*ByLabel()`, `query*ByTag()`, `query*ByCategory()`, `query*ByIds()`, `tabulateManifest()` | both |
| **Read the loaded copy** | `getManifest()`, `get*ById()`, `nCohorts()` / `nConceptSets()` | both |
| **Maintain tags** | `add*Tag()`, `update*Tags()`, `renameTagKey()`, `bulkModifyTagValue()`, `listAllUniqueTags()` | both |
| **Retire an entry** | `deleteCohort()` / `deleteConceptSet()` | both |
| | `cleanCohortTable()`, which purges the database artifacts and flips `deleted` to `purged` | cohorts |
| **Report** | `print()`, `statusReport()`, `getManifestStatus()`, `viewManifest()` | both |
| **Keep ATLAS entries current** | `checkAtlasCohorts()` / `checkAtlasConceptSets()`, `updateAtlasCohorts()` / `updateAtlasConceptSets()` | both |
| **Build cohorts in the database** | `createCohortTable()`, `executeCohortGeneration()`, `retrieveCohortCounts()`, `checkCohortTables()`, `dropCohortTables()` | cohorts |
| **Vocabulary work** | `combineConceptSets()`, `extractSourceCodes()`, `extractIncludedCodes()`, `grabConceptInfoFromSet()` | concept sets |

The cohort-only and concept-set-only rows are the two differences described above, in method form: nothing is generated into a database for a concept set, and a concept set has no CIRCE or SQL source route, while vocabulary tooling has no cohort counterpart. Everything else is deliberately symmetric, and the symmetry is enforced by a test rather than left to habit.

The split between *query the database* and *read the loaded copy* is worth noticing, because it is the one place the cache shows through: a query goes to SQLite and sees everything, while a read answers from the loaded rows. They agree because every write refreshes the copy.

Derived-cohort construction is moving out of picard into a package of its own. The manifest keeps the columns that record a dependency, so a derived cohort registered from outside is still a first-class row, but building one is no longer picard's job.

## Major API changes for V1

Numbered for reference, not priority — the items are independent of one another.

**1. Drop the Ulysses vocabulary.** 

Ulysses was the inspiration for picard but is no longer supported, and borrowed outside terms make the API harder to learn. `UlyssesStudy` → `StudyRepo` (`R/Ulysses.R` → `R/StudyRepo.R`), `initUlyssesRepo()` → `initStudyRepo()`, `git_remote_ulysses()` → `git_remote_study()`, and "Ulysses repo" → "study repo" throughout the vignettes and `inst/agent/` templates. Nothing Ulysses-named is a file or folder that validation looks for, so existing generated repos keep working — only their copied-in prose goes stale.

**2. Remove the test-mode shadow.** 

`testStudyPipeline()` and `runTestPostProcessing()` are deleted, along with the `skipInputBuilders` flag. Test mode existed as a parallel universe — its own cohort tables, result folders, version namespace, branch rules and cache behavior, two public wrappers over one `execute_pipeline()` — because the real run was not safe to re-enter. Namespacing provides the same isolation without the parallel universe: no mode flag, no duplicate functions, and a run that can be repeated.

**3. `pipelineVersion` → `pipelineNamespace`.** 

Separates two ideas the old name conflated: the study's release version, and the isolation key for cohort tables and result folders. The namespace never affects the release version, which is bumped only by `promoteRelease()`. It always fills the same two slots — a suffix on the cohort table, and the namespace folder in `exec/results/{db}/{namespace}/{taskName}/` — so nothing downstream has to ask which kind of value it received. Every namespace value is snake_cased by one rule, whether it came from a branch name or a version. Only the default varies, and the user can always set it explicitly on any branch. On `develop` there is no default: **null is the production namespace**, so no suffix is added, the run writes to the primary cohort table named in the config block, and the results land in `exec/results/{db}/1_2_0/{taskName}/`. On a feature branch the default is the branch name in snake_case, so isolation on a shared `workDatabaseSchema` cannot be forgotten. (`main` needs no rule — it is read-only and never runs a pipeline.) Null applies at the API surface only: `task_run_history.csv` records the version cut in its `pipeline_namespace` column rather than a null, both so the identity key never holds an `NA` that no comparison can match, and so the ledger says which release a skipped task inherited its result from. The ledger renames its column accordingly: `pipeline_version` becomes `pipeline_namespace`, since that is what it always held.

**4. `execStudyPipeline()` → `executeStudyTasks()`.** 

"Pipeline" is reserved for the whole six-step process, so no single step may claim it. Step 3 generates cohorts and runs tasks; cohort generation is a prerequisite of task execution rather than a peer of it, so it belongs inside the step rather than in its name.

**5. `sourceInputBuilders()` → `buildStudyInputs()`.** 

Names the outcome rather than the mechanism, matching `runPostProcessing()`. Step 2 sources the input builder scripts in dependency order to populate the cohort and concept set manifests that `executeStudyTasks()` consumes. "Inputs" rather than "manifests" keeps step 2 distinct from manifest management, which is a separate non-pipeline activity with its own documentation.

**6. `preFlightChecksForStudy()` → `checkStudyState()`.** 

Shorter, and it names the artifact the step owns — the state of the study repo — rather than the mechanism it uses to inspect it. "Pre-flight checks" is the activity, not the thing; it survives as informal prose. The name also reuses the "state" vocabulary already in `validateCodeState()`.

**7. `dbIds/configBlock` → `configBlocks` across steps 1–4.** 

One concept currently carries two names in adjacent steps: `execStudyPipeline(configBlock)` and `runPostProcessing(dbIds)` take the identical vector of `config.yml` block names. `configBlocks` is the accurate half of that pair, because the value is the name of a block in the config file. A block is not a database: two blocks can point at the same database with different schemas. `dbIds` also collides with a concept the export already has — post-processing writes a `databaseId` column into the data product, and a repo-local lookup key should not share a name with a published identifier merely because the two coincide today (see **P9** in the pipeline execution review). This now creates for example: `runPostProcessing(configBlocks)`

**8. `testStudyTask()` → `executeTaskFile(taskFile, configBlock)`.** 

One task file, one config block. With namespacing there is no test mode left for a `test*` prefix to name — running one task on a feature branch is the same execution as a full run, narrower in scope and using the same branch namespace — so the prefix would advertise a mode that no longer exists. The new name says what the function does, pairs with `makeTaskFile()` and `validateStudyTask()`, and collides with nothing. The word "test" therefore leaves the public API entirely.

**9. Study metadata moves out of `config.yml` into `study.yml`.** 

A picard repo now carries two YAML files with one subject each: `study.yml` for what the study *is*, `config.yml` for how to reach each database. The two have different lifecycles — `study.yml` is authored by hand and read by the generators, `config.yml` is written by functions and read by execution — and separating them frees metadata from the `default:` block, which existed only because the `config` package requires that structure for inheritance. `version` moves to the top level of `study.yml`, so the bump no longer depends on matching an indented line. `loadStudyMeta()` reads `study.yml`, and `validateConfigYaml()` splits into a metadata validator and a block validator.

**10. `makeStudyMeta()` loses three arguments.** 

`therapeuticArea` and `studyType` become tags rather than required arguments, and `studyLinks` and `studyDescription` are removed — nothing read them but the README, where prose belongs. Contributor entries carry `role` and `name` only; picard no longer records email, because a committed file puts an address in git history permanently.

**11. `updateBlock()` is new.** 

`addBlock()` already adds or replaces a whole block; `updateBlock()` changes a field within one. It exists because the common edit is routine rather than exceptional — a database cut rotates `omop_202604` to `omop_202610` on a schedule — and routing that through a function gives picard one place to validate the new schema, record that the data the study reads has changed, and prompt the release that change implies.

**12. Manifest methods drop the entity type from their names.**

The class already says whether it holds cohorts or concept sets, so naming the type again is a stutter: `cohortManifest$queryCohortsByIds()` says cohort twice. The rule has two halves — **drop the type where the verb reads without it, replace it with a generic object where the verb needs one.** So `queryCohortsByIds()` becomes `queryByIds()` and `addCohortTag()` becomes `addTag()`, while `checkAtlasCohorts()` becomes `checkAtlasDefinition()` rather than `checkAtlas()`, which would leave the reader asking what about ATLAS is being checked.

`Manifest` goes the same way where it stutters against the receiver: `tabulateManifest()` becomes `tabulate()`, `validateManifest()` becomes `validate()`, and `getManifestHash()` becomes `getHash()`. `nCohorts()` and `nConceptSets()` become `nRegistered()` — not `nRows()`, because the count has always been of registered entries rather than of every row in the table, and a count that silently included soft-deleted rows would be believed the moment it reached a report.

Two names survive deliberately. `getManifest()` keeps its word because it names what it returns rather than repeating its receiver, and entry retrieval becomes `getDefinition()`, which keeps a word the type names would have lost: what comes back is a `CohortDef` or a `ConceptSetDef`, not a bare row. Keeping `getManifest()` is load-bearing rather than incidental — it is what stops the all-entries accessor from becoming `getDefinitions()` and putting a one-character distinction next to `getDefinition()`, the hazard this naming pass exists to remove.

The one exception to dropping the type is the cohort table methods. `createCohortTable()`, `dropCohortTables()` and `cleanCohortTable()` keep the word, because there the noun is not the manifest's entity type but the name of a database object, `cohort_table`. Dropping it would make the method describe the wrong thing.

Beyond reading better, this removes a step the parity test needs today. That test normalizes type-specific names so `addCohortTag` and `addConceptSetTag` can be compared as one member; with the type gone they *are* one name, so the comparison is direct and the allowlist reduces to the genuine asymmetries — database generation and the CIRCE and SQL source routes on the cohort side, file registration and vocabulary tooling on the concept-set side.

This is the most invasive change in this list and it ships without a deprecation layer. These methods are called from the builder scripts inside every existing study repo, so moving to v1 means regenerating those scripts rather than migrating them.

**13. Derived-cohort builders leave picard.** 

Building a cohort out of other cohorts moves into a package of its own, which removes eleven methods from `CohortManifest`: `buildUnionCohort()`, `buildSubsetCohortTemporal()`, `buildComplementCohort()`, `buildCompositeCohort()`, `buildDemographicCohort()`, `buildStratifiedCohorts()`, `buildOPriorT()`, `buildTPriorO()`, `addDependentCustomCohort()`, `reviewDependentCohorts()` and `clearDerivedCohorts()`. The manifest keeps the columns that *record* a dependency — `depends_on`, `cohort_type`, `dependency_rule` — so a derived cohort registered from outside is still a first-class row that generation orders after its parents. What leaves is the construction, not the concept. After the manifest method renames this is the largest break in v1.

**14. `qc_processMeta.csv` is replaced by `pipelineProvenance.yml`.** 

The old file held the right idea in a shape that cannot express per-database nesting — it could record how many databases ran, but not which data cut each of them read from. The replacement is the run's full provenance record, and it loses the `qc_` prefix because provenance is the record rather than a test of it. Anything consuming the export by filename changes.

**15. Manifest columns change: `display_name`, `database_id`, and a renamed hash.** 

`display_name` separates the key an analyst types from the name a reader of the data product sees, so a label can stay short and stable while the published name reads well. `database_id` is what lets one manifest serve every database: a row that does not apply to the database being run is skipped rather than needing a manifest of its own, which is what allows step 2 to be a single fixed point for the whole run.

`cohort_manifest_hash` in `task_run_history.csv` becomes `cohort_rows_hash`, matching what the provenance file records. The value is a digest over the manifest rows that apply to one config block — the rows with no `database_id` together with the rows carrying that block's — rather than a hash of the manifest itself, which is a separate quantity that gates whether step 2 commits. Naming it for the manifest invited reading those two as one.

**16. The six builder scripts are no longer scaffolded, and `makeInputBuilder()` creates them instead.** 

`initStudyRepo()` stops writing `import_atlas_concept_set.R`, `import_capr_concept_set.R`, `import_atlas_cohort.R`, `import_capr_cohort.R`, `import_sql_cohort.R` and `build_dependent_cohorts.R`. Both `R/` folders start empty, and a study adds a builder when it needs one: `makeInputBuilder(type = "caprCohort", name = "exposures")`.

What was six fixed filenames becomes six **contracts** — `atlasConceptSet`, `caprConceptSet`, `atlasCohort`, `caprCohort`, `sqlCohort`, `derivedCohort` — declared in a script's header. The contract determines the folder, the phase the script runs in, and what picard validates, so the analyst states one thing rather than three. A study may have any number of scripts per contract or none at all, which means no empty ATLAS builder in a study with no ATLAS instance, and no single unmanageable file holding forty Capr cohorts.

The registry becomes the extension point. A new source route is a contract picard registers, not a filename that must be added to every repo — and the function validates `type` against that registry with `checkmate::assert_choice()`, the same shape `makePublishTarget()` already uses, so one function covers every contract and a seventh needs no new export.

Ordering is a stronger guarantee than it was. It used to rest on sorting file basenames, making the sequence the whole run depends on incidental to how a file was named; now a script inherits its phase from its contract, scripts sharing a contract run alphabetically, and a misnamed file cannot move a phase.

This breaks existing repos in the same way the manifest renames do — those six scripts exist in every study and their contents are study-specific, so moving to v1 means declaring a contract in each one rather than regenerating them.

**17. `dropExportFromBranch()` is new.** 

An analyst may commit the export on their own feature branch, but it can never be merged into `develop` — it would conflict with every other branch's copy of the same files and would land results `develop` never produced. A pull request into `develop` is therefore rejected when its diff touches `dissemination/export/`, which leaves a branch that has committed one unable to merge until the files are removed in a commit. `dropExportFromBranch()` does that: it removes `dissemination/export/` from the current branch and commits the removal, so the branch can merge. It is a convenience for a state the branching rules permit, not an endorsement of committing the export; the data product reaches git through `promoteRelease()` and nowhere else.

**18. `vocabDatabaseSchema` is removed from config blocks.** 

It was written into every generated `config.yml` but read by neither the validator nor `createExecutionSettingsFromConfig()`, so it documented a capability picard did not have.

**19. `ignoreUncommittedPaths` is removed, and the code-state check is scoped by path and branch.** 

Check 2 used to require a clean working tree on every branch, with `ignoreUncommittedPaths` in `study.yml` as the escape hatch. Picard now owns the list of authored paths, so files it writes itself — the manifests, builder-written definitions, the export — never fail the check, and the escape hatch has nothing left to do. Uncommitted authored code is a hard fail on `develop` and is allowed, warned and recorded on a feature branch. A `study.yml` that still sets the key gets a warning that it no longer has any effect.

---

# Draft ideas

## Draft: building study inputs

*Closer to settled than the other drafts, and the intended direction for step 2. Recorded here rather than rewriting Step 2, which still describes a step 2 that commits.*

Step 2 runs the builder scripts and hands step 3 a manifest that will not move for the rest of the run. The builders register cohorts and concept sets through the `add*()` functions, which upsert by label: a label that exists is updated in place, one that does not is inserted, and a definition that has not changed is left alone — no file write, no hash write, no `updated_at` bump. So step 2 does not rebuild the manifest. It amends the one already in the working copy, and the job is to record what changed.

| # | Principle |
|---|---|
| P1 | **Builders amend the existing manifest; they don't regenerate it.** The working-copy SQLite is the starting state, and the builders upsert into it by label with `stopIfExists = FALSE`. Because the manifest is amended rather than rebuilt, it is also the authority for IDs. |
| P2 | **Bootstrap is not a special case.** With no manifest, step 2 creates an empty one and the builders fill it. Same code path. |
| P3 | **Record what changed.** Step 2's output is the change set: rows added, definitions updated, metadata updated, cohorts cascaded to `stale`, rows deleted. An unchanged run produces an empty change set and a byte-identical SQLite file. |
| P4 | **Seal.** When step 2 finishes, the manifest is locked and handed to step 3. Nothing changes it after that. |
| P5 | **No commit.** Step 2 never runs git. |
| P6 | **`HEAD` is never a gate, only a report baseline.** Step 2 starts from the working copy and decides nothing by comparing against git `HEAD`. `HEAD`'s manifest is used only as the baseline for the change report. |
| P7 | **Idempotent.** Step 2 converges to the same manifest from any partial state, so a failure is repaired by fixing the builder and rerunning, not by rollback. |

**Two reconcilers, run in order.** The builders and `syncManifest()` each compare a different pair, and step 2 needs both:

```
builder scripts ──(upsert by label)──► rows + files      add / update
files on disk   ──(syncManifest)─────► rows              delete / rehash / report orphans
```

The builders run first, in contract order. `syncManifest()` runs after them, so a definition file edited or deleted outside the builders lands in the same change set. Neither ever registers a bare file: a file with no row is reported as an orphan, because a file alone does not carry what a row needs — label, category, tags, `cohort_type`, `depends_on`. `stale` keeps its existing meaning: a dependent whose own file did not change but whose parent did, so the checksum in the cohort table cannot see that it needs regenerating. A missing file leads to `deleted`, never `stale`.

**Idempotency, and why it replaces rollback.** Suppose the second of three builders fails:

```
builder A (atlas concept sets)   ✓  updated concept set 3: new file, new hash
builder B (capr cohorts)         ✗  error on line 40
builder C (sql cohorts)          –  never ran
```

The working copy is half-updated and step 3 never runs. Rolling back would be hard — builders write files and SQLite rows through many short-lived connections and may call ATLAS, so no single transaction covers them — and it would buy nothing, since the analyst's next action is to fix B and rerun, which redoes A's change anyway. A rerun instead finds concept set 3 already at its target hash and skips it, then runs B and C. The half-updated manifest was a valid point on the way to the right answer, so there is nothing to undo.

The code already guarantees most of this:

- **Upserts compare hashes.** Re-registering something already in its target state writes nothing: `updateCaprCohort()` returns early on a matching hash, and `update_cohort_def()` drops unchanged fields.
- **Write order is safe.** `updateCaprCohort()` copies the file first and updates the hash second. A crash between them leaves a stored hash that disagrees with the file, which the next run repairs. The reverse order would leave a new hash beside the old file, which would read as unchanged and never be repaired.
- **IDs are not duplicated.** A cohort inserted by the failed attempt is found by label on the rerun and updated in place.
- **`stale` persists.** Dependents cascaded by A's change keep that status through the failure, so step 3 still regenerates them.

Three things would break it. A builder whose output varies per run — a timestamp, a random seed, an unordered list — changes its hash every time and cascades its dependents to `stale` on every pipeline run, so **builders must be deterministic**. ATLAS is the exception by nature: its output depends on the server as well as the code, which converges to "current code plus current ATLAS" and is an argument for ATLAS updates staying explicit (`updateAtlasCohorts()`) rather than happening on every run. A builder left at `stopIfExists = TRUE` aborts on the rerun, because the label it registered now exists. And the change set must not be treated as the authority, which the next paragraph covers.

**Rerun decisions read state, not the change set.** Whether a task reruns is decided by comparing each config block's `cohortRowsHash` against the last value in the ledger. The ledger still holds the hash from before a failed attempt, so changes that attempt already applied still show as a difference and the affected tasks still rerun. The change set is a report.

**The change report.** Because an unchanged upsert writes nothing, the change set can be computed by diffing manifest rows on `id`: a new id is an addition, a changed `hash` a definition update, a changed `category`, `tags`, `label`, `display_name` or `database_id` a metadata update, a `status` move a stale cascade or a deletion. No instrumentation of the `add*()` functions is needed. The question is what to diff against:

| Report | Baseline | Use |
|---|---|---|
| This run | working copy at the start of step 2 | debugging a run |
| Since last commit | `HEAD`'s manifest, read with `git show` into a temp file | NEWS, provenance, PR descriptions |

The second is the one worth keeping. On `develop`, `HEAD`'s manifest is the one committed at the last release, so the diff is exactly "which inputs changed since the last release", which is what NEWS needs. It is also complete across failed attempts, since the baseline is the last commit rather than the start of this attempt, so nothing has to be persisted between runs. Check whether `gert` can read a blob at a revision before depending on it; the git CLI can.

**What the seal is.** Step 2 returns a sealed object holding both manifest hashes, the per-block `cohortRowsHash` digests and the frozen task plan. Step 3 re-hashes before generating each block and aborts if anything moved. Nothing in step 3 may write manifest rows.

**How this fits the relaxed code-state check.** Check 2 never counts the manifest SQLite files or the definition files the builders write, so step 2 leaving them uncommitted does not fail the next run's pre-flight. On `develop` the builders themselves must be committed, so the manifest is a deterministic function of committed code plus the previous manifest. On a feature branch an uncommitted builder is listed among the uncommitted files, so it is still recorded which builder code produced the manifest. Provenance therefore splits in two: code the analyst writes is covered by a commit (or the dirty record), and inputs picard generates are covered by content hashes in `pipelineProvenance.yml`. Neither needs the manifest committed before the run.

**What the current code and memo have to change.**

- Step 2 in the memo says step 2 commits, in the reconcile sketch and in the paragraph defending it. P5 removes both. The whole-manifest hash keeps a purpose — it is what the seal checks and what the provenance file records — but it no longer gates a commit.
- Check 7a requires a manifest to exist. P2 makes a missing one legal, so 7a becomes "if a manifest exists, its schema is valid".
- The builders run once per config block, inside step 3 (`sourceInputBuilderScripts()` inside the `execStudyPipeline()` loop). That breaks P4. The memo already removes the call; the `configBlock` and `pipelineVersion` arguments to `createInputBuilderEnv()` go with it, and builders become database-agnostic.
- `stopOnError = FALSE` lets step 2 finish with a partial manifest, which P4 cannot allow. The option goes.
- Builders are sourced into the global environment (`source(local = FALSE)`, plus `assign(..., globalenv())`). They move to a dedicated environment.
- Exactly six fixed-name scripts are required. Item 16 replaces that with contracts, and the two changes land together.

**Open against this direction:**

- **A definition removed from a builder keeps its row.** A builder only touches the labels it registers, so deleting a cohort from a Capr builder leaves its row `active` and still generated. Either removal stays explicit (`deleteCohort()`), or step 2 warns about registered rows no builder claimed during the run. The warning needs a run-scoped record of the labels the `add*()` calls saw, because an unchanged upsert writes nothing and is invisible to a before/after diff.
- **Who guarantees `stopIfExists = FALSE`.** Every builder runs on every pipeline run, so an `add*()` call left at the default `TRUE` fails the first rerun. Either `makeInputBuilder()` templates write `FALSE`, or step 2 sets it for the builders.
- **Who commits the manifest.** The code-state check treats it as generated output, but unlike the export it cannot be regenerated, because it holds the IDs. Two options:
    - *Feature branches commit it*, through `saveWork()`. The SQLite file is binary, so two branches that both ran step 2 conflict in their PRs into `develop` and git cannot merge them; and IDs collide, with each branch assigning the next id locally.
    - *`develop` owns it.* Feature branches never commit it and step 6 commits it at release, so IDs are assigned once, on `develop`, in contract order, and the release tag contains the IDs its results refer to. On a feature branch the manifest is a local working copy amended from `develop`'s; after merging `develop` in, the analyst discards the local manifest changes and reruns step 2, which P7 makes safe. The server-side check on PRs into `develop` can reject the SQLite files the way it rejects the export.

  Under the second option, the text definition files (`json/`, `sql/`, `derived/`) are better committed on feature branches: reviewers see the actual definition change in the PR, which matters for ATLAS, where the builder holds only an id and the JSON holds the definition, and text merges cleanly. The leaning is `develop` owning the SQLite file with definition files committed on feature branches. If the *results outside git* draft is adopted, step 6 commits no data, but it still has to commit the manifest for the IDs.

## Draft: generalizing step 6

*Not settled. Recorded here rather than rewriting Step 6, which still describes `promoteRelease()`.*

The current step 6 is named for the thing that only happens on `develop`, which makes `main.R` read as though its last line does nothing on a feature branch. It is not nothing: step 5 regenerates tracked files — `index.qmd`, `news.qmd` and `egp.qmd` are refreshed on every build and live in the publish target's *source* folder, which is committed — so after a feature-branch run there is real work to commit. What differs between branches is narrower than the name suggests.

**The function would be `closePipeline()` or `exitPipeline()`**, named for closing out a run rather than for the release that is one branch's version of doing so. It runs on every branch and `main.R` is identical everywhere.

**What it commits is a path list it owns, and the branch toggles one entry.**

| Path | When |
|---|---|
| `dissemination/publish/*/` | always — regenerated by step 5 |
| `study.yml`, `NEWS.md`, `README.md` | when the step itself changed them |
| `dissemination/export/` | **release only** |

On `develop` the export is in the list. On a feature branch it is not, which is what keeps it out of a pull request into `develop` where it would conflict with every other branch's copy of the same files. Nothing else about the commit differs by branch.

**The shape of the step:**

```
1  commit the owned paths              export included only on a release branch
2  develop only: cut release/x.y.z, bump the version, update NEWS, tag, open the PR
3  report anything dirty it did not own
4  develop only: on.exit back to develop
```

Steps 1 and 3 run everywhere; 2 and 4 are the release fork.

**It commits the path list, not everything dirty.** The two look identical until an analyst has edited something while the run was going — a task file, say. Committing that would attribute the results to code that did not produce them, which is a provenance violation, and it is worse on `develop`, where it would ship inside a tagged release. So anything dirty outside the owned paths is reported and never committed:

```
closePipeline()
#> ✔ Committed 3 files (publish sources) to feature/ml-new-outcome
#> ℹ No release is cut from a feature branch; dissemination/export/ is left uncommitted.
#> ! 1 file was modified during the run and was not committed:
#>   * analysis/tasks/03_baseline.R
```

On `develop` that last case is arguably an abort rather than a warning, since the release would otherwise claim a code state that is not the one that ran.

**Open against this direction:**

- The name hides the largest behavioural fork in picard. `promoteRelease()` in `main.R` tells a reader that this line may cut a tagged release and open a pull request into `main`; `closePipeline()` promises nothing in particular. The counter-argument is that the fork belongs to the branch rather than to the call, and the branching section already says so.
- If step 5 is optional and was not run, the publish sources are not dirty and the commit list on a feature branch is empty. An empty list should report "nothing to commit" rather than create an empty commit.
- The commit mechanics are shared with `saveWork()` and with step 2, but the three disagree on every policy axis — which branches are allowed, whether to prompt, which paths to stage, whether the export is permitted. That argues for one internal `commit_paths()` with three policy wrappers rather than one of them calling another, but the factoring is unsettled.
- Nothing yet owns per-run cleanup. `on.exit` back to `develop` lives in this step because this step cut the branch, but a cohort table lease or a connection teardown needs releasing whatever the branch and whichever step failed. That points at a wrapper around the six steps rather than at this step absorbing the role.

---

## Draft: results outside git

*Not settled. Recorded here rather than rewriting Step 4 or Step 6, which still describe a committed `dissemination/export/`.*

Today the data product is committed: step 4 writes `dissemination/export/`, step 6 commits it, and git is the version store. That works while the export is small, but the size of an export is not something picard controls, and anything committed stays in git history permanently. It is also the reason for most of the machinery around the export — the server-side check that stops it merging into `develop`, `dropExportFromBranch()`, and the branching rule that picard never commits it on a feature branch.

**The idea: git holds the record, a results store holds the data.** The only output picard commits is `pipelineProvenance.yml`. It is a few kilobytes of text, and it already carries everything needed to tie results to code: the commit, the environment, the input hashes, and a `sha256` for every merged result file. The data itself goes to a results store outside the repo, and the hashes connect the two.

```
git tag v1.2.0
   └─► commit 9f3c1ab
         └─► pipelineProvenance.yml          committed — the record
               ├─ commit, dirty, renvLockHash
               ├─ runId: 2026-12-11T14-22-05_9f3c1ab
               ├─ inputs: manifest hashes
               └─ files: sha256 per merged result file
                              │
                              ▼
   {resultsStore}/{projectName}/v1.2.0/     not in git — the data
     ├─ cohort_counts.csv
     ├─ baseline_characteristics.csv
     ├─ egp.md
     └─ pipelineProvenance.yml               the same file, travelling with the data
```

The link runs both ways. From the code: tag → commit → provenance file → hashes, and hashing the files in the store confirms they are the results of that run. From the data: the provenance file beside it names the commit, and checking that commit out recovers the code that produced it. Because the check is a hash comparison, it works on any copy — including one a partner received outside the repo entirely.

**What it needs.**

| Piece | Description |
|---|---|
| A results store | A location outside the repo — shared drive, S3, a results database. Declared as a reserved key in `study.yml`, which is the "save location for the data product" the `study.yml` section already anticipates |
| A run ID | Every run gets one, a timestamp plus the short SHA. It is written into the provenance file, the ledger rows and the store path, so even a feature-branch run that commits nothing can be traced to its results |
| A store layout | `{store}/{projectName}/v{version}/` for a release, `{store}/{projectName}/{namespace}/{runId}/` for a feature run |
| Write-once releases | A release folder that already exists is an error, never an overwrite. This is the guarantee git history used to give |
| Two copies of the provenance file | One committed in the repo, one beside the data in the store |
| `verifyResults(path)` | Hashes the files at a path and compares them with a provenance file. Step 6's integrity check becomes this function, and a partner can run it too |

**How the steps change.**

- **Step 4** merges into the store rather than into the repo. `importAndBind()` writes the merged files there, the `pretty/` scripts run against them in place, and writing the provenance file is still the last action — once into the store, once into the repo. `dissemination/export/` either goes away or becomes a gitignored local staging area.
- **Step 5** reads from the store. It already never writes to the data product, so nothing about its contract changes.
- **Step 6** commits `pipelineProvenance.yml` with `NEWS.md`, `README.md` and `study.yml`, and checks with `verifyResults()` that the store still holds exactly what step 4 produced. It no longer commits any data.

**What it removes.**

| Today | With a results store |
|---|---|
| `dissemination/export/` committed at release | Only `pipelineProvenance.yml` committed |
| Server-side check rejecting PRs into `develop` that touch `dissemination/export/` | Not needed — there is nothing in git to merge |
| `dropExportFromBranch()` (item 17) | Not needed |
| Git as the version store for results | Git stores the record; the store holds the data |
| `git show v1.2.0:dissemination/export/...` to retrieve a release | The tag's provenance file names the store path; `verifyResults()` confirms it |

**Precedent.** This is the DVC pattern — `dvc.lock` with content hashes in git, the data in a remote, `dvc status` to verify. Git LFS does the same with pointer files. orderly2 and MLflow both key run outputs to a run ID and record the git SHA beside them.

**Open against this direction:**

- The store becomes infrastructure picard depends on. Check 9c would have to test that the store is reachable and writable, and an S3-style store needs credentials, which belong in `secrets.yml` rather than `study.yml`.
- Losing the store loses the results. The provenance file still says exactly what they were, but recovering them means a rerun. Backup is the organization's responsibility, and the memo should say so rather than imply git still covers it.
- Where the committed provenance file lives in the repo — `dissemination/pipelineProvenance.yml`, overwritten per run with git history holding older ones, is the obvious place. Whether a feature branch commits it is the same question the export had, smaller: every branch rewrites the same file, so PRs into `develop` would conflict on it. Committing it only at release on `develop` keeps the existing rule.
- Feature runs accumulate in the store under their run IDs. Something has to own retention, or the store grows without bound.
- The data now leaves the repo boundary by design, which makes small-cell censoring (`minCellCount`, as OHDSI tools apply before export) more pressing rather than less. It is a separate decision, but it belongs before the merged files are written anywhere.
- The `closePipeline()` draft above assumes a committed export. Under this idea its path list loses `dissemination/export/` and gains the provenance file, which removes the one entry the branch toggles.
