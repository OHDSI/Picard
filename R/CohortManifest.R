
#' CohortManifest R6 Class
#'
#' An R6 class that manages a collection of CohortDef objects and maintains
#' metadata in a SQLite database.
#'
#' @details
#' The CohortManifest class manages multiple cohort definitions and stores their
#' metadata in a SQLite database located at inputs/cohorts/cohortManifest.sqlite.
#' Each CohortDef is assigned a sequential ID based on its position in the manifest.
#'
#' @param dbPath Character. Path to the SQLite database file. Defaults to
#'   \code{"inputs/cohorts/cohortManifest.sqlite"}.
#'
#' @export
CohortManifest <- R6::R6Class(
  classname = "CohortManifest",
  private = list(
    .manifest = NULL,
    .dbPath = NULL,
    .projectRoot = NULL,
    .manifestDir = NULL,
    .executionSettings = NULL,
    .atlasConnection = NULL,

    # Resolve a stored file_path to an absolute path on disk.
    # See resolve_stored_path() in manifest_helpers.R. Pure string composition
    # against the repo root -- stored paths are single-convention as of the v1
    # migration, so resolution no longer probes the disk.
    resolve_path = function(stored_path) {
      resolved <- resolve_stored_path(
        stored_path = stored_path,
        project_root = private$.projectRoot
      )
      return(resolved)
    },

    # Express a path relative to the study repository root, the form stored in
    # the file_path column for newly registered files.
    to_manifest_path = function(path) {
      manifest_path_relative(path, private$.projectRoot)
    },

    # Open a connection to the manifest database, but only after checking the
    # file is still there -- hence safe_connect() rather than a bare dbConnect().
    #
    # DBI::dbConnect(RSQLite::SQLite(), path) *creates* a zero-byte file when
    # path does not exist, so an unguarded connection manufactures a table-less
    # database and the query that follows fails with an opaque "no such table"
    # (#69). The bogus file then exists, so the next loadCohortManifest() passes
    # its own existence check and fails deeper instead.
    #
    # This object holds a path, not a handle, so the file can disappear beneath
    # it mid-session -- resetCohortManifest() at "manifest" or "full" scope
    # deletes it, and so does a git checkout or a manual delete. Every method
    # that opens its own connection goes through here; only init_manifest()
    # connects directly, because creating the database is its job.
    #
    # Existence only, deliberately: it is a pure stat, so it stays free on the
    # per-cohort generation paths. See assert_manifest_db().
    safe_connect = function() {
      assert_manifest_db(
        private$.dbPath,
        table = "cohort_manifest",
        checkTable = FALSE
      )

      conn <- DBI::dbConnect(RSQLite::SQLite(), private$.dbPath)

      return(conn)
    },

    # Initialize the SQLite database
    init_manifest = function(dbPath) {
      # Create inputs/cohorts directory if it doesn't exist
      dbDir <- dirname(dbPath)
      if (!dir.exists(dbDir)) {
        dir.create(dbDir, recursive = TRUE, showWarnings = FALSE)
      }

      db_exists <- file.exists(dbPath)

      conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
      on.exit(DBI::dbDisconnect(conn))

      if (!db_exists) {
        cli::cli_alert_info("Initializing manifest at {dbPath}.")
      }

      manifest_create_table(conn, "cohort_manifest")
      manifest_migrate_schema(conn, "cohort_manifest")

      # Create unique indexes scoped to registered records. 'stale' rows are
      # still registered (they own their label and file path until deleted),
      # so they must be covered too. Older manifests carry indexes scoped to
      # status = 'active' only — drop and recreate so they widen on load.
      private$ensure_registered_index(
        conn,
        indexName = "idx_label_active",
        column = "label"
      )
      private$ensure_registered_index(
        conn,
        indexName = "idx_filepath_active",
        column = "file_path"
      )
    },

    # Create (or widen) a unique partial index covering registered rows.
    # Recreating is idempotent and cheap; it is skipped when the existing
    # index already has the wanted definition. If widening would violate
    # uniqueness (a pre-existing duplicate label/path across active and stale
    # rows), the old index is restored and the user is warned rather than
    # blocked — the R-level validators still catch new duplicates.
    ensure_registered_index = function(conn, indexName, column) {
      wanted <- paste0(
        "CREATE UNIQUE INDEX ", indexName,
        " ON cohort_manifest(", column, ") WHERE status IN ('active', 'stale')"
      )

      current <- DBI::dbGetQuery(
        conn,
        "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = ?",
        list(indexName)
      )

      if (nrow(current) > 0) {
        normalized <- gsub("\\s+", " ", trimws(current$sql[1]))
        if (identical(normalized, wanted)) {
          return(invisible(NULL))
        }
        DBI::dbExecute(conn, paste0("DROP INDEX IF EXISTS ", indexName))
      }

      created <- tryCatch({
        DBI::dbExecute(conn, wanted)
        TRUE
      }, error = function(e) {
        cli::cli_alert_warning(
          "Could not widen manifest index {indexName} to cover stale cohorts: {conditionMessage(e)}"
        )
        FALSE
      })

      if (!created && nrow(current) > 0) {
        try(DBI::dbExecute(conn, current$sql[1]), silent = TRUE)
      }

      invisible(NULL)
    },

    # Load manifest entries from SQLite into in-memory list of CohortDef objects
    load_manifest_from_db = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Stale cohorts stay loaded: their definition is still current, only the
      # DBMS generation is outdated, and generateCohorts() needs them in memory
      # to regenerate and re-activate them
      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, category, tags, file_path, hash, source_type, cohort_type
         FROM cohort_manifest
         WHERE status IN ('active', 'stale')"
      )

      if (nrow(rows) == 0) {
        private$.manifest <- list()
        return(invisible(NULL))
      }

      manifest <- list()
      for (i in seq_len(nrow(rows))) {
        row <- rows[i, ]

        # Parse tags from JSON
        if (!is.na(row$tags) && nchar(row$tags) > 0) {
          tags <- tryCatch(
            jsonlite::fromJSON(row$tags, simplifyVector = FALSE),
            error = function(e) list()
          )
        } else {
          tags <- list()
        }

        # Resolve the stored path (repo-root-relative, or a legacy convention)
        # to an absolute path before touching disk. CohortDef$new() asserts the
        # file exists, so an unresolved relative path would hard-fail here.
        resolved_path <- private$resolve_path(row$file_path)

        # Only create CohortDef if file exists (skip missing files with a warning)
        if (!file.exists(resolved_path)) {
          cli::cli_alert_warning("Cohort {row$id} ({row$label}): file missing at {row$file_path}")
          next
        }

        cd <- CohortDef$new(
          label = row$label,
          category = row$category,
          sourceType = row$source_type,
          tags = tags,
          filePath = resolved_path
        )
        cd$setId(as.integer(row$id))
        cd$setCohortType(row$cohort_type)

        manifest[[length(manifest) + 1]] <- cd
      }

      private$.manifest <- manifest
      return(invisible(NULL))
    },

    # Detect missing cohort files and update status in database
    detect_missing_cohorts = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))
      
      # Get all registered ('active' or 'stale') cohorts from database
      db_records <- tryCatch({
        DBI::dbGetQuery(
          conn,
          "SELECT id, label, file_path, status FROM cohort_manifest
           WHERE status IN ('active', 'stale')"
        )
      }, error = function(e) {
        return(data.frame())
      })
      
      if (nrow(db_records) == 0) {
        return(NULL)
      }
      
      missing_cohorts <- list()
      
      for (i in seq_len(nrow(db_records))) {
        record <- db_records[i, ]
        if (!file.exists(private$resolve_path(record$file_path))) {
          missing_cohorts[[length(missing_cohorts) + 1]] <- record
        }
      }
      
      return(missing_cohorts)
    },

    # Validate that execution settings have been set
    validateExecutionSettings = function() {
      if (is.null(private$.executionSettings)) {
        stop(
          "This operation requires ExecutionSettings. ",
          "Use setExecutionSettings() to add database configuration before proceeding."
        )
      }
    },

    # ========== PRIVATE HELPERS FOR ADD METHODS ==========

    # Validate that a label is unique among registered entries
    validate_label_unique = function(label) {
      existing_id <- private$find_registered_id_by_label(label)
      if (!is.na(existing_id)) {
        cli::cli_abort("Label '{label}' is already in use by cohort {existing_id}")
      }

      return(invisible(NULL))
    },

    # Return the id of the registered ('active' or 'stale') cohort with this
    # label, or NA if none exists. Stale cohorts still own their label — they
    # are pending regeneration, not gone.
    find_registered_id_by_label = function(label) {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      existing <- DBI::dbGetQuery(
        conn,
        "SELECT id FROM cohort_manifest WHERE label = ? AND status IN ('active', 'stale')",
        list(label)
      )

      if (nrow(existing) == 0) {
        return(NA_integer_)
      }
      as.integer(existing$id[1])
    },

    # Find the registered cohort ('active' or 'stale') for this ATLAS id (via
    # the atlasId tag). Returns a one-row data frame (id, label), or zero rows
    # if none. Stale rows count — otherwise re-importing would duplicate them.
    # Build the atlasId lookup for this manifest in one scan. Callers that add
    # many rows build it once and pass it to each add.
    build_atlas_index = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, tags FROM cohort_manifest
         WHERE status IN ('active', 'stale') AND tags IS NOT NULL"
      )

      index <- manifest_atlas_index(rows)
      return(index)
    },

    # Find the registered row carrying this atlasId, if any.
    #
    # `index` is an optional prebuilt lookup from manifest_atlas_index(). A
    # caller importing many rows builds it once and passes it to every add,
    # which is what keeps the import linear -- without it each add re-scans the
    # table and re-parses every row's tags. An index passed in is a snapshot:
    # it does not see rows inserted after it was built, which is why
    # importAtlasCohorts() rejects a load file with a duplicate atlasId.
    find_registered_atlas_registration = function(atlasId, index = NULL) {
      if (is.null(index)) {
        index <- private$build_atlas_index()
      }

      found <- manifest_atlas_index_lookup(index, atlasId)
      return(found)
    },

    # Resolve the upsert target for a derived build. Returns the existing
    # active/stale cohort id for this label, or NA when the label is new.
    # Aborts when the label exists and stopIfExists is TRUE, when it belongs
    # to a source (non-derived) cohort, when its cohort_type differs from the
    # type this builder creates (accidental label collision), or when the new
    # parents would create a dependency cycle.
    resolve_derived_upsert = function(label, stopIfExists, parent_ids, cohort_type) {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      existing <- DBI::dbGetQuery(
        conn,
        "SELECT id, cohort_type FROM cohort_manifest
         WHERE label = ? AND status IN ('active', 'stale')",
        list(label)
      )

      if (nrow(existing) == 0) {
        return(NA_integer_)
      }

      existing_id <- as.integer(existing$id[1])

      if (stopIfExists) {
        cli::cli_abort(c(
          "Label '{label}' is already in use by cohort {existing_id}.",
          i = "Re-run with {.code stopIfExists = FALSE} to update the derived cohort in place."
        ))
      }

      if (existing$cohort_type[1] %in% c("circe", "custom")) {
        cli::cli_abort(c(
          "Cohort {existing_id} ({label}) is a source cohort ({.val {existing$cohort_type[1]}}), not a derived cohort.",
          i = "Build methods can only update derived cohorts in place."
        ))
      }

      if (existing$cohort_type[1] != cohort_type) {
        cli::cli_abort(c(
          "Cohort {existing_id} ({label}) is a {.val {existing$cohort_type[1]}} cohort; this builder creates {.val {cohort_type}} cohorts.",
          i = "This looks like an accidental label collision — nothing was changed.",
          i = "To intentionally change the cohort's type, delete it and rebuild."
        ))
      }

      # Guard against cycles: the new parents must not include the cohort
      # itself or anything derived from it
      forbidden <- c(existing_id, findTransitiveDependents(private$.dbPath, existing_id, conn = conn))
      bad_parents <- intersect(as.integer(parent_ids), forbidden)
      if (length(bad_parents) > 0) {
        cli::cli_abort(
          "Updating cohort {existing_id} ({label}) with parent(s) {paste(bad_parents, collapse = ', ')} would create a dependency cycle."
        )
      }

      return(existing_id)
    },

    # Existing derived definitions are rewritten at their registered location;
    # only new cohorts derive a filename from their label.
    # Resolve where a derived cohort's generated SQL belongs, and verify no other
    # registered row already owns that path. Returns an absolute path and writes
    # nothing, so callers render only after it returns.
    #
    # Resolve where a definition file belongs, and verify no other registered
    # row already owns that path. `kind` names the input folder, so the layout
    # of inputs/cohorts/ is stated here rather than at every call site:
    #
    #   "sql"     -> inputs/cohorts/sql/<label>.sql       (staged, addSqlCohort)
    #   "json"    -> inputs/cohorts/json/<label>.json     (staged, addCirceCohort)
    #   "derived" -> inputs/cohorts/derived/<label>.sql   (rendered by a builder)
    #
    # Replaces the earlier derived_output_path(), which resolved the registered
    # path on an upsert but left a *new* cohort to compute its own filename --
    # the route by which two distinct labels mapping to one filename silently
    # overwrote each other's definition before failing on the unique index.
    destination_for = function(label, kind, existingId = NA_integer_,
                               sourcePath = NULL) {
      ext <- "sql"
      if (identical(kind, "json")) {
        ext <- "json"
      }

      destination <- manifest_resolve_destination(
        dbPath = private$.dbPath,
        table = "cohort_manifest",
        statuses = c("active", "stale"),
        label = label,
        dir = fs::path(private$.manifestDir, kind),
        ext = ext,
        project_root = private$.projectRoot,
        existingId = existingId,
        sourcePath = sourcePath
      )

      return(destination)
    },

    # Insert a new derived cohort, or — when existingId is not NA — update the
    # registered one in place (same ID and file path). On update the definition
    # columns are replaced and, *only when the definition actually changed*,
    # the cohort is marked 'stale' so the next generateCohorts() run
    # regenerates it, with stale cascading to its own dependents. Re-running a
    # build script with unchanged inputs is a no-op — it must not invalidate
    # already-generated cohorts. Tags are replaced wholesale (cleared when
    # none supplied).
    upsert_derived_cohort = function(existingId, label, category, tags, file_path,
                                     cohort_type, depends_on, dependency_rule,
                                     source_type = "derived") {
      if (is.na(existingId)) {
        return(private$insert_cohort(
          label = label,
          category = category,
          tags = tags,
          file_path = file_path,
          source_type = source_type,
          cohort_type = cohort_type,
          depends_on = depends_on,
          dependency_rule = dependency_rule
        ))
      }

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      previous <- DBI::dbGetQuery(
        conn,
        "SELECT hash, category, tags, status, file_path, depends_on, dependency_rule
         FROM cohort_manifest WHERE id = ?",
        list(existingId)
      )

      # Existing derived cohorts must be rendered to their registered path.
      # Resolve both paths so equivalent path conventions remain valid.
      resolved_file <- private$resolve_path(file_path)
      previous_file_path <- previous$file_path[1]
      previous_resolved <- private$resolve_path(previous_file_path)

      if (!identical(as.character(resolved_file), as.character(previous_resolved))) {
        cli::cli_abort(c(
          "Cannot update derived cohort {.val {label}} at a different file path.",
          i = "The registered definition is at {.path {previous_file_path}}."
        ))
      }

      resolved_file <- previous_resolved

      # The rendered file must exist at the registered location.
      hash <- if (file.exists(resolved_file)) {
        manifest_file_hash(resolved_file)
      } else {
        cli::cli_abort(c(
          "Cannot register derived cohort {.val {label}}: file not found.",
          i = "Expected a definition file at {.path {file_path}}."
        ))
      }

      depends_on_json <- jsonlite::toJSON(as.integer(depends_on), auto_unbox = FALSE)
      dep_rule_json <- if (!is.null(dependency_rule) && length(dependency_rule) > 0) {
        jsonlite::toJSON(dependency_rule, auto_unbox = TRUE)
      } else {
        NA_character_
      }

      tags_json <- if (length(tags) > 0) {
        jsonlite::toJSON(tags, auto_unbox = TRUE)
      } else {
        NA_character_
      }

      # The rendered SQL captures depends_on/dependency_rule already (they're
      # inlined into the template), so a hash diff is the main proxy for a
      # definition-affecting change; the stored parents/rule and file path are
      # compared too so nothing definition-level slips through unnoticed
      # Compare paths by resolved-absolute form so a pure path-convention
      # difference (e.g. a legacy row rewritten repo-root-relative) is not
      # mistaken for a definition change and does not mark the cohort stale.
      # A hash written before the sha256 transition is compared in its own
      # format rather than assumed stale, so an unchanged definition is not
      # reported as an edit on first run after upgrade.
      definition_changed <- !manifest_file_hash_matches(previous$hash[1], resolved_file) ||
        !identical(as.character(resolved_file), as.character(previous_resolved)) ||
        !identical(as.character(depends_on_json), as.character(previous$depends_on[1])) ||
        !identical(as.character(dep_rule_json), as.character(previous$dependency_rule[1]))
      metadata_changed <- !identical(as.character(category), as.character(previous$category[1])) ||
        !identical(as.character(tags_json), as.character(previous$tags[1]))

      # Re-running a build script with identical inputs changes nothing — leave
      # the row (and its generation status) exactly as it was
      if (!definition_changed && !metadata_changed) {
        cli::cli_alert_info(
          "Derived cohort {existingId}: {label} — definition and metadata unchanged, nothing to do"
        )
        return(existingId)
      }

      # Only a real definition change invalidates what was generated in the
      # DBMS. A metadata-only edit leaves the generated cohort valid, so the
      # existing status is preserved (an already-stale cohort stays stale).
      status_clause <- if (definition_changed) " status = 'stale'," else ""

      set_clauses <- paste0(
        "category = ?, hash = ?, source_type = ?, cohort_type = ?,",
        " depends_on = ?, dependency_rule = ?, tags = ?,", status_clause,
        " updated_at = CURRENT_TIMESTAMP"
      )
      params <- list(category, hash, source_type, cohort_type, depends_on_json, dep_rule_json, tags_json)

      DBI::dbExecute(
        conn,
        paste0("UPDATE cohort_manifest SET ", set_clauses, " WHERE id = ?"),
        c(params, list(existingId))
      )

      # This cohort's own dependents are only out of date if its definition moved
      if (definition_changed) {
        cascadeStaleDownstream(private$.dbPath, existingId, conn = conn)
      }

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      change_desc <- if (definition_changed && metadata_changed) {
        "definition and metadata updated"
      } else if (definition_changed) {
        "definition updated, metadata unchanged"
      } else {
        "definition unchanged, metadata updated"
      }
      stale_note <- if (definition_changed) " (marked stale for regeneration)" else ""
      cli::cli_alert_info("Updated derived cohort {existingId}: {label} — {change_desc}{stale_note}")
      return(existingId)
    },

    # Validate that a file_path is unique among registered entries. Stored rows
    # may use mixed path conventions (absolute, repo-root-relative, legacy
    # manifest-folder-relative), so compare on resolved-absolute form rather
    # than raw string — a raw match would let the same file be registered twice
    # under two different spellings.
    validate_filepath_unique = function(file_path) {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, file_path FROM cohort_manifest WHERE status IN ('active', 'stale')"
      )

      if (nrow(rows) == 0) {
        return(invisible(NULL))
      }

      # Raw string comparison. Stored paths are one convention as of schema v1,
      # so there is nothing to resolve: this used to resolve *every* stored path
      # on *every* add purely to compare across conventions, at ~1ms per
      # resolution, which made registering n files cost on the order of n^2
      # filesystem probes.
      hit <- which(as.character(rows$file_path) == as.character(file_path))
      if (length(hit) > 0) {
        cli::cli_abort("File path '{file_path}' is already registered to cohort {rows$id[hit[1]]}")
      }

      return(invisible(NULL))
    },

    # Every definition file on disk with no registered row behind it.
    # Shared by syncManifest() (which reports them) and cleanupOrphans()
    # (which deletes them), so the two can never disagree about the set.
    find_orphan_files = function() {
      layout <- manifest_cohort_layout()
      on_disk <- manifest_layout_files(private$.manifestDir, layout)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      placeholders <- paste(rep("?", nrow(layout)), collapse = ", ")
      rows <- DBI::dbGetQuery(
        conn,
        paste0(
          "SELECT file_path FROM cohort_manifest",
          " WHERE cohort_type IN (", placeholders, ")",
          " AND status IN ('active', 'stale')"
        ),
        as.list(layout$cohort_type)
      )

      if (nrow(rows) == 0) {
        return(on_disk)
      }

      registered <- vapply(
        rows$file_path,
        function(p) as.character(private$resolve_path(p)),
        character(1)
      )

      orphans <- on_disk[!(on_disk %in% registered)]
      return(orphans)
    },

    # Report files with no row, naming all three remedies. Which one applies
    # depends on what the file actually is, and only the analyst knows that:
    # it may be a definition they meant to register, builder support material
    # that belongs in a subfolder, or genuine leftover.
    report_orphan_files = function(orphaned_files) {
      cli::cli_alert_warning(
        "{length(orphaned_files)} unregistered file(s) in the manifest's definition folders:"
      )

      for (f in utils::head(orphaned_files, 5)) {
        cli::cli_bullets(c("!" = "{fs::path_rel(f, start = private$.projectRoot)}"))
      }

      if (length(orphaned_files) > 5) {
        cli::cli_bullets(c("!" = "... and {length(orphaned_files) - 5} more"))
      }

      cli::cli_bullets(c(
        "i" = "These are not part of the study -- nothing hashes, generates or exports them.",
        "i" = "To include one, register it with {.code addSqlCohort()} / {.code addCirceCohort()}.",
        "i" = "If it is builder support material, move it into a subfolder (e.g. {.path sql/src/}).",
        "i" = "To delete them all, call {.code $cleanupOrphans()}."
      ))

      return(invisible(orphaned_files))
    },

    # Delete files with no row. Returns both the result rows (so
    # syncManifest(orphanAction = "remove") and cleanupOrphans() report the same
    # `auto_removed_orphan` action) and the paths actually removed -- tracked
    # explicitly rather than inferred from a count, since a deletion in the
    # middle of the set can fail while later ones succeed.
    remove_orphan_files = function(orphaned_files) {
      cli::cli_rule("Removing {length(orphaned_files)} unregistered file(s) from disk")

      rows <- list()
      removed_paths <- character(0)

      for (f in orphaned_files) {
        f_rel <- fs::path_rel(f, start = private$.projectRoot)
        deleted <- tryCatch({
          # fs::file_delete() throws where unlink() only returned a status
          # code, so this tryCatch can finally fire.
          fs::file_delete(f)
          cli::cli_alert_success("Deleted unregistered file: {f_rel}")
          TRUE
        }, error = function(e) {
          cli::cli_alert_warning("Could not delete unregistered file {f_rel}: {e$message}")
          FALSE
        })

        if (deleted) {
          removed_paths <- c(removed_paths, as.character(f))
          rows[[length(rows) + 1L]] <- data.frame(
            id = NA_integer_,
            label = as.character(fs::path_ext_remove(fs::path_file(f_rel))),
            action = "auto_removed_orphan",
            stringsAsFactors = FALSE
          )
        }
      }

      ll <- list(rows = rows, paths = removed_paths)
      return(ll)
    },

    # Validate that parent cohort IDs exist and are registered. A 'stale'
    # parent is a valid parent — it is registered and will be regenerated
    # before its dependents on the next generateCohorts() run.
    validate_parent_cohorts_exist = function(cohortIds) {
      if (length(cohortIds) == 0L) {
        return(invisible(NULL))
      }

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      placeholders <- paste(rep("?", length(cohortIds)), collapse = ", ")
      existing <- DBI::dbGetQuery(
        conn,
        paste0(
          "SELECT id FROM cohort_manifest WHERE id IN (", placeholders, ")",
          " AND status IN ('active', 'stale')"
        ),
        as.list(as.integer(cohortIds))
      )

      missing_ids <- setdiff(as.integer(cohortIds), existing$id)
      if (length(missing_ids) > 0) {
        cli::cli_abort("Parent cohort ID(s) not found in active manifest: {paste(missing_ids, collapse = ', ')}")
      }
    },

    # Resolve a single manifest entry (1-row data.frame/tibble with id) to cohort ID
    resolve_single_entry_id = function(entry, arg_name) {
      if (is.null(entry)) {
        return(NULL)
      }

      if (!is.data.frame(entry)) {
        cli::cli_abort(c(
          "{.arg {arg_name}} must be a data.frame/tibble with an {.field id} column.",
          i = "Use query methods like {.code queryCohortsByLabel()} and pass the returned row."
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
          "{.arg {arg_name}} has {nrow(entry)} rows.",
          i = "Provide exactly 1 row for single-cohort inputs."
        ))
      }

      id <- entry$id[[1]]
      if (length(id) != 1 || is.na(id)) {
        cli::cli_abort("{.arg {arg_name}} must contain one non-missing cohort ID in column {.field id}.")
      }

      checkmate::assert_integerish(id, len = 1, any.missing = FALSE)
      return(as.integer(id))
    },

    # Resolve multi-row manifest entries (data.frame/tibble with id) to cohort IDs
    resolve_multi_entry_ids = function(entries, arg_name, min_len = 1L) {
      if (is.null(entries)) {
        return(NULL)
      }

      if (!is.data.frame(entries)) {
        cli::cli_abort(c(
          "{.arg {arg_name}} must be a data.frame/tibble with an {.field id} column.",
          i = "Use query methods like {.code queryCohortsByTag()} or {.code tabulateManifest()}."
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
          "{.arg {arg_name}} has {nrow(entries)} rows; expected at least {min_len}.",
          i = "Provide more manifest entries."
        ))
      }

      ids <- entries$id
      if (any(is.na(ids))) {
        cli::cli_abort("{.arg {arg_name}} contains missing values in {.field id}.")
      }

      checkmate::assert_integerish(ids, min.len = min_len, any.missing = FALSE, unique = TRUE)
      return(as.integer(ids))
    },

    register_custom_sql_cohort = function(filePath, label, category, tags = list(),
                                          stopIfExists = TRUE, dependentCohortIdList = NULL,
                                          sqlParameters = list()) {
      checkmate::assert_file_exists(filePath)
      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)
      checkmate::assert_list(dependentCohortIdList, null.ok = TRUE)
      checkmate::assert_list(sqlParameters, names = "named")

      is_dependent <- !is.null(dependentCohortIdList)

      if (is_dependent) {
        if (length(dependentCohortIdList) == 0) {
          cli::cli_abort("dependentCohortIdList must contain at least one named cohort ID")
        }

        dep_names <- names(dependentCohortIdList)
        if (is.null(dep_names) || any(is.na(dep_names)) || any(trimws(dep_names) == "")) {
          cli::cli_abort(c(
            "dependentCohortIdList must be a named list of SqlRender parameter names to cohort IDs or manifest entries.",
            i = "Each value can be an integer cohort ID (or vector of IDs), or a data.frame/tibble with an {.field id} column (e.g. from {.code queryCohortsByLabel()})."
          ))
        }

        if (!all(lengths(dependentCohortIdList) >= 1L)) {
          cli::cli_abort("Each dependentCohortIdList entry must contain at least one cohort ID")
        }

        # Each entry can be given either as the legacy integer ID route, or as
        # a manifest entry (data.frame/tibble with an id column) like the
        # other derived cohort builders - a single row resolves to one ID, a
        # multi-row table resolves to a vector (for IN (@param) clauses).
        # Labels are captured (when available) purely for the QC header below.
        resolved_ids <- list()
        resolved_labels <- list()
        for (dep_name in dep_names) {
          dep_value <- dependentCohortIdList[[dep_name]]
          if (is.data.frame(dep_value)) {
            if (nrow(dep_value) == 0) {
              cli::cli_abort("dependentCohortIdList entry {.val {dep_name}} is an empty manifest entry table.")
            } else if (nrow(dep_value) == 1) {
              resolved_ids[[dep_name]] <- private$resolve_single_entry_id(dep_value, dep_name)
            } else {
              resolved_ids[[dep_name]] <- private$resolve_multi_entry_ids(dep_value, dep_name)
            }
            resolved_labels[[dep_name]] <- if ("label" %in% names(dep_value)) as.character(dep_value$label) else NA_character_
          } else {
            checkmate::assert_integerish(dep_value, min.len = 1, any.missing = FALSE, .var.name = dep_name)
            resolved_ids[[dep_name]] <- as.integer(dep_value)
            resolved_labels[[dep_name]] <- NA_character_
          }
        }
        dependentCohortIdList <- resolved_ids

        # Entries may hold a single cohort ID or a vector of IDs (rendered
        # comma-separated by SqlRender, e.g. for IN (@param) clauses)
        dependent_ids <- unlist(dependentCohortIdList, use.names = TRUE)
        checkmate::assert_integerish(x = dependent_ids, min.len = 1, any.missing = FALSE, unique = TRUE)

        sql_param_names <- names(sqlParameters)
        if (length(sqlParameters) > 0 &&
              (is.null(sql_param_names) || any(is.na(sql_param_names)) || any(trimws(sql_param_names) == ""))) {
          cli::cli_abort("sqlParameters must be a named list of SqlRender parameter names to values")
        }

        overlap <- intersect(dep_names, sql_param_names)
        if (length(overlap) > 0) {
          cli::cli_abort("dependentCohortIdList and sqlParameters cannot share parameter name(s): {paste(overlap, collapse = ', ')}")
        }

        reserved_names <- custom_derived_reserved_param_names()
        colliding_names <- intersect(c(dep_names, sql_param_names), reserved_names)
        if (length(colliding_names) > 0) {
          cli::cli_abort(c(
            "dependentCohortIdList/sqlParameters use reserved SqlRender parameter name(s).",
            i = "Reserved names: {paste(colliding_names, collapse = ', ')}"
          ))
        }
      }

      ext <- tolower(tools::file_ext(filePath))
      if (ext != "sql") {
        cli::cli_abort("filePath must be a .sql file, got: .{ext}")
      }

      # Both flavors support label-keyed upsert (same ID, definition replaced)
      # when stopIfExists = FALSE
      existing_id <- NA_integer_
      if (is_dependent) {
        existing_id <- private$resolve_derived_upsert(
          label, stopIfExists, as.integer(unname(dependent_ids)),
          cohort_type = "custom_derived"
        )
      } else if (!stopIfExists) {
        existing_id <- private$find_registered_id_by_label(label)
      } else {
        private$validate_label_unique(label)
      }

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # A plain upsert can only overwrite another custom SQL cohort
      if (!is_dependent && !is.na(existing_id)) {
        upsert_target <- DBI::dbGetQuery(
          conn,
          "SELECT cohort_type, file_path, hash, category, tags FROM cohort_manifest WHERE id = ?",
          list(existing_id)
        )
        if (upsert_target$cohort_type[1] != "custom") {
          cli::cli_abort(c(
            "Cohort {.val {label}} has cohort_type {.val {upsert_target$cohort_type[1]}}, not {.val custom}.",
            i = "addSqlCohort() can only overwrite custom SQL cohorts."
          ))
        }
        cli::cli_alert_info("Cohort {.val {label}} already exists (ID {existing_id}) — updating in place")
      }

      sql_content <- readr::read_file(filePath)
      .validateCustomSql(sql_content, label)

      # Stage the caller's file into inputs/cohorts/sql/ under a label-derived
      # name and register the copy, so a row can never point outside the study
      # repo (which would make the manifest non-portable: syncManifest() on
      # another machine cannot find the file, soft-deletes the row and cascades
      # that delete to every derived cohort built on it).
      #
      # Validation runs first so an invalid definition never lands in inputs/.
      # The dependent branch below stages for itself - it renders the caller's
      # SQL into inputs/cohorts/derived/ - so it is skipped here.
      staged_path <- filePath
      if (!is_dependent) {
        destination <- private$destination_for(
          label = label,
          kind = "sql",
          existingId = existing_id,
          sourcePath = filePath
        )
        staged_path <- manifest_stage_file(destination, filePath, private$.projectRoot)

        # A registration that fails after the copy would leave an unregistered
        # file behind, which syncManifest() then reports as an orphan.
        registered <- FALSE
        on.exit(
          {
            if (!registered) {
              manifest_unstage_file(destination)
            }
          },
          add = TRUE
        )
      }
      rel_path <- private$to_manifest_path(staged_path)

      if (is_dependent) {
        private$validate_parent_cohorts_exist(as.integer(unname(dependent_ids)))

        has_delete <- grepl(
          "DELETE\\s+FROM\\s+@target_database_schema\\.@target_cohort_table\\s+WHERE\\s+cohort_definition_id\\s*=\\s*@target_cohort_id",
          sql_content,
          ignore.case = TRUE,
          perl = TRUE
        )
        has_insert <- grepl(
          "INSERT\\s+INTO\\s+@target_database_schema\\.@target_cohort_table\\s*\\(\\s*cohort_definition_id\\s*,\\s*subject_id\\s*,\\s*cohort_start_date\\s*,\\s*cohort_end_date\\s*\\)",
          sql_content,
          ignore.case = TRUE,
          perl = TRUE
        )

        if (!has_delete || !has_insert) {
          cli::cli_abort(c(
            "custom_derived SQL must preserve the standard Picard cohort write contract.",
            i = "Include a DELETE from {.code @target_database_schema.@target_cohort_table} using {.code @target_cohort_id}.",
            i = "Include an INSERT into {.code @target_database_schema.@target_cohort_table} with columns {.code (cohort_definition_id, subject_id, cohort_start_date, cohort_end_date)}."
          ))
        }

        # Bake the dependent cohort IDs and any extra sqlParameters directly
        # into a generated derived-cohort file (like the other derived cohort
        # types), leaving the connection/schema placeholders unrendered for
        # generateCohorts() to fill in at execution time.
        derived_dir <- make_derived_folder(private$.manifestDir)
        render_params <- c(dependentCohortIdList, sqlParameters)
        header <- format_dependent_cohort_header(resolved_ids = dependentCohortIdList, resolved_labels = resolved_labels)
        sql_path <- do.call(
          render_and_write_derived_sql,
          c(list(
            derived_dir = derived_dir,
            label = label,
            sql_content = sql_content,
            header = header,
            output_path = private$destination_for(label, "derived", existing_id)$path
          ), render_params)
        )

        cohort_id <- private$upsert_derived_cohort(
          existingId = existing_id,
          label = label,
          category = category,
          tags = tags,
          file_path = private$to_manifest_path(sql_path),
          cohort_type = "custom_derived",
          depends_on = as.integer(unname(dependent_ids)),
          dependency_rule = list(
            dependentCohortIdList = as.list(dependentCohortIdList),
            sqlParameters = if (length(sqlParameters) > 0) as.list(sqlParameters) else NULL
          ),
          source_type = "sql"
        )
      } else if (!is.na(existing_id)) {
        # Replace metadata wholesale (matching the other upsert routes): tags
        # not re-supplied here are dropped
        if (length(tags) > 0) {
          new_tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
        } else {
          new_tags_json <- NA_character_
        }
        metadata_changed <- !identical(as.character(category), as.character(upsert_target$category[1])) ||
          !identical(as.character(new_tags_json), as.character(upsert_target$tags[1]))
        private$update_cohort_def(cohortId = existing_id, category = category, tags = tags, silent = TRUE)

        # Hash the *registered* file rather than the source content: the stored
        # hash column is defined as the content of the registered file, and
        # hashing a separate read of the source would silently diverge if
        # staging ever stopped being byte-exact.
        new_hash <- manifest_file_hash(staged_path)
        # Compare paths by resolved-absolute form so a pure path-convention
        # difference is not mistaken for a definition change.
        prev_resolved <- if (!is.na(upsert_target$file_path[1])) {
          as.character(private$resolve_path(upsert_target$file_path[1]))
        } else {
          NA_character_
        }
        definition_changed <- !manifest_file_hash_matches(upsert_target$hash[1], staged_path) ||
          !identical(as.character(private$resolve_path(rel_path)), prev_resolved)

        if (!definition_changed) {
          if (metadata_changed) {
            cli::cli_alert_info("Cohort {existing_id}: {label} — definition unchanged, metadata updated")
          } else {
            cli::cli_alert_info("Cohort {existing_id}: {label} — definition and metadata unchanged")
          }
        } else {
          DBI::dbExecute(
            conn,
            "UPDATE cohort_manifest SET file_path = ?, hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(as.character(rel_path), new_hash, existing_id)
          )
          # Derived cohorts built on this definition are now out of date
          private$cascade_stale_downstream(existing_id, conn = conn)

          if (metadata_changed) {
            cli::cli_alert_success("Updated cohort {existing_id}: {label} — definition and metadata updated")
          } else {
            cli::cli_alert_success("Updated cohort {existing_id}: {label} — definition updated, metadata unchanged")
          }
        }

        private$load_manifest_from_db()
        cohort_id <- existing_id
      } else {
        cohort_id <- private$insert_cohort(
          label = label,
          category = category,
          tags = tags,
          file_path = rel_path,
          source_type = "sql",
          cohort_type = "custom",
          depends_on = NULL,
          dependency_rule = NULL
        )
      }

      if (!is_dependent) {
        registered <- TRUE
      }

      return(invisible(list(id = cohort_id, isNew = is.na(existing_id))))
    },

    # Insert a new cohort into SQLite and refresh in-memory manifest
    # Returns the assigned cohort ID
    insert_cohort = function(label, category, tags, file_path, source_type, cohort_type,
                             depends_on = NULL, dependency_rule = NULL) {
      # Validate cohort_type vs depends_on consistency
      derived_types <- c("subset", "union", "complement", "composite", "oprior", "tprior", "censor", "custom_derived")
      has_depends <- !is.null(depends_on) && length(depends_on) > 0

      if (cohort_type %in% c("circe", "custom") && has_depends) {
        cli::cli_abort(c(
          "{.val {cohort_type}} cohorts must not have dependencies.",
          i = "{.field depends_on} should be {.val NULL} for {.val {cohort_type}} cohorts."
        ))
      }

      if (cohort_type %in% derived_types && !has_depends) {
        cli::cli_abort(c(
          "{.val {cohort_type}} cohorts require at least one parent cohort.",
          i = "Provide parent cohort IDs via the {.field depends_on} parameter."
        ))
      }

      # Compute hash from file contents. Resolve the incoming path first: a
      # relative path checked/read against the wrong working directory would
      # silently produce the label sentinel or the wrong hash.
      #
      # Every add*() method now stages its file under inputs/cohorts/ before
      # reaching here (the source routes copy it, the derived builders render
      # it), so `file_path` is always inside the study repo and a missing file
      # at this point is a real error.
      resolved_file <- private$resolve_path(file_path)
      if (!file.exists(resolved_file)) {
        cli::cli_abort(c(
          "Cannot register cohort {.val {label}}: file not found.",
          i = "Expected a definition file at {.path {file_path}}."
        ))
      }
      hash <- manifest_file_hash(resolved_file)

      # Serialize tags to JSON
      if (length(tags) > 0) {
        tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
      } else {
       tags_json <-  NA_character_
      }

      # Serialize depends_on to JSON array
      if (!is.null(depends_on) && length(depends_on) > 0) {
        depends_on_json <- jsonlite::toJSON(as.integer(depends_on), auto_unbox = FALSE)
      } else {
        depends_on_json <- NA_character_
      }

      # Serialize dependency_rule to JSON
      if (!is.null(dependency_rule) && length(dependency_rule) > 0) {
        dep_rule_json <- jsonlite::toJSON(dependency_rule, auto_unbox = TRUE)
      } else {
        dep_rule_json <- NA_character_
      }

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      next_id <- DBI::dbWithTransaction(conn, {
        # Get next available ID
        max_id_result <- DBI::dbGetQuery(conn, "SELECT MAX(id) as max_id FROM cohort_manifest")
        id_val <- if (is.na(max_id_result$max_id[1])) 1L else as.integer(max_id_result$max_id[1]) + 1L

        DBI::dbExecute(
          conn,
          "INSERT INTO cohort_manifest (id, label, category, tags, file_path, hash, source_type, cohort_type, depends_on, dependency_rule, status, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)",
          list(id_val, label, category, tags_json, file_path, hash, source_type, cohort_type, depends_on_json, dep_rule_json)
        )
        id_val
      })

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      return(next_id)
    },


    # Cascade 'stale' status to all transitive downstream dependents of the
    # given cohort IDs. Delegates to the standalone cascadeStaleDownstream().
    cascade_stale_downstream = function(cohort_ids, conn = NULL) {
      cascadeStaleDownstream(private$.dbPath, cohort_ids, conn = conn)
    },

    # Update metadata for an existing cohort
    # Modifies label, category, or tags for a cohort entry in the manifest.
    # The file path remains immutable.
    update_cohort_def = function(cohortId, label = NULL, category = NULL, tags = NULL, silent = FALSE) {
      checkmate::assert_int(cohortId)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Check that cohort exists and is registered ('active' or 'stale')
      cohort_row <- DBI::dbGetQuery(
        conn,
        "SELECT * FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(cohortId)
      )

      if (nrow(cohort_row) == 0) {
        cli::cli_abort("Cohort {cohortId} not found or is deleted")
      }

      # Prepare update values
      updates <- list()

      if (!is.null(label)) {
        checkmate::assert_string(label, min.chars = 1)
        # Check label uniqueness (excluding self)
        existing <- DBI::dbGetQuery(
          conn,
          "SELECT id FROM cohort_manifest WHERE label = ? AND id != ? AND status IN ('active', 'stale')",
          list(label, cohortId)
        )
        if (nrow(existing) > 0) {
          cli::cli_abort("Label '{label}' is already in use by cohort {existing$id[1]}")
        }
        updates[["label"]] <- label
      }

      if (!is.null(category)) {
        checkmate::assert_string(category, min.chars = 1)
        updates[["category"]] <- category
      }

      if (!is.null(tags)) {
        checkmate::assert_list(tags, names = "named")
        updates[["tags"]] <- if (length(tags) > 0) {
          as.character(jsonlite::toJSON(tags, auto_unbox = TRUE))
        } else {
          NA_character_
        }
      }

      if (length(updates) == 0) {
        cli::cli_alert_info("No fields provided to update")
        return(invisible(NULL))
      }

      # Drop assignments the row already holds — writing them would bump
      # updated_at and change the sqlite file even though nothing changed
      updates <- updates[!vapply(
        names(updates),
        function(field) manifestValueUnchanged(updates[[field]], cohort_row[[field]][1]),
        logical(1)
      )]

      if (length(updates) == 0) {
        if (!silent) {
          cli::cli_alert_info("Cohort {cohortId} metadata is unchanged")
        }
        return(invisible(NULL))
      }

      # Build update query
      set_clause <- paste(names(updates), "= ?", collapse = ", ")
      params <- c(unname(updates), list(cohortId))

      DBI::dbExecute(
        conn,
        paste0("UPDATE cohort_manifest SET ", set_clause, ", updated_at = CURRENT_TIMESTAMP WHERE id = ?"),
        params
      )

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      if (!silent) {
        cli::cli_alert_success("Updated cohort {cohortId}")
      }
      invisible(NULL)
    },

    # soft delete row in sync
    soft_delete_row = function(rec_id, conn) {
      DBI::dbExecute(
        conn,
        "UPDATE cohort_manifest SET status = 'deleted', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
        list(rec_id)
      )

      private$.manifest <- purrr::keep(
        private$.manifest,
        ~ .x$getId() != rec_id
      )

      return(invisible(NULL))
    },

    flag_missing_cohort = function(rec, conn) {
      rec_id <- rec$id
      rec_label <- rec$label
      result_rows <- list()

      dependents <- findTransitiveDependents(private$.dbPath, rec_id, conn = conn)
      private$soft_delete_row(rec_id = rec_id, conn = conn)

      # A stored path that escapes the repo root was never portable: it was
      # registered before add*() staged its file (#158) and only ever resolved
      # on the machine that created it.
      if (startsWith(as.character(rec$file_path), "..")) {
        cli::cli_alert_warning(
          "Missing: {rec_label} (ID {rec_id}) — marked as deleted."
        )
        cli::cli_bullets(c(
          "!" = "Its registered path {.path {rec$file_path}} points outside the study repository.",
          "i" = "That row was created before picard staged definition files, so it only ever resolved on the machine that registered it.",
          "i" = "Re-register the definition with {.code addSqlCohort()} / {.code addCirceCohort()} to stage a copy inside {.path inputs/}."
        ))
      } else {
        cli::cli_alert_warning(
          "Missing: {rec_label} (ID {rec_id}) — marked as deleted"
        )
      }

      resolved_row <- data.frame(
        id = rec_id,
        label = rec_label,
        action = "missing_flagged",
        stringsAsFactors = FALSE
      )
      result_rows[[length(result_rows) + 1L]] <- resolved_row

      for (dep_id in dependents) {
        result_rows[[length(result_rows) + 1L]] <- private$flag_missing_dependent(
          dep_id = dep_id,
          parent_id = rec_id,
          conn = conn
        )
      }

      return(result_rows)
    },

    flag_missing_dependent = function(dep_id, parent_id, conn) {
      dep_row <- DBI::dbGetQuery(
        conn,
        "SELECT label FROM cohort_manifest WHERE id = ?",
        list(dep_id)
      )

      if (nrow(dep_row) > 0) {
        dep_label <- dep_row$label[1]
      } else {
        dep_label <- NA_character_
      }

      private$soft_delete_row(rec_id = dep_id, conn = conn)
      cli::cli_alert_warning(
        "Cascade: {dep_label} (ID {dep_id}) depends on missing cohort {parent_id} — marked as deleted"
      )

      result_row <- data.frame(
        id = dep_id,
        label = dep_label,
        action = "cascade_deleted",
        stringsAsFactors = FALSE
      )

      return(result_row)
    },

    refresh_cohort_hash = function(rec, file_path, conn) {
      rec_id <- rec$id
      rec_label <- rec$label
      result_rows <- list()

      tryCatch({
        category <- rec$category
        if (is.na(category) || nchar(category) == 0) {
          category <- "derived"
        }

        source_type <- rec$source_type
        if (is.na(source_type) || nchar(source_type) == 0) {
          source_type <- "derived"
        }

        cohort_def <- CohortDef$new(
          label = rec_label,
          category = category,
          sourceType = source_type,
          tags = list(),
          filePath = file_path
        )
        new_hash <- cohort_def$getFileHash()

        # Three outcomes, not two. The stored hash can be in the current
        # format and matching (nothing to do); still in the pre-sha256 format
        # while describing the file exactly (a re-baseline -- rewrite the
        # value, but the definition did not change, so nothing downstream is
        # stale); or genuinely disagree with the file (drift -- rewrite and
        # cascade). Collapsing the middle case into drift is what would turn an
        # upgrade into a repo-wide phantom edit.
        hash_matches <- manifest_file_hash_matches(rec$hash, file_path)
        needs_write <- !identical(new_hash, rec$hash)

        if (needs_write) {
          DBI::dbExecute(
            conn,
            "UPDATE cohort_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(new_hash, rec_id)
          )

          idx <- which(purrr::map_lgl(
            private$.manifest,
            ~ .x$getId() == rec_id
          ))

          if (length(idx) > 0) {
            cohort_def$setId(as.integer(rec_id))
            cohort_def$setCohortType(rec$cohort_type)

            if (!is.na(rec$tags) && nzchar(rec$tags)) {
              cohort_def$tags <- jsonlite::fromJSON(
                rec$tags,
                simplifyVector = FALSE
              )
            }

            private$.manifest[[idx[1]]] <- cohort_def
          }
        }

        action <- "unchanged"
        if (!hash_matches) {
          action <- "hash_updated"
        } else if (needs_write) {
          action <- "hash_rebaselined"
        }

        resolved_row <- data.frame(
          id = rec_id,
          label = rec_label,
          action = action,
          stringsAsFactors = FALSE
        )
        result_rows[[length(result_rows) + 1L]] <- resolved_row

        if (identical(action, "hash_updated")) {
          cli::cli_alert_warning("Hash updated: {rec_label} (ID {rec_id})")
          private$cascade_stale_downstream(rec_id, conn = conn)
        }
      }, error = function(e) {
        cli::cli_alert_danger("Error checking {rec_label}: {e$message}")
      })

      return(result_rows)
    }
  ),

  public = list(
    #' @description Initialize a new CohortManifest
    #'
    #' @param dbPath Character. Path to the SQLite database. Defaults to
    #'   "inputs/cohorts/cohortManifest.sqlite"
    #' @param projectRoot Character or NULL. Study repository root against which
    #'   stored file paths are resolved. When `NULL` (default) the root is
    #'   discovered once via [findStudyProjectRoot()] from the manifest's
    #'   directory and cached for the life of the object. Supply an explicit
    #'   path for tests or unusual layouts.
    initialize = function(dbPath = "inputs/cohorts/cohortManifest.sqlite",
                          projectRoot = NULL) {
      private$.dbPath <- dbPath
      private$.manifest <- list()

      # Initialize SQLite (creates schema if needed)
      private$init_manifest(dbPath)

      # Resolve the study repository root once and cache it. All path
      # resolution inside this class goes through private$.projectRoot rather
      # than re-walking the filesystem per operation.
      private$.projectRoot <- if (is.null(projectRoot)) {
        findStudyProjectRoot(dirname(dbPath))
      } else {
        checkmate::assert_string(projectRoot, min.chars = 1)
        fs::path_norm(fs::path_abs(projectRoot))
      }

      # Folder holding the manifest SQLite file, resolved to absolute now so
      # later working-directory changes cannot break path resolution.
      private$.manifestDir <- fs::path_dir(fs::path_abs(dbPath))

      # Load existing entries from SQLite into memory
      private$load_manifest_from_db()
    },

    #' Get the manifest as a list of CohortDef objects
    #'
    #' @return List. A list of CohortDef objects in the manifest, indexed by cohort ID.
    getManifest = function() {
      return(private$.manifest)
    },

    #' Compute a deterministic hash of the manifest for task-rerun detection
    #'
    #' @description
    #' Produces a single SHA256 string over everything about the active or
    #' stale cohorts that a task can depend on. Used by the study pipeline (via
    #' [shouldRerunTask()]): when it changes, tasks rerun.
    #'
    #' This is distinct from a cohort's *definition hash*
    #' (\code{CohortDef$getSqlHash()}), which covers only the rendered SQL.
    #' Tasks also select cohorts by label, category, or tag, so a change to
    #' that metadata changes the analysis even when no definition changed.
    #'
    #' For each cohort, ordered by id, the hash combines:
    #'   \itemize{
    #'     \item \code{id}, \code{label}, \code{category}, \code{tags}
    #'     \item \code{cohort_type}, \code{source_type}
    #'     \item \code{depends_on} and \code{dependency_rule} (normalized JSON)
    #'     \item the definition hash (\code{CohortDef$getSqlHash()}) of the
    #'       loaded cohort, or the sentinel \code{"<missing>"} when the cohort
    #'       file is absent from disk
    #'   }
    #'
    #' Because the definition hash is over the rendered SQL, a cosmetic
    #' reformat of a cohort's JSON that renders to identical SQL does not move
    #' the hash. JSON-valued columns are canonicalized the same way: whitespace
    #' is normalized and object keys are sorted recursively, so supplying the
    #' same tags in a different order does not move the hash, while reordering
    #' a JSON array does -- an array's order is part of its meaning. The stored
    #' file path is excluded, so path normalization does not force spurious
    #' reruns.
    #'
    #' @return Character. A SHA256 hash string. An empty manifest hashes to a
    #'   stable constant.
    getManifestHash = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, category, tags, cohort_type, source_type,
                depends_on, dependency_rule
           FROM cohort_manifest
          WHERE status IN ('active', 'stale')
          ORDER BY id"
      )

      # id -> definition hash for cohorts currently loaded in memory. A cohort
      # whose file is missing was skipped by load_manifest_from_db() and has no
      # CohortDef; it falls back to the "<missing>" sentinel below so that a
      # file disappearing (or reappearing) still moves the hash.
      sql_hash_by_id <- list()
      for (cd in private$.manifest) {
        sql_hash_by_id[[as.character(cd$getId())]] <- cd$getSqlHash()
      }

      id_chr <- as.character(rows$id)
      sql_hashes <- vapply(
        id_chr,
        function(id) sql_hash_by_id[[id]] %||% "<missing>",
        character(1)
      )

      # One "|"-joined line per cohort, ordered by id. JSON-valued columns are
      # canonicalized so a cosmetic reformat does not move the hash.
      entries <- paste(
        id_chr,
        rows$label,
        rows$category,
        vapply(rows$tags, manifest_canonical_json, character(1)),
        rows$cohort_type,
        rows$source_type,
        vapply(rows$depends_on, manifest_canonical_json, character(1)),
        vapply(rows$dependency_rule, manifest_canonical_json, character(1)),
        sql_hashes,
        sep = "|"
      )

      digest::digest(paste(entries, collapse = "\n"), algo = "sha256")
    },

    #' Review dependent cohorts and their dependency metadata
    #'
    #' @description
    #' Returns a summary tibble of all active derived cohorts (union, subset, complement,
    #' composite, oprior, tprior, censor, custom_derived) with parsed dependency
    #' information sourced directly from SQLite. Useful for quickly auditing what
    #' each derived cohort depends on and how it was built.
    #'
    #' @return A tibble with columns:
    #'   \itemize{
    #'     \item \code{id} - Cohort ID
    #'     \item \code{label} - Cohort label
    #'     \item \code{cohort_type} - One of 'union', 'subset', 'complement', 'composite',
    #'       'oprior', 'tprior', 'censor', 'custom_derived'
    #'     \item \code{parent_cohorts} - Human-readable parent list, e.g. "Label A (1), Label B (2)"
    #'     \item \code{rule_summary} - Compact summary of the dependency rule parameters
    #'     \item \code{status} - 'active', or 'stale' when the cohort awaits regeneration
    #'     \item \code{created_at} - Timestamp of creation
    #'   }
    reviewDependentCohorts = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # All registered derived cohorts (stale ones included — they are still
      # part of the study, they just await regeneration)
      derived <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, cohort_type, category, depends_on, dependency_rule, status, created_at
         FROM cohort_manifest
         WHERE status IN ('active', 'stale')
           AND cohort_type NOT IN ('circe', 'custom')
         ORDER BY id"
      )

      if (nrow(derived) == 0) {
        cli::cli_alert_info("No derived cohorts found in manifest.")
        return(tibble::tibble(
          id = integer(), label = character(), cohort_type = character(),
          category = character(), parent_cohorts = character(),
          rule_summary = character(), status = character(), created_at = character()
        ))
      }

      # Build id -> label lookup
      all_labels <- DBI::dbGetQuery(
        conn,
        "SELECT id, label FROM cohort_manifest WHERE status IN ('active', 'stale')"
      )
      label_map <- stats::setNames(all_labels$label, as.character(all_labels$id))

      # Helper: parse depends_on JSON -> "Label (id), ..."
      parse_parents <- function(depends_on_json) {
        if (is.na(depends_on_json) || nchar(depends_on_json) == 0) {
          return("None")
        }
        ids <- tryCatch(as.integer(jsonlite::fromJSON(depends_on_json)), error = function(e) integer(0))
        if (length(ids) == 0) {
          return("None")
        }
        parts <- sapply(ids, function(i) {
          lbl <- label_map[[as.character(i)]]
          if (is.null(lbl) || is.na(lbl)) paste0("(unknown: ", i, ")") else paste0(lbl, " (", i, ")")
        })
        paste(parts, collapse = ", ")
      }

      # Helper: parse dependency_rule JSON -> compact type-specific string
      parse_rule <- function(cohort_type, rule_json) {
        if (is.na(rule_json) || nchar(rule_json) == 0) {
          return("")
        }
        rule <- tryCatch(jsonlite::fromJSON(rule_json, simplifyVector = TRUE), error = function(e) list())
        if (length(rule) == 0) {
          return("")
        }
        switch(
          cohort_type,
          union = paste0("gapDays: ", rule$gapDays %||% 0),
          subset = paste(
            c(
              if (!is.null(rule$baseCohortId))   paste0("base: ",    label_map[[as.character(rule$baseCohortId)]]   %||% rule$baseCohortId),
              if (!is.null(rule$filterCohortId)) paste0("filter: ",  label_map[[as.character(rule$filterCohortId)]] %||% rule$filterCohortId),
              if (!is.null(rule$subsetLimit))    paste0("limit: ",   rule$subsetLimit),
              if (!is.null(rule$endDateType))    paste0("endDate: ", rule$endDateType)
            ),
            collapse = " | "
          ),
          complement = paste(
            c(
              if (!is.null(rule$baseCohortId))        paste0("base: ",       label_map[[as.character(rule$baseCohortId)]]        %||% rule$baseCohortId),
              if (!is.null(rule$populationCohortId))  paste0("population: ", label_map[[as.character(rule$populationCohortId)]]  %||% rule$populationCohortId)
            ),
            collapse = " | "
          ),
          composite = {
            n_ids <- if (!is.null(rule$cohortIds)) length(rule$cohortIds) else 0L
            paste0("minCohorts: ", rule$minCohorts %||% n_ids, " of ", n_ids)
          },
          oprior = paste(
            c(
              if (!is.null(rule$outcomeCohortId)) paste0("outcome: ", label_map[[as.character(rule$outcomeCohortId)]] %||% rule$outcomeCohortId),
              if (!is.null(rule$targetCohortId))  paste0("target: ",  label_map[[as.character(rule$targetCohortId)]]  %||% rule$targetCohortId),
              if (!is.null(rule$mode))            paste0("mode: ",    rule$mode),
              if (!is.null(rule$subsetLimit))     paste0("limit: ",   rule$subsetLimit),
              if (!is.null(rule$priorTimeWindowDays)) paste0("window: ", rule$priorTimeWindowDays, "d")
            ),
            collapse = " | "
          ),
          tprior = paste(
            c(
              if (!is.null(rule$targetCohortId))  paste0("target: ",  label_map[[as.character(rule$targetCohortId)]]  %||% rule$targetCohortId),
              if (!is.null(rule$outcomeCohortId)) paste0("outcome: ", label_map[[as.character(rule$outcomeCohortId)]] %||% rule$outcomeCohortId),
              if (!is.null(rule$mode))            paste0("mode: ",    rule$mode),
              if (!is.null(rule$subsetLimit))     paste0("limit: ",   rule$subsetLimit),
              if (!is.null(rule$priorTimeWindowDays)) paste0("window: ", rule$priorTimeWindowDays, "d")
            ),
            collapse = " | "
          ),
          censor = paste(
            c(
              if (!is.null(rule$targetCohortId))  paste0("target: ",  label_map[[as.character(rule$targetCohortId)]]  %||% rule$targetCohortId),
              if (!is.null(rule$censorCohortId))  paste0("censor: ",  label_map[[as.character(rule$censorCohortId)]]  %||% rule$censorCohortId)
            ),
            collapse = " | "
          ),
          custom_derived = {
            dep_map <- rule$dependentCohortIdList
            dep_part <- if (is.null(dep_map) || length(dep_map) == 0) {
              ""
            } else {
              dep_values <- unlist(dep_map, use.names = TRUE)
              parts <- mapply(function(param_name, cohort_id) {
                cohort_label <- label_map[[as.character(cohort_id)]]
                if (is.null(cohort_label) || is.na(cohort_label)) {
                  paste0(param_name, ": ", cohort_id)
                } else {
                  paste0(param_name, ": ", cohort_label, " (", cohort_id, ")")
                }
              }, names(dep_values), dep_values, USE.NAMES = FALSE)
              paste(parts, collapse = " | ")
            }

            sql_params <- rule$sqlParameters
            param_part <- if (is.null(sql_params) || length(sql_params) == 0) {
              ""
            } else {
              parts <- mapply(function(param_name, value) {
                paste0(param_name, "=", paste(unlist(value), collapse = ","))
              }, names(sql_params), sql_params, USE.NAMES = FALSE)
              paste(parts, collapse = " | ")
            }

            paste(c(dep_part, param_part)[c(dep_part, param_part) != ""], collapse = " | ")
          },
          ""
        )
      }

      result <- tibble::tibble(
        id           = derived$id,
        label        = derived$label,
        cohort_type  = derived$cohort_type,
        category     = derived$category,
        parent_cohorts = mapply(parse_parents, derived$depends_on, USE.NAMES = FALSE),
        rule_summary   = mapply(parse_rule, derived$cohort_type, derived$dependency_rule, USE.NAMES = FALSE),
        status       = derived$status,
        created_at   = derived$created_at
      )

      return(result)
    },

    #' @description Tabulate the cohort manifest
    #'
    #' @param filter Character. One of "active", "deleted", "stale", or "all".
    #'   Defaults to "active".
    #'
    #'   \code{"active"} returns every cohort registered in the study — both
    #'   \code{'active'} and \code{'stale'} rows. \code{'stale'} is a *freshness*
    #'   marker (the definition changed since it was last generated in the
    #'   database), not a lifecycle state: a stale cohort is still a full member
    #'   of the study and is regenerated by the next \code{generateCohorts()}
    #'   run. Use \code{filter = "stale"} to see just those, or read the
    #'   \code{status} column of the returned tibble.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Parse JSON tags into a nested tibble with tag_name/tag_value columns
    #'   - "json": Keep tags as raw JSON string
    #'   - "wide": Expand tags into individual columns (one per unique tag key)
    #'
    #' @return Tibble with cohort manifest data. Tags format depends on tags_format parameter.
    tabulateManifest = function(filter = c("active", "deleted", "stale", "all"),
                                tags_format = c("nested", "json", "wide")) {
      filter <- match.arg(filter)
      tags_format <- match.arg(tags_format)

      where_clause <- switch(
        filter,
        active  = "WHERE status IN ('active', 'stale')",
        deleted = "WHERE status IN ('deleted', 'purged')",
        stale   = "WHERE status = 'stale'",
        all     = ""
      )

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      sql <- paste(
        "SELECT id, label, category, tags, file_path, hash, source_type, cohort_type, status, depends_on, created_at, deleted_at",
        "FROM cohort_manifest",
        where_clause,
        "ORDER BY id"
      )

      man <- DBI::dbGetQuery(conn, sql) |>
        tibble::as_tibble()

      # Process tags based on format
      if (tags_format == "json") {
        # Keep as-is
        return(man)
      } else if (tags_format == "nested") {
        # Parse JSON string to nested tibble with tag_name/tag_value columns
        man <- man |>
          dplyr::mutate(
            tags = purrr::map(tags, function(tags_json) {
              parsed_tags <- safe_parse_tags(tags_json)
              tibble::tibble(
                tag_name = names(parsed_tags) %||% character(0),
                tag_value = purrr::map_chr(parsed_tags, function(value) {
                  if (is.null(value)) {
                    NA_character_
                  } else {
                    as.character(value)
                  }
                })
              )
            })
          )
        return(man)
      } else if (tags_format == "wide") {
        # Expand tags into wide format (one column per tag key)
        man <- man |>
          dplyr::mutate(
            tags_list = purrr::map(tags, safe_parse_tags)
          ) |>
          tidyr::unnest_wider(tags_list, names_sep = "_") |>
          dplyr::select(-tags)
        return(man)
      }
    },

    #' @description View the cohort manifest in RStudio viewer
    #'
    #' Opens an interactive RStudio viewer showing key cohort metadata:
    #' id, label, category, tags, status, and file_path. This is a convenience
    #' function for exploring manifest contents without console clutter.
    #'
    #' @param filter Character. One of "active", "deleted", "stale", or "all".
    #'   Defaults to "active", which shows every registered cohort — including
    #'   ones marked \code{'stale'} (pending regeneration). See
    #'   \code{tabulateManifest()} for the full filter semantics.
    #' @param tagDelimiter a character used to seperate tags in the view. Default is |
    #' @return Invisibly returns the tibble displayed in the viewer.
    viewManifest = function(filter = c("active", "deleted", "stale", "all"), tagDelimiter = " | ") {
      filter <- match.arg(filter)

      man <- self$tabulateManifest(filter = filter, tags_format = "json") |>
        dplyr::select("id", "label", "category", "tags", "status", "file_path") |>
        dplyr::mutate(
          tags = purrr::map_chr(.data$tags, ~jsonToStingTags(.x, tag_delimiter = tagDelimiter))
        )

      print(DT::datatable(man))
      invisible(man)
    },

    #' Review stale derived cohorts
    #'
    #' @description
    #' Returns a summary of all cohorts currently marked \code{'stale'} — meaning the
    #' cohort's own definition, or that of a parent it is built on, has changed since it
    #' was last executed. Stale cohorts are still fully registered members of the study
    #' (they appear in \code{tabulateManifest()} and the query methods) and are still
    #' valid SQL; they just need to be re-executed. \code{executeCohortGeneration()}
    #' will run them automatically regardless of checksum state, and clear the flag.
    #'
    #' Use \code{$clearDerivedCohorts()} followed by re-running your build
    #' script if you need to change build parameters rather than just re-execute.
    #'
    #' @return A tibble with columns: id, label, cohort_type, category, depends_on, updated_at.
    #'   Returns \code{NULL} invisibly if no stale cohorts exist.
    reviewStaleCohorts = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, cohort_type, category, depends_on, updated_at
         FROM cohort_manifest
         WHERE status = 'stale'
         ORDER BY id"
      )

      if (nrow(rows) == 0) {
        cli::cli_alert_success("No stale cohorts found.")
        return(invisible(NULL))
      }

      cli::cli_rule("Stale Cohorts ({nrow(rows)} total)")
      cli::cli_alert_info(
        "These cohorts (or a parent they build on) changed since they were last generated. They will be re-executed automatically by {.code executeCohortGeneration()}."
      )
      cli::cli_alert_info(
        "To change build parameters, run {.code $clearDerivedCohorts()} and rebuild."
      )

      result <- tibble::tibble(
        id          = rows$id,
        label       = rows$label,
        cohort_type = rows$cohort_type,
        category    = rows$category,
        depends_on  = rows$depends_on,
        updated_at  = rows$updated_at
      )

      print(result)
      invisible(result)
    },

    #' Clear the derived cohort tier
    #'
    #' @description
    #' Drops every derived cohort row and its generated SQL so the derived tier
    #' can be rebuilt with new parameters. Base cohorts (\code{circe},
    #' \code{custom}) and their source files are untouched, and the manifest
    #' database itself survives -- this is an authoring-loop operation, safe to
    #' run repeatedly, not a teardown.
    #'
    #' Derived cohorts are identified by exclusion (any \code{cohort_type} that
    #' is not \code{circe} or \code{custom}), so a cohort type added later is
    #' covered without this method having to know about it.
    #'
    #' \code{inputs/cohorts/derived/} holds build output, not source: every file
    #' in it is regenerated from a manifest row plus a template, so clearing it
    #' loses nothing that cannot be rebuilt. Hand-written SQL belongs in
    #' \code{inputs/cohorts/sql/} and is untouched.
    #'
    #' Replaces \code{resetCohortManifest(scope = "derived")}, which has been
    #' removed: a routine authoring action should not sit one string literal away
    #' from \code{scope = "full"}, which also drops the study's OMOP cohort
    #' tables.
    #'
    #' @param confirm Logical. If TRUE (default), the user must type "yes" to
    #'   proceed. Set to FALSE for non-interactive use.
    #'
    #' @return Integer. The number of derived cohort records removed.
    clearDerivedCohorts = function(confirm = TRUE) {
      checkmate::assert_logical(confirm, len = 1)

      derivedDir <- fs::path(private$.manifestDir, "derived")

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn), add = TRUE)

      nRows <- DBI::dbGetQuery(
        conn,
        "SELECT COUNT(*) AS n FROM cohort_manifest
          WHERE status IN ('active', 'stale') AND cohort_type NOT IN ('circe', 'custom')"
      )$n

      nFiles <- 0L
      if (fs::dir_exists(derivedDir)) {
        nFiles <- length(fs::dir_ls(derivedDir, recurse = TRUE, type = "file"))
      }

      cli::cli_rule("Clear Derived Cohorts")

      if (nRows == 0L && nFiles == 0L) {
        cli::cli_alert_info(
          "No derived cohorts registered and no files in {.file {fs::path_rel(derivedDir)}} \u2014 nothing to clear."
        )

        return(0L)
      }

      cli::cli_alert_danger("The following will be {.strong permanently deleted}:")
      cli::cli_bullets(c(
        "x" = "{nRows} derived cohort record(s) from the manifest database",
        "x" = "{nFiles} generated file(s) in {.file {fs::path_rel(derivedDir)}}"
      ))
      cli::cli_alert_info("Base cohorts (circe, custom) and their source files are preserved.")

      if (confirm) {
        answer <- readline("Type 'yes' to confirm, anything else to cancel: ")
        if (!identical(trimws(tolower(answer)), "yes")) {
          cli::cli_alert_info("Cancelled.")

          return(0L)
        }
      }

      DBI::dbExecute(
        conn,
        "DELETE FROM cohort_manifest WHERE cohort_type NOT IN ('circe', 'custom')"
      )
      cli::cli_alert_success("Removed {nRows} derived cohort record(s) from the manifest database.")

      if (nFiles > 0L) {
        fs::file_delete(fs::dir_ls(derivedDir, recurse = TRUE, type = "file"))
        cli::cli_alert_success("Cleared {.file {fs::path_rel(derivedDir)}} ({nFiles} file(s)).")
      }

      private$load_manifest_from_db()

      cli::cli_alert_info(
        "Rebuild with {.code $buildUnionCohort()}, {.code $buildSubsetCohortTemporal()}, etc."
      )

      return(nRows)
    },

    #' Reload the in-memory manifest from the SQLite database
    #'
    #' @description
    #' Re-reads all active cohort records from SQLite and rebuilds the in-memory
    #' list of CohortDef objects. Useful after external changes to the database
    #' (e.g., after \code{$clearDerivedCohorts()}).
    #'
    #' @return Invisible self.
    reloadFromDb = function() {
      private$load_manifest_from_db()
      invisible(self)
    },

    #' Get the manifest path
    #'
    #' @return Character. The path to the SQLite database.
    getDbPath = function() {
      private$.dbPath
    },

    #' Get the study repository root
    #'
    #' @return Character. The cached study repository root used to resolve
    #'   stored file paths.
    getProjectRoot = function() {
      private$.projectRoot
    },

    #' Get the execution settings
    #'
    #' @return Object. The execution settings object for DBMS cohort generation, or NULL if not set.
    getExecutionSettings = function() {
      private$.executionSettings
    },

    #' Set the execution settings
    #'
    #' @param executionSettings Object. Execution settings for DBMS cohort generation.
    setExecutionSettings = function(executionSettings) {
      private$.executionSettings <- executionSettings
    },

    #' Get the stored ATLAS connection
    #'
    #' @return The ATLAS connection object, or NULL if not set.
    getAtlasConnection = function() {
      private$.atlasConnection
    },

    #' Set an ATLAS connection for use by add/import methods
    #'
    #' Stores a connection so it does not need to be passed to
    #' `addAtlasCohort()` or `importAtlasCohorts()` on every call.
    #'
    #' @param atlasConnection An ATLAS connection object (from `getAtlasConnection()`).
    #'
    #' @return Invisible self for method chaining.
    setAtlasConnection = function(atlasConnection) {
      private$.atlasConnection <- atlasConnection
      invisible(self)
    },

    # ========== ADD METHODS ==========

    #' @description Add a single cohort from ATLAS
    #'
    #' Fetches a cohort JSON from ATLAS, saves it to `json/`, and registers
    #' the cohort in the manifest.
    #'
    #' @param atlasId Integer. The ATLAS cohort definition ID.
    #' @param label Character. Display name for the cohort.
    #' @param category Character. Required classification (e.g., 'target', 'outcome').
    #' @param tags Named list. Optional metadata tags.
    #' @param atlasConnection An ATLAS connection object (e.g., from ROhdsiWebApi::createConnectionDetails)
    #'   with a method `getCohortDefinition(cohortId)` that returns a list with an `expression` element.
    #'   If `NULL`, falls back to the connection stored via `$setAtlasConnection()`.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active cohort with this label is already registered. If FALSE, fetches
    #'   the current definition from ATLAS and updates the registered cohort in
    #'   place — same ID and file path, hash refreshed, `category`/`tags`/atlasId
    #'   replaced, derived dependents marked 'stale'. An unchanged definition
    #'   leaves the file untouched. Default: TRUE (fail-safe).
    #' @param atlasIndex Named list or NULL. An optional prebuilt atlasId lookup
    #'   from `manifest_atlas_index()`, used instead of scanning the manifest.
    #'   `importAtlasCohorts()` builds one once and passes it to every row,
    #'   which is what keeps a bulk import linear rather than quadratic. An
    #'   index is a snapshot taken before the first insert, so a caller reusing
    #'   one across several adds must ensure the atlasIds are distinct — which
    #'   is why `importAtlasCohorts()` rejects a duplicate atlasId in the load
    #'   file. Leave `NULL` (default) for a standalone call.
    #'
    #' @return Invisible integer. The assigned cohort ID.
    addAtlasCohort = function(atlasId, label, category, tags = list(), atlasConnection = NULL, stopIfExists = TRUE,
                              atlasIndex = NULL) {
      if (is.null(atlasConnection)) {
        atlasConnection <- private$.atlasConnection
      }

      if (is.null(atlasConnection)) {
        cli::cli_abort(c(
          "No ATLAS connection available.",
          i = "Supply {.arg atlasConnection} or call {.code $setAtlasConnection()} first."
        ))
      }

      checkmate::assert_int(atlasId)
      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)

      # Upsert path: refresh the registered cohort from ATLAS in place
      renamed_from <- NA_character_
      if (!stopIfExists) {
        # The label is the manifest's identity, so it is the primary lookup.
        existing_id <- private$find_registered_id_by_label(label)

        # Rename: the label moved, but this ATLAS cohort is already registered.
        # Only consulted on the ATLAS route and only once the caller has asked
        # for an in-place update, so atlasId stays what it is everywhere else —
        # an API locator, not an identity. Without this a relabelled row
        # reached the duplicate guard below and aborted, telling the caller to
        # re-run under the *old* label (#121). Lockstep with
        # ConceptSetManifest$addAtlasConceptSet().
        if (is.na(existing_id)) {
          prior <- private$find_registered_atlas_registration(atlasId, index = atlasIndex)
          if (nrow(prior) > 0) {
            existing_id <- as.integer(prior$id[1])
            renamed_from <- as.character(prior$label[1])
          }
        }

        if (!is.na(existing_id)) {
          if (is.na(renamed_from)) {
            cli::cli_alert_info("Cohort {.val {label}} already exists (ID {existing_id}) — updating from ATLAS in place")
          } else {
            cli::cli_alert_info("ATLAS cohort {atlasId} is registered as {.val {renamed_from}} (ID {existing_id}) — relabelling to {.val {label}} and updating from ATLAS in place")
          }

          conn <- private$safe_connect()
          on.exit(DBI::dbDisconnect(conn))

          existing <- DBI::dbGetQuery(
            conn,
            "SELECT file_path, hash, cohort_type, category, tags FROM cohort_manifest WHERE id = ?",
            list(existing_id)
          )

          if (existing$cohort_type[1] != "circe") {
            cli::cli_abort(c(
              "Cohort {.val {label}} has cohort_type {.val {existing$cohort_type[1]}}, not {.val circe}.",
              i = "addAtlasCohort() can only overwrite circe JSON cohorts."
            ))
          }

          # Identity guard: the registered cohort must be the same ATLAS cohort,
          # otherwise this is almost certainly an accidental label collision
          registered_tags <- safe_parse_tags(existing$tags[1])
          registered_atlas_id <- registered_tags$atlasId
          if (is.null(registered_atlas_id)) {
            cli::cli_abort(c(
              "Cohort {.val {label}} (ID {existing_id}) was not registered from ATLAS (no atlasId tag).",
              i = "addAtlasCohort() only updates cohorts it registered — check the label, or update the cohort via its original route."
            ))
          }
          if (as.integer(registered_atlas_id) != as.integer(atlasId)) {
            cli::cli_abort(c(
              "Cohort {.val {label}} (ID {existing_id}) is registered as ATLAS id {registered_atlas_id}, but atlasId {atlasId} was passed.",
              i = "This looks like an accidental label collision — nothing was changed.",
              i = "To intentionally repoint the cohort to a different ATLAS id, first update its atlasId tag with {.code updateCohortTags()}."
            ))
          }

          cohort_def <- tryCatch(
            atlasConnection$getCohortDefinition(cohortId = atlasId),
            error = function(e) {
              cli::cli_abort("Failed to fetch cohort {atlasId} from ATLAS: {e$message}")
            }
          )

          # Refresh metadata (category, tags, atlasId) regardless of content change
          tags$atlasId <- as.integer(atlasId)

          if (length(tags) > 0) {
            new_tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
          } else {
            new_tags_json <- NA_character_
          }

          metadata_changed <- !identical(as.character(category), as.character(existing$category[1])) ||
            !identical(as.character(new_tags_json), as.character(existing$tags[1])) ||
            !is.na(renamed_from)
          # The label is passed too so a rename lands; update_cohort_def()
          # excludes self from its uniqueness check, so re-passing an unchanged
          # label is a no-op.
          private$update_cohort_def(
            cohortId = existing_id, label = label, category = category, tags = tags, silent = TRUE
          )

          # Write to a temp file first so a failed write cannot clobber the
          # registered JSON, and unchanged definitions leave the file untouched.
          # Resolve the stored path so the copy lands next to the registered
          # file regardless of the caller's working directory.
          file_path <- private$resolve_path(existing$file_path[1])
          tmp_json <- tempfile(fileext = ".json")
          readr::write_lines(cohort_def$expression[1], tmp_json)
          new_hash <- manifest_file_hash(tmp_json)
          definition_changed <- !manifest_file_hash_matches(existing$hash[1], tmp_json)

          if (!definition_changed) {
            unlink(tmp_json)
            if (metadata_changed) {
              cli::cli_alert_info("Cohort {existing_id}: {label} — definition unchanged, metadata updated")
            } else {
              cli::cli_alert_info("Cohort {existing_id}: {label} — definition and metadata unchanged")
            }
            return(invisible(existing_id))
          }

          if (!dir.exists(dirname(file_path))) {
            dir.create(dirname(file_path), recursive = TRUE)
          }
          file.copy(tmp_json, file_path, overwrite = TRUE)
          unlink(tmp_json)

          DBI::dbExecute(
            conn,
            "UPDATE cohort_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(new_hash, existing_id)
          )

          # Derived cohorts built on this definition are now out of date
          private$cascade_stale_downstream(existing_id, conn = conn)

          # Refresh in-memory manifest
          private$load_manifest_from_db()

          if (metadata_changed) {
            cli::cli_alert_success("Updated ATLAS cohort {existing_id}: {label} — definition and metadata updated")
          } else {
            cli::cli_alert_success("Updated ATLAS cohort {existing_id}: {label} — definition updated, metadata unchanged")
          }
          return(invisible(existing_id))
        }
      }

      # Validate label uniqueness
      private$validate_label_unique(label)

      # Guard: the same ATLAS cohort must not be imported twice under
      # different labels. Only reachable with stopIfExists = TRUE — the rename
      # path above handles the relabel case.
      dup <- private$find_registered_atlas_registration(atlasId, index = atlasIndex)
      if (nrow(dup) > 0) {
        cli::cli_abort(c(
          "ATLAS cohort {atlasId} is already registered as cohort {dup$id[1]} ({dup$label[1]}).",
          i = "To update it in place, re-run with {.code stopIfExists = FALSE}; that also relabels it to {.val {label}} if the label has changed.",
          i = "{.code updateAtlasCohorts()} refreshes definitions but never changes a label."
        ))
      }

      # Fetch cohort JSON from ATLAS via connection object
      tryCatch({
        cohort_def <- atlasConnection$getCohortDefinition(cohortId = atlasId)
        expression_json <- cohort_def$expression[1]
      }, error = function(e) {
        cli::cli_abort("Failed to fetch cohort {atlasId} from ATLAS: {e$message}")
      })

      # Save JSON to json/ directory
      cohorts_dir <- private$.manifestDir
      json_dir <- fs::path(cohorts_dir, "json")

      if (!dir.exists(json_dir)) {
        dir.create(json_dir, recursive = TRUE)
      }

      # extract cohort name from definition to use as file name (fallback to label if not available)
      # ATLAS supplies saveName (already snake_case, and carrying the ATLAS id
      # which is part of the import identity) - it keeps winning. The fallback
      # used the raw label, so a label containing "/" would try to write into a
      # subdirectory; route it through the shared filename helper instead.
      cohort_name <- manifest_label_to_filename(label)
      if (!is.null(cohort_def$saveName[1]) && cohort_def$saveName[1] != "") {
        cohort_name <- cohort_def$saveName[1]
      }
      json_path <- fs::path(json_dir, paste0(cohort_name, ".json"))
      readr::write_lines(expression_json, json_path) # make line ending always \\n

      tags$atlasId <- as.integer(atlasId) # add the atlas id as a tag

      # Register in manifest
      cohort_id <- private$insert_cohort(
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(json_path),
        source_type = "atlas",
        cohort_type = "circe"
      )

      cli::cli_alert_success("Added ATLAS cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Batch-import cohorts from ATLAS via a cohortsLoad dataframe
    #'
    #' Either create a dataframe or read in a csv file with columns `atlasId`, `label`, `category` (required) plus any
    #' additional columns treated as tag key-value pairs for tags. Calls `addAtlasCohort()` for each row.
    #'
    #' The load file is kept in the study repository as the record of which
    #' ATLAS cohorts the study uses. By default, rows whose atlasId is already
    #' registered in the manifest are an error, not an update, so an import
    #' only adds new cohorts. Set `stopIfExists = FALSE` to instead update
    #' those rows in place (delegates to `addAtlasCohort(stopIfExists = FALSE)`
    #' for each), which lets the whole load file be re-imported on every run.
    #' To sync registered cohorts with ATLAS without re-importing, use
    #' `updateAtlasCohorts()`.
    #'
    #' @param cohortsLoad a data frame requiring the columns atlasId, label and category used to bulk add cohorts to the manifest
    #' @param atlasConnection An ATLAS connection object with a `getCohortDefinition(cohortId)` method.
    #'   If `NULL`, falls back to the connection stored via `$setAtlasConnection()`.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when any
    #'   load row's atlasId is already registered in the manifest. If FALSE,
    #'   those rows are updated in place instead (same ID/file path, hash
    #'   refreshed, category/tags replaced) via `addAtlasCohort(stopIfExists = FALSE)`.
    #'   Default: TRUE (fail-safe).
    #'
    #' @return Invisible tibble of imported cohorts.
    importAtlasCohorts = function(cohortsLoad, atlasConnection = NULL, stopIfExists = TRUE) {
      # Validate the load table before requiring a connection: a malformed
      # load file is the caller's problem either way, and reporting it only
      # after an ATLAS connection is configured hides it behind unrelated setup.
      assert_no_retired_load_columns(cohortsLoad, "cohortsLoad")

      if (is.null(atlasConnection)) {
        atlasConnection <- private$.atlasConnection
      }

      if (is.null(atlasConnection)) {
        cli::cli_abort(c(
          "No ATLAS connection available.",
          i = "Supply {.arg atlasConnection} or call {.code $setAtlasConnection()} first."
        ))
      }

      checkmate::assert_flag(stopIfExists)

      # Validate required columns
      required_cols <- c("atlasId", "label", "category")
      checkmate::assert_data_frame(cohortsLoad, min.cols = 3)
      missing_cols <- setdiff(required_cols, names(cohortsLoad))
      if (length(missing_cols) > 0) {
        cli::cli_abort("cohortsLoad missing required columns: {paste(missing_cols, collapse = ', ')}")
      }

      # A load file naming the same ATLAS cohort, or the same label, twice is a
      # user error -- and it has to be refused before the loop, because the
      # atlasId lookup below is built once and would not see a row inserted
      # earlier in the same import.
      assert_no_duplicate_atlas_load_rows(cohortsLoad, what = "cohort")

      # Determine which cohorts are new and need to be loaded
      cm_atlas_subset <- self$queryCohortsByTagName(tagName = "atlasId", tags_format = "json")
      cohort_load_2 <- check_which_atlas_exist(cm_atlas_subset, cohortsLoad)

      # One scan, parsed once, reused by every add below. Previously each
      # addAtlasCohort() re-scanned the table and re-parsed every row's tags,
      # so importing n cohorts cost on the order of n^2 JSON parses.
      atlas_index <- private$build_atlas_index()

      # Header
      cli::cli_rule("ATLAS Cohort Import")
      cli::cli_alert_info("Evaluating {nrow(cohortsLoad)} cohort(s) from load file")

      # Subset New Cohorts
      new_cohorts <- cohort_load_2 |>
        dplyr::filter(status == "new")

      existing_cohorts <- cohort_load_2 |>
        dplyr::filter(status == "active")

      assigned_ids <- rep(NA_integer_, nrow(cohort_load_2))

      # By default registered rows are an error, not an update: fail fast
      # before importing anything, unless the caller opted into upserting.
      if (stopIfExists && nrow(existing_cohorts) > 0) {
        offending <- paste0(
          "[", existing_cohorts$id, "] ", existing_cohorts$label,
          " (atlasId ", existing_cohorts$atlasId, ")"
        )
        cli::cli_abort(c(
          "{nrow(existing_cohorts)} cohort(s) in the load file are already registered in the manifest:",
          stats::setNames(offending, rep("x", length(offending))),
          i = "To import only new rows, keep the import commented out until you add rows to the load csv.",
          i = "To update registered rows in place on every run, re-run with {.code stopIfExists = FALSE}.",
          i = "To sync registered cohorts with ATLAS, run {.code updateAtlasCohorts()}."
        ))
      }

      # Fail fast on label collisions too, before any row is imported
      colliding <- new_cohorts$label[
        purrr::map_lgl(new_cohorts$label, function(l) !is.na(private$find_registered_id_by_label(l)))
      ]
      if (length(colliding) > 0) {
        cli::cli_abort(c(
          "{length(colliding)} label(s) in the load file are already in use: {paste(colliding, collapse = ', ')}.",
          i = "Labels must be unique in the manifest. Rename them in the load csv or remove the rows."
        ))
      }

      # Process new cohorts
      if(nrow(new_cohorts) > 0) {
        cli::cli_rule("Adding {nrow(new_cohorts)} new cohort(s)")
        for (i in seq_len(nrow(new_cohorts))) {
          row <- new_cohorts[i, ]
          row_index <- which(cohort_load_2$atlasId == row$atlasId)[1]
          additional_tags <- list_tags_in_row(row)
          # Delegate to addAtlasCohort for actual manifest insertion
          cohort_id <- self$addAtlasCohort(
            atlasId = row$atlasId,
            label = row$label,
            category = row$category,
            tags = additional_tags,
            atlasConnection = atlasConnection,
            atlasIndex = atlas_index
          )
          assigned_ids[[row_index]] <- cohort_id
        }
      }

      # Update existing cohorts in place (stopIfExists = FALSE only)
      if (!stopIfExists && nrow(existing_cohorts) > 0) {
        cli::cli_rule("Updating {nrow(existing_cohorts)} existing cohort(s)")
        for (i in seq_len(nrow(existing_cohorts))) {
          row <- existing_cohorts[i, ]
          row_index <- which(cohort_load_2$atlasId == row$atlasId)[1]
          additional_tags <- list_tags_in_row(row)
          # Delegate to addAtlasCohort's upsert path for the in-place update
          cohort_id <- self$addAtlasCohort(
            atlasId = row$atlasId,
            label = row$label,
            category = row$category,
            tags = additional_tags,
            atlasConnection = atlasConnection,
            stopIfExists = FALSE,
            atlasIndex = atlas_index
          )
          assigned_ids[[row_index]] <- cohort_id
        }
      }

      cohort_load_2 <- cohort_load_2 |>
        dplyr::mutate(id = dplyr::coalesce(id, assigned_ids))

      # Build and print final summary table
      summary_tbl <- cohort_load_2 |>
        dplyr::mutate(
          message = dplyr::case_when(
            status == "new" ~ "Successfully added to manifest",
            status == "active" & !stopIfExists ~ "Updated in manifest",
            TRUE ~ "Unknown"
          )
        ) |>
        dplyr::select(dplyr::any_of(c("id", "label", "atlasId", "status", "message")))

      cli::cli_rule("Import Summary ({nrow(summary_tbl)} cohort(s) total)")
      print(summary_tbl)

      invisible(cohort_load_2)
    },

    #' @description Add a Capr cohort
    #'
    #' Takes a Capr Cohort object, exports it to JSON in `json/`, and registers
    #' the cohort in the manifest.
    #'
    #' @param caprCohort A Capr Cohort object (inherits from "Cohort").
    #' @param label Character. Display name for the cohort.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active cohort with this label is already registered. If FALSE, updates
    #'   the existing cohort in place via `updateCaprCohort()` — the cohort
    #'   keeps its ID and file path, and `category`/`tags` replace the
    #'   registered metadata (previous tags are dropped if none are supplied).
    #'   Default: TRUE (fail-safe).
    #'
    #' @return Invisible integer. The assigned cohort ID.
    addCaprCohort = function(caprCohort, label, category, tags = list(), stopIfExists = TRUE) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort(c(
          "Package {.pkg Capr} is required for addCaprCohort().",
          "i" = "Install with: {.code remotes::install_github('ohdsi/Capr')}"
        )
        )
      }

      if (!inherits(caprCohort, "Cohort")) {
        cli::cli_abort("caprCohort must be a Capr Cohort object (inherits from 'Cohort')")
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)

      # Upsert path: update the existing cohort in place instead of erroring
      if (!stopIfExists) {
        existing_id <- private$find_registered_id_by_label(label)
        if (!is.na(existing_id)) {
          conn <- private$safe_connect()
          before <- DBI::dbGetQuery(
            conn,
            "SELECT category, tags FROM cohort_manifest WHERE id = ?",
            list(existing_id)
          )
          DBI::dbDisconnect(conn)

          cli::cli_alert_info("Cohort {.val {label}} already exists (ID {existing_id}) — updating in place")
          # updateCaprCohort() reports whether the JSON definition itself changed
          self$updateCaprCohort(caprCohort, label = label)

          # Replace metadata wholesale (matching addAtlasCohort): tags not
          # re-supplied here are dropped.
          if (length(tags) > 0) {
            new_tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
          } else {
            new_tags_json <- NA_character_
          }
          metadata_changed <- !identical(as.character(category), as.character(before$category[1])) ||
            !identical(as.character(new_tags_json), as.character(before$tags[1]))
          private$update_cohort_def(cohortId = existing_id, category = category, tags = tags, silent = TRUE)

          if (metadata_changed) {
            cli::cli_alert_info("Cohort {existing_id}: {label} — metadata updated (category/tags)")
          }
          return(invisible(existing_id))
        }
      }

      # Validate label uniqueness
      private$validate_label_unique(label)

      # Export Capr cohort to JSON
      cohorts_dir <- dirname(private$.dbPath)
      json_dir <- fs::path(cohorts_dir, "json")
      if (!dir.exists(json_dir)) dir.create(json_dir, recursive = TRUE)

      safe_label <- gsub("[^a-zA-Z0-9_-]", "_", label)
      json_path <- fs::path(json_dir, paste0(safe_label, ".json"))

      Capr::writeCohort(caprCohort, json_path)

      # Register in manifest
      cohort_id <- private$insert_cohort(
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(json_path),
        source_type = "capr",
        cohort_type = "circe"
      )

      cli::cli_alert_success("Added Capr cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Update an existing Capr cohort's JSON definition
    #'
    #' Takes a revised Capr Cohort object and upserts it over a cohort already
    #' registered via `addCaprCohort()`: the JSON file recorded in the manifest
    #' is overwritten in place and the manifest hash is refreshed, so the cohort
    #' keeps its ID and file path. Any derived cohorts that depend on it are
    #' marked 'stale'. If the new definition is identical to the registered one,
    #' nothing is changed.
    #'
    #' @param caprCohort A Capr Cohort object (inherits from "Cohort").
    #' @param label Character. Label of the active cohort to update.
    #'
    #' @return Invisible integer. The cohort ID.
    updateCaprCohort = function(caprCohort, label) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort(c(
          "Package {.pkg Capr} is required for updateCaprCohort().",
          "i" = "Install with: {.code remotes::install_github('ohdsi/Capr')}"
        )
        )
      }

      if (!inherits(caprCohort, "Cohort")) {
        cli::cli_abort("caprCohort must be a Capr Cohort object (inherits from 'Cohort')")
      }

      checkmate::assert_string(label, min.chars = 1)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      existing <- DBI::dbGetQuery(
        conn,
        "SELECT id, file_path, hash, cohort_type, source_type FROM cohort_manifest
         WHERE label = ? AND status IN ('active', 'stale')",
        list(label)
      )

      if (nrow(existing) == 0) {
        cli::cli_abort(c(
          "No active cohort with label {.val {label}} found in the manifest.",
          "i" = "Use {.code addCaprCohort()} to register a new cohort."
        ))
      }

      if (existing$cohort_type[1] != "circe") {
        cli::cli_abort(c(
          "Cohort {.val {label}} has cohort_type {.val {existing$cohort_type[1]}}, not {.val circe}.",
          "i" = "updateCaprCohort() can only overwrite circe JSON cohorts."
        ))
      }

      # Ownership guard: only cohorts registered via Capr may be updated here,
      # otherwise a reused label would silently clobber e.g. an ATLAS cohort
      registered_source_type <- as.character(existing$source_type[1])
      if (!identical(registered_source_type, "capr")) {
        cli::cli_abort(c(
          "Cohort {.val {label}} (ID {existing$id[1]}) was not registered via Capr (source_type: {.val {registered_source_type}}).",
          "i" = "This looks like an accidental label collision — nothing was changed.",
          "i" = "updateCaprCohort() only updates cohorts added by addCaprCohort() — check the label, or update the cohort via its original route."
        ))
      }

      cohort_id <- as.integer(existing$id[1])
      # Resolve the stored path so the copy lands next to the registered file
      # regardless of the caller's working directory.
      file_path <- private$resolve_path(existing$file_path[1])

      # Export to a temp file first so a failed write cannot clobber the
      # registered JSON, and unchanged definitions leave the file untouched
      tmp_json <- tempfile(fileext = ".json")
      Capr::writeCohort(caprCohort, tmp_json)
      new_hash <- manifest_file_hash(tmp_json)

      if (manifest_file_hash_matches(existing$hash[1], tmp_json)) {
        unlink(tmp_json)
        cli::cli_alert_info("Cohort {cohort_id}: {label} is unchanged")
        return(invisible(cohort_id))
      }

      if (!dir.exists(dirname(file_path))) {
        dir.create(dirname(file_path), recursive = TRUE)
      }
      file.copy(tmp_json, file_path, overwrite = TRUE)
      unlink(tmp_json)

      DBI::dbExecute(
        conn,
        "UPDATE cohort_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
        list(new_hash, cohort_id)
      )

      # Derived cohorts built on this definition are now out of date
      private$cascade_stale_downstream(cohort_id, conn = conn)

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      cli::cli_alert_success("Updated Capr cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Add a custom SQL cohort
    #'
    #' Registers a SQL file in the manifest. The file is **copied** into
    #' `inputs/cohorts/sql/` under a name derived from `label`, and the copy is
    #' what the manifest registers - so a row always points at a file inside the
    #' study repository and the manifest stays portable across machines. The
    #' caller's original file is left untouched.
    #'
    #' The label fixes the filename at first registration only: a later
    #' [updateCohortLabel()] changes the label but never moves the file, and an
    #' upsert (`stopIfExists = FALSE`) restages over the already-registered file
    #' rather than creating a second one.
    #'
    #' Two labels that reduce to the same filename (e.g. `"T2D broad"` and
    #' `"T2D (broad)"`) are rejected rather than silently overwriting each other.
    #'
    #' @param filePath Character. Path to the source SQL file. Read and copied,
    #'   not registered in place.
    #' @param label Character. Display name for the cohort.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active cohort with this label is already registered, or the file path
    #'   is registered to another cohort. If FALSE, updates the registered
    #'   cohort in place — same ID, file path registration and content hash
    #'   refreshed, `category`/`tags` replace the registered metadata (previous
    #'   tags are dropped if none are supplied), and derived dependents are
    #'   marked 'stale' when the definition changed. Default: TRUE (fail-safe).
    #'
    #' @return Invisible integer. The assigned cohort ID.
    addSqlCohort = function(filePath, label, category, tags = list(), stopIfExists = TRUE) {
      result <- private$register_custom_sql_cohort(
        filePath = filePath,
        label = label,
        category = category,
        tags = tags,
        stopIfExists = stopIfExists,
        dependentCohortIdList = NULL
      )

      # On update, register_custom_sql_cohort() already reported whether the
      # definition and/or metadata changed
      if (result$isNew) {
        cli::cli_alert_success("Added SQL cohort {result$id}: {label}")
      }
      invisible(result$id)
    },

    #' @description Add a dependent custom SQL cohort
    #'
    #' Registers a SQL file in the manifest as a dependency-aware derived cohort.
    #' The source SQL file must preserve the standard Picard cohort write contract
    #' using \code{@target_database_schema.@target_cohort_table} and
    #' \code{@target_cohort_id}.
    #'
    #' `dependentCohortIdList` and `sqlParameters` values are rendered into the
    #' source SQL immediately (via \code{SqlRender::render()}) and the result is
    #' written to \code{inputs/cohorts/derived/<label>.sql} — the file registered
    #' in the manifest — exactly like the built-in derived cohort types (subset,
    #' union, etc.). Only the connection/schema placeholders (\code{@target_cohort_id}
    #' and friends) are left for \code{generateCohorts()} to fill in at execution time.
    #'
    #' @param filePath Character. Path to the source SQL file/template.
    #' @param label Character. Display name for the cohort.
    #' @param category Character. Required classification.
    #' @param dependentCohortIdList Named list. Each name is a SqlRender parameter to
    #'   render into the SQL file. Each value is, preferably, a manifest entry —
    #'   a data.frame/tibble with an \code{id} column, as returned by query methods
    #'   like \code{queryCohortsByLabel()} (a single row bakes in one ID; a multi-row
    #'   table bakes in a comma-separated vector, for \code{IN (@param)} clauses) —
    #'   or, for backward compatibility, a raw integer cohort ID (or integer vector).
    #'   These IDs also become this cohort's \code{depends_on} parents for staleness
    #'   tracking. When entries carry a \code{label} column, it's included (purely
    #'   for QC) in a generated comment header at the top of the derived SQL file.
    #'   Example: \code{list(inc_cohort_id = ckdEntry, exc_cohort_id = t2dEntry)}.
    #' @param sqlParameters Named list. Optional additional SqlRender parameters to
    #'   render into the SQL file (any type — thresholds, dates, strings, etc.),
    #'   not treated as cohort dependencies.
    #'   Example: \code{list(min_days = 30L, index_year = 2020L)}.
    #' @param tags Named list. Optional metadata tags.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered cohort in place (same ID): the dependent cohort
    #'   IDs/sqlParameters are re-rendered into the generated file, and — only if
    #'   that actually changes the definition — the cohort is marked 'stale' for
    #'   regeneration along with its own dependents. Re-running with unchanged
    #'   inputs leaves the cohort exactly as it was. Default: TRUE (fail-safe).
    #'
    #' @return Invisible integer. The assigned cohort ID.
    addDependentCustomCohort = function(filePath, label, category, dependentCohortIdList,
                                        sqlParameters = list(), tags = list(), stopIfExists = TRUE) {
      result <- private$register_custom_sql_cohort(
        filePath = filePath,
        label = label,
        category = category,
        tags = tags,
        stopIfExists = stopIfExists,
        dependentCohortIdList = dependentCohortIdList,
        sqlParameters = sqlParameters
      )

      # On update, upsert_derived_cohort() already reported whether the
      # definition and/or metadata changed
      if (result$isNew) {
        cli::cli_alert_success("Added dependent custom cohort {result$id}: {label}")
      }
      invisible(result$id)
    },

    #' @description Add a Circe JSON cohort from disk
    #'
    #' Registers a Circe-compatible JSON file in the manifest. The JSON is
    #' validated with CirceR first, then **copied** into `inputs/cohorts/json/`
    #' under a name derived from `label`; the copy is what gets registered, so a
    #' row always points at a file inside the study repository. The caller's
    #' original file is left untouched.
    #'
    #' As with [addSqlCohort()], the label fixes the filename at first
    #' registration only, and two labels reducing to the same filename are
    #' rejected rather than overwriting each other.
    #'
    #' @param filePath Character. Path to the source Circe JSON file. Read and
    #'   copied, not registered in place.
    #' @param label Character. Display name for the cohort.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #'
    #' @return Invisible integer. The assigned cohort ID.
    addCirceCohort = function(filePath, label, category, tags = list()) {
      checkmate::assert_file_exists(filePath)
      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")

      # Validate file is JSON
      ext <- tolower(tools::file_ext(filePath))
      if (ext != "json") {
        cli::cli_abort("filePath must be a .json file, got: .{ext}")
      }

      # Validate label uniqueness
      private$validate_label_unique(label)

      # Validate CIRCE compatibility before anything is copied, so an invalid
      # definition never lands in inputs/.
      json_content <- readr::read_file(filePath)
      tryCatch(
        CirceR::cohortExpressionFromJson(json_content),
        error = function(e) {
          cli::cli_abort(
            "JSON file is not valid CIRCE format: {filePath}{n}Error: {e$message}"
          )
        }
      )

      # Stage the caller's file into inputs/cohorts/json/ under a label-derived
      # name and register the copy, so a row can never point outside the study
      # repo. See register_custom_sql_cohort() for why that matters.
      destination <- private$destination_for(
        label = label,
        kind = "json",
        sourcePath = filePath
      )
      staged_path <- manifest_stage_file(destination, filePath, private$.projectRoot)

      registered <- FALSE
      on.exit(
        {
          if (!registered) {
            manifest_unstage_file(destination)
          }
        },
        add = TRUE
      )

      # Uniqueness is checked on the staged path - the form actually stored.
      rel_path <- private$to_manifest_path(staged_path)
      private$validate_filepath_unique(rel_path)

      # Tag the route for provenance
      tags$route <- "manual"

      # Register in manifest
      cohort_id <- private$insert_cohort(
        label = label,
        category = category,
        tags = tags,
        file_path = rel_path,
        source_type = "circe",
        cohort_type = "circe"
      )

      registered <- TRUE

      cli::cli_alert_success("Added Circe cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Build a union cohort from existing cohorts
    #'
    #' Creates a derived cohort that is the union of specified parent cohorts.
    #' Delegates SQL generation to the internal builder function.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{cohortEntries} (manifest query rows with \code{id})
    #' - Backward compatible: provide \code{cohortIds}
    #' - Exactly one route must be provided; passing both or neither is an error.
    #'
    #' @param label Character. Display name for the derived cohort.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param cohortIds Numeric vector (minimum 2). Legacy ID route to union cohorts.
    #'   Supported for backward compatibility and emits a migration warning unless
    #'   \code{options(picard.suppressIdRouteWarning = TRUE)} is set.
    #' @param cohortEntries Data frame/tibble with an \code{id} column (minimum 2 rows).
    #'   Preferred route using manifest query results.
    #' @param gapDays Integer. Bridge eras separated by up to this many days. Default: 0 (only
    #'   overlapping periods collapse).
    #' @param eraPadDays Integer. Expand each source period by this many days on each end before
    #'   collapsing. Applied to individual periods, not the collapsed result. Default: 0.
    #' @param minEraDays Integer. Drop collapsed eras shorter than this many days. Default: 0
    #'   (keep all eras).
    #' @param minCohorts Integer. Only include subjects appearing in at least this many distinct
    #'   source cohorts. Default: 1 (any subject from any cohort).
    #' @param washoutDays Integer. Require a clean period of at least this many days before a
    #'   new era can open. Subjects must have no source cohort membership for this period.
    #'   Default: 0.
    #' @param firstEraOnly Logical. Return only the first collapsed era per subject. Default: FALSE.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildUnionCohort = function(
      label, 
      category, 
      tags = list(),
      cohortIds = NULL,
      cohortEntries = NULL,
      gapDays = 0L,
      eraPadDays = 0L,
      minEraDays = 0L,
      minCohorts = 1L,
      washoutDays = 0L,
      firstEraOnly = FALSE,
      stopIfExists = TRUE
      ) {
      use_id_route <- !is.null(cohortIds)
      use_entry_route <- !is.null(cohortEntries)

      if (use_id_route && use_entry_route) {
        cli::cli_abort("Provide either {.arg cohortIds} or {.arg cohortEntries}, not both.")
      }

      if (!use_id_route && !use_entry_route) {
        cli::cli_abort("Provide one of {.arg cohortIds} or {.arg cohortEntries}.")
      }

      if (use_entry_route) {
        cohortIds <- private$resolve_multi_entry_ids(
          entries = cohortEntries,
          arg_name = "cohortEntries",
          min_len = 2L
        )
      } else if (!isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg cohortIds} is supported for backward compatibility.",
          i = "Prefer {.arg cohortEntries} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      cohortNames <- rep(NA_character_, length(cohortIds))
      if (use_entry_route && "label" %in% names(cohortEntries)) {
        cohortNames <- as.character(cohortEntries$label)
      }

      missing_cohort_names <- is.na(cohortNames) | !nzchar(cohortNames)
      if (any(missing_cohort_names)) {
        cohortNames[missing_cohort_names] <- as.character(glue::glue("cohort_{cohortIds[missing_cohort_names]}"))
      }

      cohortIdNameMapping <- paste0("id ", cohortIds, ", name ", cohortNames, collapse = " | ")

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_integerish(cohortIds, min.len = 2, unique = TRUE)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_integerish(x = gapDays, len = 1, lower = 0)
      checkmate::assert_integerish(x = eraPadDays, len = 1, lower = 0)
      checkmate::assert_integerish(x = minEraDays, len = 1, lower = 0)
      checkmate::assert_integerish(x = minCohorts, len = 1, lower = 1)
      checkmate::assert_integerish(x = washoutDays, len = 1, lower = 0)
      checkmate::assert_logical(x = firstEraOnly, len = 1)

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, cohortIds, cohort_type = "union")
      private$validate_parent_cohorts_exist(cohortIds)

      # Build dependency rule
      dependency_rule <- list(
        cohortIds = as.integer(cohortIds), 
        gapDays = gapDays,
        eraPadDays = eraPadDays,
        minEraDays = minEraDays,
        minCohorts = minCohorts,
        washoutDays = washoutDays,
        firstEraOnly = firstEraOnly
        )

      # Generate SQL via internal builder
      derived_dir <- make_derived_folder(private$.manifestDir)
      sql_path <- write_derived_template(derived_dir, label, "createUnionCohort.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        cohort_ids = paste(cohortIds, collapse = ", "),
        cohort_id_name_mapping = cohortIdNameMapping,
        gap_days = gapDays,
        era_pad_days = eraPadDays,
        min_era_days = minEraDays,
        min_cohorts = minCohorts,
        washout_days = washoutDays,
        use_washout_days = ifelse(washoutDays > 0, TRUE, FALSE),
        first_era_only = firstEraOnly
      )

      # Register in manifest
      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "union",
        depends_on = as.integer(cohortIds),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built union cohort {cohort_id}: {label} (depends on: {paste(cohortIds, collapse = ', ')})")
      invisible(cohort_id)
    },

    #' @description Build a subset cohort with temporal criteria
    #'
    #' Creates a derived cohort that subsets a base cohort using temporal
    #' relationship to a filter cohort.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{baseCohortEntry}/\code{filterCohortEntry}
    #' - Backward compatible: provide \code{baseCohortId}/\code{filterCohortId}
    #' - Exactly one route per role must be provided; both/neither is an error.
    #'
    #' @param label Character. Display name.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param baseCohortId Integer. Legacy ID route for the base cohort.
    #' @param filterCohortId Integer. Legacy ID route for the filter cohort.
    #' @param baseCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the base cohort.
    #' @param filterCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the filter cohort.
    #' @param startWindow SubsetWindowOperator object. Defines the temporal window for the subset cohort start date
    #'   relative to the filter cohort event.
    #' @param endWindow SubsetWindowOperator object (optional, NULL allowed). Defines the temporal window for the 
    #'   subset cohort end date relative to the filter cohort event. If NULL, the filter cohort end date is not used.
    #' @param endDateType Character. Whether to use the base cohort end date ('base') or filter cohort end date ('filter')
    #'   as the cohort end date in the output subset cohort. Default: 'base'.
    #' @param subsetLimit Character. One of 'First', 'Last', or 'All'. Specifies which qualifying filter cohort event(s)
    #'   to retain per subject. 'First' keeps the earliest event, 'Last' keeps the most recent event, 'All' keeps all 
    #'   qualifying events. Default: 'First'.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildSubsetCohortTemporal = function(
      label, 
      category,
      tags = list(),
      baseCohortId = NULL, 
      filterCohortId = NULL, 
      baseCohortEntry = NULL,
      filterCohortEntry = NULL,
      startWindow,
      endWindow = NULL,
      endDateType = "base",
      subsetLimit = "First",
      stopIfExists = TRUE
    ) {
      base_use_id <- !is.null(baseCohortId)
      base_use_entry <- !is.null(baseCohortEntry)
      filter_use_id <- !is.null(filterCohortId)
      filter_use_entry <- !is.null(filterCohortEntry)

      if (base_use_id && base_use_entry) {
        cli::cli_abort("Provide either {.arg baseCohortId} or {.arg baseCohortEntry}, not both.")
      }

      if (!base_use_id && !base_use_entry) {
        cli::cli_abort("Provide one of {.arg baseCohortId} or {.arg baseCohortEntry}.")
      }

      if (filter_use_id && filter_use_entry) {
        cli::cli_abort("Provide either {.arg filterCohortId} or {.arg filterCohortEntry}, not both.")
      }

      if (!filter_use_id && !filter_use_entry) {
        cli::cli_abort("Provide one of {.arg filterCohortId} or {.arg filterCohortEntry}.")
      }


      if (base_use_entry) {
        if ("label" %in% names(baseCohortEntry) && nrow(baseCohortEntry) == 1) {
          baseCohortName <- as.character(baseCohortEntry$label[1])
        }

        baseCohortId <- private$resolve_single_entry_id(
          entry = baseCohortEntry,
          arg_name = "baseCohortEntry"
        )
      }

      if (filter_use_entry) {
        if ("label" %in% names(filterCohortEntry) && nrow(filterCohortEntry) == 1) {
          filterCohortName <- as.character(filterCohortEntry$label[1])
        }

        filterCohortId <- private$resolve_single_entry_id(
          entry = filterCohortEntry,
          arg_name = "filterCohortEntry"
        )
      }

      if (is.null(baseCohortName) || is.na(baseCohortName) || !nzchar(baseCohortName)) {
        baseCohortName <- as.character(glue::glue("cohort_{baseCohortId}"))
      }

      if (is.null(filterCohortName) || is.na(filterCohortName) || !nzchar(filterCohortName)) {
        filterCohortName <- as.character(glue::glue("cohort_{filterCohortId}"))
      }

      if ((base_use_id || filter_use_id) && !isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg baseCohortId}/{.arg filterCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg baseCohortEntry}/{.arg filterCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_int(baseCohortId)
      checkmate::assert_int(filterCohortId)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_class(startWindow, classes = "SubsetWindowOperator")
      checkmate::assert_class(endWindow, classes = "SubsetWindowOperator", null.ok = TRUE)
      checkmate::assert_choice(endDateType, choices = c("base", "filter"))
      checkmate::assert_choice(subsetLimit, choices = c("First", "Last", "All"))
      checkmate::assert_list(tags, names = "named")

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, c(baseCohortId, filterCohortId), cohort_type = "subset")
      private$validate_parent_cohorts_exist(c(baseCohortId, filterCohortId))

      # Generate SQL snippets from SubsetWindowOperator objects
      start_window_sql <- startWindow$makeSubsetWindowSql()
      end_window_sql <- if (is.null(endWindow)) "" else endWindow$makeSubsetWindowSql()

      # Build dependency rule capturing full window parameters
      dependency_rule <- list(
        baseCohortId = as.integer(baseCohortId),
        filterCohortId = as.integer(filterCohortId),
        startWindow = list(
          subsetCohortWindowAnchor = startWindow$subsetCohortWindowAnchor,
          startDays = startWindow$startDays,
          endDays = startWindow$endDays,
          baseCohortWindowAnchor = startWindow$baseCohortWindowAnchor
        ),
        endWindow = if (is.null(endWindow)) NULL else list(
          subsetCohortWindowAnchor = endWindow$subsetCohortWindowAnchor,
          startDays = endWindow$startDays,
          endDays = endWindow$endDays,
          baseCohortWindowAnchor = endWindow$baseCohortWindowAnchor
        ),
        endDateType = endDateType,
        subsetLimit = subsetLimit
      )

      # Generate SQL from template
      derived_dir <- make_derived_folder(private$.manifestDir)
      sql_path <- write_derived_template(derived_dir, label, "createSubsetCohort_Cohort.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        base_cohort_id = baseCohortId,
        base_cohort_name = baseCohortName,
        filter_cohort_id = filterCohortId,
        filter_cohort_name = filterCohortName,
        start_window = start_window_sql,
        end_window = end_window_sql,
        subset_limit = subsetLimit,
        end_date_type = endDateType
      )

      parent_ids <- unique(c(baseCohortId, filterCohortId))

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "subset",
        depends_on = as.integer(parent_ids),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built subset cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Build a complement cohort
    #'
    #' Creates a derived cohort containing all subjects from the population cohort who
    #' do NOT appear in any (or all) of the exclude cohorts.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{populationCohortEntry}/\code{excludeCohortEntries}
    #' - Backward compatible: provide \code{populationCohortId}/\code{excludeCohortIds}
    #' - Exactly one route per role must be provided; both/neither is an error.
    #'
    #' @param label Character. Display name.
    #' @param populationCohortId Integer. Legacy ID route for the population (base) cohort.
    #' @param excludeCohortIds Integer vector (min length 1). Legacy ID route for cohorts whose
    #'   subjects should be excluded from the population.
    #' @param populationCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the population cohort.
    #' @param excludeCohortEntries Data frame/tibble with an \code{id} column (minimum 1 row).
    #'   Preferred route using manifest query results for exclusion cohorts.
    #' @param category Character. Required classification.
    #' @param complementType Character. One of \code{"exclude_any"} (default) or
    #'   \code{"exclude_all"}. \code{"exclude_any"} removes subjects present in ANY
    #'   exclude cohort; \code{"exclude_all"} removes subjects only if they appear
    #'   in ALL exclude cohorts.
    #' @param tags Named list. Optional metadata tags.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildComplementCohort = function(
      label, 
      category, 
      tags = list(),
      populationCohortId = NULL, 
      excludeCohortIds = NULL,
      populationCohortEntry = NULL,
      excludeCohortEntries = NULL,
      complementType = "exclude_any",
      stopIfExists = TRUE
    ) {
      population_use_id <- !is.null(populationCohortId)
      population_use_entry <- !is.null(populationCohortEntry)
      exclude_use_id <- !is.null(excludeCohortIds)
      exclude_use_entry <- !is.null(excludeCohortEntries)
      populationCohortName <- NA_character_
      excludeCohortNames <- rep(NA_character_, ifelse(is.null(excludeCohortIds), 0L, length(excludeCohortIds)))

      if (population_use_id && population_use_entry) {
        cli::cli_abort("Provide either {.arg populationCohortId} or {.arg populationCohortEntry}, not both.")
      }

      if (!population_use_id && !population_use_entry) {
        cli::cli_abort("Provide one of {.arg populationCohortId} or {.arg populationCohortEntry}.")
      }

      if (exclude_use_id && exclude_use_entry) {
        cli::cli_abort("Provide either {.arg excludeCohortIds} or {.arg excludeCohortEntries}, not both.")
      }

      if (!exclude_use_id && !exclude_use_entry) {
        cli::cli_abort("Provide one of {.arg excludeCohortIds} or {.arg excludeCohortEntries}.")
      }

      if (population_use_entry) {
        if ("label" %in% names(populationCohortEntry) && nrow(populationCohortEntry) == 1) {
          populationCohortName <- as.character(populationCohortEntry$label[1])
        }

        populationCohortId <- private$resolve_single_entry_id(
          entry = populationCohortEntry,
          arg_name = "populationCohortEntry"
        )
      }

      if (exclude_use_entry) {
        if ("label" %in% names(excludeCohortEntries)) {
          excludeCohortNames <- as.character(excludeCohortEntries$label)
        }

        excludeCohortIds <- private$resolve_multi_entry_ids(
          entries = excludeCohortEntries,
          arg_name = "excludeCohortEntries",
          min_len = 1L
        )
      }

      if ((population_use_id || exclude_use_id) && !isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg populationCohortId}/{.arg excludeCohortIds} is supported for backward compatibility.",
          i = "Prefer {.arg populationCohortEntry}/{.arg excludeCohortEntries} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(populationCohortName) || is.na(populationCohortName) || !nzchar(populationCohortName)) {
        populationCohortName <- as.character(glue::glue("cohort_{populationCohortId}"))
      }

      if (!exists("excludeCohortNames")) {
        excludeCohortNames <- rep(NA_character_, length(excludeCohortIds))
      }
      missing_exclude_names <- is.na(excludeCohortNames) | !nzchar(excludeCohortNames)
      if (any(missing_exclude_names)) {
        excludeCohortNames[missing_exclude_names] <- as.character(glue::glue("cohort_{excludeCohortIds[missing_exclude_names]}"))
      }
      excludeCohortNameMapping <- paste0("id ", as.integer(excludeCohortIds), ", name ", excludeCohortNames, collapse = " | ")

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_int(populationCohortId)
      checkmate::assert_integerish(excludeCohortIds, min.len = 1, unique = TRUE)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_choice(complementType, choices = c("exclude_any", "exclude_all"))
      checkmate::assert_list(tags, names = "named")

      if (populationCohortId %in% excludeCohortIds) {
        cli::cli_abort("populationCohortId {populationCohortId} cannot also appear in excludeCohortIds")
      }

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, c(populationCohortId, as.integer(excludeCohortIds)), cohort_type = "complement")
      private$validate_parent_cohorts_exist(c(populationCohortId, as.integer(excludeCohortIds)))

      dependency_rule <- list(
        populationCohortId = as.integer(populationCohortId),
        excludeCohortIds = as.integer(excludeCohortIds),
        complementType = complementType
      )

      derived_dir <- make_derived_folder(private$.manifestDir)
      sql_path <- write_derived_template(derived_dir, label, "createComplementCohort.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        population_cohort_id = populationCohortId,
        population_cohort_name = populationCohortName,
        exclude_cohort_ids = paste(as.integer(excludeCohortIds), collapse = ", "),
        exclude_cohort_name_mapping = excludeCohortNameMapping,
        exclude_cohort_ids_count = length(excludeCohortIds),
        complement_type = complementType
      )

      parent_ids <- unique(c(as.integer(populationCohortId), as.integer(excludeCohortIds)))

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "complement",
        depends_on = parent_ids,
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built complement cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Build a composite cohort
    #'
    #' Creates a derived cohort of subjects who belong to at least
    #' \code{minEventCount} of the criteria cohorts. Set \code{minEventCount} to
    #' the number of criteria cohorts for an intersection (subjects must be in
    #' every criteria cohort); lower values relax the requirement.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{criteriaCohortEntries}
    #' - Backward compatible: provide \code{criteriaCohortIds}
    #' - Exactly one route must be provided; passing both or neither is an error.
    #'
    #' @param label Character. Display name.
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param criteriaCohortIds Integer vector. Legacy ID route for cohorts to include in the composite
    #'   (e.g., c(1, 2, 3) for Type 1 diabetes, Type 2 diabetes, and secondary diabetes).
    #' @param criteriaCohortEntries Data frame/tibble with an \code{id} column (minimum 2 rows).
    #'   Preferred route using manifest query results.
    #' @param minEventCount Integer. Minimum number of distinct criteria cohorts a subject must
    #'   belong to in order to qualify for the composite. Must be between 1 and the number of
    #'   criteria cohorts. Default: 1 (subject in any criteria cohort qualifies). A warning is
    #'   raised when it is not supplied; for an intersection, set it to the number of criteria
    #'   cohorts.
    #' @param eventSelection Character. One of 'First', 'Last', or 'All'. Specifies which event(s) to
    #'   retain as the cohort_start_date and cohort_end_date in the output:
    #'   - 'First': Keep the earliest event (earliest index date)
    #'   - 'Last': Keep the most recent event
    #'   - 'All': Keep all qualifying events per subject (may result in multiple rows per subject)
    #'   Default: 'First'.
    #' 
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildCompositeCohort = function(
        label, 
        category, 
        tags = list(),
        criteriaCohortIds = NULL, 
        criteriaCohortEntries = NULL,
        eventSelection = "First", 
        minEventCount = 1L,
        stopIfExists = TRUE
        ) {
      use_id_route <- !is.null(criteriaCohortIds)
      use_entry_route <- !is.null(criteriaCohortEntries)

      if (use_id_route && use_entry_route) {
        cli::cli_abort("Provide either {.arg criteriaCohortIds} or {.arg criteriaCohortEntries}, not both.")
      }

      if (!use_id_route && !use_entry_route) {
        cli::cli_abort("Provide one of {.arg criteriaCohortIds} or {.arg criteriaCohortEntries}.")
      }

      if (use_entry_route) {
        criteriaCohortIds <- private$resolve_multi_entry_ids(
          entries = criteriaCohortEntries,
          arg_name = "criteriaCohortEntries",
          min_len = 2L
        )
      } else if (!isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg criteriaCohortIds} is supported for backward compatibility.",
          i = "Prefer {.arg criteriaCohortEntries} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      criteriaCohortNames <- rep(NA_character_, length(criteriaCohortIds))
      if (use_entry_route && "label" %in% names(criteriaCohortEntries)) {
        criteriaCohortNames <- as.character(criteriaCohortEntries$label)
      }

      missing_criteria_names <- is.na(criteriaCohortNames) | !nzchar(criteriaCohortNames)
      if (any(missing_criteria_names)) {
        criteriaCohortNames[missing_criteria_names] <- as.character(glue::glue("cohort_{criteriaCohortIds[missing_criteria_names]}"))
      }

      criteriaCohortNameMapping <- paste0("id ", criteriaCohortIds, ", name ", criteriaCohortNames, collapse = " | ")

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_integerish(criteriaCohortIds, min.len = 2, unique = TRUE)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_choice(x = eventSelection, choices = c("First", "Last", "All"))
      if (missing(minEventCount)) {
        cli::cli_warn(c(
          "{.arg minEventCount} not supplied; defaulting to 1, which keeps subjects in {.emph any} criteria cohort.",
          i = "To require membership in all {length(criteriaCohortIds)} criteria cohorts, set {.code minEventCount = {length(criteriaCohortIds)}L}."
        ))
      }
      checkmate::assert_int(minEventCount, lower = 1, upper = length(criteriaCohortIds))

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, criteriaCohortIds, cohort_type = "composite")
      private$validate_parent_cohorts_exist(criteriaCohortIds)

      dependency_rule <- list(
        criteriaCohortIds = as.integer(criteriaCohortIds),
        eventSelection = eventSelection,
        minEventCount = as.integer(minEventCount)
      )

      derived_dir <- make_derived_folder(private$.manifestDir)
      cohort_ids_str <- paste(criteriaCohortIds, collapse = ",")
      sql_path <- write_derived_template(derived_dir, label, "createCompositeCohort.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        criteria_cohort_ids = cohort_ids_str,
        criteria_cohort_name_mapping = criteriaCohortNameMapping,
        minimum_event_count = minEventCount,
        event_selection = eventSelection
      )

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "composite",
        depends_on = as.integer(criteriaCohortIds),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built composite cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Build a demographic subset cohort
    #'
    #' Creates a derived cohort that subsets a base cohort by filtering on
    #' person-level demographic attributes (age, gender, race, ethnicity).
    #'
    #' Input route policy:
    #' - Preferred: provide \code{baseCohortEntry}
    #' - Backward compatible: provide \code{baseCohortId}
    #' - Exactly one route must be provided; passing both or neither is an error.
    #'
    #' @param label Character. Display name (e.g., "CKD - Males 40-75").
    #' @param baseCohortId Integer. Legacy ID route for the base cohort.
    #' @param baseCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results.
    #' @param category Character. Required classification.
    #' @param minAge Integer or NULL. Minimum age at cohort start. Default: NULL (no minimum).
    #' @param maxAge Integer or NULL. Maximum age at cohort start. Default: NULL (no maximum).
    #' @param genderConceptIds Integer vector or NULL. Gender concept IDs to include.
    #'   Common values: 8507 = Male, 8532 = Female. Default: NULL (all genders).
    #' @param raceConceptIds Integer vector or NULL. Race concept IDs to include. Default: NULL.
    #' @param ethnicityConceptIds Integer vector or NULL. Ethnicity concept IDs to include. Default: NULL.
    #' @param tags Named list. Optional metadata tags.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildDemographicCohort = function(label, baseCohortId = NULL, 
                                      baseCohortEntry = NULL, category,
                                      minAge = NULL, maxAge = NULL,
                                      genderConceptIds = NULL,
                                      raceConceptIds = NULL,
                                      ethnicityConceptIds = NULL,
                                      tags = list(),
                                      stopIfExists = TRUE) {
      use_id_route <- !is.null(baseCohortId)
      use_entry_route <- !is.null(baseCohortEntry)
      baseCohortName <- NA_character_

      if (use_id_route && use_entry_route) {
        cli::cli_abort("Provide either {.arg baseCohortId} or {.arg baseCohortEntry}, not both.")
      }

      if (!use_id_route && !use_entry_route) {
        cli::cli_abort("Provide one of {.arg baseCohortId} or {.arg baseCohortEntry}.")
      }

      if (use_entry_route) {
        if ("label" %in% names(baseCohortEntry) && nrow(baseCohortEntry) == 1) {
          baseCohortName <- as.character(baseCohortEntry$label[1])
        }

        baseCohortId <- private$resolve_single_entry_id(
          entry = baseCohortEntry,
          arg_name = "baseCohortEntry"
        )
      } else if (!isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg baseCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg baseCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(baseCohortName) || is.na(baseCohortName) || !nzchar(baseCohortName)) {
        baseCohortName <- as.character(glue::glue("cohort_{baseCohortId}"))
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_int(baseCohortId)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_integerish(minAge, len = 1, lower = 0, null.ok = TRUE)
      checkmate::assert_integerish(maxAge, len = 1, lower = 0, null.ok = TRUE)
      checkmate::assert_integerish(genderConceptIds, min.len = 1, null.ok = TRUE)
      checkmate::assert_integerish(raceConceptIds, min.len = 1, null.ok = TRUE)
      checkmate::assert_integerish(ethnicityConceptIds, min.len = 1, null.ok = TRUE)
      checkmate::assert_list(tags, names = "named")

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, baseCohortId, cohort_type = "subset")
      private$validate_parent_cohorts_exist(baseCohortId)

      # Convert NULLs to "" for SqlRender conditional blocks
      sql_min_age            <- if (is.null(minAge))            "" else as.integer(minAge)
      sql_max_age            <- if (is.null(maxAge))            "" else as.integer(maxAge)
      sql_gender_ids         <- if (is.null(genderConceptIds))  "" else paste(as.integer(genderConceptIds),  collapse = ",")
      sql_race_ids           <- if (is.null(raceConceptIds))    "" else paste(as.integer(raceConceptIds),    collapse = ",")
      sql_ethnicity_ids      <- if (is.null(ethnicityConceptIds)) "" else paste(as.integer(ethnicityConceptIds), collapse = ",")

      dependency_rule <- list(
        baseCohortId       = as.integer(baseCohortId),
        minAge             = if (!is.null(minAge)) as.integer(minAge) else NULL,
        maxAge             = if (!is.null(maxAge)) as.integer(maxAge) else NULL,
        genderConceptIds   = if (!is.null(genderConceptIds))   as.integer(genderConceptIds)   else NULL,
        raceConceptIds     = if (!is.null(raceConceptIds))     as.integer(raceConceptIds)     else NULL,
        ethnicityConceptIds = if (!is.null(ethnicityConceptIds)) as.integer(ethnicityConceptIds) else NULL
      )

      derived_dir <- make_derived_folder(private$.manifestDir)

      sql_path <- write_derived_template(
        derived_dir, label, "createSubsetCohort_Person.sql",
        output_path           = private$destination_for(label, "derived", existing_id)$path,
        base_cohort_id        = baseCohortId,
        base_cohort_name      = baseCohortName,
        min_age               = sql_min_age,
        max_age               = sql_max_age,
        gender_concept_ids    = sql_gender_ids,
        race_concept_ids      = sql_race_ids,
        ethnicity_concept_ids = sql_ethnicity_ids
      )

      cohort_id <- private$upsert_derived_cohort(
        existingId      = existing_id,
        label           = label,
        category        = category,
        tags            = tags,
        file_path       = private$to_manifest_path(sql_path),
        cohort_type     = "subset",
        depends_on      = as.integer(baseCohortId),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built demographic cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },

    #' @description Split a base cohort into stratified sub-cohorts
    #'
    #' Splits a single base cohort into N named stratum cohorts plus an automatic
    #' \strong{Unclassified} cohort containing subjects that match none of the named
    #' strata. Each stratum is registered as a separate manifest entry with
    #' \code{cohort_type = "subset"}.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{baseCohortEntry}
    #' - Backward compatible: provide \code{baseCohortId}
    #' - Exactly one route must be provided; passing both or neither is an error.
    #'
    #' @param baseCohortId Integer. Legacy ID route for the cohort definition ID to split.
    #' @param baseCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results.
    #' @param strata Named list. Each element is either a named list of demographic
    #'   filters (keys: \code{genderConceptIds}, \code{raceConceptIds},
    #'   \code{ethnicityConceptIds}, \code{minAge}, \code{maxAge}) or a character
    #'   string SQL WHERE condition referencing \code{bc} (cohort table) and \code{p}
    #'   (person table). Names become cohort labels.
    #' @param labelPrefix Character or NULL. If provided, prepended to each stratum name
    #'   with a \code{" - "} separator.
    #' @param category Character. Category applied to every stratum cohort. Default: \code{"derived"}.
    #' @param tags Named list. Optional metadata tags applied to every stratum cohort.
    #' @param stopIfExists Logical. If TRUE (default), errors when any stratum label is
    #'   already registered. If FALSE, updates existing derived strata in place and
    #'   creates any new strata.
    #'
    #' @return Invisibly returns a named list of assigned cohort IDs, keyed by cohort label.
    buildStratifiedCohorts = function(baseCohortId = NULL, baseCohortEntry = NULL, strata, labelPrefix = NULL,
                      category = "derived", tags = list(), stopIfExists = TRUE) {

      use_id_route <- !is.null(baseCohortId)
      use_entry_route <- !is.null(baseCohortEntry)
      baseCohortName <- NA_character_

      if (use_id_route && use_entry_route) {
        cli::cli_abort("Provide either {.arg baseCohortId} or {.arg baseCohortEntry}, not both.")
      }

      if (!use_id_route && !use_entry_route) {
        cli::cli_abort("Provide one of {.arg baseCohortId} or {.arg baseCohortEntry}.")
      }

      if (use_entry_route) {
        if ("label" %in% names(baseCohortEntry) && nrow(baseCohortEntry) == 1) {
          baseCohortName <- as.character(baseCohortEntry$label[1])
        }

        baseCohortId <- private$resolve_single_entry_id(
          entry = baseCohortEntry,
          arg_name = "baseCohortEntry"
        )
      } else if (!isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg baseCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg baseCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(baseCohortName) || is.na(baseCohortName) || !nzchar(baseCohortName)) {
        baseCohortName <- as.character(glue::glue("cohort_{baseCohortId}"))
      }

      checkmate::assert_int(baseCohortId)
      checkmate::assert_list(strata, min.len = 1, names = "named")
      checkmate::assert_string(labelPrefix, null.ok = TRUE)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)

      private$validate_parent_cohorts_exist(baseCohortId)

      # Validate each stratum entry
      for (nm in names(strata)) {
        s <- strata[[nm]]
        if (!is.list(s) && !is.character(s)) {
          cli::cli_abort("Stratum '{nm}' must be a named list (demographic) or a character SQL condition.")
        }
        if (is.character(s) && length(s) != 1) {
          cli::cli_abort("Stratum '{nm}' character condition must be a single string.")
        }
      }

      # Build SQL condition for each named stratum
      stratum_conditions <- lapply(strata, .stratum_to_sql_condition)

      # Append Unclassified stratum — negation of every named condition
      negated <- paste0("NOT (", unlist(stratum_conditions), ")")
      stratum_conditions[["Unclassified"]] <- paste(negated, collapse = "\n    AND ")

      cohort_labels <- names(stratum_conditions)
      if (!is.null(labelPrefix)) {
        cohort_labels <- paste0(labelPrefix, " - ", cohort_labels)
      }

      existing_ids <- stats::setNames(
        vapply(
          cohort_labels,
          function(cohort_label) {
            private$resolve_derived_upsert(
              cohort_label,
              stopIfExists,
              baseCohortId,
              cohort_type = "subset"
            )
          },
          integer(1)
        ),
        cohort_labels
      )

      cohorts_dir <- dirname(private$.dbPath)
      derived_dir <- fs::path(cohorts_dir, "derived")
      if (!dir.exists(derived_dir)) {
        dir.create(derived_dir, recursive = TRUE)
      }

      template_path <- system.file("sql", "createStratifiedCohort_Stratum.sql", package = "picard")
      template_sql <- readr::read_file(template_path)

      result <- list()
      cli::cli_rule("Building stratified cohorts from base cohort {baseCohortId}")

      for (i in seq_along(stratum_conditions)) {
        nm <- names(stratum_conditions)[[i]]
        condition    <- stratum_conditions[[nm]]
        cohort_label <- cohort_labels[[i]]
        is_unclassified <- nm == "Unclassified"

        rendered_sql <- SqlRender::render(
          template_sql,
          base_cohort_id       = as.integer(baseCohortId),
          base_cohort_name     = baseCohortName,
          stratum_where_clause = condition,
          warnOnMissingParameters = FALSE
        )

        existing_id <- existing_ids[[cohort_label]]
        sql_path <- private$destination_for(cohort_label, "derived", existing_id)$path

        fs::dir_create(fs::path_dir(sql_path), recurse = TRUE)
        readr::write_lines(rendered_sql, sql_path)

        dependency_rule <- list(
          baseCohortId      = as.integer(baseCohortId),
          stratumName       = nm,
          stratumDefinition = if (is_unclassified) NULL else strata[[nm]],
          isUnclassified    = is_unclassified
        )

        cohort_id <- private$upsert_derived_cohort(
          existingId      = existing_id,
          label           = cohort_label,
          category        = category,
          tags            = tags,
          file_path       = private$to_manifest_path(sql_path),
          cohort_type     = "subset",
          depends_on      = as.integer(baseCohortId),
          dependency_rule = dependency_rule
        )

        result[[cohort_label]] <- cohort_id
        cli::cli_alert_success("Registered stratum {cohort_id}: {cohort_label}")
      }

      cli::cli_rule("Done — {length(result)} strata registered (includes Unclassified)")
      invisible(result)
    },

    # ========== QUERY METHODS ==========

    #' Query cohorts by IDs
    #'
    #' @param ids Integer vector. One or more cohort IDs.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryCohortsByIds = function(ids, tags_format = c("nested", "json", "wide")) {
      checkmate::assert_integerish(x = ids, min.len = 1)
      ids <- as.integer(ids)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json") |>
        dplyr::filter(.data$id %in% ids)

      if (nrow(manifest_df) == 0) {
        cli::cli_alert_warning("No cohorts found with IDs: {paste(ids, collapse = ', ')}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query cohorts by tag
    #'
    #' @param tagStrings Character vector. One or more tags in the format "name: value"
    #'   (e.g., "category: primary"). When multiple tags are supplied, the \code{match}
    #'   argument controls whether a cohort must satisfy any or all of them.
    #' @param match Character. "any" (default) returns cohorts matching at least one tag;
    #'   "all" returns only cohorts matching every tag.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryCohortsByTag = function(tagStrings,
                                 match = c("any", "all"),
                                 tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = tagStrings, min.len = 1, min.chars = 1)
      match <- match.arg(match)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No cohorts found matching ({match}): {match_desc}")
        return(NULL)
      }

      # Parse each tag string into name/value pairs
      parsed_tags <- lapply(tagStrings, function(ts) {
        tag_parts <- strsplit(ts, ":\\s*")[[1]]
        if (length(tag_parts) != 2) {
          cli::cli_abort("Tag must be in the format 'name: value': {ts}")
        }
        list(name = trimws(tag_parts[1]), value = trimws(tag_parts[2]))
      })

      manifest_df <- manifest_df |>
        dplyr::mutate(
          tags_list = purrr::map(.data$tags, safe_parse_tags)
        )

      tag_match <- purrr::map_lgl(manifest_df$tags_list, function(cohort_tags) {
        tag_hits <- sapply(parsed_tags, function(pt) {
          !is.null(cohort_tags) &&
            pt$name %in% names(cohort_tags) &&
            as.character(cohort_tags[[pt$name]]) == pt$value
        })
        if (match == "any") any(tag_hits) else all(tag_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(tag_match) |>
        dplyr::select(-"tags_list")

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No cohorts found matching ({match}): {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query cohorts by label
    #'
    #' @param labels Character vector. One or more labels to search for.
    #'   A cohort is included when it matches at least one of the supplied labels (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryCohortsByLabel = function(labels,
                                   matchType = c("exact", "pattern"),
                                   tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = labels, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      label_match <- sapply(manifest_df$label, function(cohort_label) {
        label_hits <- sapply(labels, function(lbl) {
          if (matchType == "exact") {
            cohort_label == lbl
          } else {
            grepl(lbl, cohort_label, ignore.case = TRUE)
          }
        })
        any(label_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(label_match)

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(labels, collapse = " | ")
        cli::cli_alert_warning("No cohorts found with {matchType} label match: {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query cohorts by tag name
    #'
    #' @param category Character vector. One or more category to search for.
    #'   A cohort is included when it matches at least one of the supplied category (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryCohortsByCategory = function(category,
                                      matchType = c("exact", "pattern"),
                                      tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = category, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      category_match <- sapply(manifest_df$category, function(category_value) {
        category_hits <- sapply(category, function(cat) {
          if (matchType == "exact") {
            category_value == cat
          } else {
            grepl(cat, category_value, ignore.case = TRUE)
          }
        })
        any(category_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(category_match)

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(category, collapse = " | ")
        cli::cli_alert_warning("No cohorts found with {matchType} category match: {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query cohorts by category
    #'
    #' @param tagName Character vector. The name of tags to query.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryCohortsByTagName = function(tagName, tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = tagName, min.len = 1, min.chars = 1)
      tags_format <- match.arg(tags_format)

      tcm <- self$tabulateManifest(filter = "active", tags_format = "json") |> 
        dplyr::mutate(
          tags_list = purrr::map(.data$tags, safe_parse_tags)
        ) |>
        dplyr::filter(
          purrr::map_lgl(.data$tags_list, ~any(tagName %in% names(.)))
        ) |>
        dplyr::select(-dplyr::all_of("tags_list"))

      if (tags_format == "json") {
        return(tcm)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% tcm$id)
    },

    #' @description Query cohorts missing a specific tag
    #'
    #' @param tagName Character. The name of the tag to check for absence.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if all cohorts have the tag.
    queryCohortsMissingTag = function(tagName,
                                      tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = tagName, len = 1, min.chars = 1)
      tags_format <- match.arg(tags_format)

      tcm <- self$tabulateManifest(filter = "active", tags_format = "json") |>
        dplyr::mutate(
          tags_list = purrr::map(.data$tags, safe_parse_tags)
        ) |>
        dplyr::filter(
          !purrr::map_lgl(.data$tags_list, ~tagName %in% names(.))
        ) |>
        dplyr::select(-dplyr::all_of("tags_list"))

      if (nrow(tcm) == 0) {
        cli::cli_alert_warning("No cohorts missing tag '{tagName}' — all have it.")
        return(NULL)
      }

      if (tags_format == "json") {
        return(tcm)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% tcm$id)
    },

    #' @description Query cohorts by tag value mapping
    #'
    #' @param tagValueMapping Named list. Keys are tag names, values are tag values to match.
    #'   Example: \code{list(status = "approved", type = "primary")} requires both conditions (AND logic).
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching cohorts. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no cohorts match all tag conditions.
    queryCohortsWithTagValues = function(tagValueMapping,
                                         tags_format = c("nested", "json", "wide")) {
      checkmate::assert_list(tagValueMapping, names = "named", min.len = 1)
      tags_format <- match.arg(tags_format)

      # Convert to tagStrings format for existing query method
      tagStrings <- paste0(names(tagValueMapping), ": ", unlist(tagValueMapping))

      # Use existing queryCohortsByTag with match = "all"
      result <- self$queryCohortsByTag(
        tagStrings = tagStrings,
        match = "all",
        tags_format = tags_format
      )

      return(result)
    },

    #' @description Get a summary of all unique values for a specific tag
    #'
    #' @param tagName Character. The name of the tag to summarize.
    #'
    #' @return Tibble with columns: value, count, cohorts (comma-separated IDs).
    #'   Returns NULL if no cohorts have the tag.
    getTagValuesSummary = function(tagName) {
      checkmate::assert_character(x = tagName, len = 1, min.chars = 1)

      tcm <- self$tabulateManifest() |>
        dplyr::mutate(
          tag_value = purrr::map_chr(tags, ~as.character(safe_tag_value(.x, tagName)))
        ) |>
        dplyr::filter(!is.na(tag_value)) |>
        dplyr::group_by(tag_value) |>
        dplyr::summarise(
          count = dplyr::n(),
          cohorts = paste0(id, collapse = ", "),
          .groups = "drop"
        ) |>
        dplyr::rename(value = tag_value) |>
        dplyr::arrange(dplyr::desc(count))

      if (nrow(tcm) == 0) {
        cli::cli_alert_warning("Tag '{tagName}' not found in any cohorts.")
        return(NULL)
      }

      return(tcm)
    },

    #' @description Get number of cohorts in manifest
    #'
    #' @return Integer. The number of cohorts.
    nCohorts = function() {
      length(private$.manifest)
    },

    #' Get a specific cohort by ID
    #'
    #' @param id Integer. The cohort ID.
    #'
    #' @return CohortDef. The CohortDef object with matching ID, or NULL if not found.
    getCohortById = function(id) {
      checkmate::assert_int(x = id)

      for (cohort in private$.manifest) {
        if (cohort$getId() == id) {
          return(cohort)
        }
      }

      cli::cli_alert_warning("Cohort with ID {id} not found")
      return(NULL)
    },

    #' Get cohorts by tag
    #'
    #' @param tagStrings Character vector. One or more tags in the format "name: value"
    #'   (e.g., "category: primary"). When multiple tags are supplied, the \code{match}
    #'   argument controls whether a cohort must satisfy any or all of them.
    #' @param match Character. "any" (default) returns cohorts matching at least one tag;
    #'   "all" returns only cohorts matching every tag.
    #'
    #' @return List. A list of CohortDef objects with matching tags, or NULL if none found.
    getCohortsByTag = function(tagStrings, match = c("any", "all")) {
      checkmate::assert_character(x = tagStrings, min.len = 1, min.chars = 1)
      match <- match.arg(match)

      # Parse each tag string into name/value pairs
      parsed_tags <- lapply(tagStrings, function(ts) {
        tag_parts <- strsplit(ts, ":\\s*")[[1]]
        if (length(tag_parts) != 2) {
          cli::cli_abort("Tag must be in the format 'name: value': {ts}")
        }
        list(name = trimws(tag_parts[1]), value = trimws(tag_parts[2]))
      })

      matching_cohorts <- list()

      # Search through manifest for matching tags
      for (cohort in private$.manifest) {
        cohort_tags <- cohort$tags
        tag_hits <- sapply(parsed_tags, function(pt) {
          !is.null(cohort_tags) &&
            pt$name %in% names(cohort_tags) &&
            cohort_tags[[pt$name]] == pt$value
        })

        include <- if (match == "any") any(tag_hits) else all(tag_hits)

        if (include) {
          matching_cohorts[[length(matching_cohorts) + 1]] <- cohort
        }
      }

      if (length(matching_cohorts) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No cohorts found matching ({match}): {match_desc}")
        return(NULL)
      }

      return(matching_cohorts)
    },

    #' Get cohorts by label
    #'
    #' @param labels Character vector. One or more labels to search for.
    #'   A cohort is included when it matches at least one of the supplied labels (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #'
    #' @return List. A list of CohortDef objects with matching labels, or NULL if none found.
    getCohortsByLabel = function(labels, matchType = c("exact", "pattern")) {
      checkmate::assert_character(x = labels, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)

      matching_cohorts <- list()

      # Search through manifest for matching labels (any-match across supplied labels)
      for (cohort in private$.manifest) {
        cohort_label <- cohort$label

        label_hits <- sapply(labels, function(lbl) {
          if (matchType == "exact") {
            cohort_label == lbl
          } else {
            grepl(lbl, cohort_label, ignore.case = TRUE)
          }
        })

        if (any(label_hits)) {
          matching_cohorts[[length(matching_cohorts) + 1]] <- cohort
        }
      }

      if (length(matching_cohorts) == 0) {
        match_desc <- paste(labels, collapse = " | ")
        cli::cli_alert_warning("No cohorts found with {matchType} label match: {match_desc}")
        return(NULL)
      }

      return(matching_cohorts)
    },

    # ========== MANAGEMENT METHODS ==========

    #' @description Update a cohort label
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param newLabel Character. The new label for the cohort.
    #'
    #' @return Invisible NULL.
    updateCohortLabel = function(cohortId, newLabel) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(newLabel, min.chars = 1)
      private$update_cohort_def(cohortId = cohortId, label = newLabel)
      invisible(NULL)
    },

    #' @description Update a cohort category
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param newCategory Character. The new category for the cohort.
    #'
    #' @return Invisible NULL.
    updateCohortCategory = function(cohortId, newCategory) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(newCategory, min.chars = 1)
      private$update_cohort_def(cohortId = cohortId, category = newCategory)
      invisible(NULL)
    },

    #' @description Update cohort tags
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param newTags Named list. The new tags for the cohort.
    #'
    #' @return Invisible NULL.
    updateCohortTags = function(cohortId, newTags) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_list(newTags, names = "named")
      private$update_cohort_def(cohortId = cohortId, tags = newTags)
      invisible(NULL)
    },

    #' @description Remove a specific tag from a cohort
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param tagName Character. The name of the tag to remove.
    #'
    #' @return Invisible NULL. Emits success message if tag was removed, warning if tag was not found.
    removeCohortTag = function(cohortId, tagName) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(as.integer(cohortId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Cohort {cohortId} not found or has been deleted")
      }

      # Parse tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Check if tag exists
      if (!tagName %in% names(current_tags)) {
        cli::cli_alert_warning("Tag '{tagName}' not found in cohort {cohortId}")
        return(invisible(NULL))
      }

      # Remove tag
      current_tags[[tagName]] <- NULL

      # Update using existing method
      self$updateCohortTags(cohortId = cohortId, newTags = current_tags)

      cli::cli_alert_success("Removed tag '{tagName}' from cohort {cohortId}")
      invisible(NULL)
    },

    #' @description Modify the value of an existing tag
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param tagName Character. The name of the tag to modify.
    #' @param newValue Character. The new value for the tag.
    #'
    #' @return Invisible NULL. Emits success message if tag was modified, error if tag does not exist.
    modifyCohortTagValue = function(cohortId, tagName, newValue) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)
      checkmate::assert_string(newValue, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(as.integer(cohortId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Cohort {cohortId} not found or has been deleted")
      }

      # Parse tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Check if tag exists
      if (!tagName %in% names(current_tags)) {
        cli::cli_abort("Tag '{tagName}' does not exist in cohort {cohortId}")
      }

      # Get old value for logging
      old_value <- current_tags[[tagName]]

      # Update tag value
      current_tags[[tagName]] <- newValue

      # Update using existing method
      self$updateCohortTags(cohortId = cohortId, newTags = current_tags)

      cli::cli_alert_success("Modified tag '{tagName}' in cohort {cohortId}: {old_value} → {newValue}")
      invisible(NULL)
    },

    #' @description Add a single tag to a cohort (non-destructive)
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param tagName Character. The name of the tag to add.
    #' @param tagValue Character. The value for the new tag.
    #'
    #' @return Invisible NULL. Emits success message if tag was added.
    addCohortTag = function(cohortId, tagName, tagValue) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)
      checkmate::assert_string(tagValue, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(as.integer(cohortId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Cohort {cohortId} not found or has been deleted")
      }

      # Parse existing tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Add new tag (overwrites if already exists)
      current_tags[[tagName]] <- tagValue

      # Update using existing method
      self$updateCohortTags(cohortId = cohortId, newTags = current_tags)

      cli::cli_alert_success("Added tag '{tagName}' to cohort {cohortId}")
      invisible(NULL)
    },

    #' @description Get all tags for a specific cohort
    #'
    #' @param cohortId Integer. The cohort ID to query.
    #'
    #' @return Named list of tags, or NULL if cohort not found.
    getCohortTags = function(cohortId) {
      checkmate::assert_int(cohortId, lower = 1)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(as.integer(cohortId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_alert_warning("Cohort {cohortId} not found or has been deleted")
        return(NULL)
      }

      safe_parse_tags(current_tags_json$tags[1])
    },

    #' @description Merge multiple tags into a cohort (non-destructive, additive)
    #'
    #' @param cohortId Integer. The cohort ID to update.
    #' @param newTags Named list. The tags to add/merge (overwrites existing keys with same name).
    #'
    #' @return Invisible NULL. Emits success message.
    mergeTagsIntoCohort = function(cohortId, newTags) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_list(newTags, names = "named")

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM cohort_manifest WHERE id = ? AND status IN ('active', 'stale')",
        list(as.integer(cohortId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Cohort {cohortId} not found or has been deleted")
      }

      # Parse and merge
      current_tags <- safe_parse_tags(current_tags_json$tags[1])
      merged_tags <- c(current_tags, newTags)  # Vector merge adds/overwrites

      # Update using existing method
      self$updateCohortTags(cohortId = cohortId, newTags = merged_tags)

      cli::cli_alert_success("Merged {length(newTags)} tag(s) into cohort {cohortId}")
      invisible(NULL)
    },

    #' @description Get all unique tag names used across the manifest
    #'
    #' @return Character vector of unique tag names, sorted alphabetically.
    listAllUniqueTags = function() {
      manifest_tbl <- self$tabulateManifest()

      if (is.null(manifest_tbl) || nrow(manifest_tbl) == 0) {
        cli::cli_alert_info("No cohorts in manifest")
        return(character(0))
      }

      # Extract all unique tag names
      all_tag_names <- manifest_tbl |>
        dplyr::mutate(tags_list = purrr::map(tags, safe_parse_tags)) |>
        dplyr::pull(tags_list) |>
        purrr::map(names) |>
        unlist() |>
        unique() |>
        sort()

      all_tag_names
    },

    #' @description Get value of a single tag for a cohort
    #'
    #' @param cohortId Integer. The cohort ID to query.
    #' @param tagName Character. The name of the tag to retrieve.
    #'
    #' @return Character. The tag value, or NULL if tag or cohort not found.
    getTagValue = function(cohortId, tagName) {
      checkmate::assert_int(cohortId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)

      tags <- self$getCohortTags(cohortId)

      if (is.null(tags)) {
        return(NULL)
      }

      if (!tagName %in% names(tags)) {
        cli::cli_alert_warning("Tag '{tagName}' not found in cohort {cohortId}")
        return(NULL)
      }

      tags[[tagName]]
    },

    #' @description Rename a tag key across specified cohorts (or all cohorts)
    #'
    #' @param oldTagName Character. The current tag name to rename.
    #' @param newTagName Character. The new tag name.
    #' @param cohortIds Integer vector or NULL. If NULL, renames across all cohorts that have this tag.
    #'
    #' @return Invisible tibble with id, label, old_value showing what was renamed.
    renameTagKey = function(oldTagName, newTagName, cohortIds = NULL) {
      checkmate::assert_string(oldTagName, min.chars = 1)
      checkmate::assert_string(newTagName, min.chars = 1)
      checkmate::assert_integerish(cohortIds, null.ok = TRUE)

      # If cohortIds not provided, find all cohorts with this tag
      if (is.null(cohortIds)) {
        cohort_entries <- self$queryCohortsByTagName(oldTagName)
        if (is.null(cohort_entries)) {
          cli::cli_alert_info("No cohorts found with tag '{oldTagName}'")
          return(invisible(tibble::tibble()))
        }
        cohortIds <- cohort_entries$id
      }

      cohortIds <- as.integer(cohortIds)
      result <- list()

      cli::cli_rule("Renaming tag '{oldTagName}' → '{newTagName}'")

      for (cid in cohortIds) {
        tags <- self$getCohortTags(cid)

        if (!is.null(tags) && oldTagName %in% names(tags)) {
          old_value <- tags[[oldTagName]]

          # Remove old key and add new key with same value
          tags[[oldTagName]] <- NULL
          tags[[newTagName]] <- old_value

          # Update manifest
          self$updateCohortTags(cohortId = cid, newTags = tags)

          result[[length(result) + 1]] <- list(id = cid, old_value = old_value)
          cli::cli_alert_success("Cohort {cid}: renamed {oldTagName} → {newTagName}")
        }
      }

      # Build result tibble
      if (length(result) > 0) {
        result_tbl <- tibble::tibble(
          id = sapply(result, function(x) x$id),
          old_value = sapply(result, function(x) x$old_value)
        )
      } else {
        result_tbl <- tibble::tibble()
      }

      cli::cli_rule("Done — renamed tag in {length(result)} cohort(s)")
      invisible(result_tbl)
    },

    #' @description Bulk modify a tag value across cohorts matching an old value
    #'
    #' @param tagName Character. The name of the tag to modify.
    #' @param oldValue Character. The current value to match and replace.
    #' @param newValue Character. The new value to set.
    #'
    #' @return Invisible tibble with id, label showing what was modified.
    bulkModifyTagValue = function(tagName, oldValue, newValue) {
      checkmate::assert_string(tagName, min.chars = 1)
      checkmate::assert_string(oldValue, min.chars = 1)
      checkmate::assert_string(newValue, min.chars = 1)

      # Find all cohorts with this tag and value
      cohort_entries <- self$queryCohortsByTagName(tagName)
      if (is.null(cohort_entries)) {
        cli::cli_alert_info("No cohorts found with tag '{tagName}'")
        return(invisible(tibble::tibble()))
      }

      result <- list()

      cli::cli_rule("Bulk modifying tag '{tagName}': '{oldValue}' → '{newValue}'")

      for (i in seq_len(nrow(cohort_entries))) {
        cid <- cohort_entries$id[i]
        clabel <- cohort_entries$label[i]
        tags <- self$getCohortTags(cid)

        if (!is.null(tags) && tagName %in% names(tags) && tags[[tagName]] == oldValue) {
          # Update the tag value
          tags[[tagName]] <- newValue
          self$updateCohortTags(cohortId = cid, newTags = tags)

          result[[length(result) + 1]] <- list(id = cid, label = clabel)
          cli::cli_alert_success("Cohort {cid} ({clabel}): updated")
        }
      }

      # Build result tibble
      if (length(result) > 0) {
        result_tbl <- tibble::tibble(
          id = sapply(result, function(x) x$id),
          label = sapply(result, function(x) x$label)
        )
      } else {
        result_tbl <- tibble::tibble()
      }

      cli::cli_rule("Done — modified tag in {length(result)} cohort(s)")
      invisible(result_tbl)
    },

    #' @description Auto-detect changes to ATLAS cohorts in remote repository
    #'
    #' Queries the manifest for all active ATLAS cohorts (identified by `atlasId` in tags),
    #' fetches their current definitions from ATLAS, computes hashes, and compares against
    #' the stored local hash. Provides a read-only summary of which cohorts have changed
    #' in ATLAS since import. No modifications are made.
    #'
    #' @details
    #' This is the detection phase of the ATLAS maintenance workflow. Use this to identify
    #' which ATLAS cohorts have changed, then optionally call `updateAtlasCohorts()` to
    #' apply updates. Changes are detected by comparing expression JSON hashes.
    #'
    #' @param atlasConnection An ATLAS connection object  with a method `getCohortDefinition(cohortId)` 
    #'   that returns a list with an `expression` element.
    #'   If `NULL` (default), uses the connection stored via `$setAtlasConnection()`.
    #'   If no connection is available, raises an error.
    #'
    #' @param stopOnError Logical. If TRUE (default), a failed ATLAS fetch
    #'   aborts the sync. If FALSE, the cohort is skipped with a warning and the
    #'   remaining cohorts are still synced.
    #'
    #' @return Invisible tibble with columns:
    #'   \itemize{
    #'     \item \code{id} - Cohort ID in manifest
    #'     \item \code{label} - Cohort label
    #'     \item \code{atlasId} - ATLAS cohort definition ID
    #'     \item \code{hasChanged} - Logical; TRUE if remote hash differs from local
    #'     \item \code{localHash} - Hash of stored JSON
    #'     \item \code{remoteHash} - Hash of current ATLAS JSON
    #'   }
    checkAtlasCohorts = function(atlasConnection = NULL, stopOnError = TRUE) {
      checkmate::assert_flag(stopOnError)

      if (is.null(atlasConnection)) {
        atlasConnection <- private$.atlasConnection
      }

      if (is.null(atlasConnection)) {
        cli::cli_abort(c(
          "No ATLAS connection available.",
          i = "Supply {.arg atlasConnection} or call {.code $setAtlasConnection()} first."
        ))
      }

      cm_atlas_subset <- self$queryCohortsByTagName(tagName = "atlasId", tags_format = "json") |>
        dplyr::mutate(
          atlasId = purrr::map_int(tags, ~suppressWarnings(
            as.integer(safe_tag_value(.x, "atlasId", default = NA_integer_))
          ))
        ) |>
        dplyr::select(
          id, atlasId, label, category, hash, file_path
        )
      
      if (is.null(cm_atlas_subset) || nrow(cm_atlas_subset) == 0) {
        cli::cli_alert_info("No ATLAS cohorts found in manifest")
        return(invisible(NULL))
      }

      res <- vector('list', length = nrow(cm_atlas_subset))
      # go through each atlas cohort row and check if any change to the definition
      for (i in seq_len(nrow(cm_atlas_subset))) {
        row_atlas_id <- cm_atlas_subset$atlasId[i]
        row_label <- cm_atlas_subset$label[i]
        existing_id <- cm_atlas_subset$id[i]
        current_hash <- cm_atlas_subset$hash[i]
        row_file_path <- cm_atlas_subset$file_path[i]

        # Fetch JSON from ATLAS and compare hashes. By default a failed fetch stops
        # the sync, since skipping the cohort would leave the manifest
        # silently out of date
        cohort_def <- tryCatch(
          atlasConnection$getCohortDefinition(row_atlas_id),
          error = function(e) {
            if (stopOnError) {
              cli::cli_abort(
                "Failed to fetch ATLAS cohort {row_atlas_id} ({row_label}).",
                parent = e
              )
            }
            cli::cli_warn(c(
              "Failed to fetch ATLAS cohort {row_atlas_id} ({row_label}); skipping it because {.code stopOnError = FALSE}.",
              x = "{conditionMessage(e)}"
            ))
            NULL
          }
        )
        if (is.null(cohort_def)) {
          next
        }

        # Hash what the write would actually produce, by performing it against
        # a temp file, rather than simulating it by hand. The previous form
        # appended "\n" to mimic readr::write_lines() -- correct only while
        # that call keeps behaving exactly that way, and silently inverting the
        # comparison if it ever stops.
        tmp_json <- tempfile(fileext = ".json")
        readr::write_lines(cohort_def$expression[1], tmp_json)
        remote_hash <- manifest_file_hash(tmp_json)
        has_changed <- !manifest_file_hash_matches(current_hash, tmp_json)
        unlink(tmp_json)

        if (has_changed) {
          cli::cli_alert_warning("{row_label} (ID {existing_id}): CHANGED")
        } else {
          cli::cli_alert_success("{row_label} (ID {existing_id}): Unchanged")
        }

        res[[i]] <- data.frame(
          id = existing_id,
          label = row_label,
          atlasId = row_atlas_id,
          filePath = row_file_path,
          hasChanged = has_changed,
          localHash = current_hash,
          remoteHash = remote_hash
        )
      }

      res <- Filter(Negate(is.null), res)
      if (length(res) == 0) {
        cli::cli_alert_warning("No ATLAS cohorts could be checked")
        return(invisible(NULL))
      }

      res_final <- do.call('rbind', res) |>
        tibble::as_tibble()

      cli::cli_rule("ATLAS Change Detection Summary ({nrow(res_final)} cohort(s) checked)")
      print(res_final)

      invisible(res_final)

    },
    #' @description Update ATLAS cohorts with remote definitions
    #'
    #' Fetches current definitions from ATLAS for specified cohorts and updates the stored JSON files
    #' and manifest entries. This is the modification phase that applies changes detected by checkAtlasChanges().
    #'
    #' @details
    #' This method updates ATLAS cohorts that have changed in the remote repository. It:
    #' - Fetches current definitions from ATLAS
    #' - Updates JSON files on disk
    #' - Recomputes and stores hashes
    #' - Updates the manifest database
    #'
    #' Use `checkAtlasChanges()` first to identify which cohorts have changed, then call this method
    #' to apply updates.
    #'
    #' @param atlasConnection An ATLAS connection object with a method `getCohortDefinition(cohortId)`.
    #'   If `NULL` (default), uses the connection stored via `$setAtlasConnection()`.
    #'
    #' @param stopOnError Logical. If TRUE (default), a failed ATLAS fetch
    #'   aborts the sync. If FALSE, the cohort is skipped with a warning and the
    #'   remaining cohorts are still synced.
    #'
    #' @return invisible of the tibble of atlas changes to update
    updateAtlasCohorts = function(atlasConnection = NULL, stopOnError = TRUE) {
      checkmate::assert_flag(stopOnError)
      if (is.null(atlasConnection)) {
        atlasConnection <- private$.atlasConnection
      }

      if (is.null(atlasConnection)) {
        cli::cli_abort(c(
          "No ATLAS connection available.",
          i = "Supply {.arg atlasConnection} or call {.code $setAtlasConnection()} first."
        ))
      }

      # check for changes; NULL means no ATLAS cohorts are registered
      check_atlas_changes <- self$checkAtlasCohorts(atlasConnection, stopOnError = stopOnError)
      if (!is.null(check_atlas_changes)) {
        check_atlas_changes <- dplyr::filter(check_atlas_changes, hasChanged)
      }

      if (is.null(check_atlas_changes) || nrow(check_atlas_changes) == 0) {
        cli::cli_alert_info("No changed ATLAS cohorts found. All cohort(s) are current.")
        return(invisible(NULL))
      }

      # get sqlite
            dbPath <- private$.dbPath
      sqlite_conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(sqlite_conn))

      # Header
      cli::cli_rule("ATLAS Cohort Update")
      cli::cli_alert_info("Updating {nrow(check_atlas_changes)} cohort(s)")


      res <- vector('list', length = nrow(check_atlas_changes))
      # go through each atlas cohort row and check if any change to the definition
      for (i in seq_len(nrow(check_atlas_changes))) {
        row_atlas_id <- check_atlas_changes$atlasId[i]
        row_label <- check_atlas_changes$label[i]
        existing_path <- check_atlas_changes$filePath[i]
        existing_id <- check_atlas_changes$id[i]

        # Fetch JSON from ATLAS and compare hashes. By default a failed fetch stops
        # the sync, since skipping the cohort would leave the manifest
        # silently out of date
        cohort_def <- tryCatch(
          atlasConnection$getCohortDefinition(row_atlas_id),
          error = function(e) {
            if (stopOnError) {
              cli::cli_abort(
                "Failed to fetch ATLAS cohort {row_atlas_id} ({row_label}).",
                parent = e
              )
            }
            cli::cli_warn(c(
              "Failed to fetch ATLAS cohort {row_atlas_id} ({row_label}); skipping it because {.code stopOnError = FALSE}.",
              x = "{conditionMessage(e)}"
            ))
            NULL
          }
        )
        if (is.null(cohort_def)) {
          next
        }
        expression_json <- cohort_def$expression[1]

        # Overwrite the registered JSON in place. Resolve the stored path so the
        # write lands on the registered file regardless of the caller's working
        # directory or which path convention the row uses.
        json_path <- private$resolve_path(existing_path)
        if (!dir.exists(dirname(json_path))) {
          dir.create(dirname(json_path), recursive = TRUE)
        }
        readr::write_lines(expression_json, json_path) # make line ending always \\n

        # Hash the file that was just written, not a hand-built guess at its
        # contents. Self-consistent by construction: the stored hash can no
        # longer disagree with the file it describes, so the next
        # syncManifest() has nothing to "correct".
        new_hash <- manifest_file_hash(json_path)

        #update the manifest sqlite
        DBI::dbExecute(
          sqlite_conn,
          "UPDATE cohort_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
          list(new_hash, existing_id)
        )

        cli::cli_alert_success("Updated {row_label} (ID {existing_id})")
        # cascade dependency
        cascadeStaleDownstream(dbPath, existing_id, conn = sqlite_conn)

      }

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      invisible(check_atlas_changes)



    },

    #' @description Generate a status report for the manifest
    #'
    #' Prints a summary table showing all registered cohorts with their
    #' dependencies and source types. Cohorts marked \code{'stale'} (pending
    #' regeneration) are included — the \code{status} column tells them apart.
    #' Useful for auditing the manifest structure.
    #'
    #' @return Invisible tibble with columns: id, label, category, source_type, depends_on, status.
    statusReport = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      report <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, category, source_type, depends_on, status FROM cohort_manifest
         WHERE status IN ('active', 'stale') ORDER BY id"
      )

      if (nrow(report) == 0) {
        cli::cli_alert_info("No active cohorts in manifest")
        invisible(tibble::tibble())
      }

      # Parse depends_on JSON for display
      report$depends_on <- sapply(report$depends_on, function(x) {
        if (is.na(x) || x == "") {
          "—"
        } else {
          tryCatch(
            paste(jsonlite::fromJSON(x), collapse = ", "),
            error = function(e) x
          )
        }
      })

      report_tbl <- tibble::as_tibble(report)

      cli::cli_h1("Cohort Manifest Status Report")
      print(report_tbl)

      invisible(report_tbl)
    },

    #' @description Print a friendly view of the CohortManifest
    #'
    #' Displays key metadata about the manifest and its contents.
    print = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # 'stale' cohorts are registered members of the study awaiting
      # regeneration, so they count as active and are surfaced separately
      active_count <- DBI::dbGetQuery(
        conn,
        "SELECT COUNT(*) as n FROM cohort_manifest WHERE status IN ('active', 'stale')"
      )$n
      stale_count <- DBI::dbGetQuery(conn, "SELECT COUNT(*) as n FROM cohort_manifest WHERE status = 'stale'")$n
      deleted_count <- DBI::dbGetQuery(conn, "SELECT COUNT(*) as n FROM cohort_manifest WHERE status = 'deleted'")$n
      total_count <- active_count + deleted_count

      cat("CohortManifest\n")
      cat("  Database:", private$.dbPath, "\n")
      cat("  Total cohorts: ", total_count, "\n", sep = "")
      cat("  Active: ", active_count, "\n", sep = "")
      cat("    Stale (awaiting regeneration): ", stale_count, "\n", sep = "")
      cat("  Deleted: ", deleted_count, "\n", sep = "")

      if (active_count > 0) {
        cat("\n  Active cohorts:\n")
        active <- DBI::dbGetQuery(
          conn,
          "SELECT id, label, category, source_type, status FROM cohort_manifest
           WHERE status IN ('active', 'stale') ORDER BY id LIMIT 10"
        )
        for (i in seq_len(nrow(active))) {
          stale_flag <- if (identical(active$status[i], "stale")) " [stale]" else ""
          cat(sprintf(
            "    [%d] %s (%s / %s)%s\n",
            active$id[i], active$label[i], active$category[i], active$source_type[i], stale_flag
          ))
        }
        if (active_count > 10) {
          cat("    ... and", active_count - 10, "more\n")
        }
      }

      invisible(self)
    },

    #' Check cohort tables in the database
    #'
    #' @description
    #' Checks if necessary tables have been created for execution
    #'
    #' @details
    #' Requires that executionSettings has been set and includes:
    #' - A database connection (via getConnection()
    #' - workDatabaseSchema for the target schema
    #' - cohortTable with the desired table name
    #'
    #' @return tibble with cohort tables and there exist status
    checkCohortTables = function() {
      # Validate execution settings are available
      private$validateExecutionSettings()

      # Get execution parameters
      settings <- private$.executionSettings
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)
      
      schema <- settings$workDatabaseSchema
      if (is.null(schema) || is.na(schema)) {
        stop("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        stop("cohortTable must be set in execution settings")
      }

      dbms <- settings$getDbms()

      # Get cohort table names
      table_names <- getCohortTableNames(
        cohortTable = cohort_table,
        cohortSampleTable = cohort_table,
        cohortInclusionTable = paste0(cohort_table, "_inclusion"),
        cohortInclusionResultTable = paste0(cohort_table, "_inclusion_result"),
        cohortInclusionStatsTable = paste0(cohort_table, "_inclusion_stats"),
        cohortSummaryStatsTable = paste0(cohort_table, "_summary_stats"),
        cohortCensorStatsTable = paste0(cohort_table, "_censor_stats")
      )

      cli::cli_rule("Checking Cohort Tables")
      cli::cli_alert_info("Database: {settings$databaseName}")
      cli::cli_alert_info("Schema: {schema}")
      cli::cli_alert_info("Main table: {cohort_table}")

      tables_to_check <- tibble::tibble(
        cg_type = names(table_names),
        name = purrr::map_chr(table_names, ~.x),
        check =  NA_character_
      ) |>
        dplyr::filter(
          !(cg_type %in% c("cohortSampleTable", "cohortSubsetAttritionTable"))
        )
      tables_to_check$type <- c("main", "inclusion", "inclusion_result", "inclusion_stats",
                                "summary_stats", "censor_stats", "checksum")


      for (i in seq_len(nrow(tables_to_check))) {
        table_name <- tables_to_check$name[i]
        check_results <- tableExists(
          conn, schema, table_name, dbms, settings$databaseName
        )
        tables_to_check$check[i] <- ifelse(check_results, "exists", "missing")
      }
      
      tables_to_check <- tables_to_check |>
        dplyr::select(type, name, check)

      return(tables_to_check)
    },

    #' Create a single cohort table in the database
    #'
    #' @description
    #' Creates one required cohort table by type using the current execution settings.
    #'
    #' @param type Character. One of "main", "inclusion", "inclusion_result",
    #'   "inclusion_stats", "summary_stats", "censor_stats", or "checksum".
    #' @param tableName Character. Optional explicit table name. If NULL, defaults to
    #'   the name derived from execution settings for the selected type.
    #'
    #' @return Invisible NULL.
    createCohortTable = function(type, tableName = NULL) {
      # Validate execution settings are available
      private$validateExecutionSettings()

      # Get execution parameters
      settings <- private$.executionSettings
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)
      
      schema <- settings$workDatabaseSchema
      if (is.null(schema) || is.na(schema)) {
        stop("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        stop("cohortTable must be set in execution settings")
      }

      temp_schema <- settings$tempEmulationSchema
      dbms <- settings$getDbms()

      checkmate::assert_choice(
        x = type,
        choices = c("main", "inclusion", "inclusion_result", "inclusion_stats", "summary_stats", "censor_stats", "checksum")
      )

      table_names <- getCohortTableNames(
        cohortTable = cohort_table,
        cohortSampleTable = cohort_table,
        cohortInclusionTable = paste0(cohort_table, "_inclusion"),
        cohortInclusionResultTable = paste0(cohort_table, "_inclusion_result"),
        cohortInclusionStatsTable = paste0(cohort_table, "_inclusion_stats"),
        cohortSummaryStatsTable = paste0(cohort_table, "_summary_stats"),
        cohortCensorStatsTable = paste0(cohort_table, "_censor_stats")
      )

      default_table_name <- switch(
        type,
        main = cohort_table,
        inclusion = table_names$cohortInclusionTable,
        inclusion_result = table_names$cohortInclusionResultTable,
        inclusion_stats = table_names$cohortInclusionStatsTable,
        summary_stats = table_names$cohortSummaryStatsTable,
        censor_stats = table_names$cohortCensorStatsTable,
        checksum = table_names$cohortChecksumTable
      )

      if (is.null(tableName)) {
        tableName <- default_table_name
      }
      checkmate::assert_string(tableName, min.chars = 1)

      if (tableExists(conn, schema, tableName, dbms, settings$databaseName)) {
        cli::cli_alert_warning("{type} table already exists: {tableName}")
        return(invisible(NULL))
      }

      sql <- create_cohort_table_sql(
        type = type,
        schema = schema,
        tableName = tableName,
        dbms = dbms,
        tempEmulationSchema = temp_schema
      )

      tryCatch({
        DatabaseConnector::executeSql(conn, sql, progressBar = FALSE, reportOverallTime = FALSE)
        cli::cli_alert_success("Created {type} table: {tableName}")
      }, error = function(e) {
        cli::cli_abort(c(
          "Failed to create {type} cohort table {.val {schema}.{tableName}} in database {.val {settings$databaseName}}.",
          i = "The database returned: {conditionMessage(e)}"
        ), parent = e)
      })

      invisible(NULL)
    },

    #' Create cohort tables in the database
    #'
    #' @description
    #' Creates the necessary cohort tables in the target database using the execution settings.
    #' First checks if tables already exist before attempting creation.
    #' This is an advanced/manual setup function. Most users should run
    #' `executeCohortGeneration()` and let it create missing tables automatically.
    #'
    #' @details
    #' Requires that executionSettings has been set and includes:
    #' - A database connection (via getConnection()
    #' - workDatabaseSchema for the target schema
    #' - cohortTable with the desired table name
    #' - tempEmulationSchema if needed for the database platform
    #'
    #' @return Invisible NULL. Creates tables in the database and prints status messages.
    createAllCohortTables = function() {
      # Validate execution settings are available
      private$validateExecutionSettings()

      # Get execution parameters
      settings <- private$.executionSettings
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)
      
      schema <- settings$workDatabaseSchema
      if (is.null(schema) || is.na(schema)) {
        stop("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        stop("cohortTable must be set in execution settings")
      }

      temp_schema <- settings$tempEmulationSchema
      dbms <- settings$getDbms()

      # Get cohort table names
      table_names <- getCohortTableNames(
        cohortTable = cohort_table,
        cohortSampleTable = cohort_table,
        cohortInclusionTable = paste0(cohort_table, "_inclusion"),
        cohortInclusionResultTable = paste0(cohort_table, "_inclusion_result"),
        cohortInclusionStatsTable = paste0(cohort_table, "_inclusion_stats"),
        cohortSummaryStatsTable = paste0(cohort_table, "_summary_stats"),
        cohortCensorStatsTable = paste0(cohort_table, "_censor_stats")
      )

      cli::cli_rule("Creating Cohort Tables")
      cli::cli_alert_info("Database: {settings$databaseName}")
      cli::cli_alert_info("Schema: {schema}")
      cli::cli_alert_info("Main table: {cohort_table}")

      tables_to_create <- list(
        main = list(name = cohort_table, type = "main"),
        inclusion = list(name = table_names$cohortInclusionTable, type = "inclusion"),
        inclusion_result = list(name = table_names$cohortInclusionResultTable, type = "inclusion_result"),
        inclusion_stats = list(name = table_names$cohortInclusionStatsTable, type = "inclusion_stats"),
        summary_stats = list(name = table_names$cohortSummaryStatsTable, type = "summary_stats"),
        censor_stats = list(name = table_names$cohortCensorStatsTable, type = "censor_stats"),
        checksum = list(name = table_names$cohortChecksumTable, type = "checksum")
      )

      # Check for existing tables and create missing ones
      for (table_info in tables_to_create) {
        table_name <- table_info$name
        table_type <- table_info$type

        self$createCohortTable(type = table_type, tableName = table_name)
      }

      cli::cli_rule()
      cli::cli_alert_success("Cohort tables setup complete")

      invisible(NULL)
    },

    #' @description Deprecated alias for createAllCohortTables
    #'
    #' @details
    #' Use `createAllCohortTables()` instead. This alias is kept for
    #' backward compatibility.
    #'
    #' @return Invisible NULL.
    createCohortTables = function() {
      cli::cli_alert_warning(
        "`createCohortTables()` is deprecated. Use `createAllCohortTables()` instead."
      )
      self$createAllCohortTables()
      invisible(NULL)
    },

    #' Drop cohort tables from the database
    #'
    #' @description
    #' Drops cohort tables from the target database. Can drop all standard cohort tables or specific tables.
    #' This is useful for cleaning up or resetting the cohort generation environment.
    #'
    #' @details
    #' Requires that executionSettings has been set and includes:
    #' - A database connection (via getConnection()
    #' - workDatabaseSchema for the target schema
    #' - cohortTable with the desired table name
    #'
    #' @param tableTypes Character vector. Types of tables to drop. Options: "cohort", "inclusion", 
    #'   "inclusion_result", "inclusion_stats", "summary_stats", "censor_stats", "checksum".
    #'   If NULL (default), drops all table types.
    #'
    #' @return Invisible NULL. Drops tables from the database and prints status messages.
    dropCohortTables = function(tableTypes = NULL) {
      # Validate execution settings
      settings <- private$.executionSettings
      if (is.null(settings)) {
        stop("Execution settings must be set before dropping cohort tables")
      }

      # Get execution parameters
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)

      schema <- settings$workDatabaseSchema
      if (is.null(schema) || is.na(schema)) {
        stop("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        stop("cohortTable must be set in execution settings")
      }

      dbms <- settings$getDbms()

      # Get cohort table names
      table_names <- getCohortTableNames(
        cohortTable = cohort_table,
        cohortSampleTable = cohort_table,
        cohortInclusionTable = paste0(cohort_table, "_inclusion"),
        cohortInclusionResultTable = paste0(cohort_table, "_inclusion_result"),
        cohortInclusionStatsTable = paste0(cohort_table, "_inclusion_stats"),
        cohortSummaryStatsTable = paste0(cohort_table, "_summary_stats"),
        cohortCensorStatsTable = paste0(cohort_table, "_censor_stats")
      )

      # Define all available tables
      all_tables <- list(
        cohort = list(name = cohort_table, type = "cohort"),
        inclusion = list(name = table_names$cohortInclusionTable, type = "inclusion"),
        inclusion_result = list(name = table_names$cohortInclusionResultTable, type = "inclusion_result"),
        inclusion_stats = list(name = table_names$cohortInclusionStatsTable, type = "inclusion_stats"),
        summary_stats = list(name = table_names$cohortSummaryStatsTable, type = "summary_stats"),
        censor_stats = list(name = table_names$cohortCensorStatsTable, type = "censor_stats"),
        checksum = list(name = table_names$cohortChecksumTable, type = "checksum")
      )

      # Filter tables to drop
      if (is.null(tableTypes)) {
        # Drop all tables
        tables_to_drop <- all_tables
      } else {
        # Validate and filter requested table types
        valid_types <- c("cohort", "inclusion", "inclusion_result", "inclusion_stats", "summary_stats", "censor_stats", "checksum")
        invalid_types <- setdiff(tableTypes, valid_types)

        if (length(invalid_types) > 0) {
          stop("Invalid table types: ", paste(invalid_types, collapse = ", "),
               "\nValid options: ", paste(valid_types, collapse = ", ")
          )
        }

        tables_to_drop <- all_tables[tableTypes]
      }

      cli::cli_rule("Dropping Cohort Tables")
      cli::cli_alert_info("Database: {settings$databaseName}")
      cli::cli_alert_info("Schema: {schema}")

      dropped_count <- 0
      not_found_count <- 0

      # Drop each table
      for (table_info in tables_to_drop) {
        table_name <- table_info$name
        table_type <- table_info$type

        # Check if table exists
        if (tableExists(conn, schema, table_name, dbms, settings$databaseName)) {
          # Build DROP TABLE statement
          sql <- paste0("DROP TABLE ", schema, ".", table_name)

          tryCatch({
            DatabaseConnector::executeSql(conn, sql, progressBar = FALSE, reportOverallTime = FALSE)
            cli::cli_alert_success("Dropped {table_type} table: {table_name}")
            dropped_count <- dropped_count + 1
          }, error = function(e) {
            cli::cli_alert_danger("Failed to drop {table_type} table {table_name}: {e$message}")
          })
        } else {
          cli::cli_alert_warning("{table_type} table does not exist: {table_name}")
          not_found_count <- not_found_count + 1
        }
      }

      cli::cli_rule()
      cli::cli_alert_success("Dropped {dropped_count} table(s)")
      if (not_found_count > 0) {
        cli::cli_alert_info("{not_found_count} table(s) did not exist")
      }

      invisible(NULL)
    },

    #' Sync the manifest against cohort files on disk
    #'
    #' @description
    #' Scans the top level of \code{json/}, \code{sql/} and \code{derived/},
    #' reconciles them against the SQLite manifest, and updates both the database
    #' and the in-memory list:
    #' \itemize{
    #'   \item Registered records whose file no longer exists are soft-deleted,
    #'     along with their derived dependents (which cannot generate without the parent).
    #'   \item Existing files whose contents have changed are rehashed in the manifest.
    #'   \item Files with no manifest row are **reported, not deleted** — see
    #'     \code{orphanAction} and \code{$cleanupOrphans()}.
    #' }
    #' The folders scanned and the \code{cohort_type} rows they are compared
    #' against both come from one declaration, so all ten cohort types are
    #' reconciled — including the \code{build*()} types, which were previously
    #' invisible to this method in both directions.
    #'
    #' Only the **top level** of those folders is scanned. Registered definitions
    #' are always written flat, so anything nested is builder support material
    #' and is neither reported nor touched.
    #'
    #' Stored file paths are resolved against the study repository root before
    #' any disk comparison, and hashes are computed from file contents only, so a
    #' row is reported as \code{"hash_updated"} only when the file's contents
    #' actually changed — never because its stored path used an older convention,
    #' and never because its stored hash predates the current hash format. A row
    #' whose hash is merely in the older format, and which still describes its
    #' file exactly, is rewritten and reported as \code{"hash_rebaselined"}
    #' instead: no cascade, no staleness, no rerun.
    #' Legacy stored paths were rewritten to the repo-root-relative form when
    #' the manifest was migrated to schema v1, so every stored path is a single
    #' convention by the time \code{syncManifest()} sees it.
    #'
    #' @param orphanAction Character. What to do about definition files that have
    #'   no manifest row. \code{"warn"} (the default) reports them and leaves them
    #'   alone; \code{"remove"} deletes them. A row with no file is broken — it
    #'   claims an input that is not there — but a file with no row is inert, so
    #'   the invariant does not need enforcing by destruction. Prefer
    #'   \code{$cleanupOrphans()} over re-syncing with \code{"remove"}.
    #'
    #' @return Data frame with columns: id, label, action
    #'   (\code{"hash_updated"}, \code{"hash_rebaselined"},
    #'    \code{"missing_flagged"}, \code{"cascade_deleted"},
    #'    \code{"unchanged"}, \code{"auto_removed_orphan"}).
    syncManifest = function(orphanAction = c("warn", "remove")) {
      orphanAction <- match.arg(orphanAction)
      
      cohorts_folder <- private$.manifestDir

      # Both sides of the comparison come from one declaration, so the folders
      # listed on disk and the cohort_type rows they are compared against cannot
      # drift apart. Before this they were two hardcoded lists twenty lines
      # apart covering 3 of 10 types, which left the seven builder-generated
      # types and all of derived/ unreconciled in both directions.
      layout <- manifest_cohort_layout()

      # Source files currently on disk, as normalized absolute paths.
      on_disk <- manifest_layout_files(cohorts_folder, layout)

      # Pull current active source records from the SQLite manifest
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Live rows only. 'deleted' and 'purged' rows were previously included,
      # which did two wrong things: they reached the hash branch and were
      # rehashed and reported as `hash_updated` beside live cohorts, and their
      # stored paths counted as registered -- so a file left behind when
      # deleteCohort() removed the row but failed to remove the file was
      # shielded from the orphan report by the very row that was meant to be
      # gone.
      placeholders <- paste(rep("?", nrow(layout)), collapse = ", ")
      db_records <- DBI::dbGetQuery(
        conn,
        paste0(
          "SELECT id, label, category, tags, file_path, hash, source_type, cohort_type, status
             FROM cohort_manifest
            WHERE cohort_type IN (", placeholders, ")
              AND status IN ('active', 'stale')"
        ),
        as.list(layout$cohort_type)
      )

      # Resolved-absolute form of every stored path, so disk/DB comparisons are
      # independent of which path convention a row was written with. Resolving a
      # path never changes file contents, so this cannot affect a hash.
      if (nrow(db_records) > 0) {
        db_resolved <- purrr::map_chr(
          db_records$file_path,
          ~ as.character(private$resolve_path(.x))
        )
      } else {
        db_resolved <- character(0)
      }

      # Accumulated as a list and bound once at the end: the previous
      # rbind(results, data.frame(...)) per row reallocated the whole frame on
      # every append, which dominated sync cost on a large manifest.
      result_rows <- list()

      cli::cli_rule("Syncing Manifest")

      # ── Step 1: Check files already in the manifest ──────────────────────────
      #
      # One transaction around the whole loop. It writes three kinds of row --
      # soft-delete a missing cohort, soft-delete its cascaded dependents,
      # update a drifted hash -- and a failure partway used to leave the
      # manifest half-synced.
      #
      # Everything reached from in here must use `conn`. Nothing may open a
      # second connection to the same database: SQLite's write lock makes the
      # nested write fail with "database is locked". That is why
      # findTransitiveDependents() and cascadeStaleDownstream() take a `conn`,
      # and it is also why nothing in here may call assert_manifest_db() --
      # it opens its own connection to check the table exists.
      sync_failed <- TRUE
      on.exit(
        {
          # The transaction rolls the *database* back, but the loop has already
          # removed entries from private$.manifest in memory. Resync so a failed
          # sync really does leave the manifest as it was, rather than leaving
          # the object disagreeing with the rows. Safe here: the transaction has
          # already ended, so load_manifest_from_db()'s own connection cannot
          # deadlock against it.
          if (sync_failed) {
            private$load_manifest_from_db()
          }
        },
        add = TRUE
      )

      DBI::dbWithTransaction(conn, {
        for (i in seq_len(nrow(db_records))) {
          rec        <- db_records[i, ]
          rec_status <- rec$status
          file_path  <- db_resolved[i]

          if (rec_status %in% c("active", "stale") && !fs::file_exists(file_path)) {
            # File has gone missing — soft-delete, along with any derived
            # dependents (without their parent they can never generate)
            result_rows <- c(
              result_rows,
              private$flag_missing_cohort(rec = rec, conn = conn)
            )
            next
          }

          if (!fs::file_exists(file_path)) {
            next  # Already deleted/purged record with missing file — skip
          }

          result_rows <- c(
            result_rows,
            private$refresh_cohort_hash(rec = rec, file_path = file_path, conn = conn)
          )
        }
      })
      sync_failed <- FALSE

      # ── Step 2: report files with no row ────────────────────────────────────
      #
      # A row with no file is broken -- it claims an input that is not there.
      # A file with no row is *inert*: nothing hashes, generates or exports it.
      # So this reports by default and only removes when asked. Removal is a
      # named action (cleanupOrphans()) rather than something a read does on
      # the caller's behalf.
      orphaned_files <- on_disk[!(on_disk %in% db_resolved)]

      if (length(orphaned_files) > 0) {
        if (identical(orphanAction, "remove")) {
          removal <- private$remove_orphan_files(orphaned_files)
          result_rows <- c(result_rows, removal$rows)
        } else {
          private$report_orphan_files(orphaned_files)
        }
      }

      # ── Summary ──────────────────────────────────────────────────────────────
      if (length(result_rows) == 0) {
        results <- data.frame(
          id     = integer(),
          label  = character(),
          action = character(),
          stringsAsFactors = FALSE
        )
      } else {
        results <- dplyr::bind_rows(result_rows)
      }

      n_hash_updated <- sum(results$action == "hash_updated")
      n_rebaselined <- sum(results$action == "hash_rebaselined")
      n_missing <- sum(results$action == "missing_flagged")
      n_orphan_removed <- sum(results$action == "auto_removed_orphan")
      n_same    <- sum(results$action == "unchanged")

      cli::cli_rule()
      cli::cli_alert_success(
        "Sync complete — Updated: {n_hash_updated} | Missing: {n_missing} | Orphaned removed: {n_orphan_removed} | Unchanged: {n_same}"
      )
      # Reported separately from "Updated": these rows had their stored hash
      # rewritten into the current format, but their definitions did not change
      # and nothing downstream was marked stale.
      if (n_rebaselined > 0) {
        cli::cli_alert_info(
          "Re-baselined {n_rebaselined} hash{?es} to the current format; no definitions changed."
        )
      }

      return(results)
    },

    #' Clean cohort data from the DBMS for deleted manifest entries
    #'
    #' @description
    #' For every cohort with \code{status = 'deleted'} in the SQLite manifest, deletes
    #' the corresponding rows from the DBMS cohort table and checksum table, then marks
    #' the manifest record as \code{status = 'purged'} so it is not processed again.
    #'
    #' @details
    #' Requires that \code{executionSettings} has been set with a valid database connection,
    #' \code{workDatabaseSchema}, and \code{cohortTable}.
    #'
    #' @return Data frame with columns: id, label.
    cleanCohortTable = function() {
      private$validateExecutionSettings()

      settings <- private$.executionSettings
      did_connect <- FALSE
      conn_db <- settings$getConnection()
      if (is.null(conn_db)) {
        settings$connect()
        conn_db <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)

      cohort_schema <- settings$workDatabaseSchema
      if (is.null(cohort_schema) || is.na(cohort_schema)) {
        cli::cli_abort("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        cli::cli_abort("cohortTable must be set in execution settings")
      }

      table_names <- getCohortTableNames(cohortTable = cohort_table)
      checksum_table <- table_names$cohortChecksumTable

      # Get all deleted cohort IDs from SQLite
      conn_sqlite <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn_sqlite), add = TRUE)

      deleted_records <- DBI::dbGetQuery(
        conn_sqlite,
        "SELECT id, label FROM cohort_manifest WHERE status = 'deleted'"
      )

      if (nrow(deleted_records) == 0) {
        cli::cli_alert_info("No deleted cohorts to clean from DBMS")
        return(data.frame(id = integer(), label = character(),
                          stringsAsFactors = FALSE))
      }

      cli::cli_rule("Cleaning Cohort Table")
      cli::cli_alert_info("Purging {nrow(deleted_records)} deleted cohort(s) from DBMS")

      results <- data.frame(
        id               = integer(),
        label            = character(),
        stringsAsFactors = FALSE
      )

      for (i in seq_len(nrow(deleted_records))) {
        rec   <- deleted_records[i, ]
        cid   <- rec$id
        label <- rec$label

        cohort_del <- 0L
        chksum_del <- 0L

        # Delete from cohort table
        tryCatch({
          del_sql <- SqlRender::translate(
            SqlRender::render(
              "DELETE FROM @schema.@table WHERE cohort_definition_id = @id;",
              schema = cohort_schema, table = cohort_table, id = cid
            ),
            targetDialect = settings$getDbms()
          )
          DatabaseConnector::executeSql(conn_db, del_sql,
                                        progressBar = FALSE, reportOverallTime = FALSE)
          # Approximate rows deleted via cohort counts query
          count_sql <- SqlRender::translate(
            SqlRender::render(
              "SELECT COUNT(*) AS n FROM @schema.@table WHERE cohort_definition_id = @id;",
              schema = cohort_schema, table = cohort_table, id = cid
            ),
            targetDialect = settings$getDbms()
          )
          cohort_del <- 0L  # rows already gone; record as 0 post-delete
        }, error = function(e) {
          cli::cli_alert_danger("Failed to clean cohort table for ID {cid}: {e$message}")
        })

        # Delete from checksum table
        tryCatch({
          chk_sql <- SqlRender::translate(
            SqlRender::render(
              "DELETE FROM @schema.@table WHERE cohort_definition_id = @id;",
              schema = cohort_schema, table = checksum_table, id = cid
            ),
            targetDialect = settings$getDbms()
          )
          DatabaseConnector::executeSql(conn_db, chk_sql,
                                        progressBar = FALSE, reportOverallTime = FALSE)
          chksum_del <- 0L
        }, error = function(e) {
          cli::cli_alert_danger("Failed to clean checksum table for ID {cid}: {e$message}")
        })

        # Mark as purged in SQLite
        DBI::dbExecute(
          conn_sqlite,
          "UPDATE cohort_manifest SET status = 'purged', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
          list(cid)
        )

        cli::cli_alert_success("Purged cohort {cid}: {label}")
        results <- rbind(results, data.frame(
          id               = cid,
          label            = label,
          stringsAsFactors = FALSE
        ))
      }

      cli::cli_rule()
      cli::cli_alert_success("Purged {nrow(results)} cohort(s) from DBMS")

      return(results)
    },

    #' @description
    #' Generates cohorts in the manifest in the target database using the execution settings.
    #' Checks dependency ordering and regenerates dependent cohorts when parents change.
    #' Checks the hash of each cohort definition and skips generation if the hash matches what's
    #' already stored in the cohort_checksum table. If hashes differ or the cohort is not yet in
    #' the checksum table, regenerates and updates the hash.
    #'
    #' @details
    #' Execution flow:
    #' 1. Build dependency graph from all CohortDef objects
    #' 2. Validate no circular dependencies (error if found)
    #' 3. Topologically sort cohorts by dependencies (parents before children)
    #' 4. For each cohort in topological order:
    #'    - circe cohorts: check SQL hash (existing logic)
    #'    - dependent cohorts: compute dependency hash from parent hashes + rule
    #' 5. Render and execute SQL (circe uses SqlRender parameters, dependent uses metadata JSON)
    #' 6. Record checksums and dependency hashes in database
    #' 7. Report results with cohort_type, depends_on, dependency_status columns
    #'
    #' Requires that executionSettings has been set and includes:
    #' - A database connection (via getConnection()
    #' - cdmDatabaseSchema (where the OMOP CDM data resides)
    #' - workDatabaseSchema (where cohort results are written)
    #' - cohortTable (destination table name)
    #' - tempEmulationSchema if needed for the database platform
    #' @param confirm Logical. If TRUE and interactive, asks for confirmation before
    #'   creating missing tables. If FALSE, missing tables are created without prompting.
    #'   In non-interactive sessions, missing tables are not created automatically.
    #' 
    #' @return Data frame with execution results including:
    #'   - cohort_id: ID of the generated cohort
    #'   - label: Label of the cohort
    #'   - cohort_type: 'circe', 'subset', 'union', or 'complement'
    #'   - depends_on: Comma-separated parent cohort IDs (empty for circe cohorts)
    #'   - execution_time_min: Time taken to generate (0 for skipped)
    #'   - status: 'Success', 'Skipped - already generated', 'Dependency skipped', or error message
    #'   - dependency_status: 'Not applicable' for circe, 'Parent changed' or 'Unchanged' for dependent
    executeCohortGeneration = function(confirm = TRUE) {

      # ==== Prep Execution Settings ===== #
      # Validate execution settings are available
      private$validateExecutionSettings()

      # Get connection
      settings <- private$.executionSettings
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)

      checkmate::assert_flag(confirm)

      # ===== Check Cohort Tables =======#
      check_tables <- self$checkCohortTables()
      n_missing <- sum(check_tables$check == "missing")
      which_missing <- which(check_tables$check == "missing")

      if (n_missing == 0) {
        cli::cli_alert_info("All Cohort Tables have already been created. Good to go!")
      } else {
        missing_tbl <- check_tables[which_missing, c("type", "name")]

        cli::cli_alert_warning("Found {n_missing} missing cohort table(s).")
        for (i in seq_len(nrow(missing_tbl))) {
          cli::cli_bullets(c("!" = "{missing_tbl$type[i]}: {missing_tbl$name[i]}"))
        }

        if (!interactive() && isTRUE(confirm)) {
          cli::cli_abort(c(
            "Required cohort tables are missing.",
            i = "Non-interactive session detected. Re-run with {.code confirm = FALSE} to create missing tables automatically."
          ))
        }

        should_prompt <- isTRUE(confirm) && interactive()
        if (should_prompt) {
          answer <- readline("Missing cohort tables detected. Create now? (yes/no): ")
          if (!identical(trimws(tolower(answer)), "yes")) {
            cli::cli_abort(c(
              "Cohort generation cancelled.",
              i = "Missing cohort tables must be created before generation can continue."
            ))
          }
        }

        for (i in which_missing) {
          row <- check_tables[i, ]
          self$createCohortTable(type = row$type, tableName = row$name)
        }

        recheck_tables <- self$checkCohortTables()
        remaining_missing <- sum(recheck_tables$check == "missing")
        if (remaining_missing > 0) {
          cli::cli_abort(c(
            "Some cohort tables are still missing after attempted creation.",
            i = "Review DB permissions/schema settings and rerun {.code $checkCohortTables()}."
          ))
        }

        cli::cli_alert_success("All required cohort tables are available.")
      }


      # Get checksum table name
      table_names <- getCohortTableNames(cohortTable = settings$cohortTable)
      checksum_table <- table_names$cohortChecksumTable

      cli::cli_rule("Generating Cohorts")
      cli::cli_alert_info("Database: {settings$databaseName}")
      cli::cli_alert_info("CDM Schema: {settings$cdmDatabaseSchema}")
      cli::cli_alert_info("Cohort Schema: {settings$workDatabaseSchema}")
      cli::cli_alert_info("Cohort Table: {settings$cohortTable}")
      cli::cli_alert_info("Generating {length(private$.manifest)} cohorts...\n")

      # ==== Check DEPENDENCY GRAPH BUILDING & INITIALIZE ===== #
      # Build dependency graph
      dependency_graph <- build_dependency_graph(dbPath = private$.dbPath)
      # Validate no circular dependencies
      validate_no_cycles(dependency_graph)
      # Get topological sort (execution order: parents before children)
      sorted_cohort_ids <- topological_sort(dependency_graph)
      cli::cli_alert_info("Execution order determined by dependencies")

      # Initialize results data frame with enhanced columns
      results_df <- data.frame(
        cohort_id = integer(),
        label = character(),
        cohort_type = character(),
        depends_on = character(),
        execution_time_min = numeric(),
        status = character(),
        dependency_status = character(),
        stringsAsFactors = FALSE
      )

      # Cache for storing hashes of each cohort (used for computing dependency hashes)
      cohort_hashes <- list()

      # Leaf cohorts whose SQL changed with no edit to their definition file --
      # the signature of a renderer upgrade. Summarized once after the loop.
      n_renderer_suspected <- 0L

      # Open SQLite connection once for dependency lookups inside the loop
      sqlite_conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(sqlite_conn), add = TRUE)
      # see if checksum table is empty
      is_checksum_empty <- is_the_checksum_empty(
        db_conn = conn,
        cohort_schema = settings$workDatabaseSchema,
        checksum_table = checksum_table
      )

      # ===== START LOOP ========= #
      # Generate each cohort in topological order
      for (idx in seq_along(sorted_cohort_ids)) {

        # grab cohorts one at a time
        cohort_id <- sorted_cohort_ids[idx]
        cohort <- self$getCohortById(cohort_id)

        if (is.null(cohort)) {
          cli::cli_alert_danger("Cohort {cohort_id} not found in manifest")
          next
        }

        cohort_label <- cohort$label
        cohort_type <- cohort$getCohortType()

        ## Phase 1: Check Skip Status

        # get skip info
        skip_info <- evaluate_cohort_skip_status(
          cohort = cohort,
          sqlite_conn = sqlite_conn,
          cohort_schema = settings$workDatabaseSchema,
          checksum_table = checksum_table,
          conn = conn,
          is_checksum_empty = is_checksum_empty,
          cohort_hashes = cohort_hashes,
          dbPath = private$.dbPath
        )
        if (isTRUE(skip_info$renderer_suspected)) {
          n_renderer_suspected <- n_renderer_suspected + 1L
        }

        # resolve if should skip
        if (skip_info$should_skip) {
          cli::cli_alert_info("Skipping cohort {cohort_id}: {cohort_label} ({cohort_type})")
          # This database's table is up to date, so the cohort is no longer
          # pending regeneration
          if (isTRUE(skip_info$is_stale)) {
            DBI::dbExecute(
              sqlite_conn,
              "UPDATE cohort_manifest SET status = 'active', updated_at = CURRENT_TIMESTAMP WHERE id = ?",
              list(cohort_id)
            )
          }
          new_row <- data.frame(
            cohort_id = cohort_id, 
            label = cohort_label, 
            cohort_type = cohort_type,
            depends_on = skip_info$depends_on_str, 
            execution_time_min = 0,
            status = "Skipped - already generated",
            dependency_status = skip_info$dependency_status,
            stringsAsFactors = FALSE
          )
          results_df <- rbind(results_df, new_row)
          dependency_hash_types <- c("subset", "union", "complement", "composite", "oprior", "tprior", "censor", "custom_derived")
          if (cohort_type %in% dependency_hash_types) {
            cohort_hashes[[as.character(cohort_id)]] <- compute_dependency_hash(
              private$.dbPath, cohort, cohort_hashes
            )
          } else {
            cohort_hashes[[as.character(cohort_id)]] <- cohort$getSqlHash()
          }
          next
        }

        ## Phase 2: Generate Single Cohort

        # Generate the cohort
        cli::cli_alert_info("Generating cohort {cohort_id}: {cohort_label} ({cohort_type})...")
        result <- generate_single_cohort(
          cohort = cohort, 
          cohort_id = cohort_id,
          db_conn = conn, 
          settings = settings,
          table_names = table_names, 
          sqlite_conn = sqlite_conn,
          is_stale = skip_info$is_stale, 
          stored_hash = skip_info$stored_hash,
          cohort_hashes = cohort_hashes, 
          dbPath = private$.dbPath
        )

        cohort_hashes <- result$cohort_hashes
        results_df <- rbind(results_df, result$result_row)
        if (grepl("^Error:", result$result_row$status)) {
          if (idx < length(sorted_cohort_ids)) {
            for (j in (idx + 1):length(sorted_cohort_ids)) {
              rem_id <- sorted_cohort_ids[j]
              rem_cohort <- self$getCohortById(rem_id)
              if (!is.null(rem_cohort)) {
                results_df <- rbind(results_df, data.frame(
                  cohort_id = rem_id, label = rem_cohort$label,
                  cohort_type = rem_cohort$getCohortType(),
                  depends_on = "", execution_time_min = NA_real_,
                  status = "Not generated", dependency_status = "Not applicable",
                  stringsAsFactors = FALSE))
              }
            }
          }
          cli::cli_alert_danger(
            "Cohort generation failed at cohort {cohort_id}: {cohort_label}"
          )
          cli::cli_alert_danger(
            "Error: {sub('^Error:\\s*', '', result$result_row$status)}"
          )
          cli::cli_alert_warning("Remaining cohorts were not generated.")
          break
        }
      }
      # Step 3: report result
      # Explain a mass rebuild before reporting it. Regenerating every cohort
      # with no definition file edited is correct when the renderer changed --
      # the SQL really is different -- but it is indistinguishable from
      # corruption unless picard says so, and the analyst's first move is
      # otherwise to search git for a diff that does not exist.
      if (n_renderer_suspected > 0) {
        cli::cli_alert_info(c(
          "{n_renderer_suspected} cohort{?s} regenerated with no change to {?its/their} definition file."
        ))
        cli::cli_bullets(c(
          i = "The rendered SQL changed, which usually means the renderer was upgraded.",
          i = "Now: {.val {.getRendererVersions()}}."
        ))
      }

      res <- report_cohort_results(results_df)
      print(res)
      return(invisible(res))
        
    },

    #' @description Retrieve cohort counts from the database
    #'
    #' Retrieves entry and subject counts for registered cohorts from the cohort table in the target database.
    #' Can retrieve counts for all active/stale manifest cohorts or a specific subset. Enriches the results with metadata
    #' (label and tags) from the CohortDef objects in the manifest.
    #'
    #' @param cohortIds Integer vector. Optional. Specific registered cohort IDs to retrieve counts for.
    #'   If NULL (default), returns counts for all active/stale cohorts in the manifest.
    #'
    #' @return Data frame with columns:
    #'   - cohort_id: The cohort definition ID
    #'   - label: The cohort label from the CohortDef object
    #'   - tags: The cohort tags formatted as a string
    #'   - cohort_entries: Total number of cohort records
    #'   - cohort_subjects: Number of distinct subjects in the cohort
    #'
    retrieveCohortCounts = function(cohortIds = NULL) {
      # Validate execution settings are available
      private$validateExecutionSettings()

      # Get connection
      settings <- private$.executionSettings
      did_connect <- FALSE
      conn <- settings$getConnection()
      if (is.null(conn)) {
        settings$connect()
        conn <- settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          settings$disconnect()
        }
      }, add = TRUE)

      # Get execution parameters
      cohort_schema <- settings$workDatabaseSchema
      if (is.null(cohort_schema) || is.na(cohort_schema)) {
        stop("workDatabaseSchema must be set in execution settings")
      }

      cohort_table <- settings$cohortTable
      if (is.null(cohort_table) || is.na(cohort_table)) {
        stop("cohortTable must be set in execution settings")
      }

      dbms <- settings$getDbms()

      manifest_ids <- as.integer(
        self$tabulateManifest(filter = "active", tags_format = "json")$id
      )
      if (is.null(cohortIds)) {
        cohortIds <- manifest_ids
      } else {
        checkmate::assert_integerish(cohortIds)
        cohortIds <- intersect(as.integer(cohortIds), manifest_ids)
      }

      if (length(cohortIds) == 0) {
        return(data.frame(
          cohort_id = integer(),
          label = character(),
          tags = character(),
          cohort_entries = integer(),
          cohort_subjects = integer(),
          stringsAsFactors = FALSE
        ))
      }

      # Build SQL query
      cohort_ids_str <- paste0(cohortIds, collapse = ", ")
      where_clause <- paste0("\n        WHERE cohort_definition_id IN (", cohort_ids_str, ")")
      cli::cli_alert_info("Retrieving counts for {length(cohortIds)} registered cohort(s) in {cohort_table}")

      sql <- paste0(
        "SELECT
          cohort_definition_id AS cohort_id,
          COUNT(*) AS cohort_entries,
          COUNT(DISTINCT subject_id) AS cohort_subjects
        FROM ", cohort_schema, ".", cohort_table, where_clause, "
        GROUP BY cohort_definition_id
        ORDER BY cohort_definition_id"
      )

      # Execute query
      tryCatch({
        results <- DatabaseConnector::querySql(conn, sql)
        
        # Convert column names to lowercase for consistency
        colnames(results) <- tolower(colnames(results))
        
        # Ensure proper data types
        results$cohort_id <- as.integer(results$cohort_id)
        results$cohort_entries <- as.integer(results$cohort_entries)
        results$cohort_subjects <- as.integer(results$cohort_subjects)

        results <- results |>
          dplyr::filter(.data$cohort_id %in% cohortIds)
        
        # Initialize columns for metadata
        results$label <- character(nrow(results))
        results$tags <- character(nrow(results))
        
        # Join metadata from CohortDef objects
        for (i in seq_len(nrow(results))) {
          cohort_id <- results$cohort_id[i]
          cohort <- self$getCohortById(cohort_id)
          if (!is.null(cohort)) {
            results$label[i] <- cohort$label
            results$tags[i] <- cohort$formatTagsAsString()
          }
        }
        
        # Reorder columns: cohort_id, label, tags, cohort_entries, cohort_subjects
        results <- results[, c("cohort_id", "label", "tags", "cohort_entries", "cohort_subjects")]
        
        return(results)
      }, error = function(e) {
        cli::cli_alert_danger("Failed to retrieve cohort counts: {e$message}")
        return(NULL)
      })
    },

    #' @description Validate manifest and return status of all cohorts
    #'
    #' @return A tibble with columns: id, label, status (active/missing/deleted), deleted_at, file_exists
    validateManifest = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))
      
      # Get all cohorts from database (including deleted ones)
      db_records <- tryCatch({
        DBI::dbGetQuery(
          conn,
          "SELECT id, label, file_path, status, deleted_at FROM cohort_manifest ORDER BY id"
        )
      }, error = function(e) {
        cli::cli_alert_danger("Failed to query manifest: {e$message}")
        return(data.frame())
      })
      
      if (nrow(db_records) == 0) {
        return(tibble::tibble(id = integer(), label = character(), status = character(), 
                              deleted_at = character(), file_exists = logical()))
      }
      
      # Add file_exists column (resolve stored paths before checking disk)
      db_records$file_exists <- sapply(
        db_records$file_path,
        function(p) file.exists(private$resolve_path(p))
      )
      
      # Convert to tibble and select columns
      result <- tibble::tibble(
        id = db_records$id,
        label = db_records$label,
        status = db_records$status,
        deleted_at = db_records$deleted_at,
        file_exists = db_records$file_exists
      )
      
      return(result)
    },

    #' @description Get summary status of manifest
    #'
    #' @return List with elements: active_count (registered cohorts, including
    #'   stale ones), stale_count, missing_count, deleted_count, next_available_id
    getManifestStatus = function() {
      status_df <- self$validateManifest()

      if (nrow(status_df) == 0) {
        return(list(
          active_count = 0L,
          stale_count = 0L,
          missing_count = 0L,
          deleted_count = 0L,
          next_available_id = 1L
        ))
      }
      
      # 'stale' rows are registered cohorts pending regeneration — count them
      # as active, and report them separately
      registered <- status_df$status %in% c("active", "stale")
      active_count <- sum(registered, na.rm = TRUE)
      stale_count <- sum(status_df$status == "stale", na.rm = TRUE)
      missing_count <- sum(registered & !status_df$file_exists, na.rm = TRUE)
      deleted_count <- sum(status_df$status == "deleted", na.rm = TRUE)
      next_id <- max(status_df$id, na.rm = TRUE) + 1L

      return(list(
        active_count = active_count,
        stale_count = stale_count,
        missing_count = missing_count,
        deleted_count = deleted_count,
        next_available_id = next_id
      ))
    },

    #' @description Delete a cohort from manifest and file system
    #'
    #' Marks a cohort as deleted in the manifest and removes its file from the file 
    #' system (json/ or sql/ directory). The SQLite record is preserved with 
    #' status='deleted' for audit trail purposes.
    #' 
    #' When a manifest is loaded, only active cohorts are loaded into memory.
    #' This enforces strict 1:1 correspondence between active manifest entries
    #' and files on disk.
    #'
    #' @param id Integer. The cohort ID to delete.
    #' @param confirm Logical. If FALSE (default), prompts for interactive confirmation.
    #'   Pass TRUE to skip the prompt (suitable for scripts).
    #' @param dropFromDBMS Logical. If TRUE, also deletes the cohort from the DBMS
    #'   cohort table and checksum table. Requires `executionSettings` to be set.
    #'   Default: FALSE (filesystem/manifest cleanup only).
    #' @param cascade Logical. If FALSE (default), deletion is refused when the
    #'   cohort has derived dependents (deleting it would orphan them and break
    #'   cohort generation). If TRUE, all transitive dependents are deleted too,
    #'   deepest-first. Default: FALSE (fail-safe).
    #'
    #' @return Invisible NULL.
    deleteCohort = function(id, confirm = FALSE, dropFromDBMS = FALSE, cascade = FALSE) {
      checkmate::assert_int(id)
      checkmate::assert_flag(confirm)
      checkmate::assert_flag(dropFromDBMS)
      checkmate::assert_flag(cascade)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Retrieve cohort record
      cohort_row <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, file_path FROM cohort_manifest WHERE id = ?",
        list(id)
      )

      if (nrow(cohort_row) == 0) {
        cli::cli_alert_danger("Cohort {id} not found in manifest")
        return(invisible(NULL))
      }

      label <- cohort_row$label[1]

      # Guard: refuse to orphan derived dependents unless cascading
      dependents <- findTransitiveDependents(private$.dbPath, id, conn = conn)
      if (length(dependents) > 0) {
        placeholders <- paste(rep("?", length(dependents)), collapse = ", ")
        dep_rows <- DBI::dbGetQuery(
          conn,
          paste0("SELECT id, label FROM cohort_manifest WHERE id IN (", placeholders, ")"),
          as.list(dependents)
        )
        if (!cascade) {
          cli::cli_abort(c(
            "Cohort {id} ({label}) has {length(dependents)} derived dependent(s): {paste0('[', dep_rows$id, '] ', dep_rows$label, collapse = ', ')}.",
            i = "Deleting it would orphan them and break cohort generation.",
            i = "Re-run with {.code cascade = TRUE} to delete the dependents too, or delete the dependents first."
          ))
        }
      }

       # Validate DBMS requirements if requested
      if (dropFromDBMS && is.null(private$.executionSettings)) {
        cli::cli_abort(c(
          "dropFromDBMS = TRUE requires executionSettings.",
          i = "Call {.code $setExecutionSettings()} first."
        ))
      }

       # Build confirmation message
      if (dropFromDBMS) {
        extra_msg <- " and DBMS tables"
      }  else {
        extra_msg <- ""
      }

      cascade_msg <- if (length(dependents) > 0) {
        " and {length(dependents)} dependent cohort(s)"
      } else {
        ""
      }

      # Request confirmation if not already confirmed
      if (!confirm) {
        cli::cli_alert_warning(paste0(
          "This will permanently delete cohort {id} ({label})", cascade_msg,
          " from the manifest and file system{extra_msg}."
        ))
        response <- readline("Type 'yes' to confirm: ")
        if (!grepl("^yes$", trimws(tolower(response)))) {
          cli::cli_alert_info("Cancelled.")
          return(invisible(NULL))
        }
      }

      # Delete dependents deepest-first, then the target cohort itself
      ids_to_delete <- c(rev(dependents), id)

      for (del_id in ids_to_delete) {
        del_row <- DBI::dbGetQuery(
          conn,
          "SELECT label, file_path FROM cohort_manifest WHERE id = ?",
          list(del_id)
        )
        del_label <- del_row$label[1]
        file_path <- del_row$file_path[1]
        has_path <- !is.na(file_path) && nchar(trimws(file_path)) > 0
        resolved_path <- if (has_path) private$resolve_path(file_path) else NA_character_

        # Delete file from disk if it exists and path is not empty
        if (has_path && file.exists(resolved_path)) {
          tryCatch({
            unlink(resolved_path)
            cli::cli_alert_success("Deleted file: {file_path}")
          }, error = function(e) {
            cli::cli_alert_warning("Could not delete file {file_path}: {e$message}")
          })
        } else if (!has_path) {
          # Derived cohorts or special cases with no file_path
          cli::cli_alert_info("No file to delete for cohort {del_id} (derived or special cohort)")
        } else {
          cli::cli_alert_warning("File not found on disk: {file_path} (manifest will be cleaned)")
        }

        # Mark as deleted in SQLite (soft delete with audit trail)
        tryCatch({
          DBI::dbExecute(
            conn,
            "UPDATE cohort_manifest SET status = 'deleted', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(del_id)
          )
        }, error = function(e) {
          cli::cli_alert_danger("Failed to mark cohort {del_id} as deleted: {e$message}")
        })
      }

    # Remove from DBMS cohort table and checksum table if requested
      if (dropFromDBMS) {
        settings    <- private$.executionSettings
        conn_db     <- settings$getConnection()
        if (is.null(conn_db)) {
          settings$connect()
          conn_db <- settings$getConnection()
        }
        on.exit(settings$disconnect(), add = TRUE)

        cohort_schema  <- settings$workDatabaseSchema
        cohort_table   <- settings$cohortTable
        checksum_table <- getCohortTableNames(cohortTable = cohort_table)$cohortChecksumTable
        dbms           <- settings$getDbms()

        for (del_id in ids_to_delete) {
          tryCatch({
            del_sql <- SqlRender::translate(
              SqlRender::render(
                "DELETE FROM @schema.@table WHERE cohort_definition_id = @id;",
                schema = cohort_schema, table = cohort_table, id = del_id
              ),
              targetDialect = dbms
            )
            DatabaseConnector::executeSql(conn_db, del_sql, progressBar = FALSE, reportOverallTime = FALSE)
            cli::cli_alert_success("Removed cohort {del_id} from {cohort_schema}.{cohort_table}")
          }, error = function(e) {
            cli::cli_alert_warning("Could not remove from cohort table: {e$message}")
          })

          tryCatch({
            chk_sql <- SqlRender::translate(
              SqlRender::render(
                "DELETE FROM @schema.@table WHERE cohort_definition_id = @id;",
                schema = cohort_schema, table = checksum_table, id = del_id
              ),
              targetDialect = dbms
            )
            DatabaseConnector::executeSql(conn_db, chk_sql, progressBar = FALSE, reportOverallTime = FALSE)
            cli::cli_alert_success("Removed cohort {del_id} from {cohort_schema}.{checksum_table}")
          }, error = function(e) {
            cli::cli_alert_warning("Could not remove from checksum table: {e$message}")
          })
        }
      }

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      cli::cli_alert_success(paste0(
        "Marked cohort {id}: {label}", cascade_msg,
        " as deleted (file removed from disk{extra_msg})"
      ))
      invisible(NULL)
    },

    #' @description Clean up missing cohorts from manifest
    #'
    #' @param keep_trace Logical. If TRUE, marks missing as deleted with timestamp (soft delete).
    #'   If FALSE, permanently removes from database (hard delete). Defaults to TRUE.
    #'
    #' @description Build a cohort of outcome events with prior target exposure
    #'
    #' Creates a derived cohort based on the temporal relationship between an
    #' outcome cohort and a target (exposure) cohort. Filters outcome events that
    #' have (or lack) a prior target event, optionally within a time window.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{outcomeCohortEntry}/\code{targetCohortEntry}
    #' - Backward compatible: provide \code{outcomeCohortId}/\code{targetCohortId}
    #' - Exactly one route per role must be provided; both/neither is an error.
    #'
    #' @param label Character. Display name (e.g., "GI Bleed - Prior NSAID").
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param outcomeCohortId Integer. Legacy ID route for the outcome cohort definition ID
    #'   (e.g., GI bleed).
    #' @param targetCohortId Integer. Legacy ID route for the target cohort definition ID
    #'   (e.g., NSAID use).
    #' @param outcomeCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the outcome cohort.
    #' @param targetCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the target cohort.
    #' @param mode Character. One of 'prior' or 'no_prior':
    #'   - 'prior': Retain outcome events where a prior target event exists.
    #'   - 'no_prior': Retain outcome events where no prior target event exists.
    #'   Default: 'prior'.
    #' @param priorTimeWindowDays Integer or NULL. If provided (e.g., 365), only
    #'   consider target events within this many days before the outcome start.
    #'   NULL or 0 means all time. Default: NULL.
    #' @param subsetLimit Character. One of 'First', 'Last', or 'All'. Controls
    #'   which prior target event anchors the match when multiple exist:
    #'   - 'First': Keep the earliest prior target event (default).
    #'   - 'Last': Keep the most recent prior target event.
    #'   - 'All': Keep all prior target events (one output row per pair).
    #'   Default: 'First'.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildOPriorT = function(
      label,
      category,
      tags = list(),
      outcomeCohortId = NULL,
      targetCohortId = NULL,
      mode = "prior",
      priorTimeWindowDays = NULL,
      subsetLimit = "First",
      outcomeCohortEntry = NULL,
      targetCohortEntry = NULL,
      stopIfExists = TRUE
    ) {
      outcome_use_id <- !is.null(outcomeCohortId)
      outcome_use_entry <- !is.null(outcomeCohortEntry)
      target_use_id <- !is.null(targetCohortId)
      target_use_entry <- !is.null(targetCohortEntry)
      outcomeCohortName <- NA_character_
      targetCohortName <- NA_character_

      if (outcome_use_id && outcome_use_entry) {
        cli::cli_abort("Provide either {.arg outcomeCohortId} or {.arg outcomeCohortEntry}, not both.")
      }

      if (!outcome_use_id && !outcome_use_entry) {
        cli::cli_abort("Provide one of {.arg outcomeCohortId} or {.arg outcomeCohortEntry}.")
      }

      if (target_use_id && target_use_entry) {
        cli::cli_abort("Provide either {.arg targetCohortId} or {.arg targetCohortEntry}, not both.")
      }

      if (!target_use_id && !target_use_entry) {
        cli::cli_abort("Provide one of {.arg targetCohortId} or {.arg targetCohortEntry}.")
      }

      if (outcome_use_entry) {
        if ("label" %in% names(outcomeCohortEntry) && nrow(outcomeCohortEntry) == 1) {
          outcomeCohortName <- as.character(outcomeCohortEntry$label[1])
        }

        outcomeCohortId <- private$resolve_single_entry_id(
          entry = outcomeCohortEntry,
          arg_name = "outcomeCohortEntry"
        )
      }

      if (target_use_entry) {
        if ("label" %in% names(targetCohortEntry) && nrow(targetCohortEntry) == 1) {
          targetCohortName <- as.character(targetCohortEntry$label[1])
        }

        targetCohortId <- private$resolve_single_entry_id(
          entry = targetCohortEntry,
          arg_name = "targetCohortEntry"
        )
      }

      if ((outcome_use_id || target_use_id) && !isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg outcomeCohortId}/{.arg targetCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg outcomeCohortEntry}/{.arg targetCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(outcomeCohortName) || is.na(outcomeCohortName) || !nzchar(outcomeCohortName)) {
        outcomeCohortName <- as.character(glue::glue("cohort_{outcomeCohortId}"))
      }

      if (is.null(targetCohortName) || is.na(targetCohortName) || !nzchar(targetCohortName)) {
        targetCohortName <- as.character(glue::glue("cohort_{targetCohortId}"))
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_int(outcomeCohortId)
      checkmate::assert_int(targetCohortId)
      checkmate::assert_choice(mode, choices = c("prior", "no_prior"))
      checkmate::assert_integerish(priorTimeWindowDays, len = 1, null.ok = TRUE)
      checkmate::assert_choice(subsetLimit, choices = c("First", "Last", "All"))

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, c(outcomeCohortId, targetCohortId), cohort_type = "oprior")
      private$validate_parent_cohorts_exist(c(outcomeCohortId, targetCohortId))

      dependency_rule <- list(
        outcomeCohortId = as.integer(outcomeCohortId),
        targetCohortId = as.integer(targetCohortId),
        mode = mode,
        priorTimeWindowDays = if (!is.null(priorTimeWindowDays)) as.integer(priorTimeWindowDays) else NULL,
        subsetLimit = subsetLimit
      )

      derived_dir <- make_derived_folder(private$.manifestDir)
      sql_path <- write_derived_template(derived_dir, label, "createOPriorT.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        outcome_cohort_id = outcomeCohortId,
        outcome_cohort_name = outcomeCohortName,
        target_cohort_id = targetCohortId,
        target_cohort_name = targetCohortName,
        mode = mode,
        use_prior_time_window = !is.null(priorTimeWindowDays),
        prior_time_window_days = if (is.null(priorTimeWindowDays)) 0L else as.integer(priorTimeWindowDays),
        subset_limit = subsetLimit
      )

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "oprior",
        depends_on = as.integer(c(outcomeCohortId, targetCohortId)),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built O-prior-T cohort {cohort_id}: {label} ({mode})")
      invisible(cohort_id)
    },

    #' @description Build a cohort of target events with prior outcome occurrence
    #'
    #' Creates a derived cohort based on the temporal relationship between a
    #' target (exposure) cohort and an outcome cohort. Filters target events that
    #' have (or lack) a prior outcome event, optionally within a time window.
    #'
    #' This is the reverse direction of \code{buildOPriorT()}: instead of
    #' filtering outcome by prior target, filter target by prior outcome.
    #'
    #' Input route policy:
    #' - Preferred: provide \code{targetCohortEntry}/\code{outcomeCohortEntry}
    #' - Backward compatible: provide \code{targetCohortId}/\code{outcomeCohortId}
    #' - Exactly one route per role must be provided; both/neither is an error.
    #'
    #' @param label Character. Display name (e.g., "NSAID - Prior GI Bleed").
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param targetCohortId Integer. Legacy ID route for the target cohort definition ID
    #'   (e.g., NSAID use).
    #' @param outcomeCohortId Integer. Legacy ID route for the outcome cohort definition ID
    #'   (e.g., GI bleed).
    #' @param targetCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the target cohort.
    #' @param outcomeCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the outcome cohort.
    #' @param mode Character. One of 'prior' or 'no_prior':
    #'   - 'prior': Retain target events where a prior outcome exists.
    #'   - 'no_prior': Retain target events where no prior outcome exists.
    #'   Default: 'prior'.
    #' @param priorTimeWindowDays Integer or NULL. If provided (e.g., 365), only
    #'   consider outcome events within this many days before the target start.
    #'   NULL or 0 means all time. Default: NULL.
    #' @param subsetLimit Character. One of 'First', 'Last', or 'All'. Controls
    #'   which prior outcome event anchors the match when multiple exist:
    #'   - 'First': Keep the earliest prior outcome event (default).
    #'   - 'Last': Keep the most recent prior outcome event.
    #'   - 'All': Keep all prior outcome events (one output row per pair).
    #'   Default: 'First'.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildTPriorO = function(
      label,
      category,
      tags = list(),
      targetCohortId = NULL,
      outcomeCohortId = NULL,
      mode = "prior",
      priorTimeWindowDays = NULL,
      subsetLimit = "First",
      targetCohortEntry = NULL,
      outcomeCohortEntry = NULL,
      stopIfExists = TRUE
    ) {
      target_use_id <- !is.null(targetCohortId)
      target_use_entry <- !is.null(targetCohortEntry)
      outcome_use_id <- !is.null(outcomeCohortId)
      outcome_use_entry <- !is.null(outcomeCohortEntry)
      targetCohortName <- NA_character_
      outcomeCohortName <- NA_character_

      if (target_use_id && target_use_entry) {
        cli::cli_abort("Provide either {.arg targetCohortId} or {.arg targetCohortEntry}, not both.")
      }

      if (!target_use_id && !target_use_entry) {
        cli::cli_abort("Provide one of {.arg targetCohortId} or {.arg targetCohortEntry}.")
      }

      if (outcome_use_id && outcome_use_entry) {
        cli::cli_abort("Provide either {.arg outcomeCohortId} or {.arg outcomeCohortEntry}, not both.")
      }

      if (!outcome_use_id && !outcome_use_entry) {
        cli::cli_abort("Provide one of {.arg outcomeCohortId} or {.arg outcomeCohortEntry}.")
      }

      if (target_use_entry) {
        if ("label" %in% names(targetCohortEntry) && nrow(targetCohortEntry) == 1) {
          targetCohortName <- as.character(targetCohortEntry$label[1])
        }

        targetCohortId <- private$resolve_single_entry_id(
          entry = targetCohortEntry,
          arg_name = "targetCohortEntry"
        )
      }

      if (outcome_use_entry) {
        if ("label" %in% names(outcomeCohortEntry) && nrow(outcomeCohortEntry) == 1) {
          outcomeCohortName <- as.character(outcomeCohortEntry$label[1])
        }

        outcomeCohortId <- private$resolve_single_entry_id(
          entry = outcomeCohortEntry,
          arg_name = "outcomeCohortEntry"
        )
      }

      if ((target_use_id || outcome_use_id) && !isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg targetCohortId}/{.arg outcomeCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg targetCohortEntry}/{.arg outcomeCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(targetCohortName) || is.na(targetCohortName) || !nzchar(targetCohortName)) {
        targetCohortName <- as.character(glue::glue("cohort_{targetCohortId}"))
      }

      if (is.null(outcomeCohortName) || is.na(outcomeCohortName) || !nzchar(outcomeCohortName)) {
        outcomeCohortName <- as.character(glue::glue("cohort_{outcomeCohortId}"))
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_int(targetCohortId)
      checkmate::assert_int(outcomeCohortId)
      checkmate::assert_choice(mode, choices = c("prior", "no_prior"))
      checkmate::assert_integerish(priorTimeWindowDays, len = 1, null.ok = TRUE)
      checkmate::assert_choice(subsetLimit, choices = c("First", "Last", "All"))

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, c(targetCohortId, outcomeCohortId), cohort_type = "tprior")
      private$validate_parent_cohorts_exist(c(targetCohortId, outcomeCohortId))

      dependency_rule <- list(
        targetCohortId = as.integer(targetCohortId),
        outcomeCohortId = as.integer(outcomeCohortId),
        mode = mode,
        priorTimeWindowDays = if (!is.null(priorTimeWindowDays)) as.integer(priorTimeWindowDays) else NULL,
        subsetLimit = subsetLimit
      )

      derived_dir <- make_derived_folder(private$.manifestDir)
      sql_path <- write_derived_template(derived_dir, label, "createTPriorO.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        target_cohort_id = targetCohortId,
        target_cohort_name = targetCohortName,
        outcome_cohort_id = outcomeCohortId,
        outcome_cohort_name = outcomeCohortName,
        mode = mode,
        use_prior_time_window = !is.null(priorTimeWindowDays),
        prior_time_window_days = if (is.null(priorTimeWindowDays)) 0L else as.integer(priorTimeWindowDays),
        subset_limit = subsetLimit
      )

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "tprior",
        depends_on = as.integer(c(targetCohortId, outcomeCohortId)),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built T-prior-O cohort {cohort_id}: {label} ({mode})")
      invisible(cohort_id)
    },

    #' @description Censor a target cohort based on a censoring event
    #'
    #' Truncates the cohort_end_date of each target cohort record to the earliest
    #' censoring event that occurs between the cohort_start_date and cohort_end_date.
    #' If no censoring event occurs, the original cohort_end_date is preserved.
    #'
    #' Typical use cases:
    #' - Censor a drug exposure cohort at the date of death
    #' - Censor a disease cohort at the date of disease exacerbation
    #' - Censor a treatment cohort at the date of a procedure (e.g., surgery)
    #'
    #' Input route policy:
    #' - Preferred: provide \code{targetCohortEntry}/\code{censorCohortEntry}
    #' - Backward compatible: provide \code{targetCohortId}/\code{censorCohortId}
    #' - Exactly one route per role must be provided; both/neither is an error.
    #'
    #' @param label Character. Display name (e.g., "NSAID Use - Censored at Death").
    #' @param category Character. Required classification.
    #' @param tags Named list. Optional metadata tags.
    #' @param targetCohortId Integer. Legacy ID route for the cohort definition ID to censor.
    #' @param censorCohortId Integer. Legacy ID route for the cohort definition ID for the censoring event.
    #' @param targetCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the target cohort.
    #' @param censorCohortEntry Data frame/tibble with one row and an \code{id} column.
    #'   Preferred route using manifest query results for the censor cohort.
    #'
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active or stale cohort with this label is already registered. If FALSE,
    #'   updates the registered derived cohort in place (same ID and file path):
    #'   the SQL is re-rendered, parents and build parameters are replaced, the
    #'   cohort is marked 'stale' for regeneration (and its own dependents with it)
    #'   only when the definition actually changed — re-running with unchanged
    #'   inputs is a no-op. Default: TRUE (fail-safe).
    #' @return Invisible integer. The assigned cohort ID.
    buildCensorCohort = function(
      label,
      category,
      tags = list(),
      targetCohortId = NULL,
      censorCohortId = NULL,
      targetCohortEntry = NULL,
      censorCohortEntry = NULL,
      stopIfExists = TRUE
    ) {
      target_use_id <- !is.null(targetCohortId)
      target_use_entry <- !is.null(targetCohortEntry)
      censor_use_id <- !is.null(censorCohortId)
      censor_use_entry <- !is.null(censorCohortEntry)
      targetCohortName <- NA_character_
      censorCohortName <- NA_character_

      if (target_use_id && target_use_entry) {
        cli::cli_abort("Provide either {.arg targetCohortId} or {.arg targetCohortEntry}, not both.")
      }

      if (!target_use_id && !target_use_entry) {
        cli::cli_abort("Provide one of {.arg targetCohortId} or {.arg targetCohortEntry}.")
      }

      if (censor_use_id && censor_use_entry) {
        cli::cli_abort("Provide either {.arg censorCohortId} or {.arg censorCohortEntry}, not both.")
      }

      if (!censor_use_id && !censor_use_entry) {
        cli::cli_abort("Provide one of {.arg censorCohortId} or {.arg censorCohortEntry}.")
      }

      if (target_use_entry) {
        if ("label" %in% names(targetCohortEntry) && nrow(targetCohortEntry) == 1) {
          targetCohortName <- as.character(targetCohortEntry$label[1])
        }

        targetCohortId <- private$resolve_single_entry_id(
          entry = targetCohortEntry,
          arg_name = "targetCohortEntry"
        )
      }

      if (censor_use_entry) {
        if ("label" %in% names(censorCohortEntry) && nrow(censorCohortEntry) == 1) {
          censorCohortName <- as.character(censorCohortEntry$label[1])
        }

        censorCohortId <- private$resolve_single_entry_id(
          entry = censorCohortEntry,
          arg_name = "censorCohortEntry"
        )
      }

      if ((target_use_id || censor_use_id) && !isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg targetCohortId}/{.arg censorCohortId} is supported for backward compatibility.",
          i = "Prefer {.arg targetCohortEntry}/{.arg censorCohortEntry} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      if (is.null(targetCohortName) || is.na(targetCohortName) || !nzchar(targetCohortName)) {
        targetCohortName <- as.character(glue::glue("cohort_{targetCohortId}"))
      }

      if (is.null(censorCohortName) || is.na(censorCohortName) || !nzchar(censorCohortName)) {
        censorCohortName <- as.character(glue::glue("cohort_{censorCohortId}"))
      }

      checkmate::assert_string(label, min.chars = 1)
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_int(targetCohortId)
      checkmate::assert_int(censorCohortId)

      checkmate::assert_flag(stopIfExists)
      existing_id <- private$resolve_derived_upsert(label, stopIfExists, c(targetCohortId, censorCohortId), cohort_type = "censor")
      private$validate_parent_cohorts_exist(c(targetCohortId, censorCohortId))

      dependency_rule <- list(
        targetCohortId = as.integer(targetCohortId),
        censorCohortId = as.integer(censorCohortId)
      )
      # make and check derived folder
      derived_dir <- make_derived_folder(private$.manifestDir)

      # make rendered sql
      sql_path <- write_derived_template (
        derived_dir = derived_dir,
        label = label,
        template_name = "createCensorCohort.sql",
        output_path = private$destination_for(label, "derived", existing_id)$path,
        target_cohort_id = targetCohortId,
        target_cohort_name = targetCohortName,
        censor_cohort_id = censorCohortId,
        censor_cohort_name = censorCohortName
      )

      cohort_id <- private$upsert_derived_cohort(
        existingId = existing_id,
        label = label,
        category = category,
        tags = tags,
        file_path = private$to_manifest_path(sql_path),
        cohort_type = "censor",
        depends_on = as.integer(c(targetCohortId, censorCohortId)),
        dependency_rule = dependency_rule
      )

      cli::cli_alert_success("Built censor cohort {cohort_id}: {label}")
      invisible(cohort_id)
    },
    #' @description Delete definition files that have no manifest row
    #'
    #' @details
    #' The mirror of \code{cleanupMissing()}: that repairs rows with no file,
    #' this removes files with no row.
    #'
    #' \code{syncManifest()} reports unregistered files but does not delete
    #' them, because a file with no row is inert -- nothing hashes, generates or
    #' exports it -- so the 1 row = 1 file invariant does not need enforcing by
    #' destruction. Deletion is therefore something you call, not something a
    #' load does on your behalf.
    #'
    #' Only the top level of \code{json/}, \code{sql/} and \code{derived/} is
    #' considered. Registered definitions are always written flat into those
    #' folders, so anything nested is builder support material and out of scope.
    #'
    #' @param confirm Logical. If FALSE (default) the files to be deleted are
    #'   listed and confirmation is requested. Pass TRUE to skip the prompt in
    #'   automation.
    #'
    #' @return Invisible character vector of the paths removed.
    cleanupOrphans = function(confirm = FALSE) {
      checkmate::assert_flag(confirm)

      orphaned_files <- private$find_orphan_files()

      if (length(orphaned_files) == 0) {
        cli::cli_alert_success("No unregistered files to clean up")
        return(invisible(character(0)))
      }

      if (!confirm) {
        cli::cli_alert_warning(
          "This will permanently delete {length(orphaned_files)} unregistered file(s):"
        )
        for (f in orphaned_files) {
          cli::cli_bullets(c("!" = "{fs::path_rel(f, start = private$.projectRoot)}"))
        }
        response <- readline("Type 'yes' to confirm: ")
        if (!grepl("^yes$", trimws(tolower(response)))) {
          cli::cli_alert_info("Cancelled -- nothing was deleted")
          return(invisible(character(0)))
        }
      }

      removal <- private$remove_orphan_files(orphaned_files)

      cli::cli_alert_success("Removed {length(removal$paths)} unregistered file(s)")
      return(invisible(removal$paths))
    },

    #' @description clean up missing files from manifest
    #' @param keep_trace Logical. soft delete with trace
    #' @return Invisibly returns NULL. Displays summary of cleanup actions.
    cleanupMissing = function(keep_trace = TRUE) {
      status_df <- self$validateManifest()
      
      # Find missing registered cohorts (file doesn't exist but the cohort is
      # still registered — 'stale' rows count, they are not deleted)
      missing_mask <- status_df$status %in% c("active", "stale") & !status_df$file_exists
      missing_cohorts <- status_df[missing_mask, ]
      
      if (nrow(missing_cohorts) == 0) {
        cli::cli_alert_success("No missing cohorts to clean up")
        return(invisible(NULL))
      }
      
      cli::cli_rule("Cleaning Up Missing Cohorts")
      cli::cli_alert_info("Found {nrow(missing_cohorts)} missing cohort file(s)")
      
      for (i in seq_len(nrow(missing_cohorts))) {
        cohort_id <- missing_cohorts$id[i]
        label <- missing_cohorts$label[i]
        
        if (keep_trace) {
          self$deleteCohort(as.integer(cohort_id), confirm = TRUE)
        } else {
          self$removeCohort(cohort_id, deleteFile = FALSE, confirm = TRUE)
        }
      }
      
      cleanup_method <- ifelse(keep_trace, "soft deleted (with trace)", "hard deleted (permanently)")
      cli::cli_alert_success("Cleanup complete: {nrow(missing_cohorts)} cohort(s) {cleanup_method}")
      
      invisible(NULL)
    }
  )
)
