# Testing: path helper creates expected temp directory structure for test manifests.
testthat::test_that("cm_test_make_manifest_paths creates required directories", {
  paths <- cm_test_make_manifest_paths("lifecycle-paths")

  testthat::expect_true(fs::dir_exists(paths$root))
  testthat::expect_true(fs::dir_exists(paths$inputs_dir))
  testthat::expect_true(fs::dir_exists(paths$cohorts_dir))
  testthat::expect_true(fs::dir_exists(paths$sql_dir))
  testthat::expect_true(fs::dir_exists(paths$json_dir))
})

# Testing: constructor helper returns CohortManifest with valid db path.
testthat::test_that("cm_test_new_manifest returns manifest and path bundle", {
  setup <- cm_test_new_manifest("lifecycle-new")

  testthat::expect_s3_class(setup$manifest, "CohortManifest")
  testthat::expect_equal(setup$manifest$getDbPath(), setup$paths$db_path)
})

# Testing: tableExists returns TRUE when its query succeeds.
testthat::test_that("tableExists recognizes an existing table", {
  testthat::local_mocked_bindings(
    existsTable = function(connection, databaseSchema, tableName) TRUE,
    .package = "DatabaseConnector"
  )

  testthat::expect_true(tableExists(NULL, "work", "cohort", "postgresql"))
})

# Testing: tableExists returns FALSE for a database-confirmed missing table.
testthat::test_that("tableExists recognizes a missing table", {
  testthat::local_mocked_bindings(
    existsTable = function(connection, databaseSchema, tableName) FALSE,
    .package = "DatabaseConnector"
  )

  testthat::expect_false(tableExists(NULL, "work", "cohort", "postgresql"))
})

# Testing: operational query errors retain their database context.
testthat::test_that("tableExists reports non-missing query failures", {
  testthat::local_mocked_bindings(
    existsTable = function(connection, databaseSchema, tableName) {
      stop("Insufficient privileges to operate on warehouse")
    },
    .package = "DatabaseConnector"
  )

  error <- tryCatch(
    tableExists(NULL, "work", "cohort", "snowflake", databaseName = "study_db"),
    error = function(e) e
  )

  testthat::expect_s3_class(error, "error")
  error_message <- conditionMessage(error)
  testthat::expect_match(error_message, "study_db")
  testthat::expect_match(error_message, "work.cohort")
  testthat::expect_match(error_message, "Insufficient privileges.*warehouse")
  testthat::expect_match(error_message, "checking cohort table existence")
})

# Testing: createCohortTable propagates DDL errors with table context.
testthat::test_that("createCohortTable reports database creation failures", {
  setup <- cm_test_new_manifest("lifecycle-create-table-error")
  manifest <- setup$manifest
  mock_connection <- new.env(parent = emptyenv())
  manifest$setExecutionSettings(list(
    getConnection = function() mock_connection,
    workDatabaseSchema = "work",
    cohortTable = "cohort",
    tempEmulationSchema = NULL,
    databaseName = "study_db",
    getDbms = function() "postgresql"
  ))

  testthat::local_mocked_bindings(
    tableExists = function(...) FALSE,
    .package = "picard"
  )
  testthat::local_mocked_bindings(
    executeSql = function(...) {
      stop("permission denied creating table")
    },
    .package = "DatabaseConnector"
  )

  error <- tryCatch(
    manifest$createCohortTable(type = "main"),
    error = function(e) e
  )

  testthat::expect_s3_class(error, "error")
  error_message <- conditionMessage(error)
  testthat::expect_match(error_message, "study_db")
  testthat::expect_match(error_message, "work.cohort")
  testthat::expect_match(error_message, "permission denied creating table")
})

# Testing: getManifest returns in-memory CohortDef list aligned with nCohorts.
testthat::test_that("getManifest returns list matching nCohorts", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-getmanifest")
  manifest <- setup$manifest

  items <- manifest$getManifest()

  testthat::expect_type(items, "list")
  testthat::expect_equal(length(items), manifest$nCohorts())
})

# Testing: reloadFromDb refreshes memory and returns self invisibly.
testthat::test_that("reloadFromDb returns self", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-reload")
  manifest <- setup$manifest

  out <- manifest$reloadFromDb()

  testthat::expect_identical(out, manifest)
})

# Testing: set/get execution settings stores and retrieves arbitrary settings object.
testthat::test_that("setExecutionSettings and getExecutionSettings round-trip", {
  setup <- cm_test_new_manifest("lifecycle-exec-settings")
  manifest <- setup$manifest

  settings_obj <- list(db = "mock", schema = "work")
  manifest$setExecutionSettings(settings_obj)

  testthat::expect_identical(manifest$getExecutionSettings(), settings_obj)
})

# Testing: set/get atlas connection stores and retrieves atlas connection object.
testthat::test_that("setAtlasConnection and getAtlasConnection round-trip", {
  setup <- cm_test_new_manifest("lifecycle-atlas-settings")
  manifest <- setup$manifest

  atlas_obj <- list(baseUrl = "https://atlas.example.org")
  out <- manifest$setAtlasConnection(atlas_obj)

  testthat::expect_identical(out, manifest)
  testthat::expect_identical(manifest$getAtlasConnection(), atlas_obj)
})

# Testing: active-label uniqueness is enforced for cohort registration.
testthat::test_that("duplicate active labels are rejected", {
  setup <- cm_test_new_manifest("lifecycle-label-unique")
  manifest <- setup$manifest
  paths <- setup$paths

  cm_test_add_sql_cohort(manifest, paths, label = "Duplicate Label", category = "Test")

  testthat::expect_error(
    cm_test_add_circe_cohort(manifest, paths, label = "Duplicate Label", category = "Test", fixture_name = "ckd.json")
  )
})

# Testing: one source file registered under two labels yields two independent
# staged copies, one per row, so the 1-row-to-1-file invariant still holds. This
# replaces an earlier expectation that the second registration was *rejected* -
# true only while the caller's own path was registered directly, before
# addSqlCohort() staged its own copy (#158).
testthat::test_that("the same source file registered twice gives each label its own file", {
  setup <- cm_test_new_manifest("lifecycle-filepath-unique")
  manifest <- setup$manifest
  paths <- setup$paths

  for (label in c("SQL Cohort One", "SQL Cohort Two")) {
    cm_test_add_sql_cohort(
      manifest = manifest,
      paths = paths,
      label = label,
      category = "Test",
      fixture_name = "my_custom_cohort.sql"
    )
  }

  one <- cm_test_registered_path(manifest, "SQL Cohort One")
  two <- cm_test_registered_path(manifest, "SQL Cohort Two")

  testthat::expect_false(identical(as.character(one), as.character(two)))
  testthat::expect_true(fs::file_exists(one))
  testthat::expect_true(fs::file_exists(two))
  testthat::expect_identical(fs::path_file(one), "sql_cohort_one.sql")
  testthat::expect_identical(fs::path_file(two), "sql_cohort_two.sql")

  # Both staged copies live inside the repo, which is the point of staging.
  for (f in c(one, two)) {
    testthat::expect_false(
      startsWith(as.character(fs::path_rel(f, start = setup$paths$root)), "..")
    )
  }
})

# ── Path portability ──────────────────────────────────────────────────────────

# Testing: the isolated test harness produces a manifest whose project root is
# discovered structurally (step 1).
testthat::test_that("manifest resolves its project root from the isolated harness", {
  setup <- cm_test_new_manifest("lifecycle-projroot")

  testthat::expect_equal(
    fs::path_norm(setup$manifest$getProjectRoot()),
    fs::path_norm(setup$paths$root)
  )
})

# Testing: new registrations store a repo-root-relative path regardless of the
# working directory the caller registered from (step 4).
testthat::test_that("registration stores a repo-root-relative path from any working directory", {
  setup <- cm_test_new_manifest("lifecycle-register-cwd")
  paths <- setup$paths
  fixture <- testthat::test_path("test_files", "ckd.json")
  testthat::skip_if_not(fs::file_exists(fixture))
  fs::file_copy(fixture, fs::path(paths$json_dir, "ckd.json"))

  nested <- fs::path(paths$root, "analysis", "deep", "here")
  fs::dir_create(nested)

  withr::with_dir(nested, {
    setup$manifest$addCirceCohort(
      filePath = fs::path(paths$json_dir, "ckd.json"),
      label = "CKD", category = "Target"
    )
  })

  row <- cm_test_get_manifest_row(setup$manifest, "CKD")
  testthat::expect_equal(row$file_path[[1]], "inputs/cohorts/json/ckd.json")
})

# Testing: a manifest loads and its cohorts resolve when opened from a working
# directory unrelated to the study repo (step 3).
testthat::test_that("manifest loads from an unrelated working directory", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-load-unrelated")
  db_path <- setup$manifest$getDbPath()
  n_expected <- setup$manifest$nCohorts()

  withr::with_dir(withr::local_tempdir(), {
    reopened <- CohortManifest$new(dbPath = db_path)
    testthat::expect_equal(length(reopened$getManifest()), n_expected)
    testthat::expect_true(
      all(vapply(reopened$getManifest(), function(cd) fs::file_exists(cd$getFilePath()), logical(1)))
    )
  })
})

# Testing: an absolute stored path still resolves (#159). Absolute is not a
# legacy tier -- the derived-cohort upsert compares a freshly computed
# destination against a registered one, and both go through the resolver.
testthat::test_that("an absolute stored path resolves on load", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-absolute-path")
  manifest <- setup$manifest
  root <- manifest$getProjectRoot()

  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]
  cm_test_set_stored_path(
    manifest, circe_id,
    fs::path(root, rows$file_path[rows$id == circe_id])
  )

  reopened <- CohortManifest$new(dbPath = manifest$getDbPath())
  testthat::expect_equal(length(reopened$getManifest()), nrow(rows))
})

# Testing: the tolerance #159 deliberately removed. A manifest-folder-relative
# path (`json/ckd.json`) used to resolve because the resolver probed the disk
# and let whichever candidate existed win. A manifest already at schema v1 has
# had its paths normalized once, so such a value can only have been written by
# something outside picard -- and it is now a broken row rather than a second
# supported convention. Pinned because it is a deliberate behaviour change, not
# an oversight: a stored path means exactly one thing.
testthat::test_that("a manifest-folder-relative path in a v1 manifest does not resolve", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-no-legacy-fallback")
  manifest <- setup$manifest

  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]
  cm_test_set_stored_path(
    manifest, circe_id,
    sub("^inputs/cohorts/", "", rows$file_path[rows$id == circe_id])
  )

  reopened <- suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))

  # The row is skipped rather than silently resolved elsewhere.
  testthat::expect_equal(length(reopened$getManifest()), nrow(rows) - 1L)
  loaded_ids <- vapply(reopened$getManifest(), function(cd) cd$getId(), integer(1))
  testthat::expect_false(circe_id %in% loaded_ids)
})

# Testing: a stored path pointing at a missing file is reported, never silently
# hashed to a sentinel (step 3/7).
testthat::test_that("missing cohort file is reported on load, not silently hashed", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-missing-file")
  manifest <- setup$manifest
  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]
  original_hash <- rows$hash[rows$id == circe_id]

  cm_test_set_stored_path(manifest, circe_id, "inputs/cohorts/json/does_not_exist.json")

  testthat::expect_message(
    reopened <- CohortManifest$new(dbPath = manifest$getDbPath()),
    "file missing"
  )
  testthat::expect_equal(length(reopened$getManifest()), nrow(rows) - 1L)

  # the stored hash is untouched — nothing recomputed against a missing file
  after <- cm_test_all_rows(manifest)
  testthat::expect_equal(after$hash[after$id == circe_id], original_hash)
})

# Testing: invalid query argument types raise assertion errors.
testthat::test_that("queryCohortsByIds validates input type", {
  setup <- cm_test_seed_manifest_for_queries("lifecycle-query-validation")
  manifest <- setup$manifest

  testthat::expect_error(manifest$queryCohortsByIds("not-an-id"))
})

# Testing: Atlas methods are deferred for this test wave and intentionally skipped.
testthat::test_that("Atlas methods deferred", {
  testthat::skip("Deferred: Atlas API methods are out of scope for this wave (step 9).")
  testthat::expect_true(TRUE)
})

# Testing: executionSettings DBMS methods are out-of-scope and intentionally skipped.
testthat::test_that("executionSettings-dependent methods skipped", {
  testthat::skip("Out-of-scope: DBMS executionSettings methods are intentionally skipped in this wave (step 9).")
  testthat::expect_true(TRUE)
})

# ── File staging (#158) ───────────────────────────────────────────────────────

# Testing: a definition file registered from outside the study repo is copied
# into inputs/ and the row stores the repo-relative path of the copy. Before
# #158 the row stored a "../" escape, which syncManifest() on another machine
# resolved to nothing - soft-deleting the row and cascading to its dependents.
testthat::test_that("a file registered from outside the repo is staged into inputs/", {
  setup <- cm_test_new_manifest("lifecycle-stage-outside")
  manifest <- setup$manifest

  outside_dir <- fs::dir_create(fs::file_temp(pattern = "picard-outside-"))
  outside_sql <- fs::path(outside_dir, "scratch_definition.sql")
  fs::file_copy(cm_test_sql_fixture_path(), outside_sql)

  suppressMessages(manifest$addSqlCohort(
    filePath = outside_sql, label = "Outside Cohort", category = "Target"
  ))

  row <- cm_test_get_manifest_row(manifest, "Outside Cohort")
  stored <- row$file_path[[1]]

  testthat::expect_false(startsWith(stored, ".."))
  testthat::expect_false(fs::is_absolute_path(stored))
  testthat::expect_equal(stored, "inputs/cohorts/sql/outside_cohort.sql")
  testthat::expect_true(fs::file_exists(cm_test_resolve_path(manifest, stored)))

  # The analyst's original is left alone - picard owns only its copy.
  testthat::expect_true(fs::file_exists(outside_sql))
})

# Testing: the staged row survives a reload once the source directory is gone,
# which is the actual cross-machine regression #158 describes.
testthat::test_that("a staged row survives a reload after its source disappears", {
  setup <- cm_test_new_manifest("lifecycle-stage-portable")
  manifest <- setup$manifest

  outside_dir <- fs::dir_create(fs::file_temp(pattern = "picard-outside-"))
  outside_sql <- fs::path(outside_dir, "scratch_definition.sql")
  fs::file_copy(cm_test_sql_fixture_path(), outside_sql)

  suppressMessages(manifest$addSqlCohort(
    filePath = outside_sql, label = "Portable Cohort", category = "Target"
  ))

  # Simulate a collaborator: the source directory never existed for them.
  fs::dir_delete(outside_dir)

  reloaded <- suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))
  suppressMessages(reloaded$syncManifest(orphanAction = "warn"))

  row <- cm_test_get_manifest_row(reloaded, "Portable Cohort")
  testthat::expect_equal(nrow(row), 1)
  testthat::expect_equal(row$status[[1]], "active")
})

# Testing: a source that already sits at the destination is registered without
# a redundant copy. This is the dominant case - the builder templates and the
# test helpers both hand over in-repo paths.
testthat::test_that("staging a file already at its destination is a no-op", {
  setup <- cm_test_new_manifest("lifecycle-stage-noop")
  manifest <- setup$manifest

  in_place <- fs::path(setup$paths$sql_dir, "already_there.sql")
  fs::file_copy(cm_test_sql_fixture_path(), in_place)

  suppressMessages(manifest$addSqlCohort(
    filePath = in_place, label = "Already There", category = "Target"
  ))

  row <- cm_test_get_manifest_row(manifest, "Already There")
  testthat::expect_equal(row$file_path[[1]], "inputs/cohorts/sql/already_there.sql")
  testthat::expect_true(fs::file_exists(in_place))
})

# Testing: two labels that reduce to the same filename are rejected, and the
# first cohort's definition survives. Before #158 the second registration
# overwrote the first file and only then failed on the unique index, destroying
# a definition with no actionable error.
testthat::test_that("labels colliding on a filename are rejected without touching the first file", {
  setup <- cm_test_new_manifest("lifecycle-stage-collision")
  manifest <- setup$manifest

  suppressMessages(manifest$addSqlCohort(
    filePath = cm_test_sql_fixture_path(), label = "T2D broad", category = "Target"
  ))
  registered <- cm_test_registered_path(manifest, "T2D broad")
  before <- readr::read_file(registered)

  testthat::expect_error(
    suppressMessages(manifest$addSqlCohort(
      filePath = cm_test_sql_fixture_path(), label = "T2D (broad)", category = "Target"
    )),
    regexp = "would\\s+overwrite"
  )

  testthat::expect_identical(readr::read_file(registered), before)
  testthat::expect_equal(nrow(cm_test_get_manifest_row(manifest, "T2D (broad)")), 0L)
})

# Testing: an unregistered file sitting at the destination is reported rather
# than silently overwritten. More likely once #166 stops auto-removing orphans.
testthat::test_that("an unregistered file at the destination is not overwritten", {
  setup <- cm_test_new_manifest("lifecycle-stage-orphan")
  manifest <- setup$manifest

  orphan <- fs::path(setup$paths$sql_dir, "orphan_cohort.sql")
  readr::write_lines("-- an orphan, not in the manifest", orphan)

  testthat::expect_error(
    suppressMessages(manifest$addSqlCohort(
      filePath = cm_test_sql_fixture_path(), label = "Orphan Cohort", category = "Target"
    )),
    regexp = "not\\s+in\\s+the\\s+manifest"
  )

  testthat::expect_identical(
    readr::read_file(orphan), "-- an orphan, not in the manifest\n"
  )
})

# Testing: the rollback that removes a staged copy when registration fails.
# Every add*() route validates before it stages, so this guard is defensive -
# there is no reachable post-staging failure to drive it through the public API.
# It is unit-tested directly rather than through a contrived one.
testthat::test_that("manifest_unstage_file removes a staged copy but never a no-op one", {
  dir <- fs::dir_create(fs::file_temp(pattern = "picard-unstage-"))
  staged <- fs::path(dir, "staged.sql")
  readr::write_lines("-- staged by this call", staged)

  removed <- manifest_unstage_file(list(path = as.character(staged), action = "write"))
  testthat::expect_true(removed)
  testthat::expect_false(fs::file_exists(staged))

  # A "noop" destination was already in place and belongs to the analyst.
  kept <- fs::path(dir, "pre_existing.sql")
  readr::write_lines("-- the analyst put this here", kept)

  removed <- manifest_unstage_file(list(path = as.character(kept), action = "noop"))
  testthat::expect_false(removed)
  testthat::expect_true(fs::file_exists(kept))

  # Nothing to undo is not an error.
  testthat::expect_false(
    manifest_unstage_file(list(path = fs::path(dir, "absent.sql"), action = "write"))
  )
})

# Testing: a label with nothing usable in a filename is refused up front rather
# than producing a file called ".sql".
testthat::test_that("a label with no filename-usable characters is rejected", {
  setup <- cm_test_new_manifest("lifecycle-stage-bad-label")
  manifest <- setup$manifest

  testthat::expect_error(
    suppressMessages(manifest$addSqlCohort(
      filePath = cm_test_sql_fixture_path(), label = "---", category = "Target"
    )),
    regexp = "no\\s+characters\\s+usable\\s+in\\s+a\\s+filename"
  )
})

# Testing: load files carrying the retired file_name column are rejected, not
# silently turned into a tag (which would also enter getManifestHash()).
testthat::test_that("a load file with the retired file_name column is rejected", {
  setup <- cm_test_new_manifest("lifecycle-retired-column")
  manifest <- setup$manifest

  cohortsLoad <- data.frame(
    atlasId = 1L, label = "Some Cohort", category = "Target",
    file_name = "some_cohort.json", stringsAsFactors = FALSE
  )

  testthat::expect_error(
    suppressMessages(manifest$importAtlasCohorts(cohortsLoad = cohortsLoad)),
    regexp = "no\\s+longer\\s+uses"
  )
})

# ── Unguarded dbPath (#69) ────────────────────────────────────────────────────

# Testing: connecting to a manifest path is guarded, because
# DBI::dbConnect(RSQLite::SQLite(), path) *creates* a zero-byte file at a
# nonexistent path. Unguarded, that manufactured a table-less database and every
# later query failed with an opaque "no such table" — and left the bogus file
# behind, so the next run looked corrupt rather than missing.
testthat::test_that("a manifest helper given a nonexistent dbPath aborts without creating a file", {
  dir <- fs::dir_create(fs::file_temp(pattern = "picard-no-manifest-"))
  missing <- fs::path(dir, "cohortManifest.sqlite")

  testthat::expect_error(
    find_transitive_dependents(as.character(missing), 1L),
    regexp = "No\\s+manifest\\s+database"
  )

  testthat::expect_false(fs::file_exists(missing))
})

# Testing: a repo already left in the broken state gets an actionable message
# naming the missing table, not a raw SQLite error.
testthat::test_that("a table-less sqlite is reported as not a picard manifest", {
  dir <- fs::dir_create(fs::file_temp(pattern = "picard-empty-manifest-"))
  bogus <- fs::path(dir, "cohortManifest.sqlite")

  conn <- DBI::dbConnect(RSQLite::SQLite(), bogus)
  DBI::dbDisconnect(conn)
  testthat::expect_true(fs::file_exists(bogus))

  testthat::expect_error(
    find_transitive_dependents(as.character(bogus), 1L),
    regexp = "no\\s+cohort_manifest\\s+table"
  )
})

# Testing: every manifest helper that opens its own connection is guarded, not
# just the one above.
testthat::test_that("all dbPath-taking manifest helpers are guarded", {
  dir <- fs::dir_create(fs::file_temp(pattern = "picard-guard-all-"))
  missing <- as.character(fs::path(dir, "cohortManifest.sqlite"))

  testthat::expect_error(find_transitive_dependents(missing, 1L), regexp = "No\\s+manifest\\s+database")
  testthat::expect_error(cascade_stale_downstream(missing, 1L), regexp = "No\\s+manifest\\s+database")
  testthat::expect_error(build_dependency_graph(missing), regexp = "No\\s+manifest\\s+database")

  testthat::expect_false(fs::file_exists(missing))
})

# Testing: the real #69 reproduction. A manifest object holds a *path*, not a
# handle, so the file can disappear beneath it mid-session — resetCohortManifest()
# at "manifest" or "full" scope deletes it, and so does a git checkout. Before
# private$safe_connect(), the next method call recreated the file as a table-less
# database and failed with "no such table: cohort_manifest", after which the
# bogus file passed loadCohortManifest()'s own existence check.
testthat::test_that("a method on a manifest whose file was deleted aborts without recreating it", {
  setup <- cm_test_new_manifest("lifecycle-deleted-underneath")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "A Cohort")

  dbPath <- fs::path(manifest$getDbPath())
  fs::file_delete(dbPath)

  testthat::expect_error(
    manifest$tabulateManifest(),
    regexp = "No\\s+manifest\\s+database"
  )

  testthat::expect_false(fs::file_exists(dbPath))

  # Every route that opens its own connection is covered, not just the first one.
  testthat::expect_error(manifest$getManifestHash(), regexp = "No\\s+manifest\\s+database")
  testthat::expect_error(manifest$syncManifest(orphanAction = "warn"), regexp = "No\\s+manifest\\s+database")
  testthat::expect_error(manifest$validateManifest(), regexp = "No\\s+manifest\\s+database")

  testthat::expect_false(fs::file_exists(dbPath))
})

# Testing: the concept-set side behaves the same way (lockstep).
testthat::test_that("a concept set manifest whose file was deleted aborts without recreating it", {
  root <- fs::file_temp(pattern = "picard-cs-deleted-")
  cm_test_write_project_markers(root)
  csDir <- fs::path(root, "inputs", "conceptSets")
  fs::dir_create(fs::path(csDir, "json"))

  manifest <- suppressMessages(
    ConceptSetManifest$new(dbPath = fs::path(csDir, "conceptSetManifest.sqlite"))
  )
  dbPath <- fs::path(manifest$getDbPath())
  testthat::expect_true(fs::file_exists(dbPath))

  fs::file_delete(dbPath)

  testthat::expect_error(manifest$tabulateManifest(), regexp = "No\\s+manifest\\s+database")
  testthat::expect_false(fs::file_exists(dbPath))
})

# ── resetCohortManifest archive default (#173 Part 1) ─────────────────────────

# Testing: the default is deliberately destructive. `archive` defaults to FALSE,
# so a "manifest" reset deletes json/, sql/ and derived/ outright. The roxygen
# used to claim the opposite ("if TRUE (default) ... can be restored"), which
# mattered most for a scripted caller passing confirm = FALSE, since no prompt
# is shown there. The documentation was corrected to match the behaviour.
testthat::test_that("resetCohortManifest deletes definition files by default", {
  setup <- cm_test_new_manifest("lifecycle-reset-default")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Doomed Cohort")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Doomed Circe", fixture_name = "ckd.json")

  testthat::expect_gt(length(fs::dir_ls(setup$paths$sql_dir, glob = "*.sql")), 0)
  testthat::expect_gt(length(fs::dir_ls(setup$paths$json_dir, glob = "*.json")), 0)

  suppressMessages(resetCohortManifest(
    cohortsFolderPath = setup$paths$cohorts_dir,
    scope = "manifest",
    confirm = FALSE
  ))

  testthat::expect_length(fs::dir_ls(setup$paths$sql_dir, glob = "*.sql"), 0)
  testthat::expect_length(fs::dir_ls(setup$paths$json_dir, glob = "*.json"), 0)
  testthat::expect_false(fs::dir_exists(fs::path(setup$paths$cohorts_dir, "_archive")))
})

# Testing: archive = TRUE is the opt-in that preserves them, so the flag still
# means what the documentation now says it means.
testthat::test_that("resetCohortManifest archive = TRUE preserves definition files", {
  setup <- cm_test_new_manifest("lifecycle-reset-archive")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Archived Cohort")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Archived Circe", fixture_name = "ckd.json")

  suppressMessages(resetCohortManifest(
    cohortsFolderPath = setup$paths$cohorts_dir,
    scope = "manifest",
    archive = TRUE,
    confirm = FALSE
  ))

  archiveRoot <- fs::path(setup$paths$cohorts_dir, "_archive")
  testthat::expect_true(fs::dir_exists(archiveRoot))
  testthat::expect_gt(length(fs::dir_ls(archiveRoot, recurse = TRUE, glob = "*.sql")), 0)
  testthat::expect_gt(length(fs::dir_ls(archiveRoot, recurse = TRUE, glob = "*.json")), 0)
})

# ── clearDerivedCohorts (#173) ────────────────────────────────────────────────

# Testing: the derived tier is dropped while the manifest and its base cohorts
# survive. This was resetCohortManifest(scope = "derived"), which put a routine
# authoring action one string literal away from scope = "full".
testthat::test_that("clearDerivedCohorts drops derived cohorts and keeps base cohorts", {
  setup <- cm_test_seed_manifest_for_builders("lifecycle-clear-derived")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union To Clear", category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      labels = c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  before <- manifest$tabulateManifest(filter = "active")
  nDerivedBefore <- sum(!before$cohort_type %in% c("circe", "custom"))
  nBaseBefore <- sum(before$cohort_type %in% c("circe", "custom"))

  # the fixture seeds a custom_derived cohort of its own, so there is more than
  # just the union to clear
  testthat::expect_gt(nDerivedBefore, 1L)

  derivedFile <- cm_test_registered_path(manifest, "Union To Clear")
  testthat::expect_true(fs::file_exists(derivedFile))

  nCleared <- suppressMessages(manifest$clearDerivedCohorts(confirm = FALSE))

  testthat::expect_equal(as.integer(nCleared), as.integer(nDerivedBefore))

  # the derived rows and their generated SQL are gone...
  # queryCohortsByLabel() returns NULL rather than a zero-row tibble on no
  # match, so NROW() is the safe count here
  testthat::expect_equal(
    NROW(manifest$queryCohortsByLabel(labels = "Union To Clear", matchType = "exact")), 0L
  )
  testthat::expect_false(fs::file_exists(derivedFile))

  # ...the manifest database and every base cohort are not
  testthat::expect_true(fs::file_exists(fs::path(manifest$getDbPath())))
  after <- manifest$tabulateManifest(filter = "active")
  testthat::expect_equal(nrow(after), as.integer(nBaseBefore))
  testthat::expect_true(all(after$cohort_type %in% c("circe", "custom")))
  testthat::expect_equal(
    NROW(manifest$queryCohortsByLabel(labels = "Chronic Kidney Disease", matchType = "exact")), 1L
  )

  # the in-memory object is refreshed, not left holding the dropped rows
  labels <- vapply(manifest$getManifest(), function(cd) cd$label, character(1))
  testthat::expect_false("Union To Clear" %in% labels)
})

# Testing: nothing to do is reported, not treated as an error.
testthat::test_that("clearDerivedCohorts is a no-op when there are no derived cohorts", {
  setup <- cm_test_new_manifest("lifecycle-clear-derived-empty")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Base Only")

  nCleared <- suppressMessages(manifest$clearDerivedCohorts(confirm = FALSE))

  testthat::expect_equal(as.integer(nCleared), 0L)
  testthat::expect_equal(
    NROW(manifest$queryCohortsByLabel(labels = "Base Only", matchType = "exact")), 1L
  )
})

# Testing: scope = "derived" is gone, not deprecated — callers are pushed to the
# method rather than quietly forwarded. Note the default scope is now "manifest",
# so a bare resetCohortManifest(manifest) is a teardown; the confirmation prompt
# is what stands between a mistyped call and a deleted manifest.
testthat::test_that("resetCohortManifest no longer accepts scope = 'derived'", {
  setup <- cm_test_new_manifest("lifecycle-derived-removed")
  manifest <- setup$manifest

  testthat::expect_error(
    suppressMessages(resetCohortManifest(
      cohortsFolderPath = setup$paths$cohorts_dir, scope = "derived", confirm = FALSE
    ))
  )

  # the manifest is untouched by the rejected call
  testthat::expect_true(fs::file_exists(fs::path(manifest$getDbPath())))
})

# --- #166 step 2: both sides of syncManifest() come from one declaration -----

# Testing: the layout table is the single source for the folders listed on disk
# and the cohort_type rows they are compared against. Before this they were two
# hardcoded lists covering 3 of 10 types, so the seven builder-generated types
# and all of derived/ were unreconciled in both directions.
testthat::test_that("the cohort layout declares every registerable cohort type", {
  layout <- manifest_cohort_layout()

  expected <- c(
    "circe", "custom", "custom_derived", "subset", "union",
    "complement", "composite", "oprior", "tprior", "censor"
  )
  testthat::expect_setequal(layout$cohort_type, expected)

  # the folders are exactly destination_for()'s three kinds
  testthat::expect_setequal(unique(layout$dir), c("json", "sql", "derived"))
  testthat::expect_equal(layout$ext[layout$cohort_type == "circe"], "json")
  testthat::expect_true(all(layout$ext[layout$dir == "derived"] == "sql"))
})

# Testing: a generated derived file that goes missing is now flagged. Previously
# the row stayed 'active' and did not appear in the results at all.
testthat::test_that("syncManifest flags a derived cohort whose generated file is gone", {
  setup <- cm_test_seed_manifest_for_builders("step2-derived-missing")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union To Lose",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  rows <- manifest$tabulateManifest(filter = "active")
  derivedRow <- rows[rows$label == "Union To Lose", ]
  testthat::expect_equal(derivedRow$cohort_type[1], "union")

  derivedFile <- fs::path(manifest$getProjectRoot(), derivedRow$file_path[1])
  testthat::expect_true(fs::file_exists(derivedFile))
  fs::file_delete(derivedFile)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_true("Union To Lose" %in% results$label)
  testthat::expect_equal(
    results$action[results$label == "Union To Lose"],
    "missing_flagged"
  )

  after <- manifest$tabulateManifest(filter = "all")
  testthat::expect_equal(after$status[after$label == "Union To Lose"], "deleted")
})

# Testing: a registered derived file is never an orphan now that derived/ is
# globbed — the cohort_type filter widened in the same change, so every
# generated file still has a row. Widening only the glob would have made these
# orphan candidates and deleted them under orphanAction = "remove".
testthat::test_that("registered derived files survive a strict sync", {
  setup <- cm_test_seed_manifest_for_builders("step2-derived-kept")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union To Keep",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  rows <- manifest$tabulateManifest(filter = "active")
  derivedFiles <- fs::path(
    manifest$getProjectRoot(),
    rows$file_path[rows$cohort_type %in% c("union", "subset", "custom_derived")]
  )
  testthat::expect_true(length(derivedFiles) > 0)
  testthat::expect_true(all(fs::file_exists(derivedFiles)))

  results <- suppressMessages(manifest$syncManifest(orphanAction = "remove"))

  testthat::expect_true(all(fs::file_exists(derivedFiles)))
  testthat::expect_false("Union To Keep" %in% results$label[results$action == "auto_removed_orphan"])
})

# Testing: an unregistered file in derived/ is a stale generated artifact and is
# now reported. It was previously invisible, since derived/ was not globbed.
testthat::test_that("an unregistered file in derived/ is reported as an orphan", {
  setup <- cm_test_seed_manifest_for_builders("step2-derived-orphan")
  manifest <- setup$manifest

  stale <- fs::path(setup$paths$cohorts_dir, "derived", "leftover.sql")
  fs::dir_create(fs::path(setup$paths$cohorts_dir, "derived"))
  readr::write_lines("-- stale generated artifact", stale)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "remove"))

  testthat::expect_true("leftover" %in% results$label)
  testthat::expect_equal(
    results$action[results$label == "leftover"],
    "auto_removed_orphan"
  )
  testthat::expect_false(fs::file_exists(stale))
})

# --- #166 step 3: warn by default, deletion is a named verb ------------------

# Testing: the headline fix. loadCohortManifest() with all defaults used to
# unlink() every unregistered definition file; it now reports and leaves them.
testthat::test_that("loadCohortManifest leaves unregistered files on disk by default", {
  setup <- cm_test_new_manifest("step3-load-keeps")
  manifest <- setup$manifest
  paths <- setup$paths

  cm_test_add_sql_cohort(manifest, paths, label = "Registered One")

  orphan <- fs::path(paths$sql_dir, "unregistered.sql")
  readr::write_lines("-- not registered", orphan)

  suppressMessages(loadCohortManifest(cohortsFolderPath = paths$cohorts_dir, verbose = FALSE))

  testthat::expect_true(fs::file_exists(orphan))
})

# Testing: the glob is top level only. Registered definitions are always written
# flat, so a subfolder holds builder support material — neither reported nor
# touched. This is what used to destroy inputs/cohorts/sql/src/helpers.sql.
testthat::test_that("files in a subfolder are neither reported nor removed", {
  setup <- cm_test_new_manifest("step3-subfolder")
  manifest <- setup$manifest
  paths <- setup$paths

  cm_test_add_sql_cohort(manifest, paths, label = "Registered Two")

  fs::dir_create(fs::path(paths$sql_dir, "src"))
  helper <- fs::path(paths$sql_dir, "src", "helpers.sql")
  readr::write_lines("-- helper code", helper)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "remove"))

  testthat::expect_true(fs::file_exists(helper))
  testthat::expect_false("helpers" %in% results$label)
})

# Testing: cleanupOrphans() is the sanctioned route — it removes top-level
# unregistered files, returns the paths it removed, and leaves subfolders alone.
testthat::test_that("cleanupOrphans removes unregistered files and returns their paths", {
  setup <- cm_test_new_manifest("step3-cleanup")
  manifest <- setup$manifest
  paths <- setup$paths

  cm_test_add_sql_cohort(manifest, paths, label = "Keep Me")

  orphan <- fs::path(paths$sql_dir, "junk.sql")
  readr::write_lines("-- junk", orphan)
  fs::dir_create(fs::path(paths$sql_dir, "scratch"))
  wip <- fs::path(paths$sql_dir, "scratch", "wip.sql")
  readr::write_lines("-- work in progress", wip)

  removed <- suppressMessages(manifest$cleanupOrphans(confirm = TRUE))

  testthat::expect_length(removed, 1L)
  testthat::expect_false(fs::file_exists(orphan))
  testthat::expect_true(fs::file_exists(wip))

  # the registered cohort's own file is untouched
  testthat::expect_equal(nrow(manifest$tabulateManifest(filter = "active")), 1L)
})

# Testing: nothing to clean up is a success, not an error, and returns empty.
testthat::test_that("cleanupOrphans is a no-op when there are no unregistered files", {
  setup <- cm_test_new_manifest("step3-cleanup-noop")
  manifest <- setup$manifest

  cm_test_add_sql_cohort(manifest, setup$paths, label = "Only One")

  removed <- suppressMessages(manifest$cleanupOrphans(confirm = TRUE))
  testthat::expect_length(removed, 0L)
})

# Testing: a soft-deleted row no longer shields its file. Previously the row was
# rehashed and reported as hash_updated, and its path counted as registered — so
# a file left behind by a failed delete was invisible forever.
testthat::test_that("a deleted row is excluded from sync and stops shielding its file", {
  setup <- cm_test_new_manifest("step3-deleted-row")
  manifest <- setup$manifest
  paths <- setup$paths

  cm_test_add_sql_cohort(manifest, paths, label = "To Be Deleted")
  registered <- cm_test_registered_path(manifest, "To Be Deleted")
  rowId <- as.integer(manifest$tabulateManifest(filter = "active")$id[1])

  # soft-delete the row but leave the file, as a failed deleteCohort() would
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = 'deleted', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
    list(rowId)
  )
  DBI::dbDisconnect(conn)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  # the deleted row is not reported at all
  testthat::expect_false("To Be Deleted" %in% results$label)

  # and its file is now reachable as an unregistered file
  orphans <- suppressMessages(manifest$cleanupOrphans(confirm = TRUE))
  testthat::expect_true(as.character(registered) %in% as.character(orphans))
})

# --- transactional syncManifest(): the conn-threading work -------------------

# Testing: the cascade helpers accept a caller's connection and do not close it.
# This is what makes the transaction below possible — both used to open their own
# connection by path, which under a write transaction fails with
# "database is locked".
testthat::test_that("find_transitive_dependents and cascade_stale_downstream accept a supplied connection", {
  setup <- cm_test_seed_manifest_for_builders("tx-helpers-conn")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union For Cascade",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  rows <- manifest$tabulateManifest(filter = "active")
  parentId <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn), add = TRUE)

  deps <- find_transitive_dependents(manifest$getDbPath(), parentId, conn = conn)
  testthat::expect_true(length(deps) > 0)

  # the caller still owns the connection — the helper must not have closed it
  testthat::expect_true(DBI::dbIsValid(conn))

  staled <- cascade_stale_downstream(manifest$getDbPath(), parentId, conn = conn)
  testthat::expect_setequal(staled, deps)
  testthat::expect_true(DBI::dbIsValid(conn))
})

# Testing: the standalone route still works with no connection supplied. This is
# how cohort_builders.R's free functions reach the cascade, so it must not
# regress when the conn parameter is threaded through the class.
testthat::test_that("the cascade helpers still work without a supplied connection", {
  setup <- cm_test_seed_manifest_for_builders("tx-helpers-standalone")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union Standalone",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  rows <- manifest$tabulateManifest(filter = "active")
  parentId <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])

  deps <- find_transitive_dependents(manifest$getDbPath(), parentId)
  testthat::expect_true(length(deps) > 0)

  staled <- cascade_stale_downstream(manifest$getDbPath(), parentId)
  testthat::expect_setequal(staled, deps)

  after <- manifest$tabulateManifest(filter = "all")
  testthat::expect_true(all(after$status[after$id %in% deps] == "stale"))
})

# Testing: a sync with a derived dependent completes without a locked database.
# Before the conn threading, syncManifest()'s loop called both helpers, each of
# which opened its own connection — so wrapping the loop in a transaction
# deadlocked. The cascade path is the one that exercises both helpers.
testthat::test_that("syncManifest cascades inside its transaction without locking", {
  setup <- cm_test_seed_manifest_for_builders("tx-sync-cascade")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union To Orphan",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  # delete a parent's file so the missing-file branch fires and cascades
  parentFile <- cm_test_registered_path(manifest, "Chronic Kidney Disease")
  fs::file_delete(parentFile)

  messages <- testthat::capture_messages(
    results <- manifest$syncManifest(orphanAction = "warn")
  )

  testthat::expect_false(any(grepl("database is locked", messages, fixed = TRUE)))
  testthat::expect_false(any(grepl("Error checking", messages, fixed = TRUE)))

  testthat::expect_true("missing_flagged" %in% results$action)
  testthat::expect_true("cascade_deleted" %in% results$action)

  after <- manifest$tabulateManifest(filter = "all")
  testthat::expect_equal(after$status[after$label == "Chronic Kidney Disease"], "deleted")
  testthat::expect_equal(after$status[after$label == "Union To Orphan"], "deleted")
})

# Testing: a failure partway through the loop rolls the database back, and the
# in-memory manifest is resynced so the object cannot disagree with the rows.
# The second dbExecute() is inside the transaction, after the first soft-delete
# has already been written.
testthat::test_that("a syncManifest failure rolls back and leaves the manifest consistent", {
  setup <- cm_test_seed_manifest_for_builders("tx-sync-rollback")
  manifest <- setup$manifest
  paths <- setup$paths

  manifest$buildUnionCohort(
    label = "Union To Keep",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  fs::file_delete(cm_test_registered_path(manifest, "Chronic Kidney Disease"))
  before <- manifest$tabulateManifest(filter = "all")

  calls <- 0L
  realExecute <- DBI::dbExecute
  testthat::expect_error(
    testthat::with_mocked_bindings(
      dbExecute = function(conn, statement, ...) {
        calls <<- calls + 1L
        if (calls == 2L) {
          stop("injected failure")
        }
        realExecute(conn, statement, ...)
      },
      .package = "DBI",
      suppressMessages(manifest$syncManifest(orphanAction = "warn"))
    ),
    regexp = "injected failure"
  )

  # the database is untouched: no row was soft-deleted despite the first write
  after <- manifest$tabulateManifest(filter = "all")
  testthat::expect_equal(after$status, before$status)
  testthat::expect_equal(after$hash, before$hash)

  # and the in-memory manifest agrees with the rolled-back rows, which is what a
  # cold reopen of the same database sees
  reopened <- CohortManifest$new(dbPath = manifest$getDbPath())
  inMemory <- sort(vapply(manifest$getManifest(), function(d) d$getId(), integer(1)))
  coldOpen <- sort(vapply(reopened$getManifest(), function(d) d$getId(), integer(1)))
  testthat::expect_equal(inMemory, coldOpen)
})

# Testing: the one-time hash-format re-baseline. Rows written before picard
# switched to prefixed SHA-256 hold a value in the old format, so a plain
# equality check against a freshly computed hash reads as drift for every row
# in the repo -- which would mark everything stale, cascade to every derived
# cohort and rerun every task, for definitions nobody touched. syncManifest()
# has to tell "the format changed" apart from "the file changed".
testthat::test_that("a legacy-format hash is re-baselined without reporting drift", {
  setup <- cm_test_new_manifest("rebaseline-silent")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Legacy Hashed")

  row <- cm_test_get_manifest_row(manifest, "Legacy Hashed")
  cohort_id <- row$id[[1]]
  disk_path <- cm_test_resolve_path(manifest, row$file_path[[1]])

  # Put the row back the way 0.0.9 left it: the same file, hashed the old way.
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(disk_path)), cohort_id)
  )
  DBI::dbDisconnect(conn)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))
  action <- results$action[results$label == "Legacy Hashed"]

  # Re-baselined, not updated: the definition did not change.
  testthat::expect_equal(action, "hash_rebaselined")

  after <- cm_test_get_manifest_row(manifest, "Legacy Hashed")
  testthat::expect_equal(after$hash[[1]], manifest_file_hash(disk_path))
  testthat::expect_equal(after$status[[1]], "active")
})

# Testing: the re-baseline must not cascade. A parent reported as drifted marks
# its derived children stale, so misreading a format change as an edit would
# force every derived cohort in the study to regenerate.
testthat::test_that("a re-baselined parent leaves its derived children alone", {
  setup <- cm_test_seed_manifest_for_builders("rebaseline-no-cascade")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union Downstream",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  parent <- cm_test_get_manifest_row(manifest, "Type 2 Diabetes")
  parent_path <- cm_test_resolve_path(manifest, parent$file_path[[1]])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(parent_path)), parent$id[[1]])
  )
  DBI::dbDisconnect(conn)

  suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  child <- cm_test_get_manifest_row(manifest, "Union Downstream")
  testthat::expect_equal(child$status[[1]], "active")
})

# Testing: the compatibility path must not blunt real drift detection. A legacy
# hash whose file has actually changed is still an edit.
testthat::test_that("a legacy-format hash still reports drift when the file changed", {
  setup <- cm_test_new_manifest("rebaseline-real-drift")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Legacy Edited")

  row <- cm_test_get_manifest_row(manifest, "Legacy Edited")
  disk_path <- cm_test_resolve_path(manifest, row$file_path[[1]])

  # A legacy hash of the file as it was, then an edit on disk.
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(disk_path)), row$id[[1]])
  )
  DBI::dbDisconnect(conn)
  readr::write_file("SELECT 1 AS edited;\n", disk_path)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_equal(
    results$action[results$label == "Legacy Edited"],
    "hash_updated"
  )
})

# Testing: a second sync after a re-baseline is a pure read. If the first pass
# left the row in the old format, every later sync would rewrite it again and
# the sqlite file would churn on every pipeline run -- the #132 symptom.
testthat::test_that("a re-baselined row is unchanged on the next sync", {
  setup <- cm_test_new_manifest("rebaseline-idempotent")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Legacy Twice")

  row <- cm_test_get_manifest_row(manifest, "Legacy Twice")
  disk_path <- cm_test_resolve_path(manifest, row$file_path[[1]])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(disk_path)), row$id[[1]])
  )
  DBI::dbDisconnect(conn)

  suppressMessages(manifest$syncManifest(orphanAction = "warn"))
  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_equal(
    results$action[results$label == "Legacy Twice"],
    "unchanged"
  )
})

# Testing: the manifest free functions resolve which study they act on by
# walking up from the given path (or the working directory), rather than
# trusting a `here::here()` default that memoizes its answer for the session.
testthat::test_that("manifest helpers resolve the study from the path, not here::here()", {
  root_dir <- withr::local_tempdir()

  make_study <- function(name) {
    sm <- makeStudyMeta(
      studyTitle = "Resolver Study",
      therapeuticArea = "TA_PLACEHOLDER",
      studyType = "Characterization",
      contributors = list(
        setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
      )
    )
    uly <- makeUlyssesStudySettings(
      repoName = name,
      repoFolder = as.character(root_dir),
      studyMeta = sm
    )
    suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))
    return(fs::path(root_dir, name))
  }

  study_a <- make_study("mf_a")
  study_b <- make_study("mf_b")

  cohort_db <- function(repo) fs::path(repo, "inputs/cohorts/cohortManifest.sqlite")
  concept_db <- function(repo) fs::path(repo, "inputs/conceptSets/conceptSetManifest.sqlite")

  # NULL resolves by walking up, so a subdirectory of the study works and only
  # that study is touched.
  withr::with_dir(fs::path(study_a, "analysis", "tasks"), {
    suppressMessages(initCohortManifest())
  })
  testthat::expect_true(fs::file_exists(cohort_db(study_a)))
  testthat::expect_false(fs::file_exists(cohort_db(study_b)))

  # The working directory wins over here::here(), which would keep naming
  # whichever study the session saw first.
  withr::with_dir(study_b, {
    suppressMessages(initConceptSetManifest())
  })
  testthat::expect_true(fs::file_exists(concept_db(study_b)))
  testthat::expect_false(fs::file_exists(concept_db(study_a)))

  not_a_study <- fs::path(root_dir, "not_a_study")
  fs::dir_create(not_a_study)

  # createBlank*() used to fs::dir_create() wherever it was pointed, with no
  # check that the target was a study.
  testthat::expect_error(
    createBlankCohortsLoadFile(cohortsFolderPath = as.character(not_a_study), openFile = FALSE),
    "study repository root"
  )
  testthat::expect_error(
    createBlankConceptSetsLoadFile(conceptSetsFolderPath = as.character(not_a_study), openFile = FALSE),
    "study repository root"
  )
  testthat::expect_length(fs::dir_ls(not_a_study, recurse = TRUE, all = TRUE), 0)

  # reset*() is the one that matters most: it builds its delete targets from
  # this path, so an unresolved argument naming another study would have deleted
  # that study's inputs.
  testthat::expect_error(
    resetCohortManifest(cohortsFolderPath = as.character(not_a_study), confirm = FALSE),
    "study repository root"
  )
  testthat::expect_error(
    resetConceptSetManifest(conceptSetsFolderPath = as.character(not_a_study), confirm = FALSE),
    "study repository root"
  )

  # Scoped to a real study it still tears that study down, and only that one.
  suppressMessages(resetCohortManifest(cohortsFolderPath = as.character(study_a), confirm = FALSE))
  testthat::expect_false(fs::file_exists(cohort_db(study_a)))
  testthat::expect_true(fs::file_exists(concept_db(study_b)))
})
