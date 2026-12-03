# Reset Cohort Manifest

Tears down a study's cohort manifest, at one of two scopes. Both delete
the manifest database. All destructive operations require the user to
type `"yes"` at a confirmation prompt (disable with `confirm = FALSE`
for scripted use).

## Usage

``` r
resetCohortManifest(
  cohortsFolderPath = here::here("inputs/cohorts"),
  scope = c("manifest", "full"),
  executionSettings = NULL,
  archive = FALSE,
  confirm = TRUE
)
```

## Arguments

- cohortsFolderPath:

  Character. Path to the cohorts folder. Defaults to
  `here::here("inputs/cohorts")`.

- scope:

  Character. One of `"manifest"` (default) or `"full"`. Both delete the
  manifest database — this function is a teardown. To clear only the
  derived tier and keep the manifest, use the manifest's own
  `$clearDerivedCohorts()` method; the former `scope = "derived"` has
  been removed.

- executionSettings:

  An `ExecutionSettings` object. Required for `scope = "full"` to drop
  OMOP cohort tables. Must be passed explicitly — this is a path
  operation and does not take a manifest object to read settings off.

- archive:

  Logical. For `scope = "manifest"`. Defaults to `FALSE`: source files
  in `json/` and `sql/` are deleted outright. Set to `TRUE` to copy them
  to a timestamped directory under `_archive/` first, so they can be
  restored.

- confirm:

  Logical. If `TRUE` (default), the user must type `"yes"` to proceed.
  Set to `FALSE` for non-interactive use.

## Value

Invisibly returns NULL.

## Details

To clear only the derived cohort tier while keeping the manifest and its
base cohorts, use `manifest$clearDerivedCohorts()` — that is an
authoring-loop operation and no longer lives behind this verb.

## Scope options

- `"manifest"` (default):

  Deletes the SQLite database, the `derived/` folder, and the source
  files in `json/` and `sql/`. Pass `archive = TRUE` to copy the source
  files to a timestamped directory first, from which they can be
  restored after
  [`initCohortManifest()`](https://ohdsi.github.io/Picard/reference/initCohortManifest.md)
  using `$addCirceCohort()` or `$addSqlCohort()`.

- `"full"`:

  Deletes the SQLite database, `derived/`, `json/`, `sql/`, and
  `cohortsLoad.csv`. Also drops OMOP cohort tables from the database
  (requires `executionSettings`).

## See also

`CohortManifest$clearDerivedCohorts()` for clearing the derived tier
without touching the manifest.
