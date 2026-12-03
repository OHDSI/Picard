testthat::test_that("setContributor and makeStudyMeta create expected R6 objects", {
  contributor <- setContributor(
    name = "Example Contributor",
    email = "contributor@example.org",
    role = "developer"
  )

  study_meta <- makeStudyMeta(
    studyTitle = "Sample Prevalence Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(contributor),
    studyTags = c("OMOP", "OHDSI", "TEST")
  )

  testthat::expect_s3_class(contributor, "ContributorLine")
  testthat::expect_s3_class(study_meta, "StudyMeta")
  testthat::expect_equal(study_meta$studyTitle, "Sample Prevalence Study")
  testthat::expect_true(grepl("Example Contributor", study_meta$listContributors(), fixed = TRUE))
})

testthat::test_that("StudyMeta supports an optional study description", {
  contributor <- setContributor(
    name = "Example Contributor",
    email = "contributor@example.org",
    role = "developer"
  )

  described_meta <- makeStudyMeta(
    studyTitle = "Described Study",
    therapeuticArea = "Cardiology",
    studyType = "Characterization",
    contributors = list(contributor),
    studyDescription = "A study description for the generated README."
  )
  default_meta <- makeStudyMeta(
    studyTitle = "Default Description Study",
    therapeuticArea = "Cardiology",
    studyType = "Characterization",
    contributors = list(contributor)
  )

  testthat::expect_equal(
    described_meta$studyDescription,
    "A study description for the generated README."
  )
  testthat::expect_null(default_meta$studyDescription)
})

testthat::test_that("makeBlock builds DbConfigBlock with sanitized placeholders", {
  db_block <- makeBlock(
    configBlockName = "db_placeholder",
    cdmDatabaseSchema = "cdm_schema_placeholder",
    databaseName = "db_name_placeholder",
    cohortTable = "cohort_table_placeholder",
    databaseLabel = "Database Placeholder",
    dbServer = "server_placeholder",
    workDatabaseSchema = "work_schema_placeholder",
    tempEmulationSchema = "temp_schema_placeholder"
  )

  testthat::expect_s3_class(db_block, "DbConfigBlock")
  testthat::expect_equal(db_block$configBlockName, "db_placeholder")
  testthat::expect_equal(db_block$dbServer, "server_placeholder")

  block_text <- db_block$writeBlockSection()
  testthat::expect_true(grepl("cdm_schema_placeholder", block_text, fixed = TRUE))
  testthat::expect_true(grepl("work_schema_placeholder", block_text, fixed = TRUE))
})

testthat::test_that("makeUlyssesStudySettings initializes a standard repository structure in temp folder", {
  root_dir <- fs::file_temp("picard-make-test-")
  fs::dir_create(root_dir)
  on.exit(fs::dir_delete(root_dir), add = TRUE)

  sm <- makeStudyMeta(
    studyTitle = "Sample Prevalence Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(
        name = "Example Contributor",
        email = "contributor@example.org",
        role = "developer"
      )
    ),
    studyTags = c("OMOP", "OHDSI", "TEST")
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
    repoName = "test_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    dbConnectionBlocks = list(db)
  )

  testthat::expect_s3_class(uly, "UlyssesStudy")
  testthat::expect_no_error(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))

  repo_path <- fs::path(root_dir, "test_repo")

  expected_dirs <- c(
    "inputs/cohorts/json",
    "inputs/cohorts/sql",
    "inputs/cohorts/derived",
    "inputs/cohorts/R",
    "inputs/conceptSets/json",
    "inputs/conceptSets/R",
    "analysis/src",
    "analysis/tasks",
    "exec/logs",
    "exec/results",
    "dissemination/export",
    "dissemination/pretty/R"
  )

  for (rel_path in expected_dirs) {
    testthat::expect_true(fs::dir_exists(fs::path(repo_path, rel_path)), info = rel_path)
  }

  # Publishing is step 5 and optional (D1/D3): a study that declares no
  # publishTargets gets no dissemination/publish/ folder at all.
  testthat::expect_false(fs::dir_exists(fs::path(repo_path, "dissemination/publish")))

  # Folders left to their make*() helper rather than the scaffold.
  for (rel_path in c("analysis/src/sql", "inputs/cohorts/R/sql", "extras", "dissemination/documents")) {
    testthat::expect_false(fs::dir_exists(fs::path(repo_path, rel_path)), info = rel_path)
  }

  # .gitattributes pins LF in the working tree. Manifest hashes are computed by
  # reading definition files back off disk, so a CRLF checkout would make every
  # input hash differently and show every cohort as drifted (cf. M7, which fixed
  # the same defect on the write side).
  gitattributes <- readr::read_lines(fs::path(repo_path, ".gitattributes"))
  testthat::expect_true(any(grepl("^\\* text=auto eol=lf", gitattributes)))
  testthat::expect_true(any(grepl("^\\*\\.json text eol=lf", gitattributes)))
  # The committed manifests are SQLite databases; newline normalization would
  # corrupt them, so they are marked binary rather than left to git's heuristic.
  testthat::expect_true(any(grepl("^\\*\\.sqlite binary", gitattributes)))

  expected_files <- c(
    "config.yml",
    "README.md",
    "NEWS.md",
    "main.R",
    "egp.md",
    ".gitattributes",
    "AGENTS.md",
    ".agent/reference-docs/01-repository-structure.md",
    ".agent/skills/picard-capr-cohorts/SKILL.md",
    "test_repo.Rproj"
  )

  for (rel_path in expected_files) {
    testthat::expect_true(fs::file_exists(fs::path(repo_path, rel_path)), info = rel_path)
  }

  config_text <- readr::read_file(fs::path(repo_path, "config.yml"))
  testthat::expect_true(grepl("cdm_schema_placeholder", config_text, fixed = TRUE))
  testthat::expect_true(grepl("work_schema_placeholder", config_text, fixed = TRUE))
  testthat::expect_false(grepl("boehringer|lavallem|rwesnow", config_text, ignore.case = TRUE))
})

make_test_ulysses_settings <- function(repo_folder, repo_name = "existing_repo") {
  sm <- makeStudyMeta(
    studyTitle = "Existing Dir Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
    )
  )
  makeUlyssesStudySettings(
    repoName = repo_name,
    repoFolder = as.character(repo_folder),
    studyMeta = sm,
    dbConnectionBlocks = list(makeBlock(
      configBlockName = "db_placeholder",
      cdmDatabaseSchema = "cdm_schema_placeholder",
      databaseName = "db_name_placeholder",
      cohortTable = "cohort_table_placeholder",
      databaseLabel = "Database Placeholder",
      dbServer = "server_placeholder",
      workDatabaseSchema = "work_schema_placeholder"
    ))
  )
}

testthat::test_that("initUlyssesRepo initializes into an existing empty directory", {
  root_dir <- withr::local_tempdir()
  repo_path <- fs::path(root_dir, "existing_repo")
  fs::dir_create(repo_path)

  uly <- make_test_ulysses_settings(root_dir)
  testthat::expect_no_error(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))
  testthat::expect_true(fs::file_exists(fs::path(repo_path, "existing_repo.Rproj")))
  testthat::expect_equal(nrow(gert::git_log(repo = repo_path)), 1)
})

testthat::test_that("initUlyssesRepo aborts on a non-empty directory unless allowExisting = TRUE", {
  root_dir <- withr::local_tempdir()
  repo_path <- fs::path(root_dir, "existing_repo")
  fs::dir_create(repo_path)
  writeLines("keep me", fs::path(repo_path, "notes.txt"))

  uly <- make_test_ulysses_settings(root_dir)
  testthat::expect_error(
    uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE),
    "allowExisting"
  )
  testthat::expect_equal(as.character(fs::dir_ls(repo_path, all = TRUE)), as.character(fs::path(repo_path, "notes.txt")))
})

testthat::test_that("initUlyssesRepo with allowExisting adds missing files without overwriting existing ones", {
  root_dir <- withr::local_tempdir()
  repo_path <- fs::path(root_dir, "existing_repo")
  fs::dir_create(fs::path(repo_path, "analysis", "tasks"))
  writeLines("# My README", fs::path(repo_path, "README.md"))
  writeLines("my_secret_dir/", fs::path(repo_path, ".gitignore"))
  writeLines("x <- 1", fs::path(repo_path, "analysis", "tasks", "01_existing.R"))
  gert::git_init(repo_path)

  uly <- make_test_ulysses_settings(root_dir)
  testthat::expect_no_error(
    uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE, allowExisting = TRUE)
  )

  testthat::expect_equal(readLines(fs::path(repo_path, "README.md")), "# My README")
  testthat::expect_equal(readLines(fs::path(repo_path, "analysis", "tasks", "01_existing.R")), "x <- 1")

  gitignore <- readLines(fs::path(repo_path, ".gitignore"))
  testthat::expect_true("my_secret_dir/" %in% gitignore)
  testthat::expect_true(all(c("exec/", "AGENTS.md", ".agent/") %in% gitignore))

  for (rel_path in c("config.yml", "NEWS.md", "main.R", "AGENTS.md", "existing_repo.Rproj",
                     "inputs/cohorts/R/import_atlas_cohort.R")) {
    testthat::expect_true(fs::file_exists(fs::path(repo_path, rel_path)), info = rel_path)
  }

  # An existing git repository is left for the user to commit.
  testthat::expect_error(gert::git_log(repo = repo_path))
  testthat::expect_true("main.R" %in% gert::git_status(repo = repo_path)$file)
})

testthat::test_that("file-adding verbs resolve the study from the path, not from here::here()", {
  root_dir <- withr::local_tempdir()

  make_study <- function(name) {
    sm <- makeStudyMeta(
      studyTitle = "Resolver Study",
      therapeuticArea = "TA_PLACEHOLDER",
      studyType = "Characterization",
      contributors = list(
        setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
      )
    )
    uly <- makeUlyssesStudySettings(
      repoName = name,
      repoFolder = as.character(root_dir),
      studyMeta = sm
    )
    suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))
    return(fs::path(root_dir, name))
  }

  study_a <- make_study("resolver_a")
  study_b <- make_study("resolver_b")

  src_files <- function(repo) {
    as.character(fs::path_file(fs::dir_ls(fs::path(repo, "analysis/src"), type = "file")))
  }

  # An explicit projectPath is honoured from an unrelated working directory.
  withr::with_dir(tempdir(), {
    suppressMessages(makeSrcFile(fileName = "explicit", projectPath = as.character(study_a), openFile = FALSE))
  })
  testthat::expect_true("explicit.R" %in% src_files(study_a))

  # NULL resolves by walking up, so a subdirectory of the study works.
  withr::with_dir(fs::path(study_a, "analysis", "tasks"), {
    suppressMessages(makeSrcFile(fileName = "from_subdir", openFile = FALSE))
  })
  testthat::expect_true("from_subdir.R" %in% src_files(study_a))

  # The working directory wins over here::here(), which memoizes its answer for
  # the session and would otherwise keep targeting whichever study came first.
  withr::with_dir(study_b, {
    suppressMessages(makeSrcFile(fileName = "in_b", openFile = FALSE))
  })
  testthat::expect_true("in_b.R" %in% src_files(study_b))
  testthat::expect_false("in_b.R" %in% src_files(study_a))

  # Pointed at a directory that is not a study, every verb aborts -- and leaves
  # nothing behind. An unresolved fs::dir_create(recurse = TRUE) used to
  # half-build a study skeleton before failing on the missing config.yml.
  not_a_study <- fs::path(root_dir, "not_a_study")
  fs::dir_create(not_a_study)

  testthat::expect_error(
    makeSrcFile(fileName = "f", projectPath = as.character(not_a_study), openFile = FALSE),
    "study repository root"
  )
  testthat::expect_error(
    makeSrcSqlFile(fileName = "f", projectPath = as.character(not_a_study), openFile = FALSE),
    "study repository root"
  )
  testthat::expect_error(
    makeTaskFile(nameOfTask = "t", projectPath = as.character(not_a_study), openFile = FALSE),
    "study repository root"
  )
  testthat::expect_error(
    makeDisseminationScript(name = "d", projectPath = as.character(not_a_study), open = FALSE),
    "study repository root"
  )

  testthat::expect_length(fs::dir_ls(not_a_study, recurse = TRUE, all = TRUE), 0)
})

testthat::test_that("study metadata is persisted under config.yml's default block and reads back", {
  root_dir <- withr::local_tempdir()

  sm <- makeStudyMeta(
    # A colon in the title would corrupt hand-assembled YAML; serialization goes
    # through yaml::as.yaml() so it must survive the round trip.
    studyTitle = "FILD: a title, with a colon",
    therapeuticArea = "Respiratory",
    studyType = "Characterization",
    contributors = list(
      setContributor(name = "Contributor One", email = "one@example.org", role = "developer"),
      setContributor(name = "Contributor Two", email = "two@example.org", role = "reviewer")
    ),
    studyTags = c("OMOP", "OHDSI"),
    studyDescription = "A study of things."
  )

  uly <- makeUlyssesStudySettings(
    repoName = "meta_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    dbConnectionBlocks = list(makeBlock(
      configBlockName = "optum_dod",
      cdmDatabaseSchema = "cdm",
      databaseName = "optum_v1",
      cohortTable = "ct",
      databaseLabel = "Optum DOD",
      dbServer = "srv",
      workDatabaseSchema = "work",
      tempEmulationSchema = "work"
    ))
  )
  suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))

  repo_path <- fs::path(root_dir, "meta_repo")
  config_path <- fs::path(repo_path, "config.yml")

  # The metadata lives under `default:`, which picard already reads with
  # config::get(). Nothing new appears at the top level, so database config-block
  # discovery -- setdiff(names(configList), reservedFields) -- is unaffected.
  configList <- yaml::read_yaml(config_path, eval.expr = FALSE)
  testthat::expect_setequal(names(configList), c("default", "optum_dod"))
  testthat::expect_equal(
    setdiff(names(configList), c("version", "projectName", "default")),
    "optum_dod"
  )

  testthat::expect_equal(config::get("studyTitle", file = config_path), "FILD: a title, with a colon")
  testthat::expect_equal(config::get("projectName", file = config_path), "meta_repo")
  testthat::expect_equal(config::get("version", file = config_path), "0.0.1")

  # The existing validators still accept the file.
  withr::with_dir(repo_path, {
    testthat::expect_no_error(suppressMessages(validateConfigYaml()))
    testthat::expect_no_error(suppressMessages(validateConfigBlockCompleteness(configBlock = "optum_dod")))
  })

  # Round trip: loadStudyMeta() rebuilds an equivalent StudyMeta.
  sm2 <- loadStudyMeta(projectPath = repo_path)
  testthat::expect_s3_class(sm2, "StudyMeta")
  testthat::expect_equal(
    picard:::study_meta_to_list(sm2),
    picard:::study_meta_to_list(sm)
  )

  # A study whose config predates the metadata change is told what is missing.
  # This has to be a real study on disk, not a lone config.yml in a temp dir:
  # loadStudyMeta() resolves the study root before reading any field, so a
  # directory that is not a study aborts earlier, on the resolution step.
  readr::write_lines(
    "default:\n  projectName: meta_repo\n  version: 0.0.1",
    config_path
  )
  testthat::expect_error(loadStudyMeta(projectPath = repo_path), "studyTitle")

  # And a directory that is not a study at all fails on resolution instead.
  not_a_study <- withr::local_tempdir()
  testthat::expect_error(loadStudyMeta(projectPath = not_a_study), "study repository root")
})

testthat::test_that("egp.md is authored at the root and copied into the Study Hub", {
  root_dir <- withr::local_tempdir()

  sm <- makeStudyMeta(
    studyTitle = "EGP Title Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
    )
  )

  uly <- makeUlyssesStudySettings(
    repoName = "egp_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    publishTargets = "quarto"
  )
  suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))

  repo_path <- fs::path(root_dir, "egp_repo")
  root_egp <- fs::path(repo_path, "egp.md")
  hub_egp <- fs::path(repo_path, "dissemination/publish/quarto/egp.qmd")

  # The root document is authored from the template with the study title filled in.
  testthat::expect_true(fs::file_exists(root_egp))
  root_lines <- readr::read_lines(root_egp)
  testthat::expect_equal(root_lines[1], "# EGP Title Study")
  testthat::expect_false(any(grepl("<<studyTitle>>", root_lines, fixed = TRUE)))

  # The hub copy is exactly the root document plus the DO-NOT-EDIT marker, so a
  # hand edit to the copy is pointless -- the next build overwrites it.
  testthat::expect_true(fs::file_exists(hub_egp))
  hub_lines <- readr::read_lines(hub_egp)
  testthat::expect_match(hub_lines[1], "AUTO-GENERATED", fixed = TRUE)
  testthat::expect_match(hub_lines[2], "egp.md", fixed = TRUE)
  testthat::expect_equal(hub_lines[-(1:3)], root_lines)

  # README.md and NEWS.md are copied the same way, for the same reason.
  for (copy in c("index.qmd", "news.qmd")) {
    first <- readr::read_lines(fs::path(repo_path, "dissemination/publish/quarto", copy), n_max = 1)
    testthat::expect_match(first, "AUTO-GENERATED", fixed = TRUE, info = copy)
  }

  # A re-sync overwrites a hand edit to the copy.
  readr::write_lines("# tampered", hub_egp)
  suppressMessages(picard:::syncRootDocsToHub(projectPath = as.character(repo_path)))
  testthat::expect_equal(readr::read_lines(hub_egp)[-(1:3)], root_lines)

  # The root document is required: the hub cannot be built without it.
  fs::file_delete(root_egp)
  testthat::expect_error(
    picard:::syncRootDocsToHub(projectPath = as.character(repo_path)),
    "egp.md"
  )
})

testthat::test_that("egp.md is scaffolded even when no publish target is declared", {
  root_dir <- withr::local_tempdir()

  sm <- makeStudyMeta(
    studyTitle = "No Hub Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
    )
  )
  uly <- makeUlyssesStudySettings(
    repoName = "no_hub_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm
  )
  suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))

  repo_path <- fs::path(root_dir, "no_hub_repo")

  # egp.md is a pipeline document, not part of the optional publish layer, so it
  # exists whether or not the study publishes a Study Hub.
  testthat::expect_true(fs::file_exists(fs::path(repo_path, "egp.md")))
  testthat::expect_false(fs::dir_exists(fs::path(repo_path, "dissemination/publish")))

  # Adding the hub later brings the copy in from the root.
  suppressMessages(makePublishTarget("quarto", projectPath = as.character(repo_path)))
  testthat::expect_true(fs::file_exists(fs::path(repo_path, "dissemination/publish/quarto/egp.qmd")))
})

testthat::test_that("publish targets are scaffolded only when declared, and can be added later", {
  root_dir <- withr::local_tempdir()

  sm <- makeStudyMeta(
    studyTitle = "Publish Target Study",
    therapeuticArea = "TA_PLACEHOLDER",
    studyType = "Characterization",
    contributors = list(
      setContributor(name = "Example Contributor", email = "contributor@example.org", role = "developer")
    )
  )

  uly <- makeUlyssesStudySettings(
    repoName = "publish_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    publishTargets = c("workbook", "deck")
  )
  testthat::expect_equal(uly$publishTargets, c("workbook", "deck"))

  suppressMessages(uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE))
  repo_path <- fs::path(root_dir, "publish_repo")

  # Declared targets exist, each with its own R/ for scripts (X-15).
  for (rel_path in c("dissemination/publish/workbook/R", "dissemination/publish/deck/R")) {
    testthat::expect_true(fs::dir_exists(fs::path(repo_path, rel_path)), info = rel_path)
  }
  # An undeclared target is absent, and so are the Study Hub files.
  testthat::expect_false(fs::dir_exists(fs::path(repo_path, "dissemination/publish/quarto")))

  # Added mid-study: the quarto target recovers studyTitle from the README.
  suppressMessages(makePublishTarget("quarto", projectPath = repo_path))
  testthat::expect_true(fs::file_exists(fs::path(repo_path, "dissemination/publish/quarto/_quarto.yml")))
  testthat::expect_match(
    readr::read_file(fs::path(repo_path, "dissemination/publish/quarto/_quarto.yml")),
    "Publish Target Study",
    fixed = TRUE
  )

  # Re-adding an existing target is a no-op, not an error.
  testthat::expect_no_error(
    suppressMessages(makePublishTarget("workbook", projectPath = repo_path))
  )

  # Unsupported targets are rejected at both entry points.
  testthat::expect_error(makePublishTarget("pdf", projectPath = repo_path), "quarto")
  testthat::expect_error(
    suppressWarnings(makeUlyssesStudySettings(
      repoName = "bad_repo", repoFolder = as.character(root_dir),
      studyMeta = sm, publishTargets = "ppt"
    )),
    "subset"
  )
})

testthat::test_that("addBlock appends and overwrite logic works for config.yml", {
  root_dir <- fs::file_temp("picard-addblock-test-")
  fs::dir_create(root_dir)
  on.exit(fs::dir_delete(root_dir), add = TRUE)

  sm <- makeStudyMeta(
    studyTitle = "Block Update Study",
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

  initial_block <- makeBlock(
    configBlockName = "db_main",
    cdmDatabaseSchema = "cdm_schema_initial",
    databaseName = "db_initial",
    cohortTable = "cohort_table_initial",
    databaseLabel = "DB Initial",
    dbServer = "server_main",
    workDatabaseSchema = "work_schema_initial",
    tempEmulationSchema = "temp_schema_initial"
  )

  uly <- makeUlyssesStudySettings(
    repoName = "block_repo",
    repoFolder = as.character(root_dir),
    studyMeta = sm,
    dbConnectionBlocks = list(initial_block)
  )

  uly$initUlyssesRepo(verbose = FALSE, openProject = FALSE)

  config_path <- fs::path(root_dir, "block_repo", "config.yml")

  new_block <- makeBlock(
    configBlockName = "db_secondary",
    cdmDatabaseSchema = "cdm_schema_secondary",
    databaseName = "db_secondary",
    cohortTable = "cohort_table_secondary",
    databaseLabel = "DB Secondary",
    dbServer = "server_secondary",
    workDatabaseSchema = "work_schema_secondary",
    tempEmulationSchema = "temp_schema_secondary"
  )

  testthat::expect_true(isTRUE(addBlock(new_block, configFilePath = config_path)))
  cfg <- readr::read_file(config_path)
  testthat::expect_true(grepl("db_secondary:", cfg, fixed = TRUE))

  duplicate_block <- makeBlock(
    configBlockName = "db_secondary",
    cdmDatabaseSchema = "cdm_schema_replacement",
    databaseName = "db_secondary_replacement",
    cohortTable = "cohort_table_secondary_replacement",
    databaseLabel = "DB Secondary Replacement",
    dbServer = "server_secondary",
    workDatabaseSchema = "work_schema_secondary_replacement",
    tempEmulationSchema = "temp_schema_secondary_replacement"
  )

  testthat::expect_error(
    addBlock(duplicate_block, configFilePath = config_path, overwrite = FALSE)
  )

  testthat::expect_true(isTRUE(addBlock(duplicate_block, configFilePath = config_path, overwrite = TRUE)))

  cfg2 <- readr::read_file(config_path)
  testthat::expect_true(grepl("cdm_schema_replacement", cfg2, fixed = TRUE))
})


testthat::test_that("makeTaskFile creates a numbered task script in analysis/tasks", {
  repo_ctx <- make_test_repo_for_file_creation("task_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  testthat::expect_no_error(
    makeTaskFile(
      nameOfTask = "Incidence Summary Table",
      author = "QA Analyst",
      description = "Create incidence summary output",
      projectPath = repo_ctx$repo_path,
      openFile = FALSE
    )
  )

  task_files <- fs::dir_ls(
    fs::path(repo_ctx$repo_path, "analysis/tasks"),
    glob = "*_incidence_summary_table.R",
    type = "file"
  )

  testthat::expect_equal(length(task_files), 1)
  task_text <- readr::read_file(task_files[[1]])
  testthat::expect_true(grepl("QA Analyst", task_text, fixed = TRUE))
  testthat::expect_true(grepl("Create incidence summary output", task_text, fixed = TRUE))
})

testthat::test_that("ExecutionSettings accepts a DBI-backed DatabaseConnector connection", {
  connection <- DatabaseConnector::connect(dbms = "sqlite", server = ":memory:")
  on.exit(DatabaseConnector::disconnect(connection))
  testthat::expect_false(inherits(connection, "DatabaseConnectorJdbcConnection"))

  es <- ExecutionSettings$new(
    connection = connection,
    cdmDatabaseSchema = "main",
    workDatabaseSchema = "main",
    cohortTable = "cohort_table",
    databaseName = "My Database"
  )
  testthat::expect_identical(es$getConnection(), connection)
})

testthat::test_that("setOutputFolder derives a version segment that matches the cohort-table suffix", {
  es <- ExecutionSettings$new(
    connectionDetails = DatabaseConnector::createConnectionDetails(
      dbms = "sqlite",
      server = ":memory:"
    ),
    cdmDatabaseSchema = "main",
    workDatabaseSchema = "main",
    cohortTable = "cohort_table",
    databaseName = "My Database"
  )

  execPath <- fs::path(withr::local_tempdir(), "exec", "results")

  # Non-semver namespace is normalized to lowercase snake_case, so the results
  # folder segment matches the cohort-table suffix from
  # createExecutionSettingsFromConfig() ("cohort_table_develop_ml").
  test_folder <- setOutputFolder(
    executionSettings = es,
    pipelineVersion = "Develop ML",
    taskName = "01_task",
    execPath = execPath
  )
  testthat::expect_equal(
    as.character(test_folder),
    as.character(fs::path(execPath, "my_database", "develop_ml", "01_task"))
  )
  testthat::expect_true(fs::dir_exists(test_folder))

  # Semantic versions pass through unchanged.
  prod_folder <- setOutputFolder(
    executionSettings = es,
    pipelineVersion = "1.2.3",
    taskName = "01_task",
    execPath = execPath
  )
  testthat::expect_equal(
    as.character(prod_folder),
    as.character(fs::path(execPath, "my_database", "1.2.3", "01_task"))
  )
})

testthat::test_that("isProductionPipelineVersion recognises the 'prod' sentinel and semver", {
  testthat::expect_true(isProductionPipelineVersion("prod"))
  testthat::expect_true(isProductionPipelineVersion("1.2.3"))
  testthat::expect_true(isProductionPipelineVersion("0.0.0"))

  testthat::expect_false(isProductionPipelineVersion("dev"))
  testthat::expect_false(isProductionPipelineVersion("develop_ml"))
  testthat::expect_false(isProductionPipelineVersion("production"))
  testthat::expect_false(isProductionPipelineVersion("1.2"))
  testthat::expect_false(isProductionPipelineVersion("v1.2.3"))
})

testthat::test_that("createExecutionSettingsFromConfig treats the default 'prod' as the production table", {
  repo_ctx <- make_test_repo_for_file_creation("ces_prod_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)
  withr::local_dir(repo_ctx$repo_path)

  home <- withr::local_tempdir()
  fs::dir_create(fs::path(home, ".picard"))
  readr::write_lines(
    c("server_placeholder:", "  dbms: sqlite", paste0("  server: ", fs::path(home, "cdm.sqlite"))),
    fs::path(home, ".picard", "secrets.yml")
  )
  local_picard_home(as.character(home))

  ces <- function(...) {
    suppressMessages(createExecutionSettingsFromConfig(
      configBlock = "db_placeholder",
      configFilePath = "config.yml",
      ...
    ))
  }

  # Default pipelineVersion ("prod") must NOT suffix the configured cohort table.
  testthat::expect_equal(ces()$cohortTable, "cohort_table_placeholder")

  # A test namespace still routes to a suffixed table.
  testthat::expect_equal(ces(pipelineVersion = "dev")$cohortTable, "cohort_table_placeholder_dev")

  # A semantic version is also left unchanged.
  testthat::expect_equal(ces(pipelineVersion = "1.2.3")$cohortTable, "cohort_table_placeholder")
})

testthat::test_that("makeSrcFile creates a snake_case utility R file in analysis/src", {
  repo_ctx <- make_test_repo_for_file_creation("src_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  testthat::expect_no_error(
    makeSrcFile(
      fileName = "Patient Utility Helpers",
      author = "QA Analyst",
      description = "Utility helpers for sanitized tests",
      projectPath = repo_ctx$repo_path,
      openFile = FALSE
    )
  )

  src_path <- fs::path(repo_ctx$repo_path, "analysis/src/patient_utility_helpers.R")
  testthat::expect_true(fs::file_exists(src_path))

  src_text <- readr::read_file(src_path)
  testthat::expect_true(grepl("QA Analyst", src_text, fixed = TRUE))
  testthat::expect_true(grepl("Utility helpers for sanitized tests", src_text, fixed = TRUE))
})

testthat::test_that("makeSrcSqlFile creates a snake_case sql template in analysis/src/sql", {
  repo_ctx <- make_test_repo_for_file_creation("sql_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  testthat::expect_no_error(
    makeSrcSqlFile(
      fileName = "Patient Count Query",
      author = "QA Analyst",
      description = "Sanitized SqlRender query template",
      projectPath = repo_ctx$repo_path,
      openFile = FALSE
    )
  )

  sql_path <- fs::path(repo_ctx$repo_path, "analysis/src/sql/patient_count_query.sql")
  testthat::expect_true(fs::file_exists(sql_path))

  sql_text <- readr::read_file(sql_path)
  testthat::expect_true(grepl("QA Analyst", sql_text, fixed = TRUE))
  testthat::expect_true(grepl("Sanitized SqlRender query template", sql_text, fixed = TRUE))
})

testthat::test_that("makeInputBuilderScript creates builder files for cohorts and concept sets", {
  repo_ctx <- make_test_repo_for_file_creation("builder_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  testthat::expect_no_error(
    makeInputBuilderScript(
      type = "importSql",
      category = "cohorts",
      projectPath = repo_ctx$repo_path,
      open = FALSE
    )
  )

  testthat::expect_no_error(
    makeInputBuilderScript(
      type = "importCapr",
      category = "conceptSets",
      projectPath = repo_ctx$repo_path,
      open = FALSE
    )
  )

  testthat::expect_true(fs::file_exists(fs::path(repo_ctx$repo_path, "inputs/cohorts/R/import_sql_cohort.R")))
  testthat::expect_true(fs::file_exists(fs::path(repo_ctx$repo_path, "inputs/conceptSets/R/import_capr_concept_set.R")))
})

# Testing: generated builder file names match the names sourceInputBuilderScripts() looks for.
testthat::test_that("makeInputBuilderScript names the dependent cohorts script build_dependent_cohorts.R", {
  repo_ctx <- make_test_repo_for_file_creation("builder_dep_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  makeInputBuilderScript(
    type = "buildDependentCohorts",
    category = "cohorts",
    projectPath = repo_ctx$repo_path,
    open = FALSE
  )

  cohorts_r <- fs::path(repo_ctx$repo_path, "inputs/cohorts/R")
  testthat::expect_true(fs::file_exists(fs::path(cohorts_r, "build_dependent_cohorts.R")))
  testthat::expect_false(fs::file_exists(fs::path(cohorts_r, "build_dependent_cohorts_cohort.R")))
})

testthat::test_that("makeDisseminationScript creates numbered scripts in dissemination/pretty/R", {
  repo_ctx <- make_test_repo_for_file_creation("diss_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  diss_dir <- fs::path(repo_ctx$repo_path, "dissemination/pretty/R")
  fs::dir_create(diss_dir)

  before_count <- length(fs::dir_ls(diss_dir, glob = "*.R", type = "file"))

  testthat::expect_no_error(
    makeDisseminationScript(
      name = "format results",
      projectPath = repo_ctx$repo_path,
      open = FALSE
    )
  )

  testthat::expect_no_error(
    makeDisseminationScript(
      name = "studyhub export",
      projectPath = repo_ctx$repo_path,
      open = FALSE
    )
  )

  after_files <- fs::dir_ls(diss_dir, glob = "*.R", type = "file")
  testthat::expect_equal(length(after_files), before_count + 2)
  testthat::expect_equal(length(fs::dir_ls(diss_dir, glob = "*_format_results.R", type = "file")), 1)
  testthat::expect_equal(length(fs::dir_ls(diss_dir, glob = "*_studyhub_export.R", type = "file")), 1)
})

testthat::test_that("makePrintFriendlyFile generates Rmd output from cohort JSON", {
  testthat::skip_if_not_installed("CirceR")

  repo_ctx <- make_test_repo_for_file_creation("printfriendly_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  json_target_dir <- fs::path(repo_ctx$repo_path, "inputs/cohorts/json/target")
  fs::dir_create(json_target_dir, recurse = TRUE)

  source_json <- testthat::test_path("test_files", "death.json")
  testthat::expect_true(fs::file_exists(source_json))
  fs::file_copy(source_json, fs::path(json_target_dir, "death.json"), overwrite = TRUE)

  output_base <- fs::path(repo_ctx$repo_path, "AI_translation")

  testthat::expect_no_error(
    makePrintFriendlyFile(
      cohorts_dir = fs::path(repo_ctx$repo_path, "inputs/cohorts"),
      output_base = output_base,
      verbose = FALSE
    )
  )

  out_file <- fs::path(output_base, "printFriendly/target/death - cohort_print_friendly.Rmd")
  testthat::expect_true(fs::file_exists(out_file))
})

# Testing: the category subfolder survives a path the old implementation could
# not parse. The prefix used to be stripped with sub() over normalizePath()
# output interpolated straight into a regex, so the match failed on any path
# holding a regex metacharacter -- and on every Windows path, where
# normalizePath() returns backslashes and `\U`/`\A` read as escapes. rel_dir
# then stayed a whole absolute path and the Rmd went somewhere nonsensical.
testthat::test_that("makePrintFriendlyFile keeps category subfolders when the path holds regex metacharacters", {
  testthat::skip_if_not_installed("CirceR")

  base <- withr::local_tempdir()
  cohorts_dir <- fs::path(base, "study (v1.0)+draft", "inputs", "cohorts")
  fs::dir_create(fs::path(cohorts_dir, "json", "target"), recurse = TRUE)
  fs::file_copy(
    testthat::test_path("test_files", "death.json"),
    fs::path(cohorts_dir, "json", "target", "death.json")
  )

  output_base <- fs::path(base, "study (v1.0)+draft", "AI_translation")

  written <- makePrintFriendlyFile(
    cohorts_dir = as.character(cohorts_dir),
    output_base = as.character(output_base),
    verbose = FALSE
  )

  out_file <- fs::path(output_base, "printFriendly", "target", "death - cohort_print_friendly.Rmd")
  testthat::expect_true(fs::file_exists(out_file))
  testthat::expect_equal(written, as.character(out_file))
})

testthat::test_that("initAgentMode is a no-op when agent files exist and reset = FALSE", {
  repo_ctx <- make_test_repo_for_file_creation("agent_noop_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  instructions_file <- fs::path(repo_ctx$repo_path, "AGENTS.md")
  readr::write_file("user-modified instructions", instructions_file)

  res <- initAgentMode(projectPath = repo_ctx$repo_path, verbose = FALSE)

  testthat::expect_true(res$already_existed)
  testthat::expect_equal(res$files_created, character(0))
  testthat::expect_equal(readr::read_file(instructions_file), "user-modified instructions")
})

testthat::test_that("initAgentMode reset = TRUE replaces existing agent files", {
  repo_ctx <- make_test_repo_for_file_creation("agent_reset_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  instructions_file <- fs::path(repo_ctx$repo_path, "AGENTS.md")
  readr::write_file("stale instructions from an old picard version", instructions_file)

  stale_doc <- fs::path(repo_ctx$repo_path, ".agent", "reference-docs", "99-removed-doc.md")
  readr::write_file("doc removed in newer picard versions", stale_doc)

  res <- initAgentMode(projectPath = repo_ctx$repo_path, verbose = FALSE, reset = TRUE)

  testthat::expect_false(res$already_existed)
  testthat::expect_true("AGENTS.md" %in% res$files_created)
  testthat::expect_false(
    grepl("stale instructions", readr::read_file(instructions_file), fixed = TRUE)
  )
  testthat::expect_false(fs::file_exists(stale_doc))
  testthat::expect_true(
    fs::file_exists(fs::path(repo_ctx$repo_path, ".agent", "reference-docs", "01-repository-structure.md"))
  )
})

testthat::test_that("initAgentMode migrates the legacy copilot layout", {
  repo_ctx <- make_test_repo_for_file_creation("agent_legacy_repo")
  on.exit(fs::dir_delete(repo_ctx$root_dir), add = TRUE)

  repo_path <- repo_ctx$repo_path

  # Simulate a repo created by a pre-.agent picard version
  fs::file_delete(fs::path(repo_path, "AGENTS.md"))
  fs::dir_delete(fs::path(repo_path, ".agent"))
  readr::write_file("legacy root instructions", fs::path(repo_path, "copilot-instructions.md"))
  fs::dir_create(fs::path(repo_path, ".github", "reference-docs"))
  readr::write_file("legacy copy", fs::path(repo_path, ".github", "copilot-instructions.md"))
  readr::write_file("legacy doc", fs::path(repo_path, ".github", "reference-docs", "01-old.md"))
  fs::dir_create(fs::path(repo_path, ".github", "workflows"))
  readr::write_file("user workflow", fs::path(repo_path, ".github", "workflows", "check.yml"))
  readr::write_lines(
    c(".Rhistory", ".github/", "copilot-instructions.md", "exec/"),
    fs::path(repo_path, ".gitignore")
  )

  res <- initAgentMode(projectPath = repo_path, verbose = FALSE)

  testthat::expect_false(res$already_existed)
  testthat::expect_true("copilot-instructions.md" %in% res$files_removed)
  testthat::expect_true(fs::file_exists(fs::path(repo_path, "AGENTS.md")))
  testthat::expect_true(fs::dir_exists(fs::path(repo_path, ".agent", "reference-docs")))
  testthat::expect_false(fs::file_exists(fs::path(repo_path, "copilot-instructions.md")))
  testthat::expect_false(fs::file_exists(fs::path(repo_path, ".github", "copilot-instructions.md")))
  testthat::expect_false(fs::dir_exists(fs::path(repo_path, ".github", "reference-docs")))
  # user-managed .github content is preserved
  testthat::expect_true(fs::file_exists(fs::path(repo_path, ".github", "workflows", "check.yml")))

  ignore_lines <- trimws(readr::read_lines(fs::path(repo_path, ".gitignore")))
  testthat::expect_false(".github/" %in% ignore_lines)
  testthat::expect_false("copilot-instructions.md" %in% ignore_lines)
  testthat::expect_true(".agent/" %in% ignore_lines)
  testthat::expect_true("AGENTS.md" %in% ignore_lines)
})
