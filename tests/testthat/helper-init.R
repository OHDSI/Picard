
make_test_repo_for_file_creation <- function(repo_name = "file_creation_repo") {
  root_dir <- fs::file_temp("picard-file-creation-")
  fs::dir_create(root_dir)

  sm <- makeStudyMeta(
    studyTitle = "File Creation Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(
        name = "Example Contributor",
        email = "contributor@example.org",
        role = "developer"
      )
    )
  )

  db <- makeBlock(
    configBlockName = "db_placeholder",
    cdmDatabaseSchema = "cdm_schema_placeholder",
    databaseName = "db_name_placeholder",
    cohortTable = "cohort_table_placeholder",
    databaseLabel = "Database Placeholder",
    dbServer = "server_placeholder",
    workDatabaseSchema = "work_schema_placeholder",
    tempEmulationSchema = "temp_schema_placeholder"
  )

  uly <- makeUlyssesStudySettings(
    repoName = repo_name,
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    dbConnectionBlocks = list(db)
  )

  uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE)

  ll <- list(root_dir = root_dir, repo_path = fs::path(root_dir, repo_name))
  return(ll)
}

# Purpose: redirect `~` for the duration of a test so picard resolves its
# user-level secrets.yml inside a throwaway directory.
#
# R/secrets.R expands `~` with fs::path_expand(), which on Windows reads
# USERPROFILE (then HOMEDRIVE/HOMEPATH) and deliberately *ignores* HOME --
# honouring HOME is base::path.expand()'s rule, exposed by fs as
# path_expand_r(). Setting HOME alone therefore redirected nothing on Windows:
# the tests read the runner's real C:/Users/<user>/.picard/secrets.yml, which
# does not exist, and every execution-settings test downstream failed. R_USER is
# set too so base::path.expand() agrees with fs.
local_picard_home <- function(home, .local_envir = parent.frame()) {
  checkmate::assert_string(home, min.chars = 1)

  withr::local_envvar(
    HOME = home,
    USERPROFILE = home,
    R_USER = home,
    .local_envir = .local_envir
  )

  return(invisible(home))
}
