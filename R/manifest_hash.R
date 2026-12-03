# manifest_hash.R
# The single producer of every content hash picard persists. Nothing else in
# the package should call a hash function directly: the manifest `hash` column
# has several writers (the `add*()` paths, the ATLAS refresh paths and
# `syncManifest()`'s reconciler), and a value written by one is compared
# against a value written by another. Routing them all through here makes that
# agreement structural rather than a convention that holds until someone adds
# a call site.

# Every hash produced here carries its algorithm as a prefix, so a stored value
# declares the format that made it. That matters because picard persists hashes
# to three places and controls the metadata of only one: the manifest sqlite has
# a `picard_meta` row to stamp, but `exec/logs/task_run_history.csv` and the
# per-database `<cohortTable>_checksum` table do not. A self-describing value
# lets any reader tell a format change from a definition change with no side
# table to consult.
manifest_hash_algo <- "sha256"
manifest_hash_prefix <- "sha256:"

# The format in use before the sha256 transition: bare `rlang::hash()`
# (xxHash128, 32 unprefixed hex characters). Retained so an unprefixed stored
# value can be *verified* rather than assumed stale -- see
# `manifest_file_hash_matches()`. Delete one release after the transition.
#
# This value is reproducible only under the R version that wrote it.
# `rlang::hash()` hashes R's serialization version 3 of the object, and that
# header embeds the writer's R version, so an upgrade of R -- with no change to
# picard or to the file -- moves every legacy hash. A legacy row therefore
# verifies on the machine that registered it and reads as drift after an R
# upgrade. Nothing here can repair that: the stored values are whatever older
# picard wrote, and the coupling is the reason the current format hashes the
# string directly (`serialize = FALSE` below) instead.
manifest_hash_legacy_content <- function(content) {
  checkmate::assert_string(content, na.ok = FALSE)

  hash <- rlang::hash(content)
  return(hash)
}

# Collapse CRLF and lone CR to LF. Applied to *rendered SQL* only, never to
# file bytes: a definition that differs from another only in line endings is
# the same definition, but the `hash` column is defined as the content of the
# registered file and has to stay byte-sensitive for drift detection to mean
# anything.
manifest_normalize_newlines <- function(text) {
  checkmate::assert_string(text, na.ok = FALSE)

  normalized <- gsub("\r\n|\r", "\n", text)
  return(normalized)
}

# Hash an in-memory definition string.
#
# `domain` is folded into the payload so two hashes over the same bytes with
# different meanings do not collide. This is what settles H2: a `.sql` cohort's
# file content and its rendered SQL are the same string, so an undomained hash
# of each is identical and the two values become accidentally comparable.
#
# The separation is against accident, not against an adversary: the tag is a
# plain prefix, so content that itself begins with `<domain>` hashes the
# same as that domain applied to the remainder. Closing that would mean
# domain-tagging file hashes too, which costs the property that
# `manifest_file_hash()` is reproducible by `sha256sum` -- a real benefit
# traded for a collision nothing compares. Domains are a fixed set of literals
# chosen in this file, and the two values are never compared to each other.
#
# `serialize = FALSE` is required, not stylistic: the default hashes R's
# serialization of the object rather than the string itself, which couples the
# value to the serialization version -- the same coupling to an implementation
# detail that this transition exists to remove.
manifest_content_hash <- function(content, domain = NULL) {
  checkmate::assert_string(content, na.ok = FALSE)
  checkmate::assert_string(domain, min.chars = 1, null.ok = TRUE)

  payload <- content
  if (!is.null(domain)) {
    payload <- paste0(domain, "\u001f", content)
  }

  digest <- digest::digest(payload, algo = manifest_hash_algo, serialize = FALSE)
  hash <- paste0(manifest_hash_prefix, digest)
  return(hash)
}

# Hash a definition file byte-exactly. Reads the file in binary rather than
# hashing a `readr::read_file()` string, so the value cannot shift with the
# encoding that string carries. This is the sole producer of the manifest
# `hash` column, and matches the convention already used for task files in
# `taskTracking.R`.
manifest_file_hash <- function(path) {
  checkmate::assert_file_exists(path)

  digest <- digest::digest(file = path, algo = manifest_hash_algo)
  hash <- paste0(manifest_hash_prefix, digest)
  return(hash)
}

# Hash rendered SQL: line endings normalized, domain-tagged. Feeds
# `CohortDef$getSqlHash()`, and through it both `getManifestHash()` and the
# per-database cohort checksum table.
manifest_sql_hash <- function(sql) {
  checkmate::assert_string(sql, na.ok = FALSE)

  hash <- manifest_content_hash(manifest_normalize_newlines(sql), domain = "sql")
  return(hash)
}

# Was this value written by the current format? An unprefixed value is legacy.
manifest_hash_is_current <- function(hash) {
  if (length(hash) != 1 || is.na(hash) || !nzchar(hash)) {
    return(FALSE)
  }

  is_current <- startsWith(as.character(hash), manifest_hash_prefix)
  return(is_current)
}

# Does a stored hash still describe this file?
#
# The point of the whole prefix scheme. A stored value in the current format is
# a plain equality check. A legacy value is re-derived the legacy way and
# compared, so an unchanged definition is recognized as unchanged instead of
# being reported as drift -- which is what keeps the transition from cascading
# staleness, rerunning every task and regenerating every cohort on every
# database. A caller that gets `TRUE` from a legacy value should rewrite the
# stored hash with `manifest_file_hash()` and do nothing else.
manifest_file_hash_matches <- function(stored, path) {
  checkmate::assert_file_exists(path)

  if (length(stored) != 1 || is.na(stored) || !nzchar(stored)) {
    return(FALSE)
  }

  stored <- as.character(stored)
  if (manifest_hash_is_current(stored)) {
    matches <- identical(stored, manifest_file_hash(path))
    return(matches)
  }

  matches <- identical(
    stored,
    manifest_hash_legacy_content(readr::read_file(path))
  )
  return(matches)
}

# Does a stored hash still describe this in-memory content?
#
# The counterpart of `manifest_file_hash_matches()` for content that has no
# file to read -- the ATLAS round-trip sites compare a freshly fetched
# definition against the stored hash before anything is written. The legacy
# branch ignores `domain`, because the old format had no domains.
manifest_content_hash_matches <- function(stored, content, domain = NULL) {
  checkmate::assert_string(content, na.ok = FALSE)
  checkmate::assert_string(domain, min.chars = 1, null.ok = TRUE)

  if (length(stored) != 1 || is.na(stored) || !nzchar(stored)) {
    return(FALSE)
  }

  stored <- as.character(stored)
  if (manifest_hash_is_current(stored)) {
    matches <- identical(stored, manifest_content_hash(content, domain = domain))
    return(matches)
  }

  matches <- identical(stored, manifest_hash_legacy_content(content))
  return(matches)
}

# The rendered-SQL counterpart, for the cohort checksum table. The legacy
# branch compares against the un-normalized hash, because that is what the
# stored value was made from.
manifest_sql_hash_matches <- function(stored, sql) {
  checkmate::assert_string(sql, na.ok = FALSE)

  if (length(stored) != 1 || is.na(stored) || !nzchar(stored)) {
    return(FALSE)
  }

  stored <- as.character(stored)
  if (manifest_hash_is_current(stored)) {
    matches <- identical(stored, manifest_sql_hash(sql))
    return(matches)
  }

  matches <- identical(stored, manifest_hash_legacy_content(sql))
  return(matches)
}
