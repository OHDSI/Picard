# Manifest table schemas by Picard schema version. Add a new named version
# here when a release changes either manifest's persisted columns.
manifest_schema_registry <- list(
  "0" = list(
    concept_set_manifest = c(
      id = "INTEGER PRIMARY KEY",
      label = "TEXT NOT NULL",
      category = "TEXT NOT NULL",
      tags = "TEXT",
      file_path = "TEXT NOT NULL",
      hash = "TEXT NOT NULL",
      status = "TEXT DEFAULT 'active'",
      created_at = "DATETIME DEFAULT CURRENT_TIMESTAMP",
      updated_at = "DATETIME DEFAULT CURRENT_TIMESTAMP",
      deleted_at = "DATETIME DEFAULT NULL"
    ),
    cohort_manifest = c(
      id = "INTEGER PRIMARY KEY",
      label = "TEXT NOT NULL",
      category = "TEXT NOT NULL",
      tags = "TEXT",
      file_path = "TEXT NOT NULL",
      hash = "TEXT NOT NULL",
      source_type = "TEXT NOT NULL",
      cohort_type = "TEXT NOT NULL",
      depends_on = "TEXT",
      dependency_rule = "TEXT",
      status = "TEXT DEFAULT 'active'",
      created_at = "DATETIME DEFAULT CURRENT_TIMESTAMP",
      updated_at = "DATETIME DEFAULT CURRENT_TIMESTAMP",
      deleted_at = "DATETIME DEFAULT NULL"
    )
  )
)

manifest_schema_current_version <- 0L
manifest_version_metadata_key <- "picard_manifest_version"

manifest_schema_definition <- function(table_name, version = manifest_schema_current_version) {
  checkmate::assert_string(table_name, min.chars = 1)
  checkmate::assert_int(version, lower = 0L)

  version_schema <- manifest_schema_registry[[as.character(version)]]
  if (is.null(version_schema)) {
    cli::cli_abort("Unsupported manifest schema version: {version}.")
  }

  definition <- version_schema[[table_name]]
  if (is.null(definition)) {
    cli::cli_abort("No schema for table {.val {table_name}} at manifest version {version}.")
  }

  return(definition)
}

manifest_create_table <- function(conn, table_name, version = manifest_schema_current_version) {
  definition <- manifest_schema_definition(table_name, version)
  column_definitions <- paste0(names(definition), " ", unname(definition))
  columns_sql <- paste(column_definitions, collapse = ",\n  ")
  create_sql <- paste0(
    "CREATE TABLE IF NOT EXISTS ", table_name, " (\n  ", columns_sql, "\n)"
  )

  DBI::dbExecute(conn, create_sql)

  return(invisible(NULL))
}

manifest_register_schema_version <- function(conn, table_name) {
  expected_columns <- names(manifest_schema_definition(table_name, version = 0L))
  metadata_exists <- DBI::dbExistsTable(conn, "picard_meta")
  stored_version <- NULL

  if (metadata_exists) {
    metadata_columns <- DBI::dbGetQuery(conn, "PRAGMA table_info(picard_meta)")$name
    if (!all(c("key", "value") %in% metadata_columns)) {
      cli::cli_abort("The Picard metadata table has an unsupported structure.")
    }

    version_row <- DBI::dbGetQuery(
      conn,
      "SELECT value FROM picard_meta WHERE key = ?",
      list(manifest_version_metadata_key)
    )

    if (nrow(version_row) > 0) {
      stored_version <- suppressWarnings(as.integer(version_row$value[[1]]))
      if (is.na(stored_version) || stored_version < 0L) {
        cli::cli_abort("The stored Picard manifest version is invalid.")
      }

      if (stored_version > manifest_schema_current_version) {
        cli::cli_abort(
          "This database uses Picard manifest schema version {stored_version}, but this version of picard only supports version {manifest_schema_current_version}."
        )
      }
    }
  }

  schema_info <- DBI::dbGetQuery(conn, paste0("PRAGMA table_info(", table_name, ")"))
  actual_columns <- schema_info$name
  if (!identical(sort(actual_columns), sort(expected_columns))) {
    cli::cli_abort(c(
      "Unsupported schema for manifest table {.val {table_name}}.",
      "i" = "Expected v0 columns: {paste(expected_columns, collapse = ', ')}.",
      "i" = "Found: {paste(actual_columns, collapse = ', ')}."
    ))
  }

  if (is.null(stored_version)) {
    DBI::dbWithTransaction(conn, {
      DBI::dbExecute(
        conn,
        "CREATE TABLE IF NOT EXISTS picard_meta (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL,
          updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
        )"
      )
      DBI::dbExecute(
        conn,
        "INSERT INTO picard_meta (key, value) VALUES (?, ?)",
        list(manifest_version_metadata_key, "0")
      )
    })
  }

  return(invisible(0L))
}