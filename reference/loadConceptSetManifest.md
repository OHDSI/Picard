# Load Concept Set Manifest

Loads a ConceptSetManifest R6 object from an existing SQLite database.
By default, automatically syncs the manifest to ensure 1:1
correspondence between SQLite and the file system.

## Usage

``` r
loadConceptSetManifest(
  conceptSetsFolderPath = here::here("inputs/conceptSets"),
  executionSettings = NULL,
  autoSync = TRUE,
  orphanAction = c("warn", "remove"),
  verbose = TRUE
)
```

## Arguments

- conceptSetsFolderPath:

  Character. Path to the conceptSets folder, or anywhere inside the
  study repository. Defaults to `here::here("inputs/conceptSets")`. The
  repository root is discovered with
  [`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md)
  and the manifest is always read from
  `<root>/inputs/conceptSets/conceptSetManifest.sqlite`.

- executionSettings:

  ExecutionSettings object. Optional.

- autoSync:

  Logical. If TRUE (default), syncs the manifest to reconcile files on
  disk with the SQLite database (removes orphaned files, flags missing).
  This affects file/row reconciliation only — it is not related to path
  resolution, and FALSE is not a workaround for a manifest that fails to
  load.

- orphanAction:

  Character. What to do about definition files that have no manifest
  row. `"warn"` (default) reports them and leaves them alone; `"remove"`
  deletes them. A file with no row is inert — nothing hashes or exports
  it — so loading a manifest does not destroy unregistered work. To
  delete them deliberately, call `$cleanupOrphans()` rather than
  reloading with `"remove"`.

- verbose:

  Logical. If TRUE (default), prints informative messages.

## Value

ConceptSetManifest object.

## Details

Concept-set file paths are stored **relative to the study repository
root**, so a manifest loads identically on any machine and from any
working directory. Manifests created before this convention held
working-directory-relative, manifest-folder-relative, or absolute paths;
opening one rewrites those to the repo-root-relative form once, as part
of the schema migration to v1. Normalizing a path never moves a hash,
because the `hash` column is over file contents.

## See also

[`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md)
