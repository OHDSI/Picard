# Initialize a New Concept Set Manifest

Creates a blank `conceptSetManifest.sqlite` database with the new
schema.

## Usage

``` r
initConceptSetManifest(path = "inputs/conceptSets")
```

## Arguments

- path:

  Character. Path to the conceptSets folder, or anywhere inside the
  study repository. Defaults to `"inputs/conceptSets"`. The repository
  root is discovered with
  [`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md)
  and the manifest is always created at
  `<root>/inputs/conceptSets/conceptSetManifest.sqlite`.

## Value

A `ConceptSetManifest` R6 object (empty, ready for `$add*()` calls).

## See also

[`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md)
