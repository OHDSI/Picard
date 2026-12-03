# manifest_helpers.R
# Standalone helper functions for CohortManifest and ConceptSetManifest.
# Wraps the R6 class methods with convenient top-level functions and provides
# visualization / review utilities.

#' Find the root of a Picard study repository
#'
#' Walks upward from a file or directory until it finds the structural markers
#' that identify a Picard study repository, and returns that directory. This is
#' how the cohort and concept-set manifests locate the root against which their
#' stored `file_path` values are resolved, so a manifest loads the same way
#' regardless of the caller's working directory.
#'
#' The markers are the files `config.yml` and `README.md` together with the
#' directories `analysis/`, `inputs/` and `dissemination/`, all present in the
#' same directory. The search stops with an error if it reaches the filesystem
#' root without finding them.
#'
#' @param path Character. A file or directory inside the study repository.
#'   Defaults to the working directory. Note this is deliberately **not**
#'   `here::here()`: `here` memoizes its answer for the session, so it does not
#'   follow `setwd()`, and it detects *an R project* rather than a picard study
#'   — which together mean it can resolve to a valid study that is not the one
#'   the caller is working in. The walk-up below recovers the root from any
#'   path inside the study, so a live starting point is all it needs.
#'
#' @return An `fs_path` to the normalized absolute study repository root.
#'
#' @seealso [loadCohortManifest()], [loadConceptSetManifest()]
#' @export
findStudyProjectRoot <- function(path = getwd()) {
  checkmate::assert_string(path, min.chars = 1)

  # Normalized once here rather than on the way out, so the walk below climbs
  # real ancestors. Given `<study>/analysis/../inputs`, an un-normalized walk
  # tests `<study>/analysis/..` -- a path that was never on the real ancestry --
  # and reaches `<study>` twice.
  #
  # `path_norm()` is lexical, deliberately: this function is the lexical half of
  # the pair described in `canonical_path()` below, which is what resolves
  # symlinks and Windows 8.3 names when two spellings of one root must agree.
  candidate <- fs::path_norm(fs::path_abs(path))
  if (!fs::dir_exists(candidate) && fs::file_exists(candidate)) {
    candidate <- fs::path_dir(candidate)
  }

  required_files <- c("config.yml", "README.md")
  required_directories <- c("analysis", "inputs", "dissemination")

  repeat {
    has_required_files <- all(
      fs::file_exists(fs::path(candidate, required_files))
    )
    has_required_directories <- all(
      fs::dir_exists(fs::path(candidate, required_directories))
    )

    if (has_required_files && has_required_directories) {
      return(candidate)
    }

    parent <- fs::path_dir(candidate)
    if (identical(parent, candidate)) {
      cli::cli_abort(c(
        "Could not find a Picard study repository root from {.path {path}}.",
        i = "Expected a parent directory containing {.file config.yml}, {.file README.md}, and the {.file analysis/}, {.file inputs/}, and {.file dissemination/} directories.",
        i = "Working outside the study? Pass its path explicitly."
      ))
    }
    candidate <- parent
  }
}

# Canonicalize a path the way the operating system does: absolute, normalized,
# with symlinks resolved and - on Windows - 8.3 short names expanded.
#
# This exists because two spellings of the same directory must never reach
# `fs::path_rel()` together. Picard derives the study root from two places that
# spell it differently: a manifest object caches `findStudyProjectRoot()`, which
# is lexical, while the path migration derives it from
# `DBI::dbGetInfo(conn)$dbname`, which RSQLite has already run through
# `normalizePath()`. Given `C:/Users/RUNNER~1/...` and
# `C:/Users/runneradmin/...` - or `/var/...` and `/private/var/...` on macOS -
# `path_rel()` finds only the volume in common and emits a `../../..` chain
# climbing out of the repository. That is not a repo-root-relative path, and on
# Windows rejoining it to the root exceeds the 260-character PATH_MAX.
#
# `fs::path_real()` is the canonicalizer, but it requires the path to exist and
# callers legitimately pass a destination not yet written. So resolve the
# longest existing ancestor and re-append the tail: a new file under a real
# directory still inherits that directory's real spelling.
#
# @param path Character. Any path, absolute or relative to the working directory.
# @return Character. The canonical absolute path.
canonical_path <- function(path) {
  checkmate::assert_string(path, min.chars = 1)

  absolute <- fs::path_abs(path)

  tail <- character(0)
  candidate <- absolute
  while (!fs::file_exists(candidate)) {
    parent <- fs::path_dir(candidate)
    if (identical(as.character(parent), as.character(candidate))) {
      # Nothing on this path exists (an unmounted volume, say). Lexical
      # normalization is all that is available.
      lexical <- fs::path_norm(absolute)
      return(lexical)
    }
    tail <- c(fs::path_file(candidate), tail)
    candidate <- parent
  }

  real <- fs::path_real(candidate)
  if (length(tail) == 0) {
    return(real)
  }

  resolved <- fs::path_norm(fs::path(real, fs::path_join(tail)))
  return(resolved)
}

# Express `path` relative to the study repository root. This is the form written
# into a manifest `file_path` column for newly registered files, so that loading
# is independent of the caller's working directory.
#
# Both sides are canonicalized first so that one directory spelled two ways
# cannot produce a `../..` chain - see canonical_path(). A path that genuinely
# lies outside the repository has no root-relative form, so it keeps its
# canonical absolute spelling: `resolve_stored_path()` accepts an absolute
# stored path, and the v0 -> v1 migration must not abort over a row it cannot
# express relatively.
#
# @param path Character. A file path (absolute or relative to the current
#   working directory).
# @param project_root Character. Absolute path to the study repository root
#   (typically a manifest object's cached `private$.projectRoot`).
# @return Character. `path` expressed relative to `project_root`, or its
#   canonical absolute form when it is not inside `project_root`.
manifest_path_relative <- function(path, project_root) {
  checkmate::assert_string(path, min.chars = 1)
  checkmate::assert_string(project_root, min.chars = 1)

  absolute <- canonical_path(path)
  root <- canonical_path(project_root)

  if (!fs::path_has_parent(absolute, root)) {
    return(absolute)
  }

  relative <- fs::path_rel(path = absolute, start = root)
  return(relative)
}

# Resolve a path read out of a manifest row to an absolute path on disk.
#
# Pure string composition: a stored path is repo-root-relative by construction,
# so this never touches the disk. That is the point -- resolution used to try
# several conventions and let "whichever one exists" win, which made a stored
# value's meaning depend on the state of the filesystem at read time. Rows
# written by pre-v1 picard held other conventions; the v0 -> v1 migration
# rewrites them on open (see manifest_legacy.R), so by the time any caller gets
# here there is exactly one spelling per file.
#
# Absolute stored paths are still accepted and normalized. They are not a legacy
# tier: the derived-cohort upsert path compares a freshly computed destination
# (absolute) against a registered one, and both go through here.
#
# Path normalization never touches file contents, so it never affects a hash.
#
# @param stored_path Character. The path exactly as stored in the manifest row.
# @param project_root Character. Absolute path to the study repository root.
# @return Character. A normalized absolute path. A missing / empty value passes
#   through unchanged so callers keep their existing NA / "" handling.
resolve_stored_path <- function(stored_path, project_root) {
  checkmate::assert_string(project_root, min.chars = 1)

  if (length(stored_path) != 1 || is.na(stored_path) || !nzchar(stored_path)) {
    return(stored_path)
  }

  if (fs::is_absolute_path(stored_path)) {
    absolute <- fs::path_norm(stored_path)
    return(absolute)
  }

  absolute <- fs::path_norm(fs::path(fs::path_abs(project_root), stored_path))
  return(absolute)
}

# Resolve a caller-supplied input path to an absolute path.
#
# The counterpart of resolve_stored_path(), for a path that has not been stored
# yet -- an analyst passing `here::here(...)`, a full path, or something
# relative to their working directory. "Make it absolute" is the whole job;
# there is no convention to guess at, because nothing has been written down.
#
# Kept separate from resolve_stored_path() so a call site declares which of the
# two it means. One function serving both had to accept absolute *and* relative
# paths *and* guess which convention a relative one used.
#
# @param path Character. A caller-supplied path.
# @return Character. The absolute, normalized form.
resolve_input_path <- function(path) {
  checkmate::assert_string(path, min.chars = 1)

  absolute <- as.character(fs::path_abs(path))
  return(absolute)
}

# Assert that a manifest SQLite file exists and holds its expected table, before
# anything connects to it.
#
# DBI::dbConnect(RSQLite::SQLite(), path) *creates* a zero-byte file when `path`
# does not exist, so an unguarded connection silently manufactures a table-less
# database and every later query fails with an opaque "no such table" (#69).
# Worse, the bogus file then exists, so the next run looks like a corrupt
# manifest rather than a missing one.
#
# @param dbPath Character(1). Path to the manifest SQLite file.
# @param table Character(1). The table the caller expects to query.
# @param checkTable Logical(1). Also verify the table is present, which needs a
#   connection. The R6 classes pass FALSE from private$connect(): existence is a
#   pure stat, so it is free on the hot per-cohort paths, and it is sufficient to
#   stop a bogus file being created. The table check matters only for a database
#   already left in the broken state, which the loaders and the dbPath-taking
#   free functions already cover.
# @return Invisibly TRUE. Aborts otherwise.
assert_manifest_db <- function(dbPath,
                               table = c("cohort_manifest", "concept_set_manifest"),
                               checkTable = TRUE) {
  table <- match.arg(table)
  checkmate::assert_string(as.character(dbPath), min.chars = 1)
  checkmate::assert_flag(checkTable)

  if (identical(table, "cohort_manifest")) {
    initFn <- "initCohortManifest()"
    loadFn <- "loadCohortManifest()"
  } else {
    initFn <- "initConceptSetManifest()"
    loadFn <- "loadConceptSetManifest()"
  }

  if (!fs::file_exists(dbPath)) {
    cli::cli_abort(c(
      "No manifest database at {.path {dbPath}}.",
      i = "Create one with {.code {initFn}}, or open an existing study's with {.code {loadFn}}.",
      i = "If it existed earlier in this session it may have been removed since \u2014 {.code resetCohortManifest()} deletes it at {.val manifest} and {.val full} scope.",
      i = "Connecting would have created an empty database at that path rather than failing."
    ))
  }

  if (!checkTable) {
    return(invisible(TRUE))
  }

  conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
  on.exit(DBI::dbDisconnect(conn), add = TRUE)

  if (!(table %in% DBI::dbListTables(conn))) {
    cli::cli_abort(c(
      "{.path {dbPath}} is not a picard manifest: it has no {.field {table}} table.",
      i = "An earlier run may have created an empty database at this path.",
      i = "Delete the file, then re-create the manifest with {.code {initFn}}."
    ))
  }

  invisible(TRUE)
}

# The statuses that count as *registered* for a manifest table: the rows that
# own their label and file path, and that the manifest treats as live members of
# the study.
#
# This is the one real behavioural difference between the two manifests, so it
# lives in exactly one place rather than being passed in at every call site.
# Cohorts include 'stale' rows -- a stale cohort's definition is still current,
# only its DBMS generation is outdated, so it is pending regeneration rather
# than gone, and it keeps its label and path until deleted. Concept sets have no
# stale tier (nothing is generated into the CDM for them, so there is nothing to
# go stale against; a changed concept set is picked up by shouldRerunTask() via
# the manifest hash), so for them registered means 'active' alone.
#
# Every helper that needs the distinction derives it from its `table` argument.
# Adding a status here changes the scope of the unique indexes, the uniqueness
# validators, destination resolution AND the v0 -> v1 path migration at once --
# check `manifest_migration_registry` in manifest_legacy.R before doing so.
#
# @param table Character(1). The manifest table name.
# @return Character. The statuses that count as registered for that table.
manifest_registered_statuses <- function(table) {
  checkmate::assert_choice(table, c("cohort_manifest", "concept_set_manifest"))

  statuses <- switch(
    table,
    cohort_manifest = c("active", "stale"),
    concept_set_manifest = "active"
  )

  return(statuses)
}

# Create, or correct, the unique partial index that keeps a manifest column
# unique among its registered rows.
#
# `CREATE UNIQUE INDEX IF NOT EXISTS` cannot do this job: it is a no-op when an
# index of that name already exists, whatever predicate that index carries. A
# manifest written by an older Picard therefore keeps whatever scoping it was
# created with forever, and the predicate can never be widened or corrected.
# This drops and recreates instead -- cheap and idempotent, and skipped outright
# when the existing definition already matches the wanted one.
#
# Shared by both manifests, which differ only in which statuses count as
# registered: cohorts include 'stale' rows (they still own their label and file
# path until deleted), concept sets have no stale tier and so cover 'active'
# alone. Both call it through an identically-shaped private
# `ensure_registered_index()` method.
#
# A concept-set manifest created before this was shared carries
# `WHERE status = 'active'`, which is semantically what `IN ('active')` wants
# but not textually equal to it, so the first load after upgrading rewrites the
# two indexes once and matches on every load after that.
#
# If recreating would violate uniqueness -- a duplicate already in the table
# that the old, narrower predicate did not cover -- the old index is restored
# and the user is warned rather than blocked. The R-level validators
# (`validate_label_unique()`, `validate_filepath_unique()`) still catch every
# new duplicate, so a stale index costs the backstop, not the guard.
#
# @param conn An open DBI connection to the manifest database.
# @param table Character(1). The manifest table name.
# @param indexName Character(1). The index to create or correct.
# @param column Character(1). The column the index covers.
# @return Invisibly `TRUE` when the wanted index is in place, `FALSE` when it
#   could not be created.
manifest_ensure_index <- function(conn, table, indexName, column) {
  checkmate::assert_string(indexName, min.chars = 1)
  checkmate::assert_string(column, min.chars = 1)
  statuses <- manifest_registered_statuses(table)

  quoted <- glue::glue_collapse(glue::glue("'{statuses}'"), sep = ", ")
  wanted <- as.character(glue::glue(
    "CREATE UNIQUE INDEX {indexName} ON {table}({column}) ",
    "WHERE status IN ({quoted})"
  ))

  current <- DBI::dbGetQuery(
    conn,
    "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = ?",
    list(indexName)
  )

  had_index <- nrow(current) > 0

  if (had_index) {
    normalized <- gsub("\\s+", " ", trimws(current$sql[1]))
    if (identical(normalized, wanted)) {
      return(invisible(TRUE))
    }
    DBI::dbExecute(conn, glue::glue("DROP INDEX IF EXISTS {indexName}"))
  }

  created <- tryCatch({
    DBI::dbExecute(conn, wanted)
    TRUE
  }, error = function(e) {
    if (had_index) {
      cli::cli_alert_warning(
        "Could not rescope manifest index {indexName} on {table}: {conditionMessage(e)}"
      )
    } else {
      cli::cli_alert_warning(
        "Could not create manifest index {indexName} on {table}: {conditionMessage(e)}"
      )
    }
    FALSE
  })

  if (!created && had_index) {
    try(DBI::dbExecute(conn, current$sql[1]), silent = TRUE)
  }

  return(invisible(created))
}

# Report files sitting in a manifest's definition folders with no row behind
# them, naming all the remedies. Which one applies depends on what the file
# actually is, and only the analyst knows that: it may be a definition they
# meant to register, builder support material that belongs in a subfolder, or
# genuine leftover.
#
# Shared by both manifests. `kind` selects the wording that genuinely differs --
# which folders are searched, and the add*() method that registers one.
#
# @param orphaned_files Character. Absolute paths with no manifest row.
# @param kind Character(1). Which manifest is reporting.
# @param project_root Character(1). Study repository root, used to show each
#   path relative to it rather than as an absolute temp-dir-looking path.
# @return Invisibly, `orphaned_files`.
report_orphan_files <- function(orphaned_files,
                                kind = c("cohort", "concept_set"),
                                project_root) {
  kind <- match.arg(kind)
  checkmate::assert_character(orphaned_files, any.missing = FALSE)
  checkmate::assert_string(project_root, min.chars = 1)

  # The headline carries cli markup, which cli only processes in a literal format
  # string -- interpolating it from a variable prints it verbatim -- so each
  # branch emits its own. Everything below here is shared.
  if (identical(kind, "cohort")) {
    cli::cli_alert_warning(
      "{length(orphaned_files)} unregistered file(s) in the manifest's definition folders:"
    )
    remedies <- c(
      "i" = "These are not part of the study -- nothing hashes, generates or exports them.",
      "i" = "To include one, register it with {.code addSqlCohort()} / {.code addCirceCohort()}.",
      "i" = "If it is builder support material, move it into a subfolder (e.g. {.path sql/src/}).",
      "i" = "To delete them all, call {.code $cleanupOrphans()}."
    )
  } else {
    cli::cli_alert_warning(
      "{length(orphaned_files)} unregistered file(s) in {.path inputs/conceptSets/json/}:"
    )
    remedies <- c(
      "i" = "These are not part of the study -- nothing hashes or exports them.",
      "i" = "To include one, register it with {.code addConceptSetFile()}.",
      "i" = "If it is builder support material, move it into a subfolder.",
      "i" = "To delete them all, call {.code $cleanupOrphans()}."
    )
  }

  for (f in utils::head(orphaned_files, 5)) {
    cli::cli_bullets(c("!" = "{fs::path_rel(f, start = project_root)}"))
  }

  if (length(orphaned_files) > 5) {
    cli::cli_bullets(c("!" = "... and {length(orphaned_files) - 5} more"))
  }

  cli::cli_bullets(remedies)

  return(invisible(orphaned_files))
}


# Abort because a label is already registered to another entry.
#
# The one place this message is written. It was duplicated across both classes'
# uniqueness validators, their metadata-update paths and their upsert gates --
# seven copies -- which is how the two classes drifted into reporting the same
# mistake differently. `hint` carries the extra line a caller can offer when it
# knows a way forward, as the derived builders do.
#
# @param table Character(1). The manifest table name.
# @param label Character(1). The label that is taken.
# @param existing_id Integer(1). The entry that holds it.
# @param hint Character(1) or NULL. An optional follow-on line.
# @return Never returns; always throws.
manifest_label_in_use_abort <- function(table, label, existing_id, hint = NULL) {
  labels <- manifest_table_labels(table)
  checkmate::assert_string(label, min.chars = 1)
  checkmate::assert_integerish(existing_id, len = 1, any.missing = FALSE)
  checkmate::assert_string(hint, min.chars = 1, null.ok = TRUE)

  noun <- labels$noun
  message <- "Label '{label}' is already in use by {noun} {existing_id}"

  if (is.null(hint)) {
    cli::cli_abort(message)
  }

  cli::cli_abort(c(message, i = hint))
}

# Shape a tabulated manifest for the interactive viewer. Shared by both
# classes' viewManifest().
#
# `man` must arrive with `tags` as the stored JSON string (tags_format =
# "json"), because all three view shapes are derived from it here.
#
# "nested" flattens the tags to readable `key: value` pairs rather than handing
# over a list column. That is not a reinterpretation of the word for its own
# sake: DT::datatable() accepts a list column but carries the nested tibble
# straight into the payload, where it does not render as anything a reader can
# use. A viewer has to flatten, so "nested" means "the tags, legible" here and
# "one row per tag" in tabulateManifest(), which is the shape a caller can
# actually compute on.
#
# @param man Tibble from manifest_tabulate(..., tags_format = "json").
# @param tags_format Character(1). One of "nested", "json", "wide".
# @param tag_delimiter Character(1). Separator for the flattened "nested" form.
# @return A tibble of the columns worth showing, tags shaped to `tags_format`.
manifest_view_table <- function(man,
                                tags_format = c("nested", "json", "wide"),
                                tag_delimiter = " | ") {
  tags_format <- match.arg(tags_format)
  checkmate::assert_data_frame(man)
  checkmate::assert_string(tag_delimiter)

  shown <- man |>
    dplyr::select(dplyr::any_of(c("id", "label", "category", "tags", "status", "file_path")))

  if (identical(tags_format, "json")) {
    return(shown)
  }

  if (identical(tags_format, "nested")) {
    flattened <- shown |>
      dplyr::mutate(
        tags = purrr::map_chr(
          .data$tags,
          function(tags_json) {
            return(jsonToStingTags(tags_json, tag_delimiter = tag_delimiter))
          }
        )
      )
    return(flattened)
  }

  wide <- manifest_format_tags(shown, tags_format = "wide")
  return(wide)
}

# Resolve a manifest entry -- a row from a query method or tabulateManifest() --
# to the id it carries.
#
# The entry-tibble route is the better API: passing a queried row carries the
# label and category with it, so a method can report "union of Diabetes and
# Hypertension" rather than "union of 3 and 7", and a typo'd id cannot silently
# name a different entry. These validate the tibble and give an error that says
# which argument was wrong and how to get a good value, rather than failing
# later on a missing row.
#
# Shared by both manifests: an entry is an entry. Only the suggested query
# method differs, and that comes from manifest_table_labels().
#
# @param entry A 1-row data.frame/tibble with an `id` column, or NULL.
# @param arg_name Character(1). The caller's argument name, for the message.
# @param table Character(1). The manifest table, for the hint wording.
# @return Integer(1), or NULL when `entry` is NULL.
manifest_resolve_entry_id <- function(entry, arg_name, table) {
  if (is.null(entry)) {
    return(NULL)
  }

  labels <- manifest_table_labels(table)

  if (!is.data.frame(entry)) {
    cli::cli_abort(c(
      "{.arg {arg_name}} must be a data.frame/tibble with an {.field id} column.",
      i = "Use query methods like {.code {labels$query_one}} and pass the returned row."
    ))
  }

  if (!("id" %in% names(entry))) {
    cli::cli_abort(c(
      "{.arg {arg_name}} is missing required column {.field id}.",
      i = "Expected a manifest entry with columns like id, label, category."
    ))
  }

  if (nrow(entry) == 0) {
    cli::cli_abort(c(
      "{.arg {arg_name}} has 0 rows.",
      i = "Provide exactly 1 manifest entry row."
    ))
  }

  if (nrow(entry) > 1) {
    cli::cli_abort(c(
      "{.arg {arg_name}} has {nrow(entry)} row{?s}.",
      i = "Provide exactly 1 row; this argument names a single {labels$noun}."
    ))
  }

  id <- entry$id[[1]]
  if (length(id) != 1 || is.na(id)) {
    cli::cli_abort(
      "{.arg {arg_name}} must contain one non-missing {labels$noun} ID in column {.field id}."
    )
  }

  checkmate::assert_integerish(id, len = 1, any.missing = FALSE)
  return(as.integer(id))
}

# Resolve several manifest entries to their ids. See
# manifest_resolve_entry_id(); `min_len` is how many rows the caller needs, so a
# union of one is rejected where a subset of one is fine.
#
# @param entries A data.frame/tibble with an `id` column, or NULL.
# @param arg_name Character(1). The caller's argument name, for the message.
# @param table Character(1). The manifest table, for the hint wording.
# @param min_len Integer(1). Minimum rows required.
# @return Integer vector, or NULL when `entries` is NULL.
manifest_resolve_entry_ids <- function(entries, arg_name, table, min_len = 1L) {
  if (is.null(entries)) {
    return(NULL)
  }

  labels <- manifest_table_labels(table)

  if (!is.data.frame(entries)) {
    cli::cli_abort(c(
      "{.arg {arg_name}} must be a data.frame/tibble with an {.field id} column.",
      i = "Use query methods like {.code {labels$query_many}} or {.code tabulateManifest()}."
    ))
  }

  if (!("id" %in% names(entries))) {
    cli::cli_abort(c(
      "{.arg {arg_name}} is missing required column {.field id}.",
      i = "Expected a manifest entry table including {.field id}."
    ))
  }

  if (nrow(entries) < min_len) {
    cli::cli_abort(c(
      "{.arg {arg_name}} has {nrow(entries)} row{?s}; expected at least {min_len}.",
      i = "Provide more manifest entries."
    ))
  }

  ids <- entries$id
  if (any(is.na(ids))) {
    cli::cli_abort("{.arg {arg_name}} contains missing values in {.field id}.")
  }

  checkmate::assert_integerish(ids, min.len = min_len, any.missing = FALSE, unique = TRUE)
  return(as.integer(ids))
}

# Look up the registered row holding a given value in one of the two columns a
# manifest keeps unique: `label` or `file_path`.
#
# Both manifests ask this question in the same shape -- open the sqlite, match
# one column against one value among the statuses that count as registered,
# take the id -- and both then phrase the answer two ways: as an id for the
# upsert paths (is this label already taken, and by which row?) and as an abort
# for the uniqueness validators. Sharing the lookup leaves each class owning
# only its own wording and its own notion of registered: `c("active", "stale")`
# for cohorts, whose stale rows still own their label and file path until
# deleted, and `"active"` alone for concept sets, which have no stale tier.
#
# Matching happens in SQL rather than by pulling every row and comparing in R,
# so registering n files costs n lookups rather than n full scans. For
# `file_path` that is a raw string comparison, which is sound because stored
# paths are a single convention as of schema v1; it is also what the unique
# index itself compares, so the R-level check and the index agree on what counts
# as a duplicate.
#
# The statuses are interpolated as literals while the matched value stays a
# bound parameter, which is not merely stylistic: SQLite can only use a partial
# index when it can prove at prepare time that the query's WHERE clause implies
# the index predicate, and a bound `status IN (?, ?)` defeats that proof. With
# the statuses inlined both lookups are `SEARCH ... USING INDEX`; with them
# bound, both degrade to `SCAN`. Statuses are internal constants supplied by the
# calling class, never user input -- the asserted pattern keeps it that way.
#
# @param dbPath Character. Path to the manifest sqlite. Ignored when `conn` is
#   supplied.
# @param table Character(1). The manifest table name.
# @param item Character(1). Which unique column to match on.
# @param value The value to look for. Coerced to character, so an `fs_path`
#   binds as the text actually stored.
# @param conn An optional open connection, to avoid a second connection when
#   the caller already holds one.
# @return Integer(1). The lowest matching id, or `NA_integer_` when no
#   registered row holds this value.
find_registered_id_by <- function(dbPath,
                                  table,
                                  item = c("label", "file_path"),
                                  value,
                                  excludeId = NA_integer_,
                                  conn = NULL) {
  item <- match.arg(item)
  statuses <- manifest_registered_statuses(table)
  checkmate::assert_integerish(excludeId, len = 1)

  value <- as.character(value)
  checkmate::assert_string(value, min.chars = 1)

  if (is.null(conn)) {
    assert_manifest_db(dbPath, table = table)
    conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
    on.exit(DBI::dbDisconnect(conn))
  }

  quoted <- glue::glue_collapse(glue::glue("'{statuses}'"), sep = ", ")

  # The exclusion is what lets a rename check "is this label taken by anyone
  # *else*" with the same query that an add uses to check "is it taken at all".
  self_clause <- ""
  params <- list(value)
  if (!is.na(excludeId)) {
    self_clause <- "AND id != ? "
    params <- list(value, as.integer(excludeId))
  }

  sql <- glue::glue(
    "SELECT id FROM {table} ",
    "WHERE {item} = ? {self_clause}AND status IN ({quoted}) ",
    "ORDER BY id LIMIT 1"
  )

  found <- DBI::dbGetQuery(conn, sql, params)

  if (nrow(found) == 0) {
    return(NA_integer_)
  }

  id <- as.integer(found$id[[1]])
  return(id)
}

# Reshape a manifest tibble's `tags` column into one of three forms. Split out
# because it is the half of tabulateManifest() that is identical between the two
# manifests -- tags are stored the same way in both tables.
#
# "json" leaves the stored string alone. "nested" gives one tag_name/tag_value
# row per tag. "wide" spreads the tags into one column per key.
#
# The "nested" branch maps each value individually rather than unlist()-ing the
# parsed list, which matters: a tag stored as JSON `null` parses to a NULL list
# element, and unlist() drops it, so tag_value came out shorter than tag_name
# and the tibble() call failed with "columns must have compatible sizes". Mapping
# preserves position and turns the hole into NA.
#
# @param man Tibble with a `tags` column of stored JSON strings.
# @param tags_format Character(1). One of "nested", "json", "wide".
# @return `man` with `tags` reshaped.
manifest_format_tags <- function(man, tags_format = c("nested", "json", "wide")) {
  tags_format <- match.arg(tags_format)
  checkmate::assert_data_frame(man)
  checkmate::assert_names(names(man), must.include = "tags")

  if (identical(tags_format, "json")) {
    return(man)
  }

  if (identical(tags_format, "nested")) {
    nested <- man |>
      dplyr::mutate(
        tags = purrr::map(.data$tags, function(tags_json) {
          parsed_tags <- safe_parse_tags(tags_json)
          ll <- tibble::tibble(
            tag_name = names(parsed_tags) %||% character(0),
            tag_value = purrr::map_chr(parsed_tags, function(value) {
              if (is.null(value)) {
                return(NA_character_)
              }
              return(as.character(value))
            })
          )
          return(ll)
        })
      )
    return(nested)
  }

  wide <- man |>
    dplyr::mutate(tags_list = purrr::map(.data$tags, safe_parse_tags)) |>
    tidyr::unnest_wider("tags_list", names_sep = "_") |>
    dplyr::select(-"tags")
  return(wide)
}

# Read a manifest table into a tibble, filtered by lifecycle state, with the
# tags column reshaped by manifest_format_tags().
#
# Shared by both manifests' tabulateManifest(), which is also what backs
# viewManifest(). What differs between them is derived here rather than passed
# in: the table's registered statuses (manifest_registered_statuses(), so
# `filter = "active"` covers stale cohorts but not concept sets, which have no
# stale tier) and the column list (cohorts carry source_type, cohort_type and
# depends_on; concept sets have no dependency graph and no source routes).
#
# `filter` is validated against the full set here, but each class offers only
# the filters that mean something for it -- `"stale"` is absent from
# ConceptSetManifest$tabulateManifest()'s signature, which is the intentional
# deviation, not an oversight.
#
# @param dbPath Character. Path to the manifest sqlite.
# @param table Character(1). The manifest table name.
# @param filter Character(1). "active", "deleted", "stale" or "all".
# @param tags_format Character(1). One of "nested", "json", "wide".
# @return A tibble of manifest rows, ordered by id.
manifest_tabulate <- function(dbPath,
                              table,
                              filter = "active",
                              tags_format = c("nested", "json", "wide")) {
  tags_format <- match.arg(tags_format)
  checkmate::assert_choice(filter, c("active", "deleted", "stale", "all"))

  registered <- manifest_registered_statuses(table)
  quoted <- glue::glue_collapse(glue::glue("'{registered}'"), sep = ", ")

  where_clause <- switch(
    filter,
    active  = as.character(glue::glue("WHERE status IN ({quoted})")),
    deleted = "WHERE status IN ('deleted', 'purged')",
    stale   = "WHERE status = 'stale'",
    all     = ""
  )

  columns <- switch(
    table,
    cohort_manifest = c(
      "id", "label", "category", "tags", "file_path", "hash",
      "source_type", "cohort_type", "status", "depends_on",
      "created_at", "deleted_at"
    ),
    concept_set_manifest = c(
      "id", "label", "category", "tags", "file_path", "hash",
      "status", "created_at", "deleted_at"
    )
  )

  assert_manifest_db(dbPath, table = table)
  conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
  on.exit(DBI::dbDisconnect(conn))

  sql <- glue::glue(
    "SELECT {glue::glue_collapse(columns, sep = ', ')} ",
    "FROM {table} {where_clause} ORDER BY id"
  )

  rows <- DBI::dbGetQuery(conn, sql) |>
    tibble::as_tibble()

  man <- manifest_format_tags(rows, tags_format = tags_format)
  return(man)
}

# The user-facing words for a manifest table, so the two classes' reports read
# naturally without each owning its own copy of the wording.
#
# @param table Character(1). The manifest table name.
# @return List with `noun`, `plural`, `class`, and the `query_one` /
#   `query_many` method names quoted in entry-resolution hints.
manifest_table_labels <- function(table) {
  checkmate::assert_choice(table, c("cohort_manifest", "concept_set_manifest"))

  ll <- switch(
    table,
    cohort_manifest = list(
      noun = "cohort", plural = "cohorts", class = "CohortManifest",
      query_one = "queryCohortsByLabel()", query_many = "queryCohortsByTag()"
    ),
    concept_set_manifest = list(
      noun = "concept set", plural = "concept sets", class = "ConceptSetManifest",
      query_one = "queryConceptSetsByLabel()", query_many = "queryConceptSetsByTag()"
    )
  )

  return(ll)
}

# Print a summary table of every registered entry, for auditing the manifest's
# structure. Shared by both classes' statusReport().
#
# The columns follow the table: cohorts carry the source route and the
# dependency graph, concept sets have neither, so the report shows what there is
# rather than padding out empty columns. `depends_on` is stored as JSON and is
# rendered for reading, which is why this returns a tibble whose `depends_on` is
# a display string rather than the raw column.
#
# @param dbPath Character. Path to the manifest sqlite.
# @param table Character(1). The manifest table name.
# @return Invisibly, the tibble that was printed. On an empty manifest, a
#   zero-row tibble of the same shape -- callers index its columns, so the shape
#   has to hold whether or not there are rows.
manifest_status_report <- function(dbPath, table) {
  labels <- manifest_table_labels(table)
  registered <- manifest_registered_statuses(table)
  quoted <- glue::glue_collapse(glue::glue("'{registered}'"), sep = ", ")

  columns <- switch(
    table,
    cohort_manifest = c("id", "label", "category", "source_type", "depends_on", "status"),
    concept_set_manifest = c("id", "label", "category", "status")
  )

  assert_manifest_db(dbPath, table = table)
  conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
  on.exit(DBI::dbDisconnect(conn))

  sql <- glue::glue(
    "SELECT {glue::glue_collapse(columns, sep = ', ')} FROM {table} ",
    "WHERE status IN ({quoted}) ORDER BY id"
  )
  report <- DBI::dbGetQuery(conn, sql)

  if (nrow(report) == 0) {
    cli::cli_alert_info("No active {labels$plural} in manifest")
    empty_tbl <- tibble::as_tibble(
      stats::setNames(
        rep(list(character(0)), length(columns)),
        columns
      )
    )
    empty_tbl$id <- integer(0)
    return(invisible(empty_tbl))
  }

  if ("depends_on" %in% names(report)) {
    report$depends_on <- vapply(
      report$depends_on,
      function(x) {
        if (is.na(x) || !nzchar(x)) {
          return("-")
        }
        shown <- tryCatch(
          paste(jsonlite::fromJSON(x), collapse = ", "),
          error = function(e) x
        )
        return(shown)
      },
      character(1),
      USE.NAMES = FALSE
    )
  }

  report_tbl <- tibble::as_tibble(report)

  cli::cli_h1("{labels$class} Status Report")
  print(report_tbl)

  return(invisible(report_tbl))
}

# A short human summary of a manifest: where it lives, how many entries it holds
# by state, and the first few of them. Shared by both classes' print().
#
# The stale tier is reported only when the table has one -- derived from
# manifest_registered_statuses(), so adding a status there surfaces here without
# a second edit. Same for the source route, which only cohorts carry.
#
# Writes with cli's cat_*() family rather than cli_bullets()/cli_h1(). Those go
# to the message stream (stderr); a print() method has to write to stdout, or
# `capture.output(print(x))` -- the normal way to test or redirect a print
# method -- comes back empty. cat_rule()/cat_bullet()/cat_line() are cli's
# stdout counterparts, so this is still cli styling, on the right stream.
#
# @param dbPath Character. Path to the manifest sqlite.
# @param table Character(1). The manifest table name.
# @param limit Integer(1). How many entries to list before truncating.
# @return Invisibly, NULL. Called for the console output; the caller is an R6
#   `print()` method, which returns `self` so printing stays chainable.
manifest_print_summary <- function(dbPath, table, limit = 10L) {
  checkmate::assert_int(limit, lower = 1)
  labels <- manifest_table_labels(table)
  registered <- manifest_registered_statuses(table)
  quoted <- glue::glue_collapse(glue::glue("'{registered}'"), sep = ", ")
  has_stale <- "stale" %in% registered

  assert_manifest_db(dbPath, table = table)
  conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
  on.exit(DBI::dbDisconnect(conn))

  count_where <- function(predicate) {
    n <- DBI::dbGetQuery(
      conn,
      glue::glue("SELECT COUNT(*) AS n FROM {table} WHERE {predicate}")
    )$n
    return(as.integer(n))
  }

  active_count <- count_where(glue::glue("status IN ({quoted})"))
  deleted_count <- count_where("status = 'deleted'")
  total_count <- active_count + deleted_count

  cli::cat_rule(labels$class)
  cli::cat_line(glue::glue("  Database: {dbPath}"))
  cli::cat_line(glue::glue("  Total {labels$plural}: {total_count}"))
  cli::cat_line(glue::glue("  Active: {active_count}"))

  if (has_stale) {
    stale_count <- count_where("status = 'stale'")
    cli::cat_line(glue::glue("    Stale (awaiting regeneration): {stale_count}"))
  }

  cli::cat_line(glue::glue("  Deleted: {deleted_count}"))

  if (active_count == 0) {
    return(invisible(NULL))
  }

  columns <- c("id", "label", "category", "status")
  if (identical(table, "cohort_manifest")) {
    columns <- c(columns, "source_type")
  }

  entries <- DBI::dbGetQuery(
    conn,
    glue::glue(
      "SELECT {glue::glue_collapse(columns, sep = ', ')} FROM {table} ",
      "WHERE status IN ({quoted}) ORDER BY id LIMIT {limit}"
    )
  )

  cli::cat_line("")
  cli::cat_line(glue::glue("  Active {labels$plural}:"))
  for (i in seq_len(nrow(entries))) {
    detail <- entries$category[i]
    if ("source_type" %in% names(entries)) {
      detail <- glue::glue("{entries$category[i]} / {entries$source_type[i]}")
    }
    stale_flag <- ""
    if (identical(entries$status[i], "stale")) {
      stale_flag <- " [stale]"
    }
    cli::cat_line(
      glue::glue("    [{entries$id[i]}] {entries$label[i]} ({detail}){stale_flag}")
    )
  }

  if (active_count > limit) {
    cli::cat_line(glue::glue("    ... and {active_count - limit} more"))
  }

  return(invisible(NULL))
}


# Turn an analyst-facing label into the filename stem for a definition file
# registered under that label. snake_case is the package-wide convention for
# deriving a filename from a human name (makeTaskFile(), makeSrcFile(),
# makeSqlFile(), the per-database result folders in postProcess.R,
# ExecutionSettings$getDatabaseFolder()).
#
# The mapping is deliberately *not* injective: two distinct labels can produce
# the same stem ("T2D (broad)" and "T2D broad" both give "t_2_d_broad"). Label
# uniqueness therefore does not imply filename uniqueness, so callers must check
# the destination before writing anything - see manifest_resolve_destination().
#
# @param label Character(1). The manifest label.
# @return Character(1). A filename stem, without extension.
manifest_label_to_filename <- function(label) {
  checkmate::assert_string(label, min.chars = 1)

  stem <- snakecase::to_snake_case(label)

  if (!nzchar(stem)) {
    cli::cli_abort(c(
      "Label {.val {label}} contains no characters usable in a filename.",
      i = "Include at least one letter or digit in the label."
    ))
  }

  return(stem)
}

# Resolve where a label-named definition file should be written, and verify that
# nothing else already owns that path. Performs no disk writes - callers stage or
# render only after this returns.
#
# The check exists because manifest_label_to_filename() is not injective. Without
# it, registering a second label that maps to an already-used filename would
# overwrite the first row's definition file and only *then* fail on the
# file_path unique index, destroying a definition with no actionable error.
#
# On an upsert (`existingId` supplied) the already-registered path wins over the
# computed one: the label fixes the filename at first registration only, so a
# later updateCohortLabel() never moves the file. This mirrors
# derived_output_path() on the derived builder path.
#
# @param dbPath Character(1). Path to the manifest SQLite file.
# @param table Character(1). Manifest table name.
# @param label Character(1). The label being registered.
# @param dir Character(1). Directory the file belongs in (e.g. `<root>/inputs/cohorts/sql`).
# @param ext Character(1). File extension, without the dot.
# @param project_root Character(1). Study repository root.
# @param manifest_dir Character(1). Folder holding the manifest SQLite file.
# @param existingId Integer(1) or NA. The row being updated, when upserting.
# @param sourcePath Character(1) or NULL. A caller-supplied file to be staged.
# @return List with `path` (absolute destination) and `action`: `"noop"` when the
#   source already *is* the destination and there is nothing to copy, otherwise
#   `"write"`.
manifest_resolve_destination <- function(dbPath,
                                         table,
                                         label,
                                         dir,
                                         ext,
                                         project_root,
                                         existingId = NA_integer_,
                                         sourcePath = NULL) {
  checkmate::assert_string(dbPath, min.chars = 1)
  statuses <- manifest_registered_statuses(table)
  checkmate::assert_string(label, min.chars = 1)
  checkmate::assert_string(dir, min.chars = 1)
  checkmate::assert_string(ext, min.chars = 1)
  checkmate::assert_string(project_root, min.chars = 1)
  checkmate::assert_int(existingId, na.ok = TRUE)
  checkmate::assert_string(sourcePath, min.chars = 1, null.ok = TRUE)

  assert_manifest_db(dbPath, table = table)

  conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
  on.exit(DBI::dbDisconnect(conn))

  # Two distinct jobs, kept distinct. These closures were the pattern #159
  # hoisted to the top level as resolve_input_path() / resolve_stored_path();
  # stored_path() stays wrapped here only to add as.character(), because
  # identical() treats an fs_path and a string as different values.
  input_path <- function(p) {
    resolved <- resolve_input_path(p)
    return(resolved)
  }

  stored_path <- function(p) {
    resolved <- as.character(resolve_stored_path(p, project_root))
    return(resolved)
  }

  dest <- input_path(fs::path(dir, manifest_label_to_filename(label), ext = ext))

  # Upsert: keep writing to the registered file rather than a freshly computed
  # name, so renaming a cohort does not move (or orphan) its definition.
  if (!is.na(existingId)) {
    registered <- DBI::dbGetQuery(
      conn,
      paste0("SELECT file_path FROM ", table, " WHERE id = ?"),
      list(as.integer(existingId))
    )
    if (nrow(registered) > 0 &&
          !is.na(registered$file_path[1]) &&
          nzchar(registered$file_path[1])) {
      dest <- stored_path(registered$file_path[1])
    }
  }

  # Is the caller's source file already the destination? A plain string compare
  # answers that only when both are spelled identically. On a case-insensitive
  # filesystem (Windows, macOS) a source of `CS_One.json` *is* the destination
  # `cs_one.json`, yet compares unequal -- which used to fall through to the
  # "exists but is not in the manifest" guard below and abort a registration
  # that was perfectly valid. canonical_path() asks the filesystem, which
  # returns the on-disk spelling for both.
  same_source <- FALSE
  if (!is.null(sourcePath)) {
    source_abs <- input_path(sourcePath)
    same_source <- identical(dest, source_abs)

    if (!same_source && fs::file_exists(dest) && fs::file_exists(source_abs)) {
      same_source <- identical(
        as.character(canonical_path(dest)),
        as.character(canonical_path(source_abs))
      )
    }
  }

  # Which registered row, if any, already owns this path. Stored paths may use
  # any of the legacy conventions, so compare resolved-absolute forms.
  placeholders <- paste(rep("?", length(statuses)), collapse = ", ")
  rows <- DBI::dbGetQuery(
    conn,
    paste0(
      "SELECT id, label, file_path FROM ", table,
      " WHERE status IN (", placeholders, ")"
    ),
    as.list(statuses)
  )

  owner <- NULL
  if (nrow(rows) > 0) {
    hit <- which(vapply(rows$file_path, stored_path, character(1)) == dest)
    if (length(hit) > 0) {
      owner <- rows[hit[1], , drop = FALSE]
    }
  }

  owned_by_other <- !is.null(owner) &&
    (is.na(existingId) || as.integer(owner$id[1]) != as.integer(existingId))

  if (owned_by_other) {
    cli::cli_abort(c(
      "Cannot register {.val {label}}: its definition file would overwrite the one registered to entry {owner$id[1]}.",
      x = "Both labels map to the filename {.file {fs::path_file(dest)}}.",
      i = "{.val {label}} and {.val {owner$label[1]}} differ only in characters that snake_case drops.",
      i = "Give one of them a more distinct label, then re-run."
    ))
  }

  if (is.null(owner) && !same_source && fs::file_exists(dest)) {
    cli::cli_abort(c(
      "Cannot register {.val {label}}: {.file {fs::path_rel(dest, start = project_root)}} already exists but is not in the manifest.",
      i = "Register that file first, or delete it, then re-run."
    ))
  }

  action <- "write"
  if (same_source) {
    action <- "noop"
  }

  ll <- list(
    path = dest,
    action = action
  )

  return(ll)
}

# Copy a caller-supplied definition file to the path the manifest will register.
# Always a byte-exact copy: the content hash stored for the row is computed from
# file contents, and some upsert paths hash the *source* and compare it against
# the stored hash of the *registered* file. Normalizing anything here (line
# endings especially) would make those two disagree and report a definition
# change on every re-run. Generated content is written with readr::write_lines();
# staged content is copied.
#
# @param destination A manifest_resolve_destination() result.
# @param sourcePath Character(1). The file to stage.
# @param project_root Character(1). Study repository root, for messages.
# @return Character(1). The staged (destination) path.
manifest_stage_file <- function(destination, sourcePath, project_root) {
  checkmate::assert_list(destination)
  checkmate::assert_string(sourcePath, min.chars = 1)

  if (identical(destination$action, "noop")) {
    return(destination$path)
  }

  fs::dir_create(fs::path_dir(destination$path), recurse = TRUE)
  fs::file_copy(sourcePath, destination$path, overwrite = TRUE)

  cli::cli_alert_info(
    "Copied {.file {fs::path_file(sourcePath)}} to {.file {fs::path_rel(destination$path, start = project_root)}}."
  )

  stagedPath <- destination$path

  return(stagedPath)
}

# Undo a manifest_stage_file() copy. Used when registration fails after the
# file was staged, so a failed add*() call does not leave an unregistered file
# behind - which syncManifest() would then report as an orphan.
#
# A "noop" destination is never removed: the file was already in place and
# belongs to the analyst, not to this call.
#
# @param destination A manifest_resolve_destination() result.
# @return Logical(1), invisibly. TRUE when a staged copy was removed.
manifest_unstage_file <- function(destination) {
  if (!is.list(destination) || identical(destination$action, "noop")) {
    return(invisible(FALSE))
  }

  if (!fs::file_exists(destination$path)) {
    return(invisible(FALSE))
  }

  fs::file_delete(destination$path)

  return(invisible(TRUE))
}

# Re-serialize a JSON string into a canonical form, so two values that differ
# only in presentation produce the same string. Used when folding JSON (manifest
# columns such as `depends_on` / `dependency_rule`, tags, and concept set
# expressions) into a content hash, so a cosmetic reformat does not look like a
# change.
#
# Two things are normalized: whitespace, by re-serializing, and object key
# order, by sorting recursively. Key order is the one that actually moves in
# practice -- a `tags` or `dependency_rule` column is rebuilt by
# `jsonlite::toJSON()` from a named list, so it serializes in whatever order the
# caller happened to write the list, and the same tags supplied in a different
# order used to move `getManifestHash()` and rerun every task.
#
# Array order is deliberately preserved: a JSON array's order is part of its
# meaning, so reordering one is a real change.
#
# The sort is `canonicalize_json_keys()`, shared with the ATLAS fetch path in
# `WebApi.R` -- one definition of "recursive object-key sort" for the package,
# rather than a second one here. It leaves ambiguous nodes (duplicate or
# partially empty names) in place rather than guessing at an order.
#
# A missing / empty value returns "". A value that does not parse as JSON is
# returned unchanged rather than dropped, so the caller still hashes something
# stable.
#
# @param x Character(1). The JSON string as stored in the manifest.
# @return Character(1). The canonicalized JSON, "" or the original string.
manifest_canonical_json <- function(x) {
  if (length(x) != 1 || is.na(x) || !nzchar(x)) {
    return("")
  }

  parsed <- tryCatch(
    jsonlite::fromJSON(x, simplifyVector = FALSE),
    error = function(e) NULL
  )
  if (is.null(parsed)) {
    return(as.character(x))
  }

  canonical <- as.character(
    jsonlite::toJSON(canonicalize_json_keys(parsed), auto_unbox = TRUE)
  )
  return(canonical)
}

# Build an atlasId -> row lookup from a manifest's tags column, visiting each
# row's JSON exactly once.
#
# `atlasId` lives inside the serialized `tags` object rather than in a column of
# its own, deliberately: it is an API locator meaningful only on the ATLAS
# route, not an identity (M10 of the manifest class review). Answering "is this
# atlasId already registered?" therefore means deserializing tags -- and doing
# that once per lookup made a bulk import quadratic, n rows against n parses,
# because `importAtlasCohorts()` computed the lookup up front and then had every
# `addAtlasCohort()` re-derive it by full scan.
#
# Building it once makes each subsequent question a hash hit. Note that is also
# faster than promoting `atlasId` to an indexed column would be: an index is
# O(log n) *per query*, and the loop would still issue one query per row.
#
# @param rows Data frame with `id`, `label` and `tags` columns.
# @return Named list keyed by atlasId as character; each element is a list of
#   `id` and `label`. Rows whose tags do not parse, or carry no usable
#   `atlasId`, are omitted.
manifest_atlas_index <- function(rows) {
  index <- list()
  if (is.null(rows) || nrow(rows) == 0) {
    return(index)
  }

  for (i in seq_len(nrow(rows))) {
    parsed <- tryCatch(
      jsonlite::fromJSON(rows$tags[i]),
      error = function(e) NULL
    )
    if (is.null(parsed) || is.null(parsed$atlasId)) {
      next
    }

    key <- suppressWarnings(as.integer(parsed$atlasId))
    if (is.na(key)) {
      next
    }

    key <- as.character(key)
    # First registration wins, matching the scan this replaces: it returned on
    # the first match in the order the query produced, which is id order.
    if (is.null(index[[key]])) {
      index[[key]] <- list(id = rows$id[i], label = rows$label[i])
    }
  }

  return(index)
}

# Look one atlasId up in an index from manifest_atlas_index().
#
# Returns the same shape the scan it replaces returned -- a data frame of `id`
# and `label`, zero rows for a miss -- so callers keep using `nrow()` and
# `$id[1]`.
#
# @param index Named list from manifest_atlas_index().
# @param atlasId Integer-ish. The ATLAS id to look up.
# @return Data frame with `id` and `label`; zero rows when not registered.
manifest_atlas_index_lookup <- function(index, atlasId) {
  empty <- data.frame(
    id = integer(0),
    label = character(0),
    stringsAsFactors = FALSE
  )

  key <- suppressWarnings(as.integer(atlasId))
  if (is.na(key)) {
    return(empty)
  }

  hit <- index[[as.character(key)]]
  if (is.null(hit)) {
    return(empty)
  }

  found <- data.frame(
    id = hit$id,
    label = hit$label,
    stringsAsFactors = FALSE
  )
  return(found)
}

# Abort when a load file names the same ATLAS id, or the same label, twice.
#
# Required for correctness, not just tidiness. The import loop now carries a
# lookup built before the first insert, so a second row sharing an atlasId would
# not see the row the first one registered and would register a duplicate. The
# full scan this replaces happened to catch that, because it re-read the table
# each time. Rejecting the load file up front is the better fix than keeping a
# mutable index in step: naming the same ATLAS asset twice is a mistake worth
# reporting rather than silently collapsing.
#
# @param load Data frame. The load file, with `atlasId` and `label` columns.
# @param what Character. Noun for the error message ("cohort"/"concept set").
# @return Invisibly NULL.
assert_no_duplicate_atlas_load_rows <- function(load, what = "cohort") {
  checkmate::assert_data_frame(load)
  checkmate::assert_string(what, min.chars = 1)

  duplicated_ids <- unique(load$atlasId[duplicated(load$atlasId)])
  if (length(duplicated_ids) > 0) {
    cli::cli_abort(c(
      "The load file lists the same ATLAS id more than once: {paste(duplicated_ids, collapse = ', ')}.",
      i = "Each ATLAS {what} may appear only once per import. Remove the duplicate rows."
    ))
  }

  duplicated_labels <- unique(load$label[duplicated(load$label)])
  if (length(duplicated_labels) > 0) {
    cli::cli_abort(c(
      "The load file uses the same label more than once: {paste(duplicated_labels, collapse = ', ')}.",
      i = "Labels identify a manifest row, so they must be unique. Rename the duplicate rows."
    ))
  }

  return(invisible(NULL))
}

# ============================================================
# COHORT MANIFEST HELPERS
# ============================================================

#' Initialize a New Cohort Manifest
#'
#' Creates a blank `cohortManifest.sqlite` database with the new schema.
#' Directory creation (`json/`, `sql/`, `derived/`) is handled by the study repo
#' initialization (see `listDefaultFolders()` in `R/Ulysses.R`).
#'
#' @param path Character. Path to the cohorts folder where the SQLite file will be created.
#'   Defaults to `"inputs/cohorts"`.
#'
#' @return A `CohortManifest` R6 object (empty, ready for `$add*()` calls).
#'
#' @export
initCohortManifest <- function(path = NULL) {
  project_root <- resolveStudyPath(projectPath = path)
  cohorts_folder <- fs::path(project_root, "inputs", "cohorts")
  dbPath <- fs::path(cohorts_folder, "cohortManifest.sqlite")

  if (file.exists(dbPath)) {
    cli::cli_alert_warning("Manifest already exists at {fs::path_rel(dbPath)}.")
    cli::cli_alert_info("Use loadCohortManifest() to load the existing manifest.")
    cli::cli_alert_info("Use resetCohortManifest() to delete and start fresh.")
    return(invisible(NULL))
  }

  if (!dir.exists(cohorts_folder)) {
    dir.create(cohorts_folder, recursive = TRUE, showWarnings = FALSE)
  }

  cm <- CohortManifest$new(dbPath = dbPath, projectRoot = project_root)
  cli::cli_alert_success("Initialized empty cohort manifest at {fs::path_rel(dbPath)}")
  cli::cli_alert_info("Add cohorts with $addAtlasCohort(), $addCaprCohort(), $addCirceCohort(), $addSqlCohort(), or $importAtlasCohorts()")

  return(cm)
}


#' Load Cohort Manifest from SQLite Database
#'
#' Loads a CohortManifest R6 object from an existing `cohortManifest.sqlite` database.
#' This is a pure read from SQLite — it does not scan directories or auto-add new files.
#' If new files exist on disk that aren't in the manifest, a warning is printed
#' suggesting the appropriate `$add*()` method.
#'
#' @param cohortsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/cohorts/`. NULL (the default) starts from the working
#'   directory.
#' @param executionSettings An ExecutionSettings object containing database configuration
#'   for cohort generation. Optional; can be added later using `$setExecutionSettings()`.
#' @param autoSync Logical. If TRUE (default), reconcile the manifest against the
#'   files on disk after loading (see `$syncManifest()`). This only affects
#'   file/row reconciliation — it is **not** related to path resolution, and
#'   setting it to FALSE is not a workaround for a manifest that fails to load.
#' @param orphanAction Character. What to do about definition files that have no
#'   manifest row. `"warn"` (default) reports them and leaves them alone;
#'   `"remove"` deletes them. A file with no row is inert — nothing hashes,
#'   generates or exports it — so loading a manifest no longer destroys
#'   unregistered work. To delete them deliberately, call
#'   `$cleanupOrphans()` rather than reloading with `"remove"`.
#' @param verbose Logical. If TRUE, prints informative messages. Defaults to TRUE.
#'
#' @return A CohortManifest R6 object.
#'
#' @details
#' If no SQLite database exists at the expected path, the function stops with an
#' error directing the user to `initCohortManifest()`.
#'
#' After loading, the function checks for new files in `json/`, `sql/`, and `derived/`
#' directories that are not tracked in the manifest. These are reported as warnings
#' but NOT auto-added (because `category` is required and cannot be guessed).
#'
#' ## File paths
#'
#' Cohort file paths are stored **relative to the study repository root** (e.g.
#' `inputs/cohorts/json/mycohort.json`). Loading resolves them against that root,
#' so a manifest loads identically on any machine and from any working
#' directory — you do not need to `setwd()` into the study repo first.
#'
#' Manifests created before this convention held working-directory-relative,
#' manifest-folder-relative, or absolute paths. Opening one rewrites those to
#' the repo-root-relative form once, as part of the schema migration to v1, and
#' reports how many it changed. Nothing else about the row moves: the `hash`
#' column is over file contents and `getManifestHash()` excludes `file_path`, so
#' normalizing a path neither marks a cohort stale nor reruns a task. A row whose
#' file cannot be found under any convention is left alone and reported by
#' `syncManifest()` as missing.
#'
#' @seealso [findStudyProjectRoot()]
#' @export
loadCohortManifest <- function(cohortsFolderPath = NULL,
                               executionSettings = NULL,
                               autoSync = TRUE,
                               orphanAction = c("warn", "remove"),
                               verbose = TRUE) {
  orphanAction <- match.arg(orphanAction)
  project_root <- resolveStudyPath(projectPath = cohortsFolderPath)
  cohortsFolderPath <- fs::path(project_root, "inputs", "cohorts")
  dbPath <- fs::path(cohortsFolderPath, "cohortManifest.sqlite")

  if (!file.exists(dbPath)) {
    cli::cli_abort(c(
      "Cohort manifest not found at {.path {fs::path_rel(dbPath)}}.",
      "i" = "Use {.code initCohortManifest()} to create a new manifest.",
      "i" = "Existing manifests are checked and versioned automatically when loaded."
    ))
  }

  cm <- CohortManifest$new(dbPath = dbPath, projectRoot = project_root)

  if (!is.null(executionSettings)) {
    cm$setExecutionSettings(executionSettings)
  }

  # Auto-sync manifest to ensure 1:1 correspondence between SQLite and file system
  if (autoSync) {
    if (verbose) {
      cli::cli_alert_info("Auto-syncing manifest to reconcile files...")
    }
    sync_results <- cm$syncManifest(orphanAction = orphanAction)
    if (verbose) {
      n_orphan_removed <- sum(sync_results$action == "auto_removed_orphan")
      n_missing <- sum(sync_results$action == "missing_flagged")
      if (n_orphan_removed > 0 || n_missing > 0) {
        cli::cli_alert_info("Sync cleaned {n_orphan_removed} orphaned file(s) and marked {n_missing} missing")
      }
    }
  }

  if (verbose) {
    n_cohorts <- length(cm$getManifest())
    cli::cli_alert_success("Loaded cohort manifest: {n_cohorts} active cohort(s)")
  }

  return(cm)
}



#' Reset Cohort Manifest
#'
#' Tears down a study's cohort manifest, at one of two scopes. Both delete the
#' manifest database. All destructive operations require the user to type
#' \code{"yes"} at a confirmation prompt (disable with \code{confirm = FALSE}
#' for scripted use).
#'
#' To clear only the derived cohort tier while keeping the manifest and its base
#' cohorts, use \code{manifest$clearDerivedCohorts()} --- that is an
#' authoring-loop operation and no longer lives behind this verb.
#'
#' @section Scope options:
#' \describe{
#'   \item{\code{"manifest"} (default)}{Deletes the SQLite database, the \code{derived/}
#'     folder, and the source files in \code{json/} and \code{sql/}. Pass
#'     \code{archive = TRUE} to copy the source files to a timestamped directory
#'     first, from which they can be restored after \code{initCohortManifest()}
#'     using \code{$addCirceCohort()} or \code{$addSqlCohort()}.}
#'   \item{\code{"full"}}{Deletes the SQLite database, \code{derived/},
#'     \code{json/}, \code{sql/}, and \code{cohortsLoad.csv}. Also drops OMOP
#'     cohort tables from the database (requires \code{executionSettings}).}
#' }
#'
#' @param cohortsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/cohorts/`. NULL (the default) starts from the working
#'   directory.
#' @param scope Character. One of \code{"manifest"} (default) or \code{"full"}.
#'   Both delete the manifest database --- this function is a teardown. To clear
#'   only the derived tier and keep the manifest, use the manifest's own
#'   \code{$clearDerivedCohorts()} method; the former \code{scope = "derived"} has
#'   been removed.
#' @param executionSettings An \code{ExecutionSettings} object. Required for
#'   \code{scope = "full"} to drop OMOP cohort tables. Must be passed
#'   explicitly --- this is a path operation and does not take a manifest object
#'   to read settings off.
#' @param archive Logical. For \code{scope = "manifest"}. Defaults to
#'   \code{FALSE}: source files in \code{json/} and \code{sql/} are deleted
#'   outright. Set to \code{TRUE} to copy them to a timestamped directory under
#'   \code{_archive/} first, so they can be restored.
#' @param confirm Logical. If \code{TRUE} (default), the user must type
#'   \code{"yes"} to proceed. Set to \code{FALSE} for non-interactive use.
#'
#' @return Invisibly returns NULL.
#'
#' @seealso \code{CohortManifest$clearDerivedCohorts()} for clearing the
#'   derived tier without touching the manifest.
#'
#' @export
resetCohortManifest <- function(cohortsFolderPath = NULL,
                                scope = c("manifest", "full"),
                                executionSettings = NULL,
                                archive = FALSE,
                                confirm = TRUE) {
  scope <- match.arg(scope)
  checkmate::assert_logical(confirm, len = 1)
  checkmate::assert_logical(archive, len = 1)

  # Resolved, not taken as given: every path below is a delete target, and this
  # function used to build them straight from the argument. A default that named
  # the wrong study would have pointed the deletions at that study.
  project_root <- resolveStudyPath(projectPath = cohortsFolderPath)
  cohortsFolderPath <- fs::path(project_root, "inputs", "cohorts")

  if (scope == "full" && is.null(executionSettings)) {
    cli::cli_abort(
      c("`scope = 'full'` requires {.arg executionSettings} to drop OMOP cohort tables.",
        "i" = "Pass an {.cls ExecutionSettings} object or attach one to the manifest first.")
    )
  }

  dbPath      <- fs::path(cohortsFolderPath, "cohortManifest.sqlite")
  derived_dir <- fs::path(cohortsFolderPath, "derived")
  json_dir    <- fs::path(cohortsFolderPath, "json")
  sql_dir     <- fs::path(cohortsFolderPath, "sql")
  load_csv    <- fs::path(cohortsFolderPath, "cohortsLoad.csv")

  # Count what exists
  n_derived <- if (dir.exists(derived_dir)) {
    length(list.files(derived_dir, recursive = TRUE))
  } else {
    0L
  }
  n_json <- if (dir.exists(json_dir)) length(list.files(json_dir, recursive = TRUE)) else 0L
  n_sql  <- if (dir.exists(sql_dir))  length(list.files(sql_dir,  recursive = TRUE)) else 0L

  # ── Print summary of what will be deleted ────────────────────────────────
  cli::cli_rule("Cohort Manifest Reset")

  if (scope == "manifest") {
    cli::cli_alert_danger("The following will be {.strong deleted}:")
    cli::cli_bullets(c(
      "x" = "Manifest database: {.file {fs::path_rel(dbPath)}}",
      "x" = "{n_derived} derived file(s) in {.file {fs::path_rel(derived_dir)}}"
    ))
    if (archive) {
      cli::cli_alert_info(
        "Source files in {.file json/} ({n_json} file(s)) and {.file sql/} ({n_sql} file(s)) will be {.strong archived} to {.file _archive/manifest_reset_TIMESTAMP/}."
      )
    } else {
      cli::cli_alert_warning(
        "Source files in {.file json/} ({n_json} file(s)) and {.file sql/} ({n_sql} file(s)) will be {.strong permanently deleted}."
      )
    }
    cli::cli_alert_info(
      "After reset, call {.code initCohortManifest()} then re-register cohorts with {.code $addCirceCohort()} or {.code $addSqlCohort()}."
    )

  } else if (scope == "full") {
    settings <- executionSettings
    schema   <- settings$workDatabaseSchema
    tbl      <- settings$cohortTable
    cli::cli_alert_danger("The following will be {.strong permanently deleted}:")
    cli::cli_bullets(c(
      "x" = "Manifest database: {.file {fs::path_rel(dbPath)}}",
      "x" = "{n_derived} derived file(s) in {.file {fs::path_rel(derived_dir)}}",
      "x" = "{n_json} file(s) in {.file {fs::path_rel(json_dir)}}",
      "x" = "{n_sql} file(s) in {.file {fs::path_rel(sql_dir)}}",
      "x" = "{.file {fs::path_rel(load_csv)}} (if present)"
    ))
    cli::cli_alert_danger(
      "OMOP cohort tables will be dropped from {.strong {schema}.{tbl}} (and related stats tables)."
    )
  }

  if (confirm) {
    answer <- readline("Type 'yes' to confirm reset, anything else to cancel: ")
    if (!identical(trimws(tolower(answer)), "yes")) {
      cli::cli_alert_info("Reset cancelled.")
      return(NULL)
    }
  }

  # ── Execute deletions ─────────────────────────────────────────────────────

  if (scope == "manifest") {
    if (file.exists(dbPath)) {
      file.remove(dbPath)
      cli::cli_alert_success("Deleted manifest database: {.file {fs::path_rel(dbPath)}}")
    }
    
    # Archive or delete source and derived cohort files
    if (archive && (dir.exists(json_dir) || dir.exists(sql_dir))) {
      archive_dir <- fs::path(cohortsFolderPath, "_archive", 
                               paste0("manifest_reset_", format(Sys.time(), "%Y%m%d_%H%M%S")))
      dir.create(archive_dir, recursive = TRUE)
      
      for (src_dir in list(json_dir, sql_dir)) {
        if (dir.exists(src_dir)) {
          dest_dir <- fs::path(archive_dir, basename(src_dir))
          fs::dir_copy(src_dir, dest_dir)
          unlink(list.files(src_dir, full.names = TRUE, recursive = TRUE))
          n_files <- length(list.files(dest_dir, recursive = TRUE))
          cli::cli_alert_success("Archived {.file {fs::path_rel(src_dir)}} ({n_files} file(s)) to {.file {fs::path_rel(dest_dir)}}")
        }
      }
      
      cli::cli_alert_info("Archive location: {.file {fs::path_rel(archive_dir)}}")
      cli::cli_alert_info(
        "To restore: Move files from archive back to {.file json/} or {.file sql/}, then call {.code initCohortManifest()} and use {.code $addCirceCohort()} or {.code $addSqlCohort()} to re-register."
      )
    } else {
      # Delete files without archive (keep directories)
      for (target in list(derived_dir, json_dir, sql_dir)) {
        if (dir.exists(target)) {
          n_files <- length(list.files(target, recursive = TRUE))
          unlink(list.files(target, full.names = TRUE, recursive = TRUE))
          cli::cli_alert_success("Cleared {.file {fs::path_rel(target)}} ({n_files} file(s)).")
        }
      }
      
      cli::cli_alert_info(
        "Call {.code initCohortManifest()} then re-register cohorts with {.code $addCirceCohort()} or {.code $addSqlCohort()}."
      )
    }

  } else if (scope == "full") {
    # Drop OMOP cohort tables first (while we still have settings)
    cli::cli_rule("Dropping OMOP Cohort Tables")
    tryCatch({
      # dropCohortTables() is a manifest method, so open the manifest just long
      # enough to call it. This runs before the database is deleted below.
      if (file.exists(dbPath)) {
        tmp_manifest <- CohortManifest$new(dbPath = dbPath)
        tmp_manifest$setExecutionSettings(executionSettings)
        tmp_manifest$dropCohortTables()
      } else {
        cli::cli_alert_warning("Manifest database not found - skipping OMOP table drop.")
      }
    }, error = function(e) {
      cli::cli_alert_warning("Could not drop OMOP cohort tables: {e$message}")
    })

    # Delete manifest database
    if (file.exists(dbPath)) {
      file.remove(dbPath)
      cli::cli_alert_success("Deleted manifest database: {.file {fs::path_rel(dbPath)}}")
    }

    # Delete all cohort file folder contents (keep directories)
    for (target in list(derived_dir, json_dir, sql_dir)) {
      if (dir.exists(target)) {
        n_files <- length(list.files(target, recursive = TRUE))
        unlink(list.files(target, full.names = TRUE, recursive = TRUE))
        cli::cli_alert_success("Cleared {.file {fs::path_rel(target)}} ({n_files} file(s)).")
      }
    }

    # Delete cohortsLoad.csv if present
    if (file.exists(load_csv)) {
      file.remove(load_csv)
      cli::cli_alert_success("Deleted {.file {fs::path_rel(load_csv)}}.")
    }

    cli::cli_alert_info(
      "Full reset complete. Call {.code initCohortManifest()} to start fresh."
    )
  }

  invisible(NULL)
}

#' Create Blank Cohorts Load File
#'
#' Creates a blank cohortsLoad.csv template file in the specified folder
#' with proper column structure.
#'
#' @param cohortsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/cohorts/`. NULL (the default) starts from the working
#'   directory.
#' @param openFile Logical. If TRUE, opens the created file in the editor.
#'   Defaults to TRUE.
#'
#' @return Invisibly returns the file path.
#'
#' @export
createBlankCohortsLoadFile <- function(cohortsFolderPath = NULL,
                                       openFile = TRUE) {
  checkmate::assert_logical(openFile, len = 1)

  # Resolve before creating: this used to fs::dir_create() wherever it was
  # pointed, with no check that the target was a study.
  project_root <- resolveStudyPath(projectPath = cohortsFolderPath)
  cohortsFolderPath <- fs::path(project_root, "inputs", "cohorts")
  fs::dir_create(cohortsFolderPath)

  file_path <- fs::path(cohortsFolderPath, "cohortsLoad.csv")

  # Check if file already exists
  if (fs::file_exists(file_path)) {
    cli::cli_alert_warning("File already exists: {.file {fs::path_rel(file_path)}}")
    answer <- readline("Overwrite with blank template? (yes/no): ")
    if (!identical(trimws(tolower(answer)), "yes")) {
      cli::cli_alert_info("Operation cancelled. Existing file was not modified.")
      return(NULL)
    }
    cli::cli_alert_info("Overwriting existing file with blank template...")
  }

  template <- data.frame(
    atlasId = integer(1),
    label = character(1),
    category = character(1),
    subCategory = character(1),
    stringsAsFactors = FALSE
  )

  readr::write_csv(template, file = file_path)

  cli::cli_rule("Blank Cohorts Load File Created")
  cli::cli_text("File created at: {.file {fs::path_rel(file_path)}}")
  cli::cli_text("")
  cli::cli_h3("Column Guide:")
  cli::cli_ul(c(
    "{.field atlasId} - ATLAS cohort ID (numeric)",
    "{.field label} - Display name (e.g., 'Type 2 Diabetes patients')",
    "{.field category} - Broad category (e.g., 'Disease Populations')",
    "{.field subCategory} - Optional sub-grouping"
  ))
  cli::cli_text("")
  cli::cli_h3("Next Steps:")
  cli::cli_ol(c(
    "Open {.file inputs/cohorts/cohortsLoad.csv} in Excel or your text editor",
    "Fill in the table",
    "Save the file",
    "Use {.code importAtlasCohorts()} to import JSON definitions from ATLAS",
    "Use {.code loadCohortManifest()} to load into your study"
  ))

  if (openFile) {
    rstudio_navigate_to_file(file = file_path)
    cli::cli_alert_info("Opening {.file {fs::path_file(file_path)}} for edits")
  }

  invisible(file_path)
}




#' Plot Cohort Dependency Graph
#'
#' @description
#' Generates a mermaid `graph TD` diagram showing how cohorts in a
#' [CohortManifest] depend on each other. Dependency data is read directly from
#' the SQLite manifest database — no sidecar JSON files required.
#'
#' Prints the mermaid string to the console (renders automatically in RStudio,
#' Quarto, and GitHub markdown) and returns it invisibly.
#'
#' @param manifest A [CohortManifest] R6 object.
#'
#' @return Character. The mermaid diagram string (invisibly).
#'
#' @details
#' **Node shapes by cohort type:**
#' - Rectangle `[label]` — circe (base) cohort
#' - Circle `(label)` — subset cohort
#' - Diamond `{{label}}` — union cohort
#' - Hexagon `{{{{label}}}}` — complement / composite cohort
#'
#' Arrows show dependency direction: parent → dependent cohort.
#'
#' For a tabular view of derived cohorts and their rule parameters, see
#' [CohortManifest]`$reviewDependentCohorts()`.
#'
#' @export
plotCohortGraph <- function(manifest) {
  checkmate::assert_r6(manifest, classes = "CohortManifest")

  conn <- DBI::dbConnect(RSQLite::SQLite(), manifest$getDbPath())
  on.exit(DBI::dbDisconnect(conn))

  rows <- DBI::dbGetQuery(
    conn,
    "SELECT id, label, cohort_type, depends_on
     FROM cohort_manifest
     WHERE status IN ('active', 'stale')
     ORDER BY id"
  )

  if (nrow(rows) == 0) {
    cli::cli_alert_warning("No cohorts found in manifest.")
    return(invisible(NULL))
  }

  node_defs <- character()
  edge_defs <- character()

  for (i in seq_len(nrow(rows))) {
    cid   <- rows$id[i]
    clbl  <- gsub('"', "'", rows$label[i])
    ctype <- rows$cohort_type[i]
    nid   <- paste0("c", cid)

    node_shape <- switch(
      ctype,
      circe     = paste0(nid, '["', clbl, '"]'),
      subset    = paste0(nid, '("',  clbl, '")'),
      union     = paste0(nid, '{{"', clbl, '"}}'),
      paste0(nid, '{{{{"', clbl, '"}}}}')  # complement / composite / custom
    )
    node_defs <- c(node_defs, node_shape)

    dep_json <- rows$depends_on[i]
    if (!is.na(dep_json) && nchar(dep_json) > 0) {
      parent_ids <- tryCatch(
        as.integer(jsonlite::fromJSON(dep_json)),
        error = function(e) integer(0)
      )
      for (pid in parent_ids) {
        edge_defs <- c(edge_defs, paste0("c", pid, " --> ", nid))
      }
    }
  }

  mermaid <- paste(
    c("graph TD", node_defs, edge_defs),
    collapse = "\n"
  )

  legend <- paste(
    "\n# Legend:",
    "# [ ] Rectangle  = circe (base) cohort",
    "# ( ) Circle     = subset cohort",
    "# {{ }} Diamond  = union cohort",
    "# {{{{ }}}} Hexagon = complement / composite cohort",
    sep = "\n"
  )

  cat(mermaid, legend, sep = "\n")
  invisible(mermaid)
}


#' Validate a Custom SQL Cohort for Picard Compatibility
#'
#' @noRd
.validateCustomSql <- function(sql, label = "custom cohort") {
  if (!grepl("@target_cohort_id", sql, fixed = TRUE)) {
    cli::cli_alert_warning("[{label}] SQL does not contain `@target_cohort_id`")
  }
  if (!grepl("@target_database_schema", sql, fixed = TRUE)) {
    cli::cli_alert_warning("[{label}] SQL does not contain `@target_database_schema`")
  }
  if (!grepl("@target_cohort_table", sql, fixed = TRUE)) {
    cli::cli_alert_warning("[{label}] SQL does not contain `@target_cohort_table`")
  }

  has_delete <- grepl("DELETE", sql, ignore.case = TRUE) &&
    grepl("@target_cohort_id", sql, fixed = TRUE)
  if (!has_delete) {
    cli::cli_alert_warning("[{label}] SQL does not include a DELETE step using `@target_cohort_id` - re-running will duplicate rows")
  }

  required_cols <- c("cohort_definition_id", "subject_id", "cohort_start_date", "cohort_end_date")
  if (grepl("INSERT", sql, ignore.case = TRUE)) {
    missing_cols <- required_cols[!sapply(required_cols, function(col) grepl(col, sql, ignore.case = TRUE))]
    if (length(missing_cols) > 0) {
      cli::cli_alert_warning(
        "[{label}] INSERT statement missing required cohort column(s): {paste(missing_cols, collapse = ', ')}"
      )
    }
  }

  if (grepl("[A-Z][A-Z0-9_]{4,}\\.[a-z]", sql, perl = TRUE)) {
    cli::cli_alert_warning("[{label}] Possible hardcoded schema reference detected - consider using `@cdm_database_schema`")
  }

  invisible(NULL)
}



# ============================================================
# CONCEPT SET MANIFEST HELPERS
# ============================================================

#' Initialize a New Concept Set Manifest
#'
#' Creates a blank `conceptSetManifest.sqlite` database with the new schema.
#'
#' @param path Character. Path to the conceptSets folder, or anywhere inside the
#'   study repository. Defaults to `"inputs/conceptSets"`. The repository root is
#'   discovered with [findStudyProjectRoot()] and the manifest is always created
#'   at `<root>/inputs/conceptSets/conceptSetManifest.sqlite`.
#'
#' @return A `ConceptSetManifest` R6 object (empty, ready for `$add*()` calls).
#'
#' @seealso [findStudyProjectRoot()]
#' @export
initConceptSetManifest <- function(path = NULL) {
  project_root <- resolveStudyPath(projectPath = path)
  concept_sets_folder <- fs::path(project_root, "inputs", "conceptSets")
  dbPath <- fs::path(concept_sets_folder, "conceptSetManifest.sqlite")

  if (file.exists(dbPath)) {
    cli::cli_alert_warning("Manifest already exists at {fs::path_rel(dbPath)}.")
    cli::cli_alert_info("Use loadConceptSetManifest() to load the existing manifest.")
    cli::cli_alert_info("Use resetConceptSetManifest() to delete and start fresh.")
    return(invisible(NULL))
  }

  if (!dir.exists(concept_sets_folder)) {
    dir.create(concept_sets_folder, recursive = TRUE, showWarnings = FALSE)
  }

  csm <- ConceptSetManifest$new(dbPath = dbPath, projectRoot = project_root)
  cli::cli_alert_success("Initialized empty concept set manifest at {fs::path_rel(dbPath)}")
  cli::cli_alert_info("Add concept sets with $addConceptSetFile(), $addAtlasConceptSet(), or $importAtlasConceptSets()")

  return(csm)
}


#' Load Concept Set Manifest
#'
#' Loads a ConceptSetManifest R6 object from an existing SQLite database.
#' By default, automatically syncs the manifest to ensure 1:1 correspondence
#' between SQLite and the file system.
#'
#' @param conceptSetsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/conceptSets/`. NULL (the default) starts from the working
#'   directory.
#' @param executionSettings ExecutionSettings object. Optional.
#' @param autoSync Logical. If TRUE (default), syncs the manifest to reconcile
#'   files on disk with the SQLite database (removes orphaned files, flags
#'   missing). This affects file/row reconciliation only — it is not related to
#'   path resolution, and FALSE is not a workaround for a manifest that fails
#'   to load.
#' @param orphanAction Character. What to do about definition files that have no
#'   manifest row. `"warn"` (default) reports them and leaves them alone;
#'   `"remove"` deletes them. A file with no row is inert — nothing hashes or
#'   exports it — so loading a manifest does not destroy unregistered work. To
#'   delete them deliberately, call `$cleanupOrphans()` rather than reloading
#'   with `"remove"`.
#' @param verbose Logical. If TRUE (default), prints informative messages.
#'
#' @return ConceptSetManifest object.
#'
#' @details
#' Concept-set file paths are stored **relative to the study repository root**,
#' so a manifest loads identically on any machine and from any working
#' directory. Manifests created before this convention held
#' working-directory-relative, manifest-folder-relative, or absolute paths;
#' opening one rewrites those to the repo-root-relative form once, as part of
#' the schema migration to v1. Normalizing a path never moves a hash, because
#' the `hash` column is over file contents.
#'
#' @seealso [findStudyProjectRoot()]
#' @export
loadConceptSetManifest <- function(conceptSetsFolderPath = NULL,
                                   executionSettings = NULL,
                                   autoSync = TRUE,
                                   orphanAction = c("warn", "remove"),
                                   verbose = TRUE) {
  orphanAction <- match.arg(orphanAction)
  checkmate::assert_class(executionSettings, "ExecutionSettings", null.ok = TRUE)
  checkmate::assert_logical(autoSync, len = 1)
  checkmate::assert_logical(verbose, len = 1)

  project_root <- resolveStudyPath(projectPath = conceptSetsFolderPath)
  conceptSetsFolderPath <- fs::path(project_root, "inputs", "conceptSets")
  dbPath <- fs::path(conceptSetsFolderPath, "conceptSetManifest.sqlite")

  if (!file.exists(dbPath)) {
    cli::cli_abort(c(
      "Concept set manifest not found at {.path {fs::path_rel(dbPath)}}.",
      "i" = "Use {.code initConceptSetManifest()} to create a new manifest.",
      "i" = "Existing manifests are checked and versioned automatically when loaded."
    ))
  }

  manifest <- ConceptSetManifest$new(dbPath = dbPath, projectRoot = project_root)

  if (!is.null(executionSettings)) {
    manifest$setExecutionSettings(executionSettings)
  }

  # Auto-sync manifest to ensure 1:1 correspondence between SQLite and file system
  if (autoSync) {
    if (verbose) {
      cli::cli_alert_info("Auto-syncing manifest to reconcile files...")
    }
    sync_results <- manifest$syncManifest(orphanAction = orphanAction)
    if (verbose) {
      n_orphan_removed <- sum(sync_results$action == "auto_removed_orphan")
      n_missing <- sum(sync_results$action == "missing_flagged")
      if (n_orphan_removed > 0 || n_missing > 0) {
        cli::cli_alert_info("Sync cleaned {n_orphan_removed} orphaned file(s) and marked {n_missing} missing")
      }
    }
  }

  if (verbose) {
    n_conceptsets <- length(manifest$getManifest())
    cli::cli_alert_success("Loaded concept set manifest: {n_conceptsets} active concept set(s)")
  }

  return(manifest)
}


#' Reset Concept Set Manifest
#'
#' Cleans up concept set manifest data at one of two scopes. All destructive
#' operations require the user to type \code{"yes"} at a confirmation prompt
#' (disable with \code{confirm = FALSE} for scripted use).
#'
#' Unlike cohort manifests, all concept set JSON files are user-owned sources
#' (nothing is auto-generated), so there is no "derived" tier.
#'
#' @section Scope options:
#' \describe{
#'   \item{\code{"manifest"} (default)}{Deletes the SQLite database and the
#'     JSON files in \code{json/}. Pass \code{archive = TRUE} to copy the JSON
#'     files to a timestamped directory first, from which they can be restored
#'     after \code{initConceptSetManifest()} using \code{$addConceptSetFile()}.}
#'   \item{\code{"full"}}{Deletes the SQLite database, the \code{json/}
#'     folder, and \code{conceptSetsLoad.csv}. Complete wipe.}
#' }
#'
#' @param conceptSetsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/conceptSets/`. NULL (the default) starts from the working
#'   directory.
#' @param scope Character. One of \code{"manifest"} (default) or
#'   \code{"full"}.
#' @param archive Logical. For \code{scope = "manifest"}. Defaults to
#'   \code{FALSE}: JSON files in \code{json/} are deleted outright. Set to
#'   \code{TRUE} to copy them to a timestamped directory under
#'   \code{_archive/} first, so they can be restored.
#' @param confirm Logical. If \code{TRUE} (default), the user must type
#'   \code{"yes"} to proceed. Set to \code{FALSE} for non-interactive use.
#'
#' @return Invisibly returns NULL.
#'
#' @export
resetConceptSetManifest <- function(conceptSetsFolderPath = NULL,
                                    scope = c("manifest", "full"),
                                    archive = FALSE,
                                    confirm = TRUE) {
  scope <- match.arg(scope)
  checkmate::assert_logical(archive, len = 1)
  checkmate::assert_logical(confirm, len = 1)

  # Resolved, not taken as given -- see resetCohortManifest(): the paths below
  # are delete targets.
  project_root <- resolveStudyPath(projectPath = conceptSetsFolderPath)
  conceptSetsFolderPath <- fs::path(project_root, "inputs", "conceptSets")

  dbPath   <- fs::path(conceptSetsFolderPath, "conceptSetManifest.sqlite")
  json_dir <- fs::path(conceptSetsFolderPath, "json")
  load_csv <- fs::path(conceptSetsFolderPath, "conceptSetsLoad.csv")

  n_json <- if (dir.exists(json_dir)) length(list.files(json_dir, recursive = TRUE)) else 0L

  if (!file.exists(dbPath) && n_json == 0L) {
    cli::cli_alert_warning("Nothing to reset: manifest database and json/ folder not found.")
    return(invisible(NULL))
  }

  # ── Print summary of what will be deleted ────────────────────────────────
  cli::cli_rule("Concept Set Manifest Reset")

  if (scope == "manifest") {
    cli::cli_alert_danger("The following will be {.strong permanently deleted}:")
    cli::cli_bullets(c("x" = "Manifest database: {.file {fs::path_rel(dbPath)}}"))
    if (archive) {
      cli::cli_alert_info(
        "{n_json} JSON file(s) in {.file {fs::path_rel(json_dir)}} will be {.strong archived} to {.file _archive/manifest_reset_TIMESTAMP/}."
      )
    } else {
      cli::cli_alert_warning(
        "{n_json} JSON file(s) in {.file {fs::path_rel(json_dir)}} will be {.strong permanently deleted}."
      )
    }
    cli::cli_alert_info(
      "Call {.code loadConceptSetManifest()} to rebuild from existing or archived JSON files."
    )
  } else if (scope == "full") {
    cli::cli_alert_danger("The following will be {.strong permanently deleted}:")
    cli::cli_bullets(c(
      "x" = "Manifest database: {.file {fs::path_rel(dbPath)}}",
      "x" = "{n_json} JSON file(s) in {.file {fs::path_rel(json_dir)}}",
      "x" = "{.file {fs::path_rel(load_csv)}} (if present)"
    ))
  }

  if (confirm) {
    answer <- readline("Type 'yes' to confirm reset, anything else to cancel: ")
    if (!identical(trimws(tolower(answer)), "yes")) {
      cli::cli_alert_info("Reset cancelled.")
      return(invisible(NULL))
    }
  }

  # ── Execute deletions ─────────────────────────────────────────────────────

  if (file.exists(dbPath)) {
    file.remove(dbPath)
    cli::cli_alert_success("Deleted manifest database: {.file {fs::path_rel(dbPath)}}")
  }

  if (scope == "manifest") {
    if (archive && dir.exists(json_dir)) {
      archive_dir <- fs::path(conceptSetsFolderPath, "_archive",
                               paste0("manifest_reset_", format(Sys.time(), "%Y%m%d_%H%M%S")))
      dir.create(archive_dir, recursive = TRUE)

      dest_dir <- fs::path(archive_dir, basename(json_dir))
      fs::dir_copy(json_dir, dest_dir)
      unlink(list.files(json_dir, full.names = TRUE, recursive = TRUE))
      n_files <- length(list.files(dest_dir, recursive = TRUE))
      cli::cli_alert_success("Archived {.file {fs::path_rel(json_dir)}} ({n_files} file(s)) to {.file {fs::path_rel(dest_dir)}}")

      cli::cli_alert_info("Archive location: {.file {fs::path_rel(archive_dir)}}")
      cli::cli_alert_info(
        "To restore: Move files from archive back to {.file json/}, then call {.code initConceptSetManifest()} and use {.code $addConceptSetFile()} to re-register."
      )
    } else if (dir.exists(json_dir)) {
      unlink(list.files(json_dir, full.names = TRUE, recursive = TRUE))
      cli::cli_alert_success("Cleared {.file {fs::path_rel(json_dir)}} ({n_json} file(s)).")
      cli::cli_alert_info(
        "Call {.code initConceptSetManifest()} then re-register concept sets with {.code $addConceptSetFile()}."
      )
    }
  } else if (scope == "full") {
    if (dir.exists(json_dir)) {
      unlink(list.files(json_dir, full.names = TRUE, recursive = TRUE))
      cli::cli_alert_success("Cleared {.file {fs::path_rel(json_dir)}} ({n_json} file(s)).")
    }
    if (file.exists(load_csv)) {
      file.remove(load_csv)
      cli::cli_alert_success("Deleted {.file {fs::path_rel(load_csv)}}.")
    }
    cli::cli_alert_info(
      "Full reset complete. Call {.code initConceptSetManifest()} to start fresh."
    )
  }

  invisible(NULL)
}

#' Create Blank Concept Sets Load File
#'
#' Creates a blank conceptSetsLoad.csv template file in the specified folder.
#'
#' @param conceptSetsFolderPath Character or NULL. Any path inside the study
#'   repository; the root is discovered with [findStudyProjectRoot()] by walking
#'   up from it, and the manifest is always read from
#'   `<root>/inputs/conceptSets/`. NULL (the default) starts from the working
#'   directory.
#' @param openFile Logical. If TRUE, opens the created file in the editor.
#'   Defaults to TRUE.
#'
#' @return Invisibly returns the file path.
#'
#' @export
createBlankConceptSetsLoadFile <- function(conceptSetsFolderPath = NULL,
                                           openFile = TRUE) {
  checkmate::assert_logical(openFile, len = 1)

  # Resolve before creating -- see createBlankCohortsLoadFile().
  project_root <- resolveStudyPath(projectPath = conceptSetsFolderPath)
  conceptSetsFolderPath <- fs::path(project_root, "inputs", "conceptSets")
  fs::dir_create(conceptSetsFolderPath)

  file_path <- fs::path(conceptSetsFolderPath, "conceptSetsLoad.csv")

  # Check if file already exists
  if (fs::file_exists(file_path)) {
    cli::cli_alert_warning("File already exists: {.file {fs::path_rel(file_path)}}")
    answer <- readline("Overwrite with blank template? (yes/no): ")
    if (!identical(trimws(tolower(answer)), "yes")) {
      cli::cli_alert_info("Operation cancelled. Existing file was not modified.")
      return(NULL)
    }
    cli::cli_alert_info("Overwriting existing file with blank template...")
  }

  template <- data.frame(
    atlasId = integer(1),
    label = character(1),
    category = character(1),
    subCategory = character(1),
    sourceCode = character(1),
    domain = character(1),
    stringsAsFactors = FALSE
  )

  file_path <- fs::path(conceptSetsFolderPath, "conceptSetsLoad.csv")
  readr::write_csv(template, file = file_path)

  cli::cli_rule("Blank Concept Sets Load File Created")
  cli::cli_text("File created at: {.file {fs::path_rel(file_path)}}")
  cli::cli_text("")
  cli::cli_h3("Column Guide:")
  cli::cli_ul(c(
    "{.field atlasId} - ATLAS concept set ID (numeric)",
    "{.field label} - Display name (e.g., 'Hypertension diagnoses')",
    "{.field category} - Broad category (e.g., 'Cardiovascular')",
    "{.field subCategory} - Optional sub-grouping",
    "{.field sourceCode} - TRUE/FALSE (usually FALSE for concept sets)",
    "{.field domain} - One of: drug_exposure, condition_occurrence, measurement, procedure, observation, visit_occurrence"
  ))
  cli::cli_text("")
  cli::cli_h3("Next Steps:")
  cli::cli_ol(c(
    "Open {.file inputs/conceptSets/conceptSetsLoad.csv} in Excel or your text editor",
    "Fill in your concept set metadata",
    "Save the file",
    "Use {.code importAtlasConceptSets()} to import JSON definitions from ATLAS",
    "Use {.code loadConceptSetManifest()} to load into your study"
  ))

  if (openFile) {
    rstudio_navigate_to_file(file = file_path)
    cli::cli_alert_info("Opening {.file {fs::path_file(file_path)}} for edits")
  }

  invisible(file_path)
}



tableExists <- function(connection, schema, tableName, dbms, databaseName = NULL) {
  tryCatch({
    DatabaseConnector::existsTable(connection, schema, tableName)
  }, error = function(e) {
    database_label <- dbms

    if (!is.null(databaseName) && !is.na(databaseName)) {
      database_label <- databaseName
    }

    cli::cli_abort(c(
      "Unable to check whether cohort table {.val {schema}.{tableName}} is available in database {.val {database_label}}.",
      i = "The table existence query failed with: {conditionMessage(e)}",
      i = "Operation: checking cohort table existence. This may indicate a warehouse, connection, permission, schema, or identifier problem."
    ), parent = e)
  })
}

# ========== MAKE cohort tables ========================#

create_main_cohort_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT,
    subject_id BIGINT,
    cohort_start_date DATE,
    cohort_end_date DATE
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_inclusion_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
  	rule_sequence INT NOT NULL,
  	name VARCHAR(255) NULL,
  	description VARCHAR(1000) NULL
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_inclusion_result_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
  	inclusion_rule_mask BIGINT NOT NULL,
  	person_count BIGINT NOT NULL,
  	mode_id INT
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_inclusion_stats_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
  	rule_sequence INT NOT NULL,
  	person_count BIGINT NOT NULL,
  	gain_count BIGINT NOT NULL,
  	person_total BIGINT NOT NULL,
  	mode_id INT
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_summary_stats_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
  	base_count BIGINT NOT NULL,
  	final_count BIGINT NOT NULL,
  	mode_id INT
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_censor_stats_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
    lost_count BIGINT NOT NULL
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}


create_checksum_table_sql <- function(schema, tableName, dbms, tempEmulationSchema) {
  sql <- "CREATE TABLE @schema.@table_name (
    cohort_definition_id BIGINT NOT NULL,
    checksum varchar(500) NOT NULL,
    start_time FLOAT,
    end_time FLOAT
  );"

  sql <- SqlRender::render(
    sql = sql,
    schema = schema,
    table_name = tableName
  )

  sql <- SqlRender::translate(
    sql = sql,
    targetDialect = dbms,
    tempEmulationSchema = tempEmulationSchema
  )

  return(sql)
}

create_cohort_table_sql <- function(type, schema, tableName, dbms, tempEmulationSchema) {
  sql <- switch(type,
    main = create_main_cohort_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    inclusion = create_inclusion_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    inclusion_result = create_inclusion_result_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    inclusion_stats = create_inclusion_stats_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    summary_stats = create_summary_stats_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    censor_stats = create_censor_stats_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    checksum = create_checksum_table_sql(
      schema = schema,
      tableName = tableName,
      dbms = dbms,
      tempEmulationSchema = tempEmulationSchema
    ),
    cli::cli_abort("Unknown cohort table type: {type}")
  )

  return(sql)
}



getCohortTableNames <- function(cohortTable = "cohort",
                                cohortSampleTable = cohortTable,
                                cohortInclusionTable = paste0(cohortTable, "_inclusion"),
                                cohortInclusionResultTable = paste0(cohortTable, "_inclusion_result"),
                                cohortInclusionStatsTable = paste0(cohortTable, "_inclusion_stats"),
                                cohortSummaryStatsTable = paste0(cohortTable, "_summary_stats"),
                                cohortCensorStatsTable = paste0(cohortTable, "_censor_stats"),
                                cohortSubsetAttritionTable = paste0(cohortTable, "_subset_attrition"),
                                cohortChecksumTable = paste0(cohortTable, "_checksum")) {
  return(list(
    cohortTable = cohortTable,
    cohortSampleTable = cohortSampleTable,
    cohortInclusionTable = cohortInclusionTable,
    cohortInclusionResultTable = cohortInclusionResultTable,
    cohortInclusionStatsTable = cohortInclusionStatsTable,
    cohortSummaryStatsTable = cohortSummaryStatsTable,
    cohortCensorStatsTable = cohortCensorStatsTable,
    cohortSubsetAttritionTable = cohortSubsetAttritionTable,
    cohortChecksumTable = cohortChecksumTable
  ))
}


#' Test whether a candidate manifest column value differs from the stored one
#'
#' SQLite rewrites the pages it touches, so an `UPDATE` that assigns the value a
#' row already holds still changes the manifest file on disk (and bumps
#' `updated_at`), which surfaces as an uncommitted change in git. Manifest
#' writers use this to drop no-op assignments before issuing an `UPDATE`.
#'
#' @param newValue The value about to be written. `NULL`, zero-length, and `NA`
#'   are all treated as "no value".
#' @param storedValue The value currently held in the manifest row.
#' @return Logical. `TRUE` when the stored value already matches.
#' @keywords internal
manifestValueUnchanged <- function(newValue, storedValue) {
  normalize <- function(x) {
    if (is.null(x) || length(x) == 0) {
      return(NA_character_)
    }
    as.character(x)[[1]]
  }

  identical(normalize(newValue), normalize(storedValue))
}


# ============================================================
# MANIFEST LAYOUT HELPERS
# ============================================================

# The manifest's definition-file layout: every cohort_type paired with the folder
# and extension its definition file is written to.
#
# syncManifest() needs two lists that have to agree -- which folders to list on
# disk, and which cohort_type rows to compare them against. They used to be
# hardcoded twenty lines apart and between them covered three of these ten
# types, so the seven builder-generated types and the whole derived/ folder were
# invisible to reconciliation in *both* directions: a deleted derived file left
# its row active and absent from the results, and a stale derived artifact was
# never reported. Deriving both lists from this one table makes them consistent
# by construction.
#
# The folders match destination_for()'s kinds: addCirceCohort() stages into
# json/, addSqlCohort() into sql/, and every builder renders into derived/.
#
# ## This table is #160's seam, and it has a trap in it
#
# Under #160 the seven builder-generated types below -- subset, union,
# complement, composite, oprior, tprior, censor -- move out to an extension
# package, leaving circe, custom and custom_derived in core. The registry
# #160 builds has to contribute the moved rows back into this table.
#
# **If it does not, sync silently reacquires the bug this table just fixed, and
# worse.** The failure is specific: those seven types all render into
# `derived/`, which core still globs because `custom_derived` lives there too.
# So an uninstalled (or unregistered) extension drops its types from the *row*
# side while the *disk* side keeps listing their folder -- and every file those
# cohorts own becomes a file-with-no-row, i.e. an orphan. Reported under
# `orphanAction = "warn"`, **deleted** under `"remove"`.
#
# That is the same "widen one list only" hazard that makes the glob and the
# filter a matched pair, except triggered by a package not being installed
# rather than by a code change. #160's open question -- must a manifest open
# when it references a cohort_type whose package is absent? -- is therefore not
# only about opening the manifest. Answering "yes, degrade gracefully" without
# also teaching sync to leave undeclared types alone turns a missing dependency
# into data loss.
#
# The conservative rule for whoever implements #160: an undeclared cohort_type
# must make sync treat its folder as out of scope, not treat its files as
# orphans.
#
# @return Tibble with columns cohort_type, dir, ext.
#
# @noRd
manifest_cohort_layout <- function() {
  layout <- dplyr::tribble(
    ~cohort_type,     ~dir,      ~ext,
    # core -- stays in picard
    "circe",          "json",    "json",
    "custom",         "sql",     "sql",
    "custom_derived", "derived", "sql",
    # builder-generated -- moves to an extension package under #160
    "subset",         "derived", "sql",
    "union",          "derived", "sql",
    "complement",     "derived", "sql",
    "composite",      "derived", "sql",
    "oprior",         "derived", "sql",
    "tprior",         "derived", "sql",
    "censor",         "derived", "sql"
  )

  return(layout)
}


# Every definition file on disk, across all folders the layout declares.
#
# @param manifest_dir Character or fs_path. The inputs/cohorts directory.
# @param layout Tibble from manifest_cohort_layout().
# @return Character vector of normalized absolute paths.
#
# @noRd
manifest_layout_files <- function(manifest_dir, layout = manifest_cohort_layout()) {
  folders <- dplyr::distinct(dplyr::select(layout, "dir", "ext"))

  found <- purrr::map2(
    folders$dir,
    folders$ext,
    function(dir, ext) {
      files <- manifest_input_files(fs::path(manifest_dir, dir), ext)
      return(files)
    }
  )

  files <- unlist(found, use.names = FALSE)
  if (is.null(files)) {
    files <- character(0)
  }

  return(files)
}


# Definition files on disk under one manifest input folder, as normalized
# absolute paths.
#
# Replaces a `dir.exists()` + `list.files(pattern=, full.names=, recursive=)`
# pair. Two deliberate choices:
#
#   * the existence check stays. `fs::dir_ls()` *warns* on a missing directory
#     even with `fail = FALSE`, where `list.files()` was silent -- and a study
#     that uses no SQL cohorts has no `sql/` folder, so the warning would fire
#     on every sync.
#   * `type = "file"` keeps a *directory* that merely looks like a definition
#     file (`inputs/cohorts/json/foo.json/`) out of the set. `list.files()`
#     included it, which made it an orphan candidate that `unlink()` then
#     silently failed to remove.
#   * **not recursive.** Registered destinations are always flat --
#     `manifest_resolve_destination()` composes
#     `fs::path(dir, <label filename>, ext = ext)` -- so a nested path is by
#     construction not a manifest file. It is builder support material: a SQL
#     fragment a builder reads, a draft, a helper. Recursing swept those in and
#     deleted them, which is how `sql/src/helpers.sql` was destroyed by a bare
#     `loadCohortManifest()` while `sql/src/helpers.R` survived purely because
#     `.R` is not a definition extension. Same shape as
#     `inputs/cohorts/R/src/`, which sits outside the builder-script check.
#
# @param dir Character or fs_path. The input folder (may not exist).
# @param ext Character. Extension without the dot, e.g. "json" or "sql".
# @return Character vector of normalized absolute paths; empty if none.
#
# @noRd
manifest_input_files <- function(dir, ext) {
  checkmate::assert_string(ext, min.chars = 1)

  if (!fs::dir_exists(dir)) {
    return(character(0))
  }

  found <- fs::dir_ls(
    dir,
    recurse = FALSE,
    type = "file",
    regexp = paste0("[.]", ext, "$")
  )

  return(as.character(found))
}


# ============================================================
# ATLAS IMPORT HELPERS
# ============================================================

#' Find all transitive downstream dependents of the given cohorts
#'
#' BFS through the reverse dependency graph stored in
#' cohort_manifest.depends_on, considering active and stale rows only.
#'
#' @param dbPath Character. Path to the manifest SQLite database.
#' @param cohort_ids Integer vector. The seed cohort IDs.
#' @param conn an optional active connection to avoid duplicate manifest connections
#' @return Integer vector of transitive dependent IDs in BFS (parent-first)
#'   order, excluding the seeds themselves.
#' @keywords internal
find_transitive_dependents <- function(dbPath, cohort_ids, conn = NULL) {
  # open connection to sqlite if active connection not supplied
  if (is.null(conn)) {
    assert_manifest_db(dbPath, table = "cohort_manifest")
    conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
    on.exit(DBI::dbDisconnect(conn))
  }

  cohort_ids <- as.integer(cohort_ids)

  rows <- DBI::dbGetQuery(
    conn,
    "SELECT id, depends_on FROM cohort_manifest
     WHERE status IN ('active', 'stale')"
  )

  if (nrow(rows) == 0) {
    return(integer(0))
  }

  # Build reverse graph: parent_id -> vector of child_ids
  reverse_graph <- list()
  for (i in seq_len(nrow(rows))) {
    child_id <- rows$id[i]
    dep_raw  <- rows$depends_on[i]

    if (!is.na(dep_raw) && nchar(dep_raw) > 0) {
      parent_ids <- tryCatch(
        as.integer(jsonlite::fromJSON(dep_raw)),
        error = function(e) integer(0)
      )

      for (pid in parent_ids) {
        pid_str <- as.character(pid)
        reverse_graph[[pid_str]] <- c(reverse_graph[[pid_str]], child_id)
      }
    }
  }

  # BFS from seed cohort_ids through the reverse graph
  visited  <- integer(0)
  queue    <- cohort_ids

  while (length(queue) > 0) {
    current  <- queue[1]
    queue    <- queue[-1]
    curr_str <- as.character(current)

    children <- reverse_graph[[curr_str]]
    if (!is.null(children)) {
      new_children <- setdiff(children, visited)
      visited <- c(visited, new_children)
      queue   <- c(queue, new_children)
    }
  }

  return(visited)
}

#' Cascade stale status to downstream dependents
#'
#' Given a set of cohort IDs whose definitions changed, marks all transitive
#' dependent cohorts as 'stale' in the manifest database. Uses BFS through
#' the reverse dependency graph stored in cohort_manifest.depends_on.
#'
#' @param dbPath Character. Path to the manifest SQLite database.
#' @param cohort_ids Integer vector. The seed cohort IDs that changed.
#' @param conn an optional active connection to avoid duplicate manifest connections
#' @return Invisibly returns the integer vector of IDs marked stale.
#' @keywords internal
cascade_stale_downstream <- function(dbPath, cohort_ids, conn = NULL) {
  # open connection to sqlite if active connection not supplied
  if (is.null(conn)) {
    assert_manifest_db(dbPath, table = "cohort_manifest")
    conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
    on.exit(DBI::dbDisconnect(conn))
  }

  visited <- find_transitive_dependents(dbPath, cohort_ids, conn = conn)

  if (length(visited) == 0) {
    return(invisible(integer(0)))
  }

  # Build parameterized IN clause with placeholders
  placeholders <- paste(rep("?", length(visited)), collapse = ", ")

  # Bulk update to stale. Rows already stale are excluded so a re-run that
  # changes nothing leaves the sqlite file byte-identical.
  DBI::dbExecute(
    conn,
    paste0(
      "UPDATE cohort_manifest SET status = 'stale', updated_at = CURRENT_TIMESTAMP",
      " WHERE id IN (", placeholders, ") AND status <> 'stale'"
    ),
    as.list(visited)
  )

  # Report
  labels <- DBI::dbGetQuery(
    conn,
    paste0("SELECT id, label FROM cohort_manifest WHERE id IN (", placeholders, ")"),
    as.list(visited)
  )
  for (i in seq_len(nrow(labels))) {
    cli::cli_alert_warning(
      "Marked stale: [{labels$id[i]}] {labels$label[i]}"
    )
  }

  invisible(visited)
}

#' Parse a manifest tags value into a named list
#'
#' Manifest tags are stored in sqlite as a JSON string, but they reach calling
#' code in several shapes: the raw JSON string (`tags_format = "json"`), a
#' nested `tag_name`/`tag_value` tibble (`tags_format = "nested"`, the default
#' for `tabulateManifest()` and the `query*()` methods), or an already-parsed
#' list. `safe_parse_tags()` normalises any of those to a named list so tag
#' handling never depends on which format it was handed.
#'
#' @param tags A JSON string, a named list, or a `tag_name`/`tag_value` data
#'   frame. `NULL`, `NA`, empty strings, and unparseable JSON all yield
#'   `list()`.
#'
#' @return A named list of tag values.
#' @noRd
safe_parse_tags <- function(tags) {
  if (is.null(tags) || length(tags) == 0) {
    return(list())
  }

  # "nested" format: one row per tag
  if (is.data.frame(tags)) {
    if (nrow(tags) == 0 || !all(c("tag_name", "tag_value") %in% names(tags))) {
      return(list())
    }
    return(stats::setNames(as.list(tags$tag_value), as.character(tags$tag_name)))
  }

  # Already parsed
  if (is.list(tags)) {
    return(as.list(tags))
  }

  tags <- as.character(tags)
  if (length(tags) != 1L || is.na(tags) || !nzchar(trimws(tags))) {
    return(list())
  }

  parsed <- tryCatch(jsonlite::fromJSON(tags), error = function(e) NULL)
  if (is.null(parsed) || length(parsed) == 0) {
    return(list())
  }

  as.list(parsed)
}

#' Pull a single tag value out of a manifest tags value
#'
#' @param tags Anything `safe_parse_tags()` accepts.
#' @param tagName Character. Name of the tag to extract.
#' @param default Value returned when the tag is absent or empty.
#'
#' @return The first value stored under `tagName`, or `default`.
#' @noRd
safe_tag_value <- function(tags, tagName, default = NA_character_) {
  parsed <- safe_parse_tags(tags)
  value <- parsed[[tagName]]
  if (is.null(value) || length(value) == 0 || all(is.na(value))) {
    return(default)
  }
  value[[1]]
}

# Reject load-file columns that picard no longer honours. Columns are otherwise
# turned into tags by list_tags_in_row(), so a retired column left in a CSV
# would silently become a tag - and land in getManifestHash() and
# tabulateManifest() - rather than being ignored. Fail loudly instead.
assert_no_retired_load_columns <- function(load_table, arg_name) {
  retired <- c(file_name = "filenames are now derived from the label")

  present <- intersect(names(retired), names(load_table))
  if (length(present) == 0) {
    return(invisible(NULL))
  }

  cli::cli_abort(c(
    "{.arg {arg_name}} contains column(s) picard no longer uses: {.field {present}}.",
    i = "{retired[[present[1]]]}.",
    i = "Delete the column(s) from the load file and re-run."
  ))
}


list_tags_in_row <- function(row) {
  # Every column that is not reserved becomes a tag. Retired columns are
  # rejected up front by assert_no_retired_load_columns(), so they cannot reach
  # this point and be mistaken for study metadata.
  reserved_cols <- c("atlasId", "label", "category")
  tag_cols <- setdiff(names(row), reserved_cols)
  tags <- list() # atlasId and other columns become tags
  for (col in tag_cols) {
    val <- row[[col]]
    if (!is.na(val) && nchar(as.character(val)) > 0) {
      tags[[col]] <- as.character(val)
    }
  }
  return(tags)
}

check_which_atlas_exist <- function(atlas_subset, input_load) {
  # get the manifest with atlas ids
  current_atlas_man <- atlas_subset |>
    dplyr::select(
      id, label, category, tags
    ) |> 
    dplyr::mutate(
      atlasId = purrr::map_int(tags, ~suppressWarnings(
        as.integer(safe_tag_value(.x, "atlasId", default = NA_integer_))
      )),
      status = "active"
    ) |>
    dplyr::select(
      id, atlasId, label, category, status
    )
  
  # show which items in the load file are new to the current manifest
  compare_man <- input_load |>
    dplyr::left_join(
      current_atlas_man |> dplyr::select(id, atlasId, status), by = c("atlasId")
    ) |>
    tidyr::replace_na(list(status = "new"))

  return(compare_man)
}


jsonToStingTags <- function(tags_json, tag_delimiter) {
  parsed_tags <- safe_parse_tags(tags_json)
  if (length(parsed_tags) == 0) {
    rr <- ""
    return(rr)
  }

  tag_values <- as.character(unlist(parsed_tags, use.names = FALSE))
  tag_names <- names(parsed_tags)
  
  if (is.null(tag_names) || any(is.na(tag_names)) || any(tag_names == "")) {
    rr <- paste(tag_values, collapse = tag_delimiter)
    return(rr)
  }
  
  tag_pairs <- paste0(tag_names, ": ", tag_values)
  rr <- paste(tag_pairs, collapse = tag_delimiter)
  return(rr)
}
