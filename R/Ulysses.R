#' UlyssesStudy R6 Class
#'
#' @description
#' Configuration and initialization class for Ulysses study repositories.
#' This class manages the creation and setup of a new study repository,
#' including directory structure, configuration files, and version control initialization.
#'
#' @details
#' UlyssesStudy encapsulates the configuration needed to set up a new Ulysses-based
#' study environment. It manages study metadata and database connection blocks.
#' Database schema and credential details are held per-block in DbConfigBlock.
#'
#' ## Active Fields
#'
#' - `repoName`: Study repository name (read/write)
#' - `repoFolder`: Parent directory for the repository (read/write)
#' - `studyMeta`: StudyMeta object containing metadata (read/write)
#' - `dbConnectionBlocks`: List of DbConfigBlock objects (read/write)
#' - `gitRemote`: Optional git remote URL (read/write)
#' - `renvLockFile`: Optional path to renv lock file (read/write)
#'
#' ## Methods
#'
#' - `initialize()`: Create and configure a new UlyssesStudy instance
#' - `initUlyssesRepo()`: Initialize the full repository structure
#'
#' @export
UlyssesStudy <- R6::R6Class(
  classname = "UlyssesStudy",
  public = list(
    #' @description
    #' Initialize a new UlyssesStudy instance with configuration parameters.
    #'
    #' @param repoName Character string. Name of the study repository.
    #' @param repoFolder Character string. Parent directory where the repository will be created.
    #' @param studyMeta StudyMeta object. Contains study metadata and configuration.
    #' @param dbConnectionBlocks List of DbConfigBlock objects. Optional database configurations.
    #' @param gitRemote Character string. Optional URL for git remote repository.
    #' @param renvLockFile Character string. Optional path to renv lock file for reproducibility.
    #' @param publishTargets Character vector. Optional publish targets to scaffold --
    #'   any of `"quarto"`, `"workbook"` and `"deck"`. Publishing is optional, so the
    #'   default `NULL` scaffolds no `dissemination/publish/` folders.
    #'
    #' @return Invisibly returns self for method chaining.
    initialize = function(repoName,
                          repoFolder,
                          studyMeta,
                          dbConnectionBlocks = NULL,
                          gitRemote = NULL,
                          renvLockFile = NULL,
                          publishTargets = NULL
    ) {

      checkmate::assert_string(x = repoName, min.chars = 1)
      private[[".repoName"]] <- repoName

      checkmate::assert_string(x = repoFolder, min.chars = 1)
      private[[".repoFolder"]] <- repoFolder

      checkmate::assert_class(x = studyMeta, classes = "StudyMeta")
      private[[".studyMeta"]] <- studyMeta

      checkmate::assert_list(x = dbConnectionBlocks, types = "DbConfigBlock", null.ok = TRUE)
      if (!is.null(dbConnectionBlocks)) {
        private[[".dbConnectionBlocks"]] <- dbConnectionBlocks
      }

      checkmate::assert_string(x = gitRemote, null.ok = TRUE)
      private[[".gitRemote"]] <- gitRemote

      checkmate::assert_string(x = renvLockFile, null.ok = TRUE)
      private[[".renvLockFile"]] <- renvLockFile

      checkmate::assert_subset(
        x = publishTargets,
        choices = names(picard_publish_targets()),
        empty.ok = TRUE
      )
      private[[".publishTargets"]] <- unique(publishTargets)
    },

    #' @description
    #' Initialize the complete Ulysses repository structure and configuration.
    #'
    #' This method performs the following initialization steps:
    #' 1. Creates the R project directory and Rproj file
    #' 2. Establishes the standard directory structure
    #' 3. Creates initialization files (README, NEWS, configuration files)
    #' 4. Sets up Quarto documentation
    #' 5. Creates main execution file
    #' 6. Initializes agent skills configuration
    #' 7. Initializes git repository
    #'
    #' The repository directory may already exist if it is empty. To initialize
    #' into a directory that already contains files, set `allowExisting = TRUE`:
    #' only scaffold files that are missing are added, existing files are never
    #' overwritten, and the required entries are merged into an existing
    #' `.gitignore`. If the directory is already a git repository, nothing is
    #' committed or pushed; review and commit the added files yourself.
    #'
    #' @param verbose Logical. If TRUE (default), displays informative messages during initialization.
    #' @param openProject Logical. If TRUE, opens the project in a new RStudio session after initialization.
    #' @param allowExisting Logical. If TRUE, initialize into an existing, non-empty
    #'   directory by adding only the missing scaffold files. Default is FALSE,
    #'   which aborts when the directory contains any files.
    #'
    #' @return Invisibly returns the path to the initialized repository.
    initUlyssesRepo = function(verbose = TRUE, openProject = FALSE, allowExisting = FALSE) {
      checkmate::assert_flag(allowExisting)
      repoPath <- private$.getRepoPath()

      isPopulated <- fs::dir_exists(repoPath) && length(fs::dir_ls(repoPath, all = TRUE)) > 0
      if (isPopulated && !allowExisting) {
        cli::cli_abort(c(
          "Repository directory already exists and is not empty: {.file {repoPath}}",
          i = "Set {.code allowExisting = TRUE} to add the missing Ulysses files without overwriting existing ones, or choose a different {.arg repoName} or {.arg repoFolder}."
        ))
      }

      if (verbose) cli::cli_h2("Initializing Ulysses Repository")

      tryCatch({
        if (isPopulated) {
          private$.initExistingRepo(repoPath, verbose)
        } else {
          private$.initNewRepo(repoPath, verbose)
        }

        cli::cli_alert_success("Repository successfully initialized at {repoPath}")

        if (openProject) {
          cli::cli_inform("Opening project in new session...")
          rstudio_open_project(repoPath)
        }
      }, error = function(e) {
        cli::cli_abort("Failed to initialize repository: {e$message}")
      })

      invisible(repoPath)
    }
  ),
  private = list(
    .repoName = NULL,
    .repoFolder = NULL,
    .studyMeta = NULL,
    .dbConnectionBlocks = NULL,
    .gitRemote = NULL,
    .renvLockFile = NULL,
    .publishTargets = NULL,

    # Helper method to get expanded repository path
    .getRepoPath = function() {
      fs::path(private$.repoFolder, private$.repoName) |> fs::path_expand()
    },

    .initNewRepo = function(repoPath, verbose) {
      if (verbose) cli::cli_inform("Creating R project directory...")
      fs::dir_create(repoPath, recurse = TRUE)
      usethis::local_project(repoPath, force = TRUE)
      private$.scaffoldFiles(verbose)

      if (verbose) cli::cli_inform("Initializing git repository...")
      private$.initGit()

      if (verbose) cli::cli_inform("Setting up renv configuration...")
      private$.addRenvLockFile()
      invisible(NULL)
    },

    # Builds the scaffold in a staging directory, then copies over only the
    # files missing from repoPath so existing content is never overwritten.
    .initExistingRepo = function(repoPath, verbose) {
      if (verbose) cli::cli_inform("Directory {.file {repoPath}} already exists; adding missing Ulysses files...")

      stageFolder <- fs::file_temp("ulysses-stage-")
      fs::dir_create(stageFolder)
      on.exit(fs::dir_delete(stageFolder), add = TRUE)
      stagePath <- private$.stageScaffold(stageFolder)

      stagedFiles <- fs::dir_ls(stagePath, recurse = TRUE, all = TRUE, type = "file")
      relFiles <- fs::path_rel(stagedFiles, start = stagePath)
      targetFiles <- fs::path(repoPath, relFiles)
      isMissing <- !fs::file_exists(targetFiles)

      existingRproj <- fs::dir_ls(repoPath, glob = "*.Rproj", type = "file")
      if (length(existingRproj) > 0) {
        isMissing[fs::path_ext(relFiles) == "Rproj" & fs::path_dir(relFiles) == "."] <- FALSE
      }

      fs::dir_create(unique(fs::path_dir(targetFiles[isMissing])))
      fs::file_copy(stagedFiles[isMissing], targetFiles[isMissing])

      if (verbose) {
        cli::cli_alert_success("Added {sum(isMissing)} Ulysses file{?s} to {.file {repoPath}}")
        keptFiles <- relFiles[!isMissing]
        if (length(keptFiles) > 0) {
          cli::cli_alert_info("Kept {length(keptFiles)} existing file{?s} unchanged: {.file {keptFiles}}")
        }
      }

      usethis::local_project(repoPath, force = TRUE)
      private$.addGitIgnore()

      if (fs::dir_exists(fs::path(repoPath, ".git"))) {
        cli::cli_alert_info("Existing git repository detected; review and commit the added files.")
      } else {
        if (verbose) cli::cli_inform("Initializing git repository...")
        private$.initGit()
      }
      invisible(NULL)
    },

    # Scaffolds the repository under stageFolder by temporarily pointing
    # repoFolder there. Output is suppressed since it would show staging paths.
    .stageScaffold = function(stageFolder) {
      repoFolder <- private$.repoFolder
      private$.repoFolder <- stageFolder
      on.exit(private$.repoFolder <- repoFolder, add = TRUE)

      stagePath <- private$.getRepoPath()
      fs::dir_create(stagePath)
      usethis::local_project(stagePath, force = TRUE, quiet = TRUE)
      utils::capture.output(suppressMessages({
        private$.scaffoldFiles(verbose = FALSE)
        private$.addRenvLockFile()
      }))
      stagePath
    },

    .scaffoldFiles = function(verbose) {
      repoPath <- private$.getRepoPath()
      private$.initRProj()

      if (verbose) cli::cli_inform("Creating directory structure...")
      listDefaultFolders(repoPath = repoPath)

      if (verbose) cli::cli_inform("Creating initialization files...")
      private$.initReadMe()
      private$.initNews()
      private$.initEgp()
      private$.initConfigFile()
      private$.initPublishTargets()
      private$.initMainExec()
      private$.initAgent()

      if (verbose) cli::cli_inform("Creating pre-pipeline builder scripts...")
      private$.populateBuilderScripts(repoPath, verbose)
      invisible(NULL)
    },

    # Written as a scaffold file rather than through usethis (which has no
    # .gitattributes verb), so .initExistingRepo()'s copy-only-what-is-missing
    # pass picks it up and never overwrites one a study already has.
    .addGitAttributes = function() {
      repoPath <- private$.getRepoPath()
      attributesPath <- fs::path(repoPath, ".gitattributes")

      gitAttributes <- fs::path_package("picard", "templates/gitattributes.txt") |>
        readr::read_file()

      readr::write_file(x = gitAttributes, file = attributesPath)
      cli::cli_alert_success("Created {.file {fs::path_rel(attributesPath, start = repoPath)}}")

      return(invisible(attributesPath))
    },

    .addGitIgnore = function() {
      usethis::use_git_ignore(
        c(".Rproj.user", ".Ruserdata", ".Rhistory", ".RData",
          ".Renviron", "errorReportSql.txt", ".agent/", "AGENTS.md", "exec/",
          # No longer scaffolded (D3). Ignored defensively so an ad-hoc junk
          # drawer cannot commit whatever is dropped into it.
          "extras/",
          # Quarto build output (X-15).
          "dissemination/publish/quarto/_site/", ".quarto/")
      )
    },

    # File initialization methods
    .initRProj = function() {
      repoPath <- private$.getRepoPath()
      repoName <- private$.repoName
      
      tryCatch({
        projLines <- fs::path_package("picard", "templates/rproj.txt") |>
          readr::read_file()
        
        projFile <- fs::path(repoPath, repoName, ext = "Rproj")
        readr::write_file(x = projLines, file = projFile)
        
        cli::cli_alert_success("Created {.file {fs::path_rel(projFile)}}")
        
        private$.addGitIgnore()
        private$.addGitAttributes()
      }, error = function(e) {
        cli::cli_abort("Failed to initialize R project: {e$message}")
      })
      
      invisible(NULL)
    },

    .initReadMe = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        initReadMeFn(sm = private$.studyMeta, repoName = private$.repoName, repoPath = repoPath)
      }, error = function(e) {
        cli::cli_abort("Failed to initialize README: {e$message}")
      })
      invisible(NULL)
    },

    .initNews = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        initNewsFn(repoName = private$.repoName, repoPath = repoPath)
      }, error = function(e) {
        cli::cli_abort("Failed to initialize NEWS: {e$message}")
      })
      invisible(NULL)
    },

    .initEgp = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        initEgpFn(sm = private$.studyMeta, repoPath = repoPath)
      }, error = function(e) {
        cli::cli_abort("Failed to initialize EGP: {e$message}")
      })
      invisible(NULL)
    },

    .makeConfigFile = function() {
      repoPath <- private$.getRepoPath()
      repoName <- private$.repoName
      dbBls <- self$dbConnectionBlocks

      tryCatch({
        if (length(dbBls) > 0) {
          dbBlocks <- purrr::map_chr(
            dbBls,
            ~.x$writeBlockSection()
          ) |> glue::glue_collapse(sep = "\n\n")
        } else {
          dbBlocks <- ""
        }

        studyMetaBlock <- study_meta_yaml_block(studyMeta = private$.studyMeta)

        header <- fs::path_package(package = "picard", "templates/configHeader.txt") |>
          readr::read_file() |>
          glue::glue()

        configFile <- c(header, dbBlocks) |>
          glue::glue_collapse(sep = "\n\n")

        configPath <- fs::path(repoPath, "config.yml")
        readr::write_lines(
          x = configFile,
          file = configPath
        )

        cli::cli_alert_success("Created {.file {fs::path_rel(configPath, start = repoPath)}}")
      }, error = function(e) {
        cli::cli_abort("Failed to initialize config: {e$message}")
      })
      invisible(NULL)
    },

    .initConfigFile = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        private$.makeConfigFile()
      }, error = function(e) {
        cli::cli_abort("Failed to initialize config: {e$message}")
      })
      invisible(NULL)
    },

    .initGit = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        gert::git_init(repoPath)
        
        if (!is.null(private$.gitRemote)) {
          git_remote_ulysses(
            gitRemoteUrl = private$.gitRemote,
            gitRemoteName = "origin"
          )
        } else {
          gert::git_add(files = ".")
          gert::git_commit_all(message = "Initialize Ulysses Repo for study")
        }
        cli::cli_alert_success("Git repository initialized")
      }, error = function(e) {
        cli::cli_abort("Failed to initialize git: {e$message}")
      })
      invisible(NULL)
    },

    .addRenvLockFile = function() {
      repoPath <- private$.getRepoPath()
      
      if (!is.null(private$.renvLockFile)) {
        tryCatch({
          # Verify source file exists
          if (!fs::file_exists(private$.renvLockFile)) {
            stop("renvLockFile does not exist: ", private$.renvLockFile)
          }
          
          # Copy file to repository root
          fs::file_copy(
            path = private$.renvLockFile,
            new_path = fs::path(repoPath, "renv.lock"),
            overwrite = TRUE
          )
          
          cli::cli_alert_success("renv.lock file copied to {fs::path_rel(repoPath)}")
        }, error = function(e) {
          cli::cli_abort("Failed to copy renv.lock file: {e$message}")
        })
      } else {
        cli::cli_alert_info("No renvLockFile supplied. Consider running {.code renv::init()} in your project to set up a reproducible environment.")
      }
      
      invisible(NULL)
    },

    # Publishing is step 5 of a run and is OPTIONAL (D1/D3), so nothing under
    # `dissemination/publish/` is scaffolded unless the study declared it. Runs
    # after .initReadMe()/.initNews() because the quarto target copies both into
    # index.qmd and news.qmd.
    .initPublishTargets = function() {
      targets <- private$.publishTargets
      if (length(targets) == 0) {
        return(invisible(targets))
      }

      repoPath <- private$.getRepoPath()
      for (target in targets) {
        # Same shape as makePublishTarget(): folders from the one authority for
        # every target, then the files, which only quarto has.
        create_publish_target_folder(repoPath = repoPath, target = target)

        if (target == "quarto") {
          private$.initQuarto()
        } else {
          cli::cli_alert_success(
            "Created {picard_publish_targets()[[target]]} publish target in dissemination/publish/{target}"
          )
        }
      }

      return(invisible(targets))
    },

    .initQuarto = function() {
      tryCatch({
        initStudyHubFiles(
          repoName = private$.repoName,
          repoFolder = private$.repoFolder,
          studyTitle = private$.studyMeta$studyTitle
        )
      }, error = function(e) {
        cli::cli_abort("Failed to initialize Quarto files: {e$message}")
      })
      invisible(NULL)
    },

    .initMainExec = function() {
      tryCatch({
        hasBlocks <- length(private$.dbConnectionBlocks) > 0
        configBlocks <- if (hasBlocks) {
          purrr::map_chr(private$.dbConnectionBlocks, ~.x$configBlockName)
        } else {
          ""
        }
        
        addMainFile(
          repoName = private$.repoName,
          repoFolder = private$.repoFolder,
          configBlocks = configBlocks,
          studyName = private$.studyMeta$studyTitle
        )
      }, error = function(e) {
        cli::cli_abort("Failed to initialize main execution file: {e$message}")
      })
      invisible(NULL)
    },


    .initAgent = function() {
      repoPath <- private$.getRepoPath()
      tryCatch({
        # Prepare template substitutions for the study
        studyName <- private$.studyMeta$studyTitle
        projectName <- ifelse(
          !is.null(private$.studyMeta$projectName) && private$.studyMeta$projectName != "",
          private$.studyMeta$projectName,
          private$.repoName
        )

        write_agent_files(
          repoPath = repoPath,
          studyName = studyName,
          projectName = projectName,
          databaseLabel = "Database",
          repoName = private$.repoName
        )
      }, error = function(e) {
        cli::cli_abort("Failed to initialize agent configuration: {e$message}")
      })
      invisible(NULL)
    },

    .populateBuilderScripts = function(repoPath, verbose = TRUE) {
      tryCatch({
        # Define builder scripts to create
        # Format: list(type = "...", category = "...")
        builderScripts <- list(
          list(type = "importAtlas", category = "conceptSets"),
          list(type = "importCapr", category = "conceptSets"),
          list(type = "importAtlas", category = "cohorts"),
          list(type = "importCapr", category = "cohorts"),
          list(type = "importSql", category = "cohorts"),
          list(type = "buildDependentCohorts", category = "cohorts")
        )
        
        # Create each builder script
        for (script in builderScripts) {
          tryCatch({
            makeInputBuilderScript(
              type = script$type,
              category = script$category,
              projectPath = repoPath,
              open = FALSE
            )
          }, error = function(e) {
            cli::cli_warn("Failed to create {script$category}/{script$type} builder script: {e$message}")
          })
        }
        
        cli::cli_alert_success("Created all pre-pipeline builder scripts")
        invisible(NULL)
      }, error = function(e) {
        cli::cli_abort("Failed to populate builder scripts: {e$message}")
      })
    }
  ),
  active = list(
    #' @field repoName Study repository name. Can be read or set with validation.
    repoName = function(value) {
      if (missing(value)) return(private$.repoName)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".repoName"]] <- value
      cli::cli_alert_info("Updated {.field repoName}")
    },

    #' @field repoFolder Parent directory for the repository. Can be read or set with validation.
    repoFolder = function(value) {
      if (missing(value)) return(private$.repoFolder)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".repoFolder"]] <- value
      cli::cli_alert_info("Updated {.field repoFolder}")
    },

    #' @field dbConnectionBlocks List of DbConfigBlock objects managing multiple database connections. Can be read or set with class validation.
    dbConnectionBlocks = function(value) {
      if (missing(value)) return(private$.dbConnectionBlocks)
      checkmate::assert_list(x = value, types = "DbConfigBlock", null.ok = TRUE)
      private[[".dbConnectionBlocks"]] <- value
      cli::cli_alert_info("Updated {.field dbConnectionBlocks}")
    },



    #' @field publishTargets Character vector of optional publish targets to scaffold. Can be read or set with validation.
    publishTargets = function(value) {
      if (missing(value)) return(private$.publishTargets)
      checkmate::assert_subset(
        x = value,
        choices = names(picard_publish_targets()),
        empty.ok = TRUE
      )
      private[[".publishTargets"]] <- unique(value)
      cli::cli_alert_info("Updated {.field publishTargets}")
    },

    #' @field studyMeta StudyMeta object containing study metadata and configuration. Can be read or set with class validation.
    studyMeta = function(value) {
      if(missing(value)) return(private$.studyMeta)
      checkmate::assert_class(x = value, classes = "StudyMeta")
      private[[".studyMeta"]] <- value
      cli::cli_alert_info("Updated {.field studyMeta}")
    },

    #' @field gitRemote Optional URL for git remote repository. Can be read or set with validation.
    gitRemote = function(value) {
      if (missing(value)) return(private$.gitRemote)
      checkmate::assert_string(x = value, null.ok = TRUE)
      private[[".gitRemote"]] <- value
      cli::cli_alert_info("Updated {.field gitRemote}")
    },

    #' @field renvLockFile Optional path to renv lock file for reproducibility. Can be read or set with validation.
    renvLockFile = function(value) {
      if (missing(value)) return(private$.renvLockFile)
      checkmate::assert_string(x = value, null.ok = TRUE)
      private[[".renvLockFile"]] <- value
      cli::cli_alert_info("Updated {.field renvLockFile}")
    }
  )
)

# Sub options classes ------------

#' ContributorLine R6 Class
#'
#' @description
#' Represents a contributor to a study with associated contact and role information.
#' This class stores metadata about individuals contributing to a research study.
#'
#' @details
#' ContributorLine encapsulates contributor information including name, email, and role.
#' Used within StudyMeta to maintain a structured list of study contributors.
#'
#' ## Active Fields
#'
#' - `name`: Contributor's name (read/write)
#' - `email`: Contributor's email address (read/write)
#' - `role`: Contributor's role in the study (read/write)
#'
#' ## Methods
#'
#' - `initialize()`: Create and configure a new ContributorLine instance
#' - `printContributorLine()`: Generate formatted contributor information string
#'
#' @export
ContributorLine <- R6::R6Class(
  classname = "ContributorLine",
  public = list(
    #' @description
    #' Initialize a new ContributorLine instance.
    #'
    #' @param name Character string. Contributor's full name.
    #' @param email Character string. Contributor's email address.
    #' @param role Character string. Contributor's role in the study.
    #'
    #' @return Invisibly returns self.
    initialize = function(name, email, role) {
      checkmate::assert_string(x = name, min.chars = 1)
      checkmate::assert_string(x = email, min.chars = 1)
      checkmate::assert_string(x = role, min.chars = 1)
      private[[".name"]] <- name
      private[[".email"]] <- email
      private[[".role"]] <- role
    },
    #' @description
    #' Generate a formatted string representation of the contributor.
    #'
    #' @return Character string with formatted contributor information.
    printContributorLine = function() {
      txt <- glue::glue("Name: {private$.name} | Email: {private$.email} | Role: {private$.role}")
      return(txt)
    }
  ),
  private = list(
    .name = NA_character_,
    .email = NA_character_,
    .role = NA_character_
  ),
  active = list(
    #' @field name Contributor's full name. Can be read or set with validation.
    name = function(value) {
      if (missing(value)) return(private$.name)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".name"]] <- value
      cli::cli_alert_info("Updated contributor {.field name}")
    },

    #' @field email Contributor's email address. Can be read or set with validation.
    email = function(value) {
      if (missing(value)) return(private$.email)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".email"]] <- value
      cli::cli_alert_info("Updated contributor {.field email}")
    },

    #' @field role Contributor's role in the study. Can be read or set with validation.
    role = function(value) {
      if (missing(value)) return(private$.role)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".role"]] <- value
      cli::cli_alert_info("Updated contributor {.field role}")
    }
  )
)

#' StudyMeta R6 Class
#'
#' @description
#' Comprehensive metadata container for a research study.
#' Manages study information including title, therapeutic area, type, contributors, links, and tags.
#'
#' @details
#' StudyMeta serves as the primary data container for study-level metadata. It coordinates
#' with the ContributorLine class to maintain contributor information and provides
#' methods for generating formatted output of study components.
#'
#' ## Active Fields
#'
#' - `studyTitle`: Title of the study (read/write)
#' - `therapeuticArea`: Therapeutic area of the study (read/write)
#' - `studyType`: Type of study conducted (read/write)
#' - `studyLinks`: Character vector of relevant study links (read/write)
#' - `studyTags`: Character vector of tags describing the study (read/write)
#' - `studyDescription`: Optional study description (read/write)
#' - `contributors`: List of ContributorLine objects (read/write)
#'
#' ## Methods
#'
#' - `initialize()`: Create and configure a new StudyMeta instance
#' - `listContributors()`: Generate formatted markdown list of contributors
#' - `listStudyTags()`: Generate formatted markdown list of study tags
#' - `listStudyLinks()`: Generate formatted markdown section of study resources
#'
#' @export
StudyMeta <- R6::R6Class(
  classname = "StudyMeta",
  public = list(
    #' @description
    #' Initialize a new StudyMeta instance with study metadata.
    #'
    #' @param studyTitle Character string. Title of the study.
    #' @param therapeuticArea Character string. Therapeutic area focus of the study.
    #' @param studyType Character string. Type of study (e.g., observational, interventional).
    #' @param contributors List of ContributorLine objects. Study team members.
    #' @param studyLinks Character vector. Optional URLs and references for the study.
    #' @param studyTags Character vector. Optional tags describing the study topics/characteristics.
    #' @param studyDescription Character string. Optional description of the study.
    #'
    #' @return Invisibly returns self.
    initialize = function(studyTitle,
                          therapeuticArea,
                          studyType,
                          contributors,
                          studyLinks = NULL,
                          studyTags = NULL,
                          studyDescription = NULL) {
      checkmate::assert_string(x = studyTitle, min.chars = 1)
      checkmate::assert_string(x = therapeuticArea, min.chars = 1)
      checkmate::assert_string(x = studyType, min.chars = 1)
      private[[".studyTitle"]] <- studyTitle
      private[[".therapeuticArea"]] <- therapeuticArea
      private[[".studyType"]] <- studyType

      checkmate::assert_character(x = studyLinks, null.ok = TRUE)
      if (!is.null(studyLinks)) {
        private[[".studyLinks"]] <- studyLinks
      }


      checkmate::assert_character(x = studyTags, null.ok = TRUE)
      if (!is.null(studyTags)) {
        private[[".studyTags"]] <- studyTags
      }

      checkmate::assert_string(x = studyDescription, null.ok = TRUE)
      private[[".studyDescription"]] <- studyDescription

      checkmate::assert_list(x = contributors, min.len = 1, types = "ContributorLine")
      private[[".contributors"]] <- contributors

    },

    #' @description
    #' Generate a formatted markdown list of all contributors.
    #'
    #' @return Character string with markdown-formatted contributor list.
    listContributors = function() {
      ctbs <- private$.contributors
      ctbsList <- purrr::map(
        private$.contributors,
        ~glue::glue("- {.x$role}: {.x$name} (email: {.x$email})")
      ) |>
        glue::glue_collapse(sep = "\n")
      ctbs2 <- c("## Contributors", ctbsList) |> glue::glue_collapse(sep = "\n\n")

      return(ctbs2)
    },

    #' @description
    #' Generate a formatted markdown list of study tags.
    #'
    #' @return Character string with markdown-formatted tag list.
    listStudyTags = function() {
      tags <- private$.studyTags
      if (length(tags) > 0) {
        tagList <- purrr::map(
          private$.studyTags,
          ~glue::glue("\t* {.x}")
        ) |>
          glue::glue_collapse(sep = "\n")
        tagList <- c("- Tags", tagList) |> glue::glue_collapse(sep = "\n")
      } else {
        tagList <- "- Tags (Please Add)"
      }

      return(tagList)
    },

    #' @description
    #' Generate a formatted markdown section of study resources and links.
    #'
    #' @return Character string with markdown-formatted section of study resources.
    listStudyLinks = function() {
      links <- private$.studyLinks
      if (length(links) > 0) {
        linksList <- purrr::map(
          private$.studyLinks,
          ~glue::glue("\t* {.x}")
        ) |>
          glue::glue_collapse(sep = "\n")
        linksList <- c("## Resources", links) |> glue::glue_collapse(sep = "\n\n")
      } else {
        linksList <- c("## Resources", "<!-- Place study Links as needed -->") |> glue::glue_collapse(sep = "\n\n")
      }

      return(linksList)
    }

  ),
  private = list(
    .studyTitle = NULL,
    .therapeuticArea = NULL,
    .studyType = NULL,
    .contributors = NULL,
    .studyLinks = NULL,
    .studyTags = NULL,
    .studyDescription = NULL
  ),
  active = list(
    #' @field studyTitle Title of the study. Can be read or set with validation.
    studyTitle = function(value) {
      if (missing(value)) return(private$.studyTitle)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".studyTitle"]] <- value
      cli::cli_alert_info("Updated {.field studyTitle}")
    },

    #' @field therapeuticArea Therapeutic area focus of the study. Can be read or set with validation.
    therapeuticArea = function(value) {
      if (missing(value)) return(private$.therapeuticArea)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".therapeuticArea"]] <- value
      cli::cli_alert_info("Updated {.field therapeuticArea}")
    },

    #' @field studyType Type of study conducted. Can be read or set with validation.
    studyType = function(value) {
      if (missing(value)) return(private$.studyType)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".studyType"]] <- value
      cli::cli_alert_info("Updated {.field studyType}")
    },

    #' @field studyTags Character vector of tags describing study topics and characteristics. Can be read or set with validation.
    studyTags = function(value) {
      if (missing(value)) return(private$.studyTags)
      checkmate::assert_character(x = value)
      private[[".studyTags"]] <- value
      cli::cli_alert_info("Updated {.field studyTags}")
    },

    #' @field studyDescription Optional description of the study. Can be read or set with validation.
    studyDescription = function(value) {
      if (missing(value)) return(private$.studyDescription)
      checkmate::assert_string(x = value, null.ok = TRUE)
      private[[".studyDescription"]] <- value
      cli::cli_alert_info("Updated {.field studyDescription}")
    },

    #' @field studyLinks Character vector of relevant study resource links and URLs. Can be read or set with validation.
    studyLinks = function(value) {
      if (missing(value)) return(private$.studyLinks)
      checkmate::assert_character(x = value)
      private[[".studyLinks"]] <- value
      cli::cli_alert_info("Updated {.field studyLinks}")
    },

    #' @field contributors List of ContributorLine objects representing study team members. Can be read or set with class validation.
    contributors = function(value) {
      if (missing(value)) return(private$.contributors)
      checkmate::assert_list(x = value, min.len = 1, types = "ContributorLine")
      private[[".contributors"]] <- value
      cli::cli_alert_info("Updated {.field contributors}")
    }
  )
)

#' DbConfigBlock R6 Class
#'
#' @description
#' Represents a database configuration block for connecting to a specific database.
#' Encapsulates database connection parameters and naming conventions used during study execution.
#'
#' @details
#' DbConfigBlock manages configuration for a single database connection within the Ulysses framework.
#' This includes CDM schema specifications, cohort table references, and database labeling.
#' Used to manage multiple database connections within a study.
#'
#' ## Active Fields
#'
#' - `configBlockName`: Unique identifier for this config block (read/write)
#' - `cdmDatabaseSchema`: Schema name containing the CDM (read/write)
#' - `cohortTable`: Table name for study cohorts (read/write)
#' - `databaseName`: Database identifier (read/write, defaults to configBlockName)
#' - `databaseLabel`: Human-readable database label (read/write)
#'
#' ## Methods
#'
#' - `initialize()`: Create and configure a new DbConfigBlock instance
#' - `writeBlockSection()`: Generate formatted configuration block text
#'
#' @export
DbConfigBlock <- R6::R6Class(
  classname = "DbConfigBlock",
  public = list(
    #' @description
    #' Initialize a new DbConfigBlock instance with database configuration.
    #'
    #' @param configBlockName Character string. Unique identifier for this configuration block.
    #' @param cdmDatabaseSchema Character string. Schema containing CDM data.
    #' @param cohortTable Character string. Table name for study cohorts.
    #' @param databaseName Character string. Optional database identifier (defaults to configBlockName).
    #' @param databaseLabel Character string. Optional human-readable database label (defaults to databaseName).
    #' @param dbServer Character string. Optional database server name for secrets.yml lookup (defaults to configBlockName).
    #' @param workDatabaseSchema Character string. Optional working schema for temp tables (per-block).
    #' @param tempEmulationSchema Character string. Optional temp table emulation schema (per-block).
    #'
    #' @return Invisibly returns self.
    initialize = function(configBlockName,
                          cdmDatabaseSchema,
                          cohortTable,
                          databaseName = NULL,
                          databaseLabel = NULL,
                          dbServer = NULL,
                          workDatabaseSchema = NULL,
                          tempEmulationSchema = NULL) {

      checkmate::assert_string(x = configBlockName, min.chars = 1)
      checkmate::assert_string(x = cdmDatabaseSchema, min.chars = 1)
      checkmate::assert_string(x = cohortTable, min.chars = 1)
      private[[".configBlockName"]] <- configBlockName
      private[[".cdmDatabaseSchema"]] <- cdmDatabaseSchema
      private[[".cohortTable"]] <- cohortTable

      checkmate::assert_string(x = databaseName, min.chars = 1, null.ok = TRUE)
      if (is.null(databaseName)) {
        private[[".databaseName"]] <- configBlockName
      } else {
        private[[".databaseName"]] <- databaseName
      }


      checkmate::assert_string(x = databaseLabel, min.chars = 1, null.ok = TRUE)
      if (is.null(databaseName) & is.null(databaseLabel)) {
        private[[".databaseLabel"]] <- configBlockName
      } else if (!is.null(databaseName) & is.null(databaseLabel)) {
        private[[".databaseLabel"]] <- databaseName
      } else {
        private[[".databaseLabel"]] <- databaseLabel
      }

      # dbServer defaults to configBlockName for single-DB-per-block simplicity
      if (is.null(dbServer)) {
        private[[".dbServer"]] <- configBlockName
      } else {
        checkmate::assert_string(x = dbServer, min.chars = 1)
        private[[".dbServer"]] <- dbServer
      }

      # Work and temp schemas are per-block (not study-level)
      checkmate::assert_string(x = workDatabaseSchema, min.chars = 1)
      private[[".workDatabaseSchema"]] <- workDatabaseSchema

      checkmate::assert_string(x = tempEmulationSchema, null.ok = TRUE)
      if (!is.null(tempEmulationSchema)) {
        private[[".tempEmulationSchema"]] <- tempEmulationSchema
      }
    },

    #' @description
    #' Generate a formatted configuration block section for the config file.
    #'
    #' @return Character string with formatted configuration block.
    #' @details Extracts all fields from the block's own private data,
    #'   including workDatabaseSchema and tempEmulationSchema which are
    #'   set per-block (not at the study level).
    writeBlockSection = function() {

      configBlockName <- private$.configBlockName
      dbServer <- private$.dbServer
      databaseName <- private$.databaseName
      databaseLabel <- private$.databaseLabel
      cdmSchema <- private$.cdmDatabaseSchema
      cohortTable <- private$.cohortTable
      workSchema <- private$.workDatabaseSchema
      tempSchema <- private$.tempEmulationSchema %||% ""

      configBlock <- fs::path_package(package = "picard", "templates/configBlock.txt") |>
        readr::read_file() |>
        glue::glue()

      return(configBlock)
    }
  ),
  private = list(
    .configBlockName = NULL,
    .cdmDatabaseSchema = NULL,
    .cohortTable = NULL,
    .databaseName = NULL,
    .databaseLabel = NULL,
    .dbServer = NULL,
    .workDatabaseSchema = NULL,
    .tempEmulationSchema = NULL
  ),
  active = list(
    #' @field configBlockName Unique identifier for this configuration block. Can be read or set with validation.
    configBlockName = function(value) {
      if (missing(value)) return(private$.configBlockName)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".configBlockName"]] <- value
      cli::cli_alert_info("Updated {.field configBlockName}")
    },

    #' @field cdmDatabaseSchema Schema name containing the CDM data. Can be read or set with validation.
    cdmDatabaseSchema = function(value) {
      if (missing(value)) return(private$.cdmDatabaseSchema)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".cdmDatabaseSchema"]] <- value
      cli::cli_alert_info("Updated {.field cdmDatabaseSchema}")
    },

    #' @field cohortTable Table name for study cohorts. Can be read or set with validation.
    cohortTable = function(value) {
      if (missing(value)) return(private$.cohortTable)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".cohortTable"]] <- value
      cli::cli_alert_info("Updated {.field cohortTable}")
    },

    #' @field databaseName Database identifier. Can be read or set with validation. Defaults to configBlockName.
    databaseName = function(value) {
      if (missing(value)) return(private$.databaseName)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".databaseName"]] <- value
      cli::cli_alert_info("Updated {.field databaseName}")
    },

    #' @field databaseLabel Human-readable database label for display. Can be read or set with validation.
    databaseLabel = function(value) {
      if (missing(value)) return(private$.databaseLabel)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".databaseLabel"]] <- value
      cli::cli_alert_info("Updated {.field databaseLabel}")
    },

    #' @field dbServer Database server name for secrets.yml lookup. Can be read or set with validation. Defaults to configBlockName.
    dbServer = function(value) {
      if (missing(value)) return(private$.dbServer)
      checkmate::assert_string(x = value, min.chars = 1)
      private[[".dbServer"]] <- value
      cli::cli_alert_info("Updated {.field dbServer}")
    },

    #' @field workDatabaseSchema Working schema for writing temporary tables. Per-block setting (not study-level).
    workDatabaseSchema = function(value) {
      if (missing(value)) return(private$.workDatabaseSchema)
      checkmate::assert_string(x = value, null.ok = TRUE)
      private[[".workDatabaseSchema"]] <- value
      cli::cli_alert_info("Updated {.field workDatabaseSchema}")
    },

    #' @field tempEmulationSchema Schema for emulating temporary tables (Oracle/Snowflake). Per-block setting.
    tempEmulationSchema = function(value) {
      if (missing(value)) return(private$.tempEmulationSchema)
      checkmate::assert_string(x = value, null.ok = TRUE)
      private[[".tempEmulationSchema"]] <- value
      cli::cli_alert_info("Updated {.field tempEmulationSchema}")
    }
  )
)

# Scaffold the study repository's directory structure (D3).
#
# Two scoping notes, both deliberate:
#
# 1. `inputs/conceptSets/` has no `sql/` and no `derived/`, unlike `inputs/cohorts/`.
#    This asymmetry is correct, not drift: concept sets have no derived tier and no SQL
#    source route, and both deviations already carry entries in
#    `manifest_parity_allowlist()`. Stated here because `test-manifest-parity.R`
#    otherwise commits the two manifests to parity.
#
# 2. Some folders are created by their `make*()` helper rather than here, so that a
#    study only grows the structure it uses:
#      - `analysis/src/sql/`      -> `makeSrcSqlFile()`
#      - `inputs/cohorts/R/sql/`  -> custom cohort-building templates
#      - `dissemination/publish/<target>/` -> `makePublishTarget()`, or the study's
#         declared `publishTargets` at init. Publishing is step 5 of a run and is
#         OPTIONAL (D1), so a study that publishes nothing gets no `publish/` folder
#         at all.
#    Their absence from this list is intentional.
#
# `exec/` is gitignored (see `.addGitIgnore()`), so a `.gitkeep` under it would never be
# tracked. Those folders are created without one.
#
# @return Character vector of the repo-relative folders created, invisibly.
listDefaultFolders <- function(repoPath) {
  checkmate::assert_string(x = repoPath)

  inputFolders <- c(
    "cohorts/json", "cohorts/sql", "cohorts/derived", "cohorts/R",
    "conceptSets/json", "conceptSets/R"
  )
  analysisFolders <- c("src", "tasks")
  execFolders <- c("logs", "results")
  disseminationFolders <- c("export", "pretty/R")

  trackedFolders <- c(
    paste("inputs", inputFolders, sep = "/"),
    paste("analysis", analysisFolders, sep = "/"),
    paste("dissemination", disseminationFolders, sep = "/")
  )
  ignoredFolders <- paste("exec", execFolders, sep = "/")
  folders <- c(trackedFolders, ignoredFolders)

  for (folder in folders) {
    fs::dir_create(fs::path(repoPath, folder), recurse = TRUE)
  }

  # A .gitkeep only earns its place where git would otherwise drop the empty folder.
  for (folder in trackedFolders) {
    fs::file_create(fs::path(repoPath, folder, ".gitkeep"))
  }

  return(invisible(folders))
}


initReadMeFn <- function(sm, repoName, repoPath) {
  # prep title
  title <- glue::glue("# {sm$studyTitle} (Id: {repoName})")
  # prep start badge
  badge <- glue::glue(
    "<!-- badge: start -->

      ![Study Status: Started](https://img.shields.io/badge/Study%20Status-Started-blue.svg)
      ![Version: 0.0.1](https://img.shields.io/badge/Version-0.0.1-yellow.svg)

    <!-- badge: end -->"
  )

  # create tag list
  tagList <- sm$listStudyTags()

  # prep study info
  info <-c(
    "## Study Information",
    glue::glue("- Study Id: {repoName}"),
    glue::glue("- Study Title: {sm$studyTitle}"),
    glue::glue("- Study Start Date: {lubridate::today()}"),
    glue::glue("- Expected Study End Date: {lubridate::today() + (365 * 2)}"),
    glue::glue("- Study Type: {sm$studyType}"),
    glue::glue("- Therapeutic Area: {sm$therapeuticArea}"),
    tagList
  ) |>
    glue::glue_collapse(sep = "\n")

  # Use the template placeholder when no description was supplied.
  desc <- c(
    "## Study Description",
    sm$studyDescription %||% "Add a short description about the study!"
  ) |>
    glue::glue_collapse(sep = "\n\n")

  # prep contributors
  contributors <- sm$listContributors()

  # prep links
  links <- sm$listStudyLinks()

  # combine and save to README file
  readmeLines <- c(
    title,
    badge,
    info,
    desc,
    contributors,
    links
  ) |>
    glue::glue_collapse(sep = "\n\n")

  readMePath <- fs::path(repoPath, "README.md")
  readr::write_lines(
    x = readmeLines,
    file = readMePath
  )

  cli::cli_alert_success("Created {.file {fs::path_rel(readMePath, start = repoPath)}}")
  invisible(readmeLines)
}


initNewsFn <- function(repoName, repoPath) {

  header <- glue::glue("# {repoName} 0.0.1")
  items <- c(
    glue::glue("- Run Date: {lubridate::today()}"),
    "- Initialize Ulysses Repo"
  ) |>
    glue::glue_collapse(sep = "\n")

  newsLines <- c(header, items) |>
    glue::glue_collapse(sep = "\n")

  newsPath <- fs::path(repoPath, "NEWS.md")
  readr::write_lines(
    x = newsLines,
    file = newsPath
  )

  cli::cli_alert_success("Created {.file {fs::path_rel(newsPath, start = repoPath)}}")
  invisible(newsLines)
}

# The Evidence Generation Plan is a key pipeline document, authored at the
# repository root alongside README.md and NEWS.md (D2). The root copy is
# authoritative: step 4 snapshots it into the export, and the Study Hub copies
# it to publish/quarto/egp.qmd rather than owning its own version.
initEgpFn <- function(sm, repoPath) {

  egpLines <- fs::path_package("picard", "templates/egp.md") |>
    readr::read_file() |>
    glue::glue(studyTitle = sm$studyTitle, .open = "<<", .close = ">>")

  egpPath <- fs::path(repoPath, "egp.md")
  readr::write_lines(
    x = egpLines,
    file = egpPath
  )

  cli::cli_alert_success("Created {.file {fs::path_rel(egpPath, start = repoPath)}}")
  invisible(egpLines)
}

updateNews <- function(versionNumber, projectPath = NULL, openFile = TRUE) {
  projectPath <- resolveStudyPath(projectPath = projectPath)

  repoName <- fs::path_file(projectPath)
  newsPath <- fs::path(projectPath, "NEWS.md")
  newsFile <- readr::read_file(file = newsPath)
  newsHeader <- glue::glue("# {repoName} {versionNumber}\n\t-Run Date: {lubridate::today()}")
  updateNewsFile <- c(newsHeader, newsFile) |> glue::glue_collapse(sep = "\n\n")
  readr::write_file(updateNewsFile, file = newsPath)

  cli::cli_alert_success("Updated {.file {fs::path_rel(newsPath, start = projectPath)}}")
  cli::cli_alert_warning("Add a bulleted description of changes to the new version.")
  if (openFile) {
    rstudio_navigate_to_file(file = newsPath)
    cli::cli_alert_info("Opening {.file NEWS.md} for edits")
  }
  invisible(updateNewsFile)
}



# `repoPath` is the directory written into, which is usually a subfolder of the
# study. `rootPath` is the study root, supplied so the message can report a
# repo-relative path; without it `fs::path_rel()` resolves against the working
# directory and emits a climbing `../../..` path whenever the two differ.
writeFileAndNotify <- function(x, repoPath, fileName, rootPath = NULL) {

  filePath <- fs::path(repoPath, fileName)

  readr::write_lines(
    x = x,
    file = filePath
  )

  shownPath <- filePath
  if (!is.null(rootPath)) {
    shownPath <- fs::path_rel(filePath, start = rootPath)
  }

  cli::cli_alert_success("Created {.file {shownPath}}")
  invisible(filePath)
}

#' Validate Ulysses Repository Structure
#'
#' @description Checks that a directory is a valid Ulysses-style repository
#' with all required files and folders.
#'
#' @param path Character. Path to the repository to validate. If NULL (default),
#'   uses the current working directory.
#'
#' @return List with validation results containing:
#'   - is_valid: Logical. TRUE if all requirements met
#'   - path: Character. Path that was validated
#'   - required_files: Data frame with required files and their status
#'   - required_dirs: Data frame with required directories and their status
#'   - summary: Character. Summary message
#'
#' @details
#' A valid Ulysses repository must contain:
#' - README.md file
#' - NEWS.md file
#' - config.yml file
#' - *.Rproj file (R project file)
#' - analysis/ directory
#'
#' @export
#' @examples
#' \dontrun{
#'   validateUlyssesStructure()  # Check current directory
#'   validateUlyssesStructure("/path/to/repo")  # Check specific directory
#' }
validateUlyssesStructure <- function(path = NULL) {
  # Use current working directory if path not provided
  if (is.null(path)) {
    path <- here::here()
  }
  
  checkmate::assert_string(x = path, min.chars = 1)
  path <- fs::path_expand(path)
  
  # Check if path exists
  if (!fs::dir_exists(path)) {
    cli::cli_alert_danger("Path does not exist: {path}")
    return(list(
      is_valid = FALSE,
      path = path,
      summary = glue::glue("Path does not exist: {path}")
    ))
  }
  
  # Required files
  required_files <- list(
    README = fs::path(path, "README.md"),
    NEWS = fs::path(path, "NEWS.md"),
    CONFIG = fs::path(path, "config.yml")
  )
  
  # Check for .Rproj file (any .Rproj file in the directory)
  rproj_files <- fs::dir_ls(path, glob = "*.Rproj", recurse = FALSE)
  required_files$RPROJ <- if (length(rproj_files) > 0) rproj_files[1] else NA_character_
  
  # Check which files exist
  files_status <- data.frame(
    file = names(required_files),
    path = unlist(required_files),
    exists = sapply(unlist(required_files), function(p) {
      if (is.na(p)) FALSE else fs::file_exists(p)
    }),
    row.names = NULL,
    stringsAsFactors = FALSE
  )
  
  # Required directories
  required_dirs_list <- list(
    analysis = fs::path(path, "analysis")
  )
  
  dirs_status <- data.frame(
    directory = names(required_dirs_list),
    path = unlist(required_dirs_list),
    exists = sapply(unlist(required_dirs_list), fs::dir_exists),
    row.names = NULL,
    stringsAsFactors = FALSE
  )
  
  # Determine overall validity
  files_valid <- all(files_status$exists)
  dirs_valid <- all(dirs_status$exists)
  is_valid <- files_valid && dirs_valid
  
  # Build summary message
  if (is_valid) {
    summary <- glue::glue("Valid Ulysses repository at {path}")
    cli::cli_alert_success(summary)
  } else {
    missing_files <- files_status$file[!files_status$exists]
    missing_dirs <- dirs_status$directory[!dirs_status$exists]
    
    missing_items <- c(
      if (length(missing_files) > 0) glue::glue("Missing files: {paste(missing_files, collapse = ', ')}"),
      if (length(missing_dirs) > 0) glue::glue("Missing directories: {paste(missing_dirs, collapse = ', ')}")
    )
    summary <- glue::glue("Invalid Ulysses repository at {path}. {paste(missing_items, collapse = '. ')}")
    cli::cli_alert_danger(summary)
  }
  
  # Return results
  list(
    is_valid = is_valid,
    path = path,
    required_files = files_status,
    required_dirs = dirs_status,
    summary = summary
  )
}
