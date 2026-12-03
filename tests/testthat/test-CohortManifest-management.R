# Testing: updateCohortLabel updates persisted label for a cohort ID.
testthat::test_that("updateCohortLabel updates label", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-update-label")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("Custom SQL Cohort", matchType = "exact")
  manifest$updateCohortLabel(as.integer(row$id[[1]]), "Custom SQL Cohort Updated")

  updated <- manifest$queryCohortsByLabel("Custom SQL Cohort Updated", matchType = "exact")
  testthat::expect_equal(nrow(updated), 1)
})

# Testing: updateCohortCategory updates persisted category for a cohort ID.
testthat::test_that("updateCohortCategory updates category", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-update-category")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")
  manifest$updateCohortCategory(as.integer(row$id[[1]]), "Target")

  updated <- manifest$queryCohortsByCategory("Target", matchType = "exact")
  testthat::expect_true(any(updated$label == "Type 2 Diabetes"))
})

# Testing: updateCohortTags updates persisted tags for a cohort ID.
testthat::test_that("updateCohortTags updates tags", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-update-tags")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("All-Cause Death", matchType = "exact")
  manifest$updateCohortTags(as.integer(row$id[[1]]), list(domain = "mortality", owner = "qa"))

  tagged <- manifest$queryCohortsByTagName("owner")
  testthat::expect_true(any(tagged$label == "All-Cause Death"))
})

# Testing: syncManifest removes orphaned files in strict mode.
testthat::test_that("syncManifest removes orphaned sql files", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-sync-orphan")
  manifest <- setup$manifest

  orphan_file <- fs::path(setup$paths$sql_dir, "orphan_fixture.sql")
  writeLines("SELECT 1;", orphan_file)
  testthat::expect_true(fs::file_exists(orphan_file))

  out <- manifest$syncManifest(orphanAction = "remove")

  testthat::expect_true(any(out$action == "auto_removed_orphan"))
  testthat::expect_false(fs::file_exists(orphan_file))
})

# Testing: validateManifest returns manifest validation columns.
testthat::test_that("validateManifest returns status dataframe", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-validate")
  manifest <- setup$manifest

  out <- manifest$validateManifest()

  testthat::expect_true(all(c("id", "label", "status", "file_exists") %in% names(out)))
})

# Testing: getManifestStatus returns summary counters and next available id.
testthat::test_that("getManifestStatus returns summary list", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-status")
  manifest <- setup$manifest

  out <- manifest$getManifestStatus()

  testthat::expect_true(all(c("active_count", "stale_count", "missing_count", "deleted_count", "next_available_id") %in% names(out)))
  testthat::expect_true(out$active_count >= 5)
  testthat::expect_equal(out$stale_count, 0)
})

# Testing: 'stale' is a freshness marker, not a lifecycle state — a stale cohort
# is still registered, so it must stay in the manifest counts and printout
# rather than silently dropping out of the active total.
testthat::test_that("stale cohorts stay in the manifest total and print listing", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-status-stale")
  manifest <- setup$manifest

  before <- manifest$getManifestStatus()
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(conn, "UPDATE cohort_manifest SET status = 'stale' WHERE label = 'All-Cause Death'")
  DBI::dbDisconnect(conn)

  after <- manifest$getManifestStatus()
  testthat::expect_equal(after$stale_count, 1)
  # active_count counts registered cohorts, so it is unchanged by staleness
  testthat::expect_equal(after$active_count, before$active_count)

  printed <- paste(utils::capture.output(print(manifest)), collapse = "\n")
  testthat::expect_match(printed, "Stale \\(awaiting regeneration\\): 1")
  testthat::expect_match(printed, "All-Cause Death")

  # And it is still listed by the manifest listing and the query methods
  active <- manifest$tabulateManifest(filter = "active")
  testthat::expect_true("All-Cause Death" %in% active$label)
  testthat::expect_equal(
    active$status[active$label == "All-Cause Death"][[1]],
    "stale"
  )
  testthat::expect_equal(
    manifest$queryCohortsByLabel("All-Cause Death", matchType = "exact")$label[[1]],
    "All-Cause Death"
  )
})

# Testing: deleteCohort marks cohort status as deleted when confirmed.
testthat::test_that("deleteCohort marks deleted status", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-delete")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("Custom SQL Cohort", matchType = "exact")
  manifest$deleteCohort(id = as.integer(row$id[[1]]), confirm = TRUE)

  deleted <- manifest$tabulateManifest(filter = "deleted")
  testthat::expect_true(any(deleted$id == as.integer(row$id[[1]])))
})

# Testing: cleanupMissing handles missing active files according to keep_trace policy.
testthat::test_that("cleanupMissing processes missing active cohorts", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-cleanup")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("Custom SQL Cohort", matchType = "exact")
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET file_path = ? WHERE id = ?",
    params = list("missing_file_for_cleanup_test.sql", as.integer(row$id[[1]]))
  )

  testthat::expect_invisible(manifest$cleanupMissing(keep_trace = TRUE))
})

# Purpose: Stamp every manifest row with a fixed updated_at so a later
# CURRENT_TIMESTAMP write is detectable regardless of clock resolution.
cm_test_stamp_updated_at <- function(manifest, stamp = "2000-01-01 00:00:00") {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(conn, "UPDATE cohort_manifest SET updated_at = ?", list(stamp))
  invisible(stamp)
}

# Testing: updateCaprCohort overwrites the registered JSON and refreshes the hash in place.
testthat::test_that("updateCaprCohort updates definition keeping id and file path", {
  setup <- cm_test_new_manifest("mgmt-update-capr")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")
  before <- cm_test_get_manifest_row(manifest, "Capr T2D")

  revised <- cm_test_make_minimal_capr_cohort(prior_days = 365L)
  returned_id <- manifest$updateCaprCohort(revised, label = "Capr T2D")

  after <- cm_test_get_manifest_row(manifest, "Capr T2D")
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  # Hash recorded in the manifest matches the file now on disk
  disk_hash <- manifest_file_hash(cm_test_resolve_path(manifest, after$file_path[[1]]))
  testthat::expect_equal(after$hash[[1]], disk_hash)
})

# Testing: updateCaprCohort leaves manifest untouched when the definition is unchanged.
testthat::test_that("updateCaprCohort is a no-op for identical definitions", {
  setup <- cm_test_new_manifest("mgmt-update-capr-noop")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")
  before <- cm_test_get_manifest_row(manifest, "Capr T2D")

  same <- cm_test_make_minimal_capr_cohort()
  testthat::expect_message(
    manifest$updateCaprCohort(same, label = "Capr T2D"),
    regexp = "unchanged"
  )

  after <- cm_test_get_manifest_row(manifest, "Capr T2D")
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])
})

# Testing: updateCaprCohort errors for labels not registered in the manifest.
testthat::test_that("updateCaprCohort errors when label is not registered", {
  setup <- cm_test_new_manifest("mgmt-update-capr-missing")
  manifest <- setup$manifest

  capr_cohort <- cm_test_make_minimal_capr_cohort()
  testthat::expect_error(
    manifest$updateCaprCohort(capr_cohort, label = "Not Registered"),
    regexp = "No active cohort"
  )
})

# Testing: updateCaprCohort marks derived dependents stale after a definition change.
testthat::test_that("updateCaprCohort cascades stale to derived dependents", {
  setup <- cm_test_new_manifest("mgmt-update-capr-stale")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")
  cm_test_add_circe_cohort(
    manifest = manifest,
    paths = setup$paths,
    label = "Chronic Kidney Disease",
    fixture_name = "ckd.json"
  )

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Derived Cohorts",
    cohortEntries = parents
  )

  revised <- cm_test_make_minimal_capr_cohort(prior_days = 365L)
  manifest$updateCaprCohort(revised, label = "Capr T2D")

  stale <- manifest$tabulateManifest(filter = "stale")
  testthat::expect_true(any(stale$label == "Capr_T2D_or_CKD"))

  # Stale cohorts must stay reachable by the generation machinery so they can
  # be regenerated and re-activated on the next generateCohorts() run
  stale_id <- as.integer(stale$id[stale$label == "Capr_T2D_or_CKD"][[1]])
  graph <- build_dependency_graph(manifest$getDbPath())
  testthat::expect_true(as.character(stale_id) %in% names(graph))
  testthat::expect_false(is.null(manifest$getCohortById(stale_id)))
})

# Purpose: Seed a manifest with a Capr parent, a circe parent, and a union dependent.
cm_test_seed_parent_with_union <- function(test_name) {
  setup <- cm_test_new_manifest(test_name)
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")
  cm_test_add_circe_cohort(
    manifest = manifest,
    paths = setup$paths,
    label = "Chronic Kidney Disease",
    fixture_name = "ckd.json"
  )

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Derived Cohorts",
    cohortEntries = parents
  )

  list(manifest = manifest, paths = setup$paths)
}

# Testing: deleteCohort refuses to orphan derived dependents; cascade = TRUE deletes the subtree.
testthat::test_that("deleteCohort blocks with dependents and cascades when asked", {
  setup <- cm_test_seed_parent_with_union("mgmt-delete-guard")
  manifest <- setup$manifest

  parent <- manifest$queryCohortsByLabel("Capr T2D", matchType = "exact")
  parent_id <- as.integer(parent$id[[1]])

  testthat::expect_error(
    manifest$deleteCohort(id = parent_id, confirm = TRUE),
    regexp = "dependent"
  )

  manifest$deleteCohort(id = parent_id, confirm = TRUE, cascade = TRUE)

  deleted <- manifest$tabulateManifest(filter = "deleted")
  testthat::expect_true(any(deleted$label == "Capr T2D"))
  testthat::expect_true(any(deleted$label == "Capr_T2D_or_CKD"))

  # The uninvolved parent stays active
  active <- manifest$tabulateManifest(filter = "active")
  testthat::expect_true(any(active$label == "Chronic Kidney Disease"))
})

# Testing: syncManifest soft-deletes derived dependents when a parent file goes missing.
testthat::test_that("syncManifest cascades deletion of dependents of missing parents", {
  setup <- cm_test_seed_parent_with_union("mgmt-sync-cascade")
  manifest <- setup$manifest

  parent <- manifest$queryCohortsByLabel("Capr T2D", matchType = "exact")
  unlink(cm_test_resolve_path(manifest, parent$file_path[[1]]))

  out <- manifest$syncManifest(orphanAction = "remove")

  testthat::expect_true(any(out$action == "missing_flagged" & out$label == "Capr T2D"))
  testthat::expect_true(any(out$action == "cascade_deleted" & out$label == "Capr_T2D_or_CKD"))

  deleted <- manifest$tabulateManifest(filter = "deleted")
  testthat::expect_true(any(deleted$label == "Capr_T2D_or_CKD"))
})

# Testing: buildUnionCohort stopIfExists = FALSE updates the parent list in place.
testthat::test_that("buildUnionCohort stopIfExists FALSE updates parent list in place", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-upsert")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(
    manifest = manifest,
    paths = setup$paths,
    label = "All-Cause Death",
    fixture_name = "death.json"
  )

  before <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(length(jsonlite::fromJSON(before$depends_on[[1]])), 2)

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease", "All-Cause Death"),
    matchType = "exact"
  )
  returned_id <- manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Derived Cohorts",
    cohortEntries = parents,
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_equal(length(jsonlite::fromJSON(after$depends_on[[1]])), 3)
  testthat::expect_equal(after$status[[1]], "stale")
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  # The re-rendered SQL file matches the recorded hash
  disk_hash <- manifest_file_hash(cm_test_resolve_path(manifest, after$file_path[[1]]))
  testthat::expect_equal(after$hash[[1]], disk_hash)
})

# Testing: renaming a derived cohort does not change its definition file path.
testthat::test_that("buildUnionCohort preserves file path after label rename", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-label-rename")
  manifest <- setup$manifest

  before <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  before_path <- before$file_path[[1]]
  before_disk_path <- cm_test_resolve_path(manifest, before_path)
  before_hash <- before$hash[[1]]
  before_status <- before$status[[1]]

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  renamed_label <- "Capr_T2D_or_CKD_Renamed"
  manifest$updateCohortLabel(as.integer(before$id[[1]]), renamed_label)

  manifest$buildUnionCohort(
    label = renamed_label,
    category = "Derived Cohorts",
    cohortEntries = parents,
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, renamed_label)
  renamed_disk_path <- fs::path(fs::path_dir(before_disk_path), paste0(renamed_label, ".sql"))

  testthat::expect_equal(as.integer(after$id[[1]]), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before_path)
  testthat::expect_equal(after$hash[[1]], before_hash)
  testthat::expect_equal(after$status[[1]], before_status)
  testthat::expect_equal(
    after$hash[[1]],
    manifest_file_hash(before_disk_path)
  )
  testthat::expect_false(file.exists(renamed_disk_path))
})

# Testing: derived-cohort upsert replaces tags wholesale (cleared when none supplied).
testthat::test_that("buildUnionCohort stopIfExists FALSE without tags drops prior tags", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-upsert-notags")
  manifest <- setup$manifest

  union_row <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  manifest$updateCohortTags(as.integer(union_row$id[[1]]), list(revision = "v1"))

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Derived Cohorts",
    cohortEntries = parents,
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_true(is.na(after$tags[[1]]))
})

# Testing: build methods still error on duplicate labels by default.
testthat::test_that("buildUnionCohort errors on duplicate label by default", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-dup")
  manifest <- setup$manifest

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  testthat::expect_error(
    manifest$buildUnionCohort(
      label = "Capr_T2D_or_CKD",
      category = "Derived Cohorts",
      cohortEntries = parents
    ),
    regexp = "already in use"
  )
})

# Testing: derived upsert rejects a parent set that would create a dependency cycle.
testthat::test_that("derived upsert rejects parents that would create a cycle", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-cycle")
  manifest <- setup$manifest

  # Build a second union that depends on the first one
  parents_u2 <- manifest$queryCohortsByLabel(
    labels = c("Capr_T2D_or_CKD", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Union_of_Union",
    category = "Derived Cohorts",
    cohortEntries = parents_u2
  )

  # Updating the first union to depend on its own dependent must fail
  bad_parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Union_of_Union"),
    matchType = "exact"
  )
  testthat::expect_error(
    manifest$buildUnionCohort(
      label = "Capr_T2D_or_CKD",
      category = "Derived Cohorts",
      cohortEntries = bad_parents,
      stopIfExists = FALSE
    ),
    regexp = "cycle"
  )
})

# Testing: addDependentCustomCohort stopIfExists = FALSE updates dependent IDs and SQL in place.
testthat::test_that("addDependentCustomCohort stopIfExists FALSE updates deps and SQL in place", {
  setup <- cm_test_new_manifest("mgmt-depcustom-upsert")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])

  # Copy the fixture into the temp repo so edits never touch the checked-in file
  fixture <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent.sql")
  fs::file_copy(fixture, local_sql)

  manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = "Dep Custom",
    category = "Derived Cohorts",
    dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id)
  )
  before <- cm_test_get_manifest_row(manifest, "Dep Custom")
  before_path <- before$file_path[[1]]
  before_disk_path <- cm_test_resolve_path(manifest, before_path)
  testthat::expect_equal(
    jsonlite::fromJSON(before$depends_on[[1]]),
    c(ckd_id, t2d_id)
  )

  # Edit the SQL (append a comment) and swap the dependent IDs, then upsert
  writeLines(c(readLines(local_sql), "-- revised for upsert test"), local_sql)
  renamed_label <- "Dep Custom Renamed"
  manifest$updateCohortLabel(as.integer(before$id[[1]]), renamed_label)
  returned_id <- manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = renamed_label,
    category = "Derived Cohorts",
    dependentCohortIdList = list(inc_cohort_id = t2d_id, exc_cohort_id = ckd_id),
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, renamed_label)
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(
    jsonlite::fromJSON(after$depends_on[[1]]),
    c(t2d_id, ckd_id)
  )
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
  testthat::expect_equal(after$status[[1]], "stale")
  testthat::expect_equal(after$source_type[[1]], "sql")
  testthat::expect_equal(after$cohort_type[[1]], "custom_derived")
  testthat::expect_equal(after$file_path[[1]], before_path)
  testthat::expect_equal(
    after$hash[[1]],
    manifest_file_hash(before_disk_path)
  )
  testthat::expect_false(
    file.exists(fs::path(fs::path_dir(before_disk_path), "Dep_Custom_Renamed.sql"))
  )

  # The dependency rule carries the swapped parameter mapping
  rule <- jsonlite::fromJSON(after$dependency_rule[[1]])
  testthat::expect_equal(as.integer(rule$dependentCohortIdList$inc_cohort_id), t2d_id)
  testthat::expect_equal(as.integer(rule$dependentCohortIdList$exc_cohort_id), ckd_id)
})

# Testing: dependentCohortIdList entries accept vectors of IDs, stored in depends_on
# and baked comma-separated into the generated derived SQL file.
testthat::test_that("addDependentCustomCohort accepts vectors of dependent IDs", {
  setup <- cm_test_new_manifest("mgmt-depcustom-vector")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "All-Cause Death", fixture_name = "death.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])
  death_id <- as.integer(rows$id[rows$label == "All-Cause Death"][1])

  fixture <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent.sql")
  fs::file_copy(fixture, local_sql)

  dep_id <- manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = "Dep Vector",
    category = "Derived Cohorts",
    dependentCohortIdList = list(
      inc_cohort_id = ckd_id,
      exc_cohort_id = c(t2d_id, death_id)
    )
  )

  row <- cm_test_get_manifest_row(manifest, "Dep Vector")
  testthat::expect_equal(
    jsonlite::fromJSON(row$depends_on[[1]]),
    c(ckd_id, t2d_id, death_id)
  )

  # The dependent IDs are baked directly into the generated derived SQL file
  # (like the other derived cohort types) - the vector renders comma-separated
  # and the original @inc_cohort_id/@exc_cohort_id placeholders are gone.
  testthat::expect_true(grepl("inputs/cohorts/derived", row$file_path[[1]], fixed = TRUE))
  rendered_sql <- readr::read_file(cm_test_resolve_path(manifest, row$file_path[[1]]))
  testthat::expect_false(grepl("@inc_cohort_id", rendered_sql, fixed = TRUE))
  testthat::expect_false(grepl("@exc_cohort_id", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl(as.character(t2d_id), rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl(as.character(death_id), rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl(paste0(t2d_id, ",", death_id), rendered_sql, fixed = TRUE))

  # Connection/schema placeholders are left for generateCohorts() to fill in
  testthat::expect_true(grepl("@target_cohort_id", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl("@target_database_schema", rendered_sql, fixed = TRUE))
})

# Testing: dependentCohortIdList accepts manifest entries (data.frame/tibble
# with an id column), like the other dependent cohort builders, and renders
# their labels into a QC header comment on the generated derived SQL file.
testthat::test_that("addDependentCustomCohort accepts manifest entries and renders a QC header", {
  setup <- cm_test_new_manifest("mgmt-depcustom-entries")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "All-Cause Death", fixture_name = "death.json")

  ckd_entry <- manifest$queryCohortsByLabel("Chronic Kidney Disease")
  exclusion_entries <- manifest$queryCohortsByLabel(c("Type 2 Diabetes", "All-Cause Death"))
  t2d_id <- as.integer(exclusion_entries$id[exclusion_entries$label == "Type 2 Diabetes"][1])
  death_id <- as.integer(exclusion_entries$id[exclusion_entries$label == "All-Cause Death"][1])

  fixture <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent.sql")
  fs::file_copy(fixture, local_sql)

  manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = "Dep Entries",
    category = "Derived Cohorts",
    dependentCohortIdList = list(
      inc_cohort_id = ckd_entry,
      exc_cohort_id = exclusion_entries
    )
  )

  row <- cm_test_get_manifest_row(manifest, "Dep Entries")
  testthat::expect_equal(
    sort(jsonlite::fromJSON(row$depends_on[[1]])),
    sort(c(as.integer(ckd_entry$id[1]), t2d_id, death_id))
  )

  rendered_sql <- readr::read_file(cm_test_resolve_path(manifest, row$file_path[[1]]))
  testthat::expect_true(grepl("Dependent cohorts", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl("Chronic Kidney Disease", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl("Type 2 Diabetes", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl("All-Cause Death", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl(as.character(ckd_entry$id[1]), rendered_sql, fixed = TRUE))
})

# Testing: addDependentCustomCohort default stopIfExists = TRUE errors on duplicate labels.
testthat::test_that("addDependentCustomCohort errors on duplicate label by default", {
  setup <- cm_test_new_manifest("mgmt-depcustom-dup")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])

  fixture <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent.sql")
  fs::file_copy(fixture, local_sql)

  manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = "Dep Custom",
    category = "Derived Cohorts",
    dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id)
  )

  testthat::expect_error(
    manifest$addDependentCustomCohort(
      filePath = local_sql,
      label = "Dep Custom",
      category = "Derived Cohorts",
      dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id)
    ),
    regexp = "already in use"
  )
})

# Testing: sqlParameters render arbitrary (non cohort-ID) values into the
# generated derived SQL file alongside dependentCohortIdList.
testthat::test_that("addDependentCustomCohort renders sqlParameters into the generated file", {
  setup <- cm_test_new_manifest("mgmt-depcustom-sqlparams")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])

  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent_params.sql")
  writeLines(c(
    "DELETE FROM @target_database_schema.@target_cohort_table",
    "WHERE cohort_definition_id = @target_cohort_id;",
    "",
    "INSERT INTO @target_database_schema.@target_cohort_table",
    "  (cohort_definition_id, subject_id, cohort_start_date, cohort_end_date)",
    "SELECT",
    "  @target_cohort_id,",
    "  i.subject_id,",
    "  i.cohort_start_date,",
    "  DATEADD(day, @min_days, i.cohort_start_date)",
    "FROM @target_database_schema.@target_cohort_table i",
    "WHERE i.cohort_definition_id = @inc_cohort_id",
    "  AND i.cohort_definition_id != @exc_cohort_id;"
  ), local_sql)

  manifest$addDependentCustomCohort(
    filePath = local_sql,
    label = "Dep Params",
    category = "Derived Cohorts",
    dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id),
    sqlParameters = list(min_days = 30L)
  )

  row <- cm_test_get_manifest_row(manifest, "Dep Params")
  rendered_sql <- readr::read_file(cm_test_resolve_path(manifest, row$file_path[[1]]))
  testthat::expect_true(grepl("DATEADD(day, 30,", rendered_sql, fixed = TRUE))
  testthat::expect_false(grepl("@min_days", rendered_sql, fixed = TRUE))
  testthat::expect_false(grepl("@inc_cohort_id", rendered_sql, fixed = TRUE))
  testthat::expect_true(grepl(as.character(ckd_id), rendered_sql, fixed = TRUE))

  rule <- jsonlite::fromJSON(row$dependency_rule[[1]])
  testthat::expect_equal(as.integer(rule$sqlParameters$min_days), 30L)
})

# Testing: sqlParameters cannot collide with dependentCohortIdList names or
# reserved (connection/schema) SqlRender parameter names.
testthat::test_that("addDependentCustomCohort errors on sqlParameters name collisions", {
  setup <- cm_test_new_manifest("mgmt-depcustom-sqlparams-collision")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])

  fixture <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  local_sql <- fs::path(setup$paths$sql_dir, "my_custom_dependent.sql")
  fs::file_copy(fixture, local_sql)

  testthat::expect_error(
    manifest$addDependentCustomCohort(
      filePath = local_sql,
      label = "Dep Collide",
      category = "Derived Cohorts",
      dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id),
      sqlParameters = list(inc_cohort_id = 5L)
    ),
    regexp = "cannot share parameter name"
  )

  testthat::expect_error(
    manifest$addDependentCustomCohort(
      filePath = local_sql,
      label = "Dep Reserved",
      category = "Derived Cohorts",
      dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id),
      sqlParameters = list(target_cohort_id = 5L)
    ),
    regexp = "reserved SqlRender parameter"
  )
})

# Testing: topological_sort distinguishes dangling parent references from genuine cycles.
testthat::test_that("topological_sort reports dangling and circular dependencies distinctly", {
  testthat::expect_error(
    topological_sort(list("2" = 1L)),
    regexp = "missing/deleted"
  )

  testthat::expect_error(
    topological_sort(list("1" = 2L, "2" = 1L)),
    regexp = "circular"
  )
})

# Testing: addCaprCohort with stopIfExists = FALSE upserts the existing cohort in place.
testthat::test_that("addCaprCohort stopIfExists FALSE updates existing cohort", {
  setup <- cm_test_new_manifest("mgmt-add-capr-upsert")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")
  before <- cm_test_get_manifest_row(manifest, "Capr T2D")

  revised <- cm_test_make_minimal_capr_cohort(prior_days = 365L)
  returned_id <- manifest$addCaprCohort(
    caprCohort = revised,
    label = "Capr T2D",
    category = "Comparator",
    tags = list(source = "capr", revision = "v2"),
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr T2D")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
  testthat::expect_equal(after$category[[1]], "Comparator")
  testthat::expect_equal(after$source_type[[1]], "capr")
  testthat::expect_true(grepl("revision", after$tags[[1]]))
})

# Testing: addCaprCohort stopIfExists = FALSE with no tags clears prior tags.
testthat::test_that("addCaprCohort stopIfExists FALSE without tags drops prior tags", {
  setup <- cm_test_new_manifest("mgmt-add-capr-upsert-notags")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target",
                          tags = list(source = "capr", revision = "v1"))

  revised <- cm_test_make_minimal_capr_cohort(prior_days = 365L)
  manifest$addCaprCohort(
    caprCohort = revised,
    label = "Capr T2D",
    category = "Target",
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr T2D")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_true(is.na(after$tags[[1]]))
})

# Testing: addSqlCohort with stopIfExists = FALSE upserts the existing cohort in place.
testthat::test_that("addSqlCohort stopIfExists FALSE updates existing cohort in place", {
  setup <- cm_test_new_manifest("mgmt-add-sql-upsert")
  manifest <- setup$manifest

  cm_test_add_sql_cohort(manifest, setup$paths, label = "Custom SQL Cohort",
                         category = "Target", tags = list(revision = "v1"))
  before <- cm_test_get_manifest_row(manifest, "Custom SQL Cohort")

  # Revised SQL registered from a new file path
  revised_sql <- fs::path(setup$paths$sql_dir, "my_custom_cohort_v2.sql")
  writeLines(c(readr::read_file(cm_test_resolve_path(manifest, before$file_path[[1]])), "-- revised"), revised_sql)
  returned_id <- manifest$addSqlCohort(
    filePath = revised_sql,
    label = "Custom SQL Cohort",
    category = "Comparator",
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Custom SQL Cohort")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  # The upsert restages over the file already registered to this row rather than
  # moving the row to the caller's path: the label fixes the filename at first
  # registration only, so re-sourcing a definition never orphans the old file
  # (and never churns file_path, which getManifestHash() deliberately excludes).
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])

  # ...and the registered file now holds the revised definition.
  registered <- cm_test_resolve_path(manifest, after$file_path[[1]])
  testthat::expect_match(readr::read_file(registered), "-- revised")

  testthat::expect_equal(after$category[[1]], "Comparator")
  testthat::expect_true(is.na(after$tags[[1]]))
})

# Testing: addSqlCohort upsert refuses to overwrite a non-custom cohort.
testthat::test_that("addSqlCohort stopIfExists FALSE rejects non-custom targets", {
  setup <- cm_test_new_manifest("mgmt-add-sql-upsert-guard")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Circe Cohort", fixture_name = "ckd.json")
  sql_path <- cm_test_sql_fixture_path()

  testthat::expect_error(
    manifest$addSqlCohort(
      filePath = sql_path,
      label = "Circe Cohort",
      category = "Target",
      stopIfExists = FALSE
    ),
    regexp = "custom"
  )
})

# Purpose: Build a fake ATLAS connection returning fixed expression JSON keyed by atlasId.
cm_test_fake_atlas_connection <- function(expressions) {
  list(
    getCohortDefinition = function(cohortId) {
      list(
        expression = expressions[[as.character(cohortId)]],
        saveName = paste0("atlas_cohort_", cohortId)
      )
    }
  )
}

# Purpose: Read the two CIRCE fixtures used as fake ATLAS payloads (must be valid
# CIRCE JSON because CohortDef validates via CirceR); skip if missing.
cm_test_atlas_fixture_jsons <- function() {
  v1_path <- testthat::test_path("test_files", "ckd.json")
  v2_path <- testthat::test_path("test_files", "t2d.json")
  testthat::skip_if_not(fs::file_exists(v1_path) && fs::file_exists(v2_path),
                        message = "Missing CIRCE test fixtures")
  list(v1 = readr::read_file(v1_path), v2 = readr::read_file(v2_path))
}

# Testing: importAtlasCohorts errors when load rows are already registered (default stopIfExists = TRUE).
testthat::test_that("importAtlasCohorts errors on already-registered rows", {
  setup <- cm_test_new_manifest("mgmt-atlas-import-dup")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  load_df <- data.frame(atlasId = 100L, label = "Atlas Cohort", category = "Target")
  conn_v1 <- cm_test_fake_atlas_connection(list("100" = jsons$v1))

  imported <- manifest$importAtlasCohorts(cohortsLoad = load_df, atlasConnection = conn_v1)
  imported_row <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(nrow(imported_row), 1)
  testthat::expect_false(is.na(imported$id[[1]]))
  testthat::expect_equal(imported$id[[1]], imported_row$id[[1]])

  # Re-importing the same load file fails fast, and nothing is changed
  before <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_error(
    manifest$importAtlasCohorts(cohortsLoad = load_df, atlasConnection = conn_v1),
    regexp = "already registered"
  )
  after <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])

  # A new atlasId with a colliding label also fails fast
  collide_df <- data.frame(atlasId = 200L, label = "Atlas Cohort", category = "Target")
  conn_both <- cm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))
  testthat::expect_error(
    manifest$importAtlasCohorts(cohortsLoad = collide_df, atlasConnection = conn_both),
    regexp = "already in use"
  )
})

# Testing: importAtlasCohorts stopIfExists = FALSE updates already-registered rows in place
# instead of erroring, supporting re-running the same load file while iterating.
testthat::test_that("importAtlasCohorts stopIfExists FALSE updates existing rows in place", {
  setup <- cm_test_new_manifest("mgmt-atlas-import-upsert")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  load_df <- data.frame(atlasId = 100L, label = "Atlas Cohort", category = "Target")
  conn_v1 <- cm_test_fake_atlas_connection(list("100" = jsons$v1))
  manifest$importAtlasCohorts(cohortsLoad = load_df, atlasConnection = conn_v1)
  before <- cm_test_get_manifest_row(manifest, "Atlas Cohort")

  # Re-running with stopIfExists = FALSE and a changed definition updates in place
  conn_v2 <- cm_test_fake_atlas_connection(list("100" = jsons$v2))
  manifest$importAtlasCohorts(cohortsLoad = load_df, atlasConnection = conn_v2, stopIfExists = FALSE)
  after <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  # A mix of a new row and an already-registered row processes both
  mixed_df <- data.frame(
    atlasId = c(100L, 200L),
    label = c("Atlas Cohort", "Second Atlas Cohort"),
    category = c("Target", "Target")
  )
  conn_both <- cm_test_fake_atlas_connection(list("100" = jsons$v2, "200" = jsons$v2))
  imported_mixed <- manifest$importAtlasCohorts(cohortsLoad = mixed_df, atlasConnection = conn_both, stopIfExists = FALSE)
  second_row <- cm_test_get_manifest_row(manifest, "Second Atlas Cohort")
  testthat::expect_equal(nrow(second_row), 1)
  testthat::expect_equal(
    imported_mixed$id[imported_mixed$label == "Second Atlas Cohort"],
    second_row$id[[1]]
  )
})

# Testing: addAtlasCohort stopIfExists = FALSE refreshes a single cohort from ATLAS in place.
testthat::test_that("addAtlasCohort stopIfExists FALSE updates from ATLAS in place", {
  setup <- cm_test_new_manifest("mgmt-atlas-add-upsert")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  conn_v1 <- cm_test_fake_atlas_connection(list("100" = jsons$v1))
  manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Target",
                          atlasConnection = conn_v1)
  before <- cm_test_get_manifest_row(manifest, "Atlas Cohort")

  # Unchanged definition is a no-op — including on disk, so re-running an input
  # builder script leaves no uncommitted change for the pipeline's clean-worktree
  # pre-flight check to trip over (issue #84)
  stamp <- cm_test_stamp_updated_at(manifest)
  db_before <- unname(tools::md5sum(manifest$getDbPath()))

  manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Target",
                          atlasConnection = conn_v1, stopIfExists = FALSE)
  unchanged <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(unchanged$hash[[1]], before$hash[[1]])
  testthat::expect_equal(unchanged$updated_at[[1]], stamp)
  testthat::expect_equal(unname(tools::md5sum(manifest$getDbPath())), db_before)

  # Changed definition updates in place, keeping ID and file path
  conn_v2 <- cm_test_fake_atlas_connection(list("100" = jsons$v2))
  returned_id <- manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Comparator",
                                         atlasConnection = conn_v2, stopIfExists = FALSE)
  after <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
  testthat::expect_equal(after$category[[1]], "Comparator")
  testthat::expect_equal(after$source_type[[1]], "atlas")
  testthat::expect_false(grepl("route", after$tags[[1]]))

  # Default still errors on duplicate label
  testthat::expect_error(
    manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Target",
                            atlasConnection = conn_v2),
    regexp = "already in use"
  )
})

# Testing: upsert identity guards catch accidental label collisions across routes and types.
testthat::test_that("upsert guards reject accidental label collisions", {
  setup <- cm_test_new_manifest("mgmt-collision-guards")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  conn_atlas <- cm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))
  manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Target",
                          atlasConnection = conn_atlas)
  before <- cm_test_get_manifest_row(manifest, "Atlas Cohort")

  # Different atlasId under an existing label: rejected, nothing changed
  testthat::expect_error(
    manifest$addAtlasCohort(atlasId = 200L, label = "Atlas Cohort", category = "Target",
                            atlasConnection = conn_atlas, stopIfExists = FALSE),
    regexp = "registered as ATLAS id"
  )
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Atlas Cohort")$hash[[1]], before$hash[[1]])

  # Same atlasId under a new label: rejected as a duplicate import
  testthat::expect_error(
    manifest$addAtlasCohort(atlasId = 100L, label = "Different Name", category = "Target",
                            atlasConnection = conn_atlas),
    regexp = "already registered"
  )

  # Capr update targeting an ATLAS-registered cohort: rejected
  capr_cohort <- cm_test_make_minimal_capr_cohort()
  testthat::expect_error(
    manifest$updateCaprCohort(capr_cohort, label = "Atlas Cohort"),
    regexp = "not registered via Capr"
  )
})

# Testing: derived upsert rejects a build under an existing label of a different cohort type.
testthat::test_that("derived upsert rejects cohort type change", {
  setup <- cm_test_seed_parent_with_union("mgmt-type-guard")
  manifest <- setup$manifest

  population <- manifest$queryCohortsByLabel("Capr T2D", matchType = "exact")
  exclude <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")

  testthat::expect_error(
    manifest$buildComplementCohort(
      label = "Capr_T2D_or_CKD",
      category = "Derived Cohorts",
      populationCohortEntry = population,
      excludeCohortEntries = exclude,
      stopIfExists = FALSE
    ),
    regexp = "this builder creates"
  )
})

# Testing: updateAtlasCohorts syncs changed remote definitions (the always-run template step).
testthat::test_that("updateAtlasCohorts syncs changed definitions in place", {
  setup <- cm_test_new_manifest("mgmt-atlas-sync")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  conn_v1 <- cm_test_fake_atlas_connection(list("100" = jsons$v1))
  manifest$addAtlasCohort(atlasId = 100L, label = "Atlas Cohort", category = "Target",
                          atlasConnection = conn_v1)
  before <- cm_test_get_manifest_row(manifest, "Atlas Cohort")

  # Remote unchanged: nothing happens
  manifest$updateAtlasCohorts(conn_v1)
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Atlas Cohort")$hash[[1]], before$hash[[1]])

  # Remote changed: definition updated in place
  conn_v2 <- cm_test_fake_atlas_connection(list("100" = jsons$v2))
  manifest$updateAtlasCohorts(conn_v2)
  after <- cm_test_get_manifest_row(manifest, "Atlas Cohort")
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
})

# Testing: writing the metadata a cohort already holds must not bump updated_at
# or rewrite the sqlite file.
testthat::test_that("re-applying identical cohort metadata does not rewrite the sqlite file", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-noop-metadata")
  manifest <- setup$manifest
  db_path <- manifest$getDbPath()

  row <- cm_test_get_manifest_row(manifest, "Chronic Kidney Disease")
  cohort_id <- as.integer(row$id[[1]])
  stored_tags <- jsonlite::fromJSON(row$tags[[1]], simplifyVector = FALSE)

  stamp <- cm_test_stamp_updated_at(manifest)
  before <- unname(tools::md5sum(db_path))

  manifest$updateCohortLabel(cohort_id, row$label[[1]])
  manifest$updateCohortCategory(cohort_id, row$category[[1]])
  manifest$updateCohortTags(cohort_id, stored_tags)

  testthat::expect_equal(
    cm_test_get_manifest_row(manifest, "Chronic Kidney Disease")$updated_at[[1]],
    stamp
  )
  testthat::expect_equal(unname(tools::md5sum(db_path)), before)

  # A real metadata change is still written through
  manifest$updateCohortCategory(cohort_id, "Renal Target")
  after <- cm_test_get_manifest_row(manifest, "Chronic Kidney Disease")
  testthat::expect_equal(after$category[[1]], "Renal Target")
  testthat::expect_false(identical(after$updated_at[[1]], stamp))
})

# Testing: addCaprCohort default stopIfExists = TRUE still errors on duplicate labels.
testthat::test_that("addCaprCohort errors on duplicate label by default", {
  setup <- cm_test_new_manifest("mgmt-add-capr-dup")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")

  same <- cm_test_make_minimal_capr_cohort()
  testthat::expect_error(
    manifest$addCaprCohort(same, label = "Capr T2D", category = "Target"),
    regexp = "already in use"
  )
})

# Testing: re-registering an unchanged derived definition must not mark it stale.
# This is the issue #74 report — an accidental re-run of addDependentCustomCohort()
# flipped the cohort (and everything downstream) to stale, dropping it out of the
# active manifest and out of query results.
testthat::test_that("addDependentCustomCohort re-run with identical args keeps cohort active", {
  setup <- cm_test_new_manifest("mgmt-depcustom-rerun")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  rows <- manifest$tabulateManifest(filter = "active")
  ckd_id <- as.integer(rows$id[rows$label == "Chronic Kidney Disease"][1])
  t2d_id <- as.integer(rows$id[rows$label == "Type 2 Diabetes"][1])

  dep_sql <- cm_test_sql_fixture_path("my_custom_dependent.sql")
  register <- function(...) {
    manifest$addDependentCustomCohort(
      filePath = dep_sql,
      label = "Dep Custom",
      category = "Derived Cohorts",
      dependentCohortIdList = list(inc_cohort_id = ckd_id, exc_cohort_id = t2d_id),
      tags = list(owner = "epi_team"),
      ...
    )
  }

  dep_id <- as.integer(register())

  # A downstream dependent must not be dragged stale by a no-op re-run either
  downstream_parents <- manifest$queryCohortsByLabel(
    labels = c("Dep Custom", "Type 2 Diabetes"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Downstream_Union",
    category = "Derived Cohorts",
    cohortEntries = downstream_parents
  )

  # A no-op re-run must also leave the manifest file byte-identical, so the
  # pipeline's clean-worktree pre-flight check still passes (issue #84)
  stamp <- cm_test_stamp_updated_at(manifest)
  db_before <- unname(tools::md5sum(manifest$getDbPath()))

  returned_id <- as.integer(register(stopIfExists = FALSE))

  after <- cm_test_get_manifest_row(manifest, "Dep Custom")
  testthat::expect_equal(returned_id, dep_id)
  testthat::expect_equal(after$status[[1]], "active")
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Downstream_Union")$status[[1]], "active")
  testthat::expect_equal(after$updated_at[[1]], stamp)
  testthat::expect_equal(unname(tools::md5sum(manifest$getDbPath())), db_before)

  # Still visible in the active manifest and to label queries
  active <- manifest$tabulateManifest(filter = "active")
  testthat::expect_true("Dep Custom" %in% active$label)
  testthat::expect_equal(
    as.integer(manifest$queryCohortsByLabel("Dep Custom", matchType = "exact")$id[[1]]),
    dep_id
  )
})

# Testing: a metadata-only re-registration updates the metadata without forcing
# regeneration of the cohort or its dependents.
testthat::test_that("derived upsert with metadata-only change leaves status active", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-metadata-only")
  manifest <- setup$manifest

  before <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(before$status[[1]], "active")

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Recategorized",
    cohortEntries = parents,
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(after$category[[1]], "Recategorized")
  testthat::expect_equal(after$status[[1]], "active")
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])
})

# Testing: an already-stale cohort stays stale when re-registered unchanged —
# the no-op path must not silently clear a pending regeneration.
testthat::test_that("derived upsert with identical definition preserves existing stale status", {
  setup <- cm_test_seed_parent_with_union("mgmt-union-stale-preserved")
  manifest <- setup$manifest

  union_row <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = 'stale' WHERE id = ?",
    list(as.integer(union_row$id[[1]]))
  )
  DBI::dbDisconnect(conn)

  parents <- manifest$queryCohortsByLabel(
    labels = c("Capr T2D", "Chronic Kidney Disease"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Capr_T2D_or_CKD",
    category = "Derived Cohorts",
    cohortEntries = parents,
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  testthat::expect_equal(after$status[[1]], "stale")
})

# Testing: a real definition change still marks the cohort and its dependents
# stale — the no-op guard must not disable staleness cascading altogether.
testthat::test_that("derived upsert with changed parents still marks stale and cascades", {
  setup <- cm_test_new_manifest("mgmt-union-def-changed")
  manifest <- setup$manifest

  cm_test_add_circe_cohort(manifest, setup$paths, label = "Chronic Kidney Disease", fixture_name = "ckd.json")
  cm_test_add_circe_cohort(manifest, setup$paths, label = "Type 2 Diabetes", fixture_name = "t2d.json")
  cm_test_add_capr_cohort(manifest, label = "Capr T2D", category = "Target")

  two_parents <- manifest$queryCohortsByLabel(
    labels = c("Chronic Kidney Disease", "Type 2 Diabetes"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Union_Target",
    category = "Derived Cohorts",
    cohortEntries = two_parents
  )

  downstream <- manifest$queryCohortsByLabel(
    labels = c("Union_Target", "Capr T2D"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Downstream_Union",
    category = "Derived Cohorts",
    cohortEntries = downstream
  )
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Downstream_Union")$status[[1]], "active")

  # Swap one parent out: a genuine definition change
  new_parents <- manifest$queryCohortsByLabel(
    labels = c("Chronic Kidney Disease", "Capr T2D"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "Union_Target",
    category = "Derived Cohorts",
    cohortEntries = new_parents,
    stopIfExists = FALSE
  )

  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Union_Target")$status[[1]], "stale")
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Downstream_Union")$status[[1]], "stale")
})

# Testing: a stale cohort is still a valid parent for new derived cohorts, and
# still owns its label — the validators must treat it as registered.
testthat::test_that("stale cohorts remain valid parents and keep their label", {
  setup <- cm_test_seed_parent_with_union("mgmt-stale-parent")
  manifest <- setup$manifest

  union_row <- cm_test_get_manifest_row(manifest, "Capr_T2D_or_CKD")
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = 'stale' WHERE id = ?",
    list(as.integer(union_row$id[[1]]))
  )
  DBI::dbDisconnect(conn)

  # The label is still taken
  testthat::expect_error(
    manifest$buildUnionCohort(
      label = "Capr_T2D_or_CKD",
      category = "Derived Cohorts",
      cohortEntries = manifest$queryCohortsByLabel(
        labels = c("Capr T2D", "Chronic Kidney Disease"),
        matchType = "exact"
      )
    ),
    regexp = "already in use"
  )

  # And it can still be built on
  new_parents <- manifest$queryCohortsByLabel(
    labels = c("Capr_T2D_or_CKD", "Capr T2D"),
    matchType = "exact"
  )
  testthat::expect_equal(nrow(new_parents), 2L)
  manifest$buildUnionCohort(
    label = "Built_On_Stale",
    category = "Derived Cohorts",
    cohortEntries = new_parents
  )
  testthat::expect_equal(cm_test_get_manifest_row(manifest, "Built_On_Stale")$status[[1]], "active")
})

# ── Path portability: normalization + sync hash semantics ─────────────────────

# --- #159: legacy stored paths are migrated on open, not resolved on read ----
#
# Path resolution used to try several conventions and let whichever one existed
# on disk win, which made a stored value's meaning depend on the filesystem at
# read time. Now a stored path is repo-root-relative by construction and the
# v0 -> v1 migration rewrites legacy rows once, when the manifest is opened.
# `normalizeCohortManifestPaths()` is gone; these replace its tests.

# Purpose: make a manifest look like one written before #159 — legacy stored
# paths and a schema stamp below v1, so opening it runs the path migration.
cm_test_make_pre_v1 <- function(manifest, version = 0L) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(
    conn,
    "UPDATE picard_meta SET value = ? WHERE key = 'picard_manifest_version'",
    list(as.character(version))
  )
  return(invisible(NULL))
}

testthat::test_that("opening a pre-v1 manifest rewrites legacy paths and preserves hashes", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-migrate-paths")
  manifest <- setup$manifest
  root <- manifest$getProjectRoot()

  before <- cm_test_all_rows(manifest)
  circe_id <- before$id[before$cohort_type == "circe"][1]
  sql_id   <- before$id[before$cohort_type == "custom"][1]

  # legacy: manifest-folder-relative and absolute
  cm_test_set_stored_path(
    manifest, circe_id,
    sub("^inputs/cohorts/", "", before$file_path[before$id == circe_id])
  )
  cm_test_set_stored_path(
    manifest, sql_id,
    fs::path(root, before$file_path[before$id == sql_id])
  )
  cm_test_stamp_updated_at(manifest, "2000-01-01 00:00:00")
  cm_test_make_pre_v1(manifest)

  reopened <- suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))

  after <- cm_test_all_rows(reopened)
  # every stored path is now repo-root-relative and resolvable
  testthat::expect_true(all(!fs::is_absolute_path(after$file_path)))
  # ... and genuinely inside the repo. A `../..` chain climbing out of the root
  # satisfies "not absolute" while still violating the invariant, and on Windows
  # rejoining one to the root breaches the 260-character PATH_MAX.
  testthat::expect_false(any(grepl("..", after$file_path, fixed = TRUE)))
  testthat::expect_true(all(fs::file_exists(fs::path(root, after$file_path))))
  # every row loaded as a CohortDef
  testthat::expect_equal(length(reopened$getManifest()), nrow(after))
  # content hashes and change-detection timestamps untouched: a path is not a
  # definition, so normalizing one must not look like an edit
  testthat::expect_equal(after$hash, before$hash)
  testthat::expect_true(all(after$updated_at == "2000-01-01 00:00:00"))
})

testthat::test_that("the path migration runs once and the next open is a pure read", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-migrate-once")
  manifest <- setup$manifest
  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]

  cm_test_set_stored_path(
    manifest, circe_id,
    sub("^inputs/cohorts/", "", rows$file_path[rows$id == circe_id])
  )
  cm_test_make_pre_v1(manifest)

  suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))
  first <- cm_test_all_rows(manifest)$file_path
  sqlite_after_first <- digest::digest(file = manifest$getDbPath(), algo = "sha256")

  suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))

  testthat::expect_identical(cm_test_all_rows(manifest)$file_path, first)
  testthat::expect_identical(
    digest::digest(file = manifest$getDbPath(), algo = "sha256"),
    sqlite_after_first
  )
})

testthat::test_that("the path migration leaves a row whose file is missing alone", {
  # A broken row is already broken. Aborting the migration over one would make
  # the manifest unopenable, which is the opposite of the migration's purpose;
  # syncManifest() is the channel that reports it.
  setup <- cm_test_seed_manifest_for_queries("mgmt-migrate-broken")
  manifest <- setup$manifest
  rows <- cm_test_all_rows(manifest)
  broken_id <- rows$id[rows$cohort_type == "circe"][1]

  cm_test_set_stored_path(manifest, broken_id, "inputs/cohorts/json/gone.json")
  cm_test_make_pre_v1(manifest)

  reopened <- suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))

  testthat::expect_equal(
    cm_test_all_rows(reopened)$file_path[cm_test_all_rows(reopened)$id == broken_id],
    "inputs/cohorts/json/gone.json"
  )
})


# Testing: syncManifest does not report hash_updated when only the stored path
# convention differs from the current one (step 7).
testthat::test_that("syncManifest ignores a path-convention-only difference", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-sync-pathonly")
  manifest <- setup$manifest

  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]
  original_hash <- rows$hash[rows$id == circe_id]

  # rewrite to manifest-folder-relative, then sync from an unrelated directory
  cm_test_set_stored_path(manifest, circe_id, sub("^inputs/cohorts/", "", rows$file_path[rows$id == circe_id]))

  withr::with_dir(withr::local_tempdir(), {
    reopened <- CohortManifest$new(dbPath = manifest$getDbPath())
    out <- reopened$syncManifest(orphanAction = "remove")
    testthat::expect_false("hash_updated" %in% out$action[out$id == circe_id])
  })

  testthat::expect_equal(
    cm_test_all_rows(manifest)$hash[cm_test_all_rows(manifest)$id == circe_id],
    original_hash
  )
})

# Testing: a real content change still surfaces as hash_updated (step 7).
testthat::test_that("syncManifest still reports hash_updated on a real content change", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-sync-realchange")
  manifest <- setup$manifest
  root <- manifest$getProjectRoot()

  rows <- cm_test_all_rows(manifest)
  circe_id <- rows$id[rows$cohort_type == "circe"][1]
  disk_path <- fs::path(root, rows$file_path[rows$id == circe_id])
  cat("\n// touched\n", file = disk_path, append = TRUE)

  out <- manifest$syncManifest(orphanAction = "remove")
  testthat::expect_true("hash_updated" %in% out$action[out$id == circe_id])
})

# Testing: syncing ATLAS cohorts is a no-op, not an error, when none are registered.
testthat::test_that("updateAtlasCohorts returns NULL when no ATLAS cohorts are registered", {
  setup <- cm_test_new_manifest("cohortmanifest-atlas-empty")

  res <- testthat::expect_no_error(suppressMessages(
    setup$manifest$updateAtlasCohorts(atlasConnection = list())
  ))
  testthat::expect_null(res)
})

# Testing: a failed ATLAS fetch stops the sync instead of skipping the cohort.
testthat::test_that("checkAtlasCohorts and updateAtlasCohorts abort when a fetch fails", {
  setup <- cm_test_new_manifest("mgmt-atlas-fetch-fail")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  manifest$importAtlasCohorts(
    cohortsLoad = data.frame(atlasId = 100L, label = "Atlas Cohort", category = "Target"),
    atlasConnection = cm_test_fake_atlas_connection(list("100" = jsons$v1))
  )
  failing_conn <- list(getCohortDefinition = function(cohortId) stop("ATLAS unreachable"))

  for (method in c("checkAtlasCohorts", "updateAtlasCohorts")) {
    err <- testthat::expect_error(
      suppressMessages(manifest[[method]](atlasConnection = failing_conn)),
      regexp = "Failed to fetch ATLAS cohort 100 (Atlas Cohort)",
      fixed = TRUE
    )
    testthat::expect_match(conditionMessage(err$parent), "ATLAS unreachable")
  }
})

# Testing: stopOnError = FALSE skips cohorts whose fetch fails, with a warning.
testthat::test_that("checkAtlasCohorts and updateAtlasCohorts skip failed fetches when stopOnError = FALSE", {
  setup <- cm_test_new_manifest("mgmt-atlas-fetch-skip")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  manifest$importAtlasCohorts(
    cohortsLoad = data.frame(atlasId = c(100L, 200L), label = c("Atlas A", "Atlas B"), category = "Target"),
    atlasConnection = cm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))
  )
  partial_conn <- list(getCohortDefinition = function(cohortId) {
    if (cohortId == 100L) stop("ATLAS unreachable")
    list(expression = jsons$v2, saveName = "atlas_cohort_200")
  })

  testthat::expect_warning(
    suppressMessages(capture.output(
      res <- manifest$checkAtlasCohorts(atlasConnection = partial_conn, stopOnError = FALSE)
    )),
    regexp = "Failed to fetch ATLAS cohort 100"
  )
  testthat::expect_equal(res$atlasId, 200L)
  testthat::expect_warning(
    suppressMessages(capture.output(
      manifest$updateAtlasCohorts(atlasConnection = partial_conn, stopOnError = FALSE)
    )),
    regexp = "Failed to fetch ATLAS cohort 100"
  )
})

# --- #121: relabelling an ATLAS-sourced asset on re-import ---------------------

# Testing: an ATLAS cohort whose label changed is updated in place under the new
# label instead of aborting. Before this, the label lookup missed, execution fell
# to the atlasId duplicate guard, and the abort told the caller to re-run with
# the *old* label — so a rename was impossible.
testthat::test_that("addAtlasCohort relabels a registered ATLAS cohort when stopIfExists = FALSE", {
  setup <- cm_test_new_manifest("atlas-rename-cohort")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasCohort(
    atlasId = 100L, label = "Old Label", category = "Target", atlasConnection = conn
  ))
  before <- manifest$tabulateManifest(filter = "active")
  testthat::expect_equal(nrow(before), 1L)

  suppressMessages(manifest$addAtlasCohort(
    atlasId = 100L, label = "New Label", category = "Target",
    atlasConnection = conn, stopIfExists = FALSE
  ))

  after <- manifest$tabulateManifest(filter = "active")
  # relabelled in place: same row, same id, same file — not a second registration
  testthat::expect_equal(nrow(after), 1L)
  testthat::expect_equal(as.integer(after$id[1]), as.integer(before$id[1]))
  testthat::expect_equal(after$label[1], "New Label")
  testthat::expect_equal(after$file_path[1], before$file_path[1])
})

# Testing: with stopIfExists = TRUE the duplicate guard still refuses, and its
# advice now names a route that actually works.
testthat::test_that("addAtlasCohort still refuses a relabelled re-import when stopIfExists = TRUE", {
  setup <- cm_test_new_manifest("atlas-rename-cohort-guard")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasCohort(
    atlasId = 100L, label = "Old Label", category = "Target", atlasConnection = conn
  ))

  err <- tryCatch(
    suppressMessages(manifest$addAtlasCohort(
      atlasId = 100L, label = "New Label", category = "Target", atlasConnection = conn
    )),
    error = function(e) conditionMessage(e)
  )

  testthat::expect_match(err, "already registered as cohort 1", fixed = TRUE)
  testthat::expect_match(err, "stopIfExists = FALSE", fixed = TRUE)
  # the old advice pointed at updateAtlasCohorts(), which never writes a label
  testthat::expect_match(err, "never changes a label", fixed = TRUE)
  testthat::expect_equal(nrow(manifest$tabulateManifest(filter = "active")), 1L)
})

# Testing: a rename must not hijack a different cohort. When the new label is
# already taken by another row, the identity guard refuses — the atlasId of the
# row the label resolves to does not match the one passed.
testthat::test_that("addAtlasCohort refuses to relabel onto a label another cohort owns", {
  setup <- cm_test_new_manifest("atlas-rename-cohort-collide")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))

  suppressMessages(manifest$addAtlasCohort(
    atlasId = 100L, label = "Cohort A", category = "Target", atlasConnection = conn
  ))
  suppressMessages(manifest$addAtlasCohort(
    atlasId = 200L, label = "Cohort B", category = "Target", atlasConnection = conn
  ))

  testthat::expect_error(
    suppressMessages(manifest$addAtlasCohort(
      atlasId = 100L, label = "Cohort B", category = "Target",
      atlasConnection = conn, stopIfExists = FALSE
    )),
    regexp = "registered as ATLAS id"
  )

  rows <- manifest$tabulateManifest(filter = "active")
  testthat::expect_equal(sort(rows$label), c("Cohort A", "Cohort B"))
})

# Testing: private-layer hardening (#167) — parameter binding in
# validate_parent_cohorts_exist() and tag queries, early return on empty
# load_manifest_from_db(), and transactional ID allocation in insert_cohort().
testthat::test_that("validate_parent_cohorts_exist binds parameters for long and non-contiguous IDs", {
  setup <- cm_test_new_manifest("mgmt-validate-parents-bound")
  manifest <- setup$manifest
  priv <- manifest$.__enclos_env__$private

  # Insert 60 cohorts directly so we can test a long vector and non-contiguous IDs
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  for (i in seq_len(60L)) {
    DBI::dbExecute(
      conn,
      "INSERT INTO cohort_manifest (id, label, category, tags, file_path, hash, source_type, cohort_type, status)
       VALUES (?, ?, 'Target', NULL, ?, ?, 'custom', 'custom', 'active')",
      list(i, paste0("Cohort_", i), paste0("inputs/cohorts/sql/c_", i, ".sql"), paste0("hash_", i))
    )
  }

  seen_calls <- list()
  real_get_query <- DBI::dbGetQuery
  testthat::with_mocked_bindings(
    dbGetQuery = function(conn, statement, ...) {
      seen_calls[[length(seen_calls) + 1L]] <<- list(statement = statement, dots = list(...))
      real_get_query(conn, statement, ...)
    },
    .package = "DBI",
    {
      # Long ID vector
      testthat::expect_no_error(priv$validate_parent_cohorts_exist(seq_len(60L)))
      # Non-contiguous ID vector
      testthat::expect_no_error(priv$validate_parent_cohorts_exist(c(1L, 17L, 42L, 60L)))
      # Missing ID still aborts
      testthat::expect_error(
        priv$validate_parent_cohorts_exist(c(1L, 999L)),
        regexp = "999"
      )
    }
  )

  testthat::expect_equal(length(seen_calls), 3L)
  for (call_info in seen_calls) {
    testthat::expect_match(call_info$statement, "WHERE id IN \\(\\?(, \\?)*\\)")
    testthat::expect_true(length(call_info$dots) >= 1L)
  }
})

testthat::test_that("empty CohortManifest loads to zero-length .manifest via early return", {
  setup <- cm_test_new_manifest("mgmt-empty-load")
  manifest <- setup$manifest
  priv <- manifest$.__enclos_env__$private

  # Behaviour, not source text: an empty manifest loads to a zero-length
  # .manifest and the loader returns invisible NULL. A previous version also
  # grepped the deparsed body for "return(invisible(NULL))", which asserted
  # only that the string appeared somewhere -- it could not tell the guard from
  # any other early return, and never checked that it short-circuits.
  res <- priv$load_manifest_from_db()
  testthat::expect_null(res)
  testthat::expect_length(manifest$getManifest(), 0L)
})

testthat::test_that("insert_cohort allocates sequential IDs inside a transaction", {
  setup <- cm_test_new_manifest("mgmt-insert-tx")
  manifest <- setup$manifest

  tx_calls <- 0L
  real_tx <- DBI::dbWithTransaction
  testthat::with_mocked_bindings(
    dbWithTransaction = function(conn, code, ...) {
      tx_calls <<- tx_calls + 1L
      real_tx(conn, code, ...)
    },
    .package = "DBI",
    {
      cm_test_add_circe_cohort(
        manifest,
        setup$paths,
        label = "Tx Cohort 1",
        category = "Target",
        fixture_name = "t2d.json"
      )
      cm_test_add_circe_cohort(
        manifest,
        setup$paths,
        label = "Tx Cohort 2",
        category = "Target",
        fixture_name = "ckd.json"
      )
    }
  )

  testthat::expect_equal(tx_calls, 2L)
  tbl <- manifest$tabulateManifest()
  testthat::expect_equal(sort(tbl$id), c(1L, 2L))
})

# --- #168: the ATLAS import index ---------------------------------------------

# Testing: the bounded-work guarantee. The import used to compute the atlasId
# lookup once up front, discard it, and then have every addAtlasCohort()
# re-derive it by full scan -- n rows against n JSON parses. Counting scans is
# the assertion that matters, because the behavioural tests pass either way:
# the old code was correct, just quadratic.
testthat::test_that("importAtlasCohorts scans the manifest once regardless of row count", {
  setup <- cm_test_new_manifest("mgmt-atlas-index-bounded")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()

  scans <- 0L
  testthat::local_mocked_bindings(
    manifest_atlas_index = function(rows) {
      scans <<- scans + 1L
      index <- list()
      for (i in seq_len(nrow(rows))) {
        parsed <- tryCatch(jsonlite::fromJSON(rows$tags[i]), error = function(e) NULL)
        if (is.null(parsed$atlasId)) {
          next
        }
        index[[as.character(as.integer(parsed$atlasId))]] <-
          list(id = rows$id[i], label = rows$label[i])
      }
      index
    },
    .package = "picard"
  )

  conn <- cm_test_fake_atlas_connection(list(
    "100" = jsons$v1, "200" = jsons$v2, "300" = jsons$v1, "400" = jsons$v2
  ))
  suppressMessages(manifest$importAtlasCohorts(
    cohortsLoad = data.frame(
      atlasId = c(100L, 200L, 300L, 400L),
      label = c("One", "Two", "Three", "Four"),
      category = "Test",
      stringsAsFactors = FALSE
    ),
    atlasConnection = conn
  ))

  # One build for the import; the per-add lookups reuse it.
  testthat::expect_equal(scans, 1L)
  testthat::expect_equal(nrow(manifest$tabulateManifest(filter = "active")), 4L)
})

# Testing: the correctness trap the index introduces. A prebuilt lookup is a
# snapshot taken before the first insert, so a second row sharing an atlasId
# would not see the row the first one registered. The full scan this replaces
# happened to catch that by re-reading the table every time, so the guard has
# to be explicit.
testthat::test_that("importAtlasCohorts rejects a duplicate atlasId in the load file", {
  setup <- cm_test_new_manifest("mgmt-atlas-dup-id")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1))

  testthat::expect_error(
    suppressMessages(manifest$importAtlasCohorts(
      cohortsLoad = data.frame(
        atlasId = c(100L, 100L),
        label = c("First", "Second"),
        category = "Test",
        stringsAsFactors = FALSE
      ),
      atlasConnection = conn
    )),
    "same ATLAS id more than once"
  )

  # Refused before anything was written.
  testthat::expect_equal(nrow(cm_test_all_rows(manifest)), 0L)
})

testthat::test_that("importAtlasCohorts rejects a duplicate label in the load file", {
  setup <- cm_test_new_manifest("mgmt-atlas-dup-label")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))

  testthat::expect_error(
    suppressMessages(manifest$importAtlasCohorts(
      cohortsLoad = data.frame(
        atlasId = c(100L, 200L),
        label = c("Same", "Same"),
        category = "Test",
        stringsAsFactors = FALSE
      ),
      atlasConnection = conn
    )),
    "same label more than once"
  )

  testthat::expect_equal(nrow(cm_test_all_rows(manifest)), 0L)
})

# Testing: a standalone addAtlasCohort() still works with no index supplied --
# the parameter is an optimization for bulk callers, not a new requirement.
testthat::test_that("addAtlasCohort still guards duplicates without a prebuilt index", {
  setup <- cm_test_new_manifest("mgmt-atlas-no-index")
  manifest <- setup$manifest
  jsons <- cm_test_atlas_fixture_jsons()
  conn <- cm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasCohort(
    atlasId = 100L, label = "Solo", category = "Test", atlasConnection = conn
  ))

  testthat::expect_error(
    suppressMessages(manifest$addAtlasCohort(
      atlasId = 100L, label = "Solo Again", category = "Test", atlasConnection = conn
    )),
    "already registered"
  )
})

# --- #177: the delete path (lockstep with the concept-set tests) ------------

# Testing: a failed status UPDATE is reported as a failure, and leaves the cohort
# whole (#177). The tryCatch handler only alerted, so execution fell through to
# the closing cli_alert_success and a user whose delete failed was told it
# succeeded. The file was also unlinked *before* the UPDATE, so a failure left
# the file gone and the row still registered -- an entry claiming an input that
# is not there. The row is now written first: a file with no row is inert (M11),
# a row with no file breaks the next load.
testthat::test_that("a failed cohort delete reports failure and leaves the cohort registered", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-delete-failure")
  manifest <- setup$manifest

  row <- manifest$queryCohortsByLabel("Custom SQL Cohort", matchType = "exact")
  del_id <- as.integer(row$id[[1]])
  file_path <- cm_test_resolve_path(manifest, row$file_path[[1]])
  before <- manifest$nCohorts()

  db <- manifest$getDbPath()
  perms <- fs::file_info(db)$permissions
  fs::file_chmod(db, "a-w")
  withr::defer(fs::file_chmod(db, perms))

  testthat::expect_message(
    deleted <- manifest$deleteCohort(id = del_id, confirm = TRUE),
    "was not marked as deleted"
  )

  testthat::expect_length(deleted, 0L)
  testthat::expect_true(fs::file_exists(file_path))
  testthat::expect_equal(manifest$nCohorts(), before)
  testthat::expect_true(any(cm_test_all_rows(manifest)$id == del_id &
                              cm_test_all_rows(manifest)$status == "active"))
})

# Testing: a successful delete returns the ids it marked, deepest dependent
# first, so the call can sit mid-pipeline (#177). Previously both deletes
# returned invisible(NULL), which tells a caller nothing about what happened --
# and with cascade = TRUE "what happened" is a set, not a single id.
# Built from circe fixtures rather than cm_test_seed_parent_with_union(), which
# needs Capr: a cascade test that skips wherever Capr is absent is a test that
# runs on nobody's machine but a developer's (§6.4's lesson).
testthat::test_that("deleteCohort returns the ids it marked deleted", {
  setup <- cm_test_seed_manifest_for_queries("mgmt-delete-returns")
  manifest <- setup$manifest

  parents <- manifest$queryCohortsByLabel(
    labels = c("Chronic Kidney Disease", "Type 2 Diabetes"),
    matchType = "exact"
  )
  manifest$buildUnionCohort(
    label = "CKD_or_T2D",
    category = "Derived Cohorts",
    cohortEntries = parents
  )

  parent_id <- as.integer(parents$id[[1]])
  child_id <- as.integer(
    manifest$queryCohortsByLabel("CKD_or_T2D", matchType = "exact")$id[[1]]
  )

  deleted <- manifest$deleteCohort(id = parent_id, confirm = TRUE, cascade = TRUE)

  # Deepest dependent first, then the target -- the order the rows were written.
  testthat::expect_equal(deleted, c(child_id, parent_id))
  testthat::expect_true(all(
    cm_test_all_rows(manifest)$status[cm_test_all_rows(manifest)$id %in% deleted] == "deleted"
  ))
})
