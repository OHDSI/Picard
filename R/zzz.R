.onLoad <- function(libname, pkgname) {
  op <- options()
  op_picard <- list(
    picard.suppressIdRouteWarning = FALSE
  )
  to_set <- !(names(op_picard) %in% names(op))
  if (any(to_set)) {
    options(op_picard[to_set])
  }
  invisible(NULL)
}
# Helper: abort with install guidance when a Suggests package is missing.
# Used by the handful of entry points that genuinely need an optional package
# rather than making every study repo install it.
require_pkg <- function(pkg, why) {
  if (requireNamespace(pkg, quietly = TRUE)) {
    invisible(TRUE)
  }

  install_call <- paste0("install.packages(\"", pkg, "\")")
  cli::cli_abort(c(
    "The {.pkg {pkg}} package is required to {why}.",
    i = "Install it with {.code {install_call}}."
  ))
}

# Helper: resolve which study repository a file-adding verb should write into.
#
# This replaces `projectPath = here::here()` as the default for every verb that
# adds a file to a study. That default was wrong three independent ways:
#
#   * `here::here()` memoizes the project root for the session, so it does not
#     follow `setwd()`. A console that moves between studies keeps targeting
#     whichever one it saw first.
#   * `here` detects *an R project* (`.Rproj`, `.git`, `DESCRIPTION`, `.here`),
#     which is true of plenty of directories that are not studies -- including
#     the picard package itself.
#   * it assumes the session was scoped to the study by opening its `.Rproj` or
#     `cd`-ing first. Neither holds for a plain console, `Rscript`, or a
#     scheduled run.
#
# `findStudyProjectRoot()` is the right tool: it detects the study's own shape
# (`config.yml`, `README.md`, `analysis/`, `inputs/`, `dissemination/`), walks
# *up* so it works from any subdirectory, is computed per call so it follows
# `setwd()`, and aborts naming what it expected to find.
#
# **Resolve before you create.** An unresolved `fs::dir_create(recurse = TRUE)`
# is what used to leave `analysis/src/sql/` and `dissemination/pretty/R/` behind
# in unrelated directories: the verb half-built a study skeleton, then failed on
# the missing `config.yml`. Calling this first means a verb can only ever write
# inside a confirmed study.
#
# @param projectPath Character or NULL. Any path inside the study. NULL starts
#   from the working directory, which -- unlike `here::here()` -- is live.
# @return The study repository root, as an `fs_path`.
resolveStudyPath <- function(projectPath = NULL) {
  checkmate::assert_string(x = projectPath, min.chars = 1, null.ok = TRUE)

  # findStudyProjectRoot() already starts from the working directory when given
  # nothing, so NULL passes through rather than restating that default here.
  if (is.null(projectPath)) {
    studyRoot <- findStudyProjectRoot()
  } else {
    studyRoot <- findStudyProjectRoot(path = projectPath)
  }

  return(studyRoot)
}

# Helper: open a file in the RStudio editor when running inside RStudio.
# Outside RStudio (plain console, Rscript, VS Code, Positron) there is no
# editor to drive, so report the path instead of erroring after the file has
# already been written.
rstudio_navigate_to_file <- function(file) {
  if (requireNamespace("rstudioapi", quietly = TRUE) && rstudioapi::isAvailable()) {
    rstudioapi::navigateToFile(file = file)
    invisible(TRUE)
  }

  cli::cli_alert_info("Open {.file {file}} to edit it.")
  invisible(FALSE)
}

# Helper: open a project in a new RStudio session, where that is possible
rstudio_open_project <- function(path) {
  if (requireNamespace("rstudioapi", quietly = TRUE) && rstudioapi::isAvailable()) {
    rstudioapi::openProject(path, newSession = TRUE)
    invisible(TRUE)
  }

  cli::cli_alert_info("Open {.file {path}} in your IDE to start work on the study.")
  invisible(FALSE)
}
