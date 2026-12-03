#' CohortDef R6 Class
#'
#' An R6 class that stores key information about cohorts managed by the CohortManifest.
#' Each CohortDef is a pointer to a file on disk (JSON or SQL) with associated metadata.
#'
#' @details
#' The CohortDef class manages cohort metadata and SQL generation.
#' Upon initialization, it loads and validates cohort definitions from either
#' JSON (CIRCE format) or SQL files, and creates a hash to uniquely identify
#' the generated SQL.
#'
#' @section The two hashes:
#' A `CohortDef` carries two hashes, and they answer different questions.
#'
#' * `getFileHash()` is the byte-exact SHA256 of the file on disk. It is the
#'   value stored in the manifest `hash` column, and it answers *did the
#'   registered file change* — so it moves on a line-ending flip or a
#'   whitespace reformat, which is what makes `syncManifest()`'s drift
#'   detection meaningful.
#' * `getSqlHash()` is the SHA256 of the rendered SQL with line endings
#'   normalized. It answers *did the cohort this file defines change* — so it
#'   is stable across a reformat, and it is what gates cohort regeneration in
#'   the DBMS and task reruns.
#'
#' For a `.sql` cohort — and for every `derived` cohort, which is a `.sql` file
#' under `inputs/cohorts/derived/` — the file content *is* the rendered SQL.
#' These two hashes were therefore byte-identical, and the two-signal design
#' existed only for CIRCE/JSON cohorts. Normalizing line endings in the SQL
#' hash (and only there) separated them: a CRLF rewrite of a `.sql` cohort now
#' moves the file hash and leaves the SQL hash alone, which is exactly the
#' intended meaning of each. They are not interchangeable and are never
#' compared to one another.
#'
#' One consequence is worth knowing: for a JSON cohort the SQL hash tracks the
#' **renderer**, not just the file. A CirceR upgrade that changes its generated
#' SQL will move every JSON cohort's SQL hash with no file change, regenerating
#' every cohort and rerunning every task. That is correct — the SQL really did
#' change — but picard does not currently record which CirceR version produced
#' a stored checksum, so the cause is not attributable after the fact.
#'
#' @export
CohortDef <- R6::R6Class(
  classname = "CohortDef",
  private = list(
    .label = NULL,
    .category = NULL,
    .tags = NULL,
    .filePath = NULL,
    .fileHash = NULL,
    .sql = NULL,
    .sqlHash = NULL,
    .id = NULL,
    .sourceType = NULL,
    .cohortType = "circe",

    # Load SQL from file
    load_sql_from_file = function(filePath) {
      if (!file.exists(filePath)) {
        stop("File does not exist: ", filePath)
      }

      file_ext <- tolower(tools::file_ext(filePath))

      if (file_ext == "sql") {
        # Load SQL file directly
        private$.sql <- readr::read_file(filePath)
      } else if (file_ext == "json") {
        # Load and validate JSON as CIRCE cohort
        json_content <- readr::read_file(filePath)
        # Validate JSON is valid CIRCE using CirceR
        tryCatch(
          CirceR::cohortExpressionFromJson(json_content),
          error = function(e) {
            stop("JSON file is not valid CIRCE format: ", filePath, "\nError: ", e$message)
          }
        )

        # Render JSON to SQL
        private$.sql <- CirceR::buildCohortQuery(json_content, options = CirceR::createGenerateOptions(generateStats = TRUE))
      } else {
        stop("File must be either .sql or .json, got: .", file_ext)
      }

      # Both hashes come from the shared producers in manifest_hash.R, which is
      # the only place in the package that decides what a hash is. The file
      # hash is byte-exact, because it is the value stored in the manifest
      # `hash` column and drift detection has to see a CRLF rewrite. The SQL
      # hash is line-ending normalized, because it gates cohort regeneration
      # and a whitespace-only change renders the same cohort.
      private$.fileHash <- manifest_file_hash(filePath)
      private$.sqlHash <- manifest_sql_hash(private$.sql)
    }
  ),

  public = list(
    #' @description Initialize a new CohortDef
    #'
    #' @param label Character. The common name of the cohort.
    #' @param category Character. Required classification (e.g., 'target', 'exposure', 'outcome').
    #' @param sourceType Character. Provenance: 'atlas', 'capr', 'circe', 'sql', or 'derived'.
    #' @param tags List. A named list of tags that give metadata about the cohort.
    #' @param filePath Character. Path to the cohort file in inputs/cohorts folder (can be .json or .sql).
    initialize = function(label, category, sourceType, tags = list(), filePath) {
      checkmate::assert_string(x = label, min.chars = 1)
      checkmate::assert_string(x = category, min.chars = 1)
      checkmate::assert_choice(x = sourceType, choices = c("atlas", "capr", "circe", "sql", "derived"))
      checkmate::assert_list(x = tags, names = "named")
      checkmate::assert_file_exists(x = filePath)

      private$.label <- label
      private$.category <- category
      private$.sourceType <- sourceType
      private$.tags <- tags
      # Store an absolute path so every downstream file read (hashing, SQL
      # rendering, Capr round-trips) is independent of the caller's working
      # directory. Callers that need a repo-relative path for display use
      # getDisplayPath(root).
      private$.filePath <- as.character(fs::path_norm(fs::path_abs(filePath)))

      # Load SQL and generate hash
      private$load_sql_from_file(private$.filePath)

      # Cohort ID will be assigned later when listed within the CohortManifest
      private$.id <- NA_integer_
    },

    #' Get the file path
    #'
    #' @return Character. Absolute path to the cohort file — safe to read
    #'   regardless of the current working directory.
    getFilePath = function() {
      private$.filePath
    },

    #' Get the file path for display
    #'
    #' @param root Character or NULL. Study repository root. When supplied, the
    #'   path is returned relative to it (the form stored in the manifest);
    #'   otherwise the absolute path is returned.
    #'
    #' @return Character. A human-facing path.
    getDisplayPath = function(root = NULL) {
      if (is.null(root)) {
        return(private$.filePath)
      }
      checkmate::assert_string(root, min.chars = 1)
      as.character(fs::path_rel(private$.filePath, start = fs::path_abs(root)))
    },

    #' Get the generated SQL
    #'
    #' @return Character. The SQL definition of the cohort.
    getSql = function() {
      private$.sql
    },

    #' Get the file hash
    #'
    #' @return Character. Prefixed SHA256 hash of the raw bytes of the file on
    #'   disk (`sha256:<hex>`). This is the value stored in the manifest
    #'   `hash` column.
    getFileHash = function() {
      private$.fileHash
    },

    #' Get the SQL hash
    #'
    #' @return Character. Prefixed SHA256 hash of the rendered SQL definition
    #'   with line endings normalized to `\n` (`sha256:<hex>`). Distinct from
    #'   `getFileHash()` even for a `.sql` cohort, whose file content and
    #'   rendered SQL are the same string.
    getSqlHash = function() {
      private$.sqlHash
    },

    #' Get the cohort ID
    #'
    #' @return Integer. The cohort ID, or NA_integer_ if not set.
    getId = function() {
      private$.id
    },

    #' Set the cohort ID (internal use)
    #'
    #' @param id Integer. The cohort ID to set.
    setId = function(id) {
      checkmate::assert_int(x = id)
      private$.id <- id
    },

    #' Format tags as string
    #'
    #' @return Character. Tags formatted as "name: value | name: value".
    formatTagsAsString = function() {
      if (length(private$.tags) == 0) {
        return("")
      }
      tags_str <- mapply(
        function(name, value) {
          paste0(name, ": ", value)
        },
        names(private$.tags),
        private$.tags,
        SIMPLIFY = TRUE
      )
      paste(tags_str, collapse = " | ")
    },

    #' Get the cohort type
    #'
    #' @return Character. One of 'circe', 'custom', 'custom_derived', 'subset', 'union', 'complement', 'composite', 'oprior', 'tprior', 'censor'.
    getCohortType = function() {
      private$.cohortType
    },

    #' Set the cohort type (internal use)
    #'
    #' @param cohortType Character. One of 'circe', 'custom', 'custom_derived', 'subset', 'union', 'complement', 'composite', 'oprior', 'tprior', 'censor'.
    setCohortType = function(cohortType) {
      checkmate::assert_choice(x = cohortType, choices = c("circe", "custom", "custom_derived", "subset", "union", "complement", "composite", "oprior", "tprior", "censor"))
      private$.cohortType <- cohortType
    },

    #' Get the source type
    #'
    #' @return Character. One of 'atlas', 'capr', 'sql', 'derived'.
    getSourceType = function() {
      private$.sourceType
    },

    #' Get the category
    #'
    #' @return Character. The cohort category (e.g., 'target', 'exposure', 'outcome').
    getCategory = function() {
      private$.category
    },

    #' Set the category
    #'
    #' @param category Character. The cohort category.
    setCategory = function(category) {
      checkmate::assert_string(x = category, min.chars = 1)
      private$.category <- category
    }
  ),

  active = list(

    #' @field label character to set the label to. If missing, returns the current label.
    label = function(label) {
      if (missing(label)) {
        private[[".label"]]
      } else {
        checkmate::assert_string(x = label, min.chars = 1)
        private[[".label"]] <- label
      }
    },

    #' @field tags list of the values to set the tags to. If missing, returns the current tags.
    tags = function(tags) {
      if (missing(tags)) {
        private[[".tags"]]
      } else {
        checkmate::assert_list(x = tags, names = "named")
        private[[".tags"]] <- tags
      }
    },

    #' @field category character to set the category to. If missing, returns the current category.
    category = function(category) {
      if (missing(category)) {
        private[[".category"]]
      } else {
        checkmate::assert_string(x = category, min.chars = 1)
        private[[".category"]] <- category
      }
    }
  )
)