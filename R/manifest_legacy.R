# Manifest table schemas by Picard schema version. Add a new named version
# here when a release changes either manifest's persisted columns.
manifest_schema_registry <- list(
  concept_set_manifest = list(
    "0" = c(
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
    )
  ),
  cohort_manifest = list(
    "0" = c(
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

manifest_migration_registry <- list(
  concept_set_manifest = list(),
  cohort_manifest = list()
)

# These keys identify the manifest schema version and most recent baseline or
# migration recorded in each SQLite database's picard_meta table.
manifest_version_metadata_key <- "picard_manifest_version"
manifest_migration_metadata_key <- "picard_manifest_migration_id"

# Return the registered versions for a manifest after checking that numbering
# starts at zero and has no gaps.
manifest_schema_versions <- function(table_name) {
  checkmate::assert_string(table_name, min.chars = 1)

  table_versions <- manifest_schema_registry[[table_name]]
  if (is.null(table_versions)) {
    cli::cli_abort("No manifest schema registry for table {.val {table_name}}.")
  }

  versions <- suppressWarnings(as.integer(names(table_versions)))
  if (length(versions) == 0L || anyNA(versions) || any(versions < 0L)) {
    cli::cli_abort("Manifest schema versions must be non-negative integers.")
  }

  versions <- sort(unique(versions))
  if (!identical(versions, seq.int(0L, max(versions)))) {
    cli::cli_abort("Manifest schema versions must be contiguous and start at 0.")
  }

  return(versions)
}

# Return the highest schema version currently registered for this manifest.
manifest_schema_current_version <- function(table_name) {
  versions <- manifest_schema_versions(table_name)
  current_version <- max(versions)
  return(current_version)
}

# Return the ordered column definitions for one manifest table and version.
manifest_schema_definition <- function(
  table_name,
  version = manifest_schema_current_version(table_name)
) {
  checkmate::assert_string(table_name, min.chars = 1)
  checkmate::assert_int(version, lower = 0L)

  manifest_schema_versions(table_name)
  version_schema <- manifest_schema_registry[[table_name]][[as.character(version)]]
  if (is.null(version_schema)) {
    cli::cli_abort(
      "Unsupported schema version {version} for manifest table {.val {table_name}}."
    )
  }

  return(version_schema)
}

# Create a missing manifest table from its registered definition. Existing
# tables are left untouched; their columns are checked by the migration runner.
manifest_create_table <- function(conn, table_name, version = NULL) {
  if (is.null(version)) {
    version <- manifest_schema_current_version(table_name)
  }

  definition <- manifest_schema_definition(table_name, version)
  column_definitions <- paste0(names(definition), " ", unname(definition))
  columns_sql <- paste(column_definitions, collapse = ",\n  ")
  create_sql <- paste0(
    "CREATE TABLE IF NOT EXISTS ", table_name, " (\n  ", columns_sql, "\n)"
  )

  DBI::dbExecute(conn, create_sql)

  return(invisible(NULL))
}

# Compare a table's column names with the registered version and abort when
# they do not match. Column types, constraints, and defaults are not inspected.
manifest_validate_schema <- function(conn, table_name, version) {
  expected_columns <- names(manifest_schema_definition(table_name, version))
  schema_info <- DBI::dbGetQuery(conn, paste0("PRAGMA table_info(", table_name, ")"))
  actual_columns <- schema_info$name

  if (!identical(sort(actual_columns), sort(expected_columns))) {
    cli::cli_abort(c(
      "Unsupported schema for manifest table {.val {table_name}}.",
      "i" = "Expected v{version} columns: {paste(expected_columns, collapse = ', ')}.",
      "i" = "Found: {paste(actual_columns, collapse = ', ')}."
    ))
  }

  return(invisible(NULL))
}

# Infer a legacy schema version from its column names. When layouts are shared
# by multiple versions, choose the oldest match so later migrations are not skipped.
manifest_detect_schema_version <- function(table_name, actual_columns) {
  versions <- manifest_schema_versions(table_name)
  matches <- versions[purrr::map_lgl(
    versions,
    function(version) {
      expected_columns <- names(manifest_schema_definition(table_name, version))
      identical(sort(actual_columns), sort(expected_columns))
    }
  )]

  if (length(matches) == 0L) {
    return(NULL)
  }

  detected_version <- min(matches)
  return(detected_version)
}

# Insert or replace one Picard metadata value and refresh its timestamp.
manifest_write_metadata <- function(conn, key, value) {
  DBI::dbExecute(
    conn,
    "INSERT OR REPLACE INTO picard_meta (key, value, updated_at)
     VALUES (?, ?, CURRENT_TIMESTAMP)",
    list(key, as.character(value))
  )

  return(invisible(NULL))
}

# Create the per-database key/value table used to store Picard schema metadata.
manifest_create_metadata_table <- function(conn) {
  DBI::dbExecute(
    conn,
    "CREATE TABLE IF NOT EXISTS picard_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL,
      updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
    )"
  )

  return(invisible(NULL))
}

# Read the stored manifest schema version, returning NULL when the metadata or
# version entry is absent and aborting when its structure or value is invalid.
manifest_read_schema_version <- function(conn) {
  metadata_exists <- DBI::dbExistsTable(conn, "picard_meta")

  if (!metadata_exists) {
    return(NULL)
  }

  metadata_columns <- DBI::dbGetQuery(conn, "PRAGMA table_info(picard_meta)")$name
  if (!all(c("key", "value") %in% metadata_columns)) {
    cli::cli_abort("The Picard metadata table has an unsupported structure.")
  }

  version_row <- DBI::dbGetQuery(
    conn,
    "SELECT value FROM picard_meta WHERE key = ?",
    list(manifest_version_metadata_key)
  )

  if (nrow(version_row) == 0L) {
    return(NULL)
  }

  if (nrow(version_row) > 1L) {
    cli::cli_abort("The Picard manifest version metadata is ambiguous.")
  }

  stored_version <- suppressWarnings(as.integer(version_row$value[[1]]))
  if (is.na(stored_version) || stored_version < 0L) {
    cli::cli_abort("The stored Picard manifest version is invalid.")
  }

  return(stored_version)
}

# Bring a manifest database to its highest registered version. Unstamped
# databases are identified by their columns and stamped as a baseline; each
# later migration and its version/provenance update commit in one transaction.
manifest_migrate_schema <- function(conn, table_name) {
  versions <- manifest_schema_versions(table_name)
  current_version <- max(versions)
  stored_version <- manifest_read_schema_version(conn)

  schema_info <- DBI::dbGetQuery(conn, paste0("PRAGMA table_info(", table_name, ")"))
  actual_columns <- schema_info$name

  if (is.null(stored_version)) {
    stored_version <- manifest_detect_schema_version(table_name, actual_columns)
    if (is.null(stored_version)) {
      manifest_validate_schema(conn, table_name, 0L)
    }

    DBI::dbWithTransaction(conn, {
      manifest_create_metadata_table(conn)
      manifest_write_metadata(conn, manifest_version_metadata_key, stored_version)
      manifest_write_metadata(
        conn,
        manifest_migration_metadata_key,
        paste0("baseline_v", stored_version)
      )
    })
  } else {
    if (stored_version > current_version) {
      cli::cli_abort(
        "This database uses Picard manifest schema version {stored_version}, but this version of picard only supports version {current_version}."
      )
    }

    if (!stored_version %in% versions) {
      cli::cli_abort(
        "Picard manifest schema version {stored_version} is not registered for {.val {table_name}}."
      )
    }

    manifest_validate_schema(conn, table_name, stored_version)
  }

  while (stored_version < current_version) {
    target_version <- stored_version + 1L
    migration <- manifest_migration_registry[[table_name]][[as.character(target_version)]]
    if (is.null(migration)) {
      cli::cli_abort(
        "No migration is registered for {.val {table_name}} from v{stored_version} to v{target_version}."
      )
    }

    DBI::dbWithTransaction(conn, {
      migration(conn)
      manifest_validate_schema(conn, table_name, target_version)
      manifest_write_metadata(conn, manifest_version_metadata_key, target_version)
      manifest_write_metadata(
        conn,
        manifest_migration_metadata_key,
        paste0(table_name, "_v", stored_version, "_to_v", target_version)
      )
    })

    stored_version <- target_version
  }

  invisible(current_version)
}