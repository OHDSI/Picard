# Purpose: make the lockstep convention between CohortManifest and
# ConceptSetManifest enforceable rather than aspirational (#161).
#
# CLAUDE.md asks that the two classes be maintained in lockstep, but nothing
# checked it, and they drifted: a concept-set manifest whose unique indexes could
# never be rescoped, a nested-tags branch that errored on a null tag value, three
# reporting methods missing on one side, a label-in-use message written seven
# times. Each of those was found by reading the two files side by side, which is
# not a repeatable process.
#
# This diffs the two classes' member sets against an explicit allowlist. A new
# method on one class without a counterpart, or without an allowlist entry
# saying why it belongs to one side only, fails the test. The allowlist is
# therefore also the decision record for what may differ — the part that
# otherwise has to be re-derived by reading both classes.

# Purpose: Reduce a member name to its type-agnostic form, so a pair that differs
# only by the noun it names (addCohortTag / addConceptSetTag) reads as one member.
# This is what lets the diff show structural deviation rather than vocabulary.
# It also means the pairs that are deliberately named differently
# (insert_cohort / insert_concept_set) still register as counterparts.
manifest_parity_normalize <- function(x) {
  x <- gsub("ConceptSets", "Entries", x)
  x <- gsub("ConceptSet", "Entry", x)
  x <- gsub("Cohorts", "Entries", x)
  x <- gsub("Cohort", "Entry", x)
  x <- gsub("concept_sets|conceptsets", "entries", x)
  x <- gsub("concept_set|conceptset", "entry", x)
  x <- gsub("cohorts", "entries", x)
  x <- gsub("cohort", "entry", x)

  return(x)
}

# Purpose: The members that legitimately exist on one class only, grouped by the
# reason they do. Names are in normalized form (see above).
#
# Adding to this list is a decision, not a formality: it asserts that the thing
# has no counterpart *by nature*, not that nobody has written one yet.
manifest_parity_allowlist <- function() {
  ll <- list(
    # Cohorts have a derived tier: a cohort can be built from other cohorts, so
    # there is a dependency graph, a staleness notion that cascades through it,
    # and builders that write SQL. Concept sets have no dependency graph.
    cohort_derived_tier = c(
      "buildCensorEntry", "buildComplementEntry", "buildCompositeEntry",
      "buildDemographicEntry", "buildOPriorT", "buildStratifiedEntries",
      "buildSubsetEntryTemporal", "buildTPriorO", "buildUnionEntry",
      "clearDerivedEntries", "reviewDependentEntries", "reviewStaleEntries",
      "resolve_derived_upsert", "upsert_derived_entry",
      "validate_parent_entries_exist", "flag_missing_dependent"
    ),

    # Cohorts are generated into the CDM: they become rows in a database table,
    # which means table management and execution. Nothing is generated for a
    # concept set, so there is nothing to create, drop, clean or count.
    cohort_dbms_generation = c(
      "checkEntryTables", "cleanEntryTable", "createAllEntryTables",
      "createEntryTable", "createEntryTables", "dropEntryTables",
      "executeEntryGeneration", "retrieveEntryCounts"
    ),

    # Cohorts arrive by several routes: CIRCE JSON, hand-written SQL, and SQL
    # with declared cohort dependencies. Concept sets are JSON only.
    cohort_source_routes = c(
      "addCirceEntry", "addSqlEntry", "addDependentCustomEntry",
      "register_custom_sql_entry"
    ),

    # The JSON-only equivalent of the cohort source routes.
    concept_set_file_registration = "addEntryFile",

    # Concept sets compose: two sets merge into one by set logic over their
    # concepts. Cohorts compose through the derived tier instead, which is a
    # different mechanism (SQL generation against a dependency graph).
    concept_set_composition = c("combineEntries", "combine_capr_entries"),

    # Concept sets are the vocabulary-facing half of a study, so they carry
    # tooling for reading concepts out of the CDM vocabulary. Cohorts have no
    # analogue.
    concept_set_vocabulary_tooling = c(
      "extractIncludedCodes", "extractSourceCodes", "grabConceptInfoFromSet",
      "suggest_source_vocabs_for_domain"
    )
  )

  return(ll)
}

# Purpose: Normalized member names for one class at one visibility.
manifest_parity_members <- function(generator, visibility) {
  if (identical(visibility, "public")) {
    members <- setdiff(names(generator$public_methods), "clone")
  } else {
    members <- names(generator$private_methods)
  }

  normalized <- sort(unique(manifest_parity_normalize(members)))
  return(normalized)
}

# Testing: every member that exists on one class only is there for a recorded
# reason. This is the test that converts the lockstep convention into something
# enforced. A failure means one of two things, and the message says which:
# either the member needs a counterpart on the other class, or it needs an
# allowlist entry explaining why it cannot have one.
testthat::test_that("every one-sided manifest member is an allowed deviation", {
  allowed <- unlist(manifest_parity_allowlist(), use.names = FALSE)

  for (visibility in c("public", "private")) {
    cohort <- manifest_parity_members(CohortManifest, visibility)
    concept_set <- manifest_parity_members(ConceptSetManifest, visibility)

    unexplained <- c(
      setdiff(cohort, c(concept_set, allowed)),
      setdiff(concept_set, c(cohort, allowed))
    )

    testthat::expect_equal(
      unexplained,
      character(0),
      info = paste0(
        visibility, " member(s) on one manifest only and not in the allowlist: ",
        paste(unexplained, collapse = ", "),
        ". Either add the counterpart to the other class, or add an entry to ",
        "manifest_parity_allowlist() saying why it belongs to one side only."
      )
    )
  }
})

# Testing: the allowlist does not outlive what it describes. An entry for a
# member that no longer exists, or that has since gained a counterpart, is a
# stale decision record — it would quietly licence a future deviation nobody
# agreed to.
testthat::test_that("the parity allowlist has no stale entries", {
  allowed <- unlist(manifest_parity_allowlist(), use.names = FALSE)

  all_members <- unique(c(
    manifest_parity_members(CohortManifest, "public"),
    manifest_parity_members(CohortManifest, "private"),
    manifest_parity_members(ConceptSetManifest, "public"),
    manifest_parity_members(ConceptSetManifest, "private")
  ))

  missing <- setdiff(allowed, all_members)
  testthat::expect_equal(
    missing,
    character(0),
    info = paste0(
      "allowlisted member(s) that no longer exist: ",
      paste(missing, collapse = ", "),
      ". Remove them from manifest_parity_allowlist()."
    )
  )

  # An allowlisted member that now exists on BOTH classes is no longer a
  # deviation, so its entry should go.
  on_both <- intersect(
    c(manifest_parity_members(CohortManifest, "public"),
      manifest_parity_members(CohortManifest, "private")),
    c(manifest_parity_members(ConceptSetManifest, "public"),
      manifest_parity_members(ConceptSetManifest, "private"))
  )

  no_longer_deviations <- intersect(allowed, on_both)
  testthat::expect_equal(
    no_longer_deviations,
    character(0),
    info = paste0(
      "allowlisted member(s) that now exist on both classes: ",
      paste(no_longer_deviations, collapse = ", "),
      ". They are no longer deviations; remove them from the allowlist."
    )
  )
})

# Testing: the allowlist carries no duplicates. A member listed under two
# reasons means the reasons disagree about why it is one-sided.
testthat::test_that("each parity allowlist entry is listed once", {
  allowed <- unlist(manifest_parity_allowlist(), use.names = FALSE)
  duplicated_entries <- unique(allowed[duplicated(allowed)])

  testthat::expect_equal(duplicated_entries, character(0))
})

# Testing: the members that are supposed to be shared really are present on
# both. The diff above catches a member missing from one side, but only if it
# exists on the other; this pins the mechanics the issue set out to align, so
# deleting one from both classes cannot pass unnoticed.
testthat::test_that("the shared manifest mechanics exist on both classes", {
  expected_public <- c(
    "getManifest", "getManifestHash", "getManifestStatus", "getDbPath",
    "getProjectRoot", "tabulateManifest", "viewManifest", "statusReport",
    "print", "reloadFromDb", "validateManifest", "syncManifest",
    "cleanupOrphans", "cleanupMissing"
  )
  expected_private <- c(
    "safe_connect", "init_manifest", "load_manifest_from_db", "destination_for",
    "find_registered_id", "validate_label_unique", "validate_filepath_unique",
    "find_atlas_registration_row", "find_orphan_files", "remove_orphan_files",
    "soft_delete_row", "resolve_single_entry_id", "resolve_multi_entry_ids"
  )

  for (generator in list(CohortManifest, ConceptSetManifest)) {
    testthat::expect_true(
      all(expected_public %in% names(generator$public_methods)),
      info = paste(
        "missing public:",
        paste(setdiff(expected_public, names(generator$public_methods)), collapse = ", ")
      )
    )
    testthat::expect_true(
      all(expected_private %in% names(generator$private_methods)),
      info = paste(
        "missing private:",
        paste(setdiff(expected_private, names(generator$private_methods)), collapse = ", ")
      )
    )
  }
})
