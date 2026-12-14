# Saved logins: the refresh token from viya_login(), kept on disk so a
# new R process -- above all the one `quarto render` knits in -- can sign
# in without a browser. Only refresh tokens are stored, keyed by Viya URL.
# See docs/superpowers/specs/2026-12-10-quarto-render-auth-design.md.

.viya_cred_path <- function() {
  getOption("viyar.credentials_file",
            file.path(tools::R_user_dir("viyar", "config"), "credentials.json"))
}

.viya_cred_key <- function(url) sub("/+$", "", url)

.viya_cred_read <- function() {
  path <- .viya_cred_path()
  if (!file.exists(path)) return(list())
  tryCatch(jsonlite::read_json(path, simplifyVector = FALSE),
           error = function(e) {
             warning("Ignoring unreadable viyar credentials file ", path,
                     ": ", conditionMessage(e), call. = FALSE)
             list()
           })
}

.viya_cred_write_all <- function(creds) {
  path <- .viya_cred_path()
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  if (!length(creds)) {
    if (file.exists(path)) unlink(path)
    return(invisible(path))
  }
  # Write to a private temp file in the same directory, then rename, so a
  # reader never sees a half-written file and the token is never readable
  # by other accounts, even briefly.
  tmp <- tempfile("credentials-", tmpdir = dirname(path), fileext = ".json")
  file.create(tmp)
  Sys.chmod(tmp, "0600")
  jsonlite::write_json(creds, tmp, auto_unbox = TRUE, pretty = TRUE)
  if (!file.rename(tmp, path)) {
    unlink(tmp)
    stop("Could not save the Viya login to ", path, call. = FALSE)
  }
  invisible(path)
}

.viya_cred_get <- function(url) {
  if (!nzchar(url %||% "")) return(NULL)
  .viya_cred_read()[[.viya_cred_key(url)]]
}

.viya_cred_save <- function(url, client_id, refresh_token) {
  creds <- .viya_cred_read()
  creds[[.viya_cred_key(url)]] <- list(
    client_id = client_id, refresh_token = refresh_token,
    saved_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z"))
  .viya_cred_write_all(creds)
}

.viya_cred_delete <- function(url) {
  creds <- .viya_cred_read()
  key <- .viya_cred_key(url)
  if (is.null(creds[[key]])) return(FALSE)
  creds[[key]] <- NULL
  .viya_cred_write_all(creds)
  TRUE
}

# The URL of the only saved login, or "" when there are none or several.
.viya_cred_single_url <- function() {
  urls <- names(.viya_cred_read())
  if (length(urls) == 1L) urls else ""
}

#' Sign out of Viya
#'
#' Forgets the token held in memory for this R session and deletes the
#' login [viya_login()] saved for `url`, so later R sessions and
#' `quarto render` runs can no longer sign in with it. Does not affect
#' `VIYA_TOKEN` or Posit Workbench credentials.
#'
#' @param url Viya base URL whose saved login to delete; defaults to the
#'   configured URL (see [viya_config()]).
#' @return `TRUE` if a saved login was deleted, `FALSE` otherwise
#'   (invisibly).
#' @examples
#' \dontrun{
#' viya_logout()
#' }
#' @export
viya_logout <- function(url = viya_config()$url) {
  rm(list = ls(envir = .token_cache, all.names = TRUE), envir = .token_cache)
  removed <- nzchar(url) && .viya_cred_delete(url)
  message(if (removed) paste0("Deleted the saved Viya login for ", url, ".")
          else "Cleared the in-memory Viya token; no saved login was found.")
  invisible(removed)
}
