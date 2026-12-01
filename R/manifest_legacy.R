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

# v1 changes no columns -- it rewrites `file_path` values to the repo-root-relative
# convention (#159). Registered by assignment rather than retyping v0's column
# list, so the two cannot drift. `manifest_detect_schema_version()` picks the
# oldest version matching a layout, so an unstamped legacy database is detected
# as v0 and the v1 migration still runs.
manifest_schema_registry$concept_set_manifest[["1"]] <-
  manifest_schema_registry$concept_set_manifest[["0"]]
manifest_schema_registry$cohort_manifest[["1"]] <-
  manifest_schema_registry$cohort_manifest[["0"]]

# Resolve a pre-v1 stored path, tolerating every convention manifests have used:
# absolute, repo-root-relative, and manifest-folder-relative (`json/x.json`,
# written when the caller's working directory was the manifest folder). Each
# candidate is tried in turn and the first that exists wins.
#
# This tolerance lives here, inside the migration that removes the need for it,
# rather than in the resolver on the hot path. After v1 every stored path is
# repo-root-relative, so `resolve_stored_path()` is pure string composition.
#
# @return Character, or NA_character_ when no candidate exists on disk.
manifest_resolve_legacy_path <- function(stored_path, project_root, manifest_dir) {
  if (length(stored_path) != 1 || is.na(stored_path) || !nzchar(stored_path)) {
    return(NA_character_)
  }

  if (fs::is_absolute_path(stored_path)) {
    absolute <- fs::path_norm(stored_path)
    if (fs::file_exists(absolute)) {
      return(as.character(absolute))
    }
    return(NA_character_)
  }

  candidates <- unique(c(
    fs::path_norm(fs::path(project_root, stored_path)),
    fs::path_norm(fs::path(manifest_dir, stored_path))
  ))

  for (candidate in candidates) {
    if (fs::file_exists(candidate)) {
      return(as.character(candidate))
    }
  }

  return(NA_character_)
}

# v0 -> v1: rewrite every stored `file_path` to the repo-root-relative form.
#
# Pre-v1 rows could hold absolute or manifest-folder-relative paths, which is
# why resolution used to probe the disk and let whichever candidate existed win.
# Normalizing on open makes a stored value mean exactly one thing, which is what
# lets the probe go and what makes the `file_path` unique index sound rather
# than decorative -- two spellings of the same file would both have passed it.
#
# Safe to do silently: `getManifestHash()` excludes `file_path`, so rewriting it
# moves no hash, marks nothing stale and reruns no task.
#
# A row whose file cannot be found under any convention is left exactly as it
# was. A broken row is already broken, and aborting the migration over one would
# make the manifest unopenable -- the opposite of what the migration is for.
# `syncManifest()` reports it as missing, which is the right channel.
#
# The project root is derived from the connection rather than passed in, so the
# migration matches the `migration(conn)` contract the runner expects.
manifest_migrate_paths_to_root_relative <- function(conn, table_name, statuses) {
  db_path <- DBI::dbGetInfo(conn)$dbname
  if (is.null(db_path) || !nzchar(db_path) || !fs::file_exists(db_path)) {
    return(invisible(0L))
  }

  manifest_dir <- fs::path_dir(fs::path_abs(db_path))
  project_root <- tryCatch(
    findStudyProjectRoot(manifest_dir),
    error = function(e) NULL
  )
  if (is.null(project_root)) {
    # Not inside a recognizable study repo -- a bare manifest in a temp dir, say.
    # Nothing to normalize against, so leave the rows alone.
    return(invisible(0L))
  }

  placeholders <- paste(rep("?", length(statuses)), collapse = ", ")
  rows <- DBI::dbGetQuery(
    conn,
    sprintf(
      "SELECT id, file_path FROM %s WHERE status IN (%s) ORDER BY id",
      table_name, placeholders
    ),
    as.list(statuses)
  )

  rewritten <- 0L
  for (i in seq_len(nrow(rows))) {
    stored <- rows$file_path[i]
    resolved <- manifest_resolve_legacy_path(stored, project_root, manifest_dir)
    if (is.na(resolved)) {
      next
    }

    root_relative <- as.character(manifest_path_relative(resolved, project_root))
    if (identical(as.character(stored), root_relative)) {
      next
    }

    DBI::dbExecute(
      conn,
      sprintf("UPDATE %s SET file_path = ? WHERE id = ?", table_name),
      list(root_relative, rows$id[i])
    )
    rewritten <- rewritten + 1L
  }

  if (rewritten > 0) {
    cli::cli_alert_info(
      "Normalized {rewritten} stored file path{?s} in {.val {table_name}} to the repo-root-relative convention."
    )
  }

  return(invisible(rewritten))
}

manifest_migration_registry <- list(
  concept_set_manifest = list(
    "1" = function(conn) {
      manifest_migrate_paths_to_root_relative(
        conn,
        table_name = "concept_set_manifest",
        statuses = "active"
      )
    }
  ),
  cohort_manifest = list(
    "1" = function(conn) {
      manifest_migrate_paths_to_root_relative(
        conn,
        table_name = "cohort_manifest",
        statuses = c("active", "stale")
      )
    }
  )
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