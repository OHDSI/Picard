# Validate Task Index Uniqueness

Checks that no two task names resolve to the same export prefix. Merged
result files are named `<prefix>_<file>.csv` by
[`importAndBind`](https://ohdsi.github.io/Picard/reference/importAndBind.md),
so two tasks sharing a prefix — `"01_demographics"` and `"01_demo"` —
both write `01_*.csv` and the second silently overwrites the first.

Also reports names with no numeric prefix at all. Those do not collide
(the prefix is slugified from the whole name) but they stop merged
filenames sorting in task order, so they are reported as a warning
rather than a failure.

## Usage

``` r
validateTaskIndices(taskNames)
```

## Arguments

- taskNames:

  Character vector of task file names (extension optional) or task
  result folder names.

## Value

A list with:

- `duplicates` - named list, one entry per colliding prefix, each
  holding the task names that share it;

- `unprefixed` - character vector of names without a leading `NN_`;

- `total` - number of names checked.

## See also

[`taskExportPrefix()`](https://ohdsi.github.io/Picard/reference/taskExportPrefix.md),
which defines the prefix this compares.
