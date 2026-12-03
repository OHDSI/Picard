# Testing: addCaprCohort registers a Capr-based cohort with capr source type.
testthat::test_that("addCaprCohort registers Capr cohort", {
  setup <- cm_test_new_manifest("build-add-capr")
  manifest <- setup$manifest

  cm_test_add_capr_cohort(
    manifest = manifest,
    label = "Capr Cohort",
    category = "Target",
    tags = list(source = "capr")
  )

  cm_test_assert_cohort_registered(
    manifest = manifest,
    label = "Capr Cohort",
    expected_source_type = "capr"
  )
})

# Testing: buildUnionCohort registers a derived union cohort from entry inputs.
testthat::test_that("buildUnionCohort entry route registers derived cohort", {
  setup <- cm_test_seed_manifest_for_builders("build-union")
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

  cm_test_assert_cohort_registered(manifest, "CKD_or_T2D", expected_source_type = "derived", expected_cohort_type = "union")
})

# Testing: buildSubsetCohortTemporal registers subset cohort from base/filter entry rows.
testthat::test_that("buildSubsetCohortTemporal entry route registers subset", {
  setup <- cm_test_seed_manifest_for_builders("build-subset")
  manifest <- setup$manifest

  base <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  filter <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")

  start_window <- createSubsetStartWindow(
    subsetCohortWindowAnchor = "cohort_start_date",
    startDays = -365,
    endDays = 0,
    baseCohortWindowAnchor = "cohort_start_date"
  )

  manifest$buildSubsetCohortTemporal(
    label = "CKD_With_Prior_T2D",
    category = "Derived Cohorts",
    baseCohortEntry = base,
    filterCohortEntry = filter,
    startWindow = start_window
  )

  cm_test_assert_cohort_registered(manifest, "CKD_With_Prior_T2D", expected_source_type = "derived", expected_cohort_type = "subset")
})

# Testing: buildComplementCohort registers a complement cohort from entry inputs.
testthat::test_that("buildComplementCohort entry route registers complement", {
  setup <- cm_test_seed_manifest_for_builders("build-complement")
  manifest <- setup$manifest

  population <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  exclude <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")

  manifest$buildComplementCohort(
    label = "CKD_Without_T2D",
    category = "Derived Cohorts",
    populationCohortEntry = population,
    excludeCohortEntries = exclude
  )

  cm_test_assert_cohort_registered(manifest, "CKD_Without_T2D", expected_source_type = "derived", expected_cohort_type = "complement")
})

# Testing: buildCompositeCohort registers a composite cohort from criteria entry rows.
testthat::test_that("buildCompositeCohort entry route registers composite", {
  setup <- cm_test_seed_manifest_for_builders("build-composite")
  manifest <- setup$manifest

  criteria <- manifest$queryCohortsByLabel(
    labels = c("Chronic Kidney Disease", "Type 2 Diabetes"),
    matchType = "exact"
  )

  manifest$buildCompositeCohort(
    label = "CKD_and_T2D_Composite",
    category = "Derived Cohorts",
    criteriaCohortEntries = criteria,
    minEventCount = 2L,
    eventSelection = "First"
  )

  cm_test_assert_cohort_registered(manifest, "CKD_and_T2D_Composite", expected_source_type = "derived", expected_cohort_type = "composite")
})

# Testing: buildCompositeCohort warns when minEventCount is not supplied and keeps the default of 1.
testthat::test_that("buildCompositeCohort warns when minEventCount is missing", {
  setup <- cm_test_seed_manifest_for_builders("build-composite-default")
  manifest <- setup$manifest

  criteria <- manifest$queryCohortsByLabel(
    labels = c("Chronic Kidney Disease", "Type 2 Diabetes"),
    matchType = "exact"
  )

  testthat::expect_warning(
    manifest$buildCompositeCohort(
      label = "CKD_and_T2D_Default",
      category = "Derived Cohorts",
      criteriaCohortEntries = criteria
    ),
    "minEventCount = 2L"
  )

  row <- cm_test_get_manifest_row(manifest, "CKD_and_T2D_Default")
  rule <- jsonlite::fromJSON(row$dependency_rule[[1]])
  testthat::expect_equal(as.integer(rule$minEventCount), 1L)

  testthat::expect_no_warning(
    manifest$buildCompositeCohort(
      label = "CKD_and_T2D_Explicit",
      category = "Derived Cohorts",
      criteriaCohortEntries = criteria,
      minEventCount = 2L
    )
  )

  testthat::expect_error(
    manifest$buildCompositeCohort(
      label = "CKD_and_T2D_TooMany",
      category = "Derived Cohorts",
      criteriaCohortEntries = criteria,
      minEventCount = 3L
    )
  )
})

# Testing: buildDemographicCohort registers demographic subset from base cohort entry.
testthat::test_that("buildDemographicCohort entry route registers subset", {
  setup <- cm_test_seed_manifest_for_builders("build-demographic")
  manifest <- setup$manifest

  base <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")

  manifest$buildDemographicCohort(
    label = "CKD_Males_40_to_75",
    category = "Derived Cohorts",
    baseCohortEntry = base,
    minAge = 40L,
    maxAge = 75L,
    genderConceptIds = c(8507)
  )

  before <- cm_test_get_manifest_row(manifest, "CKD_Males_40_to_75")
  before_path <- before$file_path[[1]]
  before_disk_path <- cm_test_resolve_path(manifest, before_path)
  renamed_label <- "CKD_Males_40_to_75_Renamed"
  manifest$updateCohortLabel(as.integer(before$id[[1]]), renamed_label)

  manifest$buildDemographicCohort(
    label = renamed_label,
    category = "Derived Cohorts",
    baseCohortEntry = base,
    minAge = 40L,
    maxAge = 75L,
    genderConceptIds = c(8507),
    stopIfExists = FALSE
  )

  after <- cm_test_get_manifest_row(manifest, renamed_label)
  testthat::expect_equal(as.integer(after$id[[1]]), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before_path)
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])
  testthat::expect_equal(
    after$hash[[1]],
    manifest_file_hash(before_disk_path)
  )
  testthat::expect_false(
    file.exists(fs::path(fs::path_dir(before_disk_path), paste0(renamed_label, ".sql")))
  )

  cm_test_assert_cohort_registered(manifest, renamed_label, expected_source_type = "derived", expected_cohort_type = "subset")
})

# Testing: buildStratifiedCohorts registers stratum cohorts plus Unclassified.
testthat::test_that("buildStratifiedCohorts creates named strata and unclassified", {
  setup <- cm_test_seed_manifest_for_builders("build-stratified")
  manifest <- setup$manifest

  base <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  strata <- list(
    Female = list(genderConceptIds = c(8532)),
    Male = list(genderConceptIds = c(8507))
  )

  ids <- manifest$buildStratifiedCohorts(
    baseCohortEntry = base,
    strata = strata,
    labelPrefix = "CKD",
    category = "Derived Cohorts"
  )

  testthat::expect_true("CKD - Female" %in% names(ids))
  testthat::expect_true("CKD - Male" %in% names(ids))
  testthat::expect_true("CKD - Unclassified" %in% names(ids))
})

# Testing: buildStratifiedCohorts rejects existing labels by default and can update them in place.
testthat::test_that("buildStratifiedCohorts stopIfExists updates strata in place", {
  setup <- cm_test_seed_manifest_for_builders("build-stratified-upsert")
  manifest <- setup$manifest

  base <- manifest$queryCohortsByLabel("Chronic Kidney Disease", matchType = "exact")
  strata <- list(
    Female = list(genderConceptIds = 8532L),
    Male = list(genderConceptIds = 8507L)
  )
  labels <- c("CKD - Female", "CKD - Male", "CKD - Unclassified")

  before_ids <- manifest$buildStratifiedCohorts(
    baseCohortEntry = base,
    strata = strata,
    labelPrefix = "CKD",
    category = "Derived Cohorts"
  )
  before <- lapply(labels, function(label) cm_test_get_manifest_row(manifest, label))
  names(before) <- labels

  testthat::expect_error(
    manifest$buildStratifiedCohorts(
      baseCohortEntry = base,
      strata = strata,
      labelPrefix = "CKD",
      category = "Derived Cohorts"
    ),
    regexp = "already in use"
  )

  revised_strata <- strata
  revised_strata$Female$genderConceptIds <- 8507L
  revised_strata$Other <- "1 = 0"
  updated_ids <- manifest$buildStratifiedCohorts(
    baseCohortEntry = base,
    strata = revised_strata,
    labelPrefix = "CKD",
    category = "Derived Cohorts",
    stopIfExists = FALSE
  )
  after <- lapply(labels, function(label) cm_test_get_manifest_row(manifest, label))
  names(after) <- labels

  testthat::expect_equal(updated_ids[labels], before_ids)
  testthat::expect_true("CKD - Other" %in% names(updated_ids))
  for (label in labels) {
    testthat::expect_equal(after[[label]]$id[[1]], before[[label]]$id[[1]])
    testthat::expect_equal(after[[label]]$file_path[[1]], before[[label]]$file_path[[1]])
  }
  testthat::expect_false(identical(after[["CKD - Female"]]$hash[[1]], before[["CKD - Female"]]$hash[[1]]))
  testthat::expect_equal(after[["CKD - Female"]]$status[[1]], "stale")
  testthat::expect_equal(after[["CKD - Male"]]$status[[1]], "active")
  testthat::expect_equal(after[["CKD - Unclassified"]]$status[[1]], "stale")

  new_stratum <- cm_test_get_manifest_row(manifest, "CKD - Other")
  testthat::expect_equal(nrow(new_stratum), 1)
  testthat::expect_equal(new_stratum$status[[1]], "active")
})

# Testing: buildOPriorT registers o-prior derived cohort from outcome/target entries.
testthat::test_that("buildOPriorT entry route registers oprior cohort", {
  setup <- cm_test_seed_manifest_for_builders("build-opriort")
  manifest <- setup$manifest

  outcome <- manifest$queryCohortsByLabel("Major Bleeding Outcome", matchType = "exact")
  target <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")

  manifest$buildOPriorT(
    label = "Outcome_Prior_Target",
    category = "Derived Cohorts",
    outcomeCohortEntry = outcome,
    targetCohortEntry = target,
    mode = "prior",
    priorTimeWindowDays = 30L
  )

  cm_test_assert_cohort_registered(manifest, "Outcome_Prior_Target", expected_source_type = "derived", expected_cohort_type = "oprior")
})

# Testing: buildTPriorO registers t-prior derived cohort from target/outcome entries.
testthat::test_that("buildTPriorO entry route registers tprior cohort", {
  setup <- cm_test_seed_manifest_for_builders("build-tprioro")
  manifest <- setup$manifest

  target <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")
  outcome <- manifest$queryCohortsByLabel("Major Bleeding Outcome", matchType = "exact")

  manifest$buildTPriorO(
    label = "Target_Prior_Outcome",
    category = "Derived Cohorts",
    targetCohortEntry = target,
    outcomeCohortEntry = outcome,
    mode = "prior",
    priorTimeWindowDays = 30L
  )

  cm_test_assert_cohort_registered(manifest, "Target_Prior_Outcome", expected_source_type = "derived", expected_cohort_type = "tprior")
})

# Testing: buildCensorCohort registers censor cohort from target/censor entries.
testthat::test_that("buildCensorCohort entry route registers censor cohort", {
  setup <- cm_test_seed_manifest_for_builders("build-censor")
  manifest <- setup$manifest

  target <- manifest$queryCohortsByLabel("Type 2 Diabetes", matchType = "exact")
  censor <- manifest$queryCohortsByLabel("All-Cause Death", matchType = "exact")

  manifest$buildCensorCohort(
    label = "T2D_Censored_At_Death",
    category = "Derived Cohorts",
    targetCohortEntry = target,
    censorCohortEntry = censor
  )

  cm_test_assert_cohort_registered(manifest, "T2D_Censored_At_Death", expected_source_type = "derived", expected_cohort_type = "censor")
})

# Purpose: Mark cohorts 'stale' directly in the manifest sqlite.
cm_test_mark_stale <- function(manifest, ids) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  for (id in ids) {
    DBI::dbExecute(conn, "UPDATE cohort_manifest SET status = 'stale' WHERE id = ?", list(as.integer(id)))
  }
}

# Purpose: Evaluate skip status against a stored checksum, with the DBMS
# checksum lookup mocked to return `stored_hash`. The column is lowercase since
# its case varies by DBMS.
cm_test_skip_status <- function(manifest, cohort, cohort_hashes, stored_hash, env = parent.frame()) {
  testthat::local_mocked_bindings(
    querySql = function(...) data.frame(checksum = stored_hash),
    .package = "DatabaseConnector",
    .env = env
  )
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  evaluate_cohort_skip_status(
    cohort = cohort,
    sqlite_conn = conn,
    cohort_schema = "work",
    checksum_table = "cohort_checksum",
    conn = NULL,
    is_checksum_empty = FALSE,
    cohort_hashes = cohort_hashes,
    dbPath = manifest$getDbPath()
  )
}

# Testing: the checksum-table count is read by position, since the column
# name's case varies by DBMS.
testthat::test_that("is_the_checksum_empty reads the count regardless of column name case", {
  for (count in c(0, 3)) {
    testthat::local_mocked_bindings(
      querySql = function(...) data.frame(count = count),
      .package = "DatabaseConnector"
    )
    testthat::expect_identical(
      is_the_checksum_empty(db_conn = NULL, cohort_schema = "work", checksum_table = "cohort_checksum"),
      count == 0
    )
  }
})

# Testing: the derived-cohort checksum covers the cohort's own SQL, so a changed
# definition with unchanged parents is still detected without the 'stale' flag.
testthat::test_that("compute_dependency_hash changes when the derived cohort's own SQL changes", {
  setup <- cm_test_seed_manifest_for_builders("builders-dep-hash")
  manifest <- setup$manifest
  dep_id <- setup$cohorts$id[setup$cohorts$label == "Eligible_With_Exclusions"][1]
  dep <- manifest$getCohortById(dep_id)
  parent_hashes <- lapply(manifest$getManifest(), function(cd) cd$getSqlHash())
  names(parent_hashes) <- vapply(manifest$getManifest(), function(cd) as.character(cd$getId()), character(1))

  edited <- list(getId = function() dep$getId(), getSqlHash = function() "edited-sql-hash")

  testthat::expect_false(identical(
    compute_dependency_hash(manifest$getDbPath(), dep, parent_hashes),
    compute_dependency_hash(manifest$getDbPath(), edited, parent_hashes)
  ))
})

# Testing: a cohort flagged 'stale' in the shared manifest is skipped when this
# database's stored checksum still matches, and regenerated when it does not.
testthat::test_that("evaluate_cohort_skip_status decides by the per-database checksum, not the stale flag", {
  setup <- cm_test_seed_manifest_for_builders("builders-skip-stale")
  manifest <- setup$manifest
  dep_id <- setup$cohorts$id[setup$cohorts$label == "Eligible_With_Exclusions"][1]
  base_id <- setup$cohorts$id[setup$cohorts$label == "Chronic Kidney Disease"][1]
  cm_test_mark_stale(manifest, c(dep_id, base_id))

  parent_hashes <- lapply(manifest$getManifest(), function(cd) cd$getSqlHash())
  names(parent_hashes) <- vapply(manifest$getManifest(), function(cd) as.character(cd$getId()), character(1))
  dep <- manifest$getCohortById(dep_id)
  base <- manifest$getCohortById(base_id)
  dep_hash <- compute_dependency_hash(manifest$getDbPath(), dep, parent_hashes)

  dep_status <- cm_test_skip_status(manifest, dep, parent_hashes, stored_hash = dep_hash)
  testthat::expect_true(dep_status$is_stale)
  testthat::expect_true(dep_status$should_skip)

  base_status <- cm_test_skip_status(manifest, base, parent_hashes, stored_hash = base$getSqlHash())
  testthat::expect_true(base_status$is_stale)
  testthat::expect_true(base_status$should_skip)

  testthat::expect_false(cm_test_skip_status(manifest, dep, parent_hashes, stored_hash = "other")$should_skip)
  testthat::expect_false(cm_test_skip_status(manifest, base, parent_hashes, stored_hash = "other")$should_skip)
})

# Purpose: Replay the generation loop's hash bookkeeping without a database:
# walk the manifest in topological order and record each cohort's hash the way
# executeCohortGeneration() does (SQL hash for base cohorts, dependency hash for
# derived ones), so derived hashes see their parents' current hashes.
cm_test_generation_hashes <- function(manifest) {
  db_path <- manifest$getDbPath()
  order <- topological_sort(build_dependency_graph(db_path))
  derived_types <- c("subset", "union", "complement", "composite", "oprior", "tprior", "censor", "custom_derived")
  hashes <- list()
  for (id in order) {
    cohort <- manifest$getCohortById(id)
    hashes[[as.character(id)]] <- if (cohort$getCohortType() %in% derived_types) {
      compute_dependency_hash(db_path, cohort, hashes)
    } else {
      cohort$getSqlHash()
    }
  }
  hashes
}

# Testing: an edit to a base cohort's file propagates through the per-database
# checksum to every descendant, including a grandchild that does not reference
# the edited cohort directly, while unrelated derived cohorts keep their hash.
# This is what lets the checksum alone decide regeneration (no 'stale' flag).
testthat::test_that("editing a grandparent definition changes the grandchild's checksum", {
  setup <- cm_test_seed_manifest_for_builders("builders-grandparent-hash")
  manifest <- setup$manifest
  paths <- setup$paths
  ids <- function(labels) manifest$queryCohortsByLabel(labels = labels, matchType = "exact")

  # sql base -> child (union with CKD) -> grandchild (union with death);
  # unrelated: union of T2D and bleeding
  manifest$buildUnionCohort(
    label = "Child", category = "Derived Cohorts",
    cohortEntries = ids(c("Custom SQL Cohort", "Chronic Kidney Disease"))
  )
  manifest$buildUnionCohort(
    label = "Grandchild", category = "Derived Cohorts",
    cohortEntries = ids(c("Child", "All-Cause Death"))
  )
  manifest$buildUnionCohort(
    label = "Unrelated", category = "Derived Cohorts",
    cohortEntries = ids(c("Type 2 Diabetes", "Major Bleeding Outcome"))
  )
  id_of <- function(label) as.character(ids(label)$id[1])
  before <- cm_test_generation_hashes(manifest)

  # Edit the base SQL file on disk and reload the manifest, as a new session
  # would. addSqlCohort() stages its own copy under a label-derived name, so ask
  # the manifest which file it registered rather than assuming the fixture name.
  sql_file <- cm_test_registered_path(manifest, "Custom SQL Cohort")
  readr::write_lines(c(readr::read_lines(sql_file), "-- definition changed"), sql_file)
  reloaded <- suppressMessages(CohortManifest$new(dbPath = manifest$getDbPath()))
  suppressMessages(reloaded$syncManifest())
  after <- cm_test_generation_hashes(reloaded)
  testthat::expect_length(after, length(before))
  testthat::expect_true(all(vapply(c(before, after), is.character, logical(1))))

  for (label in c("Custom SQL Cohort", "Child", "Grandchild")) {
    testthat::expect_false(identical(before[[id_of(label)]], after[[id_of(label)]]), label = label)
  }
  testthat::expect_identical(before[[id_of("Unrelated")]], after[[id_of("Unrelated")]])
  testthat::expect_identical(before[[id_of("All-Cause Death")]], after[[id_of("All-Cause Death")]])

  # The grandchild's stored checksum from before the edit no longer matches, so
  # it is regenerated even though its own file and direct parents' files are unchanged
  grandchild <- reloaded$getCohortById(as.integer(id_of("Grandchild")))
  status <- cm_test_skip_status(reloaded, grandchild, after, stored_hash = before[[id_of("Grandchild")]])
  testthat::expect_false(status$should_skip)
  testthat::expect_equal(status$dependency_status, "Definition or parent changed")
  testthat::expect_true(cm_test_skip_status(reloaded, grandchild, after, stored_hash = after[[id_of("Grandchild")]])$should_skip)
})

# Testing: generated derived SQL always uses LF, on every platform. base
# writeLines() opens a text-mode connection and so emits CRLF on Windows; since
# the row's hash is read back off this file, that made the same cohort hash
# differently per platform - so collaborators disagreed about what needed
# regenerating. readr::write_lines() always writes LF.
testthat::test_that("generated derived SQL is written with LF line endings", {
  setup <- cm_test_seed_manifest_for_builders("builders-derived-eol")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "EOL Union", category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      labels = c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  derived <- cm_test_registered_path(manifest, "EOL Union")
  raw <- readBin(derived, "raw", n = fs::file_size(derived))

  testthat::expect_true(length(raw) > 0)
  testthat::expect_false(as.raw(13) %in% raw)
})

# The same guarantee at its source. A Windows checkout with core.autocrlf=true
# installs inst/sql/*.sql with CRLF; read_file() preserves it and SqlRender
# passes it through, so the normalization has to happen where the file is
# written rather than relying on the template's bytes.
testthat::test_that("derived SQL is written with LF even when the content arrives with CRLF", {
  derived_dir <- fs::path(withr::local_tempdir(), "derived")

  sql_path <- render_and_write_derived_sql(
    derived_dir = as.character(derived_dir),
    label = "CRLF Source",
    sql_content = "SELECT 1\r\nFROM @cdm_database_schema.person;\r\n",
    header = c("-- generated by a test", "-- second header line"),
    warnOnMissingParameters = FALSE
  )

  raw <- readBin(sql_path, "raw", n = fs::file_size(sql_path))
  testthat::expect_true(length(raw) > 0)
  testthat::expect_false(as.raw(13) %in% raw)
})

# --- #165 H2 (second half): detecting a renderer change at generation time ----

# Testing: the inference that makes a mass rebuild explainable without storing
# anything new. A leaf cohort whose stored checksum no longer matches, while its
# manifest row is still `active`, cannot have been edited -- an edit would have
# moved the `hash` column and cascaded staleness. So the rendered SQL changed
# without the file changing, which means the renderer did.
cm_test_skip_status <- function(manifest, label, stored_hash, status = "active") {
  row <- cm_test_get_manifest_row(manifest, label)
  cohort_id <- row$id[[1]]

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = ? WHERE id = ?",
    list(status, cohort_id)
  )

  cohort <- manifest$getCohortById(cohort_id)
  ll <- evaluate_cohort_skip_status(
    cohort = cohort,
    sqlite_conn = conn,
    cohort_schema = "work",
    checksum_table = "cohort_checksum",
    conn = NULL,
    is_checksum_empty = is.null(stored_hash),
    cohort_hashes = list(),
    dbPath = manifest$getDbPath()
  )
  return(ll)
}

# Purpose: drive evaluate_cohort_skip_status() with a stored checksum, by
# standing in for the work-schema query it would otherwise issue. The checksum
# lives in the CDM work schema, so there is no sqlite fixture for it.
cm_test_skip_status_with_checksum <- function(manifest, label, checksum, status = "active") {
  row <- cm_test_get_manifest_row(manifest, label)
  cohort_id <- row$id[[1]]

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(
    conn,
    "UPDATE cohort_manifest SET status = ? WHERE id = ?",
    list(status, cohort_id)
  )

  testthat::local_mocked_bindings(
    querySql = function(...) data.frame(CHECKSUM = checksum, stringsAsFactors = FALSE),
    .package = "DatabaseConnector"
  )

  ll <- evaluate_cohort_skip_status(
    cohort = manifest$getCohortById(cohort_id),
    sqlite_conn = conn,
    cohort_schema = "work",
    checksum_table = "cohort_checksum",
    conn = NULL,
    is_checksum_empty = FALSE,
    cohort_hashes = list(),
    dbPath = manifest$getDbPath()
  )
  return(ll)
}

testthat::test_that("a checksum mismatch on an active leaf cohort is attributed to the renderer", {
  setup <- cm_test_new_manifest("renderer-suspected")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Leaf Cohort")

  # A checksum that does not describe this cohort's SQL, on a row no edit ever
  # touched: the file did not change, so the renderer did.
  status <- cm_test_skip_status_with_checksum(
    manifest, "Leaf Cohort", checksum = manifest_sql_hash("select 999")
  )

  testthat::expect_false(status$should_skip)
  testthat::expect_true(status$renderer_suspected)
})

testthat::test_that("a matching checksum skips and is not attributed to the renderer", {
  setup <- cm_test_new_manifest("renderer-matching")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Leaf Match")

  row <- cm_test_get_manifest_row(manifest, "Leaf Match")
  cohort <- manifest$getCohortById(row$id[[1]])

  status <- cm_test_skip_status_with_checksum(
    manifest, "Leaf Match", checksum = cohort$getSqlHash()
  )

  testthat::expect_true(status$should_skip)
  testthat::expect_false(status$renderer_suspected)
})

testthat::test_that("a pre-sha256 checksum re-baselines rather than looking like a renderer change", {
  # The inference is only trustworthy because a legacy checksum is compared in
  # its own format. Without that, picard's own hash-format change produced
  # exactly this signature and would be misreported as a renderer upgrade.
  setup <- cm_test_new_manifest("renderer-vs-legacy")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Legacy Checksum")

  row <- cm_test_get_manifest_row(manifest, "Legacy Checksum")
  cohort <- manifest$getCohortById(row$id[[1]])

  status <- cm_test_skip_status_with_checksum(
    manifest, "Legacy Checksum", checksum = rlang::hash(cohort$getSql())
  )

  testthat::expect_true(status$should_skip)
  testthat::expect_false(status$renderer_suspected)
})

testthat::test_that("the renderer inference excludes derived cohorts and stale rows", {
  # A derived cohort's checksum also moves when a parent changes, which
  # dependency_status already explains; a stale row was edited, so the file did
  # change. Neither should be attributed to the renderer.
  setup <- cm_test_seed_manifest_for_builders("renderer-excludes")
  manifest <- setup$manifest

  manifest$buildUnionCohort(
    label = "Union Excluded",
    category = "Derived Cohorts",
    cohortEntries = manifest$queryCohortsByLabel(
      c("Chronic Kidney Disease", "Type 2 Diabetes"), matchType = "exact"
    )
  )

  derived <- cm_test_skip_status(manifest, "Union Excluded", stored_hash = NULL)
  testthat::expect_false(isTRUE(derived$renderer_suspected))

  stale <- cm_test_skip_status(manifest, "Type 2 Diabetes", stored_hash = NULL, status = "stale")
  testthat::expect_false(isTRUE(stale$renderer_suspected))
})

testthat::test_that("a cohort never generated in this database is not a renderer change", {
  # No stored checksum means "New", not "the renderer moved".
  setup <- cm_test_new_manifest("renderer-new-cohort")
  manifest <- setup$manifest
  cm_test_add_sql_cohort(manifest, setup$paths, label = "Never Generated")

  status <- cm_test_skip_status(manifest, "Never Generated", stored_hash = NULL)

  testthat::expect_false(isTRUE(status$renderer_suspected))
})
