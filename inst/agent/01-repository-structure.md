<!-- AUTO-GENERATED FILE. DO NOT EDIT DIRECTLY. -->
<!-- Source: vignettes/picard_repository_structure.Rmd -->


## Introduction

Picard is built on the Ulysses framework, which follows the philosophy that real-world evidence (RWE) studies should be organized and versioned as software projects. Just as databases require a schema to organize data, RWE studies benefit from a standard directory structure to organize code, inputs, analyses, and outputs. This standardization enables:

- **Reproducibility:** Anyone can understand the project structure at a glance
- **Collaboration:** Multiple contributors follow the same conventions
- **Automation:** Consistent organization enables reliable workflows and tooling
- **Version control:** Clear separation of concerns makes git history more meaningful

Picard uses the Ulysses repository structure, adding specialized directories and configuration for cohort-based studies, Evidence Generation Plans, and results dissemination. This vignette describes the standard Ulysses repository structure created when you initialize a project by bundling study settings with `makeUlyssesStudySettings()` and calling `$initUlyssesRepo()` on the result (see [Launching a Picard Study](launching_a_study.html)).

## Pipeline Workflow and Folder Organization

The Ulysses repository organizes folders to match the flow of a real-world evidence study:

```
┌─────────────────────────────────────────────────────────────────┐
│ 1. META & CONFIG                                                │
│    (config.yml, README.md, NEWS.md, egp.md, main.R)            │
│         ↓                                                        │
│ 2. INPUTS                                                       │
│    inputs/cohorts/ + inputs/conceptSets/                      │
│    (Define phenotypes, cohorts, covariates)                    │
│         ↓                                                        │
│ 3. ANALYSIS                                                     │
│    analysis/tasks/ + analysis/src/                              │
│    (Execute analyses, generate statistics)                      │
│         ↓                                                        │
│ 4. EXECUTION OUTPUT                                             │
│    exec/results/[database]/[version]/[task]/                  │
│    (Raw results by task, database, version)                     │
│         ↓                                                        │
│ 5. POST-PROCESSING                                              │
│    dissemination/export/ + dissemination/pretty/                │
│    (Merge results across databases, format for release)         │
│         ↓                                                        │
│ 6. PUBLISH  (optional)                                          │
│    dissemination/publish/{quarto,workbook,deck}/                │
│    (Study Hub website, Excel workbook, PowerPoint deck)         │
└─────────────────────────────────────────────────────────────────┘
```

**Workflow sequence:**
1. Initialize with metadata (config.yml defines databases and schemas; credentials live in `~/.picard/secrets.yml`)
2. Load or create inputs (cohorts and concept sets)
3. Execute analysis tasks (code in analysis/tasks runs using inputs)
4. Raw results written to exec/results organized by database and version
5. Post-processing: `runPostProcessing()` merges raw results across databases into `dissemination/export/`, with reference files and QC reports
6. Dissemination: numbered scripts in `dissemination/pretty/R/` format merged results via `sourceDisseminationScripts()`
7. Publish (**optional**): a declared publish target renders the data product for an audience --- a Study Hub website, an Excel workbook, a PowerPoint deck. A study that publishes none of these has no `dissemination/publish/` folder at all

## Ulysses Repository Outline

A newly initialized Picard study has the following high-level structure:

```
study-repository/
├── analysis/          # Study analysis code and workflows
│   ├── tasks/         #   numbered analysis tasks, run in order
│   └── src/           #   reusable helpers sourced by tasks
├── inputs/            # Cohort definitions and concept sets
│   ├── cohorts/       #   json/, sql/, derived/, R/
│   └── conceptSets/   #   json/, R/
├── dissemination/     # The data product and how it is presented
│   ├── export/        #   merged results --- the data product (committed)
│   ├── pretty/R/      #   formatting scripts
│   └── publish/       #   OPTIONAL, only the targets a study declares
├── exec/              # Execution artifacts and logs (gitignored)
│   ├── results/       #   raw per-database, per-version task output
│   └── logs/
├── config.yml         # Databases, schemas, and study metadata
├── egp.md             # Evidence Generation Plan --- the study's design
├── main.R             # Pipeline execution script
├── README.md          # Project overview
├── NEWS.md            # Release notes and changelog
├── .gitignore         # What git must not track
├── .gitattributes     # Pins LF line endings (see below)
└── study.Rproj        # RStudio project file
```

Three things about this layout are worth stating up front, because they are deliberate
choices rather than accidents:

- **`exec/` is gitignored; `dissemination/export/` is committed.** `exec/` holds the raw,
  per-database output --- the largest files and the highest patient-level-data risk, and
  fully re-derivable by re-running. The merged export is small, stable, and the thing a
  reviewer should see change in a release pull request.
- **The export carries no version segment.** It is one committed layer, overwritten each
  run, with git as the version store. Retrieve a past release with
  `git show v1.2.0:dissemination/export/01_cohort_counts.csv`; compare two with
  `git diff v1.1.0 v1.2.0 -- dissemination/export/`. Neither was possible when each
  version lived at its own path.
- **There is no `extras/` and no `documents/` folder.** Anything the study requires lives at
  the root.

## Elements of the Ulysses Repository

### Vital Files

These files are essential to the project and should be maintained throughout its lifecycle.

#### project.Rproj

An RStudio project file that configures the working directory and development environment. The Ulysses structure uses this to ensure consistent behavior across team members. When you open this file in RStudio, the working directory is automatically set to the project root.

```
study-repository.Rproj
```

If using VS Code, Picard supports project detection through `.code-workspace` files and agent instructions.

#### .gitignore

Keeps generated output, local state and credentials out of version control. `initUlyssesRepo()`
writes exactly these entries:

| Entry | Why |
|---|---|
| `exec/` | Raw per-database results and logs. Large, re-derivable, and the highest patient-level-data risk --- the one output folder that must never be committed |
| `extras/` | Not scaffolded. Ignored defensively so an ad-hoc scratch folder cannot commit whatever is dropped into it |
| `dissemination/publish/quarto/_site/`, `.quarto/` | Quarto build output, regenerated on every render |
| `.Renviron`, `errorReportSql.txt` | Local environment settings and `DatabaseConnector` error dumps, both of which can contain credentials or data |
| `.Rproj.user`, `.Ruserdata`, `.Rhistory`, `.RData` | Per-user RStudio and session state |
| `AGENTS.md`, `.agent/` | AI-agent instructions, regenerated by `initAgentMode()` |

Note what is **not** ignored: `dissemination/export/` is committed on purpose --- it is the
data product, and a release pull request where the reviewer sees the numbers move is a far
better review than one where they cannot. `renv.lock` is committed too; only the `renv/`
library itself is excluded, by renv's own `.gitignore` inside that folder.

#### .gitattributes

Pins the working tree to LF line endings on every platform.

This is not cosmetic. picard stores a content hash of every cohort and concept-set
definition in the manifest and compares it against the file on disk. Windows clones default
to `core.autocrlf=true`, so a CRLF checkout makes the same definition hash differently ---
and a collaborator would then see every input as drifted and every cohort as due for
regeneration. The file also marks binary payloads (`*.sqlite`, `*.rds`, `*.xlsx`, `*.pptx`,
images) so newline normalization is never applied to them: the two manifests are committed
SQLite databases, which is not something to leave to git's text heuristic.

#### README.md

The README serves as the project's front door, communicating key study information: description, objectives, key personnel, status, and links to vital resources. The README includes:

- **Study metadata:** Title, ID, start/end dates, study type, therapeutic area
- **Status badges:** Current version and project status
- **Tags:** Keywords for searching similar studies within your organization
- **Links:** References to ATLAS, protocols, publications, and repository

Ulysses auto-generates a README template when you launch a project. You should customize the Study Description section to clearly explain your research question and study design, following your organization's documentation standards.

Example README.md structure (auto-generated):

```markdown
# Cardiovascular Risk Assessment in Diabetes (Id: myStudyRepo)

<!-- badge: start -->

![Study Status: Started](https://img.shields.io/badge/Study%20Status-Started-blue.svg)
![Version: 0.0.1](https://img.shields.io/badge/Version-0.0.1-yellow.svg)

<!-- badge: end -->

## Study Information

- Study Id: myStudyRepo
- Study Title: Cardiovascular Risk Assessment in Diabetes
- Study Start Date: 2026-04-07
- Expected Study End Date: 2028-04-07
- Study Type: Cohort Study
- Therapeutic Area: Cardiovascular/Endocrinology

## Study Description

Add a short description about the study!

## Contributors

- Jane Doe, Institution Name

## Study Links

- [ATLAS Cohort Definitions](https://atlas.example.com/)
- [Study Repository](https://github.com/org/repo)
```

The README is auto-generated when you initialize a study with `$initUlyssesRepo()`. You should edit the Study Description section to explain your research question and study design. Update the badges and version as your study progresses.

#### NEWS.md

Tracks changes across study versions. When you run a production pipeline with `execStudyPipeline()`, the Ulysses workflow automatically updates NEWS.md with version information and change summaries. This creates an audit trail of what changed in each release.

Format follows semantic versioning conventions:

```markdown
## Version 1.2.0 (2026-04-07)

- Updated cohort definitions for primary population
- Fixed missing exclusion criteria in comparative arm
- Added sensitivity analyses for age groups

## Version 1.1.0 (2026-03-15)

- Added post-hoc subgroup analyses
- Expanded results dissemination

```

#### config.yml

Central configuration file describing the study and its databases. It holds **no credentials** — only non-sensitive settings. Uses YAML format with two section types:

- **default:** Universal study settings (`projectName`, `version`, and optionally `ignoreUncommittedPaths`)
- **block headers:** One block per database, holding schema names, table names, and a `dbServer` pointer into `secrets.yml`

`createExecutionSettingsFromConfig(configBlock = "...")` reads a block to run the pipeline against that database, enabling multi-database studies.

**Where credentials live:** DBMS type, server/port (or Snowflake `connectionString`), username, and password are **not** in `config.yml`. They live in a user-level `~/.picard/secrets.yml`, keyed by the block's `dbServer` field. This keeps `config.yml` safe to commit. Set `secrets.yml` up with `setupDbSecretsKeyring()` / `editSecrets()` — see [Launching a Picard Study](launching_a_study.html#setting-up-database-credentials).

**Fields in a config.yml database block:**

- `dbServer`: Key used to look up credentials in `secrets.yml` (defaults to the block name)
- `databaseName`: Internal reference name (snake_case with database + snapshot date)
- `databaseLabel`: Pretty name for output formatting
- `cdmDatabaseSchema`: Schema containing OMOP CDM tables (format: `schema` or `database.schema`)
- `vocabDatabaseSchema`: Schema containing vocabulary tables (usually same as `cdmDatabaseSchema`)
- `workDatabaseSchema`: Schema where the user has write access (for cohort tables and intermediary work)
- `tempEmulationSchema`: Schema for temp tables on platforms that need it (Snowflake, Oracle)
- `cohortTable`: Name of the cohort table to create

Blocks are normally added with `makeBlock()` + `addBlock()` rather than hand-edited.

Example `config.yml` with two databases:

```yaml
# Exec Config File for Ulysses Repo: my_study

default:
  projectName: my_study
  version: 1.0.0

snowflake_prod:
  dbServer: snowflake_prod
  databaseName: snowflake_prod_20260101
  databaseLabel: Snowflake Production
  cdmDatabaseSchema: omop_schema
  vocabDatabaseSchema: omop_schema
  workDatabaseSchema: work_schema
  tempEmulationSchema: temp_schema
  cohortTable: my_study_cohorts

postgres_local:
  dbServer: postgres_local
  databaseName: postgres_local_20260101
  databaseLabel: PostgreSQL Local
  cdmDatabaseSchema: public
  vocabDatabaseSchema: public
  workDatabaseSchema: results
  cohortTable: my_study_pg_cohorts
```

The matching `~/.picard/secrets.yml` supplies the credentials, one top-level key per `dbServer`. Values can be plain strings or `!expr` R expressions (e.g. `keyring::key_get(...)`, `Sys.getenv(...)`):

```yaml
snowflake_prod:
  dbms: snowflake
  connectionString: !expr keyring::key_get("picard", "snowflake_prod_connstr")
  user: !expr keyring::key_get("picard", "snowflake_prod_user")
  password: !expr keyring::key_get("picard", "snowflake_prod_password")

postgres_local:
  dbms: postgresql
  server: localhost
  port: 5432
  user: !expr Sys.getenv("PG_USER")
  password: !expr Sys.getenv("PG_PASSWORD")
```

#### egp.md

The **Evidence Generation Plan**: what the study is actually asking, and how. It specifies who
is included in the study populations, what gets measured, over which time windows, how each
figure is calculated, and why each choice was made. The scaffolded file is a template with
each section marked for you to replace.

This is a pipeline document, not decoration. Every analytical decision in
`analysis/tasks/` should trace back to something written here, and pre-flight checks that it
exists before a run proceeds. It is authored in plain markdown at the repository root, which
makes the root copy **authoritative**: if the study has a quarto publish target, the Study Hub
renders a generated copy of this file, and editing that copy instead is discarded on the next
build.

Treat it the way you treat `README.md` --- a file you maintain by hand throughout the study,
not output.

#### main.R

The primary execution script for running the study pipeline in production mode. This is the script team members run to execute the full study workflow. The Ulysses workflow generates this file based on your project configuration.

See [Running the Pipeline](running_the_pipeline.html) for detailed information about main.R and the execution workflow.

### Analysis Folder

Contains the study code organized into executable analysis tasks.

#### analysis/tasks/

Individual R scripts that perform analytical steps. Each task is a self-contained unit that:

- Loads necessary inputs (cohorts, concept sets, configuration)
- Performs a specific analytical step
- Saves results to a standardized output location

**Note:** Cohort generation is a built-in Picard feature handled automatically when you run the pipeline. You do not create a cohort generation task file. Tasks start after cohorts are generated. See [Running the Pipeline](running_the_pipeline.html) for details on pipeline execution and cohort generation.

Tasks are named sequentially (01_, 02_, etc.) and executed in order:

```
analysis/tasks/
├── 01_descriptiveStats.R
├── 02_primaryAnalysis.R
├── 03_sensitivityAnalysis.R
```

Each task is independent and can be tested individually during development using `testStudyTask()`.

**Task File Format and Validation:**

Picard enforces a standardized task file structure to ensure consistency and enable add-on modules to import external task files. Use `makeTaskFile()` to create new tasks—it automatically generates files in the correct format.

Required task file sections (validated by `validateStudyTask()`):

- **A. Meta:** Metadata about the task (title, author, description, purpose)
- **B. Dependencies:** Input files or objects required by the task
- **C. Connection Settings:** Configuration block name and pipeline version (uses template variables `!||configBlock||!` and `!||pipelineVersion||!`)
- **D. Task Settings:** Setup section where you:
  - Create `executionSettings <- createExecutionSettingsFromConfig(configBlock = configBlock)`
  - Create `outputFolder <- setOutputFolder(executionSettings = executionSettings, pipelineVersion = pipelineVersion, taskName = "task_name")`
- **E. Script:** Actual analysis code that performs the task

**Validation Rules:**

All task files must pass validation before execution:

1. File must exist and be readable
2. All five sections (A, B, C, D, E) must be present
3. Template variables `!||configBlock||!` and `!||pipelineVersion||!` must be defined in section C
4. Section D must create an `executionSettings` object via `createExecutionSettingsFromConfig()`
5. Section D must create an `outputFolder` object via `setOutputFolder()`
6. Section E must contain actual code (not just comments or template placeholders)

**Why Validation Matters:**

Standardized task files enable:

- **Consistency:** All tasks follow the same structure across your study
- **Portability:** Add-on modules and packages can import external tasks that conform to the format
- **Reproducibility:** Clear documentation of dependencies and configuration
- **Automation:** The pipeline can reliably execute tasks knowing they meet structural requirements

Example: If you have a task that follows the required format, you could import it from another Picard study or an add-on package rather than rewriting it.

#### analysis/src/

Reusable functions and helpers for custom logic specific to your study. When external packages (like `CohortPrevalence`, `FeatureExtraction`, `SelfControlledCaseSeries`) provide the required functionality, use those directly—no need for custom helpers. Use `analysis/src/` only for functions you've written that don't have a package namespace.

Organize by functionality:

```
analysis/src/
├── cohortHelpers.R       # Custom cohort manipulation or validation functions
├── analysisHelpers.R     # Custom statistical or analysis utilities
├── outputHelpers.R       # Custom table formatting or export functions
└── diagnostics.R         # Custom validation or diagnostic functions
```

**Example:**
- ✅ Use library functions: `library(CohortPrevalence)` → provides `computePrevalence()`
- ✅ Write custom helper: You create `customPrevalence()` function to run bespoke prevalence tool → save in `prevHelpers.R`

**Important:** Functions in `src/` must be sourced in the task files that use them. In your task's section B (Dependencies), source the helper files:

```r
# Section B. Dependencies
source(here::here("analysis/src/cohortHelpers.R"))
source(here::here("analysis/src/outputHelpers.R"))
```

This ensures all dependencies are explicit and documented, making task execution more transparent and reproducible.

#### analysis/migrations/

There is no `analysis/migrations/` folder in current Picard studies — post-processing and formatting now happen entirely under `dissemination/`, outside the versioned `analysis/` code. After `execStudyPipeline()` finishes, `runPostProcessing()` merges raw per-database results into `dissemination/export/`, and numbered scripts in `dissemination/pretty/R/` (created with `makeDisseminationScript()`, run with `sourceDisseminationScripts()`) handle the data wrangling and formatting that used to live in migration scripts — aggregating, standardizing, pivoting, deriving, and filtering results for dissemination. See [Post-Processing and Dissemination](post_processing.html) and the [Dissemination Folder](#dissemination-folder) section below for the full workflow.

### Inputs Folder

This folder stores cohort definitions and concept sets that define the study populations and other components for the analysis.

#### inputs/cohorts/

Cohort definitions defining the study populations. A **cohort** is a set of persons who satisfy one or more inclusion criteria for a duration of time. In OHDSI research, cohorts are the foundation of observational studies.

**Cohort Definition Types:**

1. **CIRCE-Based Definitions (JSON):** Standard OHDSI approach
   - Uses CIRCE-BE Java library for standardized representation
   - Stored as JSON files in `json/` folder
   - Ensures consistent serialization to SQL: same definition always generates identical populations
   - Typically imported from ATLAS

2. **Custom SQL Definitions:** For specialized logic
   - Manual SQL queries in `sql/` folder
   - Used when CIRCE cannot express the logic you need

3. **Dependency-Based Cohorts:** Derived from existing cohorts
   - Subsets of existing cohorts (apply additional inclusion criteria)
   - Unions of multiple cohorts (combine populations)
   - Stored in `sql/` folder or as derivative definitions

**Folder Structure:**

```
inputs/cohorts/
├── json/
│   ├── 001_primaryPopulation.json     # CIRCE-based from ATLAS
│   ├── 002_comparativeArm.json        # CIRCE-based from ATLAS
│   └── 003_outcomeDefinition.json     # CIRCE-based from ATLAS
├── sql/
│   ├── 004_primarySubset.sql          # Subset of cohort 001
│   └── 005_combinedPopulation.sql     # Union of cohorts 001 & 002
├── cohortsLoad.csv                    # ATLAS cohorts the study uses
└── cohortManifest.sqlite              # Provenance & metadata tracking database
```

**cohortsLoad.csv:**

A CSV file listing the ATLAS cohorts to bulk-import. `createBlankCohortsLoadFile()` scaffolds it; `importAtlasCohorts()` reads it, downloads each cohort's JSON to `json/`, and registers it in the manifest with the `label`/`category`/`subCategory` carried onto the cohort as tags. The file is kept in the repo and maintained as the record of which ATLAS cohorts the study uses.

Columns:
- `atlasId`: ATLAS cohort definition ID (integer, e.g., `1`, `42`)
- `label`: Display name (character, e.g., `"Type 2 Diabetes patients"`)
- `category`: Broad grouping (character, e.g., `"Disease Populations"`)
- `subCategory`: Sub-grouping (character, optional, e.g., `"Endocrine"`)

Example:
```
atlasId,label,category,subCategory
1,Type 2 Diabetes,Disease Populations,Endocrine
2,Diabetes Complications,Disease Populations,Endocrine
```

When loaded, these metadata fields are converted to tags on each cohort for later querying (e.g., `$queryCohortsByTag()`, `$queryCohortsByLabel()`).

**cohortManifest.sqlite:**

SQLite database created/managed by `CohortManifest` class. Contains `cohort_manifest` table tracking all cohort metadata:

| Column | Type | Purpose |
|--------|------|---------|
| `id` | INTEGER PRIMARY KEY | Sequential cohort ID assigned by Picard |
| `label` | TEXT NOT NULL | Cohort display name (unique among active records) |
| `category` | TEXT NOT NULL | User classification (e.g., "Disease Populations") |
| `tags` | TEXT | Serialized tags (e.g., `"atlasId: 1 \| subCategory: Endocrine"`) |
| `file_path` | TEXT NOT NULL | Path to the SQL/JSON file, stored **relative to the study repo root** |
| `hash` | TEXT NOT NULL | Hash of the file **contents** for change detection |
| `source_type` | TEXT NOT NULL | `'circe'`, `'sql'`, or `'derived'` |
| `cohort_type` | TEXT NOT NULL | `circe`, `custom`, `custom_derived`, `union`, `subset`, `complement`, `composite`, `oprior`, `tprior`, `censor` |
| `depends_on` | TEXT | JSON array of parent cohort IDs (derived cohorts only) |
| `dependency_rule` | TEXT | JSON object of build parameters (derived cohorts only) |
| `status` | TEXT DEFAULT 'active' | `'active'`, `'stale'`, `'deleted'`, or `'purged'` |
| `created_at` | DATETIME DEFAULT CURRENT_TIMESTAMP | When cohort was added to manifest |
| `updated_at` | DATETIME DEFAULT CURRENT_TIMESTAMP | Last metadata/definition change |
| `deleted_at` | DATETIME | Soft-delete timestamp if cohort removed |

**Workflow:**

1. Initialize the manifest with `initCohortManifest()` (creates `cohortManifest.sqlite`)
2. Register cohorts: bulk-import from ATLAS with `cohortsLoad.csv` + `$importAtlasCohorts()`, or add individually with `$addCirceCohort()`, `$addCaprCohort()`, `$addSqlCohort()`
3. Add derived cohorts with the `$build*()` / `$addDependentCustomCohort()` methods
4. Call `loadCohortManifest()` each session to rebuild the in-memory objects from SQLite
5. Loads auto-sync against disk: file hashes are re-checked and drift is flagged
6. Use CohortManifest methods to query cohorts: `$getCohortById(1)`, `$queryCohortsByTag("category: Disease Populations")`

**See also:** [Loading Inputs](loading_inputs.html) for detailed guidance on creating, importing, and managing cohort manifests.

#### inputs/conceptSets/

Stores CIRCE-based concept set definitions for identifying cohorts and extracting covariates:

```
inputs/conceptSets/
├── json/
│   ├── exposure_antidiabetic.json        # Drug exposure concept set
│   ├── outcome_mi.json                   # Condition outcome concept set
│   └── covariate_hypertension.json       # Covariate measurement concept set
├── conceptSetsLoad.csv                   # ATLAS concept sets the study uses
└── conceptSetManifest.sqlite             # Provenance & metadata tracking database
```

**conceptSetsLoad.csv:**

Similar to cohortsLoad.csv, this CSV is kept in the repo and lists the ATLAS concept sets the study uses, imported via `$importAtlasConceptSets()`. `createBlankConceptSetsLoadFile()` scaffolds it. Columns:
- `atlasId`: ATLAS concept set ID (integer, e.g., `456`, `789`)
- `label`: Display name (character, e.g., `"Antidiabetic medications"`)
- `category`: Broad grouping (character, e.g., `"Medications"` or `"Diagnoses"`)
- `subCategory`: Optional sub-grouping (character, e.g., `"Endocrine Drugs"`)
- `domain`: OMOP clinical domain (character): `drug_exposure`, `condition_occurrence`, `measurement`, `procedure`, `observation`, `device_exposure`, `visit_occurrence`, or `init` (not yet classified)
- `sourceCode`: Rarely used; `TRUE` if the concept set represents source codes instead of standard concepts

Example:
```
atlasId,label,category,subCategory,sourceCode,domain
456,Antidiabetic Medications,Medications,Endocrine,FALSE,drug_exposure
789,Acute MI,Diagnoses,Cardiovascular,FALSE,condition_occurrence
1001,Hypertension,Diagnoses,Cardiovascular,FALSE,condition_occurrence
```

When loaded, metadata fields are converted to tags on each concept set for querying (e.g., `$getConceptSetsByTag()`, `$getConceptSetsByLabel()`).

**conceptSetManifest.sqlite:**

SQLite database created/managed by `ConceptSetManifest` class. Contains `concept_set_manifest` table:

| Column | Type | Purpose |
|--------|------|---------|
| `id` | INTEGER PRIMARY KEY | Sequential concept set ID assigned by Picard |
| `label` | TEXT NOT NULL | Concept set display name |
| `category` | TEXT NOT NULL | User classification (e.g., "Medications") |
| `tags` | TEXT | Serialized tags (e.g., `"atlasId: 456 \| domain: drug_exposure"`) |
| `file_path` | TEXT NOT NULL | Path to the JSON file, stored **relative to the study repo root** |
| `hash` | TEXT NOT NULL | Hash of the file **contents** for change detection |
| `status` | TEXT DEFAULT 'active' | `'active'`, `'stale'`, `'deleted'`, or `'purged'` |
| `created_at` | DATETIME DEFAULT CURRENT_TIMESTAMP | When concept set added to manifest |
| `updated_at` | DATETIME DEFAULT CURRENT_TIMESTAMP | Last metadata/definition change |
| `deleted_at` | DATETIME | Soft-delete timestamp if removed |

**Workflow:**

1. Initialize the manifest with `initConceptSetManifest()` (creates `conceptSetManifest.sqlite`)
2. Register concept sets: bulk-import from ATLAS with `conceptSetsLoad.csv` + `$importAtlasConceptSets()`, or add individually with `$addConceptSetFile()`, `$addCaprConceptSet()`, or `$combineConceptSets()`
3. Call `loadConceptSetManifest()` each session to rebuild the in-memory objects from SQLite (auto-syncs against disk)
4. Use ConceptSetManifest methods to query: `$getConceptSetById(456)`, `$getConceptSetsByTag("domain: drug_exposure")`
5. Extract member/source codes using `$extractIncludedCodes()` / `$extractSourceCodes()` (requires ExecutionSettings)

**See also:** [Loading Inputs](loading_inputs.html) for detailed guidance on creating, importing, and managing concept set manifests.

### Dissemination Folder

This folder holds the data product and the optional ways of presenting it. Three
subdirectories: `export/` (the merged results), `pretty/` (formatting scripts), and
`publish/` (presentation targets, only those a study declares).

There is no `documents/` folder. Static reports that are not generated from the pipeline
have no privileged home; keep them wherever your team keeps documents, or add a publish
target that produces them.

#### dissemination/publish/

**Publishing is optional, and nothing here is scaffolded unless the study asks for it.**
A study that only needs the merged data has no `publish/` folder at all. Three targets are
supported:

| Target | Produces |
|---|---|
| `quarto` | A **Study Hub** --- an interactive website weaving narrative, assumptions and results into linked HTML pages |
| `workbook` | An Excel workbook (`.xlsx`) |
| `deck` | A PowerPoint deck (`.pptx`) |

Declare them when you create the study:

```r
makeUlyssesStudySettings(
  repoName = "myStudy",
  repoFolder = "~/studies",
  studyMeta = sm,
  publishTargets = c("quarto", "workbook")
)
```

or add one later, mid-study:

```r
makePublishTarget("deck")
```

Each target gets its own `R/` folder so the scripts that build it stay separable from the
build output, which is gitignored. Re-adding an existing target is a no-op, not an error.

**The quarto target.** [Quarto](https://quarto.org) combines markdown, R code and results
into documents that render to HTML, PDF or Word, so the site always reflects the latest
data. Declaring the target scaffolds:

```
dissemination/publish/quarto/
├── _quarto.yml           # Website configuration
├── index.qmd             # Landing page      --- COPY of README.md
├── news.qmd              # Changelog page    --- COPY of NEWS.md
├── egp.qmd               # Evidence Gen Plan --- COPY of egp.md
├── results.qmd           # Results template for data integration
├── style.css             # Custom styling
├── R/                    # Helper functions
├── images/               # Images and figures
└── _site/                # Rendered HTML (generated on build, gitignored)
```

**Do not edit `index.qmd`, `news.qmd` or `egp.qmd`.** They are generated copies of the three
authoritative root documents, refreshed on every build, and each carries a
`DO NOT EDIT DIRECTLY` marker saying so. Edit `README.md`, `NEWS.md` or `egp.md` at the
repository root instead --- an edit to a copy is silently discarded on the next render.

Use `buildStudyHub()` to render the site into `_site/`, or `publishStudyHubPosit()` to push
it to Posit Connect. Both refuse to run if the study has no quarto target, and tell you how
to add one.

#### dissemination/export/

**This folder is the data product.** Results merged across databases by
`runPostProcessing()`, at one stable path, committed to git:

```
dissemination/export/
├── 01_cohort_counts.csv        # Task results merged across databases
├── 02_characterization.csv     # Task results merged across databases
├── cohortManifestSnapshot.csv  # Reference: cohort metadata at execution time
├── databaseInfo.csv            # Reference: database details
├── schema_review.csv           # Schema inspection results
├── qc_cohortValidation.csv     # QC: cohort completeness validation
└── qc_processMeta.csv          # QC: execution metadata
```

`runPostProcessing(pipelineVersion, dbIds, ...)` reads raw results from `exec/results/`
across every database and task for a version, merges each task's results via
`importAndBind()`, adds a `databaseId` column, writes the reference and QC files above, and
inspects the schema with `reviewExportSchema()`.

**There is no version folder.** Earlier versions of picard wrote
`export/merge/v{version}/`, which reinvented version control inside a version-controlled
directory: the repository accumulated N near-identical trees side by side instead of N
commits of one tree, and two releases at different paths could not be compared with
`git diff` at all. One overwritten layer plus git is strictly better for both storage and
review. The trade-off accepted is that browsing the repository on GitHub shows only the
latest release --- which is acceptable where the Study Hub is the browsing surface.

#### dissemination/pretty/

Where merged results get formatted for final release. Dissemination scripts live in `pretty/R/`, numbered like tasks, and their output is written alongside them by convention:

```
dissemination/pretty/
├── R/                          # Dissemination/formatting scripts
│   ├── 01_format_results.R     # Created via makeDisseminationScript()
│   └── 02_studyHubTables.R
├── mainResults.xlsx            # Formatted output written by a script
└── table1_demographics.csv     # Formatted output written by a script
```

**Workflow:**

1. **Merge phase:** `runPostProcessing()` produces the merged raw results in `dissemination/export/` described above. The export carries no version segment --- it is one committed layer, overwritten each run, so `git diff v1.1.0 v1.2.0 -- dissemination/export/` compares two releases.
2. **Author phase:** `makeDisseminationScript(name = "format_results")` creates a numbered template in `dissemination/pretty/R/`.
3. **Format phase:** `sourceDisseminationScripts()` sources every script in `dissemination/pretty/R/` in alphabetical order, injecting a `disseminationEnv` object (`pipelineVersion`, `databaseIds`, `outputPath`, `resultsPath`) so each script can read from `dissemination/export/` and write formatted Excel/CSV/JSON output to `dissemination/pretty/` (or wherever `outputPath` points) — for publication tables, Study Hub data, or both. While authoring a script, call `createDisseminationEnv()` directly to build the same object at the console and run the script line by line before wiring it into the full pipeline.

See [Post-Processing and Dissemination](post_processing.html) for the full walkthrough, including QC reports and advanced usage of `importAndBind()`/`reviewExportSchema()`/`validateCohortResults()`.

### Exec Folder

This folder contains execution artifacts and logs from running the pipeline. Results are organized by database, pipeline version, and task to support parallel development and multi-database studies.

#### exec/results/

Raw results from each pipeline execution, organized hierarchically:

```
exec/results/
├── primary_db/                         # Created per config.yml database ID
│   ├── 1.0.0/                          # Versioned results (semantic versions)
│   │   ├── 00_buildCohorts/
│   │   │   ├── cohortCounts.csv
│   │   │   ├── cohortResults.csv
│   │   │   └── buildLog.txt
│   │   ├── 01_descriptiveStats/
│   │   │   ├── demographics.csv
│   │   │   └── flowchart.csv
│   │   ├── 02_surveillance/
│   │   │   └── incidenceCounts.csv
│   │   └── 03_primaryAnalysis/
│   │       └── modelResults.csv
│   ├── 1.1.0/                          # Another versioned run
│   │   ├── 00_buildCohorts/
│   │   └── ...
│   └── dev/                            # Development/test results (temporary)
│       ├── 00_buildCohorts/
│       └── ...
└── secondary_db/
    ├── 1.0.0/
    └── dev/
```

**How results are organized:**

- **Database folders:** One folder per database configured in `config.yml`. Database folder name is snake_case version of the `databaseName` from config (e.g., `optum_dod` → `optum_dod/`)
- **Version folders:** Within each database, results are organized by `pipelineVersion` (e.g., `1.0.0/`, `1.0.1/`). A special `dev/` folder holds temporary test results
- **Task folders:** Within each version, one folder per task created by `setOutputFolder()` (e.g., `00_buildCohorts/`, `01_descriptiveStats/`)

**Task file execution:** Each task script in `analysis/tasks/` creates an output folder via:
```r
outputFolder <- setOutputFolder(
  executionSettings = executionSettings,
  pipelineVersion = pipelineVersion,
  taskName = "00_buildCohorts"
)
```

This creates: `exec/results/{databaseName}/{pipelineVersion}/{taskName}/` where task results (CSVs, logs, etc.) are written.

**Development vs. Production:** the difference is the version you pass, not the file you
run. picard scaffolds and supports one orchestration file, `main.R`.

- **Development runs** pass a named test namespace (e.g. `pipelineVersion = "dev"`), so
  results go to `exec/results/{db}/dev/`. They are temporary and do not interfere with
  versioned runs.
- **Production runs** pass a semantic version (e.g. `pipelineVersion = "1.0.0"`), so results
  go to `exec/results/{db}/1.0.0/` and are retained for post-processing and archival.

#### exec/logs/

Pipeline execution logs with timestamps and error details:

```
exec/logs/
├── picard_log_1.0.0_20260407_093045.txt
├── picard_log_dev_20260407_094512.txt
├── task_run_history.csv
└── picard_log_1.0.1_20260408_140230.txt
```


### No Extras Folder

picard does not scaffold an `extras/` folder, and `.gitignore` lists it. Anything the study
genuinely requires lives at the repository root --- `config.yml`, `README.md`, `NEWS.md`,
`egp.md`, `main.R` --- where it is committed and discoverable.

If you create `extras/` yourself for scratch work, exploration scripts or notes, it stays
local: git ignores it, so nothing dropped in it can be committed by accident. Treat it as a
scratch space, not somewhere to keep anything the pipeline or a collaborator needs.

There is also no `test_main.R`. picard scaffolds and supports **one** orchestration file,
`main.R`; a development run is that same file with a named test namespace passed as
`pipelineVersion`. See the Exec Folder section above.


## Next Steps

Now that you understand the repository structure, the next steps depend on where you are in your project:

1. **Just initialized a project?** See [Launching a Study](launching_a_study.html) for how to configure and launch a Picard study.

2. **Setting up cohorts and concept sets?** See [Loading Inputs](loading_inputs.html) for working with cohort and concept set manifests.

3. **Ready to execute analyses?** See [Running the Pipeline](running_the_pipeline.html) to learn about test mode vs. production execution.

4. **Processing results?** See [Post-Processing Steps](post_processing.html) for organizing and exporting results.
