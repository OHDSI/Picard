#' @importFrom R6 R6Class
#' @importFrom DT datatable
#' @importFrom lubridate today
NULL

# These three imports exist to make a dependency *statically visible*, not to be
# called unqualified: every call site still writes `R6::R6Class()`,
# `DT::datatable()` and `lubridate::today()` per the namespacing convention. The
# package-usage check in `R CMD check` scans the *installed* package and counts
# a dependency as used only if it appears in a function body or a NAMESPACE
# directive, and all three fall outside that:
#
# * `R6` -- `Foo <- R6::R6Class(...)` is a top-level assignment, so installing
#   the package evaluates it and the lazy-load database stores the resulting
#   R6ClassGenerator object. The call itself is gone from the installed code.
# * `DT` -- `DT::datatable()` is only ever called from inside an R6 method, and
#   a generator is an environment rather than a function, so the scan (which
#   walks functions) never descends into it. Contrast `DBI` or `dplyr`, also
#   used in R6 methods but additionally in the free functions of
#   `manifest_helpers.R`, where the scan does see them.
# * `lubridate` -- every usage is `{lubridate::today()}` inside a `glue()`
#   template, which is a string literal until glue parses it at run time.
#
# Without these directives each lands in the "Namespaces in Imports field not
# imported from" NOTE, which then stays permanently lit and stops being a usable
# signal for a dependency that really has gone unused.
