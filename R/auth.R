.viya_url_from_integration <- function(int) {
  src <- int$issuer %||% int$token_url %||% int$auth_url
  if (is.null(src)) return(NULL)
  sub("/SASLogon/.*$", "", src)
}

.viya_in_workbench_session <- function() {
  # Mirrors rstudioapi's own internal assertWorkbenchSession() check --
  # a plain env-var check, inherited by any subprocess (including a
  # detached `quarto render`), unlike rstudioapi::isAvailable(), which
  # checks a stricter, unrelated "is this an RStudio-family GUI frontend"
  # condition that findOAuthIntegration()/getOAuthCredentials() don't
  # actually depend on.
  identical(Sys.getenv("POSIT_PRODUCT"), "WORKBENCH") ||
    nzchar(Sys.getenv("RS_SERVER_ADDRESS"))
}

.viya_rendering <- function() isTRUE(getOption("knitr.in.progress"))

.viya_no_token_error <- function(expired_env = NULL) {
  msg <- "No Viya token available."
  if (!is.null(expired_env))
    msg <- paste0(msg, " VIYA_TOKEN is set but expired at ",
                  format(expired_env, usetz = TRUE), ", so it was ignored.")
  if (.viya_rendering()) {
    msg <- paste0(
      msg, " This is a Quarto/knitr render, which runs in a new R process ",
      "and can't open a browser to sign in. To fix it, do one of these:",
      "\n* Run viya_login(url = \"https://your-viya-host\") once in the R ",
      "console, then render again. viyar saves the login on this machine, ",
      "and renders reuse it.",
      "\n* On CI or Posit Connect, set the VIYA_TOKEN environment variable ",
      "(and VIYA_URL).",
      "\n* On Posit Workbench, sign in to the Viya OAuth integration from ",
      "the session's home page.")
  } else {
    msg <- paste0(msg, " Set VIYA_TOKEN, run inside Posit Workbench with a ",
                  "matching OAuth integration, or call viya_login() to ",
                  "authenticate interactively.")
  }
  if (.viya_in_workbench_session() &&
      !requireNamespace("rstudioapi", quietly = TRUE)) {
    msg <- paste0(msg, " Note: this looks like a Posit Workbench session, but ",
                  "the 'rstudioapi' package isn't installed, so the managed-",
                  "OAuth path was skipped silently -- it's a Suggests, not a ",
                  "hard dependency of viyar. Install it with ",
                  "install.packages(\"rstudioapi\"), or, when (re)installing ",
                  "viyar itself via remotes, pass dependencies = TRUE (unlike ",
                  "base install.packages(), remotes' own NA default pulls in ",
                  "Depends/Imports/LinkingTo only, not Suggests).")
  }
  msg
}

.viya_no_url_error <- function() {
  msg <- "No Viya URL configured. viya_config(url = ...) or set VIYA_URL."
  if (!.viya_in_workbench_session()) {
    msg <- paste0(msg, " Note: this process isn't running inside a Posit ",
                  "Workbench session (env POSIT_PRODUCT/RS_SERVER_ADDRESS ",
                  "not set) -- e.g. local desktop R, or `quarto render` run ",
                  "outside Workbench entirely. Set VIYA_URL, call ",
                  "viya_config(url = ...) explicitly, or use viya_login(url = ...) ",
                  "-- a saved login supplies the URL to later sessions.")
  }
  msg
}

#' Get or set viyar configuration
#'
#' Configuration is resolved from R options first, then environment
#' variables: `url` (option `viyar.url` / env `VIYA_URL`; if still unset
#' and running inside Posit Workbench, auto-detected from the matching
#' OAuth integration's issuer URL), `context` (option `viyar.context` /
#' env `VIYA_CONTEXT`, default `"SAS Studio compute context"`),
#' `cas_server` (option `viyar.cas_server` / env `VIYA_CAS_SERVER`,
#' default `"cas-shared-default"`), and `wb_integration` (option
#' `viyar.wb_integration` / env `VIYA_WB_INTEGRATION`, a regex matching the
#' Posit Workbench managed-credential integration name, default
#' `"^sas-viya$"`). If `url` is still unset and exactly one login is saved
#' by [viya_login()], that login's URL is used.
#'
#' @param ... Named values to set, e.g.
#'   `viya_config(url = "https://viya.example.com")`.
#' @return The current configuration as a named list (invisibly when
#'   setting values).
#' @examples
#' \dontrun{
#' viya_config(url = "https://viya.example.com")
#' viya_config()
#' }
#' @export
viya_config <- function(...) {
  new <- list(...)
  for (nm in names(new)) options(structure(list(new[[nm]]),
                                           names = paste0("viyar.", nm)))

  wb_integration <- getOption("viyar.wb_integration",
                              Sys.getenv("VIYA_WB_INTEGRATION",
                                         unset = "^sas-viya$"))
  url <- getOption("viyar.url", Sys.getenv("VIYA_URL", unset = ""))
  if (!nzchar(url) && requireNamespace("rstudioapi", quietly = TRUE)) {
    # findOAuthIntegration() gates itself on a genuine Workbench session
    # (an internal, env-var-based check -- see .viya_in_workbench_session())
    # rather than rstudioapi::isAvailable(), so no extra gate is needed
    # here; tryCatch lets it fail silently and fall through otherwise.
    int <- tryCatch(rstudioapi::findOAuthIntegration(name = wb_integration),
                    error = function(e) NULL)
    if (!is.null(int)) url <- .viya_url_from_integration(int) %||% ""
  }
  # Last resort: the URL of the one login viya_login() saved. With
  # several saved logins, the caller has to choose.
  if (!nzchar(url)) url <- .viya_cred_single_url()

  cfg <- list(
    url = sub("/+$", "", url),
    context = getOption("viyar.context",
                        Sys.getenv("VIYA_CONTEXT",
                                   unset = "SAS Studio compute context")),
    cas_server = getOption("viyar.cas_server",
                           Sys.getenv("VIYA_CAS_SERVER",
                                      unset = "cas-shared-default")),
    wb_integration = wb_integration
  )
  if (length(new)) invisible(cfg) else cfg
}

.token_cache <- new.env(parent = emptyenv())

#' Obtain a Viya access token
#'
#' Resolution order: the `VIYA_TOKEN` environment variable if set (an
#' expired one is skipped with a warning); a still-fresh cached token from
#' a previous call; Posit Workbench managed OAuth credentials via
#' `rstudioapi`; a cached SSO token from [viya_login()], refreshed
#' silently if it's expired or about to expire; and finally the login
#' [viya_login()] saved on disk, which is how a new R process (such as the
#' one `quarto render` starts) signs in. On Posit Connect with viewer OAuth
#' integrations, obtain the token yourself (e.g.
#' `connectapi::get_oauth_credentials()` with the viewer session token) and
#' pass it to [viya_session()] via its `token` argument.
#'
#' @param refresh Force re-acquisition instead of returning a still-fresh
#'   cached token (Viya access tokens typically last around 10 hours).
#' @return An OAuth access token (character scalar).
#' @examples
#' \dontrun{
#' tok <- viya_token()
#' }
#' @export
viya_token <- function(refresh = FALSE) {
  tok <- Sys.getenv("VIYA_TOKEN", unset = "")
  expired_env <- NULL
  if (nzchar(tok)) {
    exp <- .jwt_exp(tok)
    # A token that isn't a JWT has no readable expiry: trust it as before.
    if (is.na(exp) || exp > Sys.time() + 60) return(tok)
    expired_env <- exp
    warning("VIYA_TOKEN expired at ", format(exp, usetz = TRUE),
            "; ignoring it and trying other sign-in methods. Replace it, ",
            "or unset it to use a saved viya_login().", call. = FALSE)
  }

  if (!refresh && !is.null(.token_cache$tok) &&
      (is.null(.token_cache$exp) || is.na(.token_cache$exp) ||
       .token_cache$exp > Sys.time() + 60)) {
    return(.token_cache$tok)
  }

  if (requireNamespace("rstudioapi", quietly = TRUE)) {
    # findOAuthIntegration()/getOAuthCredentials() gate themselves on a
    # genuine Workbench session (an internal, env-var-based check -- see
    # .viya_in_workbench_session() -- inherited by any subprocess,
    # including a detached `quarto render`), not on
    # rstudioapi::isAvailable(), which checks a stricter, unrelated "is
    # this an RStudio-family GUI frontend" condition. No extra gate is
    # needed here; both calls are wrapped in tryCatch to fall through to
    # the next resolution step (rather than error) whenever they're not
    # in a real Workbench session (plain RStudio Desktop, a local
    # Positron session with no Workbench attached, or no Workbench at
    # all).
    int <- tryCatch(
      rstudioapi::findOAuthIntegration(name = viya_config()$wb_integration),
      error = function(e) NULL)
    if (!is.null(int)) {
      tok <- tryCatch(
        rstudioapi::getOAuthCredentials(audience = int$guid)$access_token,
        error = function(e) NULL)
      if (!is.null(tok)) {
        .token_cache$tok <- tok
        .token_cache$refresh <- NULL
        .token_cache$exp <- .jwt_exp(tok)
        return(tok)
      }
    }
  }

  if (!is.null(.token_cache$refresh)) {
    refresh_url <- .token_cache$url %||% viya_config()$url
    resp <- tryCatch(
      .viya_token_exchange(refresh_url, list(
        grant_type = "refresh_token",
        client_id = .token_cache$client_id,
        refresh_token = .token_cache$refresh)),
      error = function(e) {
        message("Viya token refresh failed: ", conditionMessage(e))
        NULL
      })
    if (!is.null(resp)) return(.viya_cache_token(resp, .token_cache$client_id, refresh_url))
  }

  url <- viya_config()$url
  saved <- .viya_cred_get(url)
  if (!is.null(saved$refresh_token)) {
    resp <- tryCatch(
      .viya_token_exchange(url, list(
        grant_type = "refresh_token",
        client_id = saved$client_id,
        refresh_token = saved$refresh_token)),
      error = function(e) e)
    if (inherits(resp, "error"))
      stop("The saved Viya login for ", url, " could not be refreshed: ",
           conditionMessage(resp), "\nIt has probably expired or been ",
           "revoked. Run viya_login(url = \"", url, "\") again in the R ",
           "console, then retry", if (.viya_rendering()) " the render", ".",
           call. = FALSE)
    return(.viya_cache_token(resp, saved$client_id, url, persist = TRUE))
  }

  stop(.viya_no_token_error(expired_env), call. = FALSE)
}
