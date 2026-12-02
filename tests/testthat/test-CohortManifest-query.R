# Testing: queryCohortsByIds returns matching active rows for supplied IDs.
testthat::test_that("queryCohortsByIds returns matching rows", {
  setup <- cm_test_seed_manifest_for_queries("query-by-ids")
  manifest <- setup$manifest

  ckd <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  t2d <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")

  out <- manifest$queryCohortsByIds(as.integer(c(ckd$id[[1]], t2d$id[[1]])))

  testthat::expect_s3_class(out, "tbl_df")
  testthat::expect_equal(sort(out$label), sort(c("Chronic Kidney Disease", "Type 2 Diabetes")))
})

# Testing: retrieveCohortCounts includes only registered active/stale cohort IDs.
testthat::test_that("retrieveCohortCounts filters counts to manifest cohorts", {
  setup <- cm_test_seed_manifest_for_queries("query-cohort-counts-manifest-filter")
  manifest <- setup$manifest

  all_ids <- as.integer(cm_test_all_rows(manifest)$id)
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = 'stale' WHERE id = ?",
    list(all_ids[[1]])
  )
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = 'deleted' WHERE id = ?",
    list(all_ids[[2]])
  )
  manifest_ids <- as.integer(manifest$tabulateManifest(filter = "active", tags_format = "json")$id)

  mock_connection <- new.env(parent = emptyenv())
  manifest$setExecutionSettings(list(
    getConnection = function() mock_connection,
    workDatabaseSchema = "work",
    cohortTable = "cohort",
    getDbms = function() "postgresql"
  ))

  captured_sql <- NULL
  testthat::local_mocked_bindings(
    querySql = function(conn, sql, ...) {
      captured_sql <<- sql
      data.frame(
        cohort_id = c(all_ids, 999L),
        cohort_entries = seq_along(c(all_ids, 999L)),
        cohort_subjects = seq_along(c(all_ids, 999L))
      )
    },
    .package = "DatabaseConnector",
    .env = environment()
  )

  out <- manifest$retrieveCohortCounts()

  testthat::expect_match(
    captured_sql,
    paste0("cohort_definition_id IN \\(", paste(manifest_ids, collapse = ", "), "\\)")
  )
  testthat::expect_setequal(out$cohort_id, manifest_ids)
  testthat::expect_false(999L %in% out$cohort_id)
  testthat::expect_false(all_ids[[2]] %in% out$cohort_id)
})

# Testing: queryCohortsByTag supports any/all semantics for parsed name:value tags.
testthat::test_that("queryCohortsByTag supports any and all matching", {
  setup <- cm_test_seed_manifest_for_queries("query-by-tag")
  manifest <- setup$manifest

  any_match <- manifest$queryCohortsByTag(c("group: base", "domain: bleed"), match = "any")
  all_match <- manifest$queryCohortsByTag(c("group: base", "domain: bleed"), match = "all")

  testthat::expect_true(nrow(any_match) >= nrow(all_match))
  testthat::expect_equal(all_match$label[[1]], "Major Bleeding Outcome")
})

# Testing: queryCohortsByLabel supports exact and pattern matching.
testthat::test_that("queryCohortsByLabel supports exact and pattern", {
  setup <- cm_test_seed_manifest_for_queries("query-by-label")
  manifest <- setup$manifest

  exact <- manifest$queryCohortsByLabel("All-Cause Death", matchType = "exact")
  pattern <- manifest$queryCohortsByLabel("Outcome", matchType = "pattern")

  testthat::expect_equal(nrow(exact), 1)
  testthat::expect_equal(exact$label[[1]], "All-Cause Death")
  testthat::expect_true(any(grepl("Outcome", pattern$label, fixed = TRUE)))
})

# Testing: queryCohortsByCategory supports exact and pattern category search.
testthat::test_that("queryCohortsByCategory supports exact and pattern", {
  setup <- cm_test_seed_manifest_for_queries("query-by-category")
  manifest <- setup$manifest

  exact <- manifest$queryCohortsByCategory("Comparator", matchType = "exact")
  pattern <- manifest$queryCohortsByCategory("Out", matchType = "pattern")

  testthat::expect_equal(exact$label[[1]], "Type 2 Diabetes")
  testthat::expect_true(all(grepl("Out", pattern$category)))
})

# Testing: queryCohortsByTagName returns rows whose JSON tags include the requested key.
testthat::test_that("queryCohortsByTagName finds cohorts with tag key", {
  setup <- cm_test_seed_manifest_for_queries("query-by-tag-name")
  manifest <- setup$manifest

  out <- manifest$queryCohortsByTagName("domain")

  testthat::expect_s3_class(out, "tbl_df")
  testthat::expect_true(nrow(out) >= 4)
})

# Testing: getCohortById retrieves a CohortDef object for an existing ID.
testthat::test_that("getCohortById returns CohortDef", {
  setup <- cm_test_seed_manifest_for_queries("get-by-id")
  manifest <- setup$manifest

  ckd <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  cohort <- manifest$getCohortById(as.integer(ckd$id[[1]]))

  testthat::expect_s3_class(cohort, "CohortDef")
  testthat::expect_equal(cohort$label, "Chronic Kidney Disease")
})

# Testing: getCohortsByTag returns matching CohortDef objects for any/all tag logic.
testthat::test_that("getCohortsByTag returns CohortDef list", {
  setup <- cm_test_seed_manifest_for_queries("get-by-tag")
  manifest <- setup$manifest

  any_match <- manifest$getCohortsByTag(c("group: base", "domain: mortality"), match = "any")
  all_match <- manifest$getCohortsByTag(c("group: base", "domain: mortality"), match = "all")

  testthat::expect_true(length(any_match) >= length(all_match))
  testthat::expect_equal(all_match[[1]]$label, "All-Cause Death")
})

# Testing: getCohortsByLabel returns CohortDef objects for exact and pattern label matching.
testthat::test_that("getCohortsByLabel supports exact and pattern", {
  setup <- cm_test_seed_manifest_for_queries("get-by-label")
  manifest <- setup$manifest

  exact <- manifest$getCohortsByLabel("Type 2 Diabetes", matchType = "exact")
  pattern <- manifest$getCohortsByLabel("Outcome", matchType = "pattern")
  multi <- manifest$getCohortsByLabel("^C", matchType = "pattern")

  testthat::expect_equal(length(exact), 1)
  testthat::expect_equal(exact[[1]]$label, "Type 2 Diabetes")

  # Matches labels, not categories: three seeded cohorts are in the "Outcome"
  # category but only one carries it in its label.
  testthat::expect_equal(length(pattern), 1)
  testthat::expect_equal(pattern[[1]]$label, "Major Bleeding Outcome")

  # Patterns are regular expressions, so one can match several labels.
  testthat::expect_setequal(
    vapply(multi, function(cohort) cohort$label, character(1)),
    c("Chronic Kidney Disease", "Custom SQL Cohort")
  )
})

# Testing: nCohorts reflects seeded active cohorts in manifest.
testthat::test_that("nCohorts returns seeded cohort count", {
  setup <- cm_test_seed_manifest_for_queries("ncohorts")
  manifest <- setup$manifest

  testthat::expect_equal(manifest$nCohorts(), 5)
})

# Testing: read-only manifest access leaves the sqlite file byte-identical, so a
# pipeline pre-flight check does not turn the manifest into an uncommitted
# change (issue #84).
testthat::test_that("read-only manifest operations do not rewrite the sqlite file", {
  setup <- cm_test_seed_manifest_for_queries("query-readonly-bytes")
  manifest <- setup$manifest
  db_path <- manifest$getDbPath()

  before <- unname(tools::md5sum(db_path))

  invisible(manifest$getManifest())
  invisible(manifest$nCohorts())
  invisible(manifest$tabulateManifest(filter = "active"))
  invisible(manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact"))
  invisible(manifest$validateManifest())
  invisible(CohortManifest$new(dbPath = db_path))

  testthat::expect_equal(unname(tools::md5sum(db_path)), before)
})

# Testing: syncManifest against unchanged files on disk is a pure read.
testthat::test_that("syncManifest with no changes does not rewrite the sqlite file", {
  setup <- cm_test_seed_manifest_for_queries("query-sync-bytes")
  manifest <- setup$manifest
  db_path <- manifest$getDbPath()

  before <- unname(tools::md5sum(db_path))

  out <- manifest$syncManifest(orphanAction = "warn")

  testthat::expect_true(all(out$action == "unchanged"))
  testthat::expect_equal(unname(tools::md5sum(db_path)), before)
})

# Testing: queries work when the manifest is opened from a working directory
# unrelated to the study repository, and the read stays byte-stable (step 3).
testthat::test_that("queries work from an unrelated working directory", {
  setup <- cm_test_seed_manifest_for_queries("query-unrelated-cwd")
  db_path <- setup$manifest$getDbPath()
  labels_expected <- sort(setup$manifest$tabulateManifest(filter = "active")$label)

  withr::with_dir(withr::local_tempdir(), {
    before <- unname(tools::md5sum(db_path))
    reopened <- CohortManifest$new(dbPath = db_path)

    testthat::expect_equal(sort(reopened$tabulateManifest(filter = "active")$label), labels_expected)
    hit <- reopened$getCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
    testthat::expect_length(hit, 1L)
    testthat::expect_true(nchar(hit[[1]]$getSql()) > 0)

    testthat::expect_equal(unname(tools::md5sum(db_path)), before)
  })
})
