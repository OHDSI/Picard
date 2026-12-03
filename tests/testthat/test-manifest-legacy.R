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
manifest_legacy_test_indexes <- function(db_path) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  on.exit(DBI::dbDisconnect(conn))

  indexes <- DBI::dbGetQuery(
    conn,
    "SELECT name, sql FROM sqlite_master
     WHERE type = 'index' AND name IN ('idx_label_active', 'idx_filepath_active')
     ORDER BY name"
  )

  sql <- gsub("\\s+", " ", trimws(indexes$sql))
  names(sql) <- indexes$name
  return(sql)
}

testthat::test_that("both manifests scope their unique indexes to registered statuses", {
  root <- withr::local_tempdir()
  db_paths <- c(
    cohort_manifest = fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite"),
    concept_set_manifest = fs::path(root, "inputs", "conceptSets", "conceptSetManifest.sqlite")
  )

  # Cohorts cover 'stale' rows -- they still own their label and file path
  # until deleted. Concept sets have no stale tier, so 'active' alone.
  expected <- list(
    cohort_manifest = "IN ('active', 'stale')",
    concept_set_manifest = "IN ('active')"
  )

  for (table_name in names(db_paths)) {
    manifest_legacy_test_open(table_name, db_paths[[table_name]], root)
    sql <- manifest_legacy_test_indexes(db_paths[[table_name]])

    testthat::expect_equal(
      names(sql),
      c("idx_filepath_active", "idx_label_active"),
      info = table_name
    )
    testthat::expect_equal(
      unname(sql[["idx_label_active"]]),
      paste0(
        "CREATE UNIQUE INDEX idx_label_active ON ", table_name,
        "(label) WHERE status ", expected[[table_name]]
      )
    )
    testthat::expect_equal(
      unname(sql[["idx_filepath_active"]]),
      paste0(
        "CREATE UNIQUE INDEX idx_filepath_active ON ", table_name,
        "(file_path) WHERE status ", expected[[table_name]]
      )
    )
  }
})

testthat::test_that("an index scoped by an older manifest is rescoped on load", {
  root <- withr::local_tempdir()
  db_path <- fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite")
  fs::dir_create(fs::path_dir(db_path))

  # CREATE UNIQUE INDEX IF NOT EXISTS is a no-op against an existing index of
  # that name, whatever its predicate, so a manifest written by an older Picard
  # could never widen past 'active' on its own.
  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  manifest_create_table(conn, "cohort_manifest")
  DBI::dbExecute(
    conn,
    "CREATE UNIQUE INDEX idx_label_active ON cohort_manifest(label) WHERE status = 'active'"
  )
  DBI::dbDisconnect(conn)

  manifest_legacy_test_open("cohort_manifest", db_path, root)
  sql <- manifest_legacy_test_indexes(db_path)

  testthat::expect_equal(
    unname(sql[["idx_label_active"]]),
    "CREATE UNIQUE INDEX idx_label_active ON cohort_manifest(label) WHERE status IN ('active', 'stale')"
  )
  # The missing index is backfilled in the same pass
  testthat::expect_true("idx_filepath_active" %in% names(sql))
})

testthat::test_that("rescoping is skipped when the indexes already match", {
  root <- withr::local_tempdir()
  db_path <- fs::path(root, "inputs", "conceptSets", "conceptSetManifest.sqlite")
  manifest_legacy_test_open("concept_set_manifest", db_path, root)

  # Re-creating the indexes would rewrite the SQLite pages, which surfaces as an
  # uncommitted manifest change in the study repo on every load. Same concern
  # manifestValueUnchanged() guards for metadata writes.
  before <- unname(tools::md5sum(db_path))
  manifest_legacy_test_open("concept_set_manifest", db_path, root)
  after <- unname(tools::md5sum(db_path))

  testthat::expect_identical(before, after)
})

testthat::test_that("a pre-existing duplicate keeps the narrower index rather than losing it", {
  root <- withr::local_tempdir()
  db_path <- fs::path(root, "inputs", "cohorts", "cohortManifest.sqlite")
  fs::dir_create(fs::path_dir(db_path))

  conn <- DBI::dbConnect(RSQLite::SQLite(), db_path)
  manifest_create_table(conn, "cohort_manifest")
  DBI::dbExecute(
    conn,
    "CREATE UNIQUE INDEX idx_label_active ON cohort_manifest(label) WHERE status = 'active'"
  )
  for (status in c("active", "stale")) {
    DBI::dbExecute(
      conn,
      "INSERT INTO cohort_manifest
         (label, category, file_path, hash, source_type, cohort_type, status)
       VALUES ('dup', 'x', ?, 'h', 'sql', 'custom', ?)",
      list(paste0("inputs/cohorts/sql/", status, ".sql"), status)
    )
  }
  DBI::dbDisconnect(conn)

  # cli_alert_warning() signals a message, not a warning condition
  testthat::expect_message(
    manifest_legacy_test_open("cohort_manifest", db_path, root),
    "Could not rescope manifest index idx_label_active"
  )

  # Widening would have violated uniqueness, so the original index survives --
  # the R-level validators still reject every new duplicate.
  sql <- manifest_legacy_test_indexes(db_path)
  testthat::expect_equal(
    unname(sql[["idx_label_active"]]),
    "CREATE UNIQUE INDEX idx_label_active ON cohort_manifest(label) WHERE status = 'active'"
  )
})

# --- Two spellings of one directory must not become a climbing path ----------
#
# A manifest object's project root is lexical (findStudyProjectRoot()), while
# the path migration derives one from DBI::dbGetInfo()$dbname, which RSQLite
# has already run through normalizePath(). Those two disagree whenever the root
# is reachable by more than one spelling -- a symlinked parent here, an 8.3
# short name on Windows, /var vs /private/var on macOS. Relativizing one
# against the other used to emit a `../..` chain climbing out of the repo:
# not a repo-root-relative path, and on Windows long enough to breach PATH_MAX
# once rejoined to the root.
testthat::test_that("a path and a differently-spelled root still relativize inside the repo", {
  testthat::skip_on_os("windows")

  base <- withr::local_tempdir()
  real_root <- fs::path(base, "real", "repo")
  fs::dir_create(fs::path(real_root, "inputs", "cohorts", "json"))
  definition <- fs::path(real_root, "inputs", "cohorts", "json", "ckd.json")
  readr::write_lines('{"items":[]}', definition)

  # The same directory, reached through a symlinked parent.
  fs::link_create(fs::path(base, "real"), fs::path(base, "link"))
  linked_root <- fs::path(base, "link", "repo")

  relative <- manifest_path_relative(path = as.character(definition), project_root = as.character(linked_root))

  testthat::expect_equal(as.character(relative), "inputs/cohorts/json/ckd.json")
  testthat::expect_false(fs::is_absolute_path(relative))
  testthat::expect_false(grepl("..", relative, fixed = TRUE))

  # And the stored value still resolves against the root the object cached.
  resolved <- resolve_stored_path(stored_path = as.character(relative), project_root = as.character(linked_root))
  testthat::expect_true(fs::file_exists(resolved))
})

# A file genuinely outside the repository has no root-relative form. It keeps
# its absolute spelling rather than becoming a climbing path, because
# resolve_stored_path() accepts an absolute stored path and the v0 -> v1
# migration must not abort over a row it cannot express relatively.
testthat::test_that("a path outside the repository stays absolute", {
  base <- withr::local_tempdir()
  root <- fs::path(base, "repo")
  outside <- fs::path(base, "elsewhere", "shared.json")
  fs::dir_create(root)
  fs::dir_create(fs::path_dir(outside))
  readr::write_lines('{"items":[]}', outside)

  stored <- manifest_path_relative(path = as.character(outside), project_root = as.character(root))

  testthat::expect_true(fs::is_absolute_path(stored))
  testthat::expect_false(grepl("..", stored, fixed = TRUE))
  testthat::expect_true(fs::file_exists(stored))
})

# canonical_path() has to answer for a destination that has not been written
# yet -- every add*/build* route computes one before staging anything.
testthat::test_that("canonical_path resolves a not-yet-written destination under a real directory", {
  testthat::skip_on_os("windows")

  base <- withr::local_tempdir()
  fs::dir_create(fs::path(base, "real", "json"))
  fs::link_create(fs::path(base, "real"), fs::path(base, "link"))

  pending <- fs::path(base, "link", "json", "not_written_yet.json")
  resolved <- canonical_path(as.character(pending))

  testthat::expect_equal(
    as.character(resolved),
    as.character(fs::path(fs::path_real(fs::path(base, "real")), "json", "not_written_yet.json"))
  )
})
