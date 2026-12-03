#' ConceptSetManifest R6 Class
#'
#' An R6 class that manages a collection of ConceptSetDef objects and maintains
#' metadata in a SQLite database.
#'
#' @details
#' The ConceptSetManifest class manages multiple concept set definitions and stores their
#' metadata in a SQLite database located at inputs/conceptSets/conceptSetManifest.sqlite.
#' Each ConceptSetDef is assigned a sequential ID based on its position in the manifest.
#'
#' @param dbPath Character. Path to the SQLite database file. Defaults to
#'   \code{"inputs/conceptSets/conceptSetManifest.sqlite"}.
#'
#' @export
ConceptSetManifest <- R6::R6Class(
  classname = "ConceptSetManifest",
  private = list(
    .manifest = NULL,
    .dbPath = NULL,
    .projectRoot = NULL,
    .manifestDir = NULL,
    .executionSettings = NULL,
    .atlasConnection = NULL,

    # Initialize the SQLite database schema (creates if needed, migrates if upgrading)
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
        table = "concept_set_manifest",
        checkTable = FALSE
      )

      conn <- DBI::dbConnect(RSQLite::SQLite(), private$.dbPath)

      return(conn)
    },

    init_manifest = function(dbPath) {
      # Create directory if it doesn't exist
      dbDir <- dirname(dbPath)
      if (!dir.exists(dbDir)) {
        dir.create(dbDir, recursive = TRUE, showWarnings = FALSE)
      }

      conn <- DBI::dbConnect(RSQLite::SQLite(), dbPath)
      on.exit(DBI::dbDisconnect(conn))

      manifest_create_table(conn, "concept_set_manifest")
      manifest_migrate_schema(conn, "concept_set_manifest")

      # Create unique indexes scoped to registered records. Do for file_path
      # and label; the statuses come from manifest_registered_statuses().
      manifest_ensure_index(
        conn = conn,
        table = "concept_set_manifest",
        indexName = "idx_label_active",
        column = "label"
      )
      manifest_ensure_index(
        conn = conn,
        table = "concept_set_manifest",
        indexName = "idx_filepath_active",
        column = "file_path"
      )
    },

    # Load active concept sets from SQLite into the in-memory manifest list
    load_manifest_from_db = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      db_records <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, category, tags, file_path, hash FROM concept_set_manifest WHERE status = 'active' ORDER BY id"
      )

      private$.manifest <- list()

      if (nrow(db_records) == 0) {
        return(invisible(NULL))
      }

      for (i in seq_len(nrow(db_records))) {
        rec <- db_records[i, ]
        file_path <- resolve_stored_path(stored_path = rec$file_path, project_root = private$.projectRoot)

        if (!file.exists(file_path)) {
          cli::cli_alert_warning("Concept set file missing, skipping: {rec$label} ({rec$file_path})")
          next
        }

        tryCatch({
          cs_def <- ConceptSetDef$new(label = rec$label, filePath = file_path, category = rec$category)
          cs_def$setId(as.integer(rec$id))

          if (!is.na(rec$tags) && nchar(rec$tags) > 0) {
            cs_def$tags <- jsonlite::fromJSON(rec$tags, simplifyVector = FALSE)
          }

          private$.manifest[[length(private$.manifest) + 1]] <- cs_def
        }, error = function(e) {
          cli::cli_alert_danger("Error loading concept set {rec$label}: {e$message}")
        })
      }

      return(invisible(NULL))
    },

    # Every concept-set JSON on disk with no registered row behind it. Shared
    # by syncManifest() (reports) and cleanupOrphans() (deletes), so the two
    # can never disagree about the set. Lockstep with
    # CohortManifest$find_orphan_files().
    find_orphan_files = function() {
      on_disk <- manifest_input_files(fs::path(private$.manifestDir, "json"), "json")

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT file_path FROM concept_set_manifest WHERE status = 'active'"
      )

      if (nrow(rows) == 0) {
        return(on_disk)
      }

      registered <- vapply(
        rows$file_path,
        function(p) as.character(resolve_stored_path(stored_path = p, project_root = private$.projectRoot)),
        character(1)
      )

      orphans <- on_disk[!(on_disk %in% registered)]
      return(orphans)
    },

    # Delete files with no row, returning result rows and the paths actually
    # removed. Lockstep with CohortManifest$remove_orphan_files().
    remove_orphan_files = function(orphaned_files) {
      cli::cli_rule("Removing {length(orphaned_files)} unregistered file(s) from disk")

      rows <- list()
      removed_paths <- character(0)

      for (f in orphaned_files) {
        f_rel <- fs::path_rel(f, start = private$.projectRoot)
        deleted <- tryCatch({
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

    # Find the active concept set registered with this ATLAS id (via the
    # atlasId tag). Returns a one-row data frame (id, label), or zero rows.
    # Build the atlasId lookup for this manifest in one scan. Lockstep with
    # CohortManifest$build_atlas_index().
    build_atlas_index = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      rows <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, tags FROM concept_set_manifest
         WHERE status = 'active' AND tags IS NOT NULL"
      )

      index <- manifest_atlas_index(rows)
      return(index)
    },

    # Find the registered row carrying this atlasId, if any.
    #
    # `index` is an optional prebuilt lookup from manifest_atlas_index(). A
    # caller importing many rows builds it once and passes it to every add,
    # which is what keeps a bulk import linear -- without it each add re-scans
    # the table and re-parses every row's tags. An index passed in is a
    # snapshot: it does not see rows inserted after it was built, which is why
    # importAtlasConceptSets() rejects a load file with a duplicate atlasId.
    find_atlas_registration_row = function(atlasId, index = NULL) {
      if (is.null(index)) {
        index <- private$build_atlas_index()
      }

      found <- manifest_atlas_index_lookup(index, atlasId)
      return(found)
    },

    # Match a value against one of the two columns this manifest keeps unique,
    # returning the id of the registered row holding it or NA if none does.
    #
    # The mechanics live in find_registered_id_by(), which derives the
    # registered statuses from the table name, so CohortManifest carries the
    # same method with only its own table substituted.
    find_registered_id = function(item, value, excludeId = NA_integer_) {
      existing_id <- find_registered_id_by(
        dbPath = private$.dbPath,
        table = "concept_set_manifest",
        item = item,
        value = value,
        excludeId = excludeId
      )

      return(existing_id)
    },

    # Resolve a single manifest entry (1-row data.frame/tibble with id) to a
    # concept set id. Mechanics in manifest_resolve_entry_id(); CohortManifest
    # carries the same method with only its own table substituted.
    resolve_single_entry_id = function(entry, arg_name) {
      id <- manifest_resolve_entry_id(
        entry = entry,
        arg_name = arg_name,
        table = "concept_set_manifest"
      )

      return(id)
    },

    # Resolve multi-row manifest entries to concept set ids.
    resolve_multi_entry_ids = function(entries, arg_name, min_len = 1L) {
      ids <- manifest_resolve_entry_ids(
        entries = entries,
        arg_name = arg_name,
        table = "concept_set_manifest",
        min_len = min_len
      )

      return(ids)
    },

    # Abort if this label is already registered. Lockstep with
    # CohortManifest$validate_label_unique(): both own the "label in use"
    # message so the two classes fail the same way on the same mistake.
    # `excludeId` is for a rename: it asks whether the label is taken by anyone
    # *other than* the entry being renamed, which is otherwise the same check.
    validate_label_unique = function(label, excludeId = NA_integer_) {
      existing_id <- private$find_registered_id(
        item = "label",
        value = label,
        excludeId = excludeId
      )

      if (!is.na(existing_id)) {
        manifest_label_in_use_abort(
          table = "concept_set_manifest",
          label = label,
          existing_id = existing_id
        )
      }

      return(invisible(NULL))
    },

    # Abort if this file path is already registered. Lockstep with
    # CohortManifest$validate_filepath_unique(): both own the "path in use"
    # message so the two classes fail the same way on the same mistake.
    #
    # The partial unique index on file_path catches a duplicate too, but a
    # caller then gets a raw DBI constraint error after rows have been staged,
    # rather than a cli message naming the row that already owns the path.
    validate_filepath_unique = function(file_path) {
      existing_id <- private$find_registered_id(item = "file_path", value = file_path)
      if (!is.na(existing_id)) {
        cli::cli_abort("File path '{file_path}' is already registered to concept set {existing_id}")
      }

      return(invisible(NULL))
    },

    # Insert a new concept set record into SQLite and refresh the in-memory manifest
    insert_concept_set = function(label, category, tags, file_path) {
      # Compute hash from file contents. Resolve the incoming path first: a
      # relative path checked/read against the wrong working directory would
      # silently produce the label sentinel or the wrong hash. Every add*()
      # method stages the JSON under inputs/conceptSets/ before reaching here,
      # so a missing file at this point is a real error.
      resolved_file <- resolve_stored_path(stored_path = file_path, project_root = private$.projectRoot)
      if (!file.exists(resolved_file)) {
        cli::cli_abort(c(
          "Cannot register concept set {.val {label}}: file not found.",
          i = "Expected a definition file at {.path {file_path}}."
        ))
      }
      hash <- manifest_file_hash(resolved_file)

      # Serialize tags to JSON
      if (length(tags) > 0) {
        tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
      } else {
        tags_json <- NA_character_
      }

      # Store the path relative to the study repository root so the manifest
      # loads correctly regardless of who registered the file or from where.
      rel_path <- manifest_path_relative(path = file_path, project_root = private$.projectRoot)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      next_id <- DBI::dbWithTransaction(conn, {
        # Auto-increment ID (never reuse IDs, even for deleted rows)
        max_id_result <- DBI::dbGetQuery(conn, "SELECT MAX(id) as max_id FROM concept_set_manifest")
        id_val <- if (is.na(max_id_result$max_id[1])) 1L else as.integer(max_id_result$max_id[1]) + 1L

        DBI::dbExecute(
          conn,
          "INSERT INTO concept_set_manifest (id, label, category, tags, file_path, hash, status,created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, 'active', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)",
          list(id_val, label, category, tags_json, rel_path, hash)
        )
        id_val
      })

      private$load_manifest_from_db()
      return(next_id)
    },

    # Suggest source vocabularies based on domain
    suggest_source_vocabs_for_domain = function(domain) {
      vocab_map <- list(
        condition_occurrence = c("ICD10CM", "ICD9CM"),
        procedure = c("HCPCS", "CPT4"),
        measurement = c("LOINC"),
        drug_exposure = c("NDC"),
        observation = c("ICD9CM", "ICD10CM", "HCPCS", "CPT4", "LOINC", "NDC"),
        device_exposure = c("NDC"),
        visit_occurrence = c("ICD10CM", "ICD9CM", "HCPCS", "CPT4"),
        init = c("ICD10CM")
      )
      
      if (domain %in% names(vocab_map)) {
        sug_vocab <- vocab_map[[domain]]
        return(sug_vocab)
      } else {
        return(NULL)
      }
    },

    # Resolve where a concept set definition belongs, and verify no other
    # registered row already owns that path. Mirrors
    # CohortManifest$destination_for(); concept sets are JSON only, so there is
    # no `kind` to choose.
    destination_for = function(label, existingId = NA_integer_,
                               sourcePath = NULL) {
      destination <- manifest_resolve_destination(
        dbPath = private$.dbPath,
        table = "concept_set_manifest",
        label = label,
        dir = fs::path(private$.manifestDir, "json"),
        ext = "json",
        project_root = private$.projectRoot,
        existingId = existingId,
        sourcePath = sourcePath
      )

      return(destination)
    },

    # Validate that execution settings have been set
    validate_execution_settings = function() {
      if (is.null(private$.executionSettings)) {
        stop(
          "This operation requires ExecutionSettings. ",
          "Use setExecutionSettings() to add database configuration before proceeding."
        )
      }
    },

    # Combine multiple Capr ConceptSet objects into a unified concept set
    # Flattens and categorizes concepts: include, include+descendants, exclude, exclude+descendants
    combine_capr_concept_sets = function(caprList, combinedLabel) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort("Package Capr is required to combine concept sets")
      }
      
      # Initialize empty dataframe with expected columns
      csDf <- data.frame(
        conceptId = integer(),
        conceptName = character(),
        domainId = character(),
        vocabularyId = character(),
        standardConcept = character(),
        includeDescendants = logical(),
        isExcluded = logical(),
        includeMapped = logical(),
        stringsAsFactors = FALSE
      )
      
      # Combine all Capr objects into a single dataframe
      for (caprCs in caprList) {
        cs <- tryCatch(
          Capr:::as.data.frame(caprCs),
          error = function(e) {
            cli::cli_warn("Failed to convert Capr object: {e$message}")
            return(NULL)
          }
        )
        if (!is.null(cs)) {
          csDf <- rbind(csDf, cs)
        }
      }
      
      if (nrow(csDf) == 0) {
        cli::cli_abort("No concepts found in the provided concept sets")
      }
      
      # Categorize concepts
      concepts <- c()
      desc <- c()
      excl <- c()
      excl_desc <- c()
      
      for (j in seq_len(nrow(csDf))) {
        include_desc <- csDf$includeDescendants[j]
        is_excl <- csDf$isExcluded[j]
        concept_id <- csDf$conceptId[j]
        
        if (include_desc && !is_excl) {
          desc <- c(desc, concept_id)
        } else if (is_excl && !include_desc) {
          excl <- c(excl, concept_id)
        } else if (is_excl && include_desc) {
          excl_desc <- c(excl_desc, concept_id)
        } else if (!is_excl && !include_desc) {
          concepts <- c(concepts, concept_id)
        }
      }
      
      # Build combined Capr ConceptSet
      caprCs <- Capr::cs(
        unique(concepts),
        Capr::descendants(unique(desc)),
        Capr::exclude(unique(excl)),
        Capr::exclude(Capr::descendants(unique(excl_desc))),
        name = combinedLabel
      )
      
      return(caprCs)
    },

    # Update concept set metadata (label, category, tags)
    update_concept_set_def = function(conceptSetId, label = NULL, category = NULL, tags = NULL, silent = FALSE) {
      checkmate::assert_int(conceptSetId)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Check that concept set exists and is active
      cs_row <- DBI::dbGetQuery(
        conn,
        "SELECT * FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(conceptSetId)
      )

      if (nrow(cs_row) == 0) {
        cli::cli_abort("Concept set {conceptSetId} not found or is deleted")
      }

      # Prepare update values
      updates <- list()

      if (!is.null(label)) {
        checkmate::assert_string(label, min.chars = 1)
        private$validate_label_unique(label, excludeId = conceptSetId)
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

      # Drop assignments the row already holds — writing them would change the
      # sqlite file on disk even though nothing changed
      updates <- updates[!vapply(
        names(updates),
        function(field) manifestValueUnchanged(updates[[field]], cs_row[[field]][1]),
        logical(1)
      )]

      if (length(updates) == 0) {
        cli::cli_alert_info("Concept set {conceptSetId} metadata is unchanged")
        return(invisible(NULL))
      }

      # Build update query
      set_clause <- paste(names(updates), "= ?", collapse = ", ")
      params <- c(unname(updates), list(conceptSetId))

      DBI::dbExecute(
        conn,
        paste0("UPDATE concept_set_manifest SET ", set_clause, " WHERE id = ?"),
        params
      )

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      if (!silent) {
        cli::cli_alert_success("Updated concept set {conceptSetId}")
      }
      invisible(NULL)
    },

    soft_delete_row = function(rec_id, conn) {
      DBI::dbExecute(
        conn,
        "UPDATE concept_set_manifest SET status = 'deleted', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
        list(rec_id)
      )

      private$.manifest <- purrr::keep(
        private$.manifest,
        ~ .x$getId() != rec_id
      )

      return(invisible(NULL))
    },

    flag_missing_concept_set = function(rec, conn) {
      rec_id <- rec$id
      rec_label <- rec$label

      private$soft_delete_row(rec_id = rec_id, conn = conn)
      cli::cli_alert_warning("Missing: {rec_label} (ID {rec_id}) - soft-deleted")

      result_row <- data.frame(
        id = rec_id,
        label = rec_label,
        action = "missing_flagged",
        stringsAsFactors = FALSE
      )
      result_rows <- list(result_row)

      return(result_rows)
    },

    refresh_concept_set_hash = function(rec, file_path, conn) {
      rec_id <- rec$id
      rec_label <- rec$label
      result_rows <- list()

      tryCatch({
        concept_set_def <- ConceptSetDef$new(
          label = rec_label,
          category = rec$category,
          tags = list(),
          filePath = file_path
        )
        new_hash <- concept_set_def$getHash()

        # Three outcomes, not two -- see refresh_cohort_hash() for the
        # reasoning. A stored hash that is merely in the pre-sha256 format
        # while still describing the file exactly is re-baselined, not
        # reported as an edit.
        hash_matches <- manifest_file_hash_matches(rec$hash, file_path)
        needs_write <- !identical(new_hash, rec$hash)

        if (needs_write) {
          DBI::dbExecute(
            conn,
            "UPDATE concept_set_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(new_hash, rec_id)
          )

          idx <- which(purrr::map_lgl(
            private$.manifest,
            ~ .x$getId() == rec_id
          ))

          if (length(idx) > 0) {
            concept_set_def$setId(as.integer(rec_id))

            if (!is.na(rec$tags) && nzchar(rec$tags)) {
              concept_set_def$tags <- jsonlite::fromJSON(
                rec$tags,
                simplifyVector = FALSE
              )
            }

            private$.manifest[[idx[1]]] <- concept_set_def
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
        }
      }, error = function(e) {
        cli::cli_alert_danger("Error checking {rec_label}: {e$message}")
      })

      return(result_rows)
    }
  ),

  public = list(
    #' @description Initialize a new ConceptSetManifest
    #'
    #' @param dbPath Character. Path to the SQLite database. Defaults to
    #'   "inputs/conceptSets/conceptSetManifest.sqlite". The directory is created
    #'   automatically if it does not exist.
    #' @param projectRoot Character or NULL. Study repository root against which
    #'   stored file paths are resolved. When `NULL` (default) the root is
    #'   discovered once via [findStudyProjectRoot()] from the manifest's
    #'   directory and cached for the life of the object. Supply an explicit
    #'   path for tests or unusual layouts.
    initialize = function(dbPath = "inputs/conceptSets/conceptSetManifest.sqlite",
                          projectRoot = NULL) {
      private$.dbPath <- dbPath
      private$.manifest <- list()

      # Initialize SQLite schema (creates DB and table if needed)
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

      # Load existing active entries from SQLite into memory
      private$load_manifest_from_db()
    },

    #' Get the manifest as a list of ConceptSetDef objects
    #'
    #' @return List. A list of ConceptSetDef objects in the manifest.
    getManifest = function() {
      return(private$.manifest)
    },

    #' Compute a deterministic hash of the manifest for task-rerun detection
    #'
    #' @description
    #' Produces a single SHA256 string over everything about the active
    #' concept sets that a task can depend on. Used by the study pipeline (via
    #' [shouldRerunTask()]): when it changes, tasks rerun.
    #'
    #' This is distinct from a concept set's stored hash
    #' (\code{ConceptSetDef$getHash()}), which is the byte-exact hash of the
    #' JSON file on disk and is what the manifest \code{hash} column holds.
    #' The per-concept-set component folded in here is a different value: a
    #' SHA256 over the \emph{canonicalized} expression JSON, so a cosmetic
    #' reformat of the file does not rerun tasks even though it does register
    #' as file drift. Tasks also select or group concept sets by label,
    #' category, or tag, so a change to that metadata changes the analysis even
    #' when no definition changed.
    #'
    #' The cohort manifest reaches the same property by a different route: its
    #' per-cohort component is the hash of the \emph{rendered SQL}, and
    #' rendering already discards JSON whitespace and key order, so it needs no
    #' explicit canonicalization. The asymmetry is required rather than drift —
    #' a concept set has no renderer, so canonicalizing the expression is the
    #' only way to get reformat-immunity. Measured: both sides are stable under
    #' a whitespace reformat and a key reorder. Do not "align" them by making
    #' the concept-set side hash its raw JSON; that would reintroduce spurious
    #' task reruns.
    #'
    #' For each concept set, ordered by id, the hash combines:
    #'   \itemize{
    #'     \item \code{id}, \code{label}, \code{category}, \code{tags}
    #'     \item a hash of the loaded concept set's expression JSON
    #'       (normalized, so a cosmetic reformat does not move the hash), or
    #'       the sentinel \code{"<missing>"} when the file is absent from disk
    #'   }
    #'
    #' JSON-valued columns are canonicalized before hashing: whitespace is
    #' normalized and object keys are sorted recursively, so supplying the same
    #' tags in a different order does not move the hash, while reordering a
    #' JSON array does -- an array's order is part of its meaning. The stored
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
        "SELECT id, label, category, tags
           FROM concept_set_manifest
          WHERE status = 'active'
          ORDER BY id"
      )

      # id -> normalized expression hash for concept sets currently loaded in
      # memory. A concept set whose file is missing was skipped by
      # load_manifest_from_db() and falls back to the "<missing>" sentinel below.
      definition_hash_by_id <- list()
      for (cs in private$.manifest) {
        definition_hash_by_id[[as.character(cs$getId())]] <- digest::digest(
          manifest_canonical_json(cs$getJson()),
          algo = "sha256"
        )
      }

      id_chr <- as.character(rows$id)
      definition_hashes <- vapply(
        id_chr,
        function(id) definition_hash_by_id[[id]] %||% "<missing>",
        character(1)
      )

      entries <- paste(
        id_chr,
        rows$label,
        rows$category,
        vapply(rows$tags, manifest_canonical_json, character(1)),
        definition_hashes,
        sep = "|"
      )

      digest::digest(paste(entries, collapse = "\n"), algo = "sha256")
    },

    #' @description Tabulate the concept set manifest
    #'
    #' @param filter Character. One of "active", "deleted", or "all".
    #'   Defaults to "active".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Parse JSON tags into a nested tibble with tag_name/tag_value columns
    #'   - "json": Keep tags as raw JSON string
    #'   - "wide": Expand tags into individual columns (one per unique tag key)
    #'
    #' @return Tibble with concept set manifest data. Tags format depends on tags_format parameter.
    tabulateManifest = function(filter = c("active", "deleted", "all"),
                                tags_format = c("nested", "json", "wide")) {
      filter <- match.arg(filter)
      tags_format <- match.arg(tags_format)

      man <- manifest_tabulate(
        dbPath = private$.dbPath,
        table = "concept_set_manifest",
        filter = filter,
        tags_format = tags_format
      )

      return(man)
    },

    #' @description View the concept set manifest in an interactive table
    #'
    #' Opens a \code{DT::datatable()} showing key concept set metadata: id,
    #' label, category, tags, status, and file_path. A convenience for exploring
    #' the manifest without console clutter.
    #'
    #' @param filter Character. One of "active", "deleted", or "all".
    #'   Defaults to "active".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): tags flattened to readable \code{key: value}
    #'     pairs. A browser table cannot render the nested tibble that
    #'     \code{tabulateManifest()} returns, so the viewer flattens it.
    #'   - "json": tags as the raw stored JSON string
    #'   - "wide": tags expanded into one column per tag key
    #' @param tagDelimiter Character. Separator between tag pairs when
    #'   \code{tags_format = "nested"}. Default \code{" | "}.
    #' @return Invisibly returns the tibble displayed in the viewer.
    viewManifest = function(filter = c("active", "deleted", "all"),
                            tags_format = c("nested", "json", "wide"),
                            tagDelimiter = " | ") {
      filter <- match.arg(filter)
      tags_format <- match.arg(tags_format)

      man <- self$tabulateManifest(filter = filter, tags_format = "json")
      shown <- manifest_view_table(
        man = man,
        tags_format = tags_format,
        tag_delimiter = tagDelimiter
      )

      print(DT::datatable(shown))

      return(invisible(shown))
    },

    #' @description Generate a status report for the manifest
    #'
    #' Prints a summary table of every registered concept set. The cohort
    #' manifest's report also carries the source route and the dependency
    #' graph; concept sets have neither, so this shows what there is rather
    #' than padding out empty columns.
    #'
    #' @return Invisible tibble with columns: id, label, category, status.
    statusReport = function() {
      report <- manifest_status_report(
        dbPath = private$.dbPath,
        table = "concept_set_manifest"
      )

      return(invisible(report))
    },

    #' @description Print a friendly view of the ConceptSetManifest
    #'
    #' Displays key metadata about the manifest and its contents. There is no
    #' stale tier to report: nothing is generated into the CDM for a concept
    #' set, so there is nothing for it to go stale against.
    #'
    #' @return Invisible self.
    print = function() {
      manifest_print_summary(
        dbPath = private$.dbPath,
        table = "concept_set_manifest"
      )

      return(invisible(self))
    },

    #' Reload the in-memory manifest from the SQLite database
    #'
    #' @description
    #' Re-reads all active concept set records from SQLite and rebuilds the
    #' in-memory list of ConceptSetDef objects. Useful after changes made to the
    #' database outside this object.
    #'
    #' @return Invisible self.
    reloadFromDb = function() {
      private$load_manifest_from_db()

      return(invisible(self))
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
    #' @return Object. The execution settings object for vocabulary access, or NULL if not set.
    getExecutionSettings = function() {
      private$.executionSettings
    },

    #' Set or update execution settings
    #'
    #' @param executionSettings ExecutionSettings object for database access.
    #'
    #' @return Invisibly returns self for method chaining.
    setExecutionSettings = function(executionSettings) {
      private$.executionSettings <- executionSettings
      invisible(self)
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
    #' `addAtlasConceptSet()` or `importAtlasConceptSets()` on every call.
    #'
    #' @param atlasConnection An ATLAS connection object (from `getAtlasConnection()`).
    #'
    #' @return Invisible self for method chaining.
    setAtlasConnection = function(atlasConnection) {
      private$.atlasConnection <- atlasConnection
      invisible(self)
    },

    # ========== ADD / IMPORT METHODS ==========

    #' @description Register a local CIRCE JSON file in the manifest
    #'
    #' @param filePath Character. Path to the source concept set JSON file.
    #'   Read and **copied** into `inputs/conceptSets/json/` under a name derived
    #'   from `label`; the copy is what the manifest registers, so a row always
    #'   points at a file inside the study repository. The caller's original file
    #'   is left untouched. Two labels reducing to the same filename are rejected
    #'   rather than overwriting each other.
    #' @param label Character. Display name for the concept set.
    #' @param category Character. Category for the concept set. Defaults to `"init"`.
    #' @param tags Named list. Optional extra metadata tags. Defaults to `list()`.
    #'
    #' @return Invisible integer. The assigned concept set ID.
    addConceptSetFile = function(filePath, label, category = "init", tags = list()) {
      checkmate::assert_file_exists(filePath)
      checkmate::assert_string(label, min.chars = 1)
      # this is for domains...TODO add a checkmate on acceptable domains prior to add to tags
      # valid_domains <- c("drug_exposure", "condition_occurrence", "measurement", "procedure",
      #                    "observation", "device_exposure", "visit_occurrence", "init")
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")

      ext <- tolower(tools::file_ext(filePath))

      if (ext != "json") {
        cli::cli_abort("filePath must be a .json file, got: .{ext}")
      }

      # Check the label before touching disk. Without this, a duplicate label
      # fell through to the filename-collision guard in destination_for(),
      # which reported it as a staging problem ("both labels map to
      # 'x.json'") and compared the label to itself. addCirceCohort() has
      # always checked here; this is the concept-set side catching up.
      private$validate_label_unique(label)

      # Stage the caller's file into inputs/conceptSets/json/ under a
      # label-derived name and register the copy, so a row can never point
      # outside the study repo - otherwise syncManifest() on another machine
      # cannot find the file and soft-deletes the row.
      destination <- private$destination_for(label = label, sourcePath = filePath)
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

      # Uniqueness is checked on the staged path - the form actually stored.
      # insert_concept_set() is handed the absolute staged path rather than this
      # relative one: it relativizes what it is given, and relativizing an
      # already-relative path resolves it against the working directory instead
      # of the repo root.
      rel_path <- manifest_path_relative(path = staged_path, project_root = private$.projectRoot)
      private$validate_filepath_unique(rel_path)

      cs_id <- private$insert_concept_set(
        label = label,
        category = category,
        tags = tags,
        file_path = staged_path
      )

      registered <- TRUE

      cli::cli_alert_success("Added concept set {cs_id}: {label}")
      invisible(cs_id)
    },

    #' @description Fetch a single concept set from ATLAS and register it in the manifest
    #'
    #' @param atlasId Integer. The ATLAS concept set definition ID.
    #' @param label Character. Display name for the concept set.
    #' @param category Character. Category for the concept set. Defaults to `"init"`.
    #' @param tags Named list. Optional extra metadata tags. Defaults to `list()`.
    #' @param atlasConnection An ATLAS connection object with a
    #'   `getConceptSetDefinition(conceptSetId)` method that returns a list with
    #'   `expression` (CIRCE JSON string) and `saveName` elements.
    #'   If `NULL`, falls back to the connection stored via `$setAtlasConnection()`.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active concept set with this label is already registered. If FALSE,
    #'   fetches the current definition from ATLAS and updates the registered
    #'   concept set in place — same ID and file path, hash refreshed,
    #'   `category`/`tags`/atlasId replaced. An unchanged definition leaves the
    #'   file untouched. Default: TRUE (fail-safe).
    #' @param atlasIndex Named list or NULL. An optional prebuilt atlasId lookup
    #'   from `manifest_atlas_index()`, used instead of scanning the manifest.
    #'   `importAtlasConceptSets()` builds one once and passes it to every row,
    #'   which is what keeps a bulk import linear rather than quadratic. An
    #'   index is a snapshot taken before the first insert, so a caller reusing
    #'   one across several adds must ensure the atlasIds are distinct — which
    #'   is why `importAtlasConceptSets()` rejects a duplicate atlasId in the
    #'   load file. Leave `NULL` (default) for a standalone call.
    #'
    #' @return Invisible integer. The assigned concept set ID.
    addAtlasConceptSet = function(atlasId, label, category = "init", tags = list(), atlasConnection = NULL, stopIfExists = TRUE,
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
      # this is for domains...TODO add a checkmate on acceptable domains prior to add to tags
      # valid_domains <- c("drug_exposure", "condition_occurrence", "measurement", "procedure",
      #                    "observation", "device_exposure", "visit_occurrence", "init")
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)

      # Ensure atlasId is always stored in tags for idempotent import matching
      tags$atlasId <- as.integer(atlasId)

      # The label is the manifest's identity, so it is the primary lookup.
      existing_id <- private$find_registered_id(item = "label", value = label)

      # Rename: the label moved, but this ATLAS concept set is already
      # registered. Only consulted on the ATLAS route and only once the caller
      # has asked for an in-place update, so atlasId stays what it is
      # everywhere else — an API locator, not an identity. Without this a
      # relabelled row reached the duplicate guard below and aborted, telling
      # the caller to re-run under the *old* label (#121).
      renamed_from <- NA_character_
      if (is.na(existing_id) && !stopIfExists) {
        prior <- private$find_atlas_registration_row(atlasId, index = atlasIndex)
        if (nrow(prior) > 0) {
          existing_id <- as.integer(prior$id[1])
          renamed_from <- as.character(prior$label[1])
        }
      }

      if (!is.na(existing_id)) {
        if (stopIfExists) {
          manifest_label_in_use_abort(
            table = "concept_set_manifest",
            label = label,
            existing_id = existing_id
          )
        }

        # Upsert path: refresh the registered concept set from ATLAS in place
        if (is.na(renamed_from)) {
          cli::cli_alert_info("Concept set {.val {label}} already exists (ID {existing_id}) - updating from ATLAS in place")
        } else {
          cli::cli_alert_info("ATLAS concept set {atlasId} is registered as {.val {renamed_from}} (ID {existing_id}) - relabelling to {.val {label}} and updating from ATLAS in place")
        }

        conn <- private$safe_connect()
        on.exit(DBI::dbDisconnect(conn))

        existing <- DBI::dbGetQuery(
          conn,
          "SELECT file_path, hash, category, tags FROM concept_set_manifest WHERE id = ?",
          list(existing_id)
        )

        # Identity guard: the registered concept set must be the same ATLAS
        # concept set, otherwise this is almost certainly an accidental
        # label collision
        registered_tags <- safe_parse_tags(existing$tags[1])
        registered_atlas_id <- registered_tags$atlasId
        if (is.null(registered_atlas_id)) {
          cli::cli_abort(c(
            "Concept set {.val {label}} (ID {existing_id}) was not registered from ATLAS (no atlasId tag).",
            i = "addAtlasConceptSet() only updates concept sets it registered - check the label, or update it via its original route."
          ))
        }
        if (as.integer(registered_atlas_id) != as.integer(atlasId)) {
          cli::cli_abort(c(
            "Concept set {.val {label}} (ID {existing_id}) is registered as ATLAS id {registered_atlas_id}, but atlasId {atlasId} was passed.",
            i = "This looks like an accidental label collision - nothing was changed.",
            i = "To intentionally repoint the concept set to a different ATLAS id, first update its atlasId tag with {.code updateConceptSetTags()}."
          ))
        }

        cs_def <- tryCatch(
          atlasConnection$getConceptSetDefinition(conceptSetId = atlasId),
          error = function(e) cli::cli_abort("Failed to fetch concept set {atlasId} from ATLAS: {e$message}")
        )

        # Refresh metadata regardless of content change. The label is passed
        # too so a rename lands; update_concept_set_def() excludes self from its
        # uniqueness check, so re-passing an unchanged label is a no-op.
        if (length(tags) > 0) {
          new_tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
        } else {
          new_tags_json <- NA_character_
        }
        metadata_changed <- !identical(as.character(category), as.character(existing$category[1])) ||
          !identical(as.character(new_tags_json), as.character(existing$tags[1])) ||
          !is.na(renamed_from)
        private$update_concept_set_def(
          conceptSetId = existing_id, label = label, category = category, tags = tags, silent = TRUE
        )

        # Write to a temp file first so a failed write cannot clobber the
        # registered JSON, and unchanged definitions leave the file untouched.
        # Resolve the stored path so the copy lands next to the registered file
        # regardless of the caller's working directory.
        file_path <- resolve_stored_path(stored_path = existing$file_path[1], project_root = private$.projectRoot)
        tmp_json <- tempfile(fileext = ".json")
        readr::write_lines(cs_def$expression[1], tmp_json)
        new_hash <- manifest_file_hash(tmp_json)
        definition_changed <- !manifest_file_hash_matches(existing$hash[1], tmp_json)

        if (!definition_changed) {
          unlink(tmp_json)
          if (metadata_changed) {
            cli::cli_alert_info("Concept set {existing_id}: {label} - definition unchanged, metadata updated")
          } else {
            cli::cli_alert_info("Concept set {existing_id}: {label} - definition and metadata unchanged")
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
          "UPDATE concept_set_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
          list(new_hash, existing_id)
        )

        private$load_manifest_from_db()

        if (metadata_changed) {
          cli::cli_alert_success("Updated ATLAS concept set {existing_id}: {label} - definition and metadata updated")
        } else {
          cli::cli_alert_success("Updated ATLAS concept set {existing_id}: {label} - definition updated, metadata unchanged")
        }
        return(invisible(existing_id))
      }

      # Guard: the same ATLAS concept set must not be imported twice under
      # different labels. Only reachable with stopIfExists = TRUE — the rename
      # path above handles the relabel case.
      dup <- private$find_atlas_registration_row(atlasId, index = atlasIndex)
      if (nrow(dup) > 0) {
        cli::cli_abort(c(
          "ATLAS concept set {atlasId} is already registered as concept set {dup$id[1]} ({dup$label[1]}).",
          i = "To update it in place, re-run with {.code stopIfExists = FALSE}; that also relabels it to {.val {label}} if the label has changed.",
          i = "{.code updateAtlasConceptSets()} refreshes definitions but never changes a label."
        ))
      }

      # Fetch concept set JSON from ATLAS
      cs_def <- tryCatch(
        atlasConnection$getConceptSetDefinition(conceptSetId = atlasId),
        error = function(e) cli::cli_abort("Failed to fetch concept set {atlasId} from ATLAS: {e$message}")
      )
      expression_json <- cs_def$expression[1]

      # Save JSON to json/ directory under the manifest folder
      concept_sets_dir <- private$.manifestDir
      json_dir <- fs::path(concept_sets_dir, "json")

      if (!dir.exists(json_dir)) {
        dir.create(json_dir, recursive = TRUE)
      }

      # ATLAS supplies saveName (already snake_case, and carrying the ATLAS id
      # which is part of the import identity) - it keeps winning. The fallback
      # used the raw label, so a label containing "/" would try to write into a
      # subdirectory; route it through the shared filename helper instead.
      cs_name <- manifest_label_to_filename(label)
      if (!is.null(cs_def$saveName[1]) && cs_def$saveName[1] != "") {
        cs_name <- cs_def$saveName[1]
      }
      json_path <- fs::path(json_dir, paste0(cs_name, ".json"))
      readr::write_lines(expression_json, json_path) # make line ending always \\n

      cs_id <- private$insert_concept_set(
        label = label,
        category = category,
        tags = tags,
        file_path = json_path
      )

      cli::cli_alert_success("Added ATLAS concept set {cs_id}: {label}")
      invisible(cs_id)
    },

    #' @description Export a Capr ConceptSet to JSON and register it in the manifest
    #'
    #' @param caprConceptSet A Capr `ConceptSet` object.
    #' @param label Character. Display name for the concept set.
    #' @param category Character. Category for the concept set. Defaults to `"init"`.
    #' @param tags Named list. Optional extra metadata tags. Defaults to `list()`.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active concept set with this label is already registered. If FALSE,
    #'   updates the existing concept set in place via `updateCaprConceptSet()`
    #'   — it keeps its ID and file path, and `category`/`tags` replace the
    #'   registered metadata (previous tags are dropped if none are supplied).
    #'   Default: TRUE (fail-safe).
    #'
    #' @return Invisible integer. The assigned concept set ID.
    addCaprConceptSet = function(caprConceptSet, label, category = "init", tags = list(), stopIfExists = TRUE) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort(c(
          "Package {.pkg Capr} is required for addCaprConceptSet().",
          "i" = "Install with: {.code remotes::install_github('ohdsi/Capr')}"
        ))
      }

      if (!inherits(caprConceptSet, "ConceptSet")) {
        cli::cli_abort("caprConceptSet must be a Capr ConceptSet object")
      }

      checkmate::assert_string(label, min.chars = 1)
      # this is for domains...TODO add a checkmate on acceptable domains prior to add to tags
      # valid_domains <- c("drug_exposure", "condition_occurrence", "measurement", "procedure",
      #                    "observation", "device_exposure", "visit_occurrence", "init")
      checkmate::assert_string(category, min.chars = 1)
      checkmate::assert_list(tags, names = "named")
      checkmate::assert_flag(stopIfExists)

      existing_id <- private$find_registered_id(item = "label", value = label)
      if (!is.na(existing_id)) {
        if (stopIfExists) {
          manifest_label_in_use_abort(
            table = "concept_set_manifest",
            label = label,
            existing_id = existing_id
          )
        }

        conn <- private$safe_connect()
        before <- DBI::dbGetQuery(
          conn,
          "SELECT category, tags FROM concept_set_manifest WHERE id = ?",
          list(existing_id)
        )
        DBI::dbDisconnect(conn)

        # Upsert path: update the existing concept set in place
        cli::cli_alert_info("Concept set {.val {label}} already exists (ID {existing_id}) - updating in place")
        # updateCaprConceptSet() reports whether the JSON definition itself changed
        self$updateCaprConceptSet(caprConceptSet, label = label)

        # Replace metadata wholesale (matching addAtlasConceptSet): tags not
        # re-supplied here are dropped
        if (length(tags) > 0) {
          new_tags_json <- jsonlite::toJSON(tags, auto_unbox = TRUE)
        } else {
          new_tags_json <- NA_character_
        }
        metadata_changed <- !identical(as.character(category), as.character(before$category[1])) ||
          !identical(as.character(new_tags_json), as.character(before$tags[1]))
        private$update_concept_set_def(conceptSetId = existing_id, category = category, tags = tags, silent = TRUE)

        if (metadata_changed) {
          cli::cli_alert_info("Concept set {existing_id}: {label} - metadata updated (category/tags)")
        }
        return(invisible(existing_id))
      }

      # Tag the route for provenance
      tags$route <- "capr"

      concept_sets_dir <- private$.manifestDir
      json_dir <- fs::path(concept_sets_dir, "json")

      if (!dir.exists(json_dir)) {
        dir.create(json_dir, recursive = TRUE)
      }

      safe_label <- gsub("[^a-zA-Z0-9_-]", "_", label)
      json_path <- fs::path(json_dir, paste0(safe_label, ".json"))
      Capr::writeConceptSet(caprConceptSet, json_path)

      cs_id <- private$insert_concept_set(
        label = label,
        category = category,
        tags = tags,
        file_path = json_path
      )

      cli::cli_alert_success("Added Capr concept set {cs_id}: {label}")
      invisible(cs_id)
    },

    #' @description Update an existing Capr concept set's JSON definition
    #'
    #' Takes a revised Capr ConceptSet object and upserts it over a concept set
    #' already registered via `addCaprConceptSet()`: the JSON file recorded in
    #' the manifest is overwritten in place and the manifest hash is refreshed,
    #' so the concept set keeps its ID and file path. If the new definition is
    #' identical to the registered one, nothing is changed.
    #'
    #' @param caprConceptSet A Capr `ConceptSet` object.
    #' @param label Character. Label of the active concept set to update.
    #'
    #' @return Invisible integer. The concept set ID.
    updateCaprConceptSet = function(caprConceptSet, label) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort(c(
          "Package {.pkg Capr} is required for updateCaprConceptSet().",
          "i" = "Install with: {.code remotes::install_github('ohdsi/Capr')}"
        ))
      }

      if (!inherits(caprConceptSet, "ConceptSet")) {
        cli::cli_abort("caprConceptSet must be a Capr ConceptSet object")
      }

      checkmate::assert_string(label, min.chars = 1)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      existing <- DBI::dbGetQuery(
        conn,
        "SELECT id, file_path, hash, tags FROM concept_set_manifest
         WHERE label = ? AND status = 'active'",
        list(label)
      )

      if (nrow(existing) == 0) {
        cli::cli_abort(c(
          "No active concept set with label {.val {label}} found in the manifest.",
          "i" = "Use {.code addCaprConceptSet()} to register a new concept set."
        ))
      }

      # Ownership guard: an ATLAS-registered concept set must not be silently
      # clobbered by a Capr update under a reused label
      registered_tags <- safe_parse_tags(existing$tags[1])
      if (!is.null(registered_tags$atlasId)) {
        cli::cli_abort(c(
          "Concept set {.val {label}} (ID {existing$id[1]}) is registered from ATLAS (atlasId {registered_tags$atlasId}).",
          "i" = "This looks like an accidental label collision - nothing was changed.",
          "i" = "Update it with {.code addAtlasConceptSet(stopIfExists = FALSE)} or {.code updateAtlasConceptSets()} instead."
        ))
      }

      cs_id <- as.integer(existing$id[1])
      # Resolve the stored path so the copy lands next to the registered file
      # regardless of the caller's working directory.
      file_path <- resolve_stored_path(stored_path = existing$file_path[1], project_root = private$.projectRoot)

      # Export to a temp file first so a failed write cannot clobber the
      # registered JSON, and unchanged definitions leave the file untouched
      tmp_json <- tempfile(fileext = ".json")
      Capr::writeConceptSet(caprConceptSet, tmp_json)
      new_hash <- manifest_file_hash(tmp_json)

      if (manifest_file_hash_matches(existing$hash[1], tmp_json)) {
        unlink(tmp_json)
        cli::cli_alert_info("Concept set {cs_id}: {label} is unchanged")
        return(invisible(cs_id))
      }

      if (!dir.exists(dirname(file_path))) {
        dir.create(dirname(file_path), recursive = TRUE)
      }
      file.copy(tmp_json, file_path, overwrite = TRUE)
      unlink(tmp_json)

      DBI::dbExecute(
        conn,
        "UPDATE concept_set_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
        list(new_hash, cs_id)
      )

      private$load_manifest_from_db()

      cli::cli_alert_success("Updated Capr concept set {cs_id}: {label}")
      invisible(cs_id)
    },

    #' @description Batch-import concept sets from ATLAS via a conceptSetsLoad dataframe
    #' 
    #' Either create a dataframe or read in a csv file with columns `atlasId`, `label`, `category` (required) plus any
    #' additional columns treated as tag key-value pairs for tags. Calls `addAtlasConceptSet()` for each row inside 
    #' a `tryCatch` so a single failure does not abort the entire batch.
    #'
    #' @param conceptSetsLoad a data frame requiring the columns atlasId, label and category used to bulk add cohorts to the manifest
    #' @param atlasConnection An ATLAS connection object with a
    #'   `getConceptSetDefinition(conceptSetId)` method.
    #'   If `NULL`, falls back to the connection stored via `$setAtlasConnection()`.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when any
    #'   load row's atlasId is already registered in the manifest. If FALSE,
    #'   those rows are updated in place instead (same ID/file path, hash
    #'   refreshed, category/tags replaced) via `addAtlasConceptSet(stopIfExists = FALSE)`.
    #'   Default: TRUE (fail-safe).
    #'
    #' @details
    #' The load file is kept in the study repository as the record of which
    #' ATLAS concept sets the study uses. By default, rows whose atlasId is
    #' already registered in the manifest are an error, not an update, so an
    #' import only adds new concept sets. Set `stopIfExists = FALSE` to instead
    #' update those rows in place, which lets the whole load file be
    #' re-imported on every run. To sync registered concept sets with ATLAS
    #' without re-importing, use `updateAtlasConceptSets()`.
    #'
    #' @return Invisible tibble imported concept sets.
    importAtlasConceptSets = function(conceptSetsLoad,
                                      atlasConnection = NULL,
                                      stopIfExists = TRUE) {
      # Validate the load table before requiring a connection: a malformed
      # load file is the caller's problem either way, and reporting it only
      # after an ATLAS connection is configured hides it behind unrelated setup.
      assert_no_retired_load_columns(conceptSetsLoad, "conceptSetsLoad")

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
      # Validate data frame if provided directly
      checkmate::assert_data_frame(conceptSetsLoad, min.cols = 3)
      missing_cols <- setdiff(required_cols, names(conceptSetsLoad))
      if (length(missing_cols) > 0) {
        cli::cli_abort("conceptSetsLoad missing required columns: {paste(missing_cols, collapse = ', ')}")
      }

      # A load file naming the same ATLAS concept set, or the same label, twice
      # is a user error -- and it has to be refused before the loop, because
      # the atlasId lookup below is built once and would not see a row
      # inserted earlier in the same import.
      assert_no_duplicate_atlas_load_rows(conceptSetsLoad, what = "concept set")

      # Determine which concept sets are new and which already exist
      cm_atlas_subset <- self$queryConceptSetsByTagName(tagName = "atlasId", tags_format = "json")
      concept_set_load_2 <- check_which_atlas_exist(cm_atlas_subset, conceptSetsLoad)

      # One scan, parsed once, reused by every add below -- see
      # CohortManifest$importAtlasCohorts() for the quadratic behaviour this
      # replaces.
      atlas_index <- private$build_atlas_index()

      # Header
      cli::cli_rule("ATLAS Concept Set Import")
      cli::cli_alert_info("Evaluating {nrow(conceptSetsLoad)} concept set(s) from load file")

      # Subset new and existing concept sets
      new_concept_sets <- concept_set_load_2 |>
        dplyr::filter(status == "new")

      existing_concept_sets <- concept_set_load_2 |>
        dplyr::filter(status == "active")

      assigned_ids <- rep(NA_integer_, nrow(concept_set_load_2))

      # By default registered rows are an error, not an update: fail fast
      # before importing anything, unless the caller opted into upserting.
      if (stopIfExists && nrow(existing_concept_sets) > 0) {
        offending <- paste0(
          "[", existing_concept_sets$id, "] ", existing_concept_sets$label,
          " (atlasId ", existing_concept_sets$atlasId, ")"
        )
        cli::cli_abort(c(
          "{nrow(existing_concept_sets)} concept set(s) in the load file are already registered in the manifest:",
          stats::setNames(offending, rep("x", length(offending))),
          i = "To import only new rows, keep the import commented out until you add rows to the load csv.",
          i = "To update registered rows in place on every run, re-run with {.code stopIfExists = FALSE}.",
          i = "To sync registered concept sets with ATLAS, run {.code updateAtlasConceptSets()}."
        ))
      }

      # Fail fast on label collisions too, before any row is imported
      colliding <- new_concept_sets$label[
        vapply(new_concept_sets$label, function(l) !is.na(private$find_registered_id(item = "label", value = l)), logical(1))
      ]
      if (length(colliding) > 0) {
        cli::cli_abort(c(
          "{length(colliding)} label(s) in the load file are already in use: {paste(colliding, collapse = ', ')}.",
          i = "Labels must be unique in the manifest. Rename them in the load csv or remove the rows."
        ))
      }

      # Process new concept sets
      if (nrow(new_concept_sets) > 0) {
        cli::cli_rule("Adding {nrow(new_concept_sets)} new concept set(s)")
        for (i in seq_len(nrow(new_concept_sets))) {
          row <- new_concept_sets[i, ]
          row_index <- which(concept_set_load_2$atlasId == row$atlasId)[1]
          additional_tags <- list_tags_in_row(row)
          # Delegate to addAtlasConceptSet for actual manifest insertion
          concept_set_id <- self$addAtlasConceptSet(
            atlasId = row$atlasId,
            label = row$label,
            category = ifelse(is.na(row$category), "None", row$category),
            tags = additional_tags,
            atlasConnection = atlasConnection,
            atlasIndex = atlas_index
          )
          assigned_ids[[row_index]] <- concept_set_id
        }
      }

      # Update existing concept sets in place (stopIfExists = FALSE only)
      if (!stopIfExists && nrow(existing_concept_sets) > 0) {
        cli::cli_rule("Updating {nrow(existing_concept_sets)} existing concept set(s)")
        for (i in seq_len(nrow(existing_concept_sets))) {
          row <- existing_concept_sets[i, ]
          row_index <- which(concept_set_load_2$atlasId == row$atlasId)[1]
          additional_tags <- list_tags_in_row(row)
          # Delegate to addAtlasConceptSet's upsert path for the in-place update
          concept_set_id <- self$addAtlasConceptSet(
            atlasId = row$atlasId,
            label = row$label,
            category = ifelse(is.na(row$category), "None", row$category),
            tags = additional_tags,
            atlasConnection = atlasConnection,
            stopIfExists = FALSE,
            atlasIndex = atlas_index
          )
          assigned_ids[[row_index]] <- concept_set_id
        }
      }

      concept_set_load_2 <- concept_set_load_2 |>
        dplyr::mutate(id = dplyr::coalesce(id, assigned_ids))

      # Build and print final summary table
      summary_tbl <- concept_set_load_2 |>
        dplyr::mutate(
          message = dplyr::case_when(
            status == "new" ~ "Successfully added to manifest",
            status == "active" & !stopIfExists ~ "Updated in manifest",
            TRUE ~ "Unknown"
          )
        ) |>
        dplyr::select(dplyr::any_of(c("id", "label", "atlasId", "status", "message")))

      cli::cli_rule("Import Summary ({nrow(summary_tbl)} concept set(s) total)")
      print(summary_tbl)

      invisible(concept_set_load_2)
    },

    #' Query concept sets by IDs
    #'
    #' @param ids Integer vector. One or more concept set IDs.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryConceptSetsByIds = function(ids, tags_format = c("nested", "json", "wide")) {
      checkmate::assert_integerish(x = ids, min.len = 1)
      ids <- as.integer(ids)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json") |>
        dplyr::filter(.data$id %in% ids)

      if (nrow(manifest_df) == 0) {
        cli::cli_alert_warning("No concept sets found with IDs: {paste(ids, collapse = ', ')}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query concept sets by tag
    #'
    #' @param tagStrings Character vector. One or more tags in the format "name: value"
    #'   (e.g., "category: primary"). When multiple tags are supplied, the \code{match}
    #'   argument controls whether a concept set must satisfy any or all of them.
    #' @param match Character. "any" (default) returns concept sets matching at least one tag;
    #'   "all" returns only concept sets matching every tag.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryConceptSetsByTag = function(tagStrings,
                                     match = c("any", "all"),
                                     tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = tagStrings, min.len = 1, min.chars = 1)
      match <- match.arg(match)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No concept sets found matching ({match}): {match_desc}")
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

      tag_match <- purrr::map_lgl(manifest_df$tags_list, function(cs_tags) {
        tag_hits <- sapply(parsed_tags, function(pt) {
          !is.null(cs_tags) &&
            pt$name %in% names(cs_tags) &&
            as.character(cs_tags[[pt$name]]) == pt$value
        })
        if (match == "any") any(tag_hits) else all(tag_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(tag_match) |>
        dplyr::select(-"tags_list")

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No concept sets found matching ({match}): {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },
    #' Query concept sets by category
    #'
    #' @param category Character vector. One or more category to search for.
    #'   A concept set is included when it matches at least one of the supplied category (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryConceptSetsByCategory = function(category,
                                          matchType = c("exact", "pattern"),
                                          tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = category, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      category_match <- sapply(manifest_df$category, function(cs_category) {
        category_hits <- sapply(category, function(cat) {
          if (matchType == "exact") {
            cs_category == cat
          } else {
            grepl(cat, cs_category, ignore.case = TRUE)
          }
        })
        any(category_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(category_match)

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(category, collapse = " | ")
        cli::cli_alert_warning("No concept sets found with {matchType} category match: {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' Query concept sets by tag name
    #'
    #' @param tagName Character vector. The name of tags to query.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryConceptSetsByTagName = function(tagName, tags_format = c("nested", "json", "wide")) {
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

    #' @description Query concept sets missing a specific tag
    #'
    #' @param tagName Character. The name of the tag to check for absence.
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if all concept sets have the tag.
    queryConceptSetsMissingTag = function(tagName,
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
        cli::cli_alert_warning("No concept sets missing tag '{tagName}' - all have it.")
        return(NULL)
      }

      if (tags_format == "json") {
        return(tcm)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% tcm$id)
    },

    #' @description Query concept sets by tag value mapping
    #'
    #' @param tagValueMapping Named list. Keys are tag names, values are tag values to match.
    #'   Example: \code{list(status = "approved", type = "primary")} requires both conditions (AND logic).
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no concept sets match all tag conditions.
    queryConceptSetsWithTagValues = function(tagValueMapping,
                                             tags_format = c("nested", "json", "wide")) {
      checkmate::assert_list(tagValueMapping, names = "named", min.len = 1)
      tags_format <- match.arg(tags_format)

      # Convert to tagStrings format for existing query method
      tagStrings <- paste0(names(tagValueMapping), ": ", unlist(tagValueMapping))

      # Use existing queryConceptSetsByTag with match = "all"
      result <- self$queryConceptSetsByTag(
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
    #' @return Tibble with columns: value, count, concept_sets (comma-separated IDs).
    #'   Returns NULL if no concept sets have the tag.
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
          concept_sets = paste0(id, collapse = ", "),
          .groups = "drop"
        ) |>
        dplyr::rename(value = tag_value) |>
        dplyr::arrange(dplyr::desc(count))

      if (nrow(tcm) == 0) {
        cli::cli_alert_warning("Tag '{tagName}' not found in any concept sets.")
        return(NULL)
      }

      return(tcm)
    },

    #' Query concept sets by label
    #'
    #' @param labels Character vector. One or more labels to search for.
    #'   A concept set is included when it matches at least one of the supplied labels (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #' @param tags_format Character. One of "nested", "json", or "wide".
    #'   - "nested" (default): Tags as nested tibble with tag_name/tag_value columns
    #'   - "json": Tags as raw JSON string
    #'   - "wide": Tags expanded into individual columns
    #'
    #' @return Tibble with matching concept sets. Tag columns depend on
    #'   \code{tags_format}. Returns NULL if no matches are found.
    queryConceptSetsByLabel = function(labels,
                                       matchType = c("exact", "pattern"),
                                       tags_format = c("nested", "json", "wide")) {
      checkmate::assert_character(x = labels, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)
      tags_format <- match.arg(tags_format)

      manifest_df <- self$tabulateManifest(filter = "active", tags_format = "json")

      label_match <- sapply(manifest_df$label, function(cs_label) {
        label_hits <- sapply(labels, function(lbl) {
          if (matchType == "exact") {
            cs_label == lbl
          } else {
            grepl(lbl, cs_label, ignore.case = TRUE)
          }
        })
        any(label_hits)
      })

      manifest_df <- manifest_df |>
        dplyr::filter(label_match)

      if (nrow(manifest_df) == 0) {
        match_desc <- paste(labels, collapse = " | ")
        cli::cli_alert_warning("No concept sets found with {matchType} label match: {match_desc}")
        return(NULL)
      }

      if (tags_format == "json") {
        return(manifest_df)
      }

      self$tabulateManifest(filter = "active", tags_format = tags_format) |>
        dplyr::filter(.data$id %in% manifest_df$id)
    },

    #' @description Get number of concept sets in manifest
    #'
    #' @return Integer. The number of concept sets.
    nConceptSets = function() {
      length(private$.manifest)
    },

    #' Get a specific concept set by ID
    #'
    #' @param id Integer. The concept set ID.
    #'
    #' @return ConceptSetDef. The ConceptSetDef object with matching ID, or NULL if not found.
    getConceptSetById = function(id) {
      checkmate::assert_int(x = id)

      for (concept_set in private$.manifest) {
        if (concept_set$getId() == id) {
          return(concept_set)
        }
      }

      cli::cli_alert_warning("Concept set with ID {id} not found")
      return(NULL)
    },

    #' Get concept sets by tag
    #'
    #' @param tagStrings Character vector. One or more tags in the format "name: value"
    #'   (e.g., "category: primary"). When multiple tags are supplied, the \code{match}
    #'   argument controls whether a concept set must satisfy any or all of them.
    #' @param match Character. "any" (default) returns concept sets matching at least one tag;
    #'   "all" returns only concept sets matching every tag.
    #'
    #' @return List. A list of ConceptSetDef objects with matching tags, or NULL if none found.
    getConceptSetsByTag = function(tagStrings, match = c("any", "all")) {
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

      matching_concept_sets <- list()

      # Search through manifest for matching tags
      for (concept_set in private$.manifest) {
        cs_tags <- concept_set$tags
        tag_hits <- sapply(parsed_tags, function(pt) {
          !is.null(cs_tags) &&
            pt$name %in% names(cs_tags) &&
            cs_tags[[pt$name]] == pt$value
        })

        include <- if (match == "any") any(tag_hits) else all(tag_hits)

        if (include) {
          matching_concept_sets[[length(matching_concept_sets) + 1]] <- concept_set
        }
      }

      if (length(matching_concept_sets) == 0) {
        match_desc <- paste(tagStrings, collapse = " | ")
        cli::cli_alert_warning("No concept sets found matching ({match}): {match_desc}")
        return(NULL)
      }

      return(matching_concept_sets)
    },

    #' Get concept sets by label
    #'
    #' @param labels Character vector. One or more labels to search for.
    #'   A concept set is included when it matches at least one of the supplied labels (OR logic).
    #' @param matchType Character. Either "exact" for exact match or "pattern" for pattern matching.
    #'   Defaults to "exact".
    #'
    #' @return List. A list of ConceptSetDef objects with matching labels, or NULL if none found.
    getConceptSetsByLabel = function(labels, matchType = c("exact", "pattern")) {
      checkmate::assert_character(x = labels, min.len = 1, min.chars = 1)
      matchType <- match.arg(matchType)

      matching_concept_sets <- list()

      # Search through manifest for matching labels (any-match across supplied labels)
      for (concept_set in private$.manifest) {
        cs_label <- concept_set$label

        label_hits <- sapply(labels, function(lbl) {
          if (matchType == "exact") {
            cs_label == lbl
          } else {
            grepl(lbl, cs_label, ignore.case = TRUE)
          }
        })

        if (any(label_hits)) {
          matching_concept_sets[[length(matching_concept_sets) + 1]] <- concept_set
        }
      }

      if (length(matching_concept_sets) == 0) {
        match_desc <- paste(labels, collapse = " | ")
        cli::cli_alert_warning("No concept sets found with {matchType} label match: {match_desc}")
        return(NULL)
      }

      return(matching_concept_sets)
    },



    #' @description Validate manifest and return status of all concept sets
    #'
    #' @return A tibble with columns: id, label, status (active/missing/deleted), deleted_at, file_exists
    validateManifest = function() {
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))
      
      # Get all concept sets from database (including deleted ones)
      db_records <- tryCatch({
        DBI::dbGetQuery(
          conn,
          "SELECT id, label, file_path, status, deleted_at FROM concept_set_manifest ORDER BY id"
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
        function(p) file.exists(resolve_stored_path(stored_path = p, project_root = private$.projectRoot))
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
    #' @return List with elements: active_count, missing_count, deleted_count, next_available_id
    getManifestStatus = function() {
      status_df <- self$validateManifest()
      
      if (nrow(status_df) == 0) {
        return(list(
          active_count = 0L,
          missing_count = 0L,
          deleted_count = 0L,
          next_available_id = 1L
        ))
      }
      
      active_count <- sum(status_df$status == "active", na.rm = TRUE)
      missing_count <- sum(status_df$status == "active" & !status_df$file_exists, na.rm = TRUE)
      deleted_count <- sum(status_df$status == "deleted", na.rm = TRUE)
      next_id <- max(status_df$id, na.rm = TRUE) + 1L
      
      return(list(
        active_count = active_count,
        missing_count = missing_count,
        deleted_count = deleted_count,
        next_available_id = next_id
      ))
    },

    #' @description Soft delete a concept set (mark as deleted, preserve record)
    #'
    #' @param id Integer. The concept set ID to delete.
    #' @param confirm Logical. If FALSE (default), prompts for interactive confirmation.
    #'   Pass TRUE to skip the prompt (suitable for scripts).
    #'
    #' @return Invisibly, the integer id marked deleted; an empty integer vector
    #'   when nothing was deleted (unknown id, cancelled prompt, failed update).
    deleteConceptSet = function(id, confirm = FALSE) {
      checkmate::assert_int(id)
      checkmate::assert_flag(confirm)
      
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      # Retrieve cohort record
      cs_row <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, file_path FROM concept_set_manifest WHERE id = ?",
        list(id)
      )

      if (nrow(cs_row) == 0) {
        cli::cli_alert_danger("Concept Set {id} not found in manifest")
        return(invisible(integer(0)))
      }

      label     <- cs_row$label[1]
      file_path <- cs_row$file_path[1]
      has_path  <- !is.na(file_path) && nchar(trimws(file_path)) > 0
      if (has_path) {
        resolved_path <- resolve_stored_path(stored_path = file_path, project_root = private$.projectRoot)
      } else {
        resolved_path <- NA_character_
      }


      # Request confirmation if not already confirmed
      if (!confirm) {
        cli::cli_alert_warning(
          "This will permanently delete concept set {id} ({label}) from the manifest and file system."
        )
        response <- readline("Type 'yes' to confirm: ")
        if (!grepl("^yes$", trimws(tolower(response)))) {
          cli::cli_alert_info("Cancelled.")
          return(invisible(integer(0)))
        }
      }

      # Mark as deleted in SQLite (soft delete with audit trail) BEFORE touching
      # the file. The two failure modes are not equally bad: a file with no row is
      # inert (M11) -- never hashed, generated or exported -- while a row still
      # 'active' whose file is gone claims an input that is not there, and breaks
      # on the next load. The original order deleted the file first, so a failed
      # UPDATE left exactly the broken state (#177).
      rows_updated <- tryCatch(
        {
          DBI::dbExecute(
            conn,
            "UPDATE concept_set_manifest SET status = 'deleted', deleted_at = CURRENT_TIMESTAMP WHERE id = ?",
            list(id)
          )
        },
        error = function(e) {
          cli::cli_alert_danger("Failed to mark concept set {id} as deleted: {e$message}")
          # The handler's value is read by the check below. The #177 defect was a
          # `return()` in a handler nothing consumed, so execution fell through to
          # the success message.
          return(0L)
        }
      )

      if (rows_updated < 1) {
        cli::cli_alert_danger(
          "Concept set {id} ({label}) was not marked as deleted; its file has been left on disk."
        )
        return(invisible(integer(0)))
      }

      # The row has left the registered set, so the object must stop reporting it.
      # Without this the memory-backed readers (nConceptSets(), getManifest(),
      # getConceptSetById()) keep returning a def whose file is about to vanish.
      private$load_manifest_from_db()

      # Delete file from disk if it exists and path is not empty. fs::file_delete()
      # rather than unlink(): unlink() signals failure with a return code and
      # raises nothing, so the tryCatch below could never fire.
      if (has_path && fs::file_exists(resolved_path)) {
        tryCatch({
          fs::file_delete(resolved_path)
          cli::cli_alert_success("Deleted file: {file_path}")
        }, error = function(e) {
          cli::cli_alert_warning("Could not delete file {file_path}: {e$message}")
        })
      } else if (has_path) {
        cli::cli_alert_warning("File not found on disk: {file_path} (manifest will be cleaned)")
      } else {
        cli::cli_alert_info("No file to delete for concept set {id} (no file path recorded)")
      }

      cli::cli_alert_success("Marked concept set {id}: {label} as deleted (file removed from disk)")

      return(invisible(as.integer(id)))
    },

    # ========== COMBINE CONCEPT SETS METHOD ==========

    #' @description Combine multiple concept sets into a single unified concept set
    #'
    #' Loads multiple concept sets from the manifest as Capr objects, merges them
    #' into a unified concept set using set logic (include, include+descendants, exclude,
    #' exclude+descendants), exports the result as JSON, and registers it in the manifest.
    #'
    #' @param conceptSetIds Integer vector. IDs of concept sets to combine (minimum 2).
    #' @param combinedLabel Character. Display name for the combined concept set.
    #' @param combinedCategory Character. Category for the combined concept set.
    #'   Defaults to `"combined"`.
    #' @param combinedTags Named list. Optional metadata tags for the combined set.
    #'   Defaults to `list()`. A tag `sourceConceptSetIds` is automatically added
    #'   with comma-separated source IDs.
    #' @param stopIfExists Logical. If TRUE (default), raises an error when an
    #'   active concept set with `combinedLabel` is already registered. If FALSE,
    #'   updates the existing concept set in place via `addCaprConceptSet()`'s
    #'   upsert path — it keeps its ID and file path, and `combinedCategory`/
    #'   `combinedTags` replace the registered metadata. Default: TRUE (fail-safe).
    #'
    #' @param conceptSetEntries Data frame. Manifest entry rows (from a query
    #'   method or `tabulateManifest()`) whose `id` column names the concept
    #'   sets to combine. The preferred route: the rows carry their labels, so
    #'   the log says what was combined rather than which ids. Provide this or
    #'   `conceptSetIds`, not both.
    #'
    #' @return Invisible integer. The ID of the newly created (or updated) combined concept set.
    #'
    #' @details
    #' **Processing Steps:**
    #' 1. Validates that all concept set IDs exist and are active
    #' 2. Loads each concept set JSON as a Capr object using `Capr::readConceptSet()`
    #' 3. Combines them using set logic (private helper `combine_capr_concept_sets()`)
    #' 4. Exports combined Capr object to JSON in `json/` directory
    #' 5. Registers the new combined concept set in the manifest
    #' 6. Returns the new concept set ID
    #'
    #' **Concept Set Combination Logic:**
    #' - Includes: All included concepts across sets
    #' - Descendants: All concepts marked with descendants
    #' - Excludes: All excluded concepts (without descendants)
    #' - Exclude+Descendants: All concepts to exclude with descendants
    #'
    #' **Requirements:**
    #' - Capr package must be installed
    #' - All source concept sets must be active and have valid JSON files
    #'
    combineConceptSets = function(conceptSetIds = NULL,
                                  combinedLabel,
                                  combinedCategory = "combined",
                                  combinedTags = list(),
                                  stopIfExists = TRUE,
                                  conceptSetEntries = NULL) {
      if (!requireNamespace("Capr", quietly = TRUE)) {
        cli::cli_abort(c(
          "Package {.pkg Capr} is required for combineConceptSets().",
          i = "Install with: {.code remotes::install_github('ohdsi/Capr')}"
        ))
      }
      
      # Input route policy, matching the cohort builders:
      # - Preferred: `conceptSetEntries`, rows from a query method, which carry
      #   the labels so the log can name what was combined.
      # - Backward compatible: raw `conceptSetIds`.
      use_id_route <- !is.null(conceptSetIds)
      use_entry_route <- !is.null(conceptSetEntries)

      if (use_id_route && use_entry_route) {
        cli::cli_abort("Provide either {.arg conceptSetIds} or {.arg conceptSetEntries}, not both.")
      }

      if (!use_id_route && !use_entry_route) {
        cli::cli_abort("Provide one of {.arg conceptSetIds} or {.arg conceptSetEntries}.")
      }

      if (use_entry_route) {
        conceptSetIds <- private$resolve_multi_entry_ids(
          entries = conceptSetEntries,
          arg_name = "conceptSetEntries",
          min_len = 2L
        )
      } else if (!isTRUE(getOption("picard.suppressIdRouteWarning", FALSE))) {
        cli::cli_warn(c(
          "Using {.arg conceptSetIds} is supported for backward compatibility.",
          i = "Prefer {.arg conceptSetEntries} from manifest query results.",
          i = "Set {.code options(picard.suppressIdRouteWarning = TRUE)} to suppress this warning in automation."
        ))
      }

      # Validation
      checkmate::assert_integerish(conceptSetIds, min.len = 2)
      conceptSetIds <- as.integer(conceptSetIds)
      checkmate::assert_string(combinedLabel, min.chars = 1)
      checkmate::assert_string(combinedCategory, min.chars = 1)
      checkmate::assert_list(combinedTags, names = "named")
      checkmate::assert_flag(stopIfExists)
      
      # Verify all concept set IDs exist
      cli::cli_rule("Combining {length(conceptSetIds)} Concept Sets")
      cli::cli_alert_info("Source IDs: {paste(conceptSetIds, collapse = ', ')}")
      
      for (cs_id in conceptSetIds) {
        cs_def <- self$getConceptSetById(cs_id)
        if (is.null(cs_def)) {
          cli::cli_abort("Concept set {cs_id} not found in manifest")
        }
      }
      
      cli::cli_alert_success("All source concept sets validated")
      
      # Load Capr objects
      cli::cli_alert_info("Loading Capr concept sets...")
      caprList <- list()
      
      for (cs_id in conceptSetIds) {
        cs_def <- self$getConceptSetById(cs_id)
        filePath <- cs_def$getFilePath()
        
        tryCatch({
          caprCs <- Capr::readConceptSet(filePath)
          caprList[[length(caprList) + 1]] <- caprCs
          cli::cli_alert_success("  [{cs_id}] {cs_def$label}")
        }, error = function(e) {
          cli::cli_abort("Failed to load concept set {cs_id} ({cs_def$label}): {e$message}")
        })
      }
      
      # Combine concept sets
      cli::cli_alert_info("Combining concept sets...")
      combinedCaprCs <- tryCatch({
        private$combine_capr_concept_sets(caprList, combinedLabel)
      }, error = function(e) {
        cli::cli_abort("Failed to combine concept sets: {e$message}")
      })
      
      cli::cli_alert_success("Concepts combined successfully")
      
      # Add source IDs to tags
      if (is.null(combinedTags$sourceConceptSetIds)) {
        combinedTags$sourceConceptSetIds <- paste(conceptSetIds, collapse = ",")
      }
      
      # Register combined concept set
      cli::cli_alert_info("Registering combined concept set...")
      new_id <- tryCatch({
        self$addCaprConceptSet(
          caprConceptSet = combinedCaprCs,
          label = combinedLabel,
          category = combinedCategory,
          tags = combinedTags,
          stopIfExists = stopIfExists
        )
      }, error = function(e) {
        cli::cli_abort("Failed to register combined concept set: {e$message}")
      })
      
      cli::cli_rule()
      cli::cli_alert_success(
        "Combined concept set created: ID {new_id} ({combinedLabel})"
      )
      cli::cli_alert_info("Source sets: {paste(conceptSetIds, collapse = ', ')}")
      cli::cli_alert_info("Tags include: sourceConceptSetIds = {paste(conceptSetIds, collapse = ',')}")
      
      invisible(new_id)
    },

    # ========== UPDATE METHODS ==========

    #' @description Update a concept set label
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param newLabel Character. The new label for the concept set.
    #'
    #' @return Invisible NULL.
    updateConceptSetLabel = function(conceptSetId, newLabel) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(newLabel, min.chars = 1)
      private$update_concept_set_def(conceptSetId = conceptSetId, label = newLabel)
      invisible(NULL)
    },

    #' @description Update a concept set category
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param newCategory Character. The new category for the concept set.
    #'
    #' @return Invisible NULL.
    updateConceptSetCategory = function(conceptSetId, newCategory) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(newCategory, min.chars = 1)
      private$update_concept_set_def(conceptSetId = conceptSetId, category = newCategory)
      invisible(NULL)
    },

    #' @description Update concept set tags
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param newTags Named list. The new tags for the concept set.
    #'
    #' @return Invisible NULL.
    updateConceptSetTags = function(conceptSetId, newTags) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_list(newTags, names = "named")
      private$update_concept_set_def(conceptSetId = conceptSetId, tags = newTags)
      invisible(NULL)
    },

    #' @description Remove a specific tag from a concept set
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param tagName Character. The name of the tag to remove.
    #'
    #' @return Invisible NULL. Emits success message if tag was removed, warning if tag was not found.
    removeConceptSetTag = function(conceptSetId, tagName) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(as.integer(conceptSetId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Concept set {conceptSetId} not found or is not active")
      }

      # Parse tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Check if tag exists
      if (!tagName %in% names(current_tags)) {
        cli::cli_alert_warning("Tag '{tagName}' not found in concept set {conceptSetId}")
        return(invisible(NULL))
      }

      # Remove tag
      current_tags[[tagName]] <- NULL

      # Update using existing method
      self$updateConceptSetTags(conceptSetId = conceptSetId, newTags = current_tags)

      cli::cli_alert_success("Removed tag '{tagName}' from concept set {conceptSetId}")
      invisible(NULL)
    },

    #' @description Modify the value of an existing tag
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param tagName Character. The name of the tag to modify.
    #' @param newValue Character. The new value for the tag.
    #'
    #' @return Invisible NULL. Emits success message if tag was modified, error if tag does not exist.
    modifyConceptSetTagValue = function(conceptSetId, tagName, newValue) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)
      checkmate::assert_string(newValue, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(as.integer(conceptSetId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Concept set {conceptSetId} not found or is not active")
      }

      # Parse tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Check if tag exists
      if (!tagName %in% names(current_tags)) {
        cli::cli_abort("Tag '{tagName}' does not exist in concept set {conceptSetId}")
      }

      # Get old value for logging
      old_value <- current_tags[[tagName]]

      # Update tag value
      current_tags[[tagName]] <- newValue

      # Update using existing method
      self$updateConceptSetTags(conceptSetId = conceptSetId, newTags = current_tags)

      cli::cli_alert_success("Modified tag '{tagName}' in concept set {conceptSetId}: {old_value} -> {newValue}")
      invisible(NULL)
    },

    #' @description Add a single tag to a concept set (non-destructive)
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param tagName Character. The name of the tag to add.
    #' @param tagValue Character. The value for the new tag.
    #'
    #' @return Invisible NULL. Emits success message if tag was added.
    addConceptSetTag = function(conceptSetId, tagName, tagValue) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)
      checkmate::assert_string(tagValue, min.chars = 1)

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(as.integer(conceptSetId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Concept set {conceptSetId} not found or is not active")
      }

      # Parse existing tags
      current_tags <- safe_parse_tags(current_tags_json$tags[1])

      # Add new tag (overwrites if already exists)
      current_tags[[tagName]] <- tagValue

      # Update using existing method
      self$updateConceptSetTags(conceptSetId = conceptSetId, newTags = current_tags)

      cli::cli_alert_success("Added tag '{tagName}' to concept set {conceptSetId}")
      invisible(NULL)
    },

    #' @description Get all tags for a specific concept set
    #'
    #' @param conceptSetId Integer. The concept set ID to query.
    #'
    #' @return Named list of tags, or NULL if concept set not found.
    getConceptSetTags = function(conceptSetId) {
      checkmate::assert_int(conceptSetId, lower = 1)

      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(as.integer(conceptSetId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_alert_warning("Concept set {conceptSetId} not found or is not active")
        return(NULL)
      }

      safe_parse_tags(current_tags_json$tags[1])
    },

    #' @description Merge multiple tags into a concept set (non-destructive, additive)
    #'
    #' @param conceptSetId Integer. The concept set ID to update.
    #' @param newTags Named list. The tags to add/merge (overwrites existing keys with same name).
    #'
    #' @return Invisible NULL. Emits success message.
    mergeTagsIntoConceptSet = function(conceptSetId, newTags) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_list(newTags, names = "named")

      # Get current tags
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      current_tags_json <- DBI::dbGetQuery(
        conn,
        "SELECT tags FROM concept_set_manifest WHERE id = ? AND status = 'active'",
        list(as.integer(conceptSetId))
      )

      if (nrow(current_tags_json) == 0) {
        cli::cli_abort("Concept set {conceptSetId} not found or is not active")
      }

      # Parse and merge
      current_tags <- safe_parse_tags(current_tags_json$tags[1])
      merged_tags <- c(current_tags, newTags)  # Vector merge adds/overwrites

      # Update using existing method
      self$updateConceptSetTags(conceptSetId = conceptSetId, newTags = merged_tags)

      cli::cli_alert_success("Merged {length(newTags)} tag(s) into concept set {conceptSetId}")
      invisible(NULL)
    },

    #' @description Get all unique tag names used across the concept set manifest
    #'
    #' @return Character vector of unique tag names, sorted alphabetically.
    listAllUniqueTags = function() {
      manifest_tbl <- self$tabulateManifest()

      if (is.null(manifest_tbl) || nrow(manifest_tbl) == 0) {
        cli::cli_alert_info("No concept sets in manifest")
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

    #' @description Get value of a single tag for a concept set
    #'
    #' @param conceptSetId Integer. The concept set ID to query.
    #' @param tagName Character. The name of the tag to retrieve.
    #'
    #' @return Character. The tag value, or NULL if tag or concept set not found.
    getTagValue = function(conceptSetId, tagName) {
      checkmate::assert_int(conceptSetId, lower = 1)
      checkmate::assert_string(tagName, min.chars = 1)

      tags <- self$getConceptSetTags(conceptSetId)

      if (is.null(tags)) {
        return(NULL)
      }

      if (!tagName %in% names(tags)) {
        cli::cli_alert_warning("Tag '{tagName}' not found in concept set {conceptSetId}")
        return(NULL)
      }

      tags[[tagName]]
    },

    #' @description Rename a tag key across specified concept sets (or all concept sets)
    #'
    #' @param oldTagName Character. The current tag name to rename.
    #' @param newTagName Character. The new tag name.
    #' @param conceptSetIds Integer vector or NULL. If NULL, renames across all concept sets that have this tag.
    #'
    #' @return Invisible tibble with id, old_value showing what was renamed.
    renameTagKey = function(oldTagName, newTagName, conceptSetIds = NULL) {
      checkmate::assert_string(oldTagName, min.chars = 1)
      checkmate::assert_string(newTagName, min.chars = 1)
      checkmate::assert_integerish(conceptSetIds, null.ok = TRUE)

      # If conceptSetIds not provided, find all concept sets with this tag
      if (is.null(conceptSetIds)) {
        cs_entries <- self$queryConceptSetsByTagName(oldTagName)
        if (is.null(cs_entries)) {
          cli::cli_alert_info("No concept sets found with tag '{oldTagName}'")
          return(invisible(tibble::tibble()))
        }
        conceptSetIds <- cs_entries$id
      }

      conceptSetIds <- as.integer(conceptSetIds)
      result <- list()

      cli::cli_rule("Renaming tag '{oldTagName}' -> '{newTagName}'")

      for (csid in conceptSetIds) {
        tags <- self$getConceptSetTags(csid)

        if (!is.null(tags) && oldTagName %in% names(tags)) {
          old_value <- tags[[oldTagName]]

          # Remove old key and add new key with same value
          tags[[oldTagName]] <- NULL
          tags[[newTagName]] <- old_value

          # Update manifest
          self$updateConceptSetTags(conceptSetId = csid, newTags = tags)

          result[[length(result) + 1]] <- list(id = csid, old_value = old_value)
          cli::cli_alert_success("Concept set {csid}: renamed {oldTagName} -> {newTagName}")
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

      cli::cli_rule("Done - renamed tag in {length(result)} concept set(s)")
      invisible(result_tbl)
    },

    #' @description Bulk modify a tag value across concept sets matching an old value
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

      # Find all concept sets with this tag and value
      cs_entries <- self$queryConceptSetsByTagName(tagName)
      if (is.null(cs_entries)) {
        cli::cli_alert_info("No concept sets found with tag '{tagName}'")
        return(invisible(tibble::tibble()))
      }

      result <- list()

      cli::cli_rule("Bulk modifying tag '{tagName}': '{oldValue}' -> '{newValue}'")

      for (i in seq_len(nrow(cs_entries))) {
        csid <- cs_entries$id[i]
        cslabel <- cs_entries$label[i]
        tags <- self$getConceptSetTags(csid)

        if (!is.null(tags) && tagName %in% names(tags) && tags[[tagName]] == oldValue) {
          # Update the tag value
          tags[[tagName]] <- newValue
          self$updateConceptSetTags(conceptSetId = csid, newTags = tags)

          result[[length(result) + 1]] <- list(id = csid, label = cslabel)
          cli::cli_alert_success("Concept set {csid} ({cslabel}): updated")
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

      cli::cli_rule("Done - modified tag in {length(result)} concept set(s)")
      invisible(result_tbl)
    },

    # ========== ATLAS MAINTENANCE METHODS ==========

    #' @description Auto-detect changes to ATLAS concept sets in remote repository
    #'
    #' Queries the manifest for all active ATLAS concept sets (identified by `atlasId` in tags),
    #' fetches their current definitions from ATLAS, computes hashes, and compares against
    #' the stored local hash. Provides a read-only summary of which concept sets have changed
    #' in ATLAS since import. No modifications are made.
    #'
    #' @details
    #' This is the detection phase of the ATLAS maintenance workflow. Use this to identify
    #' which ATLAS concept sets have changed, then optionally call `updateAtlasConceptSets()` to
    #' apply updates. Changes are detected by comparing expression JSON hashes.
    #'
    #' @param atlasConnection An ATLAS connection object with a method `getConceptSetDefinition(conceptSetId)`
    #'   that returns a list with an `expression` element (the CIRCE JSON as a string).
    #'   If `NULL` (default), uses the connection stored via `$setAtlasConnection()`.
    #'   If no connection is available, raises an error.
    #'
    #' @param stopOnError Logical. If TRUE (default), a failed ATLAS fetch
    #'   aborts the sync. If FALSE, the concept set is skipped with a warning and the
    #'   remaining concept sets are still synced.
    #'
    #' @return Invisible tibble with columns:
    #'   - `id`: Concept set ID in the local manifest
    #'   - `label`: Concept set label
    #'   - `atlasId`: ATLAS concept set ID
    #'   - `filePath`: Local path to the JSON file
    #'   - `hasChanged`: Logical, TRUE if remote definition differs from local hash
    #'   - `localHash`: Hash of the stored JSON file
    #'   - `remoteHash`: Hash of the current ATLAS definition
    checkAtlasConceptSets = function(atlasConnection = NULL, stopOnError = TRUE) {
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

      # Query for concept sets with atlasId tag
      atlas_subset <- self$queryConceptSetsByTagName(tagName = "atlasId", tags_format = "json") |>
        dplyr::mutate(
          atlasId = purrr::map_int(tags, ~suppressWarnings(
            as.integer(safe_tag_value(.x, "atlasId", default = NA_integer_))
          ))
        ) |>
        dplyr::select(
          id, atlasId, label, category, hash, file_path
        )

      if (is.null(atlas_subset) || nrow(atlas_subset) == 0) {
        cli::cli_alert_info("No ATLAS concept sets found in manifest")
        return(invisible(NULL))
      }


      res <- vector('list', length = nrow(atlas_subset))
      # go through each atlas concept set row and check if any change to the definition
      for (i in seq_len(nrow(atlas_subset))) {
        row_atlas_id <- atlas_subset$atlasId[i]
        row_label <- atlas_subset$label[i]
        existing_id <- atlas_subset$id[i]
        current_hash <- atlas_subset$hash[i]
        row_file_path <- atlas_subset$file_path[i]

        # Fetch JSON from ATLAS and compare hashes. By default a failed fetch stops
        # the sync, since skipping the concept set would leave the manifest
        # silently out of date
        cs_def <- tryCatch(
          atlasConnection$getConceptSetDefinition(conceptSetId = row_atlas_id),
          error = function(e) {
            if (stopOnError) {
              cli::cli_abort(
                "Failed to fetch ATLAS concept set {row_atlas_id} ({row_label}).",
                parent = e
              )
            }
            cli::cli_warn(c(
              "Failed to fetch ATLAS concept set {row_atlas_id} ({row_label}); skipping it because {.code stopOnError = FALSE}.",
              x = "{conditionMessage(e)}"
            ))
            NULL
          }
        )
        if (is.null(cs_def)) {
          next
        }

        # Hash what the write would actually produce, by performing it against
        # a temp file, rather than simulating it by hand. The previous form
        # appended "\n" to mimic readr::write_lines() -- correct only while
        # that call keeps behaving exactly that way, and silently inverting the
        # comparison if it ever stops.
        tmp_json <- tempfile(fileext = ".json")
        readr::write_lines(cs_def$expression[1], tmp_json)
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
        cli::cli_alert_warning("No ATLAS concept sets could be checked")
        return(invisible(NULL))
      }

      res_final <- do.call('rbind', res) |>
        tibble::as_tibble()

      cli::cli_rule("ATLAS Change Detection Summary ({nrow(res_final)} concept sets(s) checked)")
      print(res_final)

      invisible(res_final)

    },

    #' @description Update ATLAS concept sets with remote definitions
    #'
    #' Fetches current definitions from ATLAS for concept sets that have changed and updates 
    #' the stored JSON files and manifest entries. This is the modification phase that applies 
    #' changes detected by checkAtlasConceptSets().
    #'
    #' @details
    #' This method updates ATLAS concept sets that have changed in the remote repository. It:
    #' - Calls checkAtlasConceptSets() to identify changes
    #' - For each changed concept set: fetches current definition, updates JSON file, updates hash in manifest
    #' - Refreshes the in-memory manifest
    #'
    #' Use `checkAtlasConceptSets()` first to identify which concept sets have changed, then call 
    #' this method to apply updates.
    #'
    #' @param atlasConnection An ATLAS connection object with a method `getConceptSetDefinition(conceptSetId)`.
    #'   If `NULL` (default), uses the connection stored via `$setAtlasConnection()`.
    #'
    #' @param stopOnError Logical. If TRUE (default), a failed ATLAS fetch
    #'   aborts the sync. If FALSE, the concept set is skipped with a warning and the
    #'   remaining concept sets are still synced.
    #'
    #' @return Invisible tibble of concept sets that were updated, with columns:
    #'   id, label, atlasId, filePath, hasChanged, localHash, remoteHash
    updateAtlasConceptSets = function(atlasConnection = NULL, stopOnError = TRUE) {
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

      # Check for changes; NULL means no ATLAS concept sets are registered
      check_atlas_changes <- self$checkAtlasConceptSets(atlasConnection, stopOnError = stopOnError)
      if (!is.null(check_atlas_changes)) {
        check_atlas_changes <- dplyr::filter(check_atlas_changes, hasChanged)
      }

      if (is.null(check_atlas_changes) || nrow(check_atlas_changes) == 0) {
        cli::cli_alert_info("No changed ATLAS concept sets found. All concept sets are current.")
        return(invisible(NULL))
      }

      # Get SQLite connection
            dbPath <- private$.dbPath
      sqlite_conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(sqlite_conn))

      # Header
      cli::cli_rule("ATLAS Concept Set Update")
      cli::cli_alert_info("Updating {nrow(check_atlas_changes)} concept set(s)")

      # Process each changed concept set
      for (i in seq_len(nrow(check_atlas_changes))) {
        row_atlas_id <- check_atlas_changes$atlasId[i]
        row_label <- check_atlas_changes$label[i]
        existing_path <- check_atlas_changes$filePath[i]
        existing_id <- check_atlas_changes$id[i]

        # Fetch JSON from ATLAS. By default a failed fetch stops
        # the sync, since skipping the concept set would leave the manifest
        # silently out of date
        cs_def <- tryCatch(
          atlasConnection$getConceptSetDefinition(conceptSetId = row_atlas_id),
          error = function(e) {
            if (stopOnError) {
              cli::cli_abort(
                "Failed to fetch ATLAS concept set {row_atlas_id} ({row_label}).",
                parent = e
              )
            }
            cli::cli_warn(c(
              "Failed to fetch ATLAS concept set {row_atlas_id} ({row_label}); skipping it because {.code stopOnError = FALSE}.",
              x = "{conditionMessage(e)}"
            ))
            NULL
          }
        )
        if (is.null(cs_def)) {
          next
        }

        expression_json <- cs_def$expression[1]

        # Overwrite the registered JSON in place. Resolve the stored path so the
        # write lands on the registered file regardless of the caller's working
        # directory or which path convention the row uses.
        json_path <- resolve_stored_path(stored_path = existing_path, project_root = private$.projectRoot)
        if (!dir.exists(dirname(json_path))) {
          dir.create(dirname(json_path), recursive = TRUE)
        }
        readr::write_lines(expression_json, json_path)

        # Hash the file that was just written, not a hand-built guess at its
        # contents -- see updateAtlasCohorts() for the reasoning.
        new_hash <- manifest_file_hash(json_path)

        # Update SQLite manifest
        DBI::dbExecute(
          sqlite_conn,
          "UPDATE concept_set_manifest SET hash = ?, updated_at = CURRENT_TIMESTAMP WHERE id = ?",
          list(new_hash, existing_id)
        )

        cli::cli_alert_success("Updated {row_label} (ID {existing_id})")
      }

      # Refresh in-memory manifest
      private$load_manifest_from_db()

      cli::cli_alert_success("All {nrow(check_atlas_changes)} concept set(s) updated successfully")
      invisible(check_atlas_changes)
    },

    #' @description Delete concept-set files that have no manifest row
    #'
    #' @details
    #' The mirror of \code{cleanupMissing()}: that repairs rows with no file,
    #' this removes files with no row. \code{syncManifest()} reports them but
    #' does not delete them -- a file with no row is inert, so the invariant
    #' does not need enforcing by destruction. Only the top level of
    #' \code{json/} is considered; anything nested is support material.
    #'
    #' @param confirm Logical. If FALSE (default), list the files and ask for
    #'   confirmation. Pass TRUE to skip the prompt in automation.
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

    #' @description Clean up missing concept sets from manifest
    #'
    #' @param keep_trace Logical. If TRUE, marks missing as deleted with timestamp (soft delete).
    #'   If FALSE, permanently removes from database (hard delete). Defaults to TRUE.
    #'
    #' @return Invisibly returns NULL. Displays summary of cleanup actions.
    cleanupMissing = function(keep_trace = TRUE) {
      status_df <- self$validateManifest()
      
      # Find missing active concept sets (file doesn't exist but status is active)
      missing_mask <- status_df$status == "active" & !status_df$file_exists
      missing_conceptsets <- status_df[missing_mask, ]
      
      if (nrow(missing_conceptsets) == 0) {
        cli::cli_alert_success("No missing concept sets to clean up")
        return(invisible(NULL))
      }
      
      cli::cli_rule("Cleaning Up Missing Concept Sets")
      cli::cli_alert_info("Found {nrow(missing_conceptsets)} missing concept set file(s)")
      
      for (i in seq_len(nrow(missing_conceptsets))) {
        cs_id <- missing_conceptsets$id[i]
        label <- missing_conceptsets$label[i]
        
        if (keep_trace) {
          self$deleteConceptSet(as.integer(cs_id), confirm = TRUE)
        } else {
          self$permanentlyDeleteConceptSet(cs_id, confirm = TRUE)
        }
      }
      
      cleanup_method <- if (keep_trace) "soft deleted (with trace)" else "hard deleted (permanently)"
      cli::cli_alert_success("Cleanup complete: {nrow(missing_conceptsets)} concept set(s) {cleanup_method}")
      
      invisible(NULL)
    },

    #' Sync the manifest against concept set files on disk
    #'
    #' @description
    #' Scans the \code{json/} subdirectory of the concept sets folder, reconciles it against
    #' the SQLite manifest, and updates both the database and the in-memory list:
    #' \itemize{
    #'   \item Active manifest records whose file no longer exists are soft-deleted.
    #'   \item Existing files whose JSON hash has changed are updated in the manifest.
    #'   \item Orphaned files on disk not in manifest are automatically deleted.
    #' }
    #'
    #' Stored file paths are resolved against the study repository root before any
    #' disk comparison, and hashes are computed from file contents only, so a row
    #' is reported as \code{"hash_updated"} only when the file's contents actually
    #' changed — never because its stored path used an older convention, and
    #' never because its stored hash predates the current hash format. A row
    #' whose hash is merely in the older format, and which still describes its
    #' file exactly, is rewritten and reported as \code{"hash_rebaselined"}
    #' instead. To
    #' Legacy stored paths were rewritten to the repo-root-relative form when the
    #' manifest was migrated to schema v1, so every stored path is a single
    #' convention by the time this method sees it.
    #'
    #' @param orphanAction Character. What to do about concept-set files that have
    #'   no manifest row. \code{"warn"} (the default) reports them and leaves them
    #'   alone; \code{"remove"} deletes them. Prefer \code{$cleanupOrphans()}.
    #'   Only the top level of \code{json/} is scanned.
    #'
    #' @return Data frame with columns: id, label, action
    #'   (\code{"hash_updated"}, \code{"hash_rebaselined"},
    #'    \code{"missing_flagged"}, \code{"unchanged"}, or
    #'    \code{"auto_removed_orphan"}).
    syncManifest = function(orphanAction = c("warn", "remove")) {
      orphanAction <- match.arg(orphanAction)
      
      concept_sets_folder <- private$.manifestDir

      # JSON files currently on disk, as normalized absolute paths. Lockstep
      # with CohortManifest$syncManifest(), which lists json/ and sql/.
      on_disk <- manifest_input_files(fs::path(concept_sets_folder, "json"), "json")

      # Pull current records from the SQLite manifest
      conn <- private$safe_connect()
      on.exit(DBI::dbDisconnect(conn))

      db_records <- DBI::dbGetQuery(
        conn,
        "SELECT id, label, category, tags, file_path, hash, status
         FROM concept_set_manifest
         WHERE status = 'active'"
      )

      # Resolved-absolute form of every stored path, so disk/DB comparisons are
      # independent of which path convention a row was written with.
      if (nrow(db_records) > 0) {
        db_resolved <- purrr::map_chr(
          db_records$file_path,
          ~ as.character(resolve_stored_path(stored_path = .x, project_root = private$.projectRoot))
        )
      } else {
        db_resolved <- character(0)
      }

      # Accumulated as a list and bound once at the end; see the note in
      # CohortManifest$syncManifest().
      result_rows <- list()

      cli::cli_rule("Syncing Concept Set Manifest")

      # ── Step 1: check files already in the manifest ──────────────────────────
      #
      # One transaction around the whole loop: it soft-deletes rows whose file
      # is gone and rehashes rows whose file drifted, and a failure partway used
      # to leave the manifest half-synced. No dependency graph here, so no
      # cascade -- but the pair still wants atomicity. Lockstep with
      # CohortManifest$syncManifest(), which carries the full note on why
      # nothing in here may open a second connection.
      sync_failed <- TRUE
      on.exit(
        {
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

          if (rec_status == "active" && !fs::file_exists(file_path)) {
            result_rows <- c(
              result_rows,
              private$flag_missing_concept_set(rec = rec, conn = conn)
            )
            next
          }

          if (!fs::file_exists(file_path)) {
            next  # already deleted/purged record with missing file - skip
          }

          result_rows <- c(
            result_rows,
            private$refresh_concept_set_hash(
              rec = rec,
              file_path = file_path,
              conn = conn
            )
          )
        }
      })
      sync_failed <- FALSE

      # ── Step 2: Auto-remove orphaned files not in manifest ──────────────────
      # A row with no file is broken; a file with no row is inert. Report by
      # default, remove only when asked. Lockstep with
      # CohortManifest$syncManifest().
      orphaned_files <- on_disk[!(on_disk %in% db_resolved)]

      if (length(orphaned_files) > 0) {
        if (identical(orphanAction, "remove")) {
          removal <- private$remove_orphan_files(orphaned_files)
          result_rows <- c(result_rows, removal$rows)
        } else {
          report_orphan_files(orphaned_files, kind = "concept_set", project_root = private$.projectRoot)
        }
      }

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

      n_updated <- sum(results$action == "hash_updated")
      n_rebaselined <- sum(results$action == "hash_rebaselined")
      n_missing <- sum(results$action == "missing_flagged")
      n_orphan_removed <- sum(results$action == "auto_removed_orphan")
      n_same    <- sum(results$action == "unchanged")

      cli::cli_rule()
      cli::cli_alert_success(
        "Sync complete - Updated: {n_updated} | Missing: {n_missing} | Orphaned removed: {n_orphan_removed} | Unchanged: {n_same}"
      )
      # Reported separately from "Updated": these rows had their stored hash
      # rewritten into the current format, but their definitions did not change.
      if (n_rebaselined > 0) {
        cli::cli_alert_info(
          "Re-baselined {n_rebaselined} hash{?es} to the current format; no definitions changed."
        )
      }

      return(results)
    },

    #' @description Retrieve concept information for all concepts in a concept set
    #'
    #' Fetches the standard concepts included in a concept set from the OMOP vocabulary tables.
    #' The concept set definition (stored as CIRCE JSON) is used to build a query that retrieves
    #' all concept IDs and names matching the set definition. Results are returned as a tibble
    #' with concept identifiers and display names.
    #'
    #' @param conceptSetRef Integer or Character. Concept set reference in the
    #'   manifest. Pass either the manifest ID or the exact concept set label.
    #'   Use \code{tabulateManifest()} to inspect available IDs and labels.
    #'
    #' @return Tibble with columns:
    #'   - \code{conceptId}: Integer, the OMOP concept identifier
    #'   - \code{conceptName}: Character, the concept name from the vocabulary
    #'
    #' @details
    #' **Requirements:**
    #' - ExecutionSettings must be initialized with a valid database connection
    #' - ExecutionSettings must have \code{cdmDatabaseSchema} and optionally \code{tempEmulationSchema} set
    #' - User must have READ access to OMOP concept and concept_ancestor tables
    #'
    #' **Processing:**
    #' 1. Resolves the concept set by manifest ID or exact label
    #' 2. Retrieves the concept set definition (CIRCE JSON)
    #' 3. Builds SQL query using \code{CirceR::buildConceptSetQuery()}
    #' 4. Executes query against the OMOP vocabulary schema
    #' 5. Returns results with concept_id and concept_name columns
    #'
    grabConceptInfoFromSet = function(conceptSetRef) {
      resolved_id <- NULL
      resolved_label <- NULL

      if (checkmate::test_integerish(conceptSetRef, len = 1, lower = 1, any.missing = FALSE)) {
        resolved_id <- as.integer(conceptSetRef)
        cs_def <- self$getConceptSetById(resolved_id)

        if (is.null(cs_def)) {
          cli::cli_abort("Concept set {resolved_id} not found in manifest")
        }
      } else if (checkmate::test_string(conceptSetRef, min.chars = 1)) {
        resolved_label <- conceptSetRef
        cs_defs <- self$getConceptSetsByLabel(labels = resolved_label, matchType = "exact")

        if (is.null(cs_defs) || length(cs_defs) == 0) {
          cli::cli_abort("Concept set label '{resolved_label}' not found in manifest")
        }

        if (length(cs_defs) > 1) {
          cli::cli_abort("Concept set label '{resolved_label}' matched multiple manifest entries")
        }

        cs_def <- cs_defs[[1]]
        resolved_id <- as.integer(cs_def$getId())
      } else {
        cli::cli_abort("conceptSetRef must be a single manifest ID (integer) or exact label (character)")
      }

      resolved_label <- cs_def$label
      
      # Validate ExecutionSettings
      private$validate_execution_settings()

      csJson <- cs_def$getJson()
      cs_sql <- CirceR::buildConceptSetQuery(csJson)

      # Get connection and vocabulary schema from ExecutionSettings
      exec_settings <- private$.executionSettings
      connection <- exec_settings$getConnection()
      
      if (is.null(connection)) {
        exec_settings$connect()
        connection <- exec_settings$getConnection()
      }
      on.exit(exec_settings$disconnect())

      # Wrap in CTE and find included standard concepts
      full_sql <- glue::glue(
        "WITH concepts AS ({cs_sql})\n",
        "SELECT c.concept_id, c.concept_name, c.vocabulary_id, c.domain_id, c.concept_class_id, c.standard_concept, c.concept_code\n",
            "FROM concepts\n",
            "JOIN @vocabulary_database_schema.concept c\n",
            "  ON c.concept_id = concepts.concept_id\n",
            "ORDER BY 1, 2;"
      )

      # Execute query
      conceptInfo <- DatabaseConnector::renderTranslateQuerySql(
        connection,
        full_sql,
        vocabulary_database_schema = exec_settings$cdmDatabaseSchema,
        tempEmulationSchema = exec_settings$tempEmulationSchema,
        snakeCaseToCamelCase = TRUE
      ) 

      # Inform user of retrieval
      n_concepts <- nrow(conceptInfo)
      cli::cli_alert_success(
        "Retrieved {n_concepts} concept(s) for concept set {resolved_id}: {resolved_label}"
      )

      return(conceptInfo)
      
    },

    #' Extract Source Codes for Concept Sets
    #'
    #' @description
    #' Finds source codes from specified vocabularies that map to each concept set's 
    #' standard concepts. Results are exported to a single xlsx file with one sheet 
    #' per concept set, saved in the inputs/conceptSets folder. The function provides 
    #' interactive vocabulary suggestions based on detected concept set domains.
    #'
    #' @param sourceVocabs Character vector. Source vocabulary IDs to search for.
    #'   Valid options: "ICD9CM", "ICD10CM", "HCPCS", "CPT4", "LOINC", "NDC".
    #'   Defaults to c("ICD10CM"). The function will suggest appropriate vocabularies
    #'   based on the domains of your concept sets and, in interactive sessions,
    #'   prompt you to use them. Non-interactive sessions use this value directly.
    #' @param outputFolder Character. Path where the xlsx file will be saved.
    #'   Defaults to "inputs/conceptSets".
    #'
    #' @details
    #' **Vocabulary Suggestion by Domain:**
    #' The function automatically suggests appropriate vocabularies based on concept set domains:
    #' - `condition_occurrence`: ICD10CM, ICD9CM
    #' - `procedure`: HCPCS, CPT4
    #' - `measurement`: LOINC
    #' - `drug_exposure`: NDC
    #' - `observation`: All vocabularies (ICD9CM, ICD10CM, HCPCS, CPT4, LOINC, NDC)
    #' - `device_exposure`: NDC
    #' - `visit_occurrence`: ICD10CM, ICD9CM, HCPCS, CPT4
    #'
    #' Note: These suggestions are based on OMOP CDM conventions. You can override 
    #' with any valid vocabulary combination.
    #'
    #' **Processing Workflow:**
    #' 1. Verifies ExecutionSettings is configured with database connection
    #' 2. Detects domains of all concept sets in the manifest
    #' 3. Displays suggested vocabularies based on detected domains
    #' 4. In interactive sessions, prompts the user to accept or override the
    #'    suggestions; non-interactive sessions keep `sourceVocabs`
    #' 5. Creates a new xlsx workbook
    #' 6. For each concept set in the manifest:
    #'    - Reads the CIRCE JSON definition
    #'    - Builds a concept query selecting standard concepts (using CirceR)
    #'    - Performs SQL join: concepts -> concept_relationship (Maps to) -> source concepts
    #'    - Finds matching source codes in the specified vocabularies
    #'    - Adds results as a new sheet in the xlsx workbook with formatted header
    #'    - Provides status messages for each concept set
    #' 7. Exports combined results to `{outputFolder}/SourceCodeWorkbook.xlsx`
    #' 8. Each sheet contains columns: vocabulary_id, concept_code, concept_name
    #' 9. Sheet headers are styled with blue background and white bold text
    #' 10. Column widths are auto-fitted for readability
    #'
    #' **SQL Query Pattern:**
    #' For each concept set, the following logic is executed:
    #' - CTE selects all standard concepts in the concept set
    #' - Joins to concept_relationship table with relationship_id = 'Maps to'
    #' - Maps relationship finds what source codes map TO standard concepts
    #' - Filters to valid, non-invalid source codes in specified vocabularies
    #' - Results ordered by vocabulary_id and concept_code
    #'
    #' **Requirements:**
    #' - ExecutionSettings must be initialized with a valid database connection
    #' - Vocabulary schema must be accessible from ExecutionSettings
    #' - openxlsx2 package must be installed
    #' - User must have READ permissions on vocabulary tables
    #'
    #' **Error Handling:**
    #' - Displays warnings if any concept set processing fails but continues with others
    #' - Provides clear error messages if database connection is unavailable
    #' - Validates source vocabularies against known vocabulary IDs
    #'
    #' @return Invisibly returns NULL. Saves xlsx file to outputFolder and prints 
    #'   status messages via cli package. Output file is ready to open in Excel or 
    #'   other spreadsheet software.
    #'
    extractSourceCodes = function(sourceVocabs = c("ICD10CM"),
                                  outputFolder = here::here("inputs/conceptSets")) {
      # Validate executionSettings is available
      private$validate_execution_settings()

      # Define valid source vocabularies
      valid_vocabs <- c("ICD9CM", "ICD10CM", "HCPCS", "CPT4", "LOINC", "NDC")

      # Validate sourceVocabs
      checkmate::assert_character(sourceVocabs, min.len = 1)
      invalid_vocabs <- setdiff(sourceVocabs, valid_vocabs)
      if (length(invalid_vocabs) > 0) {
        stop("Invalid source vocabulary: ", paste(invalid_vocabs, collapse = ", "),
             ". Valid options: ", paste(valid_vocabs, collapse = ", "))
      }

      # Collect domains from all concept sets and suggest vocabularies
      domains <- unique(sapply(private$.manifest, function(cs) {
        tags <- cs$tags
        if (!is.null(tags) && "domain" %in% names(tags)) {
          return(tags[["domain"]])
        }
        return(NA_character_)
      }))
      
      domains <- domains[!is.na(domains)]
      
      # Suggest vocabularies based on domains
      if (length(domains) > 0) {
        suggested_vocabs <- unique(unlist(lapply(domains, private$suggest_source_vocabs_for_domain)))
        cli::cli_alert_info("Concept set domains detected: {paste(domains, collapse = ', ')}")
        cli::cli_alert_info("Suggested source vocabularies for these domains: {paste(suggested_vocabs, collapse = ', ')}")
        
        if (interactive()) {
          cli::cli_rule("Source Vocabulary Selection")
          choice <- utils::menu(
            c("Yes", "No"),
            title = "Would you like to use the suggested source vocabularies?"
          )

          if (choice == 1) {
            sourceVocabs <- suggested_vocabs
            cli::cli_alert_success("Using suggested vocabularies: {paste(sourceVocabs, collapse = ', ')}")
          } else {
            cli::cli_alert_info("Using specified vocabularies: {paste(sourceVocabs, collapse = ', ')}")
          }
        } else {
          cli::cli_alert_info("Using specified vocabularies: {paste(sourceVocabs, collapse = ', ')}")
        }
      }

      # Get connection and vocabulary schema from ExecutionSettings
      exec_settings <- private$.executionSettings
      did_connect <- FALSE
      connection <- exec_settings$getConnection()
      if (is.null(connection)) {
        exec_settings$connect()
        connection <- exec_settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          exec_settings$disconnect()
        }
      }, add = TRUE)

      vocab_schema <- exec_settings$cdmDatabaseSchema

      if (is.null(vocab_schema)) {
        stop("ExecutionSettings must have vocabularySchema defined")
      }

      # Check if openxlsx2 is available
      if (!requireNamespace("openxlsx2", quietly = TRUE)) {
        stop("The 'openxlsx2' package is required to extract source codes. Install it with: install.packages('openxlsx2')")
      }

      # Create output file path
      output_file <- fs::path(outputFolder, paste0("SourceCodeWorkbook", ".xlsx"))

      # Create workbook
      wb <- openxlsx2::wb_workbook()

      cli::cli_alert_info("Extracting source codes for {length(private$.manifest)} concept sets...")

      # Process each concept set
      for (i in seq_along(private$.manifest)) {
        concept_set <- private$.manifest[[i]]

        tryCatch({
          cs_label <- concept_set$label
          cs_json <- concept_set$getJson()
          cs_file_path <- concept_set$getFilePath()

          cli::cli_alert_info("[{i}/{length(private$.manifest)}] Processing: {crayon::magenta(cs_label)}")

          # Build CIRCE concept set query
          cs_sql <- CirceR::buildConceptSetQuery(cs_json)

          # Wrap in CTE and join with source codes
          full_sql <- glue::glue(
            "WITH concepts AS ({cs_sql})\n",
            "SELECT c.vocabulary_id, c.concept_code, c.concept_name\n",
            "FROM concepts\n",
            "JOIN @vocabulary_database_schema.concept_relationship cr\n",
            "  ON cr.concept_id_2 = concepts.concept_id\n",
            "  AND relationship_id = 'Maps to'\n",
            "JOIN @vocabulary_database_schema.concept c\n",
            "  ON c.concept_id = cr.concept_id_1\n",
            "  AND c.vocabulary_id IN (@vocabs)\n",
            "  AND c.invalid_reason IS NULL\n",
            "ORDER BY 1, 2;"
          )

          # Format vocabulary list for SQL
          vocabs_sql <- paste0("'", paste(sourceVocabs, collapse = "','"), "'")

          # Execute query
          source_codes <- DatabaseConnector::renderTranslateQuerySql(
            connection,
            full_sql,
            vocabulary_database_schema = vocab_schema,
            vocabs = vocabs_sql
          )

          # Create a valid sheet name (max 31 characters, no special chars)
          sheet_name <- substr(gsub("[^a-zA-Z0-9]", "_", cs_label), 1, 31)

          # Add worksheet to workbook and add data
          wb <- openxlsx2::wb_add_worksheet(wb, sheet = sheet_name)
          wb <- openxlsx2::wb_add_data(wb, sheet = sheet_name, x = source_codes)

          # Format the header row - blue background with white bold text
          header_range <- paste0("A1:", openxlsx2::int2col(ncol(source_codes)), "1")
          wb <- openxlsx2::wb_add_fill(wb, sheet = sheet_name, dims = header_range, color = openxlsx2::wb_color(hex = "FF4472C4"))
          wb <- openxlsx2::wb_add_font(wb, sheet = sheet_name, dims = header_range, bold = TRUE, color = openxlsx2::wb_color(hex = "FFFFFFFF"))

          # Auto-fit columns
          wb <- openxlsx2::wb_set_col_widths(wb, sheet = sheet_name, widths = "auto", cols = 1:ncol(source_codes))

          cli::cli_alert_success(
            "Added {nrow(source_codes)} source codes for {crayon::cyan(cs_label)}"
          )
        }, error = function(e) {
          cli::cli_alert_danger(
            "Error extracting source codes for {concept_set$label}: {e$message}"
          )
        })
      }

      # Save the workbook
      openxlsx2::wb_save(wb, file = output_file, overwrite = TRUE)
      cli::cli_alert_success("Source codes extracted and saved to: {fs::path_rel(output_file)}")

      invisible(NULL)
    },

    #' Extract Included Standard Concepts for Concept Sets
    #'
    #' Finds standard concepts that are included in (map TO) each concept set's included concepts.
    #' Results are exported to a single xlsx file with one sheet per concept set,
    #' saved in the inputs/conceptSets folder.
    #'
    #' @param outputFolder Character. Path where the xlsx file will be saved.
    #'   Defaults to "inputs/conceptSets".
    #'
    #' @details
    #' This function identifies which standard concepts are included in each concept set
    #' by finding the reverse mapping relationship. For each concept set:
    #'
    #' 1. Reads the CIRCE JSON definition
    #' 2. Builds a concept query using CirceR
    #' 3. Joins with concept_relationship via reverse "Maps to" relationship
    #'    (finds what maps TO the concept set concepts)
    #' 4. Filters for standard concepts (standard_concept = 'S')
    #' 5. Adds results to a new sheet in the xlsx workbook
    #' 6. Exports all results to `{outputFolder}/IncludedCodes.xlsx`
    #' 7. Each sheet contains: concept_id, concept_name, vocabulary_id
    #'
    #' **Requirements:**
    #' - ExecutionSettings must be initialized with a valid connection
    #' - Vocabulary schema must be accessible from ExecutionSettings
    #' - openxlsx2 package must be installed
    #'
    #' @return Invisibly returns NULL. Saves xlsx file to outputFolder and prints status messages.
    #'
    extractIncludedCodes = function(outputFolder = here::here("inputs/conceptSets")) {
      # Validate executionSettings is available
      private$validate_execution_settings()

      # Check if openxlsx2 is available
      if (!requireNamespace("openxlsx2", quietly = TRUE)) {
        stop("openxlsx2 package is required for extractIncludedCodes. Install with: install.packages('openxlsx2')")
      }

      # Create output file path
      output_file <- fs::path(outputFolder, "IncludedCodes.xlsx")

      # Create workbook
      wb <- openxlsx2::wb_workbook()

      cli::cli_alert_info("Extracting included codes for {length(private$.manifest)} concept sets...")

      # Get connection and vocabulary schema from ExecutionSettings
      exec_settings <- private$.executionSettings
      did_connect <- FALSE
      connection <- exec_settings$getConnection()
      if (is.null(connection)) {
        exec_settings$connect()
        connection <- exec_settings$getConnection()
        did_connect <- TRUE
      }
      on.exit({
        if (did_connect) {
          exec_settings$disconnect()
        }
      }, add = TRUE)

      vocab_schema <- exec_settings$cdmDatabaseSchema

      if (is.null(vocab_schema)) {
        stop("No vocabulary database schema specified in ExecutionSettings")
      }

      # Process each concept set
      for (i in seq_along(private$.manifest)) {
        concept_set <- private$.manifest[[i]]

        tryCatch({
          cs_label <- concept_set$label
          cs_json <- concept_set$getJson()
          cs_file_path <- concept_set$getFilePath()

          cli::cli_alert_info("[{i}/{length(private$.manifest)}] Processing: {crayon::magenta(cs_label)}")

          # Build CIRCE concept set query
          cs_sql <- CirceR::buildConceptSetQuery(cs_json)

          # Wrap in CTE and find included standard concepts
          full_sql <- glue::glue(
            "WITH concepts AS ({cs_sql})\n",
            "SELECT c.concept_id, c.concept_name, c.vocabulary_id\n",
            "FROM concepts\n",
            "JOIN @vocabulary_database_schema.concept_relationship cr\n",
            "  ON cr.concept_id_2 = concepts.concept_id\n",
            "  AND relationship_id = 'Maps to'\n",
            "JOIN @vocabulary_database_schema.concept c\n",
            "  ON c.concept_id = cr.concept_id_1\n",
            "  AND c.standard_concept = 'S'\n",
            "ORDER BY 1, 2;"
          )

          # Execute query
          included_codes <- DatabaseConnector::renderTranslateQuerySql(
            connection,
            full_sql,
            vocabulary_database_schema = vocab_schema
          )

          # Create a valid sheet name (max 31 characters, no special chars)
          sheet_name <- substr(gsub("[^a-zA-Z0-9]", "_", cs_label), 1, 31)

          # Add worksheet to workbook and add data
          wb <- openxlsx2::wb_add_worksheet(wb, sheet = sheet_name)
          wb <- openxlsx2::wb_add_data(wb, sheet = sheet_name, x = included_codes)

          # Format the header row - green background with white bold text
          header_range <- paste0("A1:", openxlsx2::int2col(ncol(included_codes)), "1")
          wb <- openxlsx2::wb_add_fill(wb, sheet = sheet_name, dims = header_range, color = openxlsx2::wb_color(hex = "FF70AD47"))
          wb <- openxlsx2::wb_add_font(wb, sheet = sheet_name, dims = header_range, bold = TRUE, color = openxlsx2::wb_color(hex = "FFFFFFFF"))

          # Auto-fit columns
          wb <- openxlsx2::wb_set_col_widths(wb, sheet = sheet_name, widths = "auto", cols = 1:ncol(included_codes))

          cli::cli_alert_success(
            "Added {nrow(included_codes)} included codes for {crayon::cyan(cs_label)}"
          )
        }, error = function(e) {
          cli::cli_alert_danger(
            "Error extracting included codes for {concept_set$label}: {e$message}"
          )
        })
      }

      # Save the workbook
      openxlsx2::wb_save(wb, file = output_file, overwrite = TRUE)
      cli::cli_alert_success("Included codes extracted and saved to: {fs::path_rel(output_file)}")

      invisible(NULL)
    }
  )
)
