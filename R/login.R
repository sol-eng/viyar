.pkce_verifier <- function() {
  raw <- openssl::rand_bytes(32)
  b64 <- openssl::base64_encode(raw)
  chartr("+/", "-_", sub("=+$", "", b64))
}

.pkce_challenge <- function(verifier) {
  digest <- openssl::sha256(charToRaw(verifier))
  b64 <- openssl::base64_encode(digest)
  chartr("+/", "-_", sub("=+$", "", b64))
}

.parse_auth_code <- function(input) {
  input <- trimws(input)
  if (!nzchar(input)) stop("No authorization code provided.")
  if (!grepl("^https?://", input)) return(input)

  query <- sub("^[^?]*\\?", "", sub("#.*$", "", input))
  pairs <- strsplit(query, "&", fixed = TRUE)[[1]]
  kv <- strsplit(pairs, "=", fixed = TRUE)
  keys <- vapply(kv, `[`, "", 1)
  vals <- vapply(kv, function(x) if (length(x) > 1) x[2] else "", "")
  names(vals) <- keys

  err <- unname(vals["error"])
  if (!is.na(err) && nzchar(err))
    stop("Viya login failed: ", utils::URLdecode(
      if (!is.na(vals["error_description"])) unname(vals["error_description"])
      else err))
  code <- unname(vals["code"])
  if (is.na(code) || !nzchar(code))
    stop("No code parameter found in the pasted URL.")
  utils::URLdecode(code)
}

.viya_token_exchange <- function(url, body) {
  httr2::request(.viya_url(url, "/SASLogon/oauth/token")) |>
    httr2::req_headers(Accept = "application/json") |>
    httr2::req_timeout(30) |>
    (\(req) do.call(httr2::req_body_form, c(list(req), body)))() |>
    httr2::req_error(body = .viya_error_body) |>
    httr2::req_perform() |> httr2::resp_body_json()
}

.viya_cache_token <- function(resp, client_id, url = .token_cache$url,
                              persist = isTRUE(.token_cache$persist)) {
  .token_cache$tok <- resp$access_token
  .token_cache$refresh <- resp$refresh_token %||% .token_cache$refresh
  .token_cache$exp <- .jwt_exp(resp$access_token)
  .token_cache$client_id <- client_id
  .token_cache$url <- url
  .token_cache$persist <- persist
  # Save (or, after a rotating refresh, re-save) the refresh token so a
  # later R process can sign in without a browser. A failure to save is
  # a warning: the login itself still worked for this session.
  if (persist && !is.null(resp$refresh_token))
    tryCatch(.viya_cred_save(url, client_id, resp$refresh_token),
             error = function(e) warning(conditionMessage(e), call. = FALSE))
  invisible(resp$access_token)
}

#' Log in to Viya interactively via browser SSO
#'
#' For use outside Posit Workbench (e.g. a local desktop R session):
#' opens a Viya login page in your browser using the OAuth authorization
#' code flow with PKCE, then exchanges the code you paste back for an
#' access token. The token (and refresh token, if issued) is cached and
#' picked up automatically by [viya_token()] and [viya_session()] for the
#' rest of the R session, refreshing itself silently as it nears expiry.
#'
#' By default the refresh token is also saved to disk (see the "Saved
#' logins" section), so later R sessions -- including the one
#' `quarto render` starts for each document -- sign in without a browser.
#'
#' @param url Viya base URL; defaults to the configured URL (see
#'   [viya_config()]).
#' @param client_id OAuth client id registered on the Viya server for
#'   interactive/CLI logins. SAS Logon only accepts clients that an
#'   administrator has registered, so the default (`"vscode-positron"`)
#'   works only on deployments where that client exists. Pass the id of a
#'   public client registered on your server.
#' @param redirect_uri Redirect URI to send in the authorization request.
#'   Defaults to the OAuth out-of-band value
#'   (`"urn:ietf:wg:oauth:2.0:oob"`), which is SAS's documented redirect
#'   for CLI-style logins where the code is copy-pasted back rather than
#'   captured by a listening redirect target. Pass `NULL` to omit it
#'   entirely and rely on the server's registered default for
#'   `client_id`, if you know that's what your deployment expects.
#' @param scope OAuth scopes to request.
#' @param persist Save the refresh token to disk so later R sessions and
#'   `quarto render` runs can sign in without a browser. Defaults to the
#'   `viyar.persist` option, or `TRUE`.
#' @section Saved logins:
#' The refresh token is written to
#' `tools::R_user_dir("viyar", "config")/credentials.json` (override with
#' the `viyar.credentials_file` option), readable only by your user
#' account, one entry per Viya URL. Access tokens are never saved. The
#' login lasts as long as SAS Logon keeps the refresh token valid, which
#' your Viya administrator sets. Delete it with [viya_logout()], or turn
#' saving off with `options(viyar.persist = FALSE)`.
#' @section If SAS Logon answers "The request is invalid":
#' The browser page gives no hint of the cause. It usually means SAS Logon
#' rejected the `client_id` (not registered on this server) or the
#' `redirect_uri` (not one of the client's registered redirect URIs).
#' Ask your Viya administrator for a registered public client, then
#' override one or both arguments, for example
#' `viya_login(client_id = "my-client", redirect_uri = NULL)`.
#' @section Non-interactive sessions:
#' `viya_login()` needs you to paste a code back, so it errors in a
#' non-interactive session (`Rscript`, `quarto render`). Run it once in
#' an interactive console instead: the saved login is then used by those
#' sessions. On CI or Posit Connect, set the `VIYA_TOKEN` environment
#' variable.
#' @return The access token (character scalar), invisibly.
#' @examples
#' \dontrun{
#' viya_login(url = "https://viya.example.com")
#' h <- viya_session()
#' }
#' @export
viya_login <- function(url = viya_config()$url,
                       client_id = "vscode-positron",
                       redirect_uri = "urn:ietf:wg:oauth:2.0:oob",
                       scope = "openid",
                       persist = getOption("viyar.persist", TRUE)) {
  if (!nzchar(url)) stop(.viya_no_url_error())
  if (!interactive())
    stop("viya_login() needs an interactive R session to paste the ",
         "authorization code back. Run it once in the R console -- the ",
         "login is saved, and non-interactive sessions such as ",
         "`quarto render` use it -- or set the VIYA_TOKEN environment ",
         "variable.", call. = FALSE)

  verifier  <- .pkce_verifier()
  challenge <- .pkce_challenge(verifier)

  q <- list(client_id = client_id, response_type = "code", scope = scope,
            code_challenge = challenge, code_challenge_method = "S256")
  if (!is.null(redirect_uri)) q$redirect_uri <- redirect_uri
  authorize_url <- do.call(httr2::url_modify_query,
                           c(list(.viya_url(url, "/SASLogon/oauth/authorize")), q))

  message("Opening Viya login in your browser:\n", authorize_url)
  tryCatch(utils::browseURL(authorize_url), error = function(e) NULL)

  raw <- readline(
    "After logging in, paste the authorization code (or the full redirect URL) here: ")
  code <- .parse_auth_code(raw)

  body <- list(grant_type = "authorization_code", client_id = client_id,
               code = code, code_verifier = verifier)
  if (!is.null(redirect_uri)) body$redirect_uri <- redirect_uri
  resp <- .viya_token_exchange(url, body)
  tok  <- .viya_cache_token(resp, client_id, url, persist = isTRUE(persist))
  message("Viya login succeeded; token cached",
          if (!is.na(.token_cache$exp))
            paste0(" (expires ", format(.token_cache$exp, usetz = TRUE), ")")
          else "", ".",
          if (isTRUE(persist) && !is.null(resp$refresh_token))
            paste0(" Login saved for later sessions and Quarto renders ",
                   "(remove with viya_logout()).")
          else if (isTRUE(persist))
            paste0(" The server issued no refresh token, so the login was ",
                   "not saved; renders will need VIYA_TOKEN.")
          else "")
  invisible(tok)
}
