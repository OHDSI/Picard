# Write bytes to a temp file without going through a text-mode connection, so a
# test that pins a byte-exact hash is not quietly testing the platform's line
# ending instead. `readr::write_file()` writes the string as given.
manifest_hash_test_file <- function(content, ext = ".json") {
  path <- withr::local_tempfile(fileext = ext, .local_envir = parent.frame())
  readr::write_file(content, path)

  return(path)
}

# The hash 0.0.9 and earlier wrote into the manifest `hash` column, reproduced
# here from the call it actually made rather than from the helper under test.
manifest_hash_test_stored_legacy <- function(path) {
  hash <- rlang::hash(readr::read_file(path))
  return(hash)
}

# ============================================================
# FORMAT
# ============================================================

testthat::test_that("produced hashes are prefixed sha256 digests", {
  path <- manifest_hash_test_file("picard")

  hashes <- c(
    file = manifest_file_hash(path),
    content = manifest_content_hash("picard"),
    domained = manifest_content_hash("picard", domain = "sql"),
    sql = manifest_sql_hash("select 1")
  )

  for (hash in hashes) {
    testthat::expect_match(hash, "^sha256:[0-9a-f]{64}$")
  }
})

testthat::test_that("a produced hash is recognized as current and a legacy one is not", {
  testthat::expect_true(manifest_hash_is_current(manifest_content_hash("picard")))
  testthat::expect_false(manifest_hash_is_current(rlang::hash("picard")))
})

testthat::test_that("manifest_hash_is_current treats absent values as legacy rather than erroring", {
  for (value in list(NA, NA_character_, "", NULL, character(0), c("a", "b"))) {
    testthat::expect_false(manifest_hash_is_current(value))
  }
})

# ============================================================
# STABILITY
# ============================================================
#
# These pin literal digests. That is the point: the whole reason for the
# transition is that the stored value should depend on the file's bytes and
# nothing else -- not on `rlang`'s choice of algorithm, not on R's
# serialization version, not on the platform. A literal is the only assertion
# that actually catches a silent change in any of those.

testthat::test_that("the file hash is the plain sha256 of the file's bytes", {
  # Verifiable outside R: `sha256sum` on a file holding exactly `picard`.
  path <- manifest_hash_test_file("picard")

  testthat::expect_identical(
    manifest_file_hash(path),
    "sha256:b4e6bf0156a0ef1c6427f9b2f82654757c7bce8327a9bf2f6afe83b8a5254067"
  )
})

testthat::test_that("the content hash does not depend on R's serialization", {
  # `digest::digest()` defaults to hashing the serialized object; this is the
  # value for the string itself.
  testthat::expect_identical(
    manifest_content_hash("picard"),
    "sha256:b4e6bf0156a0ef1c6427f9b2f82654757c7bce8327a9bf2f6afe83b8a5254067"
  )
})

testthat::test_that("an empty definition file hashes to the sha256 of no bytes", {
  path <- manifest_hash_test_file("")

  testthat::expect_identical(
    manifest_file_hash(path),
    "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
  )
  testthat::expect_identical(manifest_content_hash(""), manifest_file_hash(path))
})

# ============================================================
# CONSISTENCY ACROSS PRODUCERS
# ============================================================

testthat::test_that("hashing a file and hashing its content agree", {
  # The manifest `hash` column has two kinds of writer: the `add*()` and ATLAS
  # paths, which hash a file, and `syncManifest()`'s reconciler, which hashes
  # content through a Def object. A value written by one is compared against a
  # value written by the other, so they have to converge. If they ever do not,
  # every sync reports every row as drift.
  content <- "{\n  \"x\": 1\n}\n"
  path <- manifest_hash_test_file(content)

  testthat::expect_identical(manifest_file_hash(path), manifest_content_hash(content))
})

testthat::test_that("the file hash stays byte-sensitive", {
  # The counterpart to normalizing SQL: the `hash` column is defined as the
  # content of the registered file, so a file that differs only in line
  # endings is a different file. Collapsing this would make drift detection
  # blind to a CRLF rewrite.
  lf <- manifest_hash_test_file("select 1\nselect 2\n", ext = ".sql")
  crlf <- manifest_hash_test_file("select 1\r\nselect 2\r\n", ext = ".sql")

  testthat::expect_false(identical(manifest_file_hash(lf), manifest_file_hash(crlf)))
})

# ============================================================
# H1 — RENDERED SQL IS NORMALIZED
# ============================================================

testthat::test_that("the SQL hash is invariant to line endings", {
  lf <- manifest_sql_hash("select 1\nselect 2")

  testthat::expect_identical(manifest_sql_hash("select 1\r\nselect 2"), lf)
  testthat::expect_identical(manifest_sql_hash("select 1\rselect 2"), lf)
})

testthat::test_that("the SQL hash still responds to a real edit", {
  testthat::expect_false(
    identical(manifest_sql_hash("select 1"), manifest_sql_hash("select 2"))
  )
})

testthat::test_that("manifest_normalize_newlines collapses CRLF and lone CR only", {
  testthat::expect_identical(manifest_normalize_newlines("a\r\nb\rc\nd"), "a\nb\nc\nd")
  testthat::expect_identical(manifest_normalize_newlines("select 1"), "select 1")
  testthat::expect_identical(manifest_normalize_newlines(""), "")
})

# ============================================================
# H2 — DOMAIN SEPARATION
# ============================================================

testthat::test_that("a .sql cohort's file hash and SQL hash are different values", {
  # For a `.sql` cohort the file content *is* the rendered SQL, so without a
  # domain tag the two hashes are identical and the values are accidentally
  # comparable -- the collapse H2 asks about.
  sql <- "select 1\n"
  path <- manifest_hash_test_file(sql, ext = ".sql")

  testthat::expect_false(
    identical(manifest_file_hash(path), manifest_sql_hash(sql))
  )
})

testthat::test_that("the domain changes the hash and different domains do not collide", {
  undomained <- manifest_content_hash("select 1")

  testthat::expect_false(identical(manifest_content_hash("select 1", domain = "sql"), undomained))
  testthat::expect_false(
    identical(
      manifest_content_hash("select 1", domain = "sql"),
      manifest_content_hash("select 1", domain = "file")
    )
  )
})

testthat::test_that("the domain separator is a plain prefix, not a barrier", {
  # Documenting the limit rather than asserting a guarantee the code does not
  # make: content that begins with the tag hashes as that domain applied to the
  # remainder. Separation here is against accidental equality between the file
  # and SQL hashes, not against a crafted input -- domains are a fixed set of
  # literals chosen in `manifest_hash.R`, and the two values are never compared
  # to each other. Closing this would require domain-tagging file hashes, which
  # would end their reproducibility by `sha256sum`.
  testthat::expect_identical(
    manifest_content_hash("1", domain = "sql"),
    manifest_content_hash("sql\u001f1")
  )
})

# ============================================================
# THE LEGACY COMPARISON — what keeps the transition cheap
# ============================================================

testthat::test_that("manifest_hash_legacy_content reproduces what 0.0.9 stored", {
  path <- manifest_hash_test_file("picard")

  testthat::expect_identical(
    manifest_hash_legacy_content(readr::read_file(path)),
    manifest_hash_test_stored_legacy(path)
  )

  # No byte-exact literal is pinned here, and none can be. `rlang::hash()`
  # hashes R's *serialization version 3* of the object, whose header embeds the
  # writer's R version, so the value moves with every R minor release -- rlang
  # documents reproducibility only "across platforms [...] using the same R
  # version". A pinned constant therefore passes on the R version that produced
  # it and fails on every other, which is a property of R and not of this
  # package. What is worth asserting is the shape the legacy branch is detected
  # by: 32 unprefixed hex characters, which is what `manifest_hash_is_current()`
  # discriminates against the `sha256:` prefix.
  testthat::expect_match(manifest_hash_legacy_content("picard"), "^[0-9a-f]{32}$")
})

testthat::test_that("a legacy stored hash recognizes an unchanged file", {
  # The property the whole prefix scheme exists for. Without it the first run
  # after upgrade reports every row as drift, reruns every task and regenerates
  # every cohort on every database.
  path <- manifest_hash_test_file("{\"x\": 1}\n")
  stored <- manifest_hash_test_stored_legacy(path)

  testthat::expect_true(manifest_file_hash_matches(stored, path))
})

testthat::test_that("a legacy stored hash still detects a real edit", {
  path <- manifest_hash_test_file("{\"x\": 1}\n")
  stored <- manifest_hash_test_stored_legacy(path)
  readr::write_file("{\"x\": 2}\n", path)

  testthat::expect_false(manifest_file_hash_matches(stored, path))
})

testthat::test_that("a current stored hash matches an unchanged file and not an edited one", {
  path <- manifest_hash_test_file("{\"x\": 1}\n")
  stored <- manifest_file_hash(path)

  testthat::expect_true(manifest_file_hash_matches(stored, path))

  readr::write_file("{\"x\": 2}\n", path)
  testthat::expect_false(manifest_file_hash_matches(stored, path))
})

testthat::test_that("the file matcher treats an absent stored hash as a mismatch", {
  # `stored` arrives straight out of DBI, where a NULL-valued column reads back
  # as NA. A new row has nothing to compare against, which is a mismatch, not
  # an error.
  path <- manifest_hash_test_file("picard")

  for (value in list(NA, NA_character_, "", NULL, character(0), c("a", "b"))) {
    testthat::expect_false(manifest_file_hash_matches(value, path))
  }
})

testthat::test_that("a legacy stored hash recognizes unchanged in-memory content", {
  # The ATLAS round-trip sites compare a freshly fetched definition against the
  # stored hash before writing anything, so they have content but no file.
  content <- '{"items":[]}\n'

  testthat::expect_true(manifest_content_hash_matches(rlang::hash(content), content))
  testthat::expect_false(manifest_content_hash_matches(rlang::hash(content), "changed"))
})

testthat::test_that("a current stored hash matches in-memory content", {
  content <- '{"items":[]}\n'
  stored <- manifest_content_hash(content)

  testthat::expect_true(manifest_content_hash_matches(stored, content))
  testthat::expect_false(manifest_content_hash_matches(stored, "changed"))
})

testthat::test_that("the content matcher honours the domain on the current branch only", {
  content <- "select 1"
  domained <- manifest_content_hash(content, domain = "dependency")

  testthat::expect_true(
    manifest_content_hash_matches(domained, content, domain = "dependency")
  )
  # The same value under a different domain is not a match.
  testthat::expect_false(manifest_content_hash_matches(domained, content))
  # A legacy value never carried a domain, so the domain is ignored there.
  testthat::expect_true(
    manifest_content_hash_matches(rlang::hash(content), content, domain = "dependency")
  )
})

testthat::test_that("the content matcher treats an absent stored hash as a mismatch", {
  for (value in list(NA, NA_character_, "", NULL, character(0), c("a", "b"))) {
    testthat::expect_false(manifest_content_hash_matches(value, "select 1"))
  }
})

testthat::test_that("the content matcher rejects non-string content", {
  testthat::expect_error(manifest_content_hash_matches("sha256:0", NA_character_))
  testthat::expect_error(manifest_content_hash_matches("sha256:0", c("a", "b")))
})

testthat::test_that("a legacy stored SQL checksum recognizes unchanged SQL", {
  # The cohort checksum table lives in each CDM work schema, where picard has
  # no metadata row to stamp -- so the stored value's own format is the only
  # signal, and this is what prevents a fleet-wide cohort rebuild.
  sql <- "select 1\nselect 2"
  stored <- rlang::hash(sql)

  testthat::expect_true(manifest_sql_hash_matches(stored, sql))
  testthat::expect_false(manifest_sql_hash_matches(stored, "select 3"))
})

testthat::test_that("a legacy SQL checksum is compared before normalization", {
  # A legacy value was made from the un-normalized string, so CRLF-rendered SQL
  # stored under the old format has to be recognized against its CRLF form.
  # Comparing it to the normalized hash would read as an edit and regenerate a
  # cohort that did not change.
  sql <- "select 1\r\nselect 2"
  stored <- rlang::hash(sql)

  testthat::expect_true(manifest_sql_hash_matches(stored, sql))
})

testthat::test_that("a current stored SQL checksum matches normalized SQL", {
  stored <- manifest_sql_hash("select 1\nselect 2")

  testthat::expect_true(manifest_sql_hash_matches(stored, "select 1\r\nselect 2"))
  testthat::expect_false(manifest_sql_hash_matches(stored, "select 3"))
})

testthat::test_that("the SQL matcher treats an absent stored checksum as a mismatch", {
  for (value in list(NA, NA_character_, "", NULL, character(0), c("a", "b"))) {
    testthat::expect_false(manifest_sql_hash_matches(value, "select 1"))
  }
})

# ============================================================
# ASSERTIONS
# ============================================================

testthat::test_that("hashing a file that is not there is an error, not a hash", {
  missing <- fs::path(withr::local_tempdir(), "absent.json")

  testthat::expect_error(manifest_file_hash(missing))
  testthat::expect_error(manifest_file_hash_matches("sha256:0", missing))
})

testthat::test_that("the content producers reject non-string input", {
  testthat::expect_error(manifest_content_hash(NA_character_))
  testthat::expect_error(manifest_content_hash(1L))
  testthat::expect_error(manifest_content_hash(c("a", "b")))
  testthat::expect_error(manifest_content_hash("a", domain = ""))
  testthat::expect_error(manifest_sql_hash(NULL))
  testthat::expect_error(manifest_normalize_newlines(NA_character_))
})

# ============================================================
# #168 — THE ATLAS ID INDEX
# ============================================================
#
# `atlasId` stays in the serialized tags object, deliberately: it is an API
# locator, not an identity (M10). These pin the behaviour of the lookup that
# replaces the per-add full scan, including the cases that made the scan's
# result order observable.

testthat::test_that("manifest_atlas_index maps atlasId to id and label", {
  rows <- data.frame(
    id = c(1L, 2L),
    label = c("A", "B"),
    tags = c('{"atlasId":100}', '{"atlasId":200,"team":"x"}'),
    stringsAsFactors = FALSE
  )

  index <- manifest_atlas_index(rows)

  testthat::expect_identical(manifest_atlas_index_lookup(index, 100)$label, "A")
  testthat::expect_identical(manifest_atlas_index_lookup(index, 200L)$label, "B")
  testthat::expect_equal(nrow(manifest_atlas_index_lookup(index, 999)), 0L)
})

testthat::test_that("manifest_atlas_index skips rows with no usable atlasId", {
  rows <- data.frame(
    id = 1:4,
    label = c("none", "unparseable", "notanumber", "good"),
    tags = c('{"team":"x"}', "{not json", '{"atlasId":"abc"}', '{"atlasId":7}'),
    stringsAsFactors = FALSE
  )

  index <- manifest_atlas_index(rows)

  testthat::expect_length(index, 1)
  testthat::expect_identical(manifest_atlas_index_lookup(index, 7)$label, "good")
})

testthat::test_that("the first registration of an atlasId wins", {
  # The scan this replaces returned on its first match, in the order the query
  # produced (id order). Preserved so a manifest that already holds a duplicate
  # -- registered before the import guard existed -- resolves the same way.
  rows <- data.frame(
    id = c(3L, 9L),
    label = c("earlier", "later"),
    tags = c('{"atlasId":100}', '{"atlasId":100}'),
    stringsAsFactors = FALSE
  )

  index <- manifest_atlas_index(rows)

  testthat::expect_identical(manifest_atlas_index_lookup(index, 100)$label, "earlier")
})

testthat::test_that("manifest_atlas_index tolerates an empty manifest", {
  empty <- data.frame(
    id = integer(0), label = character(0), tags = character(0),
    stringsAsFactors = FALSE
  )

  testthat::expect_length(manifest_atlas_index(empty), 0)
  testthat::expect_length(manifest_atlas_index(NULL), 0)
  testthat::expect_equal(nrow(manifest_atlas_index_lookup(list(), 100)), 0L)
})

testthat::test_that("looking up a non-numeric atlasId is a miss, not an error", {
  index <- manifest_atlas_index(data.frame(
    id = 1L, label = "A", tags = '{"atlasId":100}', stringsAsFactors = FALSE
  ))

  testthat::expect_equal(nrow(manifest_atlas_index_lookup(index, NA)), 0L)
  testthat::expect_equal(nrow(manifest_atlas_index_lookup(index, "abc")), 0L)
})

testthat::test_that("the lookup returns the same shape the scan it replaces did", {
  # Callers use nrow() and $id[1] / $label[1], so the contract is a data frame.
  index <- manifest_atlas_index(data.frame(
    id = 5L, label = "A", tags = '{"atlasId":100}', stringsAsFactors = FALSE
  ))

  hit <- manifest_atlas_index_lookup(index, 100)
  miss <- manifest_atlas_index_lookup(index, 101)

  testthat::expect_s3_class(hit, "data.frame")
  testthat::expect_s3_class(miss, "data.frame")
  testthat::expect_identical(names(hit), c("id", "label"))
  testthat::expect_identical(names(miss), c("id", "label"))
  testthat::expect_identical(hit$id[1], 5L)
})

# ============================================================
# #159 — PATH RESOLUTION
# ============================================================
#
# One function used to serve two jobs and compensated by probing the disk:
# "try each candidate, the first that exists wins". That made a stored value's
# meaning depend on the state of the filesystem at read time. These pin the
# split, and in particular that resolution no longer touches the disk.

testthat::test_that("resolve_stored_path composes against the root without touching disk", {
  root <- withr::local_tempdir()

  # Nothing exists on disk; resolution still returns the one expected answer.
  testthat::expect_identical(
    as.character(resolve_stored_path("inputs/cohorts/json/x.json", root)),
    as.character(fs::path_norm(fs::path(root, "inputs/cohorts/json/x.json")))
  )
})

testthat::test_that("resolve_stored_path returns one answer regardless of what exists", {
  # The behaviour the probe used to break: a manifest-folder-relative file
  # existing on disk must not change what a stored path means.
  root <- withr::local_tempdir()
  fs::dir_create(fs::path(root, "inputs", "cohorts", "json"))
  decoy <- fs::path(root, "inputs", "cohorts", "json", "x.json")
  readr::write_file("{}", decoy)

  testthat::expect_identical(
    as.character(resolve_stored_path("json/x.json", root)),
    as.character(fs::path_norm(fs::path(root, "json/x.json")))
  )
})

testthat::test_that("resolve_stored_path passes absolute paths through normalized", {
  root <- withr::local_tempdir()
  absolute <- fs::path(root, "inputs", "cohorts", "json", "x.json")

  testthat::expect_identical(
    as.character(resolve_stored_path(as.character(absolute), root)),
    as.character(fs::path_norm(absolute))
  )
})

testthat::test_that("resolve_stored_path passes a missing or empty value through", {
  root <- withr::local_tempdir()

  testthat::expect_true(is.na(resolve_stored_path(NA_character_, root)))
  testthat::expect_identical(resolve_stored_path("", root), "")
  testthat::expect_null(resolve_stored_path(NULL, root))
})

testthat::test_that("resolve_input_path makes a caller-supplied path absolute", {
  root <- withr::local_tempdir()

  withr::with_dir(root, {
    testthat::expect_identical(
      resolve_input_path("some/file.json"),
      as.character(fs::path_abs("some/file.json"))
    )
  })
  testthat::expect_true(fs::is_absolute_path(resolve_input_path(fs::path(root, "x.json"))))
})

testthat::test_that("the pre-v1 resolver finds each legacy convention", {
  # Retained only inside the v0 -> v1 migration, which is where the tolerance
  # belongs: it exists to remove the need for itself.
  root <- withr::local_tempdir()
  cm_test_write_project_markers(root)
  manifest_dir <- fs::path(root, "inputs", "cohorts")
  fs::dir_create(fs::path(manifest_dir, "json"))
  target <- fs::path(manifest_dir, "json", "x.json")
  readr::write_file("{}", target)

  # repo-root-relative, manifest-folder-relative, absolute
  for (stored in c("inputs/cohorts/json/x.json", "json/x.json", as.character(target))) {
    testthat::expect_identical(
      manifest_resolve_legacy_path(stored, root, manifest_dir),
      as.character(fs::path_norm(target))
    )
  }
})

testthat::test_that("the pre-v1 resolver reports a path it cannot find as NA", {
  root <- withr::local_tempdir()
  cm_test_write_project_markers(root)
  manifest_dir <- fs::path(root, "inputs", "cohorts")

  testthat::expect_true(is.na(manifest_resolve_legacy_path("json/gone.json", root, manifest_dir)))
  testthat::expect_true(is.na(manifest_resolve_legacy_path(NA_character_, root, manifest_dir)))
  testthat::expect_true(is.na(manifest_resolve_legacy_path("", root, manifest_dir)))
  testthat::expect_true(
    is.na(manifest_resolve_legacy_path(fs::path(root, "nope.json"), root, manifest_dir))
  )
})
