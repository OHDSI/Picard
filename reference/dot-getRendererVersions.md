# Fingerprint the packages that render cohort SQL

Returns a stable one-line fingerprint of the packages that stand between
a cohort's definition file and the SQL that reaches the database,
recorded so a mass regeneration or rerun caused by upgrading one of them
is attributable after the fact rather than looking like an unexplained
cache miss.

Two packages, covering different parts of the chain:

- **CirceR** renders a CIRCE JSON definition to templated SQL. Its
  output is what `CohortDef$getSqlHash()` hashes, so a CirceR upgrade
  that changes the generated SQL moves every JSON cohort's hash with no
  file change — correctly regenerating every cohort and rerunning every
  task.

- **SqlRender** substitutes parameters and translates to the target
  dialect, at generation time. It is **outside** the stored checksum, so
  an upgrade that changes translation does *not* move any hash.

The version is deliberately **not** folded into any hash. Today a hash
moves only when the rendered SQL actually differs, so a patch release
that leaves the SQL templates alone costs nothing; folding the version
in would force a full rebuild on every upgrade, including the ones that
change nothing.

## Usage

``` r
.getRendererVersions()
```

## Value

Character(1). For example `"CirceR 1.3.3; SqlRender 1.19.5"`. A package
that cannot be queried is reported as `"unavailable"` rather than
omitted, so the fingerprint always names the same packages in the same
order and two fingerprints are comparable as strings.
