#' ConceptSetDef R6 Class
#'
#' An R6 class that stores key information about OHDSI CIRCE concept sets that need to be
#' managed in a study.
#'
#' @details
#' The ConceptSetDef class manages concept set metadata, JSON definitions, and domain information.
#' Upon initialization, it loads and validates concept set definitions from CIRCE JSON files,
#' creates a hash to uniquely identify the generated JSON, and stores domain and source concept information.
#'
#' @export
ConceptSetDef <- R6::R6Class(
  classname = "ConceptSetDef",
  private = list(
    .label = NULL,
    .category = NULL,
    .tags = NULL,
    .filePath = NULL,
    .json = NULL,
    .hash = NULL,
    .id = NULL,

    # Load JSON from file
    load_json_from_file = function(filePath) {
      if (!file.exists(filePath)) {
        stop("File does not exist: ", filePath)
      }

      file_ext <- tolower(tools::file_ext(filePath))

      if (file_ext != "json") {
        stop("Concept set file must be .json, got: .", file_ext)
      }

      # Load and validate JSON as CIRCE concept set
      json_content <- readr::read_file(filePath)

      # Validate JSON is valid CIRCE using CirceR
      tryCatch(
        CirceR::conceptSetExpressionFromJson(json_content),
        error = function(e) {
          stop("JSON file is not valid CIRCE concept set format: ", filePath, "\nError: ", e$message)
        }
      )

      # Store JSON string
      private$.json <- json_content

      # Hash the file's bytes through the shared producer in manifest_hash.R,
      # which is the only place in the package that decides what a hash is.
      # This is the value stored in the manifest `hash` column, so it is
      # byte-exact rather than canonicalized -- drift detection has to see a
      # reformat of the registered file.
      private$.hash <- manifest_file_hash(filePath)
    }
  ),

  public = list(
    #' @description Initialize a new ConceptSetDef
    #'
    #' @param label Character. The common name of the concept set.
    #' @param category Character. The category for this concept set.
    #' @param tags List. A named list of tags that give metadata about the concept set.
    #' @param filePath Character. Path to the concept set JSON file in inputs/conceptSet folder.
    initialize = function(label, category = "init", tags = list(), filePath) {
      checkmate::assert_string(x = label, min.chars = 1)
      checkmate::assert_string(x = category, min.chars = 1)
      checkmate::assert_list(x = tags, names = "named")
      checkmate::assert_file_exists(x = filePath)

      # Validate category...this is wrong this is validation for domain not category
      # valid_categories <- c("drug_exposure", "condition_occurrence", "measurement", "procedure", 
      #   "observation", "device_exposure", "visit_occurrence", "init")
      # if (!(category %in% valid_categories)) {
      #   stop("Invalid category '", category, "'. Valid categories: ", paste(valid_categories, collapse = ", "))
      # }
      
      private$.label <- label
      private$.category <- category
      private$.tags <- tags
      # Store an absolute path so every downstream file read (hashing, JSON
      # validation, Capr round-trips) is independent of the caller's working
      # directory. Callers that need a repo-relative path for display use
      # getDisplayPath(root).
      private$.filePath <- as.character(fs::path_norm(fs::path_abs(filePath)))

      # Load JSON and generate hash
      private$load_json_from_file(private$.filePath)

      # Concept set ID will be assigned later when listed within the ConceptSetManifest
      private$.id <- NA_integer_
    },

    #' Get the file path
    #'
    #' @return Character. Absolute path to the concept set file — safe to read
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

    #' Get the concept set JSON
    #'
    #' @return Character. The JSON definition of the concept set.
    getJson = function() {
      private$.json
    },

    #' Get the JSON hash
    #'
    #' @return Character. Prefixed SHA256 hash of the raw bytes of the concept
    #'   set JSON file on disk (`sha256:<hex>`). This is the value stored in the
    #'   manifest `hash` column.
    getHash = function() {
      private$.hash
    },

    #' Get the concept set ID
    #'
    #' @return Integer. The concept set ID, or NA_integer_ if not set.
    getId = function() {
      private$.id
    },

    #' Set the concept set ID (internal use)
    #'
    #' @param id Integer. The concept set ID to set.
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

    #' @field category character to set the category to. If missing, returns the current category.
    category = function(category) {
      if (missing(category)) {
        private[[".category"]]
      } else {
        checkmate::assert_string(x = category, min.chars = 1)
        valid_categories <- c("drug_exposure", "condition_occurrence", "measurement", "procedure", 
          "observation", "device_exposure", "visit_occurrence", "init")
        checkmate::assert_choice(x = category, choices = valid_categories)
        private[[".category"]] <- category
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
    }
  )
)
