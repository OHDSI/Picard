# Reset Concept Set Manifest

Cleans up concept set manifest data at one of two scopes. All
destructive operations require the user to type `"yes"` at a
confirmation prompt (disable with `confirm = FALSE` for scripted use).

## Usage

``` r
resetConceptSetManifest(
  conceptSetsFolderPath = here::here("inputs/conceptSets"),
  scope = c("manifest", "full"),
  archive = FALSE,
  confirm = TRUE
)
```

## Arguments

- conceptSetsFolderPath:

  Character. Path to the conceptSets folder. Inferred from `manifest`
  when provided; otherwise defaults to
  `here::here("inputs/conceptSets")`.

- scope:

  Character. One of `"manifest"` (default) or `"full"`.

- archive:

  Logical. For `scope = "manifest"`. Defaults to `FALSE`: JSON files in
  `json/` are deleted outright. Set to `TRUE` to copy them to a
  timestamped directory under `_archive/` first, so they can be
  restored.

- confirm:

  Logical. If `TRUE` (default), the user must type `"yes"` to proceed.
  Set to `FALSE` for non-interactive use.

## Value

Invisibly returns NULL.

## Details

Unlike cohort manifests, all concept set JSON files are user-owned
sources (nothing is auto-generated), so there is no "derived" tier.

## Scope options

- `"manifest"` (default):

  Deletes the SQLite database and the JSON files in `json/`. Pass
  `archive = TRUE` to copy the JSON files to a timestamped directory
  first, from which they can be restored after
  [`initConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/initConceptSetManifest.md)
  using `$addConceptSetFile()`.

- `"full"`:

  Deletes the SQLite database, the `json/` folder, and
  `conceptSetsLoad.csv`. Complete wipe.
