manifest_legacy_test_open <- function(table_name, db_path, project_root) {
  if (identical(table_name, "cohort_manifest")) {
    manifest <- CohortManifest$new(dbPath = db_path, projectRoot = project_root)
  } else {
    manifest <- ConceptSetManifest$new(dbPath = db_path, projectRoot = project_root)
  }

  return(manifest)
}

manifest_legacy_test_state <- function(db_path, table_name) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  on.exit(DBI::dbDisconnect(conn))

  schema_info <- DBI::dbGetQuery(conn, paste0("PRAGMA table_info(", table_name, ")"))
  version <- DBI::dbGetQuery(
    conn,
    "SELECT value FROM picard_meta WHERE key = 'picard_manifest_version'"
  )

  ll <- list(columns = schema_info$name, version = version$value[[1]])
  return(ll)
}

testthat::test_that("fresh manifests create and register the documented v0 schemas", {
  root <- withr::local_tempdir()
  db_paths <- c(
    cohort_manifest = fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite"),
    concept_set_manifest = fs::path(root, "inputs", "conceptSets", "conceptSetManifest.sqlite")
  )
  expected_columns <- list(
    cohort_manifest = c(
      "id", "label", "category", "tags", "file_path", "hash", "source_type",
      "cohort_type", "depends_on", "dependency_rule", "status", "created_at",
      "updated_at", "deleted_at"
    ),
    concept_set_manifest = c(
      "id", "label", "category", "tags", "file_path", "hash", "status",
      "created_at", "updated_at", "deleted_at"
    )
  )

  for (table_name in names(db_paths)) {
    manifest_legacy_test_open(table_name, db_paths[[table_name]], root)
    state <- manifest_legacy_test_state(db_paths[[table_name]], table_name)

    testthat::expect_identical(sort(state$columns), sort(expected_columns[[table_name]]))
    # Fresh manifests are stamped at the current version. v1 shares v0's columns
    # -- it differs only in the stored path convention (#159) -- so the column
    # assertion above is the same for both.
    testthat::expect_identical(
      as.character(state$version),
      as.character(manifest_schema_current_version(table_name))
    )
  }
})

testthat::test_that("unstamped pre-v100 manifests are recognized and stamped without column changes", {
  root <- withr::local_tempdir()
  db_paths <- c(
    cohort_manifest = fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite"),
    concept_set_manifest = fs::path(root, "inputs", "conceptSets", "conceptSetManifest.sqlite")
  )

  for (table_name in names(db_paths)) {
    db_path <- db_paths[[table_name]]
    manifest_legacy_test_open(table_name, db_path, root)

    conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
    before <- DBI::dbGetQuery(conn, paste0("PRAGMA table_info(", table_name, ")"))$name
    DBI::dbExecute(conn, "DROP TABLE picard_meta")
    DBI::dbDisconnect(conn)

    manifest_legacy_test_open(table_name, db_path, root)
    state <- manifest_legacy_test_state(db_path, table_name)

    testthat::expect_identical(sort(state$columns), sort(before))
    # Detected as v0 by its columns, then carried forward to current: v1 adds no
    # column, so the layout alone cannot distinguish them and
    # manifest_detect_schema_version() deliberately picks the oldest match so
    # the later migration is not skipped.
    testthat::expect_identical(
      as.character(state$version),
      as.character(manifest_schema_current_version(table_name))
    )
  }
})

testthat::test_that("unsupported manifest schemas fail before indexes are created", {
  root <- withr::local_tempdir()
  db_path <- fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite")
  fs::dir_create(fs::path_dir(db_path))

  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  DBI::dbExecute(
    conn,
    "CREATE TABLE cohort_manifest (id INTEGER PRIMARY KEY, label TEXT NOT NULL)"
  )
  DBI::dbDisconnect(conn)

  testthat::expect_error(
    CohortManifest$new(dbPath = db_path, projectRoot = root),
    "Unsupported schema"
  )

  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  indexes <- DBI::dbGetQuery(
    conn,
    "SELECT name FROM sqlite_master WHERE type = 'index' AND name IN ('idx_label_active', 'idx_filepath_active')"
  )
  metadata_exists <- DBI::dbExistsTable(conn, "picard_meta")
  DBI::dbDisconnect(conn)

  testthat::expect_equal(nrow(indexes), 0L)
  testthat::expect_false(metadata_exists)
})

testthat::test_that("a manifest stamped with a future version is not modified", {
  root <- withr::local_tempdir()
  db_path <- fs::path(root, "inputs", "conceptSets", "conceptSetManifest.sqlite")
  manifest_legacy_test_open("concept_set_manifest", db_path, root)

  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  future_version <- manifest_schema_current_version("concept_set_manifest") + 1L
  DBI::dbExecute(
    conn,
    "UPDATE picard_meta SET value = ? WHERE key = 'picard_manifest_version'",
    list(as.character(future_version))
  )
  DBI::dbDisconnect(conn)

  testthat::expect_error(
    ConceptSetManifest$new(dbPath = db_path, projectRoot = root),
    paste0("only supports version ", manifest_schema_current_version("concept_set_manifest"))
  )
})