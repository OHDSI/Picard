# Purpose: Create an isolated temporary inputs/conceptSets tree and fresh ConceptSetManifest.
csm_test_new_manifest <- function(test_name = "conceptsetmanifest") {
  root <- fs::file_temp(pattern = paste0("picard-", test_name, "-"))
  cm_test_write_project_markers(root)
  concept_sets_dir <- fs::path(root, "inputs", "conceptSets")
  fs::dir_create(fs::path(concept_sets_dir, "json"))

  manifest <- ConceptSetManifest$new(
    dbPath = fs::path(concept_sets_dir, "conceptSetManifest.sqlite")
  )

  ll <- list(
    manifest = manifest,
    root = root,
    concept_sets_dir = concept_sets_dir,
    json_dir = fs::path(concept_sets_dir, "json")
  )
  return(ll)
}

# Purpose: Register a concept set from a JSON file without needing Capr. Writes a
# minimal valid CIRCE concept-set expression into a staging folder outside
# inputs/conceptSets/, then registers it, so the manifest exercises its real
# copy-into-place route (the way cm_test_add_circe_cohort() stages from
# test_files/).
#
# Staging matters: this helper names the source after the label, which is not
# the name manifest_label_to_filename() computes ("CS One" -> CS_One.json here,
# cs_one.json there). Written straight into json/, those two are distinct files
# on case-sensitive Linux but the *same* file on Windows and macOS, so the
# destination looked like it already existed and registration aborted with
# "already exists but is not in the manifest". It also left the source behind as
# an orphan in json/ on Linux.
csm_test_add_file <- function(setup, label, category = "init") {
  staging_dir <- fs::path(setup$root, "_staging")
  fs::dir_create(staging_dir)

  json_path <- fs::path(staging_dir, paste0(gsub("[^A-Za-z0-9]+", "_", label), ".json"))
  readr::write_lines('{"items":[]}', json_path)
  setup$manifest$addConceptSetFile(filePath = as.character(json_path), label = label, category = category)
  return(invisible(json_path))
}

# Purpose: Overwrite a concept-set row's stored file_path directly in sqlite.
csm_test_set_stored_path <- function(manifest, id, path) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(
    conn,
    "UPDATE concept_set_manifest SET file_path = ? WHERE id = ?",
    list(as.character(path), as.integer(id))
  )
  invisible(path)
}

# Purpose: Resolve a manifest-stored (repo-root-relative) file_path to an
# absolute path for test code that reads or stats the file directly.
csm_test_resolve_path <- function(manifest, stored_path) {
  as.character(fs::path(manifest$getProjectRoot(), stored_path))
}

# Purpose: Return the raw sqlite rows for a concept-set manifest.
csm_test_all_rows <- function(manifest) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbGetQuery(conn, "SELECT * FROM concept_set_manifest ORDER BY id")
}

# Purpose: Build a minimal Capr concept set for tests; skip when Capr is unavailable.
# concept_ids varies the members so tests can produce distinct definitions.
csm_test_make_capr_concept_set <- function(concept_ids = 201826) {
  testthat::skip_if_not_installed("Capr")

  tryCatch(
    Capr::cs(Capr::descendants(concept_ids), name = "test concept set"),
    error = function(e) {
      testthat::skip(paste("Unable to create Capr concept set in test helper:", conditionMessage(e)))
    }
  )
}

# Purpose: Fetch the raw sqlite manifest row for a label (any status).
csm_test_get_manifest_row <- function(manifest, label) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbGetQuery(
    conn,
    "SELECT * FROM concept_set_manifest WHERE label = ?",
    list(label)
  )
}

# Testing: addCaprConceptSet registers a Capr concept set with its JSON on disk.
testthat::test_that("addCaprConceptSet registers Capr concept set", {
  setup <- csm_test_new_manifest("csm-add-capr")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")

  row <- csm_test_get_manifest_row(manifest, "T2D Concepts")
  testthat::expect_equal(nrow(row), 1)
  testthat::expect_true(fs::file_exists(csm_test_resolve_path(manifest, row$file_path[[1]])))
})

# Testing: addCaprConceptSet stopIfExists FALSE upserts in place and drops prior tags when none supplied.
testthat::test_that("addCaprConceptSet stopIfExists FALSE without tags drops prior tags", {
  setup <- csm_test_new_manifest("csm-add-capr-upsert-notags")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence",
                             tags = list(revision = "v1"))

  revised <- csm_test_make_capr_concept_set(concept_ids = c(201826, 443238))
  returned_id <- manifest$addCaprConceptSet(revised, label = "T2D Concepts",
                                            category = "condition_occurrence", stopIfExists = FALSE)

  after <- csm_test_get_manifest_row(manifest, "T2D Concepts")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(after$id[[1]]))
  testthat::expect_true(is.na(after$tags[[1]]))
})

# Testing: updateCaprConceptSet overwrites the registered JSON and refreshes the hash in place.
testthat::test_that("updateCaprConceptSet updates definition keeping id and file path", {
  setup <- csm_test_new_manifest("csm-update-capr")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")
  before <- csm_test_get_manifest_row(manifest, "T2D Concepts")

  revised <- csm_test_make_capr_concept_set(concept_ids = c(201826, 443238))
  returned_id <- manifest$updateCaprConceptSet(revised, label = "T2D Concepts")

  after <- csm_test_get_manifest_row(manifest, "T2D Concepts")
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  disk_hash <- manifest_file_hash(csm_test_resolve_path(manifest, after$file_path[[1]]))
  testthat::expect_equal(after$hash[[1]], disk_hash)
})

# Testing: updateCaprConceptSet leaves manifest untouched when the definition is unchanged.
testthat::test_that("updateCaprConceptSet is a no-op for identical definitions", {
  setup <- csm_test_new_manifest("csm-update-capr-noop")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")
  before <- csm_test_get_manifest_row(manifest, "T2D Concepts")

  same <- csm_test_make_capr_concept_set()
  testthat::expect_message(
    manifest$updateCaprConceptSet(same, label = "T2D Concepts"),
    regexp = "unchanged"
  )

  after <- csm_test_get_manifest_row(manifest, "T2D Concepts")
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])
})

# Testing: updateCaprConceptSet errors for labels not registered in the manifest.
testthat::test_that("updateCaprConceptSet errors when label is not registered", {
  setup <- csm_test_new_manifest("csm-update-capr-missing")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  testthat::expect_error(
    manifest$updateCaprConceptSet(capr_cs, label = "Not Registered"),
    regexp = "No active concept set"
  )
})

# Testing: addCaprConceptSet with stopIfExists = FALSE upserts the existing concept set in place.
testthat::test_that("addCaprConceptSet stopIfExists FALSE updates existing concept set", {
  setup <- csm_test_new_manifest("csm-add-capr-upsert")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")
  before <- csm_test_get_manifest_row(manifest, "T2D Concepts")

  revised <- csm_test_make_capr_concept_set(concept_ids = c(201826, 443238))
  returned_id <- manifest$addCaprConceptSet(
    caprConceptSet = revised,
    label = "T2D Concepts",
    category = "observation",
    stopIfExists = FALSE
  )

  after <- csm_test_get_manifest_row(manifest, "T2D Concepts")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
  testthat::expect_equal(after$category[[1]], "observation")
})

# Purpose: Build a fake ATLAS connection returning fixed expression JSON keyed by atlasId.
csm_test_fake_atlas_connection <- function(expressions) {
  list(
    getConceptSetDefinition = function(conceptSetId) {
      list(
        expression = expressions[[as.character(conceptSetId)]],
        saveName = paste0("atlas_cs_", conceptSetId)
      )
    }
  )
}

# Purpose: Generate two distinct valid concept set JSON payloads via Capr (fake
# ATLAS payloads must be valid CIRCE JSON because ConceptSetDef validates via CirceR).
csm_test_atlas_fixture_jsons <- function() {
  testthat::skip_if_not_installed("Capr")
  v1_tmp <- tempfile(fileext = ".json")
  Capr::writeConceptSet(csm_test_make_capr_concept_set(), v1_tmp)
  v1_json <- readr::read_file(v1_tmp)
  v2_tmp <- tempfile(fileext = ".json")
  Capr::writeConceptSet(csm_test_make_capr_concept_set(concept_ids = c(201826, 443238)), v2_tmp)
  v2_json <- readr::read_file(v2_tmp)
  unlink(c(v1_tmp, v2_tmp))
  list(v1 = v1_json, v2 = v2_json)
}

# Testing: importAtlasConceptSets errors when load rows are already registered (default stopIfExists = TRUE).
testthat::test_that("importAtlasConceptSets errors on already-registered rows", {
  setup <- csm_test_new_manifest("csm-atlas-import-dup")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()

  load_df <- data.frame(atlasId = 200L, label = "Atlas Concepts", category = "condition_occurrence")
  conn_v1 <- csm_test_fake_atlas_connection(list("200" = jsons$v1))

  imported <- manifest$importAtlasConceptSets(conceptSetsLoad = load_df, atlasConnection = conn_v1)
  before <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(nrow(before), 1)
  testthat::expect_false(is.na(imported$id[[1]]))
  testthat::expect_equal(imported$id[[1]], before$id[[1]])

  testthat::expect_error(
    manifest$importAtlasConceptSets(conceptSetsLoad = load_df, atlasConnection = conn_v1),
    regexp = "already registered"
  )
  after <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(after$hash[[1]], before$hash[[1]])

  # A new atlasId with a colliding label also fails fast
  collide_df <- data.frame(atlasId = 300L, label = "Atlas Concepts", category = "condition_occurrence")
  conn_both <- csm_test_fake_atlas_connection(list("200" = jsons$v1, "300" = jsons$v2))
  testthat::expect_error(
    manifest$importAtlasConceptSets(conceptSetsLoad = collide_df, atlasConnection = conn_both),
    regexp = "already in use"
  )
})

# Testing: importAtlasConceptSets stopIfExists = FALSE updates already-registered rows in place
# instead of erroring, supporting re-running the same load file while iterating.
testthat::test_that("importAtlasConceptSets stopIfExists FALSE updates existing rows in place", {
  setup <- csm_test_new_manifest("csm-atlas-import-upsert")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()

  load_df <- data.frame(atlasId = 200L, label = "Atlas Concepts", category = "condition_occurrence")
  conn_v1 <- csm_test_fake_atlas_connection(list("200" = jsons$v1))
  manifest$importAtlasConceptSets(conceptSetsLoad = load_df, atlasConnection = conn_v1)
  before <- csm_test_get_manifest_row(manifest, "Atlas Concepts")

  # Re-running with stopIfExists = FALSE and a changed definition updates in place
  conn_v2 <- csm_test_fake_atlas_connection(list("200" = jsons$v2))
  manifest$importAtlasConceptSets(conceptSetsLoad = load_df, atlasConnection = conn_v2, stopIfExists = FALSE)
  after <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(nrow(after), 1)
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))

  # A mix of a new row and an already-registered row processes both
  mixed_df <- data.frame(
    atlasId = c(200L, 300L),
    label = c("Atlas Concepts", "Second Atlas Concepts"),
    category = c("condition_occurrence", "condition_occurrence")
  )
  conn_both <- csm_test_fake_atlas_connection(list("200" = jsons$v2, "300" = jsons$v2))
  imported_mixed <- manifest$importAtlasConceptSets(conceptSetsLoad = mixed_df, atlasConnection = conn_both, stopIfExists = FALSE)
  second_row <- csm_test_get_manifest_row(manifest, "Second Atlas Concepts")
  testthat::expect_equal(nrow(second_row), 1)
  testthat::expect_equal(
    imported_mixed$id[imported_mixed$label == "Second Atlas Concepts"],
    second_row$id[[1]]
  )
})

# Testing: addAtlasConceptSet stopIfExists = FALSE refreshes a single concept set from ATLAS in place.
testthat::test_that("addAtlasConceptSet stopIfExists FALSE updates from ATLAS in place", {
  setup <- csm_test_new_manifest("csm-atlas-add-upsert")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()

  conn_v1 <- csm_test_fake_atlas_connection(list("200" = jsons$v1))
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence", atlasConnection = conn_v1)
  before <- csm_test_get_manifest_row(manifest, "Atlas Concepts")

  # Unchanged definition is a no-op
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence", atlasConnection = conn_v1,
                              stopIfExists = FALSE)
  unchanged <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(unchanged$hash[[1]], before$hash[[1]])

  # Changed definition updates in place, keeping ID and file path
  conn_v2 <- csm_test_fake_atlas_connection(list("200" = jsons$v2))
  returned_id <- manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                                             category = "observation", atlasConnection = conn_v2,
                                             stopIfExists = FALSE)
  after <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(as.integer(returned_id), as.integer(before$id[[1]]))
  testthat::expect_equal(after$file_path[[1]], before$file_path[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
  testthat::expect_equal(after$category[[1]], "observation")

  # Default still errors on duplicate label
  testthat::expect_error(
    manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                                category = "condition_occurrence", atlasConnection = conn_v2),
    regexp = "already in use"
  )
})

# Testing: upsert identity guards catch accidental label collisions across routes.
testthat::test_that("concept set upsert guards reject accidental label collisions", {
  setup <- csm_test_new_manifest("csm-collision-guards")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()

  conn_atlas <- csm_test_fake_atlas_connection(list("200" = jsons$v1, "300" = jsons$v2))
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence", atlasConnection = conn_atlas)
  before <- csm_test_get_manifest_row(manifest, "Atlas Concepts")

  # Different atlasId under an existing label: rejected, nothing changed
  testthat::expect_error(
    manifest$addAtlasConceptSet(atlasId = 300L, label = "Atlas Concepts",
                                category = "condition_occurrence", atlasConnection = conn_atlas,
                                stopIfExists = FALSE),
    regexp = "registered as ATLAS id"
  )
  testthat::expect_equal(csm_test_get_manifest_row(manifest, "Atlas Concepts")$hash[[1]], before$hash[[1]])

  # Same atlasId under a new label: rejected as a duplicate import
  testthat::expect_error(
    manifest$addAtlasConceptSet(atlasId = 200L, label = "Different Name",
                                category = "condition_occurrence", atlasConnection = conn_atlas),
    regexp = "already registered"
  )

  # Capr update targeting an ATLAS-registered concept set: rejected
  capr_cs <- csm_test_make_capr_concept_set()
  testthat::expect_error(
    manifest$updateCaprConceptSet(capr_cs, label = "Atlas Concepts"),
    regexp = "registered from ATLAS"
  )
})

# Testing: updateAtlasConceptSets syncs changed remote definitions (the always-run template step).
testthat::test_that("updateAtlasConceptSets syncs changed definitions in place", {
  setup <- csm_test_new_manifest("csm-atlas-sync")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()

  conn_v1 <- csm_test_fake_atlas_connection(list("200" = jsons$v1))
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence", atlasConnection = conn_v1)
  before <- csm_test_get_manifest_row(manifest, "Atlas Concepts")

  # Remote unchanged: nothing happens
  manifest$updateAtlasConceptSets(conn_v1)
  testthat::expect_equal(csm_test_get_manifest_row(manifest, "Atlas Concepts")$hash[[1]], before$hash[[1]])

  # Remote changed: definition updated in place
  conn_v2 <- csm_test_fake_atlas_connection(list("200" = jsons$v2))
  manifest$updateAtlasConceptSets(conn_v2)
  after <- csm_test_get_manifest_row(manifest, "Atlas Concepts")
  testthat::expect_equal(after$id[[1]], before$id[[1]])
  testthat::expect_false(identical(after$hash[[1]], before$hash[[1]]))
})

# Testing: re-importing an unchanged ATLAS concept set leaves the sqlite file
# byte-identical, so re-running an input builder script does not create an
# uncommitted change (issue #84).
testthat::test_that("addAtlasConceptSet with an unchanged definition does not rewrite the sqlite file", {
  setup <- csm_test_new_manifest("csm-atlas-noop-bytes")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()
  db_path <- manifest$getDbPath()

  conn_v1 <- csm_test_fake_atlas_connection(list("200" = jsons$v1))
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence",
                              tags = list(owner = "epi_team"), atlasConnection = conn_v1)

  before <- unname(tools::md5sum(db_path))

  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence",
                              tags = list(owner = "epi_team"), atlasConnection = conn_v1,
                              stopIfExists = FALSE)

  testthat::expect_equal(unname(tools::md5sum(db_path)), before)

  # A genuine remote change still writes
  conn_v2 <- csm_test_fake_atlas_connection(list("200" = jsons$v2))
  manifest$addAtlasConceptSet(atlasId = 200L, label = "Atlas Concepts",
                              category = "condition_occurrence",
                              tags = list(owner = "epi_team"), atlasConnection = conn_v2,
                              stopIfExists = FALSE)

  testthat::expect_false(identical(unname(tools::md5sum(db_path)), before))
})

# Testing: writing the metadata a concept set already holds is a no-op on disk.
testthat::test_that("re-applying identical concept set metadata does not rewrite the sqlite file", {
  setup <- csm_test_new_manifest("csm-noop-metadata")
  manifest <- setup$manifest
  db_path <- manifest$getDbPath()

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")

  concept_set_id <- as.integer(csm_test_get_manifest_row(manifest, "T2D Concepts")$id[[1]])

  manifest$updateConceptSetCategory(concept_set_id, "measurement")
  after_category <- unname(tools::md5sum(db_path))

  manifest$updateConceptSetCategory(concept_set_id, "measurement")
  testthat::expect_equal(unname(tools::md5sum(db_path)), after_category)

  # A real metadata change is still written through
  manifest$updateConceptSetCategory(concept_set_id, "observation")
  testthat::expect_equal(
    csm_test_get_manifest_row(manifest, "T2D Concepts")$category[[1]],
    "observation"
  )
  testthat::expect_false(identical(unname(tools::md5sum(db_path)), after_category))
})

# Testing: addCaprConceptSet default stopIfExists = TRUE errors cleanly on duplicate labels.
testthat::test_that("addCaprConceptSet errors on duplicate label by default", {
  setup <- csm_test_new_manifest("csm-add-capr-dup")
  manifest <- setup$manifest

  capr_cs <- csm_test_make_capr_concept_set()
  manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence")

  testthat::expect_error(
    manifest$addCaprConceptSet(capr_cs, label = "T2D Concepts", category = "condition_occurrence"),
    regexp = "already in use"
  )
})

# ── Path portability (concept-set equivalents) ────────────────────────────────

# Testing: concept-set registration stores a repo-root-relative path regardless
# of the working directory it was registered from (step 4).
testthat::test_that("concept-set registration stores a repo-root-relative path", {
  setup <- csm_test_new_manifest("csm-register-cwd")
  nested <- fs::path(setup$root, "analysis", "deep")
  fs::dir_create(nested)
  json_path <- fs::path(setup$json_dir, "cs_a.json")
  writeLines('{"items":[]}', json_path)

  withr::with_dir(nested, {
    setup$manifest$addConceptSetFile(filePath = as.character(json_path), label = "CS A", category = "init")
  })

  row <- csm_test_get_manifest_row(setup$manifest, "CS A")
  testthat::expect_equal(row$file_path[[1]], "inputs/conceptSets/json/cs_a.json")
})

# Testing: the source file *is* the destination, reached by a second spelling of
# the same path. manifest_resolve_destination() compared the two as strings, so
# any filesystem that can name one file two ways made a valid registration look
# like an overwrite of an unregistered file. A symlinked parent stands in here
# for the case-insensitive match (CS_One.json vs cs_one.json) that Windows and
# macOS produce natively.
testthat::test_that("registering a file through a second spelling of its own path is not an overwrite", {
  testthat::skip_on_os("windows")

  setup <- csm_test_new_manifest("csm-same-file-two-spellings")
  destination <- fs::path(setup$json_dir, "cs_alias.json")
  readr::write_lines('{"items":[]}', destination)

  fs::link_create(setup$json_dir, fs::path(setup$root, "json_link"))
  via_link <- fs::path(setup$root, "json_link", "cs_alias.json")

  suppressMessages(
    setup$manifest$addConceptSetFile(
      filePath = as.character(via_link), label = "CS Alias", category = "init"
    )
  )

  row <- csm_test_get_manifest_row(setup$manifest, "CS Alias")
  testthat::expect_equal(row$file_path[[1]], "inputs/conceptSets/json/cs_alias.json")
  # Registered in place: no copy, no second file left in json/.
  testthat::expect_equal(fs::path_file(fs::dir_ls(setup$json_dir)), "cs_alias.json")
})

# Testing: a concept-set manifest loads from an unrelated working directory and
# an absolute stored path resolves from an unrelated working directory (#159).
# Absolute is not a legacy tier; manifest-folder-relative no longer resolves and
# is covered by the migration tests below.
testthat::test_that("concept-set manifest loads an absolute path from an unrelated directory", {
  setup <- csm_test_new_manifest("csm-absolute-path")
  manifest <- setup$manifest
  csm_test_add_file(setup, "CS One")
  csm_test_add_file(setup, "CS Two")

  rows <- csm_test_all_rows(manifest)
  csm_test_set_stored_path(manifest, rows$id[2], fs::path(manifest$getProjectRoot(), rows$file_path[2]))

  withr::with_dir(withr::local_tempdir(), {
    reopened <- ConceptSetManifest$new(dbPath = manifest$getDbPath())
    testthat::expect_equal(length(reopened$getManifest()), 2L)
  })
})

# Testing: a missing concept-set file is reported on load, never silently hashed
# (step 3/7).
testthat::test_that("missing concept-set file is reported on load", {
  setup <- csm_test_new_manifest("csm-missing")
  manifest <- setup$manifest
  csm_test_add_file(setup, "CS One")
  original_hash <- csm_test_all_rows(manifest)$hash[1]

  csm_test_set_stored_path(manifest, csm_test_all_rows(manifest)$id[1], "inputs/conceptSets/json/gone.json")

  testthat::expect_message(
    reopened <- ConceptSetManifest$new(dbPath = manifest$getDbPath()),
    "missing"
  )
  testthat::expect_length(reopened$getManifest(), 0L)
  testthat::expect_equal(csm_test_all_rows(manifest)$hash[1], original_hash)
})

# --- #159: legacy stored paths migrate on open (lockstep with CohortManifest) -

# Purpose: make a manifest look like one written before #159, so opening it runs
# the v0 -> v1 path migration.
csm_test_make_pre_v1 <- function(manifest, version = 0L) {
  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))
  DBI::dbExecute(
    conn,
    "UPDATE picard_meta SET value = ? WHERE key = 'picard_manifest_version'",
    list(as.character(version))
  )
  return(invisible(NULL))
}

testthat::test_that("opening a pre-v1 concept-set manifest rewrites legacy paths and preserves hashes", {
  setup <- csm_test_new_manifest("csm-migrate-paths")
  manifest <- setup$manifest
  root <- manifest$getProjectRoot()
  csm_test_add_file(setup, "CS One")
  csm_test_add_file(setup, "CS Two")

  before <- csm_test_all_rows(manifest)
  csm_test_set_stored_path(manifest, before$id[1], sub("^inputs/conceptSets/", "", before$file_path[1]))
  csm_test_set_stored_path(manifest, before$id[2], fs::path(root, before$file_path[2]))
  csm_test_make_pre_v1(manifest)

  reopened <- suppressMessages(ConceptSetManifest$new(dbPath = manifest$getDbPath()))

  after <- csm_test_all_rows(reopened)
  testthat::expect_true(all(!fs::is_absolute_path(after$file_path)))
  # ... and genuinely inside the repo -- see the cohort counterpart.
  testthat::expect_false(any(grepl("..", after$file_path, fixed = TRUE)))
  testthat::expect_true(all(fs::file_exists(fs::path(root, after$file_path))))
  testthat::expect_equal(length(reopened$getManifest()), nrow(after))
  testthat::expect_equal(after$hash, before$hash)
})

testthat::test_that("the concept-set path migration runs once", {
  setup <- csm_test_new_manifest("csm-migrate-once")
  manifest <- setup$manifest
  csm_test_add_file(setup, "CS One")

  rows <- csm_test_all_rows(manifest)
  csm_test_set_stored_path(manifest, rows$id[1], sub("^inputs/conceptSets/", "", rows$file_path[1]))
  csm_test_make_pre_v1(manifest)

  suppressMessages(ConceptSetManifest$new(dbPath = manifest$getDbPath()))
  first <- csm_test_all_rows(manifest)$file_path
  stamp <- digest::digest(file = manifest$getDbPath(), algo = "sha256")

  suppressMessages(ConceptSetManifest$new(dbPath = manifest$getDbPath()))

  testthat::expect_identical(csm_test_all_rows(manifest)$file_path, first)
  testthat::expect_identical(
    digest::digest(file = manifest$getDbPath(), algo = "sha256"),
    stamp
  )
})


# Testing: concept-set syncManifest does not report hash_updated for a
# path-convention-only difference (step 7).
testthat::test_that("concept-set syncManifest ignores a path-convention-only difference", {
  setup <- csm_test_new_manifest("csm-sync-pathonly")
  manifest <- setup$manifest
  csm_test_add_file(setup, "CS One")

  rows <- csm_test_all_rows(manifest)
  original_hash <- rows$hash[1]
  csm_test_set_stored_path(manifest, rows$id[1], sub("^inputs/conceptSets/", "", rows$file_path[1]))

  withr::with_dir(withr::local_tempdir(), {
    reopened <- ConceptSetManifest$new(dbPath = manifest$getDbPath())
    out <- reopened$syncManifest(orphanAction = "remove")
    testthat::expect_false("hash_updated" %in% out$action)
  })
  testthat::expect_equal(csm_test_all_rows(manifest)$hash[1], original_hash)
})

# Testing: syncing ATLAS concept sets is a no-op, not an error, when none are registered.
testthat::test_that("updateAtlasConceptSets returns NULL when no ATLAS concept sets are registered", {
  setup <- csm_test_new_manifest("conceptsetmanifest-atlas-empty")

  res <- testthat::expect_no_error(suppressMessages(
    setup$manifest$updateAtlasConceptSets(atlasConnection = list())
  ))
  testthat::expect_null(res)
})

# Testing: a failed ATLAS fetch stops the sync instead of skipping the concept set.
testthat::test_that("checkAtlasConceptSets and updateAtlasConceptSets abort when a fetch fails", {
  setup <- csm_test_new_manifest("mgmt-cs-atlas-fetch-fail")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()
  manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 100L, label = "T2D Concepts", category = "condition"),
    atlasConnection = csm_test_fake_atlas_connection(list("100" = jsons$v1))
  )
  failing_conn <- list(getConceptSetDefinition = function(conceptSetId) stop("ATLAS unreachable"))

  for (method in c("checkAtlasConceptSets", "updateAtlasConceptSets")) {
    err <- testthat::expect_error(
      suppressMessages(manifest[[method]](atlasConnection = failing_conn)),
      regexp = "Failed to fetch ATLAS concept set 100 (T2D Concepts)",
      fixed = TRUE
    )
    testthat::expect_match(conditionMessage(err$parent), "ATLAS unreachable")
  }
})

# Testing: stopOnError = FALSE skips concept sets whose fetch fails, with a warning.
testthat::test_that("checkAtlasConceptSets and updateAtlasConceptSets skip failed fetches when stopOnError = FALSE", {
  setup <- csm_test_new_manifest("mgmt-cs-atlas-fetch-skip")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons()
  manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = c(100L, 200L), label = c("CS A", "CS B"), category = "condition"),
    atlasConnection = csm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))
  )
  partial_conn <- list(getConceptSetDefinition = function(conceptSetId) {
    if (conceptSetId == 100L) stop("ATLAS unreachable")
    list(expression = jsons$v2, saveName = "atlas_cs_200")
  })

  testthat::expect_warning(
    suppressMessages(capture.output(
      res <- manifest$checkAtlasConceptSets(atlasConnection = partial_conn, stopOnError = FALSE)
    )),
    regexp = "Failed to fetch ATLAS concept set 100"
  )
  testthat::expect_equal(res$atlasId, 200L)
  testthat::expect_warning(
    suppressMessages(capture.output(
      manifest$updateAtlasConceptSets(atlasConnection = partial_conn, stopOnError = FALSE)
    )),
    regexp = "Failed to fetch ATLAS concept set 100"
  )
})

# ── File staging (#158) ───────────────────────────────────────────────────────

# Testing: addConceptSetFile() stages the caller's file into
# inputs/conceptSets/json/ under a label-derived name and registers the copy,
# so a row never points outside the study repo.
testthat::test_that("addConceptSetFile stages a file registered from outside the repo", {
  setup <- csm_test_new_manifest("csm-stage-outside")

  outside_dir <- fs::dir_create(fs::file_temp(pattern = "picard-cs-outside-"))
  outside_json <- fs::path(outside_dir, "scratch_expression.json")
  readr::write_lines('{"items":[]}', outside_json)

  suppressMessages(setup$manifest$addConceptSetFile(
    filePath = as.character(outside_json), label = "Outside Concept Set"
  ))

  registered <- setup$manifest$getManifest()[[1]]$getFilePath()
  rel <- fs::path_rel(registered, start = setup$root)

  testthat::expect_false(startsWith(as.character(rel), ".."))
  testthat::expect_identical(
    as.character(rel), "inputs/conceptSets/json/outside_concept_set.json"
  )
  testthat::expect_true(fs::file_exists(registered))

  # The analyst's original is untouched.
  testthat::expect_true(fs::file_exists(outside_json))
})

# Testing: two concept set labels reducing to one filename are rejected, and the
# first concept set's expression survives.
testthat::test_that("concept set labels colliding on a filename are rejected", {
  setup <- csm_test_new_manifest("csm-stage-collision")

  src_dir <- fs::dir_create(fs::file_temp(pattern = "picard-cs-src-"))
  src <- fs::path(src_dir, "expression.json")
  readr::write_lines('{"items":[]}', src)

  suppressMessages(setup$manifest$addConceptSetFile(
    filePath = as.character(src), label = "Statins high intensity"
  ))
  registered <- setup$manifest$getManifest()[[1]]$getFilePath()
  before <- readr::read_file(registered)

  testthat::expect_error(
    suppressMessages(setup$manifest$addConceptSetFile(
      filePath = as.character(src), label = "Statins (high intensity)"
    )),
    regexp = "would\\s+overwrite"
  )

  testthat::expect_identical(readr::read_file(registered), before)
  testthat::expect_equal(setup$manifest$nConceptSets(), 1L)
})


# Testing: a duplicate label fails the same way in both manifests. Before this,
# addConceptSetFile() had no label check at all — the duplicate fell through to
# destination_for()'s filename-collision guard, which reported it as a staging
# problem and emitted the nonsense hint that "Dup Label" and "Dup Label" differ
# only in characters snake_case drops. addCirceCohort() has always checked the
# label first; this pins the two to one message shape.
testthat::test_that("a duplicate label is reported as a label collision, not a filename collision", {
  setup <- csm_test_new_manifest("label-unique-parity")

  csm_test_add_file(setup, label = "Dup Label")

  err <- tryCatch(
    suppressMessages(csm_test_add_file(setup, label = "Dup Label")),
    error = function(e) conditionMessage(e)
  )

  testthat::expect_match(err, "already in use by concept set 1", fixed = TRUE)
  # the staging guard must not be what fires
  testthat::expect_no_match(err, "would overwrite", fixed = TRUE)
  testthat::expect_no_match(err, "snake_case", fixed = TRUE)

  # and nothing was registered on the rejected call
  testthat::expect_equal(nrow(setup$manifest$tabulateManifest(filter = "all")), 1L)
})

# Purpose: Two distinct valid concept-set JSON payloads WITHOUT needing Capr, for
# use as fake ATLAS payloads. A CIRCE concept-set expression is exactly the inner
# `expression` object of a cohort's ConceptSets entry, so the existing cohort
# fixtures supply one each. Prefer this over csm_test_atlas_fixture_jsons() in new
# tests: that helper skips wherever {Capr} is absent, which silently took the
# concept-set half of a lockstep pair out of the suite.
csm_test_atlas_fixture_jsons_no_capr <- function() {
  paths <- c(v1 = testthat::test_path("test_files", "ckd.json"),
             v2 = testthat::test_path("test_files", "t2d.json"))
  testthat::skip_if_not(all(fs::file_exists(paths)), message = "Missing CIRCE test fixtures")

  extract <- function(path) {
    parsed <- jsonlite::fromJSON(path, simplifyVector = FALSE)
    as.character(jsonlite::toJSON(parsed$ConceptSets[[1]]$expression, auto_unbox = TRUE))
  }

  ll <- list(v1 = extract(paths[["v1"]]), v2 = extract(paths[["v2"]]))
  return(ll)
}

# --- #121: relabelling an ATLAS-sourced asset on re-import ---------------------

# Testing: the reported bug, through the route Katy actually used. A load file
# whose label changed since the last import must relabel in place, not abort.
# importAtlasConceptSets() classifies rows by atlasId, so the renamed row is
# correctly seen as "active" — but it then delegated to addAtlasConceptSet(),
# which dispatched on label, missed, and hit the duplicate guard.
testthat::test_that("importAtlasConceptSets relabels a registered concept set when stopIfExists = FALSE", {
  setup <- csm_test_new_manifest("atlas-rename-import")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("5104" = jsons$v1))

  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 5104L, label = "Old GLP-1 label", category = "drug_exposure"),
    atlasConnection = conn
  ))
  before <- manifest$tabulateManifest(filter = "active")

  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 5104L, label = "Class GLP-1 receptor agonists", category = "drug_exposure"),
    atlasConnection = conn,
    stopIfExists = FALSE
  ))

  after <- manifest$tabulateManifest(filter = "active")
  testthat::expect_equal(nrow(after), 1L)
  testthat::expect_equal(as.integer(after$id[1]), as.integer(before$id[1]))
  testthat::expect_equal(after$label[1], "Class GLP-1 receptor agonists")
  testthat::expect_equal(after$file_path[1], before$file_path[1])
})

# Testing: the same on the single-add route, lockstep with addAtlasCohort().
testthat::test_that("addAtlasConceptSet relabels a registered ATLAS concept set when stopIfExists = FALSE", {
  setup <- csm_test_new_manifest("atlas-rename-cs")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasConceptSet(
    atlasId = 100L, label = "Old Label", category = "init", atlasConnection = conn
  ))

  suppressMessages(manifest$addAtlasConceptSet(
    atlasId = 100L, label = "New Label", category = "init",
    atlasConnection = conn, stopIfExists = FALSE
  ))

  after <- manifest$tabulateManifest(filter = "active")
  testthat::expect_equal(nrow(after), 1L)
  testthat::expect_equal(as.integer(after$id[1]), 1L)
  testthat::expect_equal(after$label[1], "New Label")
})

# Testing: stopIfExists = TRUE still refuses, with advice that now works.
testthat::test_that("addAtlasConceptSet still refuses a relabelled re-import when stopIfExists = TRUE", {
  setup <- csm_test_new_manifest("atlas-rename-cs-guard")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasConceptSet(
    atlasId = 100L, label = "Old Label", category = "init", atlasConnection = conn
  ))

  err <- tryCatch(
    suppressMessages(manifest$addAtlasConceptSet(
      atlasId = 100L, label = "New Label", category = "init", atlasConnection = conn
    )),
    error = function(e) conditionMessage(e)
  )

  testthat::expect_match(err, "already registered as concept set 1", fixed = TRUE)
  testthat::expect_match(err, "stopIfExists = FALSE", fixed = TRUE)
  testthat::expect_match(err, "never changes a label", fixed = TRUE)
})

# Testing: private-layer hardening (#167) for ConceptSetManifest in lockstep
# with CohortManifest — early return on empty load, transactional ID allocation,
# and bound parameters in tag queries.
testthat::test_that("empty ConceptSetManifest loads to zero-length .manifest via early return", {
  setup <- csm_test_new_manifest("mgmt-cs-empty-load")
  manifest <- setup$manifest
  priv <- manifest$.__enclos_env__$private

  # Behaviour, not source text -- see the note on the cohort-side equivalent.
  res <- priv$load_manifest_from_db()
  testthat::expect_null(res)
  testthat::expect_length(manifest$getManifest(), 0L)
})

testthat::test_that("insert_concept_set allocates sequential IDs inside a transaction", {
  setup <- csm_test_new_manifest("mgmt-cs-insert-tx")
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
      csm_test_add_file(setup, label = "Tx CS 1", category = "condition_occurrence")
      csm_test_add_file(setup, label = "Tx CS 2", category = "condition_occurrence")
    }
  )

  testthat::expect_equal(tx_calls, 2L)
  tbl <- manifest$tabulateManifest()
  testthat::expect_equal(sort(tbl$id), c(1L, 2L))
})

testthat::test_that("ConceptSetManifest tag methods bind parameters and removeConceptSetTag returns early when missing", {
  setup <- csm_test_new_manifest("mgmt-cs-tags-bound")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Tag CS", category = "condition_occurrence")
  cs_id <- manifest$tabulateManifest()$id[[1]]

  seen_selects <- list()
  real_get_query <- DBI::dbGetQuery
  testthat::with_mocked_bindings(
    dbGetQuery = function(conn, statement, ...) {
      if (grepl("SELECT tags FROM concept_set_manifest", statement, fixed = TRUE)) {
        seen_selects[[length(seen_selects) + 1L]] <<- list(statement = statement, dots = list(...))
      }
      real_get_query(conn, statement, ...)
    },
    .package = "DBI",
    {
      manifest$addConceptSetTag(cs_id, "owner", "alice")
      testthat::expect_equal(manifest$getConceptSetTags(cs_id)$owner, "alice")
      manifest$modifyConceptSetTagValue(cs_id, "owner", "bob")
      manifest$mergeTagsIntoConceptSet(cs_id, list(stage = "qa"))
      msgs <- testthat::capture_messages(manifest$removeConceptSetTag(cs_id, "missing_tag"))
      testthat::expect_false(any(grepl("Removed tag", msgs, fixed = TRUE)))
      manifest$removeConceptSetTag(cs_id, "owner")
    }
  )

  testthat::expect_equal(length(seen_selects), 6L)
  for (call_info in seen_selects) {
    testthat::expect_match(call_info$statement, "WHERE id = \\?")
    testthat::expect_true(length(call_info$dots) >= 1L)
  }

})

# Testing: the hash-format re-baseline, in lockstep with the cohort manifest
# (see test-CohortManifest-lifecycle.R for the reasoning). A row written before
# picard switched to prefixed SHA-256 must be rewritten quietly rather than
# reported as an edit to a definition nobody touched. Deliberately uses the
# Capr-free fixture so this is exercised wherever the suite runs.
testthat::test_that("a legacy-format concept set hash is re-baselined without reporting drift", {
  setup <- csm_test_new_manifest("csm-rebaseline-silent")
  manifest <- setup$manifest
  csm_test_add_file(setup, "Legacy Hashed")

  row <- csm_test_get_manifest_row(manifest, "Legacy Hashed")
  disk_path <- csm_test_resolve_path(manifest, row$file_path[[1]])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE concept_set_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(disk_path)), row$id[[1]])
  )
  DBI::dbDisconnect(conn)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_equal(
    results$action[results$label == "Legacy Hashed"],
    "hash_rebaselined"
  )

  after <- csm_test_get_manifest_row(manifest, "Legacy Hashed")
  testthat::expect_equal(after$hash[[1]], manifest_file_hash(disk_path))
  testthat::expect_equal(after$status[[1]], "active")
})

# Testing: the compatibility path does not blunt real drift detection.
testthat::test_that("a legacy-format concept set hash still reports drift when the file changed", {
  setup <- csm_test_new_manifest("csm-rebaseline-drift")
  manifest <- setup$manifest
  csm_test_add_file(setup, "Legacy Edited")

  row <- csm_test_get_manifest_row(manifest, "Legacy Edited")
  disk_path <- csm_test_resolve_path(manifest, row$file_path[[1]])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE concept_set_manifest SET hash = ? WHERE id = ?",
    list(rlang::hash(readr::read_file(disk_path)), row$id[[1]])
  )
  DBI::dbDisconnect(conn)
  readr::write_file('{"items":[{"concept":{"CONCEPT_ID":1}}]}', disk_path)

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_equal(
    results$action[results$label == "Legacy Edited"],
    "hash_updated"
  )
})

# Testing: a second sync after a re-baseline is a pure read, so the sqlite file
# does not churn on every pipeline run.
testthat::test_that("a re-baselined concept set row is unchanged on the next sync", {
  setup <- csm_test_new_manifest("csm-rebaseline-idempotent")
  manifest <- setup$manifest
  csm_test_add_file(setup, "Legacy Twice")

  row <- csm_test_get_manifest_row(manifest, "Legacy Twice")
  disk_path <- csm_test_resolve_path(manifest, row$file_path[[1]])

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(
    conn,
    "UPDATE concept_set_manifest SET hash = ? WHERE id = ?",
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

# --- #165 H6: the ATLAS round trip hashes the file it wrote -------------------

# Testing: the stored hash and the file it describes cannot disagree. The four
# ATLAS sites used to hash a hand-built guess at the write ("append \n to mimic
# readr::write_lines()") instead of the file. That guess happened to be exact,
# but only while write_lines() keeps behaving that way -- and a stored hash that
# disagreed with its own file would be "corrected" by the next syncManifest(),
# which is the churn #132 reported. Hashing after the write makes the agreement
# structural. Capr-free so it runs everywhere.
testthat::test_that("updateAtlasConceptSets stores a hash matching the file it wrote", {
  setup <- csm_test_new_manifest("atlas-update-hash-after-write")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()

  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 5104L, label = "Round Trip", category = "drug_exposure"),
    atlasConnection = csm_test_fake_atlas_connection(list("5104" = jsons$v1))
  ))

  # The remote definition changes, so the update path writes and rehashes.
  suppressMessages(manifest$updateAtlasConceptSets(
    atlasConnection = csm_test_fake_atlas_connection(list("5104" = jsons$v2))
  ))

  row <- csm_test_get_manifest_row(manifest, "Round Trip")
  disk_path <- csm_test_resolve_path(manifest, row$file_path[[1]])

  testthat::expect_equal(row$hash[[1]], manifest_file_hash(disk_path))
  testthat::expect_true(manifest_hash_is_current(row$hash[[1]]))
})

# Testing: the follow-on property that matters operationally. Because the
# stored hash now describes the file exactly, a sync straight after an ATLAS
# update has nothing to reconcile -- no phantom hash_updated, no sqlite churn.
testthat::test_that("a sync right after an ATLAS update reports no drift", {
  setup <- csm_test_new_manifest("atlas-update-then-sync")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()

  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 5104L, label = "Sync After", category = "drug_exposure"),
    atlasConnection = csm_test_fake_atlas_connection(list("5104" = jsons$v1))
  ))
  suppressMessages(manifest$updateAtlasConceptSets(
    atlasConnection = csm_test_fake_atlas_connection(list("5104" = jsons$v2))
  ))

  results <- suppressMessages(manifest$syncManifest(orphanAction = "warn"))

  testthat::expect_equal(
    results$action[results$label == "Sync After"],
    "unchanged"
  )
})

# Testing: the read-only compare path agrees with the update path. checkAtlas*
# reports hasChanged without writing anything, so it has to hash a throwaway
# copy made by the real write call. If it disagreed with updateAtlas*, "CHANGED"
# would be reported for definitions the update path then treats as identical.
testthat::test_that("checkAtlasConceptSets agrees with the stored hash for an unchanged definition", {
  setup <- csm_test_new_manifest("atlas-check-agreement")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("5104" = jsons$v1))

  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(atlasId = 5104L, label = "Check Me", category = "drug_exposure"),
    atlasConnection = conn
  ))

  # Same definition back from ATLAS: not a change.
  res <- suppressMessages(manifest$checkAtlasConceptSets(atlasConnection = conn))
  testthat::expect_false(res$hasChanged[res$label == "Check Me"])
  testthat::expect_equal(
    res$remoteHash[res$label == "Check Me"],
    res$localHash[res$label == "Check Me"]
  )

  # A different definition is.
  res2 <- suppressMessages(manifest$checkAtlasConceptSets(
    atlasConnection = csm_test_fake_atlas_connection(list("5104" = jsons$v2))
  ))
  testthat::expect_true(res2$hasChanged[res2$label == "Check Me"])
})

# --- #168: the ATLAS import index (lockstep with CohortManifest) --------------

testthat::test_that("importAtlasConceptSets scans the manifest once regardless of row count", {
  setup <- csm_test_new_manifest("csm-atlas-index-bounded")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()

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

  conn <- csm_test_fake_atlas_connection(list(
    "100" = jsons$v1, "200" = jsons$v2, "300" = jsons$v1
  ))
  suppressMessages(manifest$importAtlasConceptSets(
    conceptSetsLoad = data.frame(
      atlasId = c(100L, 200L, 300L),
      label = c("One", "Two", "Three"),
      category = "drug_exposure",
      stringsAsFactors = FALSE
    ),
    atlasConnection = conn
  ))

  testthat::expect_equal(scans, 1L)
  testthat::expect_equal(nrow(csm_test_all_rows(manifest)), 3L)
})

testthat::test_that("importAtlasConceptSets rejects duplicate atlasIds and labels in the load file", {
  setup <- csm_test_new_manifest("csm-atlas-dup")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("100" = jsons$v1, "200" = jsons$v2))

  testthat::expect_error(
    suppressMessages(manifest$importAtlasConceptSets(
      conceptSetsLoad = data.frame(
        atlasId = c(100L, 100L), label = c("A", "B"),
        category = "drug_exposure", stringsAsFactors = FALSE
      ),
      atlasConnection = conn
    )),
    "same ATLAS id more than once"
  )

  testthat::expect_error(
    suppressMessages(manifest$importAtlasConceptSets(
      conceptSetsLoad = data.frame(
        atlasId = c(100L, 200L), label = c("Same", "Same"),
        category = "drug_exposure", stringsAsFactors = FALSE
      ),
      atlasConnection = conn
    )),
    "same label more than once"
  )

  testthat::expect_equal(nrow(csm_test_all_rows(manifest)), 0L)
})

testthat::test_that("addAtlasConceptSet still guards duplicates without a prebuilt index", {
  setup <- csm_test_new_manifest("csm-atlas-no-index")
  manifest <- setup$manifest
  jsons <- csm_test_atlas_fixture_jsons_no_capr()
  conn <- csm_test_fake_atlas_connection(list("100" = jsons$v1))

  suppressMessages(manifest$addAtlasConceptSet(
    atlasId = 100L, label = "Solo", category = "drug_exposure", atlasConnection = conn
  ))

  testthat::expect_error(
    suppressMessages(manifest$addAtlasConceptSet(
      atlasId = 100L, label = "Solo Again", category = "drug_exposure", atlasConnection = conn
    )),
    "already registered"
  )
})

# Testing: a duplicate file_path is reported as a cli message naming the row that
# owns the path, not as a raw DBI constraint error. The partial unique index
# catches the duplicate too, but only after staging has already copied a file,
# and it reports "UNIQUE constraint failed" with no indication of which entry is
# in the way. CohortManifest has checked this in R since it grew
# validate_filepath_unique(); this is the concept-set side catching up.
#
# destination_for()'s filename-collision guard fires first on the ordinary
# route — two labels reducing to one filename — so the case this covers is a
# stored path that the guard cannot see, here produced by rewriting a row's
# file_path directly in sqlite.
testthat::test_that("a duplicate file path is reported against the entry that owns it", {
  setup <- csm_test_new_manifest("filepath-unique-parity")

  csm_test_add_file(setup, label = "Owner")
  csm_test_add_file(setup, label = "Other")

  # Point the second row at the first row's file, the collision destination_for()
  # cannot detect because the two labels give different filenames.
  owned <- csm_test_get_manifest_row(setup$manifest, "Owner")$file_path
  csm_test_set_stored_path(setup$manifest, id = 2L, path = "inputs/conceptSets/json/free.json")

  err <- tryCatch(
    suppressMessages(setup$manifest$.__enclos_env__$private$validate_filepath_unique(owned)),
    error = function(e) conditionMessage(e)
  )
  # cli wraps to the console width, so compare on one line
  err <- gsub("\\s+", " ", err)

  testthat::expect_match(err, "already registered to concept set 1", fixed = TRUE)
  testthat::expect_no_match(err, "UNIQUE constraint", fixed = TRUE)
})

# Testing: both manifests resolve a label or a file_path to an id through one
# shared lookup, and differ only in which statuses count as registered. A method
# added to one class without the other is what this guards against.
testthat::test_that("the registered-id lookup answers both items in both manifests", {
  csm_setup <- csm_test_new_manifest("registered-id-lookup")
  csm_test_add_file(csm_setup, label = "Metformin")
  csm_private <- csm_setup$manifest$.__enclos_env__$private

  cm_setup <- cm_test_new_manifest("registered-id-lookup")
  suppressMessages(
    cm_test_add_sql_cohort(cm_setup$manifest, cm_setup$paths, label = "Diabetes")
  )
  cm_private <- cm_setup$manifest$.__enclos_env__$private

  lookups <- list(
    conceptSet = list(
      private = csm_private,
      label = "Metformin",
      file_path = csm_test_get_manifest_row(csm_setup$manifest, "Metformin")$file_path
    ),
    cohort = list(
      private = cm_private,
      label = "Diabetes",
      file_path = cm_test_get_manifest_row(cm_setup$manifest, "Diabetes")$file_path
    )
  )

  for (kind in names(lookups)) {
    this <- lookups[[kind]]

    testthat::expect_equal(
      this$private$find_registered_id(item = "label", value = this$label),
      1L,
      info = kind
    )
    testthat::expect_equal(
      this$private$find_registered_id(item = "file_path", value = this$file_path),
      1L,
      info = kind
    )
    testthat::expect_true(
      is.na(this$private$find_registered_id(item = "label", value = "not registered")),
      info = kind
    )
    # Only the two columns the manifest keeps unique may be matched on
    testthat::expect_error(
      this$private$find_registered_id(item = "tags", value = "x"),
      info = kind
    )
  }
})

# Testing: a soft-deleted row releases its label and file path in both manifests.
# The lookup is scoped to registered statuses, so a 'deleted' row must not block
# a re-registration -- which is also what the partial unique indexes allow.
testthat::test_that("a deleted entry no longer owns its label or file path", {
  setup <- csm_test_new_manifest("registered-id-after-delete")
  csm_test_add_file(setup, label = "Transient")
  owned <- csm_test_get_manifest_row(setup$manifest, "Transient")$file_path
  private <- setup$manifest$.__enclos_env__$private

  suppressMessages(setup$manifest$deleteConceptSet(1L, confirm = TRUE))

  testthat::expect_true(is.na(private$find_registered_id(item = "label", value = "Transient")))
  testthat::expect_true(is.na(private$find_registered_id(item = "file_path", value = owned)))
})

# Testing: tabulateManifest keeps tag names when a stored JSON value is null.
# The lockstep counterpart of the cohort test in test-CohortManifest-review.R.
# Before the two classes shared manifest_format_tags(), the concept-set side
# built tag_value with unlist(), which drops a NULL element -- so tag_value came
# out shorter than tag_name and the tibble() call failed outright with "columns
# must have compatible sizes". The cohort side had always mapped each value
# individually; having no concept-set test is why the difference survived.
testthat::test_that("tabulateManifest preserves concept set tags with null values", {
  setup <- csm_test_new_manifest("tabulate-null-tags")
  csm_test_add_file(setup, label = "Metformin")

  setup$manifest$updateConceptSetTags(
    1L,
    list(class = "biguanide", ingredient = NA_character_)
  )

  out <- suppressMessages(setup$manifest$tabulateManifest(filter = "active"))
  tags <- out$tags[[which(out$id == 1L)]]

  testthat::expect_equal(tags$tag_name, c("class", "ingredient"))
  testthat::expect_equal(tags$tag_value[[1]], "biguanide")
  testthat::expect_true(is.na(tags$tag_value[[2]]))
})

# Testing: both manifests tabulate through one shared helper, so the tags
# reshaping is identical and only the columns and the registered statuses differ.
testthat::test_that("tabulateManifest is shared, differing only in columns and statuses", {
  csm_setup <- csm_test_new_manifest("tabulate-parity")
  csm_test_add_file(csm_setup, label = "Metformin")
  csm_setup$manifest$updateConceptSetTags(1L, list(route = "oral"))

  cm_setup <- cm_test_seed_manifest_for_queries("tabulate-parity")

  # The cohort-only columns are the derived tier and the source routes, which
  # concept sets legitimately do not have. `status` is on both.
  cs_cols <- names(csm_setup$manifest$tabulateManifest(tags_format = "json"))
  cm_cols <- names(cm_setup$manifest$tabulateManifest(tags_format = "json"))

  testthat::expect_setequal(
    setdiff(cm_cols, cs_cols),
    c("source_type", "cohort_type", "depends_on")
  )
  testthat::expect_equal(setdiff(cs_cols, cm_cols), character(0))
  testthat::expect_true("status" %in% cs_cols)

  # Identical tags reshaping on both sides
  for (manifest in list(csm_setup$manifest, cm_setup$manifest)) {
    nested <- suppressMessages(manifest$tabulateManifest(tags_format = "nested"))
    testthat::expect_true(is.list(nested$tags))
    testthat::expect_named(nested$tags[[1]], c("tag_name", "tag_value"))

    json <- suppressMessages(manifest$tabulateManifest(tags_format = "json"))
    testthat::expect_true(is.character(json$tags))

    wide <- suppressMessages(manifest$tabulateManifest(tags_format = "wide"))
    testthat::expect_false("tags" %in% names(wide))
    testthat::expect_true(any(grepl("^tags_list_", names(wide))))
  }

  # `filter = "active"` follows each table's registered statuses: 'stale' is a
  # cohort filter only, and ConceptSetManifest does not offer it.
  testthat::expect_error(
    suppressMessages(csm_setup$manifest$tabulateManifest(filter = "stale")),
    regexp = "should be one of"
  )
  testthat::expect_equal(
    nrow(suppressMessages(cm_setup$manifest$tabulateManifest(filter = "stale"))),
    0L
  )
})

# Testing: the three type-agnostic reporting methods now exist on both classes
# (#161 item 7) and route through one shared implementation, so a concept set
# manifest reports in the same shape a cohort manifest does.
testthat::test_that("statusReport, print and reloadFromDb exist and work on ConceptSetManifest", {
  setup <- csm_test_new_manifest("item7-reporting")
  manifest <- setup$manifest

  # Empty manifest: the report must still hand back the documented shape, since
  # callers index its columns. This is what CohortManifest$statusReport() used to
  # get wrong by falling through its empty branch.
  empty <- suppressMessages(manifest$statusReport())
  testthat::expect_s3_class(empty, "tbl_df")
  testthat::expect_equal(nrow(empty), 0L)
  testthat::expect_named(empty, c("id", "label", "category", "status"))
  testthat::expect_true(is.integer(empty$id))

  csm_test_add_file(setup, label = "Metformin")
  csm_test_add_file(setup, label = "Insulin")

  filled <- suppressMessages(manifest$statusReport())
  testthat::expect_equal(nrow(filled), 2L)
  testthat::expect_named(filled, c("id", "label", "category", "status"))
  testthat::expect_true(all(filled$status == "active"))
  # The cohort-only columns must NOT appear: concept sets have no source route
  # and no dependency graph.
  testthat::expect_false(any(c("source_type", "depends_on") %in% names(filled)))

  # print() returns self invisibly, so printing stays chainable
  printed <- suppressMessages(manifest$print())
  testthat::expect_identical(printed, manifest)
  testthat::expect_false(withVisible(suppressMessages(manifest$print()))$visible)

  # reloadFromDb() rebuilds the in-memory list and returns self invisibly
  reloaded <- suppressMessages(manifest$reloadFromDb())
  testthat::expect_identical(reloaded, manifest)
  testthat::expect_equal(length(manifest$getManifest()), 2L)
})

# Testing: statusReport() reports each table's registered statuses. A deleted
# concept set drops out; a stale cohort stays in and is labelled.
testthat::test_that("statusReport covers each manifest's registered statuses", {
  setup <- csm_test_new_manifest("item7-statuses")
  csm_test_add_file(setup, label = "Keep")
  csm_test_add_file(setup, label = "Drop")
  suppressMessages(setup$manifest$deleteConceptSet(2L, confirm = TRUE))

  report <- suppressMessages(setup$manifest$statusReport())
  testthat::expect_equal(report$label, "Keep")

  # The cohort side's registered set includes 'stale', so a stale row is still
  # reported -- the intentional deviation, exercised rather than assumed.
  cm_setup <- cm_test_seed_manifest_for_queries("item7-statuses")
  conn <- DBI::dbConnect(RSQLite::SQLite(), cm_setup$manifest$getDbPath())
  DBI::dbExecute(conn, "UPDATE cohort_manifest SET status = 'stale' WHERE id = 2")
  DBI::dbDisconnect(conn)

  cm_report <- suppressMessages(cm_setup$manifest$statusReport())
  testthat::expect_true("stale" %in% cm_report$status)
  testthat::expect_true(all(c("source_type", "depends_on") %in% names(cm_report)))
  # depends_on is rendered for reading, not left as raw JSON
  testthat::expect_true(is.character(cm_report$depends_on))
})

# Testing: print() writes to stdout, not the message stream. cli's cli_h1() /
# cli_bullets() emit to stderr, which is right for messaging and wrong for a
# print method -- it makes `capture.output(print(x))` come back empty, which is
# how print methods get tested and redirected. manifest_print_summary() uses
# cli's cat_*() family for that reason; this pins it for both classes.
testthat::test_that("print writes to stdout for both manifests", {
  setup <- csm_test_new_manifest("print-stdout")
  csm_test_add_file(setup, label = "Metformin")

  cs_out <- utils::capture.output(print(setup$manifest))
  testthat::expect_true(any(grepl("ConceptSetManifest", cs_out)))
  testthat::expect_true(any(grepl("Total concept sets: 1", cs_out, fixed = TRUE)))
  testthat::expect_true(any(grepl("Metformin", cs_out)))
  # no stale tier for concept sets
  testthat::expect_false(any(grepl("Stale", cs_out)))

  cm_setup <- cm_test_seed_manifest_for_queries("print-stdout")
  cm_out <- utils::capture.output(print(cm_setup$manifest))
  testthat::expect_true(any(grepl("CohortManifest", cm_out)))
  testthat::expect_true(any(grepl("Stale (awaiting regeneration)", cm_out, fixed = TRUE)))
})

# Testing: #161 item 3. The "label in use" abort had seven copies across the two
# classes -- the uniqueness validators, both metadata-update paths and three
# upsert gates -- which is how the two drifted into reporting the same mistake
# differently. They now share one message and one query. The query gained an
# `excludeId` so a rename can ask "taken by anyone *else*" with the same code an
# add uses to ask "taken at all"; without it the update path needed its own SQL.
testthat::test_that("label uniqueness is reported identically across every route", {
  setup <- csm_test_new_manifest("label-unique-routes")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Metformin")
  csm_test_add_file(setup, label = "Insulin")

  grab <- function(expr) {
    msg <- tryCatch({
      force(expr)
      NA_character_
    }, error = function(e) gsub("\\s+", " ", conditionMessage(e)))
    return(msg)
  }

  # add route and rename route must produce the same sentence
  on_add <- grab(suppressMessages(csm_test_add_file(setup, label = "Metformin")))
  on_rename <- grab(suppressMessages(manifest$updateConceptSetLabel(2L, "Metformin")))

  testthat::expect_match(on_add, "Label 'Metformin' is already in use by concept set 1", fixed = TRUE)
  testthat::expect_identical(on_add, on_rename)

  # excludeId: an entry may keep its own label
  testthat::expect_no_error(
    suppressMessages(manifest$updateConceptSetLabel(2L, "Insulin"))
  )
  # and may take a free one
  testthat::expect_no_error(
    suppressMessages(manifest$updateConceptSetLabel(2L, "Glargine"))
  )
  testthat::expect_equal(
    suppressMessages(manifest$statusReport())$label,
    c("Metformin", "Glargine")
  )

  # a soft-deleted entry releases its label
  suppressMessages(manifest$deleteConceptSet(1L, confirm = TRUE))
  testthat::expect_no_error(suppressMessages(csm_test_add_file(setup, label = "Metformin")))
})

# Testing: the cohort side reports the same way, and its stale rows still own
# their label -- the exclusion query has to respect each table's registered
# statuses, not just 'active'.
testthat::test_that("a stale cohort still owns its label against a rename", {
  setup <- cm_test_seed_manifest_for_queries("label-unique-stale")
  manifest <- setup$manifest

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  DBI::dbExecute(conn, "UPDATE cohort_manifest SET status = 'stale' WHERE id = 1")
  DBI::dbDisconnect(conn)

  held <- cm_test_get_manifest_row(manifest, "Chronic Kidney Disease")$label[[1]]

  testthat::expect_error(
    suppressMessages(manifest$updateCohortLabel(2L, held)),
    regexp = "already in use by cohort 1"
  )

  # same wording as the concept-set side, with only the noun swapped
  msg <- tryCatch(
    suppressMessages(manifest$updateCohortLabel(2L, held)),
    error = function(e) gsub("\\s+", " ", conditionMessage(e))
  )
  testthat::expect_match(
    msg,
    "Label 'Chronic Kidney Disease' is already in use by cohort 1",
    fixed = TRUE
  )
})

# Testing: #161 item 8. The entry-tibble resolvers were cohort-only. They are
# the better input route -- a queried row carries its label, so a method can
# name what it operated on and a mistyped id cannot silently select a different
# entry -- so both classes now have them, over one shared implementation.
testthat::test_that("entry resolvers work on ConceptSetManifest and name its own query methods", {
  setup <- csm_test_new_manifest("entry-resolvers")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Metformin")
  csm_test_add_file(setup, label = "Insulin")

  private <- manifest$.__enclos_env__$private
  entries <- suppressMessages(manifest$tabulateManifest(tags_format = "json"))

  testthat::expect_equal(private$resolve_multi_entry_ids(entries, "e", 2L), c(1L, 2L))
  testthat::expect_equal(private$resolve_single_entry_id(entries[1, ], "e"), 1L)
  testthat::expect_null(private$resolve_single_entry_id(NULL, "e"))
  testthat::expect_null(private$resolve_multi_entry_ids(NULL, "e"))

  # a non-tibble, a missing id column, and the wrong row count each name the arg
  testthat::expect_error(private$resolve_single_entry_id(1L, "conceptSetEntries"), "conceptSetEntries")
  testthat::expect_error(private$resolve_single_entry_id(data.frame(label = "x"), "e"), "missing required column")
  testthat::expect_error(private$resolve_single_entry_id(entries, "e"), "has 2 rows")
  testthat::expect_error(private$resolve_multi_entry_ids(entries[1, ], "e", 2L), "expected at least 2")

  # the hint points at the concept-set query methods, not the cohort ones
  msg <- tryCatch(
    private$resolve_multi_entry_ids(1L, "conceptSetEntries"),
    error = function(e) gsub("\\s+", " ", conditionMessage(e))
  )
  testthat::expect_match(msg, "queryConceptSetsByTag", fixed = TRUE)
  testthat::expect_no_match(msg, "queryCohortsByTag", fixed = TRUE)

  # combineConceptSets() now offers the entry route alongside the id route
  testthat::expect_true("conceptSetEntries" %in% names(formals(manifest$combineConceptSets)))
})

# Testing: #161 item 9. viewManifest() took different parameters and used a
# different renderer on each class. Both now take (filter, tags_format,
# tagDelimiter) and render with DT::datatable().
testthat::test_that("viewManifest has one signature and one renderer on both classes", {
  setup <- csm_test_new_manifest("view-parity")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Metformin")
  manifest$updateConceptSetTags(1L, list(class = "biguanide", route = "oral"))

  cm_setup <- cm_test_seed_manifest_for_queries("view-parity")

  for (m in list(manifest, cm_setup$manifest)) {
    args <- names(formals(m$viewManifest))
    testthat::expect_equal(args, c("filter", "tags_format", "tagDelimiter"))

    # "nested" is flattened for display: DT cannot render a list column, so the
    # viewer shows readable pairs while tabulateManifest() keeps the tibble.
    nested <- suppressMessages(m$viewManifest(tags_format = "nested"))
    testthat::expect_true(is.character(nested$tags))
    testthat::expect_true("status" %in% names(nested))

    json <- suppressMessages(m$viewManifest(tags_format = "json"))
    testthat::expect_true(is.character(json$tags))

    wide <- suppressMessages(m$viewManifest(tags_format = "wide"))
    testthat::expect_false("tags" %in% names(wide))
  }

  # the delimiter applies to the flattened form
  shown <- suppressMessages(manifest$viewManifest(tags_format = "nested", tagDelimiter = " ; "))
  testthat::expect_match(shown$tags[[1]], "class: biguanide ; route: oral", fixed = TRUE)
})

# --- #177: the delete path -------------------------------------------------

# Purpose: Make a manifest's sqlite file unwritable so the next UPDATE fails for
# real, rather than stubbing the method. Permissions are restored when the
# calling test exits, so a failing expectation cannot leave an unwritable file
# behind in tempdir().
csm_test_with_readonly_db <- function(manifest, env = parent.frame()) {
  db <- manifest$getDbPath()
  before <- fs::file_info(db)$permissions
  fs::file_chmod(db, "a-w")
  withr::defer(fs::file_chmod(db, before), envir = env)

  return(invisible(db))
}

# Testing: a delete leaves no reader disagreeing with the database (#177).
# deleteConceptSet() used to soft-delete the row and unlink the file without
# refreshing private$.manifest, so the memory-backed readers kept reporting the
# entry -- and getConceptSetById() handed back a live def whose file was gone.
# The object answered the same question two ways depending on which reader was
# asked, with no public way to repair it until #161 added reloadFromDb().
testthat::test_that("deleting a concept set leaves no reader disagreeing with the database", {
  setup <- csm_test_new_manifest("csm-delete-refresh")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Keep")
  csm_test_add_file(setup, label = "Drop")

  # The registered path, not the helper's source path: addConceptSetFile() stages
  # a copy named from the label (M2), so the two differ by case here.
  registered <- csm_test_resolve_path(
    manifest, csm_test_get_manifest_row(manifest, "Drop")$file_path[[1]]
  )
  testthat::expect_true(fs::file_exists(registered))

  deleted <- suppressMessages(manifest$deleteConceptSet(2L, confirm = TRUE))

  testthat::expect_equal(deleted, 2L)
  testthat::expect_false(fs::file_exists(registered))

  # memory-backed readers
  testthat::expect_equal(manifest$nConceptSets(), 1L)
  testthat::expect_length(manifest$getManifest(), 1L)
  testthat::expect_null(suppressMessages(manifest$getConceptSetById(2L)))

  # sqlite-backed readers, and the same object reopened: all three agree
  testthat::expect_equal(suppressMessages(manifest$statusReport())$label, "Keep")
  reopened <- suppressMessages(ConceptSetManifest$new(dbPath = manifest$getDbPath()))
  testthat::expect_equal(length(manifest$getManifest()), length(reopened$getManifest()))
})

# Testing: a failed status UPDATE is reported as a failure, and leaves the entry
# whole (#177). Two defects met here. The tryCatch handler only alerted, so
# execution fell through to cli_alert_success -- the handler's
# return(invisible(NULL)) returns from the handler closure, not from the method.
# And the file was unlinked *before* the UPDATE, so a failure left the file gone
# and the row still 'active': a registered entry pointing at nothing. The row is
# now written first, because a file with no row is inert (M11) while a row with
# no file breaks the next load.
testthat::test_that("a failed concept-set delete reports failure and leaves the entry registered", {
  setup <- csm_test_new_manifest("csm-delete-failure")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Survivor")
  registered <- csm_test_resolve_path(
    manifest, csm_test_get_manifest_row(manifest, "Survivor")$file_path[[1]]
  )

  csm_test_with_readonly_db(manifest)

  testthat::expect_message(
    deleted <- manifest$deleteConceptSet(1L, confirm = TRUE),
    "was not marked as deleted"
  )

  testthat::expect_length(deleted, 0L)
  testthat::expect_true(fs::file_exists(registered))
  testthat::expect_equal(csm_test_all_rows(manifest)$status, "active")
  testthat::expect_equal(manifest$nConceptSets(), 1L)
})

# Testing: an id that is not in the manifest changes nothing (#177). The
# not-found branch was a bare invisible(NULL) with no return(), so execution
# carried on with label and file_path as NA, ran the UPDATE against no row, and
# reported success.
testthat::test_that("deleting an unknown concept set changes nothing", {
  setup <- csm_test_new_manifest("csm-delete-unknown")
  manifest <- setup$manifest
  csm_test_add_file(setup, label = "Untouched")
  before <- csm_test_all_rows(manifest)

  testthat::expect_message(
    deleted <- manifest$deleteConceptSet(99L, confirm = TRUE),
    "not found in manifest"
  )

  testthat::expect_length(deleted, 0L)
  testthat::expect_equal(csm_test_all_rows(manifest), before)
  testthat::expect_equal(manifest$nConceptSets(), 1L)
})
