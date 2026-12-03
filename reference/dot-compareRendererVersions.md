# Explain a renderer change behind a hash change

Returns a one-line explanation when the recorded renderer fingerprint
differs from the current one, for appending to a rerun's reasons.
Returns `character(0)` when the fingerprint matches, was never recorded,
or cannot be determined — a missing fingerprint is not evidence of a
change.

## Usage

``` r
.compareRendererVersions(previous)
```

## Arguments

- previous:

  Character. The `renderer_versions` value from the last run.

## Value

Character(0) or character(1).
