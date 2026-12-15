# Picard Design Principles

Picard scaffolds and runs reproducible, pipeline-based real-world evidence studies. This memo is the design record for version 1 — what a study repo is, what a run does, and what changes from the current API. Decisions are recorded with the reasoning that produced them, so settled questions stay settled; what is genuinely unresolved is collected under *Open issues* at the end.

- **Repo structure** — the folders and files a picard study is made of
- **A pipeline run** — eight steps behind one call, `executeStudyPipeline()`
- **Manifests** — how cohort and concept set definitions are registered and kept in sync with the files they describe
- **API changes for v1** — twenty-three items, grouped by area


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
│   ├── cohorts/
│   │   ├── json/     ← circeCohort, atlasCohort, caprCohort
│   │   ├── sql/      ← sqlCohort
│   │   ├── derived/  ← derivedCohort
│   │   ├── R/        builder scripts, empty at init
│   │   ├── cohortManifest.sqlite        REQUIRED — scaffolded empty at init, never recreated by a run
│   │   └── cohortsLoad.csv                        ✦ (optional at runtime)
│   └── conceptSets/
│       ├── json/     ← circeConceptSet, atlasConceptSet, caprConceptSet
│       ├── R/        builder scripts, empty at init
│       ├── conceptSetManifest.sqlite    REQUIRED — scaffolded empty at init, never recreated by a run
│       └── conceptSetsLoad.csv                    ✦ (optional at runtime)
│
├── analysis/
│   ├── tasks/                   numbered, 5-section format
│   └── src/
│
├── exec/                        ← gitignored, no .gitkeep — local run output
│   ├── logs/
│   ├── results/{db}/{namespace}/{task}/
│   └── export/{namespace}/      the data product (D6) + egp.md snapshot
│
└── dissemination/
    ├── pipelineProvenance.yml   REQUIRED   committed — the record of the last run
    ├── export/      OPTIONAL   git store only — the last release's product, committed by step 7
    ├── pretty/      REQUIRED   scripts only — they format exec/export/ in place
    └── publish/
        ├── quarto/     OPTIONAL
        ├── deck/       OPTIONAL   pptx
        └── workbook/   OPTIONAL   xlsx
```

The `picard` repository is initalized by the `initStudyRepo()` method from the `StudyRepo` R6 class which provides the base settings of the picard study.

**Key Changes for V1**

- **`egp.md` at the root**: The egp is a document that outlines the methods and assumptions used in the pipeline in common language. The egp is now a peer of `README.md` and `NEWS.md`. The egp is authored and maintained by the analyst. During the post-processing step it is snapshoted into the export (`exec/export/`). If the repo has a quarto publish it is also copied into the quarto folder as a `.qmd` file.
- **Removal of unnecessary folders and files**: previously there were other folders in the picard repo that stored documents and extra files. They have been removed to focus on folders and files that are absolutely required.
- **Changes to dissemination folder**
  - **No version segment in the export path.** `export/merge/v{version}/` collapsed to `exec/export/{namespace}/`: one layer per namespace, because there is nothing to version in place — the export is local run output, and a release is identified by its provenance record rather than by a folder name.
  - **The export is local run output.** Step 4 writes the product to `exec/export/{namespace}/`, inside the already-gitignored `exec/`, and the only output that enters git by default is `dissemination/pipelineProvenance.yml` — the record of what the run produced, including a hash of every merged file. Step 7 ships the product to a results store. A study whose store *is* git is the one exception: step 7 copies the release's product into `dissemination/export/` and commits it on the release lane (*Step 7: Ship Results*). Either way `.gitignore` is the same in every study — `exec/` is ignored, `dissemination/` is tracked — and `dissemination/` holds only what is recorded or distributed.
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

- `json`: This folder holds json files that contain cohort logic using [circe](https://github.com/ohdsi/circe-be). This json is seralized to standard sql that executes a query on the database. Cohorts in the json folder must have a `.json` format and must be `circe` compliant (which is checked within the manifest and during execution). These cohorts can only be created under the conditions of the OMOP CDM. Three contracts write here, because all three produce `circe` compliant definitions: `atlasCohort` imports from ATLAS (a web-api for creating OHDSI cohorts), `caprCohort` builds definitions with `Capr` (an R package that programatically designs `circe` based cohorts), and `circeCohort` brings in a json file that already exists elsewhere on the file system. 
- `derived`: These are cohorts that depend on other cohorts to be built. They take the form of sql files that are typically built using templates. Currently picard has a suite of builder functions to make derived cohorts but this will be retired and moved to an extension package. 
- `sql`: This is the least structured type of cohort and are based on custom sql with no dependency to existing cohorts.

Next concept sets has one `json` folder that holds circe based concept set files, written by the same three routes — `atlasConceptSet`, `caprConceptSet` and `circeConceptSet`. Concept sets do not have a `sql` or `derived` path. 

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

The contract determines three things, so the analyst states only one of them. It determines the **folder**: a concept set contract lands under `conceptSets/R/`, a cohort contract under `cohorts/R/`. It determines the **phase** in which the script runs, which is why ordering cannot be got wrong — concept sets are registered before the cohorts that reference them, and derived cohorts after the cohorts they are built from, because the contracts are ordered and a script inherits its position from the contract it claims. And it determines what picard **validates**: an ATLAS builder needs a connection and a load file, a Capr builder needs a Capr object, a SQL builder needs a path and a label, and a circe builder needs a path, a label and a definition that parses as circe.

**The two circe contracts are the plain-file route, and they are deliberately kept even though they are rare.** `circeCohort` and `circeConceptSet` cover the case where a circe JSON already exists somewhere on the file system outside the repo — a shared drive, a colleague's folder, a download — and the builder's job is to bring it into `inputs/` and register it. No ATLAS instance is involved and nothing is generated; the definition is simply moved into the study and claimed.

It is rare, and the reason it is rare is worth stating because it is also the reason the contract has to be a real one rather than something an analyst does by hand. **The source path is not reproducible.** A builder that reads `/mnt/shared/cohorts/t2dm.json` works on the machine where that path exists and nowhere else, so the import is a one-time act whose input another clone cannot re-derive. What makes the study reproducible anyway is that the imported definition is committed to `inputs/cohorts/json/` and the manifest row points at the committed copy — so every later run, on any machine, reads the file in the repo and never the path it came from.

That puts the circe contracts in the same family as `sqlCohort` and, under P2, `atlasCohort`: all three **register a file they did not create and cannot recreate.** The consequence is the one recorded under *Open considerations* in step 2 — a `json/` or `sql/` folder lost from a clone loses those IDs permanently, because the builder cannot rewrite the file before `syncManifest()` notices it is gone. Committing the definition files is what closes that, which is why P2 states it as a requirement. Doing the import through a declared contract rather than by hand is what makes the one-time act visible: the script records where the definition came from, picard validates that it parses, and the registration goes through the same `add*()` upsert as everything else instead of being a file an analyst dropped into a folder with no row behind it.

Scripts of the same contract run in alphabetical order, which keeps the run deterministic without asking the analyst to number anything. Ordering within a contract is only meaningful for `derivedCohort`, where one derived cohort may be built from another, and even there it rarely arises — a study has one derived builder, since the extension package registers its cohorts in a single call and sorts its own dependency graph. An analyst who does split them across files can order them by name.

Nothing about this is positional. A study with no ATLAS instance has no ATLAS builder rather than an empty one it must keep, a study with forty Capr cohorts can split them across as many files as it likes, and a new source route is a new contract in picard's registry rather than a new filename every repo has to be regenerated to receive. 

**Load File**: There is a function `createBlankCohortsLoadFile()` (and its complement for concept sets) which creates an empty `cohortsLoad.csv`. This file can used to assist in loading cohorts from ATLAS into the picard repo. Once the user makes the blank file they can fill it out and then a function (`importAtlasCohorts()`) will load the json files into the inputs folder. The process is the same for concept sets. 

**R script Helpers**: Sometimes the import builders require sourcing of files with functions and sql templates to help run the build. Each R folder can have another subfolder called `src` which contains helper scripts. They may also have a subfolder called `sql` which has templated sql used to create custom or derived cohort definitions. `inputs/cohorts/R/src` -- for helper scripts and `inputs/cohorts/R/src/sql` -- for sql templates. 


#### `analysis/`

The analysis folder holds the study code needed for the pipeline: task (under `tasks/`) and task helpers (under `src/`); the folders are initialized by `initStudyRepo` and are held in place by `.gitkeep`. The folder is commited in full. Task files are created using the `makeTaskFile()` function during the development cycle. This function initializes the task files in a numbered format (`01_`, `02_`, …) to keep the order in the file system. The make function also pulls a task template that carries `!||...||!` placeholders that are substituted with the config block at run time. Task files are checked for attributes so they can not be any ordinary R file. Often times the task can not be fully scripted in one file and requires helper R functions or sql files. These helper files are stored in `src` and called within the task file. The `src` root holds R files and any sql scripts are found in `src/sql/` which can be templated using `make*()` helpers. Nothing in `analysis/` is generated by a pipeline run — it is authored, which is why change detection hashes these files to decide what reruns.


#### `exec/`

This folder is the **local run output**: everything a pipeline run produces on this machine, none of it committed. It is **entirely gitignored**. Init creates `logs/` and `results/`; step 4 creates `export/`.

- `results/` holds the crude per-database task output, by a constant distinguishing pattern per database, namespace and task: `exec/results/{db}/{namespace}/{taskName}/`.
- `export/{namespace}/` holds the data product — the merged results step 4 writes and the `pretty/` scripts format in place. It is namespaced like `results/`, so running on `develop` does not overwrite a feature branch's product and the two can be compared side by side.
- `logs/` holds `task_run_history.csv`, the ledger that records which tasks ran under which namespace.

Nothing here enters git — it is per-analyst, per-branch output, which is what lets two analysts run concurrently without colliding in git. Local is not the same as disposable, though: `export/` is where the product is QC'd and what step 7 ships, so `exec/` should not be cleared casually.


#### `dissemination/`

This folder holds what the study records and distributes: the record of the last run, the formatting scripts, the optional presentation layers, and — only for a study whose results store is git — the data product of the last release. Everything in it is tracked. Init creates `pretty/`, which holds optional formatting scripts only; they run against the product in `exec/export/` and format it in place, so there is no output folder beside them. `publish/` is created in cycle and only on request — `makePublishTarget()` adds a target, each with its own `R/` for sources — and its build output is gitignored, so `quarto/_site/` and `.quarto/` never enter review.

`export/` exists only when the results store is git. Step 7 creates it on the first release it ships, copying the product from `exec/export/` and committing it on the release lane, and nothing else ever writes to it. So between releases it holds the last release's product, and a feature run never touches it — which is what keeps a feature branch's working tree free of data even when the store is git. A study with any other store has no `export/` here at all, and check 6 does not require one.

`pipelineProvenance.yml` sits at the root of this folder and is the one committed output every study has. The split is deliberate: **the repo keeps the record, not the data.** The record is a few kilobytes of text that names the commit, the environment, the input digests, the per-database cut and a `sha256` for every merged file, so it ties results to code without carrying them; the data is of a size picard does not control and would sit in git history permanently. Step 4 writes it once, here. It is not copied into the export; step 7 places a copy beside the data only when shipping to a store outside git.

#### Other Important files

- README.md: cover-page of the repo — title, study id, status badge and the study metadata, generated at init from `StudyMeta` and carried into the published study hub.
- study.yml: a required study file that stores key meta information for a study (similar to a DESCRIPTION file in R)
- config.yml: the one place per-database wiring lives — schemas, cohort table and database labels per block, plus the study's version, `projectName` and metadata. No credentials: those resolve from the user-level `~/.picard/secrets.yml`. Written at init, and mutated in cycle by `addBlock()` and edited by a version bump through `promoteRelease`.
- NEWS.md: describes any changes that have occurred during the life-cycle of the repo
- egp.md: document that outlines the methods and assumptions used in the pipeline in common language. Authored and maintained by the analyst, a peer of README.md and NEWS.md, and snapshotted into the export (`exec/export/`) at step 4 so a data product always ships with the plan it was run against.
- main.R: this file is what runs the pipeline end to end. Sourcing this file will trigger a pipeline run. It is three calls — `executeStudyPipeline()` for the pipeline tier, then `prepareForPublish()` and `promoteRelease()` — and it is identical on every branch, with no branch logic and no values threaded between them (*The pipeline tier is one call*)
- pipelineProvenance.yml: the record of the last pipeline run, written by step 4 into `dissemination/` and committed by step 5. It is the only pipeline *output* in git by default, and it is what makes keeping the export out of git safe — the data is reproducible from the code the record names, and verifiable against the hashes the record carries.
- git files: `.gitignore` keeps `exec/`, `extras/`, the agent files and publish build output out of review. It is the same in every study: the working data product lives under `exec/`, so no ignore rule depends on which results store a study configures. `.gitattributes` is not cosmetic — picard compares a stored content hash against the file on disk, so a CRLF checkout would make every input hash differently.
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

`study.yml` is the study's DESCRIPTION file. It records what the study *is* — identity, version, title, who did the work, and how it is tagged — and it is authored by the analyst. The only field a picard function writes is `version`, bumped by `closeStudyPipeline()` at step 5 of a pipeline run, on the release lane only. Four fields are required: `projectName`, `version`, `studyTitle` and `contributors`. Everything else is a tag.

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
- **Labeling.** `runStudyPostProcessing()` pulls `databaseName`, `databaseLabel` and `cohortTable` per block to label the merged results, so the names in this file are the names a reader of the data product sees.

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

A pipeline run is the sequence `executeStudyPipeline()` runs, and `main.R` calls that one function. Each step still has an explicit function call in `picard`. The full set of eight steps is as follows:

1. Check that the study repo is in a state fit to run | `checkStudyState()`
2. Build the study inputs | `buildStudyInputs()`
3. Generate the cohorts and execute the study tasks | `runStudyTasks()`
4. Run post processing functions to prepare data for export | `runStudyPostProcessing()`
5. Close out the run — commit what it produced | `closeStudyPipeline()`
6. (optional by construction) Prepare the results for publishing | `prepareForPublish()`
7. (optional by construction) Ship the data product to the results store | `shipResults()`
8. (develop only) Promote the release | `promoteRelease()`

The run has three tiers. **Steps 1 through 5 are the pipeline**: they take the repo from a verified state to a data product in `exec/export/` *and a committed record of it*, and nothing beyond step 5 is needed for either. Steps 6 and 7 distribute that product — one as a presentation, one as data in a durable location — and both are optional by construction. Step 8 promotes the run to a release. "The picard pipeline" therefore means steps 1 through 5, and the first naming principle follows from that: the word belongs to the tier, so no individual step may claim it — the tier itself does, as `executeStudyPipeline()` (*The pipeline tier is one call* below). The second principle is that a step is identified by its noun, not its verb. The noun is what carries the information, because it names the artifact the step owns: `state`, `inputs`, `tasks`, `post-processing`, `pipeline` (the run itself, which step 5 closes), `publish`, `results`, `release`.

**The tier ends at a commit, not at a file.** That is the substantive content of including step 5: since the data product is local run output and the record is the committed artifact (*The repo keeps the record, not the data*), a run that wrote `exec/export/` and stopped has produced nothing git can see. Step 4's terminus is a product on disk; step 5's is a product that is recorded. The second is what the rest of the system — a release tag, a `verifyResults()` check, a partner holding a copy — actually refers to.

Because the noun carries the information, the verb is free, and it is spent on keeping adjacent names apart: `runStudyTasks()` rather than `executeStudyTasks()`, so step 3 is not one word from the tier that contains it.

The third principle is that **the `Study` infix marks membership of the pipeline tier.** The four steps that produce the data product all carry it — `checkStudyState()`, `buildStudyInputs()`, `runStudyTasks()`, `runStudyPostProcessing()` — and the two steps above the tier do not: `prepareForPublish()`, `promoteRelease()`. The shape of a name therefore says which tier it belongs to before you have read what it does, and `executeStudyPipeline()` carries the infix because it *is* the tier. This is what makes step 4 `runStudyPostProcessing()` rather than `runPostProcessing()`: the short name was the one asymmetry in the set, and it was asymmetric on nothing — "post-processing" is no more self-evidently a study operation than "tasks" is.

**`closeStudyPipeline()` is the one deliberate exception to principle 1**, since it claims the word reserved for the tier. The justification is that every other step is named for a sub-artifact it owns — `state`, `inputs`, `tasks`, the merge — whereas step 5's object is the *run itself*. It has no sub-artifact; what it closes is the pipeline. So the tier's name appears exactly twice in the API, on the function that runs the tier and on the step that closes it, and the pair reads as a bookend. Anywhere else it would be a step claiming the tier's word; here it is a step naming the tier because the tier is what it acts on.

It satisfies principle 3, which is why it carries the infix rather than being the shorter `closePipeline()` the draft proposed: it is a member of the pipeline tier and its name should say so. That leaves `executeStudyPipeline()` and `closeStudyPipeline()` differing by verb alone, which looks like the collision the `runStudyTasks()` decision was taken to avoid and is in fact its opposite. **Two names sharing a verb while owning different objects are confusable; two names sharing an object while differing in verb are a pair.** `executeStudyTasks()` beside `executeStudyPipeline()` would have invited the reader to wonder which of two different things was meant. `closeStudyPipeline()` beside `executeStudyPipeline()` asks nothing — both act on the pipeline, one opens it and one closes it, and that is the whole of what the pair has to convey.

Step 1 establishes that the repo is fit to run, with the pre-flight checks described below. Step 2 reconciles the input manifests and sources them, so the run has a fixed point. Step 3 generates the cohorts, then runs each task in order, for every character string in `configBlocks`, which specifies the config details to use in the `config.yml`. Step 4 merges those results into the data product. Step 5 verifies that product against its record and commits the record, which on `develop` also means bumping the version, writing `NEWS.md` and cutting the release branch everything after it commits to. Step 6 renders the product against a dissemination standard — a quarto site, an excel workbook or a powerpoint deck — which is frequently used for QC, since an aesthetic layer makes review easier, and commits its own sources. Step 7 ships the product to wherever the study keeps its results. Step 8 tags the release and opens the pull request into `main`. `main.R` can be run on any branch, but it will only cut a release on `develop`.

**No step ever prompts.** Every one of the eight is non-interactive by contract: no `readline()`, no `askYesNo()`, no "continue? (yes/no)". `main.R` has to be runnable unattended — from a scheduler, a CI job, or an agent — and a prompt makes a run unreproducible, because what happened depends on what somebody typed and nothing records it. It also makes failure worse, since a run that stops halfway waiting for an answer nobody is there to give holds whatever it was holding.

Where a step would otherwise ask, it decides and says so. A condition serious enough to warrant a question is a condition step 1 should have caught, which is why the pre-flight checks are a separate step rather than a prologue: everything that needs a human judgment is settled before the run starts, and after that the run either proceeds or aborts with a reason. Anything genuinely optional is an argument, not a prompt.

This applies to the pipeline, not to the package. An analyst-facing helper may well prompt — `saveWork()` asks before committing, and should — but nothing `main.R` calls does. Step 5 makes this load-bearing rather than theoretical: it commits, and `saveWork()` commits, and the difference between them is exactly that one asks and one must not.

### The pipeline tier is one call

Steps 1 through 5 are a tier rather than five independent things an analyst assembles, so the tier has a function: **`executeStudyPipeline()`**. It runs all eight steps in order — the five of the tier, then publish, ship and promote — and it is the single call `main.R` makes. The step functions remain exported and callable on their own, but the supported way to run a pipeline is the one call.

The reason is the handoff. Three values have to travel between the steps and none of them should pass through the analyst's global environment on the way:

| Value | Produced by | Consumed by |
|---|---|---|
| the task plan | step 1 initializes, step 2 seals | step 3, which decides nothing of its own |
| the sealed manifest | step 2 | step 3 |
| the pipeline namespace and the computed version | step 1 | steps 3, 4, 5, 7 and 8 |

Written as separate calls in `main.R`, each of those is a variable in the user's workspace between one step and the next, which is both an opportunity to edit them and the reason step 3 would otherwise have to re-read the manifest and *trust* it had not moved (P4). Held by `executeStudyPipeline()`, they are never addressable from outside.

**The wrapper spans all eight steps, not just the tier, and the reason is cleanup.** Two different things need restoring on failure and they have different lifetimes:

| Resource | Window | Why the wrapper owns it |
|---|---|---|
| cohort table lease, DB connections | step 1 to the end of the run | Acquired for check 8a before anything runs; releasable only once nothing will touch the table again. No single step spans that |
| branch position — return to `develop` | from the moment step 5 cuts `release/x.y.z` to the end of the run | Step 5 cuts the branch so that steps 6, 7 and 8 do not have to commit to a protected `develop`. A failure in any of them would then strand the analyst on a half-built release branch, so the `on.exit` cannot live in the last step |

That second row is the whole argument. While the branch was cut *inside* the release step, that step could own its own restore and nothing was exposed. Cutting it in step 5 opens a window that spans publish and ship, and only a scope above all of them can close it. The `run ID` sits here too, for the same reason — it identifies the run in the ledger, the provenance record and any store path, and it has to exist before step 1 writes a ledger row.

**What it does not do is make the wrong path impossible.** The steps stay exported, so an analyst who wants to call them individually still can, and nothing stops them. The wrapper makes the correct path the easy path; it is not an enforcement boundary, and claiming otherwise would be claiming a guarantee picard does not hold. The sealing is real — step 3 consumes an object step 2 produced in the same call — but it is a guarantee about *the wrapper's* run, not about every way the functions can be reached.

**Three properties it has to hold to be worth using.**

- **It names the step that failed.** Separate calls in `main.R` meant a failure at step 3 left visible evidence that 1 and 2 had succeeded. One call has to supply that itself: abort naming the step, and say what survived — the manifest sealed, nothing executed, the lease released, the branch restored. A wrapper that collapses eight failures into one traceback is worse than the lines it replaced.
- **It owns the step banners.** The `cli::cli_h2()` headers that mark progress currently live in the `main.R` template, which is to say in the analyst's file. They move into the wrapper, or a long run goes quiet.
- **It does not become the unit of iteration.** The development loop is run, watch task 3 fail, fix task 3, rerun — and through the wrapper that re-enters the checks and the builders every time. That is correct and cheap when the skip machinery works, since unchanged hashes skip, but it makes the wrapper's usability depend on that machinery. `executeTaskFile()` (item 12) is the narrow answer for iterating on one task, and the documentation has to point at it rather than leaving analysts to rediscover the step functions as a workaround.

**`main.R` is one call, and identical on every branch.**

```r
executeStudyPipeline(configBlocks = c("omop_a", "omop_b"))
```

Steps 6, 7 and 8 are inside it, called unconditionally and **no-op when they do not apply** — step 8 off `develop`, step 6 when the study has declared no publish target, step 7 when it has declared no results store. Neither condition is expressed in `main.R`, because both are policy picard owns: a branch test written into the template is the branch model baked into a committed file that goes stale the moment the model changes, and it duplicates a precondition the step has to check anyway. A run on `release/*` never reaches step 8 at all, since check 1 rejects it.

A no-op must say so. Silence is the failure mode here:

```
#> ℹ Step 8 — on feature/ml-new-outcome, so no release is cut.
#>   The run is recorded in dissemination/pipelineProvenance.yml on this branch.
```

Earlier drafts of this section had `main.R` make three calls, with publish and promote visible in the file. That is retired, and the reason is the `on.exit` window above: once step 5 cuts the release branch, the restore has to span everything after it, and separate calls give no scope that does. Making the steps visible in the template bought legibility at the cost of the one guarantee the wrapper exists to provide. The eight steps are legible in this memo instead.

Nothing is threaded between the steps at the `main.R` level because there is no longer a level there to thread through. `executeStudyPipeline()` returns the run record invisibly, so a caller who wants it can capture it.

The one thing in the file that varies by study is `configBlocks`, and that is already in `config.yml` — so the argument defaults to every non-`default` block there. The generated template still writes the vector explicitly, because running a subset while iterating is legitimate and the explicit form is what an analyst edits; the default is what makes that an edit rather than a requirement. With that default, `main.R` reduces to `executeStudyPipeline()` plus the `renv::restore()` and `library()` lines that precede it — which is thin enough to ask whether the file should exist at all. It should: it is the documented entry point, it is where an analyst overrides the namespace or a block list, and a repo whose run procedure is "call this function" with no file saying so is worse to inherit.

### Branching Logic

The run is the same eight steps on every branch. **The branch decides three things: whether a release can be cut, what the pipeline namespace is, and whether uncommitted code may run.** Nothing about the analysis differs — there is no second template, no second set of functions and no mode flag.

| | `main` | `develop` | feature branch | `release/*` |
|---|---|---|---|---|
| steps 1–4 | hard fail | identical | identical | hard fail |
| step 5 `closeStudyPipeline()` | — | commits the record, **and** bumps the version, writes `NEWS.md`, cuts `release/x.y.z` | commits the record | — |
| step 6 `prepareForPublish()` | — | identical | identical | — |
| step 7 `shipResults()` | — | ships to the store | ships only if the store has a run-ID layout; a git store has none | — |
| step 8 `promoteRelease()` | — | tags, opens the PR | no-ops, and says so | — |
| default namespace | — | null (the production namespace) | the branch name, snake_cased | — |
| commits `pipelineProvenance.yml` | — | yes, onto the release branch | yes, onto the feature branch | — |
| which branch the run ends on | — | `develop`, via the wrapper's `on.exit` | the one it started on | — |
| uncommitted authored code | — | hard fail | allowed, recorded | — |

**`main` is read-only.** It holds merged release candidates and nothing else, and it is never a working branch. Check 1 rejects it before anything runs.

**`develop` is where releases are cut.** A run there goes through all eight steps. Step 5 is where the branch is cut: it bumps the version, writes `NEWS.md`, cuts `release/x.y.z` and commits the record onto it; step 6 commits its publish sources to the same branch; step 7 ships the data product to the store, which for a git store means copying it into `dissemination/export/` and committing it to that same branch; step 8 tags and opens the PR into `main`; and the wrapper returns to `develop` on every exit path, success or failure. Because `develop` has no namespace, the run writes to the primary cohort table and the results land under the version cut — which is also why concurrent `develop` runs need a cohort table lease.

**Why the branch is cut at step 5 rather than at the end.** Every commit after step 5 has to land somewhere, and on the release lane that somewhere cannot be `develop`: most organizations protect it, so a direct commit fails — and it fails after a run that may have taken hours. Cutting the branch at the first step that needs to write is what keeps one rule ("each step commits what it owns") true on every branch, instead of making step 5 behave one way on a feature branch and another on `develop`. The cost is the longer `on.exit` window, which is why the wrapper spans all eight steps rather than the tier.

**A feature branch is where development happens.** All eight steps run; step 5 commits the record to the feature branch and cuts nothing, step 6 behaves exactly as it does on `develop`, step 7 ships only if the configured store has somewhere to put a feature run, and step 8 no-ops. `main.R` is byte-identical to the one `develop` runs — it is the same single call. The namespace defaults to the branch name, so a feature run cannot collide with anyone else's cohort tables or results. Uncommitted code may run here: fixing a task and rerunning it does not require a commit first, and the run records what was uncommitted rather than refusing it.

#### Nothing about the export can be merged anywhere

The working export lives in `exec/export/`, which is gitignored, so the question of carrying one branch's results into `develop` does not arise — there is nothing in the index to conflict. Even with a git store, the tracked `dissemination/export/` is written only by step 7 on the release lane, so no feature branch ever modifies it. This is the single largest simplification keeping the export out of git buys, and it is worth recording what it replaces, because the machinery was substantial and some of it is already built:

| Was required | Now |
|---|---|
| A server-side required check on PRs into `develop`, failing when the diff touches `dissemination/export/` — and inspecting the **PR diff** rather than commits, because a squash collapses the branch | Not needed; nothing to inspect |
| `createPullRequest()` pre-checking the same condition locally, so the answer arrives before the push | Not needed |
| `dropExportFromBranch()`, to un-stick a branch that had committed one | Never built — the condition it repaired cannot arise |
| The rule that picard never commits the export on a feature branch | Vacuous; a feature run never writes to a tracked path |

What *does* get committed, on every branch, is `dissemination/pipelineProvenance.yml` — and it has the same shape of problem in miniature. Every branch rewrites the same file, so two feature branches that both committed one conflict on it when they merge. The difference from the export is that this conflict is tolerable: the file is small, it is regenerated on every run, and the resolution is always "take the one from the branch being merged in, then re-run". It is not tolerable to *lose* it, which is why step 5 commits it on feature branches too rather than leaving it dirty — a feature run's results would otherwise have no record in git at all, and the analyst would be unable to show what produced them.

The merge noise is the accepted cost of that, and it is worth naming rather than discovering. A study that finds it intolerable has one lever: `closeStudyPipeline()` commits the record, so a repo could place the file under a path-based merge rule. Picard does not ship one, for the reason the export section gives — local merge configuration silently does nothing on a fresh clone.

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
| 6 | Structure | The repo is picard with all necessary folders and files, including both manifest SQLite files. A missing manifest is a hard fail with recovery instructions, never something a run recreates. `dissemination/export/` is required only when the results store is git |
| 7a | Tasks: Files | Ensure that task files exist and are executable |
| 7b | Tasks: Indices | Ensures there are no duplicate indices or gaps, and the sort order is correct |
| 7c | Tasks: Source | Ensure that task file dependencies are loadable |
| 7d | Tasks: Change detection | Check if task files have changed |
| 7e | Tasks: Parse | Glue-substitute the placeholders with dummy values, then parse each task file. Parse only, never eval — catches a syntax error in task 07 before task 01 runs |
| 8a | Results: Unique | Check no collision of `exec/results` |
| 8b | Results: Pretty scripts | If `dissemination/pretty/` holds files, each is loadable the same way a task is (parse, never eval) and its `source()` paths resolve. Skipped when the folder is empty |
| 8c | Results: Writability | `exec/` — `results/`, `logs/` and `export/` — is writable, and free disk space is above a floor |

**Step 1 checks only that the inputs are there.** Both manifests are scaffolded by `initStudyRepo()` and no step of a run ever creates one, so their existence is part of the repo structure and check 6 requires it — a missing manifest fails here, before any connection is opened, with instructions to restore it rather than a run that silently renumbers every cohort (*Step 2, P1*). Everything about the inputs' content — whether the manifests are current, the builder scripts, the contracts they declare — is checked by step 2, which owns them end to end.

The function `checkStudyState()` returns a list with the results of the checks, and that list is what the rest of the run is built on rather than a report an analyst reads and discards. It carries three things forward: the **check results** themselves, the **task plan** in its initial state (*Task Tracking* below), and the **resolved run identity** — the pipeline namespace, the computed version and the run ID. Called standalone it returns all of that visibly, which is the point of calling it standalone. Called by `executeStudyPipeline()` it is held, and a failing check aborts the run before step 2 — so the wrapper never reaches a step whose preconditions were not met, and the abort names the check rather than the step that would have tripped over it later.

#### Code state

Check 2 protects one claim: the commit recorded in `pipelineProvenance.yml` is the code that produced the results. That claim matters when results leave the analyst — a release on `develop` is tagged, shipped, and reached `develop` through a reviewed pull request. **It is the whole of what a release lane guarantees now that the data is not in git**, since the record is the only committed output and a record naming the wrong commit is worse than none. It does not matter on a feature branch, where picard commits nothing and rerun decisions already rest on file hashes rather than commits. Requiring a clean tree everywhere meant every fix-and-rerun cycle needed a commit first, which is the pressure that produced test mode and the `ignoreUncommittedPaths` workaround. So the check is scoped two ways.

**By path: only authored code counts.** Picard owns the list, so it is the same in every repo and needs no configuration.

| Counted — authored by the analyst | Never counted — written by picard |
|---|---|
| `analysis/` | `inputs/cohorts/cohortManifest.sqlite`, `inputs/conceptSets/conceptSetManifest.sqlite` |
| `inputs/*/R/`, including `src/` | definition files the builders write: `inputs/cohorts/{json,sql,derived}/`, `inputs/conceptSets/json/` |
| `inputs/*/*Load.csv` | `dissemination/pipelineProvenance.yml` |
| `dissemination/pretty/` | publish sources regenerated by step 6 |
| `main.R`, `config.yml`, `study.yml`, `renv.lock`, `egp.md` | `NEWS.md`, `README.md` (written and committed by step 6) |

The right-hand column is produced *from* the left-hand one — the manifests and definition files by step 2, the provenance record by step 4 — so counting it would fail a run on files picard itself had just written. Step 2 updates the manifest without committing it, and under the old rule that alone failed the next run's pre-flight. The export is not in the table at all: the working copy lives under the gitignored `exec/`, so it cannot be dirty, and with a git store `dissemination/export/` is written and committed by step 7 in the same act, so it is never dirty at step 1 either.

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
| 3 — run study tasks | **Consumes it.** No decision of its own. `execute_task()` loses `checkStatus` and `shouldRerunTask()` and keeps only `recordTaskExecution()` |

The invariant worth more than the relocation itself: **step 3 decides nothing.** That is what makes "which tasks will run" a question with an answer before anything expensive starts, and it is what makes the plan printable in the pre-flight checklist.

**`executeStudyPipeline()` is what holds the plan while it travels.** The plan is a value, not a file, and it is produced in step 1, amended in step 2 and read in step 3 — so something has to carry it across three calls. The wrapper does, which is why it exists (*The pipeline tier is one call*). Written as three separate calls the plan would have to go to disk and be read back, and a plan re-read from disk is one step 3 has to trust rather than one it was handed; that is the same weakness P4 identifies in step 3 re-reading the manifest. Holding it in the wrapper is what makes "frozen" a property of the object rather than a convention about who is allowed to touch a file. Called standalone, `runStudyTasks()` therefore takes the plan as an argument and computes nothing in its absence — it has no fallback that would let it decide for itself, because a fallback is the decision the invariant forbids.

Three decisions make the freeze possible:

1. **The version bump moves to `promoteRelease()` (step 6).** `execute_pipeline()` stops incrementing. The version is therefore stable across reruns within a branch, so ledger lookups keyed on it actually match a prior row and a skip becomes reachable in production. `pipeline_namespace` stays in the identity key — it is the namespace that keeps separate runs from reusing each other's state — it simply stops changing underneath every run.
2. **A `databaseId` column on the cohort manifest.** Database-specificity becomes *data* — each row still corresponds to one file, and a row that does not apply to the database being run is skipped at generation. The manifest therefore no longer mutates per database run, which is what lets step 2 be a single fixed point rather than N of them. The current per-block `buildStudyInputs(projectPath, configBlock, pipelineVersion)` call inside the config-block loop goes away.
3. **A per-block digest over the applicable rows.** Rerun decisions need a quantity that moves when *this* database's inputs change and stays put when another's do. One digest over the whole manifest fails that: editing an Optum-only cohort would move it and rerun every task on CPRD. So the manifest's own hash is not what gates a rerun — a derived quantity is. Three hashes exist, at three levels, and it is worth keeping them apart:

    - **Row.** Each manifest row already carries a content hash of its `json` or `sql` file. This is what detects drift between the manifest and what is on disk, and it is unchanged by any of this.
    - **Block.** `cohortRowsHash` is a roll-up over the *row* hashes that apply to one config block — the rows with a null `databaseId`, which apply everywhere, together with the rows carrying that block's id. The rows are ordered deterministically before rolling up, so adding a cohort for another database does not move this block's value. This is the quantity that gates reruns.

    - **Manifest.** One digest over every row, which is what step 2 seals, what step 3 re-checks before each block and what `pipelineProvenance.yml` records. It is the coarsest of the three and gates nothing: a change anywhere moves it, which is exactly why it cannot decide reruns. Like the block digest it is taken over an ordered, canonical rendering of rows — never the bytes of the SQLite file.

    All N block digests come from one pass at the end of step 2, so nothing is hashed twice and the plan still freezes in one place. The ledger needs no new column either: `config_block` is already in the identity key, so the column holding a per-block value is what it arguably always meant. It is renamed `cohort_rows_hash` to match the `cohortRowsHash` the provenance file records, since the two are the same quantity and a second name for it would read as a second quantity.

### Step 2: Build Study Inputs

A run is identified by what it ran on: the environment, the data cut, the task files, and the cohorts and concept sets behind them. The first three are verified — they exist before the run and step 1 checks each one in turn. The fourth cannot be verified, only established: the manifests are produced by code, so there is no way to know what a run's inputs are without running that code. That is why sourcing the builders is a step of the pipeline rather than something an analyst does beforehand. The inputs have to be a fixed point before execution begins, the only thing that can fix them is the builders, and so fixing them belongs inside the run — after the checks that establish the repo is fit to run, before the execution that consumes what it produces. Step 2 is where the last of the four comes into existence. That it can also report what changed while doing so is a consequence of running the builders under the pipeline's eye rather than the reason for running them there.

Step 2 runs the builder scripts and hands step 3 a manifest that will not move for the rest of the run. These are the `cohortManifest.sqlite` and `conceptSetManifest.sqlite` files and the accompanying json and sql definition files under `inputs/`. The manifest is the object that enters the pipeline, but it is never edited by hand and never written by anything except the manifest API: the builders are its only writer, and the manifest is the accumulator they write into. They register through the add*() functions, which upsert by label — a label that exists is updated in place, one that does not is inserted, and a definition that has not changed is left alone, with no file write, no hash write and no updated_at bump. So `buildStudyInputs()` does not rebuild the manifest. It amends the one already in the working copy, and the job is to record what changed. Below we establish our set of principles for the behavior of step 2.

| # | Principle |
|---|---|
| P1 | **This step owns every check on the inputs' content.** Whether the manifests open and are current, the presence of builders, the contracts they declare, that they parse, and that something was actually registered. Most of these were pre-flight checks 7a–7c and 8f. Existence is the exception: `initStudyRepo()` scaffolds both manifests, step 1 requires them, and step 2 never creates one — a missing manifest is an error, not a thing to create (*A missing manifest is an error* below). |
| P2 | **Builders amend the existing manifest; they don't regenerate it.** The working-copy SQLite is the starting state and every builder write is an upsert. The code determines what is in the manifest; the manifest determines which ID each thing has, because it is amended rather than rebuilt. |
| P3 | **Record what changed.** Step 2's output is the change set: rows added, definitions updated, metadata updated, cohorts cascaded to `stale`, rows deleted. An unchanged run produces an empty change set and an unchanged manifest digest. |
| P4 | **Seal.** When step 2 finishes, the manifest is locked and handed to step 3. Nothing changes it after that. |
| P5 | **Step 2's only writes are inside `inputs/`.** It does not commit, does not touch the DBMS, does not write results, does not bump a version. Git is read for reporting and is never an input to a decision the step makes. |
| P6 | **Idempotent.** Step 2 converges to the same manifest from any partial state, so a failure is repaired by fixing the builder and rerunning, not by rollback. |

#### P1: Step 2 owns every input check

Every check on the inputs' *content* belongs to the step that produces it; splitting input validation across two steps meant two places to look for one answer. The one exception is existence. The manifests are scaffolded by `initStudyRepo()` like any other required file and step 2 never creates one (*A missing manifest is an error* below), so whether they are there is a structural fact, and step 1's check 6 settles it before any database connection is opened. Everything else about the inputs is step 2's, checked before sourcing where it can be and immediately after where it cannot:

| # | Check | Purpose |
|---|---|---|
| 1 | Manifests | Each manifest opens and is validated, or migrated to the current schema. Existence was settled by step 1; step 2 never creates a manifest |
| 2 | Builders present | At least one builder script exists. Empty `R/` folders mean nothing will be registered |
| 3 | Contracts | Every builder declares a contract picard knows. A script with a missing or misspelled contract is worse than one that errors — it is silently skipped, or runs in the wrong phase. The header only, never the body: a `caprCohort` script that contains no Capr object declares a valid contract and fails when it runs |
| 4 | Parse | Every builder parses, before any of them is evaluated |
| 5 | Cohorts registered | **After the builders run**, the cohort manifest holds at least one active row. A study with none cannot generate anything, and every task reading a cohort table would fail later and further from the cause. Zero concept sets is legal (*Existence is symmetric* below) |

The checks fall in two tiers, and the split is not arbitrary: everything knowable before the builders run is checked before they run. Checks 1 through 4 are that tier, so a misnamed contract or an unparseable builder costs nothing. Check 5 cannot be in it — whether a study has any cohorts is not knowable until the code that registers them has executed — so it sits after sourcing and before the seal, alongside the change report and the digests. Check 2 survives next to it on purpose: *no builder scripts at all* and *builders that registered nothing* are the same failure with different causes and want different messages. And the input half of the task plan — pre-flight check 8f, "the manifest hash changed, so rerun" — is no longer a check in either tier: it is what sealing the plan *is*, and it happens in the second one, because until the builders have run there is no hash to compare.

**A missing manifest is an error; an empty one is normal.** Step 2 never creates a manifest. Under P2 the manifest is the authority for ids, so recreating one would renumber every cohort in contract order — and `cohort_definition_id` is already stamped into the cohort tables, the checksum tables, every result file and the ledger. A run that did so would succeed, and its results would be attributed to the wrong cohorts with nothing to say so.

Since `initStudyRepo()` creates both manifests, empty but valid, a missing manifest is never the normal case. It means something went wrong, and every cause of it is better served by stopping than by recreating:

| Cause | Remedy |
|---|---|
| A new study | Cannot arise — init created both manifests |
| Deleted by accident, or never committed | Restore it: `git checkout -- inputs/cohorts/cohortManifest.sqlite` |
| Lost in a branch switch or merge | Restore the manifest from the branch being merged in, then re-run (*P5*) |
| A repo from before v1 | An explicit migration, not a side effect of a run |

So the check is step 1's (check 6), the failure names those remedies, and recreating a manifest is an act an analyst performs — `initCohortManifest()` or `initConceptSetManifest()`, called deliberately — never something a run does. An *empty* manifest, by contrast, is ordinary, and the builders fill it exactly as they amend a full one. A study's first run differs from its hundredth only in how many inserts it makes; there is no first-run branch and no `init` mode.

**Existence is symmetric; the row requirement is not.** Both manifests are required on the same rule, because nothing distinguishes them on this axis — no cohort builder reads the concept-set manifest anyway (a Capr cohort declares its concept sets inline in Capr code; `inst/templates/loadScript_cohorts_importCapr.R` never touches it). A study with no concept sets is ordinary; a study with no cohorts has nothing to run.

The difference between the two is about rows, not files, and it can only be checked after the builders have run — which is what check 5 is. The cohort manifest must end up holding at least one active row. The concept-set manifest need not: a study whose cohorts are hand-written SQL, or whose ATLAS cohorts carry their concept sets inline in their JSON, legitimately registers no concept sets at all, so zero is an ordinary state and never a warning.

**The deliberate cases stop too.** Two things an analyst does on purpose remove a manifest: deleting it to force a clean rebuild, and discarding it to resolve a merge conflict with `develop`. Both fail check 6 rather than renumbering. The conflict is resolved by restoring `develop`'s manifest and re-running (*P5*), and the rebuild by the explicit teardown described there. That is the right trade: the deliberate cases are exactly the ones where a silent rebuild would do the most damage.

#### P2: Builders amend the existing manifest; they don't regenerate it

The builder scripts are the only thing that writes the manifest, so running them converges the manifest to what the code says. Two halves of that, and the second is the one people forget: **the code determines what is in the manifest; the manifest determines which ID each thing has.** Without the second half, "the code makes the manifest" reads as "step 2 could just rebuild it" — and a rebuild silently renumbers every cohort in a study whose results already refer to the old IDs. The manifest is not a function of the builders; it is a fold of the builders over the manifest that was already there. That is why the operation is always an upsert: it is the only write that converges on the code without destroying identity.

**Convergence is the check.** Step 2 does not compare the manifest against the scripts. It re-executes the scripts, and the upsert's silence is the evidence: a row already at its target hash produces no file write, no hash write and no `updated_at` bump, so "nothing happened" is a positive result rather than an absent one. That is why there is no separate verification pass and no drift detector anywhere in the step. Re-running the builders *is* the verification, and a run whose change set comes back empty has proved that the manifest agrees with the code claiming to produce it.

**Every contract has the same shape: a definition file, plus a row that claims it.** The four cohort contracts differ only in who wrote the file and when — Capr code at build time, an ATLAS import, the analyst by hand, picard's own builder for derived cohorts. They do not differ in what a builder *does on a run*, which is to ensure that a row exists pointing at that file, carrying this label, category and tags. A builder that cannot be re-run safely is a defect in that builder rather than a carve-out in this principle.

Measured against that, the ATLAS contract is currently in breach: `addAtlasCohort()` couples "register this cohort" with "fetch it from the server now", so re-running an ATLAS builder is a network call whose result depends on something outside the repo. Upsert is not what breaks there — the coupling is. The repair is to put the truth on disk: **the committed JSON is the definition of record and the server is where it came from**, so a normal run only ensures the row, and fetching a newer definition is an explicit act an analyst performs. That repair is on the near side of the principle, so P2 stands unconditionally and the code catches up to it; what it takes is in *API consequences* below.

One consequence of the repair is worth stating here rather than discovering later. Once the ATLAS builder stops rewriting its JSON on every run, it can no longer recreate a definition file that has gone missing — exactly like hand-written SQL. So the definition files under `json/`, `sql/` and `derived/` are not a convenience for reviewers: they are inputs, and committing them is a requirement rather than a leaning.

**Everything that builds or maintains the manifest lives in a builder script.** This is the discipline P2 asks of an analyst, and it is the easy one to break, because breaking it works. The manifest API is available at the console: `addCaprCohort()` can be typed straight into it, a tag added by hand, a category corrected in place. Every one of those writes a perfectly good row. None of them is reproducible, and a manifest that cannot be rebuilt from the scripts is outside P2 however correct its contents are.

So the dev loop's deliverable is the script, not the manifest. "I checked the manifest and it looks right" is the wrong finish line; "I can source my builder scripts and get this manifest" is the right one — and it is checkable, because step 2 runs at the console as readily as it runs in the pipeline. `buildStudyInputs()` returning an empty change set, with every registered row claimed by a builder, is the proof — the second half matters, for the reason P3 gives. That makes step 2 a development tool and not only a pipeline stage: the function an analyst uses to confirm the manifest is reproducible is the same one the run uses to establish that it is.

Console registration immediately before a run is this error in its most convincing disguise. The row is already at its target hash, so step 2 reports no change and the run proceeds as though the cohort had come from code. It did not, and nothing in the manifest records the difference. Registering a cohort means adding the call to the builder and letting step 2 register it inside the run, which is also what puts it in the run's provenance.

**Removal has to happen in the script too, or it reverses itself.** Deleting a definition file is caught by `syncManifest()`, which soft-deletes the row; calling `deleteCohort()` at the console removes it as well. Neither survives the next pipeline run while the `add*()` call is still in the builder: step 2 sources the script, the label matches no live row, and the cohort is registered again — under a *new* ID, because a soft-deleted row does not keep its label claim. Removing a cohort therefore means removing its registration from the builder script, and anything short of that is temporary. Removing a cohort for good therefore takes both halves: the registration comes out of the builder, and the row is deleted explicitly. Neither half alone is enough, and step 2 reports each failure differently — a row deleted while the call remains comes back as an *addition* in the change set, under a new id; a call removed while the row remains shows up as a registered row no builder claimed (P3). Between them, the two signals are what make "append and delete as you go" true in both directions.

**How the builders are evaluated.** `buildStudyInputs()` sources the builder scripts the same way `execute_task()` handles a task file: read the lines, parse the expressions, then evaluate them. Parsing before evaluating means a syntax error in the last builder is caught before the first one runs, rather than halfway through populating a manifest.

Evaluation happens in a dedicated **input builder environment**, not in the global environment. A builder script that assigns a variable, loads a package or defines a helper leaves nothing behind in the analyst's session, and two builders cannot quietly depend on each other through a shared global. It also means the environment is disposable: whatever a builder created is gone when step 2 returns, and the only thing that persists is what it wrote to the manifest.

**What the builders are, and how they are ordered.** A builder script declares the contract it fulfils, and there are six: concept sets from ATLAS or Capr, cohorts from ATLAS, Capr or hand-written SQL, and derived cohorts. The contract is what picard knows how to validate, and it is also what orders the run — the six are themselves ordered, so a script inherits its phase from the contract it claims rather than from its name or its position in a folder. Concept sets are registered before the cohorts that reference them and derived cohorts after their parents, and an analyst cannot get that wrong because they never state it.

A study may have any number of scripts per contract, or none. Scripts sharing a contract run in alphabetical order, so the sequence a given run registers in is deterministic — a stable order is cheaper to guarantee than to explain. Ordering within a contract matters only for derived cohorts, and rarely even there, since the extension package that builds them registers its batch in one call with its own graph already sorted.

What ordering does *not* determine is which definition gets which id. Ids are assigned as one more than the highest, and because the manifest is amended rather than rebuilt (P2), a row keeps the id it was given the first time it was registered — which, for any repo that went through an interactive development phase, is the order the analyst happened to discover its cohorts in, not the order the finished scripts register them in. Only a run against an empty manifest — a study's first — assigns ids in contract order, and that happens once. So contract order makes the *sequence* reproducible; the manifest, not the scripts, is what makes the *ids* stable. Both are wanted, and they are different guarantees.

This is why ordering is a stronger guarantee than it was. It used to rest on sorting file basenames, which made the sequence the whole run depends on incidental to how someone happened to name a file. Now the authority is the contract registry, which picard owns, and alphabetical order is demoted to a tiebreaker inside a phase where it carries no meaning.

#### P3: Record what changed

P3 is what makes P2 legible. Convergence is silent by construction — a builder that finds its cohort already at the target hash writes nothing at all — so a step 2 that only converged would be indistinguishable from a step 2 that did nothing, and an analyst would have no way to tell "my scripts reproduce the manifest" from "my scripts never ran". The change set is what turns the absence of writes into a statement. That is the whole of P3: P2 decides what the manifest should contain, and P3 is the account of what it took to get there.

There are four beats in the step and it is worth keeping them apart, because two of them look like one:

1. **The builders converge** the manifest to the code (P2).
2. **`syncManifest()` reconciles** what the builders cannot see — a definition file edited or deleted outside them. This is the clean-up to P2, and it is a different operation from reporting.
3. **P3 reports** the union of what those two did.
4. **P4 freezes** the result.

The builders and `syncManifest()` each compare a different pair, and step 2 needs both:

```
builder scripts ──(upsert by label)──► rows + files      add / update
files on disk   ──(syncManifest)─────► rows              delete / rehash / report orphans
```

The builders run first, in contract order. `syncManifest()` runs after them, so a definition file edited or deleted outside the builders lands in the same change set. Neither ever registers a bare file: a file with no row is reported as an orphan, because a file alone does not carry what a row needs — label, category, tags, `cohort_type`, `depends_on`. `stale` keeps its existing meaning: a dependent whose own file did not change but whose parent did, so the checksum in the cohort table cannot see that it needs regenerating. A missing file leads to `deleted`, never `stale`.

The order is load-bearing for IDs, not just for the change set. A soft-deleted row does not keep its label claim — `find_registered_id()` matches only `active` and `stale` rows — so a row that `syncManifest()` deleted and a builder then re-registered would come back under a *new* ID, and results from the two runs would refer to different `cohort_definition_id`s for the same cohort. Builders first means a Capr or ATLAS definition whose file went missing is rewritten before sync can see it is gone. Hand-written SQL is the gap: its builder registers a file it did not write and cannot recreate, so a `sql/` folder lost from a clone loses those IDs for good. That is one of the reasons the definition files are committed on feature branches (P2). What is still open is the mechanism that would make it unnecessary — deleted rows retaining their label claim, so a re-registration recovers the original id rather than taking a new one (*Open considerations*).

**What a row diff cannot see.** The obvious way to compute the change set is to diff manifest rows on `id` before and after: a new id is an addition, a changed `hash` a definition update, a changed `category`, `tags`, `label` or `database_id` a metadata update, a `status` move a stale cascade or a deletion. That much needs no instrumentation and is worth having. But it is blind to the one class of problem P3 most needs to catch, and blind by construction, because the diff's window opens after the damage is done.

Take the case P2 forbids and cannot prevent: an analyst types `addCaprCohort()` at the console and then runs `buildStudyInputs()`. The console call has already written the row and the JSON file, so the row is in the "before" state. The builders source, no script mentions that label, nothing is touched. `syncManifest()` finds a file with a row and a hash that matches, and reports `unchanged` — not an orphan, since an orphan is a file with *no* row. The change set comes back empty, and the run proceeds to generate a cohort that no code in the repository claims. The same blindness covers a definition removed from a builder, whose row simply persists, and a renamed cohort, which appears as an ordinary addition beside a row nobody claimed.

What all three have in common is that the evidence is not in the rows, it is in **what the builders asked for**. So step 2 keeps a run-scoped claim set: the labels the `add*()` calls saw while the builders were running. A registered row whose label no builder claimed is the signature of all three cases, and nothing cheaper produces it. The claim set is therefore part of P3 rather than a refinement of it, and the row diff is the half of the mechanism that covers legitimate change while the claim set covers drift.

**What step 2 does about drift.** An unclaimed row is the same class of problem as uncommitted authored code: something is in the run that is not in the code. So it takes the same answer step 1's code-state check gives, for the same reason — a hard failure on `develop`, where results are about to be tagged and shipped against a manifest that code cannot reproduce, and a warning plus a record on a feature branch, where the analyst is mid-iteration and knows what they just typed. Nothing prompts; the branch decides, as everywhere else.

What step 2 never does is remove the row. Soft-deleting an unclaimed row automatically would make a builder script the complete specification of the manifest, which is what P2 claims and is the tidier design on paper. It is rejected anyway: a commented-out `add*()` call would then silently retire a cohort and everything generated from it, which is far more consequence than an edit that looks temporary should carry, and the retirement would be invisible until someone noticed results had stopped appearing. Removal stays an explicit act. Step 2's job is to make the drift impossible to miss, not to resolve it on the analyst's behalf.

**What the change report is diffed against.** The row diff needs a baseline, and there are two worth computing:

| Report | Baseline | Use |
|---|---|---|
| This run | working copy at the start of step 2 | the dev loop; debugging a run |
| Since last commit | `HEAD`'s manifest, read with `git show` into a temp file | NEWS, provenance, PR descriptions |

Both reports are primary, for different readers. The "this run" baseline is what an analyst reads in the dev loop: an empty change set *with every row claimed* is the proof that the builder scripts reproduce the manifest on the bench. The `HEAD` baseline is what NEWS, provenance and a pull request read: on `develop`, `HEAD`'s manifest is the one committed at the last release, so the diff is exactly "which inputs changed since the last release". It is also complete across failed attempts, since the baseline is the last commit rather than the start of this attempt, so nothing has to be persisted between runs. Check whether `gert` can read a blob at a revision before depending on it; the git CLI can. Since `initStudyRepo()` commits both manifests, `HEAD` normally has a blob to read; where it does not — a repo migrated from before v1 whose manifest was never committed — the report degrades to "everything is new" rather than erroring, since P5 forbids git being an input to a decision and an erroring baseline read would make it one.

**Rerun decisions read state, not the change set.** Whether a task reruns is decided by comparing each config block's `cohortRowsHash` against the last value in the ledger. The ledger still holds the hash from before a failed attempt, so changes that attempt already applied still show as a difference and the affected tasks still rerun. The change set is a report.

#### P4: Seal

When step 2 returns, the manifest is fixed. Nothing between that point and the end of step 3 may change a row's definition, label, id or applicability. Those four are what the results are attributable to: a cohort generated for the first database and one generated for the third have to answer to the same definition, or the results say nothing about either. Everything a run produces downstream is read against this one state of the manifest.

Status is the deliberate exception, and it is not a loophole. Generation clears a row from `stale` back to `active` when it finds that database's cohort table already current (`R/CohortManifest.R:5636`). That is a consequence of generating, not an alteration of the manifest: the definition, the label and the id are untouched, so what the run is attributable to has not moved. The digest the seal checks is taken over exactly the four columns that matter and not over status, which is also why it cannot be a hash of the SQLite file — page allocation, the freelist and vacuum history all move the bytes, and `syncManifest()` opens a transaction on every pass, so a byte comparison would report a change on a run where nothing changed.

**What the seal carries.** Step 2 returns a sealed object holding the manifest digest, the per-block `cohortRowsHash` digests and the frozen task plan. Step 3 re-checks the digest before generating each block and aborts if anything moved. The digest is an ordered, canonical rendering of those columns. Which columns exactly, and whether the stale tier should be per-database rather than global, are in *Open considerations* — the two decide each other.

**And `executeStudyPipeline()` is what the seal is handed to.** The object goes from step 2 to step 3 inside the wrapper's own scope, so between the two there is no name bound in the analyst's workspace holding it — which is what distinguishes handing step 3 a sealed object from step 3 fetching one and trusting it. The wrapper is the reason the sealed object can be a return value at all; as four separate calls in `main.R` the only medium available is the global environment or the disk, and both are things a run has to trust rather than things it holds.

The seal is enforced by detection, not by locking. Nothing stops a console write during a run; the digest re-check catches it at the next block and aborts, which means the failure arrives after block 1's cohorts are already generated. That is the better trade — holding a lock on the manifest for the length of a multi-hour run is worse — but "fixed" means "a change is caught and fails the run", not "a change is impossible".

And the seal is an integrity guarantee, not an archival one. It says the manifest did not move *during* this run; it says nothing about reconstructing the manifest six months later from a published result. That is what the digest in `pipelineProvenance.yml` and `cohortManifestSnapshot.csv` from post-processing are for. Both are wanted, and conflating them would leave a released study with no record of the definitions behind it.

#### P5: Step 2's only writes are inside `inputs/`

Step 2 writes the manifests and the definition files, and that is the whole of what it writes. It opens no database connection, generates nothing in the CDM, produces no results, bumps no version and runs no git. ATLAS is the one outward call it could make, and P2's repair is what keeps it out: fetching a definition from the server is an explicit act an analyst performs, not something a run does. The boundary is worth stating positively rather than as a list of things that happen not to be implemented, because two claims elsewhere depend on it: P2's dev loop, where an analyst runs `buildStudyInputs()` at the console precisely because its blast radius is one directory, and P4's seal, which can promise the manifest does not move only if nothing in the step reaches past it.

Git is the half of that boundary with history behind it, so it is the half worth explaining. Step 2 does not commit, and nothing it produces is compared against what git holds. The reason is that a builder script is authored code: step 1's code-state check already puts `inputs/*/R/` in the same column of the authored-paths table as `analysis/`, alongside the task files. So an edit to a builder is the same kind of event as an edit to a task — a change to this pipeline run, detected by hash, rerun on that basis, allowed uncommitted on a feature branch and recorded there. It is not a git event that has to be settled before the run may proceed. Committing the manifest mid-run would make it one, and would also split a single logical change across two commits: the builder edit in the analyst's, the manifest in picard's. The commit comes after the run instead — `saveWork()` for the analyst's own code, and `closeStudyPipeline()` (step 5) for what the run produced. Either way the commit is downstream of the run, and not picard reaching into git from inside step 2.

Two things are easy to conflate here. The *manifest* is never compared against git, on any branch. The builder *script* is: it is authored code, so on `develop` the code-state check requires it committed like anything else, and on a feature branch it is allowed dirty and recorded with its hash. P5 is a statement about what step 2 writes and reads, not an exemption for builder code from review.

**The analyst commits the manifest, never the pipeline.** P5 is unconditional: step 2 modifies the manifest and leaves it dirty in the working tree, and no step of the run ever commits it. But the dirty file is still there afterwards, and it cannot stay uncommitted forever, because the manifest is the one thing step 2 produces that cannot be regenerated — it holds the ids, and a fresh clone without it now fails step 1's check 6 rather than renumbering from 1. So the question is not whether the pipeline commits it. It is who commits it afterwards, and on which branch. The commit belongs to the analyst, on a feature branch, through `saveWork()`, and it carries the SQLite file and the definition files together: they are one change, and a reviewer reading the pull request should see the inputs that produced the results, not just the builder script that claims to.

The SQLite file is binary, so two feature branches that both ran step 2 will conflict in their pull requests into `develop`, and git cannot merge them. There is also no coordination of ids: each branch assigns the next one locally, so two branches that each add a cohort both call it 47. Both are real, and both have the same mechanical resolution, which P6 makes safe:

```
1  merge develop in, taking develop's manifest for the conflict
2  re-run step 2          the builder registers the branch's cohort at the next free id
3  re-run the pipeline    the digest moved, so the tasks rerun anyway
```

Nothing is hand-merged, because nothing needs to be: the branch's builder script and definition files survive the merge untouched, and re-running the builders against `develop`'s manifest produces exactly the manifest that branch should have had. The branch's earlier results referred to the pre-merge id and are discarded, which is what a feature branch is for. The cost is a rerun per collision, which is the price of letting analysts work in parallel without a central id authority.

**A full teardown happens on a feature branch and never on `develop`.** Rebuilding a manifest from nothing — deleting it so every cohort is registered fresh — is a renumbering event, and step 1 refuses a missing manifest precisely because a silent renumber is the worst thing a run could do. So it needs an explicit act rather than an `rm` — deleting the file and re-running simply fails check 6 — and that act is refused on `develop`. Two things follow. Before a study's first release the teardown is cheap: nothing published refers to the old ids, so a renumber costs a rerun. After the first release it is a breaking change wearing a maintenance disguise — the branch isolates the *work*, but merging a renumbered manifest still lands the renumber on `develop`, where released results point at the ids it just reassigned.

So a teardown is a version event, and its home is before the first release. Version event because it reassigns the study's cohort ids, which is a change to the study's published interface rather than to its internals, and it belongs in `NEWS.md` under a version rather than in a quiet maintenance commit. Before the first release there is nothing to break and the version is still pre-release, so the event is cheap and bookkeeping is all it costs. After the first release a reset is not housekeeping that happens to be disruptive — it is a decision to renumber a published study, which wants a major version and a deliberate statement of what moved, and which the branch rule does not make safe on its own.

**How this fits the relaxed code-state check.** Step 1's check 2 never counts the manifest SQLite files or the definition files the builders write, so step 2 leaving them uncommitted does not fail the next run's pre-flight. On `develop` the builders themselves must be committed, so the manifest is a deterministic function of committed code plus the previous manifest. On a feature branch an uncommitted builder is listed among the uncommitted files, so it is still recorded which builder code produced the manifest. Provenance therefore splits in two: code the analyst writes is covered by a commit (or the dirty record), and inputs picard generates are covered by content hashes in `pipelineProvenance.yml`. Neither needs the manifest committed before the run.

#### P6: Idempotent

A builder script can fail partway, and the manifest it was amending is then half-updated. Step 2 needs a stated answer for how that manifest gets back to a state fit to seal, because step 3 cannot run until it is. The answer is that it is repaired by rerunning, not by rolling back. Suppose the second of three builders fails:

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

Three things would break it. A builder whose output varies per run — a timestamp, a random seed, an unordered list — changes its hash every time and cascades its dependents to `stale` on every pipeline run, so **builders must be deterministic**. ATLAS is the exception by nature: its output depends on the server as well as the code. And the change set must not be treated as the authority, which is why rerun decisions read state instead (P3/P4 above).

#### API consequences

The principles are not neutral about the manifest API. Several of them cannot be delivered by the current surface, and the gaps are not cosmetic — each one is a function signature, a semantic, or a missing function that step 2 needs in order to behave as described. Recorded here so the API work is visible as its own tranche rather than discovered during implementation.

| From | Consequence for the API |
|---|---|
| P2 | **`stopIfExists` stops being a concept.** If every builder's job is to ensure a row points at a definition file, there is one mode and nothing for a flag to select between. The argument comes off `add*()`, and the generated templates stop writing it |
| P2 | **ATLAS fetch splits from ATLAS register.** `addAtlasCohort()` currently does both. Registering must work from the committed JSON with no connection; fetching a newer definition becomes a separate, explicitly invoked function. Until they are split, no ATLAS builder can honour P2 |
| P2, P6 | **Renaming becomes an explicit operation: `renameCohort()`.** Upsert keyed on label means a label changed in a builder forks the cohort — new ID, new file, old row still `active` and still generating. The remedy is a public function that relabels a registered row in place, rather than a second identity column on every contract. It is close to free: `update_cohort_def(cohortId, label = )` already does the write, it is simply private |
| P3 | **The `add*()` calls have to be observable within a run.** An unchanged upsert writes nothing, so a before/after row diff cannot see that a builder claimed a label — which is what P3 needs in order to report a definition an analyst removed from a script, and what distinguishes two builders colliding on one label from one builder re-registering across runs. Step 2 needs a run-scoped claim set, which means either the API records claims or step 2 observes them |
| P3, P4 | **A digest function on the manifest, not a file hash.** The seal, P3's "unchanged run" and `pipelineProvenance.yml` all need one canonical digest over an ordered projection of named columns. Nothing exposes that today, and the available substitute — hashing the SQLite file — is wrong for the reasons given under *What the seal is* |
| P4 | **`databaseId` becomes a column, and generation stops writing status.** Applicability has to be data on the row so that one manifest serves N databases and the per-block digest can be derived; and the stale tier has to stop being a global column that generation clears, or the seal fires on a legitimate skip |
| P4 | **Step 2 returns a sealed object.** A new return type that step 3 consumes, rather than step 3 re-reading the manifest and trusting it has not moved |
| P6 | **A soft-deleted row keeps its label claim.** `find_registered_id()` matches only `active` and `stale`, so re-registering a deleted label inserts a new row with a new ID. Idempotency means a rerun has to recover the original ID, which means deleted rows have to remain findable by label for reuse |
| P1 | **Manifest creation leaves both the builders and the run.** The templates open with `if (!fs::file_exists(...)) initCohortManifest(...)`, and that line goes. `initStudyRepo()` creates both manifests, step 1 requires them, and `initCohortManifest()` / `initConceptSetManifest()` become explicit recovery functions an analyst calls — never something a run calls. A missing manifest is an error naming those functions and `git checkout` as the remedies |
| P5 | **A teardown needs a name.** Rebuilding a manifest from nothing now fails check 6, so the deliberate case needs an explicit function rather than deleting the file — and one that refuses to run on `develop`, since a renumber merged there reassigns ids that released results point at |

`renameCohort()` is worth spelling out, because what it does *not* touch is most of it. It changes the label on a registered row and nothing else — not the ID, not the definition file, not the hash. Leaving the file alone is deliberate: the SQL and derived contracts register a path their builder script names, so renaming the file would break the script that registers it, and the hash is over content, so a relabel moves nothing and reruns nothing. A Capr-generated `json/t2dm.json` holding a cohort now labelled "Type 2 Diabetes" is cosmetic, since the row stores the path. It lands on both manifests: concept sets are label-keyed in exactly the same way, and the parity convention means a method on one class needs its counterpart on the other, so `renameConceptSet()` ships with it.

What no function can do is tell a rename from a new cohort at the moment of the insert. A label matching no row looks identical in both cases, so picard cannot reject the fork as it happens. It can only report it afterwards, and the signature is specific: one addition, plus one registered row that no builder claimed this run. That is the claim set doing a second job, and the remedy is mechanical — delete the new row, run `renameCohort()`, and the builder's new label matches the existing row on the next pass. The ATLAS route is the exception and should stay one: it holds `atlasId` as a locator, so it relabels in place and never forks (#121). A contract that can do better with the information it has should, and normalizing that away to match the others would only restore a bug.

Two of these are breaking changes to a public surface — dropping `stopIfExists` and splitting the ATLAS functions — so they belong with the other V1 API changes rather than being slipped in. The rest are additive, and none of them is reachable before the contract registry exists, which makes item 18 the first dependency of the whole tranche.

#### Additional Items

**What the current code has to change.**

- The builders run once per config block, inside step 3 (`sourceInputBuilderScripts()` inside the `execStudyPipeline()` loop). That breaks P4. The `configBlock` and `pipelineVersion` arguments to `createInputBuilderEnv()` go with the call, and builders become database-agnostic.
- `stopOnError = FALSE` lets step 2 finish with a partial manifest, which P4 cannot allow. The option goes.
- Builders are sourced into the global environment (`source(local = FALSE)`, plus `assign(..., globalenv())`). They move to a dedicated environment.
- Exactly six fixed-name scripts are required. Item 16 replaces that with contracts, and the two changes land together.
- Nothing computes a manifest digest at all; the quantity the seal and the provenance file both need has to be built from scratch (*API consequences*).

**Open considerations.** The direction above is settled; several of its mechanisms are not. These came out of reviewing the draft against the current code, and each is a place where the prose above states something the code does not yet support or the memo does not yet define. They are listed with the evidence so the fix is not re-derived each time. All of them need work before step 2 can be implemented as written.

- **`stale` is a global column tracking per-database state.** P4 settles the part of this that is a wording problem: generation clearing a row from `stale` to `active` is a consequence of generating and not an alteration of the manifest, so the seal's invariant is the narrow one and the digest excludes status. What it does not settle is the column itself. Block 1's generation clears the cascade, so block 2 sees `active` — generation still does the right thing, because the skip decision reads that database's checksum table rather than the status column, but a cascade raised in step 2 is only visible to the first block, and the status stops meaning what it says once N > 1. This is the same disease `databaseId` was introduced to cure for rows, and the stale tier needs the same per-database treatment. It also decides the digest projection, since a per-database status is one that could safely be in it.
- **The manifest digest has no definition, and the obvious one is wrong.** P3's "unchanged manifest digest", the seal, the per-block `cohortRowsHash` roll-up and what `pipelineProvenance.yml` records are all the same quantity under three names, and nothing says what it is computed over. It cannot be the bytes of the SQLite file: page allocation, the freelist and vacuum history all move them, and `syncManifest()` opens a transaction on every pass, so a byte comparison reports a change on a run where nothing changed. It has to be an ordered, canonical rendering of named columns, and *which* columns is the unresolved part — it interacts directly with the previous item, since including `status` makes the seal fire on a legitimate stale-clear. Three of the problems in this list are this definition's absence surfacing in different places, so it is the first thing to settle.
- **ID stability rests on the builders-before-sync order, and hand-written SQL falls through it.** A soft-deleted row does not keep its label claim — `find_registered_id()` matches only `active` and `stale` rows (`R/CohortManifest.R:186`) — so a row `syncManifest()` deleted and a builder then re-registered comes back under a *new* ID, and results from the two runs refer to different `cohort_definition_id`s for the same cohort. Running the builders first avoids it only where the builder rewrites the file before sync can see it is gone, which today means Capr and ATLAS. Under P2's repair it means Capr alone: an ATLAS builder that no longer fetches on every run is in the same position as `sqlCohort`, registering a file it did not write and cannot recreate, so a `json/` or `sql/` folder lost from a clone loses those IDs permanently. Committing the definition files is what closes that, which is why P2 states it as a requirement — but it is a convention, not a mechanism, and the mechanism that would make it one is deleted rows retaining their label claim for ID reuse (*API consequences*).
- **A first run cannot register ATLAS cohorts.** Decoupling fetch from register (P2) means an ATLAS builder points a row at a committed JSON instead of pulling one, so a study whose scaffolded manifest is still empty and has no definition files gives that builder nothing to register, and step 2 cannot finish. Three ways out, none chosen: the ATLAS builder fetches when and only when the file is absent, which puts a network call back in the run but only on the path where nothing else can work; importing ATLAS definitions becomes a prerequisite an analyst performs once, which makes the first run of a fresh clone fail with an instruction rather than succeed; or the JSON is always committed, which is already the rule (P2) and makes the empty-tree case exist only for a study nobody has started yet. The third is probably the real answer and the first is the convenient one.
- **The change-report baseline can fail to exist.** "Since last commit" reads `HEAD`'s manifest with `git show`. Since `initStudyRepo()` commits both manifests, `HEAD` should always have one; the case that remains is a repo migrated from before v1 whose manifest was never committed. The report has to degrade to "everything is new" there, because P5 forbids git being an input to a decision and an erroring baseline read makes it one. Also unverified: whether `gert` can read a blob at a revision at all. The git CLI can.
- **A mass soft-delete is the missing-manifest failure one level down.** With the manifest present but `json/` or `sql/` gone — a bad checkout, a partial clone — `syncManifest()` soft-deletes every row whose file vanished, and those ids are lost (the ID-stability item above). Losing many definition files at once almost always means the checkout is wrong rather than that the analyst removed them, which is the same judgement that made a missing manifest an error. Step 2 should refuse a sync that would soft-delete more than some threshold of rows — at least on `develop` — and say why, rather than complete it. The threshold, and whether it is a count or a share, are open.

### Step 3: Run Study Tasks

In this step we run the picard pipeline per supplied database config block. The execute step is as follows:

1. Prepare the execution environment - define the database configs and the pipeline namespace.
2. Run cohorts and tasks per database config: a) Generate the cohorts - create cohort tables in the write schema and run each cohort in the manifest b) Run the tasks in order and export results to `exec/results`

#### Cohort Generation

The first step in executing the study is to generate cohorts. Cohorts determine the individuals who satisfy cirteria for a population during a period of time. This logic is captured by sql or circe json (a standard cohort builder that serializes to a sql file). Each sql file executed writes results to a specified cohort table that contains `cohort_definition_id`, `subject_id`, `cohort_start_date` and `cohort_end_date`. This serves as the roster of patients who satisfy the criteria to be in a population of interest. With the `subject_id` and date stamps of cohort time we can use this information to join back to the clinical domains of the database and determine whether additional clinical events occurred relative to when they were in the cohort (i.e. drug exposure, condition occurrence, procedure occurrence). Every picard pipeline needs to have a completed cohort table before it begins executing tasks. Each subsequent task uses the cohort table to build a metric from the relation back to clinical domains. Hence why `runStudyTasks()` begins with creating the cohorts.

Note that `runStudyTasks()` takes on a pipeline namespace. A defined namespace will add a snakecase suffix to the cohort table names. For example if the namespace is `ml` then the cohort table will be the name of the cohort table in the config block and the addition of `_ml` to the name. This is important for feature branches where we test the pipeline and we do not want to dirty the cohort table with parallel runs. It also serves as a guard from analysts over-writing each other's cohort tables. On the `develop` branch with no namespace supplied, no suffix is added and the run writes to the primary cohort table named in the config block. Because concurrent develop runs therefore share one table, a lock is required rather than optional, and `checkStudyState()` is where it belongs — check 8a already reserves `exec/results` against collision, and a cohort table lease is the same guarantee one layer down.

Cohort generation takes a long time to instantiate. Pipeline reruns can occur many times and dont want to rerun cohort queries. Therefore cohorts generation is hashed to gauge changes to the file. If the file changes than the cohort query should run fresh, but if no change occurs then it should be skipped to save computation. In cohort generation the file hash is saved in the database in a checksum table. It is also possible to have dependent cohorts. These cohorts are built off an existing cohort (for example persons in cohort 1 who never had cohort 2 at baseline). We need to ensure that dependent cohorts are built after their parents have already been established in the cohort table. The cohort manifest class helps track hash changes from the local file system to the database and properly orders generation so that dependents are built after parents.

#### Task Execution

In picard, tasks are R files in the `analysis/task` folder. These files are named sequentially using a 01, 02...etc pattern. Task files have a special `!||...||!` pattern that is replaced by the current config block needed to execute the task. Task files are reviewed to ensure that this special pattern is not corrupted. The function that runs the R script is the internal `execute_task()`. This function first, replaces the special pattern with the config block; then it parses the R expressions in the file and finally evaluates the expressions in an execution environment. Currently this execution environment is the global environment but this will be ammended so that the scripts runs an isolated environment. Each task script creates an output folder that matches the task name and order where the function should save results under `exec/results`. Two features that are missing are:

- confirmation that results were saved to the output path ==> warning if a function does not save to the output path; could be a flawed function
- additional checking confirming the shape of the output ==> ensuring the script fulfills its contract with valid output. The analyst must pre-register the output shape in the pipeline.

Note that the `execute_task()` now simply records the task execution it no longer decides whether a task should run or not since this is handled by the pre flight checks.

### Step 4: Run Study Post-Processing

The last step of the pipeline tier is `runStudyPostProcessing()`. It takes the per-database, per-namespace results in `exec/results` and prepares them for consumption: merging across databases, formatting, and recording what the run was. Its output is in two parts that are worth naming separately, because only one of them is committed.

**The data product** lands in `exec/export/{namespace}/` — local run output, inside the gitignored `exec/`. Step 4 writes it on every branch and every run, overwriting that namespace's previous product; namespacing it like `exec/results/` means a run on `develop` does not overwrite a feature branch's product. It contains:

- the merged task results — `importAndBind()` across the databases the run covered
- whatever `pretty/` produced, which formats those files in place
- the reference and QC files: `databaseInfo.csv`, `cohortManifestSnapshot.csv`, `schema_review.csv`, `qc_*.csv`
- the `egp.md` snapshot, so the product ships with the plan it was run against

**The record** is `dissemination/pipelineProvenance.yml`, written once, at the root of `dissemination/`, and committed by step 5 on every branch. It is not copied into the export: there is one record per run and it lives in git. The data meets its record again only when it leaves the machine — step 7 places a copy beside the product in an external store, and with a git store the two already sit side by side in `dissemination/`.

#### The repo keeps the record, not the data

This is the structural decision of step 4 and everything else in the step follows from it.

Committing the export made git the version store: `git show v1.2.0:dissemination/export/...` retrieved a past release and the tag was the handle. It works, and it stops working quietly — the size of an export is not something picard controls, anything committed stays in git history permanently, and most of the machinery around the export existed to manage the consequences (the server-side merge guard, `dropExportFromBranch()`, the rule that feature branches never commit it).

So the export is local run output and **`pipelineProvenance.yml` is the committed artifact**. It is a few kilobytes of text and it already carries everything needed to tie results to the code that made them: the commit and dirty flag, the environment, the input digests, the per-database cut, and a `sha256` for every merged result file. The link runs both ways. From the code: tag → commit → record → hashes, and hashing a set of files confirms they are that run's results. From the data: the record beside it names the commit, and checking that commit out recovers the code. Because the check is a hash comparison it works on any copy, including one a partner received outside the repo entirely. This is the DVC pattern — content hashes in git, data in a remote — and the one Git LFS, orderly2 and MLflow all arrive at from different directions.

**Step 4 always writes locally and never ships.** The export is a real folder on disk after every run, on every branch, with no configuration and no external dependency. Moving that product to a durable location — a shared drive, an S3 bucket, a results database — is a **separate explicit act, outside the pipeline tier**, performed when a study wants it. Three things follow from keeping it out of step 4:

- **No pipeline step depends on store infrastructure.** Check 8c tests that `exec/` is writable, which is a local disk question. If step 4 wrote to a store, the pre-flight would have to test that the store is reachable and writable and that its credentials resolve, and a network outage would fail a run whose results were already computed.
- **The merge cannot be lost to a transport failure.** Merging is expensive and the files are large; a failed upload after a successful merge leaves the product intact on disk to be shipped again.
- **`pretty/` keeps working on local files.** The formatting scripts run in place against `exec/export/`, which is the contract they already have, rather than against a remote path.

Shipping is **step 7, `shipResults()`** — a step of the run, but above the pipeline tier and after the product is final and recorded. The three arguments above are about where in the pipeline shipping must not sit, not about whether it belongs in the sequence at all, and none of them applies to a step that runs once the merge is complete and the record committed: a failed upload there loses nothing, and its reachability check is its own rather than the pre-flight's. Step 7 is specified under *Step 7: Ship Results* below.

Step 5 runs `verifyResults()` over the export before it commits the record, which makes step 7's job narrow: copy a product that has already been verified to a location, and put a copy of the record beside it.

Two further open items the store raises, both outside step 4 but not outside v1. Feature runs accumulate in a store under their run IDs, so something has to own retention. And the data now leaves the repo boundary by design, which makes small-cell censoring (`minCellCount`, as the OHDSI tools apply it before export) more pressing rather than less — that is D17's territory, and it belongs before merged files are written anywhere rather than before they are shipped.


#### Provenance: `pipelineProvenance.yml`, and what `NEWS.md` says instead

Provenance has two audiences and therefore two artifacts, with one source of truth between them.

`pipelineProvenance.yml` is written once by step 4, into `dissemination/`, and it is a **snapshot**: absolute values, complete, no history. It answers *what exactly produced this?* `NEWS.md` is written at step 5 on the release lane and is a **diff**: what changed since the last release, and why. It answers *what changed?* Both will mention the CDM cut, and that is not redundant — the provenance file states `omop_202610` as a fact, NEWS says "re-run on the 202610 cut" as the reason this release exists.

The rule that keeps them honest is that **no fact is authored twice.** Where a value appears in both, step 5 generates the NEWS provenance stanza from the provenance file rather than the analyst typing it; the analyst writes the prose around it. A hand-typed schema name in NEWS that disagrees with the one the run actually used is worse than no note at all.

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

The `files:` block hashes the **merged result files only** — not the reference, QC or provenance files, which carry timestamps by construction and would change on every run regardless of the data. It cannot hash itself, and does not need to: it is committed, so git is what vouches for it. Because hashes can only be taken once every file is final, writing it is the **last** action of step 4, after `importAndBind()` and after the `pretty` scripts have formatted the product in place.

The hashes are what the whole design rests on, and keeping the export out of git raises their importance rather than lowering it. Before, they made the release integrity check real — `export/` was a committed folder an analyst could edit, and nothing else distinguished a file picard wrote from one opened and corrected by hand. That use remains. But now they are also **the only description of the data product that survives in git**, so they carry the job git history used to do: confirming that a given set of files is this release's results. That is what makes them checkable on any copy, including one a partner holds outside the repo, and it is why `verifyResults()` is a public function rather than an internal of the release step. They also still answer the question a new data cut raises — whether re-running on `omop_202610` changed anything — by comparison rather than by reading a diff of merged CSVs.

> **Open question — narrowed.** What does step 5 do when a hash does not match? A hard exit is right for a release lane: the product no longer corresponds to any run, so the release would be unprovenanced. The counter-case used to be the analyst who legitimately hand-patched a value in a committed CSV, and keeping the export out of git mostly retires it — the export is local run output now, nobody reviews it in a diff, and hand-patching it is a stranger act than it was. What replaces that case is narrower and more mechanical: a `pretty/` script that writes to `export/` after the hashes are taken, or a step 6 publish target that writes back into the product it was supposed to only read. Both are bugs, and a hard exit reports them. So: **hard exit, and the message should name the file whose hash moved**, since that points straight at whichever script wrote it.

**One manifest, N digests.** There is a single cohort manifest for the whole study — database-specificity is a `databaseId` column on each row, which is what lets step 2 be one fixed point rather than N of them. What varies by database is the *digest*, not the file: a block's hash is taken over the rows with a null `databaseId` together with the rows carrying that block's id, so editing an Optum-only cohort does not rerun every task on CPRD. All N digests come from one pass at the end of step 2, so there is no rehashing — just N subset hashes instead of one total. The provenance file records both: `inputs.cohortManifestHash` is the whole file as step 2 sealed it, and each block's `cohortRowsHash` is the slice that actually governed its run.

Three properties that shape buys. **Per-database nesting is the point** — the cut, the cohort table, the namespace and the manifest hash all vary by block, which is exactly what a flat row cannot carry. **`status` and `inheritedFrom` make skips auditable**: a release contains results for tasks that did not run in it, and the provenance file says which earlier release produced them, so the question the ledger answers inside the repo has an answer outside it too. **It travels with the data when the data leaves**: step 7 places a copy beside the product in an external store, so a partner who receives only the data product still holds the full provenance. The record itself sits in `dissemination/` rather than at the repo root beside `NEWS.md` because it belongs to the data product, not to the repo — and with a git store it sits directly beside `dissemination/export/`.

**Additional Notes**

- The export lives in `exec/export/{namespace}/`, gitignored and overwritten per run within its namespace. It is local run output, not a committed artifact; with a git store, `dissemination/export/` holds the last release's copy, written only by step 7.
- Post-processing runs on any branch except `main`, and does not vary by branch at all: the export is overwritten and `pipelineProvenance.yml` is written, everywhere. Step 4 writes the record; **step 5 commits it.** Nothing about what step 4 does depends on where the run will end up.
- **Old way:** the export was committed and the release step put it in git under a version tag, which made git the version store for results. That is retired; see *The repo keeps the record, not the data*. The committed artifact is `pipelineProvenance.yml`, and the data reaches a durable location through step 7.
- **Old way:** - before we required that a study hub be built at the end of pipeline run but this is no longer the case. Instead publishing results are now optional via `prepareForPublish()` which creates an analysts determined aesthetic layer to the results (i.e quarto, streamlit, shiny, power point, or excel book). Organizations may choose to require a publish step because it can make qc of results easier; for example a quarto study hub is built to review results from the pipeline run.
- Step 4 is where the data becomes consumable, which is why the aesthetic layers sit above it: a pipeline must not re-run because of a rendering issue. It is no longer the *terminus* — step 5 is, because a product nothing recorded is a product the repo cannot refer to.

### Step 5: Close Study Pipeline

Step 5 closes out the run by committing what it produced. It is the last step of the pipeline tier and it runs on every branch, which is the point: a run that merged results and wrote a provenance record but committed nothing has left the repo unable to say what it did.

**One rule governs it and step 6 both: each step commits what it owns, immediately after producing it.** Step 5 commits the pipeline's output; step 6 commits the publish sources it regenerates. Neither commits on the other's behalf. The alternative — one closing commit at the end of the run that sweeps up everything — is what the earlier draft of this design had, and it fails on two counts. It has to ask whether publish ran before it knows what to stage, so "publish is optional" becomes a condition the committing step must evaluate rather than a property that needs no handling. And it cannot work at all in this order: step 5 runs *before* publish, so a commit there has nothing of publish's to carry.

The step in order:

1. **Verify the product against its record** — `verifyResults()` over `exec/export/{namespace}/`, confirming the merged files still hash to what step 4 wrote. This is the integrity check that used to sit at the top of the release step, moved here because this is the first step that commits and a record committed against a product that moved is worse than no record.
2. **Commit `dissemination/pipelineProvenance.yml`** to the current branch.
3. **On `develop` only, and before 2:** bump the version in `study.yml`, write `NEWS.md`, cut `release/x.y.z` from `develop`, and commit the record, `NEWS.md`, `README.md` and `study.yml` onto the release branch rather than onto `develop`.

**Why the release branch is cut here.** Everything after step 5 commits, and on the release lane those commits cannot go to `develop`, which organizations generally protect. Cutting the branch at the first step that needs to write keeps one rule true on every branch instead of making step 5 mean different things depending on where it runs. It also puts the version bump in the right place: the memo's existing requirement is that the bump precede the commit, so the version a release claims is the version it contains — and step 5 is now the first commit, so the bump comes with it.

**Why `NEWS.md` is written here rather than at step 7.** Step 6 regenerates `news.qmd` from `NEWS.md`. If NEWS were written after publish, the published site would render the previous release's notes. The ordering constraint is the publish target's, not the release step's.

**What it must not commit.** The path list is picard's and the step stages nothing outside it. Anything else dirty in the tree is **reported and left alone** — most importantly an authored file an analyst edited while the run was going, which must never be swept into a commit that attributes the results to it. On `develop` that case is an abort rather than a warning, since the release would otherwise claim a code state that is not the one that ran; check 2 has already hard-failed such a run before it got this far, so reaching step 5 with dirty authored code means it was edited mid-run.

**On the timestamp.** `pipelineProvenance.yml` carries `generated:`, which moves on every run, so step 5 always has something to commit — one commit per run, per branch, even when a run skipped every task and changed nothing. That is accepted rather than engineered around: the history of runs is worth having, and suppressing a commit when only the timestamp moved would mean a run that genuinely did nothing leaves no trace that it happened. What the step does owe is legibility, so **when the timestamp is the only field that moved, it says so** — in the commit message and in the console — rather than presenting a no-op run as though something changed:

```
closeStudyPipeline()
#> ✔ Recorded run 2026-12-14T09-31-02_9f3c1ab on feature/ml-new-outcome
#> ℹ Only executionTimestamp changed; every task was skipped and no result file moved.
```

This is the same disease as X-12, treated differently and deliberately. X-12 was a timestamp forcing a diff on a *data product* that was committed, where the diff was pure cost. Here the committed thing is the record of a run, and a run having happened is the information.

### Step 6: Prepare for Publish

Step 6 is optional and it is the only step that is not about correctness. The pipeline is finished at step 5 — the export is the data product, the record of it is committed, and both stand on their own. Step 6 is the aesthetic layer: how that product is *presented*, whether as a Quarto site, a Shiny app, an Excel workbook or a slide deck. Nothing downstream depends on it for correctness, which is deliberate, because a release should never be blocked or re-run over a rendering problem.

**Optional by construction, not by conditional call.** `executeStudyPipeline()` calls `prepareForPublish()` unconditionally, and the function no-ops when `dissemination/publish/` holds no targets — reporting that it found none rather than failing or passing silently. A study with no publish target has nothing to configure, nothing to comment out, and nothing to remember six months later when it adds a Quarto target. Two kinds of optionality run through steps 6 and 7 — step 6's is *configuration* (has this study declared a target?) and step 7's is *branch* (can a release be cut here?) — and both resolve inside the function, because both are conditions picard owns and can evaluate.

**It commits its own sources.** The targets regenerate tracked files — `index.qmd`, `news.qmd` and `egp.qmd` live in a target's *source* folder, which is committed — so step 6 stages and commits `dissemination/publish/*/` and nothing else. That is the same rule step 5 follows, applied to the thing step 6 owns. A target that regenerates its sources unconditionally will therefore commit on every run, so write-if-changed belongs here as much as it does on the record: unlike the provenance timestamp, a `.qmd` identical in content has no information in its rewriting, so there the suppression is free and correct.

One consequence of committing here rather than at step 7: on the release lane, step 6 commits onto the `release/x.y.z` branch step 5 cut. That is what keeps it off a protected `develop`, and it is why step 5 has to precede publish rather than close out the run after it.

A study declares which publish types it wants, and each type gets its own folder under `dissemination/publish/` with its sources separated from its build output, so gitignoring build output is one rule rather than one rule per target. Each type also has structural requirements picard can check and scaffold: a Quarto target needs a `_quarto.yml` and a set of `.qmd` files in the shape the study hub already uses, a workbook needs its sheet-building scripts, a deck needs its layout. `makePublishTarget()` initializes that structure, and step 6 verifies it is intact before running anything.

**What picard supplies, and what the analyst supplies.** Picard brings the scaffolding and the checks. The analyst brings the code that turns an export into something worth looking at — which tables become which figures, how a result is labeled, what belongs on a slide. That division is unavoidable: the aesthetic layer is study-specific in a way the merge is not, and picard cannot guess the presentation a given study wants. Expect to write the formatting; expect picard to have set the folder up and to tell you when something required is missing.

Both `pretty` and a publish target's `R/` hold analyst-written formatting code, and the line between them is whether the change belongs in the data product: `pretty/` runs inside step 4 and shapes what the export *is*, so every consumer gets it, while a target's scripts run in step 6 and shape only how one presentation reads. A column rounded to two decimals because that is the reported precision is `pretty`; the same column rendered as a bar chart is the Quarto target's.

Step 5 reads the export and never writes to it. That matters more than it sounds: `pipelineProvenance.yml` hashes the merged result files at the end of step 4, so anything step 5 changed inside `exec/export/` would make those hashes stale and the step 6 integrity check fail — and with the data no longer in git, a stale hash is not a cosmetic disagreement but the loss of the only link between a release and its results. Formatting output belongs under the publish target, not back in the data product. Step 5 reads `exec/export/` locally, not a store: the product is on disk after step 4 regardless of whether it was ever shipped, so publishing has no external dependency either.

This step is the least developed part of v1 and is expected to grow. Steps 1 through 5, plus steps 7 and 8, are what v1 is about — they decide whether a run is correct, reproducible, retained and releasable. Step 6 decides whether it is pleasant to read, which is worth doing well but not worth holding the release tier for. Organizations that want a presentation layer required can make it required for themselves; picard's position is that it stays optional, and that the set of publish types it understands will widen over time.

### Step 7: Ship Results

Step 7 puts the data product somewhere durable. The pipeline produced it in step 4 and recorded it in step 5; it lives in `exec/export/`, local run output, so without this step the product exists only on the machine that ran the pipeline. `shipResults()` copies it to a **results store** and, for a store outside git, puts a copy of `pipelineProvenance.yml` beside it, so the data travels with its own provenance and `verifyResults()` works on the copy.

**Optional by construction, like publish.** A study with no store declared ships nothing, says so, and carries on. There is no flag and nothing to comment out.

**What it needs:**

| Piece | |
|---|---|
| Store location | A reserved key in `study.yml` (the *More on `study.yml`* section anticipates exactly this), with any credentials in `secrets.yml` — never in the committed file |
| Layout | `{store}/{projectName}/v{version}/` for a release, `{store}/{projectName}/{namespace}/{runId}/` for a feature run |
| Write-once releases | A release location that already exists is an error, never an overwrite. This is the guarantee git history used to give |
| A copy of the record | Written beside the data in an external store, so a recipient who gets only the product can still verify it. A git store needs none: the record already sits beside `dissemination/export/` |

#### Git is a store backend

The store is a backend rather than a particular technology — a shared drive, an S3 bucket, a results database, or **git itself**. A study that wants its results in the repo configures the store as git, and step 7 copies the release's product from `exec/export/` into `dissemination/export/` and commits it on the release lane. That folder exists only for a git store, and only step 7 writes to it.

This is what makes the release gate affordable. Without a git backend, requiring a store on the release lane means *buy infrastructure or accept unretained releases*; with one it means *pick a backend*, and a study whose export is a few megabytes — D16 measured 5.0M on a known-large study — needs nothing external at all. It is also the backend where write-once is free rather than enforced, since git history is immutable.

**A git store is release-only by nature.** The layouts above are version-keyed for a release and run-ID-keyed for a feature run, and git has no sensible run-ID layout: every feature branch committing its export is precisely the conflict that keeping it in `exec/` removed. So with a git store a feature run ships nothing, exactly as it does with no store — and because a feature run writes only to `exec/export/`, it never touches the tracked `dissemination/export/` either, so the working tree on a feature branch stays free of data. That is the right outcome rather than a limitation — feature results were never meant to be durable.

**No consequence for `.gitignore`.** An earlier version of this design kept the working export at `dissemination/export/` and gitignored it, which forced a choice on a git backend: force-add the export, or make the ignore rule depend on the configured store. Moving the working product into `exec/` removes the choice. `exec/` is ignored and `dissemination/` is tracked in every study, whatever its store, so `.gitignore` never changes when the store does — there is no file whose ignore status contradicts a code path that commits it.

What a change of store does still require is handling the tracked folder. Switching away from git should remove `dissemination/export/` in a commit, with a note in NEWS, rather than leave the last git-shipped release sitting there looking current. Switching to git starts the folder empty; earlier releases stay in the store they were shipped to.

#### Why ship precedes promote

With a git store, shipping *is* a commit, so it has to happen before the tag or the tag does not contain the export. Rather than making the step order depend on the backend — which is the conditional sequencing this design has been removing everywhere — the order is fixed: **ship always runs before promote, for every backend.** Nothing about an S3 upload objects to happening before a tag, since the store path is keyed on a version known since step 1.

The ordering is also the better one independent of git, because the two failure modes are not symmetric:

| Order | If the second act fails | Result |
|---|---|---|
| ship → tag | tag fails | Data in the store, no tag. Recoverable: re-run, and step 7 finds the release already shipped |
| tag → ship | ship fails | **A tagged release whose data is nowhere.** Precisely the state the retention gate exists to prevent |

A tag is a claim that a release exists. Making it after the data is in place means the claim is true when it is made.

### Step 8: Promote Release

Step 8 runs on `develop` and nowhere else. On a feature branch steps 1 through 7 are identical and step 8 does no work, so nothing about the analysis differs by branch — the branch decides one thing only, whether a release can be cut. It is no longer the only step with a branch precondition: step 5 has one too, since cutting the release branch is now its job, and a git store makes step 7 release-only as well. What is distinctive about step 8 is narrower — it is the only step that touches the remote.

**It is still called.** `executeStudyPipeline()` calls `promoteRelease()` on every branch and the function evaluates its own precondition, so nothing in the template carries a branch test (item 1). Off `develop` it reports what it skipped and why rather than returning silently, because a step that quietly does nothing is indistinguishable from one that failed:

```
#> ℹ Step 7 — on feature/ml-new-outcome, so no release is cut.
#>   The run is recorded in dissemination/pipelineProvenance.yml on this branch.
```

`release/*` never reaches here: check 1 rejects the branch before step 1 finishes.

**What the tag points at.** Step 4 writes the product to `exec/export/` on every branch, and that is local run output; what enters git is `pipelineProvenance.yml`, committed by step 5 — plus, for a git store, the copy step 7 commits to `dissemination/export/` — and the tag step 8 creates points at the branch tip that carries them. So for most studies a tag no longer retrieves a release's files, it identifies them: `git show v1.2.0:dissemination/pipelineProvenance.yml` gives the commit, the environment, the input digests, the per-database cut and a `sha256` per merged file, and `verifyResults()` confirms that a given copy of the data is that release. The handle is the same; what it resolves to is a description rather than the bytes.

This is the one place where a reader coming from an earlier picard will expect something that is no longer true, so it is worth stating flatly: **`git show v1.2.0:dissemination/export/...` does not work, by design, unless the study's store is git.** Recovering a release's data means either fetching it from the store step 7 shipped it to, or checking out the tagged commit and re-running the pipeline — which the record guarantees is possible, since it names everything the run depended on. Re-running is the fallback that makes the whole arrangement defensible, and it is only as good as the environment pinning behind it, which is why check 4 is three checks rather than one.

```
         step 5                   step 6      step 7      step 8
         cut + commit             commit      ship        tag      open
develop ──► release/1.2.0 ────────► publish ──► store ──► v1.2.0 ──► PR ──► main
   ▲         provenance + NEWS      sources                                (read-only)
   │         + study.yml
   └──────────── on.exit (the wrapper): back to develop, success or failure ─────
```

**The step in order — and it is short now:**

1. **Check the release is retained** — the data product is in the store, or the study declared none.
2. **Tag** the release branch's last commit `v{version}`.
3. **Open a draft PR** from the release branch into `main`.

Everything a release used to do here has moved to where it belongs: the integrity check to step 5, which is the first step that commits; the version bump and `NEWS.md` to step 5, because the bump must precede the first commit and NEWS must precede the publish render; the branch cut to step 5, so nothing after it commits to a protected `develop`; the data itself to step 7; and the return to `develop` to the wrapper, whose window now spans everything after the cut.

**So does the step still need to exist?** Yes, for one structural reason: **a tag has to be the last thing that happens.** It names a commit, and steps 6 and 7 both commit after step 5, so a tag created any earlier would point at a release missing its publish sources or its data. The PR has the same constraint. Both are also the only outward-facing acts in the whole run — they touch the remote, another person sees them, and they are the hardest to undo — which earns a distinct step even at two operations.

The name survives the shrinking. `promoteRelease()` is accurate: opening the pull request into `main` *is* the promotion, and the tag is what makes the thing being promoted addressable. What it no longer does is *build* the release — step 5 does that, and step 7 puts the data where it belongs.

#### The retention gate

Step 8's first act is the answer to the question keeping the export out of git raised: with the data out of git and shipping optional, what stops a release being tagged whose results exist nowhere? The gate does. **Step 8 refuses to tag a release whose data product is not in a store** — the release would otherwise be a claim about results that cannot be produced, and a tag is supposed to mean the thing exists.

The gate is affordable because of the git backend (*Step 7*). Without it, requiring a store on the release lane would make external infrastructure a dependency of the release path — the thing keeping shipping out of step 4 was meant to avoid. With it, satisfying the gate is a configuration choice available to every study, including one with no infrastructure at all.

**A study that declares no store passes the gate and is told what it is accepting**, because refusing outright would make a store mandatory rather than defaulted, and that is a heavier position than this design wants to take:

```
#> ! No results store is configured; v1.2.0's data product exists only in
#>   exec/export/, which is local run output. The record names its hashes,
#>   but recovering the data means re-running against omop_202610.
```

That warning is the honest statement of the residual risk, and it is a real one: re-running is the designed fallback, but it assumes the CDM cut is still there. Cuts rotate and are eventually dropped, so the fallback degrades over exactly the timescale where retention matters most. A study that intends its releases to outlive a cut should configure a store, and `study.yml` is where it says so.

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

Grouped by area and numbered for reference. The numbers are not a priority order, and the items are mostly independent — **the exception is the first group**, where items 1 through 4 are one decision taken in four parts and none of them stands alone. Everything in the other three groups can land on its own.

### The shape of a run

The structural tranche: what a run *is*, what it produces, and what of that enters git. These four items are the largest change in v1 and they interlock — the wrapper exists because the steps hand objects to each other, step 5 exists because the record is the committed artifact, step 7 exists because the data is not, and keeping the export out of git is what makes the last two necessary. Items 5 through 7 are consequences of the same direction, settled earlier and still correct.

**1. `executeStudyPipeline()` is new — the whole run as one call.**

All eight steps get a wrapper, and it is the single call `main.R` makes. The step functions stay exported and standalone, so this is additive rather than a replacement, but the supported way to run a pipeline is one call.

It exists for two reasons. The first is the **handoff**: the task plan, the sealed manifest and the resolved run identity all travel between steps, and as separate calls in `main.R` each is a binding in the analyst's workspace between one step and the next. That is what forces step 3 to re-read the manifest and trust it (P4's consequence), and it is why "the plan is frozen" is otherwise a convention about who may touch a file rather than a property of an object. The second is **cleanup**, and it is what decides the wrapper's span: the cohort table lease and connection teardown need releasing from step 1 to the end of the run, and the return to `develop` needs to cover everything from step 5's branch cut onward — which includes publish, ship and promote. Neither window fits inside a step, and the second is why the wrapper covers all eight rather than stopping at the tier.

`main.R` becomes one call, identical on every branch:

```r
executeStudyPipeline(configBlocks = c("omop_a", "omop_b"))
```

Steps 6 and 7 are inside it, called unconditionally and no-opping loudly when they do not apply. `configBlocks` defaults to every non-`default` block in `config.yml`, so the one varying argument is a convenience rather than a requirement.

What this does **not** do is make calling the steps individually impossible, and the memo should not imply otherwise. It makes the correct path the easy path. The honest version of the guarantee is that a run *through the wrapper* has an unbroken chain from check to recorded product; a run assembled by hand does not, and picard cannot tell the difference after the fact.

Three obligations come with it: the abort must name the failing step and say what survived, the `cli` step banners move out of the template and into the wrapper, and the documentation has to point iterating analysts at `executeTaskFile()` (item 12) rather than leaving them to rediscover the step functions as a workaround for re-entering the checks on every fix-and-rerun cycle.

**2. `closeStudyPipeline()` is new, and `promoteRelease()` shrinks to two operations.**

A fifth step joins the pipeline tier: `closeStudyPipeline()` commits what the run produced, on every branch. It exists because the data product is gitignored and the record is the committed artifact, so a run that stopped at step 4 produced nothing git can see — the tier has to end at a commit, not at a file.

The rule it introduces is that **each step commits what it owns, immediately after producing it.** Step 5 commits `dissemination/pipelineProvenance.yml`; step 6 commits the publish sources it regenerated. Neither commits for the other, so "publish is optional" stops being a condition the committing step has to evaluate and becomes a property that needs no handling.

On `develop`, step 5 does three further things before that commit: bumps the version in `study.yml`, writes `NEWS.md`, and **cuts `release/x.y.z`**, committing onto the release branch rather than onto `develop`. The branch cut moves here from step 7 because every commit after step 5 has to land somewhere, and on the release lane that somewhere cannot be a protected `develop`. The bump follows the branch cut for the reason it always had — it must precede the first commit — and `NEWS.md` follows it because step 6 renders `news.qmd` from `NEWS.md`, so NEWS written after publish would publish the previous release's notes.

What is left of `promoteRelease()` is **tag and open the PR**. It survives as its own step because a tag has to be the last thing that happens — step 6 commits after step 5, so a tag created any earlier would point at a release missing its publish sources — and because tagging and PR-opening are the only outward-facing, hardest-to-undo acts in the run. The integrity check moves to step 5, the branch cut moves to step 5, the version bump and NEWS move to step 5, and the return to `develop` moves to the wrapper, whose `on.exit` now has to span publish.

This is the largest restructuring of the run in v1 and it changes the step count: **eight steps, with the pipeline tier being 1 through 5.**

**3. `shipResults()` is new — step 7 — and step 8 gates the release on retention.**

The data product reaches a durable location through a step of its own. `shipResults()` copies the product from `exec/export/` to a **results store** declared in `study.yml` and, for a store outside git, puts a copy of `pipelineProvenance.yml` beside it, so the data travels with its own provenance and `verifyResults()` works on the copy. Like publish, it is optional by construction: a study with no store ships nothing and says so.

**The store is a backend, and git is one of them.** A shared drive, an S3 bucket, a results database — or the repository itself, in which case step 7 copies the product into `dissemination/export/` and commits it on the release lane. That backend is what makes the retention gate affordable: requiring a store on the release lane would otherwise mean external infrastructure is a dependency of releasing, and with git available it means picking a backend instead. A git store is release-only by nature, since the feature-run layout is run-ID-keyed and git has no sensible one.

**Step 7 runs before step 8, for every backend.** With a git store shipping *is* a commit and must precede the tag; rather than making the order backend-dependent it is fixed, and the fixed order is the better one regardless. Ship-then-tag fails to a store holding data for an untagged release, which a re-run resolves. Tag-then-ship fails to a tagged release whose data is nowhere, which is the state the gate exists to prevent.

**The gate.** Step 8 refuses to tag a release whose product is not in a store. A study that declared no store passes but is told what it is accepting — that the data exists only in local run output and recovering it means re-running against a CDM cut that will eventually be retired. Warning rather than refusing there keeps the store defaulted rather than mandatory.

`.gitignore` does not depend on the store. The working product lives in the gitignored `exec/` for every backend, and the git backend's copy lives in the tracked `dissemination/export/`, which only step 7 writes — so no ignore rule changes when a study changes store.

**4. The export moves into `exec/`, and `pipelineProvenance.yml` is the committed output.**

The data product stops entering git by default, and stops living in `dissemination/`. Step 4 writes it to `exec/export/{namespace}/` on every run and every branch — always locally, with no configuration and no external dependency — inside the already-gitignored `exec/`, which becomes the folder for all local run output. The only pipeline output that reaches a commit by default is `dissemination/pipelineProvenance.yml`, written once and carrying a `sha256` for every merged result file. The product reaches a durable location through **step 7, `shipResults()`** (item 3), and `verifyResults(path)` is the public function that checks a copy of the data against a record. The reasoning is in *The repo keeps the record, not the data* under step 4. A study whose configured store is git keeps a committed copy as an opt-in: step 7 copies the release's product into `dissemination/export/` and commits it on the release lane, and that folder exists only for such a study. `.gitignore` is identical either way.

What this withdraws is more than it adds: the proposed `dropExportFromBranch()`, the server-side check rejecting pull requests into `develop` whose diff touches the export, the `createPullRequest()` local pre-check that mirrored it, and the branching rule that picard never commits the export on a feature branch. `git show v1.2.0:dissemination/export/...` keeps working only for a study with a git store; for every other study it is the one break a reader coming from an earlier picard will trip over. Anything that read the export from `dissemination/export/` after a run now reads `exec/export/{namespace}/`.

Two consequences for consumers. Step 5 commits `pipelineProvenance.yml` instead of the export, so **a release tag resolves to a description rather than to files** unless the store is git. And a study that configures no store retains its results nowhere durable — closed by the step 8 retention gate (item 3), which refuses to tag an unretained release and warns rather than refuses when no store is declared.

**5. `qc_processMeta.csv` is replaced by `pipelineProvenance.yml`.** 

The old file held the right idea in a shape that cannot express per-database nesting — it could record how many databases ran, but not which data cut each of them read from. The replacement is the run's full provenance record, and it loses the `qc_` prefix because provenance is the record rather than a test of it. Anything consuming the export by filename changes.

Under item 4 this file takes on a second job it did not have when this item was written: it is the **only** pipeline output that enters git, so it is both the description of a release and the thing the release tag points at. It is written once, to `dissemination/pipelineProvenance.yml`, and committed; step 7 places a copy beside the data only when shipping to a store outside git.

**6. Remove the test-mode shadow.** 

`testStudyPipeline()` and `runTestPostProcessing()` are deleted, along with the `skipInputBuilders` flag. Test mode existed as a parallel universe — its own cohort tables, result folders, version namespace, branch rules and cache behavior, two public wrappers over one `execute_pipeline()` — because the real run was not safe to re-enter. Namespacing provides the same isolation without the parallel universe: no mode flag, no duplicate functions, and a run that can be repeated.

**7. `pipelineVersion` → `pipelineNamespace`.** 

Separates two ideas the old name conflated: the study's release version, and the isolation key for cohort tables and result folders. The namespace never affects the release version, which is bumped only by `promoteRelease()`. It always fills the same two slots — a suffix on the cohort table, and the namespace folder in `exec/results/{db}/{namespace}/{taskName}/` — so nothing downstream has to ask which kind of value it received. Every namespace value is snake_cased by one rule, whether it came from a branch name or a version. Only the default varies, and the user can always set it explicitly on any branch. On `develop` there is no default: **null is the production namespace**, so no suffix is added, the run writes to the primary cohort table named in the config block, and the results land in `exec/results/{db}/1_2_0/{taskName}/`. On a feature branch the default is the branch name in snake_case, so isolation on a shared `workDatabaseSchema` cannot be forgotten. (`main` needs no rule — it is read-only and never runs a pipeline.) Null applies at the API surface only: `task_run_history.csv` records the version cut in its `pipeline_namespace` column rather than a null, both so the identity key never holds an `NA` that no comparison can match, and so the ledger says which release a skipped task inherited its result from. The ledger renames its column accordingly: `pipeline_version` becomes `pipeline_namespace`, since that is what it always held.

### Step and argument names

**8. `execStudyPipeline()` → `runStudyTasks()`.** 

"Pipeline" names the tier — steps 1 through 5 — so no individual step may claim it, and the tier itself takes it as `executeStudyPipeline()` (item 1). The one exception is `closeStudyPipeline()`, whose object is the run itself rather than a sub-artifact of it (item 2). Step 3 generates cohorts and runs tasks; cohort generation is a prerequisite of task execution rather than a peer of it, so it belongs inside the step rather than in its name.

The verb changes too, and that is the whole reason this is not `executeStudyTasks()`. Since a step is identified by its noun, the verb carries no information and is free to spend on distance: `executeStudyTasks()` would sit one word from `executeStudyPipeline()`, in the same file, with the deleted `execStudyPipeline()` as a third near-homonym living in every pre-v1 study repo. `runStudyTasks()` shares its verb with `runStudyPostProcessing()` instead, which is harmless — adjacent steps with different nouns are not confusable, whereas two names differing only in their last word are.

**9. `sourceInputBuilders()` → `buildStudyInputs()`.** 

Names the outcome rather than the mechanism, matching `runStudyPostProcessing()`. Step 2 sources the input builder scripts in dependency order to populate the cohort and concept set manifests that `runStudyTasks()` consumes. "Inputs" rather than "manifests" keeps step 2 distinct from manifest management, which is a separate non-pipeline activity with its own documentation.

**10. `preFlightChecksForStudy()` → `checkStudyState()`.** 

Shorter, and it names the artifact the step owns — the state of the study repo — rather than the mechanism it uses to inspect it. "Pre-flight checks" is the activity, not the thing; it survives as informal prose. The name also reuses the "state" vocabulary already in `validateCodeState()`.

**11. `runPostProcessing()` → `runStudyPostProcessing()`.**

The `Study` infix marks membership of the pipeline tier, and step 4 was the one member missing it. With `checkStudyState()`, `buildStudyInputs()` and `runStudyTasks()` all carrying it, a bare `runPostProcessing()` read as though it sat outside the tier beside `prepareForPublish()` and `promoteRelease()`, which is precisely backwards — it is the step that produces the data product. The asymmetry also rested on nothing: "post-processing" is no more self-evidently a study operation than "tasks" is. Breaking, and it lands with item 13's `dbIds` → `configBlocks` on the same function, so the signature changes once rather than twice: `runStudyPostProcessing(configBlocks)`.

**12. `testStudyTask()` → `executeTaskFile(taskFile, configBlock)`.** 

One task file, one config block. With namespacing there is no test mode left for a `test*` prefix to name — running one task on a feature branch is the same execution as a full run, narrower in scope and using the same branch namespace — so the prefix would advertise a mode that no longer exists. The new name says what the function does, pairs with `makeTaskFile()` and `validateStudyTask()`, and collides with nothing. The word "test" therefore leaves the public API entirely.

**13. `dbIds/configBlock` → `configBlocks` across steps 1–4.** 

One concept currently carries two names in adjacent steps: `execStudyPipeline(configBlock)` and `runStudyPostProcessing(dbIds)` take the identical vector of `config.yml` block names. `configBlocks` is the accurate half of that pair, because the value is the name of a block in the config file. A block is not a database: two blocks can point at the same database with different schemas. `dbIds` also collides with a concept the export already has — post-processing writes a `databaseId` column into the data product, and a repo-local lookup key should not share a name with a published identifier merely because the two coincide today (see **P9** in the pipeline execution review). This now creates for example: `runStudyPostProcessing(configBlocks)`

**14. Drop the Ulysses vocabulary.** 

Ulysses was the inspiration for picard but is no longer supported, and borrowed outside terms make the API harder to learn. `UlyssesStudy` → `StudyRepo` (`R/Ulysses.R` → `R/StudyRepo.R`), `initUlyssesRepo()` → `initStudyRepo()`, `git_remote_ulysses()` → `git_remote_study()`, and "Ulysses repo" → "study repo" throughout the vignettes and `inst/agent/` templates. Nothing Ulysses-named is a file or folder that validation looks for, so existing generated repos keep working — only their copied-in prose goes stale.

### Inputs and manifests

**15. Manifest methods drop the entity type from their names.**

The class already says whether it holds cohorts or concept sets, so naming the type again is a stutter: `cohortManifest$queryCohortsByIds()` says cohort twice. The rule has two halves — **drop the type where the verb reads without it, replace it with a generic object where the verb needs one.** So `queryCohortsByIds()` becomes `queryByIds()` and `addCohortTag()` becomes `addTag()`, while `checkAtlasCohorts()` becomes `checkAtlasDefinition()` rather than `checkAtlas()`, which would leave the reader asking what about ATLAS is being checked.

`Manifest` goes the same way where it stutters against the receiver: `tabulateManifest()` becomes `tabulate()`, `validateManifest()` becomes `validate()`, and `getManifestHash()` becomes `getHash()`. `nCohorts()` and `nConceptSets()` become `nRegistered()` — not `nRows()`, because the count has always been of registered entries rather than of every row in the table, and a count that silently included soft-deleted rows would be believed the moment it reached a report.

Two names survive deliberately. `getManifest()` keeps its word because it names what it returns rather than repeating its receiver, and entry retrieval becomes `getDefinition()`, which keeps a word the type names would have lost: what comes back is a `CohortDef` or a `ConceptSetDef`, not a bare row. Keeping `getManifest()` is load-bearing rather than incidental — it is what stops the all-entries accessor from becoming `getDefinitions()` and putting a one-character distinction next to `getDefinition()`, the hazard this naming pass exists to remove.

The one exception to dropping the type is the cohort table methods. `createCohortTable()`, `dropCohortTables()` and `cleanCohortTable()` keep the word, because there the noun is not the manifest's entity type but the name of a database object, `cohort_table`. Dropping it would make the method describe the wrong thing.

Beyond reading better, this removes a step the parity test needs today. That test normalizes type-specific names so `addCohortTag` and `addConceptSetTag` can be compared as one member; with the type gone they *are* one name, so the comparison is direct and the allowlist reduces to the genuine asymmetries — database generation and the CIRCE and SQL source routes on the cohort side, file registration and vocabulary tooling on the concept-set side.

This is the most invasive change in this list and it ships without a deprecation layer. These methods are called from the builder scripts inside every existing study repo, so moving to v1 means regenerating those scripts rather than migrating them.

**16. Manifest columns change: `display_name`, `database_id`, and a renamed hash.** 

`display_name` separates the key an analyst types from the name a reader of the data product sees, so a label can stay short and stable while the published name reads well. `database_id` is what lets one manifest serve every database: a row that does not apply to the database being run is skipped rather than needing a manifest of its own, which is what allows step 2 to be a single fixed point for the whole run.

`cohort_manifest_hash` in `task_run_history.csv` becomes `cohort_rows_hash`, matching what the provenance file records. The value is a digest over the manifest rows that apply to one config block — the rows with no `database_id` together with the rows carrying that block's — rather than a hash of the manifest itself, which is a separate quantity that gates whether step 2 commits. Naming it for the manifest invited reading those two as one.

**17. Derived-cohort builders leave picard.** 

Building a cohort out of other cohorts moves into a package of its own, which removes eleven methods from `CohortManifest`: `buildUnionCohort()`, `buildSubsetCohortTemporal()`, `buildComplementCohort()`, `buildCompositeCohort()`, `buildDemographicCohort()`, `buildStratifiedCohorts()`, `buildOPriorT()`, `buildTPriorO()`, `addDependentCustomCohort()`, `reviewDependentCohorts()` and `clearDerivedCohorts()`. The manifest keeps the columns that *record* a dependency — `depends_on`, `cohort_type`, `dependency_rule` — so a derived cohort registered from outside is still a first-class row that generation orders after its parents. What leaves is the construction, not the concept. After the manifest method renames this is the largest break in v1.

**18. The six builder scripts are no longer scaffolded, and `makeInputBuilder()` creates them instead.** 

`initStudyRepo()` stops writing `import_atlas_concept_set.R`, `import_capr_concept_set.R`, `import_atlas_cohort.R`, `import_capr_cohort.R`, `import_sql_cohort.R` and `build_dependent_cohorts.R`. Both `R/` folders start empty, and a study adds a builder when it needs one: `makeInputBuilder(type = "caprCohort", name = "exposures")`.

What was six fixed filenames becomes eight **contracts** — `circeConceptSet`, `atlasConceptSet`, `caprConceptSet`, `circeCohort`, `atlasCohort`, `caprCohort`, `sqlCohort`, `derivedCohort` — declared in a script's header. Eight rather than six because the plain-file route was never one of the scaffolded scripts: importing a circe JSON that already exists on the file system had no builder of its own, so it was done by hand, which is exactly the kind of unregistered file drop the manifest exists to prevent. `circeCohort` and `circeConceptSet` give it a declared path (*Details on key aspects of picard repo* above). The contract determines the folder, the phase the script runs in, and what picard validates, so the analyst states one thing rather than three. A study may have any number of scripts per contract or none at all, which means no empty ATLAS builder in a study with no ATLAS instance, and no single unmanageable file holding forty Capr cohorts.

The registry becomes the extension point. A new source route is a contract picard registers, not a filename that must be added to every repo — and the function validates `type` against that registry with `checkmate::assert_choice()`, the same shape `makePublishTarget()` already uses, so one function covers every contract and a ninth needs no new export.

Ordering is a stronger guarantee than it was. It used to rest on sorting file basenames, making the sequence the whole run depends on incidental to how a file was named; now a script inherits its phase from its contract, scripts sharing a contract run alphabetically, and a misnamed file cannot move a phase.

This breaks existing repos in the same way the manifest renames do — those six scripts exist in every study and their contents are study-specific, so moving to v1 means declaring a contract in each one rather than regenerating them.

### Config, metadata and removals

**19. Study metadata moves out of `config.yml` into `study.yml`.** 

A picard repo now carries two YAML files with one subject each: `study.yml` for what the study *is*, `config.yml` for how to reach each database. The two have different lifecycles — `study.yml` is authored by hand and read by the generators, `config.yml` is written by functions and read by execution — and separating them frees metadata from the `default:` block, which existed only because the `config` package requires that structure for inheritance. `version` moves to the top level of `study.yml`, so the bump no longer depends on matching an indented line. `loadStudyMeta()` reads `study.yml`, and `validateConfigYaml()` splits into a metadata validator and a block validator.

**20. `makeStudyMeta()` loses three arguments.** 

`therapeuticArea` and `studyType` become tags rather than required arguments, and `studyLinks` and `studyDescription` are removed — nothing read them but the README, where prose belongs. Contributor entries carry `role` and `name` only; picard no longer records email, because a committed file puts an address in git history permanently.

**21. `updateBlock()` is new.** 

`addBlock()` already adds or replaces a whole block; `updateBlock()` changes a field within one. It exists because the common edit is routine rather than exceptional — a database cut rotates `omop_202604` to `omop_202610` on a schedule — and routing that through a function gives picard one place to validate the new schema, record that the data the study reads has changed, and prompt the release that change implies.

**22. `vocabDatabaseSchema` is removed from config blocks.** 

It was written into every generated `config.yml` but read by neither the validator nor `createExecutionSettingsFromConfig()`, so it documented a capability picard did not have.

**23. `ignoreUncommittedPaths` is removed, and the code-state check is scoped by path and branch.** 

Check 2 used to require a clean working tree on every branch, with `ignoreUncommittedPaths` in `study.yml` as the escape hatch. Picard now owns the list of authored paths, so files it writes itself — the manifests, builder-written definitions, the provenance record — never fail the check, and the escape hatch has nothing left to do. Uncommitted authored code is a hard fail on `develop` and is allowed, warned and recorded on a feature branch. A `study.yml` that still sets the key gets a warning that it no longer has any effect.

---

# Open issues

Everything above is settled. These are not — they are the questions this memo raised and deliberately did not answer, recorded here so they are decided rather than discovered during implementation. None of them blocks the design; each one blocks some part of building it.

### 1. What a results store backend has to implement

Step 7 ships to a store and the store is a backend, but the surface a backend must satisfy is unspecified. It needs at least **write**, **exists** (so write-once releases can be enforced and a re-run after a failed tag can tell shipped from unshipped) and enough for **verify** to work against a record. Whether that is an R6 class, a list of functions, or a switch inside `shipResults()` is open.

Also open: **which backends v1 ships.** Git and a filesystem path are the two that need no new dependency, and the design holds with only those. S3 and a results database are the obvious next two and both can come later, but the backend surface should be settled before the first one is written, because a second backend retrofitted onto a one-backend implementation is where this kind of abstraction usually goes wrong.

### 2. Retention inside an external store

A git store ships only on the release lane, so its growth is bounded by releases. An external store has a run-ID-keyed layout for feature runs, which means every feature run of every analyst accumulates in it indefinitely. **Nothing owns cleanup.**

Three shapes an answer could take, none chosen: the store declares a retention policy that `shipResults()` enforces on write; picard ships a `pruneStore()` the organization schedules; or feature runs do not ship at all by default and shipping one is explicit. The third is the smallest and probably right — it also makes the common case (a store that holds releases) the default case — but it costs the use that motivated feature-run shipping, which was handing a colleague a product without cutting a release.

### 3. Small-cell censoring before anything is written — D17

The data product now leaves the repo boundary by design, which makes suppression more pressing rather than less. The *mechanism* is settled in the earlier review; the parameters are not: the `minCellCount` default, how a suppressed value is represented in a CSV, which columns count as identifiers, and where the exclusion manifest lives.

One thing this memo does settle about it: **it belongs in step 4, before the merged files are written anywhere** — not in step 7 before they are shipped. Censoring at the ship boundary would mean `exec/export/` holds uncensored data on every analyst's disk and the provenance hashes describe files that differ from the ones anybody receives. Censoring in step 4 keeps one product, one set of hashes, and one thing to verify.
