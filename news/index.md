# Changelog

## picard 0.0.9

### Breaking Changes

- **The “Results folder” pre-flight check is gone, and
  [`runPreflightChecks()`](https://ohdsi.github.io/Picard/reference/runPreflightChecks.md)
  loses its `resultsPath` argument.** `validateResultsFolderFresh()`
  aborted when the versioned results folder already held files, meaning
  to catch a version collision. It looked in `exec/results/<version>/`,
  but results are written to `exec/results/<database>/<version>/` —
  database segment first, per `ExecutionContext$getResultsPath()` — so
  the path it stat’d is never created and the check returned `TRUE`
  unconditionally. It has never once fired. Rather than repoint it, it
  is replaced by the task-index check below, which catches the collision
  that actually loses data: not re-running a version, which is routine,
  but two task folders inside one version folder merging to the same
  filename. Callers passing `resultsPath =` to
  [`runPreflightChecks()`](https://ohdsi.github.io/Picard/reference/runPreflightChecks.md)
  need to drop it.

- **Stored manifest file paths are normalized once, on open, and the two
  `normalize*ManifestPaths()` functions are removed
  ([\#159](https://github.com/ohdsi/Picard/issues/159)).** Path
  resolution used to try several conventions and let whichever one
  existed on disk win, so a stored value’s meaning depended on the state
  of the filesystem when it was read. Opening a manifest written by an
  older picard now rewrites its `file_path` values to the
  repo-root-relative form as part of the schema migration to v1, and
  reports how many it changed. After that a stored path means exactly
  one thing.

  Only `file_path` changes: content hashes, `status` and timestamps are
  untouched, and `getManifestHash()` excludes `file_path`, so this marks
  nothing stale and reruns nothing. A row whose file cannot be found
  under any convention is left as-is and reported by `syncManifest()` as
  missing.

  `normalizeCohortManifestPaths()` and
  `normalizeConceptSetManifestPaths()` are gone — the migration does
  their job automatically, so there is nothing to run by hand. **A
  manifest-folder-relative path (`json/x.json`) written into an
  already-migrated manifest no longer resolves**; it is a broken row,
  which is the point — one spelling per file is what makes the
  `file_path` uniqueness guarantee real rather than decorative. Absolute
  stored paths continue to resolve.

- **A load file may not name the same `atlasId` or `label` twice
  ([\#168](https://github.com/ohdsi/Picard/issues/168)).**
  `importAtlasCohorts()` and `importAtlasConceptSets()` now reject a
  duplicate before importing anything. Previously a repeated `atlasId`
  registered the same ATLAS asset twice, and a repeated `label` got as
  far as the uniqueness index or a filename collision — both after some
  rows had already been written. Remove or rename the duplicate row.

- **The hash format changed, and every stored hash is rewritten once
  ([\#165](https://github.com/ohdsi/Picard/issues/165)).** All content
  hashes are now explicit, prefixed SHA-256 (`sha256:<hex>`) produced by
  a single pair of functions, replacing eight independent inline
  restatements of `rlang::hash(readr::read_file(...))` and an implicit
  dependence on `rlang`’s algorithm. Rendered-SQL hashes additionally
  normalize `\r\n` and lone `\r` to `\n`, so a Windows checkout under
  `core.autocrlf`, or an editor flipping line endings, no longer
  regenerates a cohort and reruns every task for a whitespace-only
  change. File hashes stay byte-exact, because the manifest `hash`
  column is defined as the content of the registered file and drift
  detection has to see a reformat. A file hash is now the plain SHA-256
  of the file’s bytes, so `sha256sum` reproduces it.

  **What an upgrade actually does.** Hashes written by earlier versions
  are recognized in their own format rather than assumed stale, so the
  transition is not a cache bust:

  - The first `syncManifest()` rewrites each stored hash into the new
    format and reports it as `hash_rebaselined` — a new action value,
    counted separately from `hash_updated`. Nothing is marked stale,
    nothing cascades to derived cohorts, and a second sync reports
    `unchanged`.
  - Circe and SQL cohorts are **not** regenerated: the per-database
    checksum in each work schema is compared in the format it was
    written in.
  - **Derived cohorts regenerate once.** A dependency checksum is
    computed over its parents’ hashes and its own rendered SQL, so
    recognizing a legacy value would mean rebuilding the whole parent
    hash tree in the old format. Derived cohorts are SQL over
    already-generated cohort tables rather than CDM scans, so this is
    cheap.
  - **Tasks rerun once.** Rendered-SQL hashes feed `getManifestHash()`,
    which is recorded in `exec/logs/task_run_history.csv`; an aggregate
    cannot be compared across formats. The re-baseline itself
    contributes nothing here — the `hash` column is excluded from
    `getManifestHash()` by design.

- **`manifest_canonical_json()` now sorts object keys recursively
  ([\#165](https://github.com/ohdsi/Picard/issues/165)).** Both
  `getManifestHash()` implementations documented their JSON-valued
  columns as canonicalized “so a cosmetic reformat does not move the
  hash”. That held for whitespace and failed for key order — which is
  the half that moves in practice, since `tags` and `dependency_rule`
  are serialized from a named list in whatever order the caller wrote
  it. The same tags supplied in a different order were rerunning every
  task. Array order is still significant: a JSON array’s order is part
  of its meaning. This moves `getManifestHash()` for affected studies,
  which folds into the one-time task rerun above.

- `syncManifest()` no longer deletes unregistered files, and
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  /
  [`loadConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/loadConceptSetManifest.md)
  no longer force it to
  ([\#166](https://github.com/ohdsi/Picard/issues/166)). Loading a
  manifest is a read, and it was
  [`unlink()`](https://rdrr.io/r/base/unlink.html)ing every unregistered
  `.json` under `json/` and `.sql` under `sql/` — on the most-called
  function in the package, with both loaders hardcoding
  `strict_mode = TRUE` so a caller could not soften it without turning
  sync off altogether. A file with no row is **inert**: nothing hashes,
  generates or exports it, so the 1 row = 1 file invariant binds rows,
  not files, and does not need enforcing by destruction. `strict_mode`
  is replaced by `orphanAction = c("warn", "remove")`, defaulting to
  `"warn"`, and both loaders pass the caller’s choice through.

- New `$cleanupOrphans()` on both manifest classes, the mirror of the
  existing `$cleanupMissing()`: that repairs rows with no file, this
  removes files with no row. Deletion is now something you call rather
  than something a load does on your behalf. It prompts for confirmation
  unless `confirm = TRUE`, and returns the paths it actually removed.

- Orphan detection no longer recurses into subfolders. Registered
  definitions are always written flat into `json/`, `sql/` or
  `derived/`, so a nested path is by construction not a manifest file —
  it is builder support material. This is what destroyed
  `inputs/cohorts/sql/src/helpers.sql` on a bare
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  while `sql/src/helpers.R` survived purely because `.R` is not a
  definition extension. Subfolders are now neither reported nor touched,
  the same way `inputs/cohorts/R/src/` sits outside the builder-script
  check.

- `syncManifest()` now reconciles **all ten** cohort types rather than
  three. The disk glob covered `json/` and `sql/` while the row query
  covered `circe`, `custom` and `custom_derived`, so the seven
  builder-generated types (`subset`, `union`, `complement`, `composite`,
  `oprior`, `tprior`, `censor`) and the whole `derived/` folder were
  invisible in both directions: a deleted generated file left its row
  `active` and absent from the results, and a stale generated file was
  never reported. Both lists now derive from one declaration, so they
  cannot drift. **Existing repos may see new `missing_flagged` or
  `hash_updated` results on the first load.**

- `syncManifest()` ignores rows with `status = 'deleted'` or `'purged'`.
  They were being rehashed and reported as `hash_updated` beside live
  cohorts, and their stored paths counted as registered — which hid the
  case that most needs reporting: a file left behind when
  `deleteCohort()` removed the row but failed to remove the file.

- `resetCohortManifest(scope = "derived")` is **removed**, replaced by
  `CohortManifest$clearDerivedCohorts()`
  ([\#173](https://github.com/ohdsi/Picard/issues/173)). Clearing the
  derived tier is an authoring-loop action run repeatedly while
  iterating on build parameters; it no longer sits behind the same verb
  as deleting the manifest, one string literal away from
  `scope = "full"`, which also drops the study’s OMOP cohort tables. The
  new method drops the derived rows and the generated SQL in `derived/`,
  leaves the manifest database and base cohorts intact, refreshes the
  in-memory object, and returns the number of records removed.

- [`resetCohortManifest()`](https://ohdsi.github.io/Picard/reference/resetCohortManifest.md)
  and
  [`resetConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/resetConceptSetManifest.md)
  no longer take a `manifest` argument, and `scope` now defaults to
  `"manifest"`. Both are teardowns of what is on disk, so they take a
  folder path; `executionSettings` must be passed explicitly for
  `scope = "full"` rather than being read off an attached manifest.
  **Note the default changed** — a bare
  [`resetCohortManifest()`](https://ohdsi.github.io/Picard/reference/resetCohortManifest.md)
  now tears the manifest down rather than clearing the derived tier. The
  confirmation prompt lists exactly what will be deleted; pass
  `confirm = FALSE` only when you are sure.

- `addSqlCohort()`, `addCirceCohort()` and `addConceptSetFile()` now
  **copy** the file they are given into `inputs/` and register the copy,
  named after the `label`. Previously they registered the caller’s path
  as-is, so a file from outside the repository was stored as a `../`
  escape: the manifest worked on the machine that created it and
  silently broke everywhere else, with `syncManifest()` soft-deleting
  the row and cascading to its dependents
  ([\#158](https://github.com/ohdsi/Picard/issues/158)). The label fixes
  the filename at first registration only — `updateCohortLabel()` never
  moves a file, and an upsert restages over the registered file rather
  than moving the row.

- Re-importing an ATLAS cohort or concept set under a **new label** now
  relabels the registered row in place instead of aborting
  ([\#121](https://github.com/ohdsi/Picard/issues/121)). Previously the
  label was the only thing `addAtlasCohort()` / `addAtlasConceptSet()`
  dispatched on, so a renamed asset missed its own row, fell through to
  the duplicate-`atlasId` guard, and aborted with advice that could not
  be followed — it named the *old* label, and the alternative it
  suggested (`updateAtlasCohorts()`) only ever writes `hash` and
  `updated_at`, never a label. `label` remains the manifest’s identity;
  `atlasId` is consulted **only** on the ATLAS route and **only** when
  `stopIfExists = FALSE`, i.e. when the caller has already asked for an
  in-place update. With `stopIfExists = TRUE` the guard still refuses,
  and its message now names a route that works. This was a lockstep bug
  — the cohort side had it too, though only the concept-set symptom was
  reported.

- The retired `file_name` column in `cohortsLoad.csv` /
  `conceptSetsLoad.csv` is now rejected with an actionable error. It
  could not simply be ignored: unrecognized load-file columns become
  tags, so it would have silently entered `getManifestHash()` as study
  metadata.

### New Features

- **Two tasks whose names resolve to the same export prefix are now
  caught before they overwrite each other’s results
  ([\#151](https://github.com/ohdsi/Picard/issues/151)).**
  [`importAndBind()`](https://ohdsi.github.io/Picard/reference/importAndBind.md)
  names every merged file `<prefix>_<file>.csv`, where the prefix is a
  task name’s leading numeric segment — so `01_demographics` and
  `01_demo` both write `01_*.csv` and whichever merges second silently
  wins. Nothing reported it; the first task’s results simply were not in
  the export. Two checks now exist, because the collision can be
  introduced at two different times:

  - [`runPreflightChecks()`](https://ohdsi.github.io/Picard/reference/runPreflightChecks.md)
    gains a **Task indices** check over the task files about to run, so
    a newly added task that shadows an existing one fails before the
    pipeline starts.
  - [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
    aborts when it finds colliding *result folders* in `exec/results`,
    which is where a stale folder from a renamed task shows up. This one
    is checked per database, since the same folder name across databases
    is normal — the collision is two differently-named folders inside
    one database’s version folder. The error names the index, the
    folders sharing it, and that old results need removing.

  A task name with no numeric prefix is reported as a **warning**, not a
  failure: the prefix is then slugified from the whole name so it cannot
  collide, but merged filenames stop sorting in task order.

  The prefix computation now lives in one place,
  [`taskExportPrefix()`](https://ohdsi.github.io/Picard/reference/taskExportPrefix.md),
  called by both
  [`importAndBind()`](https://ohdsi.github.io/Picard/reference/importAndBind.md)
  and the new
  [`validateTaskIndices()`](https://ohdsi.github.io/Picard/reference/validateTaskIndices.md).
  It was previously inlined in
  [`importAndBind()`](https://ohdsi.github.io/Picard/reference/importAndBind.md);
  a checker that computed it independently could disagree with the
  writer and miss the collision it exists to catch.

- **The pipeline run log records the renv lockfile hash** alongside the
  code state and commit SHA, in both the full and test-mode banners. It
  was already computed by
  [`runPreflightChecks()`](https://ohdsi.github.io/Picard/reference/runPreflightChecks.md)
  and returned to the caller, but never written down — so a run’s log
  could not say which dependency set produced it.

- **ATLAS bulk import no longer re-scans the manifest for every row
  ([\#168](https://github.com/ohdsi/Picard/issues/168)).**
  `importAtlasCohorts()` / `importAtlasConceptSets()` build the
  `atlasId` lookup once and reuse it, instead of having each
  `addAtlas*()` full-scan the table and re-parse every row’s tags —
  importing *n* assets cost on the order of *n²* JSON parses. Measured
  on a 40-row import: one scan, down from about eighty. `atlasId`
  remains a tag rather than becoming an indexed column: it is an API
  locator, not an identity, and a prebuilt lookup is in fact faster than
  an index here, which would still cost one query per row. Note the
  network fetch and CIRCE rendering dominate an import’s wall time, so
  this removes a scaling cliff rather than producing a large visible
  speedup.

- **The packages that render cohort SQL are now recorded per run
  ([\#165](https://github.com/ohdsi/Picard/issues/165)).** A new
  `renderer_versions` column in `exec/logs/task_run_history.csv` holds a
  fingerprint such as `"CirceR 1.3.3; SqlRender 1.19.5"`. History files
  written before the column existed back-fill it as `"unrecorded"`
  rather than empty, so an old row is never read as a recorded value.

  A cohort’s SQL hash covers CirceR’s output, so **upgrading CirceR can
  change every JSON cohort’s hash with no definition file edited** —
  correctly regenerating every cohort and rerunning every task, since
  the SQL really is different. Previously that was indistinguishable
  from corruption. Now:

  - [`generateCohorts()`](https://ohdsi.github.io/Picard/reference/generateCohorts.md)
    reports it once per run: *“N cohorts regenerated with no change to
    their definition files — the rendered SQL changed, which usually
    means the renderer was upgraded.”*
  - [`shouldRerunTask()`](https://ohdsi.github.io/Picard/reference/shouldRerunTask.md)
    names the renderer change alongside the hash change it explains.

  The version is deliberately **not** part of any hash. A hash moves
  only when the rendered SQL actually differs, so a patch release that
  leaves the SQL templates alone still costs nothing; folding the
  version in would force a full rebuild on every upgrade, including ones
  that change nothing. The renderer is never a rerun trigger in its own
  right — it only explains a rerun something else already decided.

  Note this covers CirceR rendering and **not** SqlRender translation,
  which happens after the hashed value. See OHDSI/Picard#179.

### Bug Fixes

- **[`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  reports a missing version folder as an error rather than printing a
  literal `{pipelineVersion}`.** The abort used
  [`stop()`](https://rdrr.io/r/base/stop.html) with a `glue`-style
  brace, which base R does not interpolate, so the message named the
  placeholder instead of the version. It now goes through
  [`cli::cli_abort()`](https://cli.r-lib.org/reference/cli_abort.html),
  which is what the rest of the package uses.

- [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  builds its empty result frame before returning it, rather than
  constructing it inside the
  [`return()`](https://rdrr.io/r/base/function.html) — the house exit
  style in CLAUDE.md.

- **Both deletes soft-delete the manifest row *before* removing the
  file, and stop on a failed UPDATE
  ([\#177](https://github.com/ohdsi/Picard/issues/177)).**
  `deleteCohort()` and `deleteConceptSet()` both ran the file deletion
  first and reported success unconditionally afterwards: the `tryCatch`
  handler around the status UPDATE only emitted an alert, so execution
  fell through to `cli_alert_success()` and a user whose delete had
  failed was told it succeeded. The concept-set handler’s
  `return(invisible(NULL))` returned from the handler closure, not from
  the method. The combination left a specific broken state behind — the
  file gone and the row still registered, an entry claiming an input
  that is not there, which is what breaks on the next load. The order is
  now reversed, because the two failure modes are not equally bad: a
  file with no row is inert (never hashed, generated or exported), while
  a row with no file is broken. A failed UPDATE now reports the failure,
  leaves the file on disk and returns without claiming anything was
  deleted.

- **`deleteConceptSet()` refreshes the in-memory manifest
  ([\#177](https://github.com/ohdsi/Picard/issues/177)).** It
  soft-deleted the row and removed the file but never called
  `load_manifest_from_db()`, so the memory-backed readers
  (`nConceptSets()`, `getManifest()`, `getConceptSetById()`,
  `getConceptSetsByTag()`, `getConceptSetsByLabel()`) kept reporting the
  deleted entry while `tabulateManifest()` and the `query*()` methods —
  which read SQLite — reported it gone. The sharp edge was
  `getConceptSetById()` handing back a live `ConceptSetDef` whose file
  had just been deleted. `getManifestHash()` was never affected: it
  takes its row set from SQLite, so task-rerun detection stayed correct
  throughout. `deleteCohort()` already refreshed. CLAUDE.md now records
  the rule the omission broke: a method that changes a manifest row
  leaves `private$.manifest` in agreement with the database, either by
  refreshing or by maintaining the list inline as `syncManifest()` does.

- **Deleting an id that is not in the manifest no longer reports success
  ([\#177](https://github.com/ohdsi/Picard/issues/177)).**
  `deleteConceptSet()`’s not-found branch was a bare `invisible(NULL)`
  with no [`return()`](https://rdrr.io/r/base/function.html), so
  execution carried on with `label` and `file_path` as `NA`, ran the
  UPDATE against no row, and printed the success message.

- **`deleteCohort(cascade = TRUE)` no longer drops a cohort from the
  DBMS when its manifest row could not be marked deleted
  ([\#177](https://github.com/ohdsi/Picard/issues/177))**, and its
  closing message reports what actually happened rather than naming the
  target unconditionally. The DBMS cleanup iterated the full requested
  set; it now iterates only the ids whose row actually flipped.

- Both deletes return something usable: the ids they marked deleted,
  invisibly — `deleteCohort()` an integer vector, deepest dependent
  first, `deleteConceptSet()` the single id, and an empty integer vector
  when nothing was deleted. Both previously returned `invisible(NULL)`,
  and the concept-set method documented a `TRUE`/`FALSE` it never
  returned.

- Both deletes remove the file with
  [`fs::file_delete()`](https://fs.r-lib.org/reference/delete.html)
  rather than [`unlink()`](https://rdrr.io/r/base/unlink.html).
  [`unlink()`](https://rdrr.io/r/base/unlink.html) signals failure with
  a return code and raises nothing, so the `tryCatch` around it — and
  its “Could not delete file” warning — could never fire.

- Internal helpers `cascadeStaleDownstream()` and
  `findTransitiveDependents()` are renamed
  [`cascade_stale_downstream()`](https://ohdsi.github.io/Picard/reference/cascade_stale_downstream.md)
  and
  [`find_transitive_dependents()`](https://ohdsi.github.io/Picard/reference/find_transitive_dependents.md),
  and `CohortManifest`’s private wrappers of the same names are gone —
  their call sites use the helpers directly. Neither was exported, so no
  study code can be calling them; snake_case is the package’s convention
  for internal helpers.

- **[`initConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/initConceptSetManifest.md)
  and
  [`loadConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/loadConceptSetManifest.md)
  work from anywhere inside the study repo, not only from its root
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).** Both now
  discover the repository root with
  [`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md),
  rebuild the folder path from it and hand it to the manifest — the
  shape
  [`initCohortManifest()`](https://ohdsi.github.io/Picard/reference/initCohortManifest.md)
  /
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  already had. Previously the folder path was taken as given, so the two
  sides resolved differently from a subdirectory.

- **`CohortManifest$statusReport()` no longer errors on an empty
  manifest ([\#161](https://github.com/ohdsi/Picard/issues/161)).** Its
  empty branch built a tibble but never returned it, so execution fell
  through to the `depends_on` parse and assigned a list into a column of
  a zero-row frame. It now returns the documented six-column shape, so a
  caller gets the same columns whether or not the manifest holds
  cohorts.

- The `CohortManifest`/`ConceptSetManifest` lockstep convention is now
  enforced by a test rather than left to review
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).
  `test-manifest-parity.R` diffs the two classes’ member sets against
  `manifest_parity_allowlist()`, an explicit record of the differences
  that are intentional — the cohort derived tier, DBMS generation and
  source routes; concept-set vocabulary tooling, composition and file
  registration. A member added to one class with no counterpart and no
  allowlist entry fails; so does an allowlist entry for something that
  no longer deviates. `CLAUDE.md` points at it as the source of truth
  for what may differ.

- **`combineConceptSets()` accepts `conceptSetEntries`** — manifest rows
  from a query method — alongside `conceptSetIds`
  ([\#161](https://github.com/ohdsi/Picard/issues/161)). The entry route
  is preferred and matches the cohort builders: the rows carry their
  labels, so a mistyped id cannot silently select a different concept
  set. Passing `conceptSetIds` still works but now warns, suppressible
  with `options(picard.suppressIdRouteWarning = TRUE)`, as in the
  builders.

- **`viewManifest()` takes the same arguments and uses the same renderer
  on both manifests
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).** Both are now
  `viewManifest(filter, tags_format, tagDelimiter)` rendering through
  [`DT::datatable()`](https://rdrr.io/pkg/DT/man/datatable.html); the
  concept-set version previously took `tags_format` only and opened
  [`utils::View()`](https://rdrr.io/r/utils/View.html), and the cohort
  version took `tagDelimiter` only. Both now show a `status` column. In
  the viewer `tags_format = "nested"` means tags flattened to readable
  `key: value` pairs — a browser table cannot render the nested tibble
  `tabulateManifest()` returns.

- `ConceptSetManifest` gains the entry-tibble resolvers `CohortManifest`
  had, so both validate a passed manifest row the same way and name
  their own query methods in the error.

- The “label is already in use” abort is written in one place for both
  manifests ([\#161](https://github.com/ohdsi/Picard/issues/161)). It
  had seven copies — each class’s uniqueness validator, its
  metadata-update path, and the upsert gates — so the two classes could
  report the same mistake differently. The uniqueness check also gained
  an `excludeId`, so a rename asks “is this label taken by anyone
  *else*” through the same query an add uses to ask “is it taken at
  all”; the update paths no longer carry their own SQL for it.

- **`ConceptSetManifest` gains `statusReport()`,
  [`print()`](https://rdrr.io/r/base/print.html) and `reloadFromDb()`
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).** All three are
  type-agnostic and existed on `CohortManifest` only. The concept-set
  report carries `id`, `label`, `category` and `status` — there is no
  source route or dependency graph to show — and
  [`print()`](https://rdrr.io/r/base/print.html) reports no stale tier,
  since nothing is generated into the CDM for a concept set.

- `CohortManifest$print()` is unchanged in content but now writes
  through `cli`’s `cat_*()` functions rather than
  [`cat()`](https://rdrr.io/r/base/cat.html). Output still goes to
  stdout, so `capture.output(print(x))` keeps working.

- **`ConceptSetManifest$tabulateManifest(tags_format = "nested")` no
  longer errors when a tag is stored as JSON `null`
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).** It built
  `tag_value` with [`unlist()`](https://rdrr.io/r/base/unlist.html),
  which drops a `NULL` element, so `tag_value` came back shorter than
  `tag_name` and the call failed with “columns must have compatible
  sizes”. Both manifests now reshape tags through one shared helper,
  which maps each value individually and turns a null into `NA`. The
  cohort side already behaved this way.

- **`ConceptSetManifest$tabulateManifest()` now returns a `status`
  column**, matching the cohort manifest
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).
  `filter = "deleted"` previously returned rows with no way to tell
  their state apart.

- **A concept set whose file path is already registered is rejected with
  a message naming the entry that owns it
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).**
  `ConceptSetManifest` had no R-level file-path check, so the duplicate
  reached the partial unique index and surfaced as a raw
  `UNIQUE constraint failed` after a file had already been staged, with
  no indication of which entry was in the way. It now carries
  `validate_filepath_unique()` alongside `validate_label_unique()`, the
  pair `CohortManifest` already had, and both classes resolve a `label`
  or a `file_path` to an id through one shared lookup scoped to
  whichever statuses count as registered.

- **Concept set manifest indexes can be corrected rather than being
  frozen at creation
  ([\#161](https://github.com/ohdsi/Picard/issues/161)).** Both
  manifests now build their `label` and `file_path` unique indexes
  through one shared mechanism, scoped to whichever statuses count as
  registered — `'active'` and `'stale'` for cohorts, `'active'` alone
  for concept sets, which have no stale tier. The concept-set side
  previously used `CREATE UNIQUE INDEX IF NOT EXISTS`, which is a no-op
  against an existing index of that name whatever predicate it carries,
  so a manifest kept whatever scoping it was first created with and the
  predicate could never be widened or fixed. Opening a manifest rewrites
  either index once if its definition has drifted, and backfills one
  that is missing; when the definitions already match nothing is
  touched, so a load does not rewrite the sqlite file.

- Two labels reducing to the same filename (`"T2D broad"` and
  `"T2D (broad)"`) are rejected instead of overwriting each other. This
  closes a data-loss bug in the derived builders, where the second build
  destroyed the first cohort’s SQL file and only then failed on the
  file-path unique index.

- Derived cohort SQL is written with
  [`readr::write_lines()`](https://readr.tidyverse.org/reference/read_lines.html)
  instead of base
  [`writeLines()`](https://rdrr.io/r/base/writeLines.html), which
  emitted CRLF on Windows. Because a row’s hash is read back off the
  file, the same cohort hashed differently per platform, so
  collaborators disagreed about what needed regenerating. **Windows
  users will see existing derived cohorts regenerate once.**

- `importAtlasCohorts()` / `importAtlasConceptSets()` validate the load
  table before requiring an ATLAS connection, so a malformed load file
  is reported directly.

- ATLAS imports now sort the keys of every JSON object before
  serializing, not just the `items` array of a concept set and the
  top-level circe slots of a cohort
  ([\#139](https://github.com/ohdsi/Picard/issues/139)). WebAPI appears
  to serialize a concept from a hash-ordered map — the key order seen in
  the wild is alphabetical except for the two `VALID_*_DATE` fields —
  which is free to vary between calls, and a varying key order rewrites
  the JSON file, its content hash and therefore the manifest sqlite,
  showing up as an uncommitted change in git. The `items` sort added in
  0.0.8 fixed the reported symptom; this closes the remaining latent
  half, and applies to the cohort path too, which had the same exposure
  below its top level. Expect one refetch to rewrite existing
  ATLAS-sourced JSON, after which it is stable.

- Hardened the private layer of both manifest classes
  ([\#167](https://github.com/ohdsi/Picard/issues/167), contributed by
  [@chenyangsu](https://github.com/chenyangsu) in
  [\#175](https://github.com/ohdsi/Picard/issues/175)). SQL parameters
  are bound rather than interpolated in
  `validate_parent_cohorts_exist()` and in **ten** tag queries across
  the two classes; guard clauses that computed `invisible(NULL)` and
  carried on now [`return()`](https://rdrr.io/r/base/function.html); and
  `insert_cohort()` / `insert_concept_set()` allocate the next id and
  insert inside one
  [`DBI::dbWithTransaction()`](https://dbi.r-dbi.org/reference/dbWithTransaction.html),
  so two processes registering against the same manifest cannot both
  compute the same `cohort_definition_id`. Two of those fixed returns
  were a user-visible bug rather than tidiness: `removeCohortTag()` /
  `removeConceptSetTag()` warned that the tag was absent, fell through,
  wrote the unchanged tags back, and then reported `"Removed tag 'X'"` —
  success for a removal that never happened.

- `syncManifest()` now runs its reconciliation loop inside a
  transaction, so a failure partway no longer leaves the manifest
  half-synced. This required making `findTransitiveDependents()` and
  `cascadeStaleDownstream()` accept an open connection: each previously
  opened its own by path, and the loop calls both, so under a write
  transaction the nested write failed with `database is locked`. Both
  now take an optional `conn` — supplied means reuse and do not close,
  omitted means open-and-close as before, which keeps their standalone
  use working. A rollback also resyncs the in-memory manifest from disk,
  since the loop mutates it before the database write is final.

- `addConceptSetFile()` checks label uniqueness before staging the file.
  A duplicate label previously fell through to the filename-collision
  guard and was reported as a *staging* problem — “its definition file
  would overwrite the one registered to entry 1”, with a hint claiming
  the two labels “differ only in characters that snake_case drops” while
  comparing a label to itself. `addCirceCohort()` has always checked the
  label first; the two classes now fail the same way on the same
  mistake.

- Corrected the `archive` documentation on
  [`resetCohortManifest()`](https://ohdsi.github.io/Picard/reference/resetCohortManifest.md)
  and
  [`resetConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/resetConceptSetManifest.md).
  It claimed `archive` defaults to `TRUE` and that source files “can be
  restored”; the default is `FALSE` and a `"manifest"` reset deletes
  `json/`, `sql/` and `derived/` outright. The behaviour is intended and
  unchanged — pass `archive = TRUE` to keep a restorable copy. The
  interactive prompt was always accurate; the help page was not, which
  mattered for scripted callers passing `confirm = FALSE`
  ([\#173](https://github.com/ohdsi/Picard/issues/173)).

- A manifest object whose SQLite file is deleted beneath it — by
  `resetCohortManifest(scope = "manifest"/"full")`, a `git checkout`, or
  a manual delete — now aborts on its next method call instead of
  silently recreating the file as an empty database and failing with
  `no such table` ([\#69](https://github.com/ohdsi/Picard/issues/69)).
  Because the bogus file then existed, the next
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  passed its own existence check and failed deeper still. Every method
  that opens a connection now goes through a guarded `safe_connect()`;
  only manifest creation connects directly. A database already left in
  the broken state is now reported as not being a picard manifest,
  rather than raising a raw SQLite error.

## picard 0.0.8

### Breaking Changes

- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  now requires all six builder scripts and aborts before sourcing
  anything if one is missing or if `inputs/cohorts/R/` or
  `inputs/conceptSets/R/` contains any other `.R` file (previously these
  were skipped silently). Studies that deleted unused builders should
  recreate them with
  [`makeInputBuilderScript()`](https://ohdsi.github.io/Picard/reference/makeInputBuilderScript.md),
  and studies with `build_dependent_cohorts_cohort.R` should rename it
  to `build_dependent_cohorts.R`. Helper code belongs in a subfolder
  such as `inputs/cohorts/R/src/`. The now-meaningless `warnMissing`
  argument is removed
  ([\#116](https://github.com/ohdsi/Picard/issues/116)).

### Task Change Detection

- `CohortManifest$getManifestHash()` now also covers each cohort’s
  label, category, and tags, so renaming, recategorizing, or retagging a
  cohort reruns tasks — tasks often select cohorts by that metadata. A
  cohort’s definition hash (`CohortDef$getSqlHash()`) still covers only
  its SQL.
- New `ConceptSetManifest$getManifestHash()`, consistent with the cohort
  version: each concept set’s normalized expression JSON plus its label,
  category, and tags.
- [`shouldRerunTask()`](https://ohdsi.github.io/Picard/reference/shouldRerunTask.md)
  now reruns a task when the **concept set manifest** changes
  ([\#125](https://github.com/ohdsi/Picard/issues/125)), e.g. merging
  two categories, or when **`renv.lock`** changes — the R version or any
  package’s version, source, or remote SHA
  ([\#118](https://github.com/ohdsi/Picard/issues/118)).
- [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md),
  [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md),
  and
  [`testStudyTask()`](https://ohdsi.github.io/Picard/reference/testStudyTask.md)
  gain a `forceRerun` argument (default `FALSE`) that bypasses change
  detection: `TRUE` reruns every task, and a vector of task file names
  reruns only those. Forced runs are still recorded in
  `task_run_history.csv` and noted in the pipeline log.
- `exec/logs/task_run_history.csv` gains `concept_set_manifest_hash` and
  `renv_lock_hash` columns. Existing history rows have no recorded value
  for them, and the cohort hash now includes metadata, so every task
  reruns once after upgrading. Studies without a concept set manifest or
  `renv.lock` hash to a stable sentinel and are not rerun on every run.

### New Features

#### Parameterized Input Builder Scripts

- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  gains `configBlock` and `pipelineVersion` arguments. Builder scripts
  run once per config block, with the current block and pipeline version
  exposed as an `inputBuilderEnv` object so scripts can build execution
  settings (e.g. to resolve concept sets for SQL cohorts) without
  hard-coding either value. The generated `main.R` passes `dbIds`.
  [`createInputBuilderEnv()`](https://ohdsi.github.io/Picard/reference/createInputBuilderEnv.md)
  builds the same object for interactive use
  ([\#109](https://github.com/ohdsi/Picard/issues/109)).
- [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  /
  [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
  gain `skipInputBuilders` (default `TRUE`). With `FALSE`, the pipeline
  sources the builder scripts for each config block right before
  generating that block’s cohorts, so database-specific builder changes
  are not overwritten by the next database. By default the builders are
  still sourced from `main.R` / `test_main.R`.

#### Per-Config-Block Pipeline Execution

- [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  /
  [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
  now walk the config blocks one at a time — input builders, then that
  block’s cohort generation, then its tasks — instead of generating
  every database’s cohorts up front. A builder that makes
  database-specific manifest changes is therefore no longer overwritten
  by the next database’s builders before its cohorts are built.
- Whether a cohort needs regenerating is decided from that database’s
  checksum table rather than from the manifest’s shared `stale` flag, so
  a cohort already generated in one database is not skipped in the next.

#### Initializing Into an Existing Directory

- `UlyssesStudy$initUlyssesRepo()` now works in an existing empty
  directory, and gains an `allowExisting` argument (default `FALSE`) to
  initialize into a non-empty one: only missing scaffold files are
  added, existing files are never overwritten, and the required entries
  are merged into an existing `.gitignore`. An existing git repository
  is left for the user to commit
  ([\#148](https://github.com/ohdsi/Picard/issues/148)).

#### Fail Fast on Script and ATLAS Errors

- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  and
  [`sourceDisseminationScripts()`](https://ohdsi.github.io/Picard/reference/sourceDisseminationScripts.md)
  stop at the first failing script instead of running the rest and
  reporting afterwards, so a broken builder cannot leave a half-built
  manifest for the next script to work from. Both gain `stopOnError`
  (default `TRUE`); `FALSE` restores the collect-and-report behavior
  ([\#123](https://github.com/ohdsi/Picard/issues/123)).
- `$checkAtlasCohorts()` / `$updateAtlasCohorts()` and their concept set
  counterparts now abort when a definition fetch from ATLAS fails,
  rather than skipping it silently and reporting the manifest as synced.
  Both gain `stopOnError` (default `TRUE`); `FALSE` skips the failed
  fetches and continues.

#### Manifest Builders and Queries

- `$buildStratifiedCohorts()` gains `stopIfExists` (default `TRUE`),
  matching the other derived builders: `FALSE` updates
  already-registered strata in place and creates any new ones, so a
  stratification can be re-run after editing its strata.
- `$retrieveCohortCounts()` returns counts only for cohorts registered
  in the manifest. Requested ids are intersected with the manifest, and
  an empty result is returned without querying when none match, so
  leftover cohort ids in a shared cohort table no longer appear in
  `cohortCounts.csv`.
- The `cohortManifestSnapshot.csv` written by
  [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  now uses the wide tag format — one column per tag key — so the
  provenance snapshot is readable in a spreadsheet.

### Bug Fixes

- `ExecutionSettings` now accepts any `DatabaseConnectorConnection`,
  including the DBI-backed connections used for DuckDB and SQLite, not
  only JDBC connections
  ([\#150](https://github.com/ohdsi/Picard/issues/150)).
- Cohort generation reads checksum-table query results by position, so
  checksums are found regardless of the column-name case a DBMS returns
  ([\#149](https://github.com/ohdsi/Picard/issues/149)).
- `buildCompositeCohort()` SQL no longer uses
  `COUNT(DISTINCT ...) OVER (...)`, which PostgreSQL and SQL Server
  reject, so composite cohorts now generate on those platforms
  ([\#155](https://github.com/ohdsi/Picard/issues/155)).
- [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  /
  [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
  now generate cohorts in every config block passed to `configBlock`.
  Previously cohorts were only generated in the first block, so tasks
  for the other databases ran against cohort tables that had not been
  built for that run.
- Renaming a derived cohort through its builder with
  `stopIfExists = FALSE` now rewrites the definition at its registered
  file path instead of writing a second file named after the new label
  and leaving the old one behind. The derived builders refuse to move a
  registered cohort to a different path.
- `tabulateManifest()` no longer errors on a tag whose value is `null`;
  such tags come back with an `NA` value.
- `$extractSourceCodes()` no longer aborts in a non-interactive session.
  [`utils::menu()`](https://rdrr.io/r/utils/menu.html) cannot run
  non-interactively, so the source-vocabulary prompt errored out
  whenever the method was called from a script rather than the console.
  The suggestion is now offered only when
  [`interactive()`](https://rdrr.io/r/base/interactive.html); otherwise
  the `sourceVocabs` argument is used as given.
- Cohort table existence is now checked with
  [`DatabaseConnector::existsTable()`](https://ohdsi.github.io/DatabaseConnector/reference/existsTable.html),
  and a failing check aborts naming the schema, table, and database
  instead of being reported as “table missing” — a connection,
  permission, or identifier problem no longer looks like an absent
  table. A failure to create a cohort table is likewise an error rather
  than a danger message the run continued past.
- `makeInputBuilderScript(type = "buildDependentCohorts")` now writes
  `build_dependent_cohorts.R` instead of
  `build_dependent_cohorts_cohort.R`, which
  [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  never sourced.
- The input builder templates now run without error when unpopulated:
  the ATLAS builders are fully commented out, with instructions to
  uncomment each step as needed (previously they created a blank load
  csv and connected to ATLAS on every run); the Capr, SQL and
  dependent-cohort builders create their manifest on first run; and the
  Capr builders no longer require Capr until Capr code is added
  ([\#116](https://github.com/ohdsi/Picard/issues/116)).
- `$updateAtlasCohorts()` / `$updateAtlasConceptSets()` no longer error
  when the manifest has no ATLAS entries.
- Corrected the ATLAS import builder templates
  ([\#112](https://github.com/ohdsi/Picard/issues/112)): the import step
  now comes before the sync step, both templates note that JSON files
  dropped into `json/` without registration are deleted as orphans, and
  the concept set template listed the wrong load csv columns (`category`
  is required; `domain`/`sourceCode` are optional tags) and wrongly
  claimed dropped-in JSON files are auto-registered. Both templates now
  note that `stopIfExists = FALSE` matches rows by label (rename via
  `$updateCohortLabel()`/`$updateConceptSetLabel()`), and their headers
  use the generated file names.
- The ATLAS concept set builder template’s one-time import is now a
  single `if`/`else` block rather than two brace-less `if` statements.
- The generated `main.R` now runs
  [`renv::restore()`](https://rstudio.github.io/renv/reference/restore.html)
  by default ([\#113](https://github.com/ohdsi/Picard/issues/113)).
- `$buildCompositeCohort()` documentation now describes `minEventCount`
  accurately (the number of criteria cohorts a subject must belong to,
  default 1 = any of them), and a warning is raised when it is not
  supplied, recommending the number of criteria cohorts for an
  intersection ([\#126](https://github.com/ohdsi/Picard/issues/126)).
- Fixed the generated `main.R`
  ([\#115](https://github.com/ohdsi/Picard/issues/115)):
  [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  is passed its required `updateType`,
  [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  is called with `pipelineVersion`/`dbIds` instead of nonexistent
  arguments, and
  [`sourceDisseminationScripts()`](https://ohdsi.github.io/Picard/reference/sourceDisseminationScripts.md)
  uses the new pipeline version. `test_main.R` gets the same
  [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  fix.
- The Study Hub templates date themselves with `date: today` instead of
  `last-modified`, and the results page sets `echo: false` /
  `warning: false`, so a rendered hub no longer shows chunk code or
  warnings.
- The repository structure vignette no longer lists a `docs/` folder in
  the study repo tree; `initUlyssesRepo()` does not create one.
- The Loading Inputs and Running the Pipeline vignettes no longer tell
  analysts to delete the builder scripts they do not use, which
  contradicted the six-script requirement above
  ([\#116](https://github.com/ohdsi/Picard/issues/116)). They now
  describe keeping all six in place and what an unpopulated template
  does and does not do.

## picard 0.0.7

### Breaking Changes

- [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
  — the `testLabel` argument is renamed to `pipelineVersion`.
  `testStudyPipeline(configBlock, testLabel = "feature_x")` becomes
  `testStudyPipeline(configBlock, pipelineVersion = "feature_x")`. The
  value has the same meaning (a test-mode namespace) and the same
  normalization, so only the argument name changes. There is no
  compatibility shim — a stray `testLabel =` now raises
  `unused argument`.

### New Features

#### Unified Test-Mode Namespaces

- In test mode, `pipelineVersion` is a single namespace that now drives
  the cohort table suffix, the `exec/results/<database>/<namespace>/`
  folder, **and** the task-run-history namespace consistently.
  Previously the results folder honored the label while cohort
  generation could fall back to `_dev`, so a task would look for a table
  that cohort generation never created (issue
  [\#104](https://github.com/OHDSI/Picard/issues/104)).
- [`testStudyTask()`](https://ohdsi.github.io/Picard/reference/testStudyTask.md)
  gains a `pipelineVersion` argument (default `"dev"`), so single-task
  and full-pipeline testing share one namespace. Two analysts on the
  same branch and schema can now run `pipelineVersion = "dev_ml"` and
  `pipelineVersion = "dev_ks"` without colliding — separate cohort
  tables, separate result folders, and separate rerun state in
  `exec/logs/task_run_history.csv`.
- A test namespace is normalized (lowercase, non-alphanumeric runs
  collapsed to `_`) but no longer silently truncated: a namespace that
  would produce a cohort table name longer than 60 characters is
  rejected before any database work.
- `pipelineVersion` remains the production semantic version in
  production mode; the branch guard (test and production runs are both
  refused on `main`) is unchanged.

#### Code State Escape Hatches

- Scoped escape hatches for the “Code state” pre-flight check, for study
  repos where files under `inputs/` churn without a deliberate edit.
  Both default to off, so unchanged studies get exactly the previous
  behavior.
  - `execStudyPipeline(ignoreUncommittedPaths = ...)` tolerates
    uncommitted changes confined to the listed repo-relative paths;
    changes anywhere else (notably `analysis/`) still fail the check.
    The list can be set once per study as `ignoreUncommittedPaths` in
    the `default:` block of `config.yml`, with the argument overriding
    it for a single run.
  - `execStudyPipeline(skipCodeStateCheck = TRUE)` skips the check
    entirely as a last resort. Deliberately not settable from
    `config.yml`.
  - Neither hatch is silent: `Code state` is reported as a **warning**
    rather than a pass, a banner names every ignored file, and the
    pipeline log records the code state and commit SHA.
  - `exec/logs/task_run_history.csv` gains `commit_sha` and `code_state`
    columns (`clean`, `dirty-ignored`, `unverified-skipped`,
    `unverified-test-mode`, `unrecorded`) so the audit trail never
    implies a clean tree when the tree was not clean. Existing history
    files are read and back-filled as `unrecorded`.

#### Tabulate and View Manifest

- Added `viewManifest()` convenience method for both `CohortManifest`
  and `ConceptSetManifest` to interactively explore manifest metadata in
  RStudio viewer with streamlined columns (id, label, category, tags,
  file_path).
- Enhanced `tabulateManifest()` with `tags_format` parameter supporting
  three formats: `"nested"` (default, parsed tags as tibble with
  tag_name/tag_value), `"json"` (raw JSON string for backward
  compatibility), and `"wide"` (expanded tags as individual columns for
  spreadsheet-like analysis).

#### Building a disseminationEnv Interactively

- Added
  [`createDisseminationEnv()`](https://ohdsi.github.io/Picard/reference/createDisseminationEnv.md)
  (exported), which builds the same `disseminationEnv` object that
  [`sourceDisseminationScripts()`](https://ohdsi.github.io/Picard/reference/sourceDisseminationScripts.md)
  injects into a dissemination script — pipeline version, database ids,
  results path and output path — so a script can be stepped through line
  by line in the console instead of only running inside the pipeline
  ([\#86](https://github.com/ohdsi/Picard/issues/86)).

#### Study Metadata and Publishing

- Added the optional `studyDescription` field to
  [`makeStudyMeta()`](https://ohdsi.github.io/Picard/reference/makeStudyMeta.md).
  When supplied, it is inserted into the generated README; when omitted,
  the existing description placeholder is retained.
- Added
  [`publishStudyHubPosit()`](https://ohdsi.github.io/Picard/reference/publishStudyHubPosit.md)
  to render and publish a Study Hub through Quarto’s public Posit
  Connect publishing API.

#### Portable Manifest File Paths

- Cohort and concept-set `file_path` values are now stored **relative to
  the study repository root** instead of the caller’s working directory,
  so
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  /
  [`loadConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/loadConceptSetManifest.md)
  resolve them identically on any machine and from any working
  directory. A file registered by one collaborator now loads for
  everyone else.
- Added
  [`findStudyProjectRoot()`](https://ohdsi.github.io/Picard/reference/findStudyProjectRoot.md)
  (exported): walks upward from a path until it finds the study-repo
  markers (`config.yml`, `README.md`, `analysis/`, `inputs/`,
  `dissemination/`). Each manifest object resolves and caches its root
  once.
- Legacy manifests keep working: a compatibility resolver tries the
  repo-root-relative location, then the manifest-folder-relative
  location, then the stored absolute path.
- Added `normalizeCohortManifestPaths()` and
  `normalizeConceptSetManifestPaths()` (exported) to rewrite legacy
  stored paths to the repo-root-relative convention in one explicit
  pass. They rewrite `file_path` only — hashes, `status`, and timestamps
  are untouched — support `dryRun = TRUE`, and report unresolvable rows
  as `broken`. Ordinary loads and `syncManifest()` never rewrite stored
  paths.
- `syncManifest()` compares file **contents**, not paths: a manifest
  whose stored paths use an older convention now syncs with no spurious
  `hash_updated` results.
- `CohortDef$getFilePath()` / `ConceptSetDef$getFilePath()` now return
  an absolute path (safe to read regardless of
  [`getwd()`](https://rdrr.io/r/base/getwd.html)); the new
  `$getDisplayPath(root = NULL)` gives a repo-root-relative path for
  display.

### Bug Fixes

- [`createExecutionSettingsFromConfig()`](https://ohdsi.github.io/Picard/reference/createExecutionSettingsFromConfig.md)
  now honors its documented default: `pipelineVersion = "prod"` (or a
  `MAJOR.MINOR.PATCH` version) uses the configured cohort table
  unchanged. Previously `"prod"` was treated as a non-semver test
  namespace and produced a `_prod`-suffixed table.
- Fixed cohort-manifest change detection for task reruns
  ([`shouldRerunTask()`](https://ohdsi.github.io/Picard/reference/shouldRerunTask.md)),
  which was broken three ways at once, so editing a cohort definition
  never re-ran the tasks that used it:
  - The hash helper called `CohortDef$getHash()`, a method renamed to
    `getSqlHash()` months earlier, so it always errored and returned
    `NA`.
  - An `NA` hash *disabled* the manifest check instead of forcing a
    rerun (masking the first bug once a study had any cohorts).
  - The computed hash was never written to
    `exec/logs/task_run_history.csv`, so even a working hash had nothing
    to compare against.
  - Now `CohortManifest$getManifestHash()` is the single source of
    truth: a deterministic SHA256 over every active/stale cohort’s
    **rendered SQL** plus its id, type, and dependency structure. Cohort
    labels, categories, and tags are excluded (renaming or retagging is
    not a definition change), and the digest is independent of file
    paths (path normalization does not force spurious reruns).
    [`shouldRerunTask()`](https://ohdsi.github.io/Picard/reference/shouldRerunTask.md)
    compares this against the hash recorded on the previous run and
    **forces a rerun whenever the hash is unavailable or was never
    recorded** (existing history rows self-heal on the next run).
    [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
    /
    [`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
    compute it once per run rather than once per task.
- Fixed several problems with the `'stale'` cohort status (see Issue
  [\#74](https://github.com/ohdsi/Picard/issues/74)). `'stale'` now
  consistently means “registered, but needs regenerating”, rather than
  removing a cohort from the study:
  - Re-running a derived cohort builder
    (e.g. `addDependentCustomCohort()`, `buildUnionCohort()`) with
    `stopIfExists = FALSE` and unchanged inputs no longer marks the
    cohort — and everything downstream of it — stale. Staleness is now
    cascaded only on a real definition change (content hash, file path,
    parents, or build rule), and a metadata-only edit no longer forces
    regeneration.
  - Stale cohorts are once again returned by
    `tabulateManifest(filter = "active")` and therefore by all
    `query...()` methods, so they can be queried by label/tag/category
    and used as parents for new derived cohorts.
  - [`generateCohorts()`](https://ohdsi.github.io/Picard/reference/generateCohorts.md)
    now lists stale cohorts in its confirmation prompt (they are exactly
    the cohorts that need generating) and flags them as such.
  - [`print()`](https://rdrr.io/r/base/print.html) and
    `getManifestStatus()` count stale cohorts as registered and break
    them out separately; `getManifestStatus()` gains `stale_count`.
  - Fixed `viewManifest()` erroring on an undefined `tags_format`
    argument; it now also shows the `status` column.
- Manifest tag parsing no longer assumes the `tags` column holds a JSON
  string (see Issue [\#78](https://github.com/ohdsi/Picard/issues/78)).
  The `query*ByTagName()` methods default to `tags_format = "nested"`,
  which returns tags as a `tag_name`/`tag_value` tibble, so internal
  callers that re-parsed that column failed with
  `Argument 'txt' must be a JSON string, URL or file.` This broke
  `importAtlasCohorts()`/`importAtlasConceptSets()` (and therefore
  [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)),
  as well as `listAllUniqueTags()` and `getTagValuesSummary()`. Tag
  parsing now goes through a shared helper that accepts JSON strings,
  nested tibbles, and already-parsed lists, and treats
  missing/empty/malformed tags as no tags.
- add `$queryConceptSetsByCategory()` it was missing
- Pipeline pre-flight checks were impossible to pass
  ([\#84](https://github.com/ohdsi/Picard/issues/84)):
  - The manifest metadata writers issued an `UPDATE` even when every
    value already matched the stored row, bumping `updated_at` and
    rewriting `cohortManifest.sqlite` / `conceptSetManifest.sqlite` on
    every metadata refresh and every ATLAS re-import. Unchanged
    assignments are now dropped, so a re-run leaves the manifest files
    byte-identical and
    [`validateCodeState()`](https://ohdsi.github.io/Picard/reference/validateCodeState.md)
    no longer sees uncommitted changes. `cascadeStaleDownstream()`
    likewise skips rows that are already stale.
  - [`validateEnvironment()`](https://ohdsi.github.io/Picard/reference/validateEnvironment.md)
    always reported “Environment drift detected!” because it tested
    [`renv::status()`](https://rstudio.github.io/renv/reference/status.html)
    for `NULL`, and
    [`renv::status()`](https://rstudio.github.io/renv/reference/status.html)
    always returns a list. It now reads the `synchronized` flag and
    compares the library and lockfile package records, and treats
    source-only mismatches as a warning rather than a blocker.
  - [`runPreflightChecks()`](https://ohdsi.github.io/Picard/reference/runPreflightChecks.md)
    ran
    [`renv::snapshot()`](https://rstudio.github.io/renv/reference/snapshot.html)
    immediately after validating that the working tree was clean, so the
    check could dirty the tree it had just approved and leave the next
    run failing its code-state check. The lockfile is now recorded
    rather than refreshed; keeping `renv.lock` current is the analyst’s
    call, via
    [`snapshotEnvironment()`](https://ohdsi.github.io/Picard/reference/snapshotEnvironment.md).
- add `stopIfExists` option to ATLAS csv load builders (see Issue
  [\#65](https://github.com/ohdsi/Picard/issues/65))
- Custom dependent cohort builder is now consistent with the other
  dependent cohort builders - the rendered SQL query is written to the
  file system, and it accepts cohort objects as inputs instead of IDs.
- Custom dependent cohort builder now also allows user to specify
  non-cohort-ID params, so the rendered SQL query can be generated in a
  single function call (see Issue
  [\#66](https://github.com/ohdsi/Picard/issues/66))
- Builder console messages clarified (see Issue
  [\#70](https://github.com/ohdsi/Picard/issues/70))
- `dplyr::select(-.data$tags_list)` in the tag-expansion helpers
  replaced with `select(-"tags_list")`; use of `.data` in tidyselect
  expressions was deprecated in tidyselect 1.2.0 and would eventually
  have errored.
- on `resetManifest` turn archive default to FALSE
- Fixed two dissemination bugs (see Issue
  [\#87](https://github.com/ohdsi/Picard/issues/87)):
  - [`prepareDisseminationData()`](https://ohdsi.github.io/Picard/reference/prepareDisseminationData.md)
    asserted that four concatenated logical flags had length 1, so it
    aborted on every call — including all-default calls — and the
    formatting step could never run.
  - The dissemination script template checked merged results for a
    `database_id` column, but
    [`importAndBind()`](https://ohdsi.github.io/Picard/reference/importAndBind.md)
    labels them with camelCase `databaseId`, so the check was always
    false. The later references to `database_id` are correct, as they
    operate on data already passed through
    [`cleanColumnNames()`](https://ohdsi.github.io/Picard/reference/cleanColumnNames.md).
- [`standardizeDataTypes()`](https://ohdsi.github.io/Picard/reference/standardizeDataTypes.md)
  no longer discards columns it cannot coerce. The default `"_id$"` rule
  matched the character `database_id` column and
  [`as.integer()`](https://rdrr.io/r/base/integer.html) silently turned
  it into `NA`, since failed coercion raises a warning rather than an
  error. A conversion that would turn a non-missing value into `NA` is
  now skipped and reported.
- Refactor `query...Manifest` methods to use `$tabulateManifest()`
  internally to be more consistent.
- Show current manifest id after import (see Issue
  [\#68](https://github.com/ohdsi/Picard/issues/68))
- remove function forced tags `route = atlas` or `route = capr` (See
  Issue [\#67](https://github.com/ohdsi/Picard/issues/67))
- in `$grabConceptInfoFromSet()` change input to conceptSetRef which
  accepts either a manifest id or a label (See issue
  [\#56](https://github.com/ohdsi/Picard/issues/56))
- Add task prefix to the
  [`importAndBind()`](https://ohdsi.github.io/Picard/reference/importAndBind.md)
  save to avoid similar output names between tasks.
- Concept sets fetched from ATLAS came back with their concepts in a
  nondeterministic order, so an unchanged definition serialized to
  different JSON — and a different content hash — on every fetch,
  dirtying the study repo’s git status (part of
  [\#84](https://github.com/ohdsi/Picard/issues/84)). Concept set
  expressions are now canonicalized before serialization: items are
  ordered by `CONCEPT_ID` (ties broken by vocabulary, code and inclusion
  flags) and circe `ConceptSets` by their `id`. Ordering is left
  untouched when any concept set lacks a usable `id`, so `CodesetId`
  references cannot break.
- Add method to ExecutionSettings to `reviewConnectionDetails()` pulls
  the connectionDetails used.
- Modify
  [`getServerCredentials()`](https://ohdsi.github.io/Picard/reference/getServerCredentials.md)
  to not evaluate full yml file, only pull the specific block and
  evaluate (See issue [\#30](https://github.com/ohdsi/Picard/issues/30),
  [\#33](https://github.com/ohdsi/Picard/issues/33)).
- Fix
  [`makeDisseminationScript()`](https://ohdsi.github.io/Picard/reference/makeDisseminationScript.md)
  change the glue brackets to carrots
- Fix bug in `$updateAtlasCohorts()`/`$updateAtlasConceptSets()` to use
  tags in json mode after tab format change.
- Regenerated `inst/agent/05-manifest-management.md` from
  `vignettes/manifest_management.Rmd`. It had not been synced since
  `viewManifest()` and the `tabulateManifest(tags_format = ...)` options
  were added, so agents in generated study repos were reading stale
  manifest guidance.
- [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)/[`testStudyPipeline()`](https://ohdsi.github.io/Picard/reference/testStudyPipeline.md)
  no longer go silent during a run (see Issue
  [\#85](https://github.com/ohdsi/Picard/issues/85)).
  [`execute_pipeline()`](https://ohdsi.github.io/Picard/reference/execute_pipeline.md)
  used `sink(type = "output")` to capture console output into the
  pipeline log, which redirected every `cli` info bullet and error away
  from the console for the entire run — nothing showed up live,
  including the detail of a task’s actual error. The sink is removed
  entirely: console output now streams normally, and the log file is
  instead written explicitly with high-level milestones (config
  block/task start, success, failure) plus a full error detail block
  (class, call, message) on failure. Separately,
  [`execute_task()`](https://ohdsi.github.io/Picard/reference/execute_task.md)
  was calling [`stop()`](https://rdrr.io/r/base/stop.html) from inside
  its per-expression error handler, which skipped the subsequent
  `recordTaskExecution(..., errorMessage = ...)` call entirely — so
  `task_run_history.csv` never recorded the real error message for a
  failed task, only whatever generic message the caller happened to
  re-throw. The detailed message is now recorded correctly.
- Improved cohort-generation reporting (see Issue
  [\#77](https://github.com/ohdsi/Picard/issues/77)): failures now use
  prominent danger-level messages with the failed cohort, label, and
  underlying error, remaining cohorts are reported as not generated, and
  the final summary says generation failed when appropriate. The cohort
  lookup now checks for missing manifest entries before accessing their
  fields, and cancellation guidance points to builder scripts and
  manifest methods instead of only `cohortsLoad.csv`.
- [`generateCohorts()`](https://ohdsi.github.io/Picard/reference/generateCohorts.md)
  now delegates table creation to
  `executeCohortGeneration(confirm = FALSE)`, avoiding duplicate table
  checks and connection cycles while still creating missing tables
  automatically. The full cohort-count table is no longer printed to the
  console; a compact count summary and the saved `cohortCounts.csv` path
  are reported instead.
- `initUlyssesRepo()` now aborts when its target repository directory
  already exists, preventing initialization from overwriting an existing
  repository.

## picard 0.0.6

### New Features

#### Custom Dependent SQL Cohorts

- Added
  `$addDependentCustomCohort(filePath, label, category, dependentCohortIdList, tags)`
  to register hand-written SQL cohorts that depend on one or more
  existing manifest cohorts.
- Introduced `custom_derived` as an explicit cohort type for
  dependency-aware custom SQL, distinct from base `custom` SQL cohorts
  added with `$addSqlCohort()`.
- Removed the older `buildCustomDependentCohort()` pathway in favor of a
  single add-style workflow for dependent custom SQL.
- `dependentCohortIdList` is now stored as named dependency metadata and
  reused at execution time, so user-defined SqlRender placeholders such
  as `@inc_cohort_id`, `@exc_cohort_id`, or any other non-reserved
  parameter names can be injected from manifest metadata.
- Dependency-aware custom SQL must preserve the standard Picard cohort
  write contract by deleting from and inserting into
  `@target_database_schema.@target_cohort_table` using
  `@target_cohort_id`.
- Execution logic now treats `custom_derived` like other derived cohorts
  for dependency-hash comparison, checksum persistence, and
  stale-cascade behavior rather than using raw SQL hash logic.
- Dependent cohort review and generation summaries now include
  `custom_derived` cohorts explicitly.
- bug fix to deal with named list of dependent cohort ids

#### Derived Cohort Builder API (Entry-First)

- **API CHANGE**: derived cohort builders in `build_dependent_cohorts.R`
  now support entry-row inputs (from `queryCohortsByLabel()` and similar
  query methods) as the preferred interface instead of raw cohort IDs.
- Updated builders include: `$buildSubsetCohortTemporal()`,
  `$buildUnionCohort()`, `$buildComplementCohort()`,
  `$buildCompositeCohort()`, `$buildDemographicCohort()`,
  `$buildStratifiedCohorts()`, `$buildOPriorT()`, `$buildTPriorO()`, and
  `$buildCensorCohort()`.
- Legacy ID-based arguments remain supported for backward compatibility,
  with migration guidance warnings when using ID routes.
- Added input-route validation to enforce mutually exclusive usage of ID
  arguments vs entry arguments within each build call.

#### Comprehensive Tag Management API for CohortManifest and ConceptSetManifest

##### New Tag Manipulation Functions (Both Manifests)

- `$addCohortTag(cohortId, tagName, tagValue)` / `$addConceptSetTag()` -
  Add a single tag non-destructively
- `$removeConceptSetTag(conceptSetId, tagName)` / `$removeCohortTag()` -
  Remove a specific tag from a cohort/concept set
- `$modifyCohortTagValue(cohortId, tagName, newValue)` /
  `$modifyConceptSetTagValue()` - Update an existing tag value
- `$getCohortTags(cohortId)` / `$getConceptSetTags()` - Retrieve all
  tags for a manifest entry as a named list
- `$mergeTagsIntoCohort(cohortId, newTags)` /
  `$mergeTagsIntoConceptSet()` - Additive tag merge (preserves existing
  unspecified tags)
- `$listAllUniqueTags()` - Discover all unique tag names in use across
  the manifest
- `$getTagValue(cohortId, tagName)` / `$getTagValue()` - Convenience
  function for single tag retrieval
- `$renameTagKey(oldTagName, newTagName, cohortIds = NULL)` /
  `$renameTagKey()` - Batch rename tag key across specified or all
  manifest entries
- `$bulkModifyTagValue(tagName, oldValue, newValue)` /
  `$bulkModifyTagValue()` - Batch update all tags matching a name/value
  pair

##### New Tag Query Functions (Both Manifests)

- `$queryCohortsMissingTag(tagName)` / `$queryConceptSetsMissingTag()` -
  Quality audit: find manifest entries lacking a specific tag
- `$queryCohortsWithTagValues(tagValueMapping)` /
  `$queryConceptSetsWithTagValues()` - Clean multi-tag AND-logic queries
  using named list syntax (e.g.,
  `list(status = "approved", owner = "alice")`)
- `$getTagValuesSummary(tagName)` - Audit tag value frequency and
  distribution across the manifest

##### Benefits

- **Non-destructive operations**: Additive functions like
  `addCohortTag()` and `mergeTagsIntoCohort()` preserve existing tags
- **Batch operations**: Rename and bulk-modify functions streamline
  large-scale tag updates
- **Quality workflows**: Missing-tag queries and summaries enable data
  quality and QA audits
- **Clean query syntax**: Named list interface replaces manual “name:
  value” string construction
- **Consistent API**: Identical method names and signatures across
  CohortManifest and ConceptSetManifest

#### Definition Updates and Upsert API

##### Capr

- New `$updateCaprCohort()` / `$updateCaprConceptSet()`: overwrite a
  registered JSON definition in place — same ID and file path, hash
  refreshed, derived dependents marked `stale`, no-op when the
  definition is unchanged.
- `$addCaprCohort()` / `$addCaprConceptSet()` gain
  `stopIfExists = FALSE` to upsert instead of erroring on an existing
  label (metadata refreshed; tags replaced only when supplied).
- `$addCaprConceptSet()` now records `route = "capr"` for provenance
  parity with cohorts.

##### ATLAS

- `$addAtlasCohort()` / `$addAtlasConceptSet()` gain
  `stopIfExists = FALSE`: fetch the current ATLAS definition and update
  the registered entry in place.
- `importAtlasCohorts()` / `importAtlasConceptSets()` are now strictly
  **one-time imports**: they fail fast before importing anything when
  rows are already registered by `atlasId` or when labels collide.
- The import ATLAS templates now run `updateAtlasCohorts()` /
  `updateAtlasConceptSets()` unconditionally **before** the import
  section, so every
  [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  run syncs registered definitions with ATLAS first. The one-time import
  section is skipped once the load CSV has been deleted (the documented
  post-import step), keeping `main.R` re-runs safe.

##### Derived Cohorts

- All eight builder functions (`buildUnionCohort`,
  `buildSubsetCohortTemporal`, `buildComplementCohort`,
  `buildCompositeCohort`, `buildDemographicCohort`, `buildOPriorT`,
  `buildTPriorO`, `buildCensorCohort`) plus `addDependentCustomCohort()`
  gain `stopIfExists = FALSE`: update parents, build parameters, and
  (for custom SQL) the file registration in place — SQL re-rendered,
  `depends_on`/`dependency_rule`/hash replaced, cohort marked `stale`,
  staleness cascaded to dependents.
- `dependentCohortIdList` entries now accept **vectors of cohort IDs**
  (rendered comma-separated by SqlRender for
  `IN (`[`@param`](https://github.com/param)`)` clauses); all IDs flow
  into `depends_on`.

##### Accidental-Collision Guards on All Upserts

Every `stopIfExists = FALSE` upsert verifies identity before any
mutation to prevent silently replacing an unrelated entry under a typo’d
label: - **ATLAS** route: the registered `atlasId` tag must match the
`atlasId` passed; entries without an `atlasId` tag cannot be updated via
the ATLAS route. - **Capr** route: `updateCaprCohort()` requires
`route = "capr"`; `updateCaprConceptSet()` refuses ATLAS-registered
concept sets. - **Derived builders**: the existing cohort’s type must
match the type the builder creates (a union can only be updated by
`buildUnionCohort()`, etc.). - Intentional cross-boundary changes remain
possible as an explicit two-step (retag then rebuild, or delete +
rebuild); error messages state this.

#### Deletion and Dependency Integrity

- `$deleteCohort()` now refuses to orphan derived dependents; new
  `cascade = TRUE` parameter deletes the whole dependent subtree
  deepest-first (with optional `dropFromDBMS = TRUE` for DBMS cleanup).
- `$syncManifest()` cascades soft-deletion to dependents when a parent’s
  file has gone missing (new `cascade_deleted` action).
- Dependency-cycle guard: a cohort cannot be updated to depend on itself
  or one of its own dependents.
- `topological_sort()` now reports dangling parent references explicitly
  instead of a misleading “possible circular dependency” error.

#### Pipeline Safety

- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  no longer swallows builder-script errors: failures are aggregated
  across all scripts and raised as a single abort, so a failed input
  build can never be followed by
  [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  running on an incomplete or stale manifest.

#### Agent Skills

- **Capr Cohort Generation**: New agent skill for building OHDSI cohorts
  programmatically using Capr
- **Dependent Cohort Builder**: New agent skill for constructing derived
  cohorts (temporal subsets, unions, complements, demographic filters,
  stratification) with automatic parent verification and dependency
  tracking

### Bug Fixes

- Stale cohorts were unreachable by
  [`generateCohorts()`](https://ohdsi.github.io/Picard/reference/generateCohorts.md)
  — three `status = 'active'` filters dropped them from the dependency
  graph, the in-memory manifest, and dependency hashing, so the stale →
  regenerate → re-activate flow could never run.
- `checkAtlasConceptSets()` crashed on call due to undefined
  `cm_atlas_subset` / `atlas_id` variables and a nonexistent `filePath`
  column; `updateAtlasConceptSets()` targeted a nonexistent `timestamp`
  column.
- `updateAtlasCohorts()` never refreshed the in-memory manifest after
  updates; fetch-failure handlers in all four Atlas check/update methods
  didn’t skip failed iterations; early no-op exits fell through instead
  of returning.
- `deleteCohort()` fell through silently when the ID didn’t exist and
  never refreshed the in-memory manifest.
- `addCaprConceptSet()` now raises a clean duplicate-label error instead
  of a raw SQLite unique-index failure.
- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  error handlers assigned to handler-local copies of the errors list
  (scoping bug), so `error_summary` never reported anything.
- In concept set manifest, check atlasId tag for existing entry in
  manifest. `$addAtlasConceptSet()` missing addition of atlasId tag.
- Flag which cohort tables are missing for cohort generation.
  Interactive mode to build cohort tables within
  `$executeCohortGeneration()`.
- Change agent mode to correct GitHub Copilot format (i.e. `/.github`).
- Clean vignettes and documentation to reflect current state of API.
- Add option that `createBlank...` will open the file.

#### Unit Tests

- Expanded `test-CohortManifest-management.R` (80 passing tests).
- New `test-ConceptSetManifest-management.R` (33 passing tests).
- New `test-sourceInputBuilderScripts.R` (6 passing tests).
- New `test-CohortManifest-tags.R` covering the full tag manipulation
  and query API.

## picard 0.0.5

### Manifest API Enhancements

**API CHANGES**:

- [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  and
  [`loadConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/loadConceptSetManifest.md)
  now include `autoSync` (default `TRUE`) and `verbose` (default `TRUE`)
  parameters for controlling manifest initialization behavior  
- [`resetCohortManifest()`](https://ohdsi.github.io/Picard/reference/resetCohortManifest.md)
  and
  [`resetConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/resetConceptSetManifest.md)
  now include `archive` parameter (default `TRUE`) to create timestamped
  backups of manifest database and files before reset  
- `importAtlasCohorts()` and `importAtlasConceptSets()` **API CHANGE**:
  changed from file-based (`conceptSetsLoadPath = "path/to/file.csv"`)
  to dataframe-based
  (`conceptSetsLoad = dataframe, atlasConnection = NULL`). Users now
  call
  [`readr::read_csv()`](https://readr.tidyverse.org/reference/read_delim.html)
  first, then pass the resulting dataframe. Dataframe must contain
  columns: `atlasId`, `label`, `category` (plus optional tag columns)

### Input Builder Scripts

**Pre-Pipeline Input Loading System**
(`sourceInputBuilderScripts(verbose = TRUE)`):

- Auto-discovery and sourcing of builder scripts for pre-processing the
  pipeline  
- Loads concept set definitions from `inputs/conceptSets/R/` directory
  (sourced first)  
- Loads cohort definitions from `inputs/cohorts/R/` directory (sourced
  second)  
- Called automatically from `main.R` before the main pipeline executes

**Six Template Builder Scripts** (auto-populated in project init):

1.  **Concept Set Builders**:

    - `import_atlas_concept_set.R` — bulk import from ATLAS via CSV +
      WebAPI connection  
    - `import_capr_concept_set.R` — programmatic definition using Capr
      functions

2.  **Cohort Builders**:

    - `import_atlas_cohort.R` — bulk import from ATLAS via CSV + WebAPI
      connection  
    - `import_capr_cohort.R` — programmatic cohort definitions with
      Capr  
    - `import_sql_cohort.R` — register hand-written SQL cohorts from
      `inputs/cohorts/sql/`  
    - `build_dependent_cohorts.R` — create derived cohorts (temporal,
      union, complement, O-Prior-T, T-Prior-O, censor)

**Mandatory Source Order** ⚠️:

- [`sourceInputBuilderScripts()`](https://ohdsi.github.io/Picard/reference/sourceInputBuilderScripts.md)
  now enforces strict source order to respect dependencies:
  1.  Concept set builders (import_atlas_concept_set →
      import_capr_concept_set)  
  2.  Cohort builders (import_atlas_cohort → import_capr_cohort →
      import_sql_cohort → build_dependent_cohorts)  
- This ensures concept sets are always loaded before cohorts, and base
  cohorts before dependent cohorts  
- Missing scripts are gracefully skipped; deletion of unused templates
  will not break `main.R`  
- Users can delete unused scripts but cannot reorder sources

### Dissemination Script Workflow

**Post-Pipeline Result Processing**
(`sourceDisseminationScripts(projectPath, pipelineVersion, databaseIds, outputPath, verbose, warnMissing)`):

- Auto-discovery and sourcing of post-processing scripts from
  `dissemination/pretty/R/` directory  
- Called automatically after
  [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
  completes in `main.R`  
- Scripts are numbered (01\_, 02\_, etc.) and sourced in alphabetical
  order  
- Each script receives `disseminationEnv` list with metadata:
  - `pipelineVersion` — current pipeline version for reproducibility  
  - `databaseIds` — vector of databases included in the analysis  
  - `outputPath` — root output directory for result export  
  - `resultsPath` — merged results file path for post-processing

**Dissemination Script Creation**
(`makeDisseminationScript(name = "format_results", projectPath, open = TRUE)`):

- Template-based generation of new dissemination scripts  
- Auto-numbering: creates 01_name.R, 02_name.R, etc. based on existing
  files  
- Optional RStudio navigation to newly created file

**Three-Phase Pipeline Integration**:

- Phase 1: Pre-pipeline (builder scripts in `inputs/*/R/`)  
- Phase 2: Main execution
  ([`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md)
  runs analysis tasks)  
- Phase 3: Post-processing with dissemination scripts
  - [`runPostProcessing()`](https://ohdsi.github.io/Picard/reference/runPostProcessing.md)
    aggregates results  
  - [`sourceDisseminationScripts()`](https://ohdsi.github.io/Picard/reference/sourceDisseminationScripts.md)
    runs numbered dissemination scripts for formatting, pivoting,
    exporting

### Sync and Update Method Improvements

**Sync Methods** (`$syncManifest(strict_mode=TRUE)`):

- Both `CohortManifest` and `ConceptSetManifest` now include
  `strict_mode` parameter to control strictness of file/database
  reconciliation  
- Reconciles files on disk (`json/`, `sql/`) against SQLite; flags
  missing files as deleted, detects hash changes, reports unregistered
  files  
- Integrated into
  [`loadCohortManifest()`](https://ohdsi.github.io/Picard/reference/loadCohortManifest.md)
  and
  [`loadConceptSetManifest()`](https://ohdsi.github.io/Picard/reference/loadConceptSetManifest.md)
  via `autoSync` parameter

**Update Methods** (segmented by field):

- `$updateCohortLabel()`, `$updateCohortCategory()`,
  `$updateCohortTags()` for `CohortManifest`  
- `$updateConceptSetLabel()`, `$updateConceptSetCategory()`,
  `$updateConceptSetTags()` for `ConceptSetManifest`  
- Each method updates a single field and syncs changes to both SQLite
  and in-memory manifest object  
- All methods return invisible NULL for consistency with R6 patterns

### Manifest-to-Filesystem 1:1 Correspondence Principle

**Core Architecture**:

Every cohort/concept set in the SQLite manifest database maintains a 1:1
correspondence with exactly one definition file on disk:  
- **Circe/ATLAS cohorts**: stored as `.json` file in `json/` directory  
- **SQL cohorts**: stored as `.sql` file in `sql/` directory  
- **Derived cohorts**: generated `.sql` files in `sql/derived/`
directory with dependency metadata in SQLite

**Data Consistency Guarantees**:

- Each record in the manifest has a `file_path` column pointing to its
  corresponding disk file  
- File hashes are stored in SQLite and compared during `$syncManifest()`
  to detect out-of-sync changes  
- Soft deletes (`status = 'deleted'`) preserve both the database record
  and file for audit trail  
- Hard deletes (if performed) remove both record and file atomically

**Sync Integrity**:

- `$syncManifest(strict_mode=TRUE)` enforces strict reconciliation:
  files on disk must match database records  
- Unregistered files on disk are flagged as orphaned; missing files for
  active records are flagged as missing  
- `autoSync=TRUE` in load functions ensures manifest is synchronized
  with disk on startup  
- This 1:1 principle prevents silent data loss and enables reliable
  recovery workflows

### Two-Phase ATLAS Synchronization Workflow

**Phase 1: Detection** (`$checkAtlasCohorts()` /
`$checkAtlasConceptSets()`):

- Read-only operation: compares local hashes against remote ATLAS
  definitions  
- Returns a tibble showing which cohorts/concept sets have changed
  remotely  
- No modifications to local state; useful for mid-cycle discovery  
- Call parameters: `atlasConnection = NULL` (uses stored connection if
  available)

**Phase 2: Update** (`$updateAtlasCohorts()` /
`$updateAtlasConceptSets()`):

- Downloads definition JSON files from ATLAS for all cohorts/concept
  sets with remote changes  
- Updates JSON files on disk in `json/` directory  
- For `CohortManifest` only: **automatically cascades stale status** to
  all downstream derived cohorts that depend on updated base cohorts  
- Derived cohorts are automatically **re-executed on next
  [`generateCohorts()`](https://ohdsi.github.io/Picard/reference/generateCohorts.md)
  run** without user intervention

**Workflow Automation**:

- No need for separate “rebuild derived cohorts” step after ATLAS
  updates  
- Dependent cohort execution order is automatically resolved via
  topological sort  
- Users can chain checks and updates seamlessly in scripts:
  `manifest$checkAtlasCohorts()` → review results →
  `manifest$updateAtlasCohorts()`

### Bug Fixes & Clarifications

- ConceptManifest Updates
  - bug fix for conceptSetManifest category checkmate (using domain
    requirements)  
  - add function to expandManifestTags to help subsetting  
- Removed non-existent method references (`removeCohort()` for
  CohortManifest; deletion uses soft delete via
  `deleteCohort(id, confirm=FALSE)`)  
- Clarified soft delete behavior for both cohort and concept set
  manifests with audit trail preservation  
- instill parity in the methods across the ConceptSetManifest and
  CohortManifest classes

## picard 0.0.4

- move login credentials to secrets file
- Correct the Dependent Cohort builders
- Add a query tool for category now that it is not a tag
- reorganize cohort generation to make it easier to debug
- Add `stopIfExists` to `$addSqlCohort` method allowing user to
  overwrite a file they worked on
- **API CHANGE**: rename `orchestratePipelineExport` to
  `runPostProcessing`, for test mode it is
  `testOrchestratePipelineExport` to `runTestPostProcessing`.

### New Features

- `$buildCustomDependentCohort(filePath, label, category, cohortIds, tags)`
  — new `CohortManifest` method for registering a user-supplied `.sql`
  file as a derived cohort with explicit dependencies. The SQL is copied
  to `derived/` and the cohort is registered with
  `cohort_type = "custom"` and `depends_on` set. The Phase 1.1
  skip-logic (`length(parent_ids) > 0`) handles dependency-aware hashing
  automatically.
- Move credentials to secrets file using
  [`editSecrets()`](https://ohdsi.github.io/Picard/reference/editSecrets.md)
  and helpers for keyring `setupDbSecretsKeyring` and
  `setupAtlasSecretsKeyring`

### Bug Fixes

- **Custom cohort skip-logic** (`R/cohort_builders.R`):
  `evaluate_cohort_skip_status()` now checks `length(parent_ids) > 0`
  instead of a hardcoded list of cohort types. Custom cohorts with
  `depends_on` set now use dependency-aware hash comparison. (#p2.1)
- **`insert_cohort()` validation** (`R/CohortManifest.R`): Added
  validation enforcing that `circe`/`custom` cohorts cannot have
  dependencies, and derived cohort types must specify `depends_on`.
  (#p2.2)
- **Bare `stop(e)` re-throws** (14 occurrences): Replaced with
  [`cli::cli_abort()`](https://cli.r-lib.org/reference/cli_abort.html)
  across `R/Ulysses.R` (12×), `R/git.R` (1×), and `R/make.R` (1×) to
  preserve error call context. (#p3)
- **SQL injection vectors** (`R/cohort_builders.R`,
  `R/manifest_helpers.R`): Checksum queries now use
  [`SqlRender::render()`](https://ohdsi.github.io/SqlRender/reference/render.html)
  for parameterized SQL on OMOP CDM connections;
  `cascadeStaleDownstream()` uses parameterized `?` placeholders for
  SQLite. (#p4)

## picard 0.0.3.1

- minor bug fixes
- `$addCirceCohort` add a circe cohort from the json folder to the
  manifest

## picard 0.0.3

### CohortManifest Reboot

`CohortManifest` has been fully redesigned as an R6 class backed by
SQLite. All cohort lifecycle management — adding, building, querying,
syncing, deleting, and generating — is now encapsulated as methods on
the class. The previous functional approach (`manifest_cohorts.R`,
`manifest_conceptSets.R`) has been removed.

#### Adding Cohorts

- `$addAtlasCohort(atlasId, label, category, tags, atlasConnection)` —
  fetch a single cohort JSON from ATLAS and register it
- `$addCaprCohort(caprCohort, label, category, tags)` — export a Capr
  `Cohort` object to JSON and register it
- `$addSqlCohort(filePath, label, category, tags)` — register an
  existing `.sql` file; validates portability
- `$importAtlasCohorts(atlasConnection, cohortsLoadPath)` — batch import
  via `cohortsLoad.csv`; extra columns become tags
- `$setAtlasConnection(atlasConnection)` / `$getAtlasConnection()` —
  store a connection on the manifest so it does not need to be passed on
  every call
- [`getAtlasConnection()`](https://ohdsi.github.io/Picard/reference/getAtlasConnection.md)
  is now an exported standalone function (replaces
  `setAtlasConnection()` which is deprecated)

#### Building Dependent Cohorts

All dependent cohort methods are now on the `CohortManifest` class.
Dependency metadata is stored in SQLite (`depends_on`, `dependency_rule`
columns); no sidecar JSON files. When a parent’s SQL file changes, all
downstream derived cohorts are automatically marked `stale`.

- `$buildUnionCohort(label, cohortIds, category, gapDays)` —
  era-collapse union of ≥2 cohorts
- `$buildComplementCohort(label, populationCohortId, excludeCohortIds, category, complementType)`
  — exclude subjects; updated signature; supports `"exclude_any"`
  (default) and `"exclude_all"`
- `$buildCompositeCohort(label, cohortIds, category, minCohorts)` —
  intersection requiring membership in ≥ `minCohorts`
- `$buildSubsetCohortTemporal(label, baseCohortId, filterCohortId, category, startWindow, endWindow, endDateType, subsetLimit)`
  — temporal subset using `SubsetWindowOperator` objects
- `$buildDemographicCohort(label, baseCohortId, category, minAge, maxAge, genderConceptIds, raceConceptIds, ethnicityConceptIds)`
  — **new**: filter a base cohort by person-level demographics
- `$buildStratifiedCohorts(baseCohortId, strata, labelPrefix, category)`
  — **new**: split a cohort into N named strata; automatically appends
  an `Unclassified` stratum covering all non-matching subjects
- Removed: `addDependentCohort()` (replaced entirely by the `build*()`
  methods above)

#### Mid-Cycle Manifest Management

- `$tabulateManifest(filter)` — tabulate manifest to a tibble; filter
  now accepts `"active"` (default), `"deleted"`, `"stale"`, or `"all"`
- `$syncManifest()` — reconcile files on disk (`json/`, `sql/`) against
  SQLite; flags missing files as deleted, detects hash changes, reports
  unregistered files
- `$reviewDependentCohorts()` — **new**: tibble of all derived cohorts
  with parsed parent labels and rule summaries
- `$reviewStaleCohorts()` — **new**: list all cohorts marked `stale`
  (parent SQL changed since last build); these are re-executed
  automatically by `executeCohortGeneration()`
- `$reloadFromDb()` — **new**: refresh the in-memory manifest from
  SQLite (useful after external DB changes or
  [`resetCohortManifest()`](https://ohdsi.github.io/Picard/reference/resetCohortManifest.md))
- `$statusReport()` — tabular status overview of all active cohorts and
  their dependencies
- `$validateManifest()` — check file presence for all active cohort
  records
- `$cleanupMissing(keep_trace)` — soft-delete (`keep_trace = TRUE`) or
  hard-remove (`keep_trace = FALSE`) cohorts whose files are missing

#### Delete API

- `$deleteCohort(id, reason)` — soft delete: marks `status = 'deleted'`,
  preserves the SQLite record and file on disk; recoverable
- `$removeCohort(id, deleteFile, dropFromCohortTable, confirm)` —
  **new**: hard, irreversible removal; deletes the SQLite record;
  optionally deletes the file on disk (`deleteFile = TRUE`) and/or drops
  rows from the DBMS cohort and checksum tables
  (`dropFromCohortTable = TRUE`, requires `executionSettings`); requires
  interactive confirmation or `confirm = TRUE`
- Removed: `permanentlyDeleteCohort()` and `hardDeleteCohort()` — both
  consolidated into `removeCohort()`

#### DBMS Operations

- `$createCohortTables()` — create all cohort-related DBMS tables (main,
  inclusion, stats, checksum); skips tables that already exist
- `$dropCohortTables(tableTypes)` — drop cohort tables; optionally limit
  to specific table types
- `$cleanCohortTable()` — for every `status = 'deleted'` cohort, delete
  its DBMS rows and mark the manifest record `'purged'`
- `$executeCohortGeneration()` — generate cohorts in topological
  dependency order; skips cohorts whose checksum is unchanged; marks
  stale derived cohorts for re-execution

#### Reset

`resetCohortManifest(scope)` now supports three scopes:

- `"derived"` — drop derived cohort rows from SQLite and delete the
  `derived/` SQL files; leaves base cohorts and `json/`/`sql/` intact
- `"manifest"` — delete the entire SQLite database; leaves files on disk
- `"full"` — delete SQLite, delete `derived/`, delete `json/` and `sql/`
  directories, drop DBMS cohort tables

#### Visualization

- `plotCohortGraph(manifest)` — **new export**: renders a Mermaid
  dependency diagram of derived cohorts and their parents
- `visualizeCohortDependencies()` — deprecated; use
  [`plotCohortGraph()`](https://ohdsi.github.io/Picard/reference/plotCohortGraph.md)
  instead

### Pipeline Execution

- `preflightChecklist()` added to
  [`execStudyPipeline()`](https://ohdsi.github.io/Picard/reference/execStudyPipeline.md);
  validates all prerequisites before a production run
- `postProcess` step now supports test mode (`testMode = TRUE`) to write
  outputs to a separate test directory
- Cohort tables are distinguished by test mode to prevent test runs from
  overwriting production cohort data
- Bug fixes in task caching and execution result recording

### Internal

- `R/manifest_cohorts.R` and `R/manifest_conceptSets.R` removed; logic
  consolidated into `R/manifest_helpers.R`
- `R/buildDependentCohorts.R` refactored; standalone build functions
  removed in favour of `CohortManifest` methods
- Stale cascade detection:
  [`cascade_stale_downstream()`](https://ohdsi.github.io/Picard/reference/cascade_stale_downstream.md)
  marks all transitive dependents stale when a parent SQL file hash
  changes

## picard 0.0.2

- Split production and test mode for pipeline runs
- Add better vignettes for using picard
- bug fixes
- add agent mode to picard
- add keyring compatability to setAtlasConnection

## picard 0.0.1

### New Features

#### Core Study Management

- **UlyssesStudy**: R6 class for comprehensive study repository
  configuration and initialization
- **StudyMeta**: Metadata container for study information including
  title, therapeutic area, type, contributors, tags, and links
- **ExecutionSettings**: Configuration class for managing execution
  environment and database connections
- **ExecOptions**: Settings and database connection block management

#### Study Repository Initialization

- Automatic R project creation and configuration
- Git repository initialization with remote support
- Standard directory structure creation for study artifacts
- README, NEWS, and configuration file templating
- Quarto documentation setup integration
- Agent skills configuration for repository automation

#### Cohort Management

- **CohortDef**: R6 class for defining cohorts with ATLAS specifications
- **CohortManifest**: Management system for cohort collection with
  validation
- Cohort JSON and SQL file organization
- ATLAS cohort import and integration

#### Concept Set Management

- **ConceptSetDef**: R6 class for defining concept sets
- **ConceptSetManifest**: Management system for concept set collections
- Concept set JSON file organization
- ATLAS concept set import and integration

#### Study Execution

- Study pipeline orchestration and execution
- Task-based execution framework with status tracking
- Pipeline export functionality
- Result validation and cohort comparison tools

#### Data Processing

- Cohort building with temporal and demographic subsetting
- Union and complement cohort operations
- Dissemination data preparation
- Standard data type handling and formatting
- Column name standardization

#### Configuration & Integration

- **DbConfigBlock**: Database connection configuration for multiple
  databases
- DBMS-specific settings (CDM schema, working schema, temp schema)
- Configuration file generation and management
- ATLAS connection setup
- Contributor and team management

#### Utilities

- Repository validation framework
- Task history and execution tracking
- Environment hash detection for dependency tracking
- File and directory management utilities
- Archive and export functionality
