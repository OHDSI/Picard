# Find all transitive downstream dependents of the given cohorts

BFS through the reverse dependency graph stored in
cohort_manifest.depends_on, considering active and stale rows only.

## Usage

``` r
find_transitive_dependents(dbPath, cohort_ids, conn = NULL)
```

## Arguments

- dbPath:

  Character. Path to the manifest SQLite database.

- cohort_ids:

  Integer vector. The seed cohort IDs.

- conn:

  an optional active connection to avoid duplicate manifest connections

## Value

Integer vector of transitive dependent IDs in BFS (parent-first) order,
excluding the seeds themselves.
