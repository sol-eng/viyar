# Quarto rendering: sign-in that survives `quarto render`, and clear failures

## Problem

`quarto render` knits in a fresh R process. `viya_login()` keeps its
access and refresh tokens only in memory (`.token_cache`), so a render
started from the console, the Render button or a shell starts with no
token. Outside Workbench the only way in today is `VIYA_TOKEN`, an access
token that lasts about 10 hours and that `viyar` never refreshes. When it
expires, the render fails with a bare HTTP 401, or worse, the
`viya_session()` retry loop spends 100 seconds retrying it and then
reports "could not start a compute session after 5 attempts".

When a `{sas}` chunk fails, the error shows the last 5 log lines and the
job state, with no advice on what to do next.

## Goals

1. Run `viya_login()` once in the console; every later render on that
   machine signs in by itself until the refresh token expires.
2. An expired `VIYA_TOKEN` is reported by name, not as a 401.
3. Every way a render can fail names the cause and the next step.

Out of scope: Posit Connect content credentials (needs a live Connect
server and SAS Logon `client_credentials` check first; separate PR), and
`keyring` storage.

## Design

### 1. Saved logins (`R/credentials.R`)

- File: `getOption("viyar.credentials_file")`, default
  `tools::R_user_dir("viyar", "config")/credentials.json`. JSON object
  keyed by Viya URL (trailing `/` stripped):
  `{"https://viya.example.com": {"client_id": ..., "refresh_token": ...,
  "saved_at": ...}}`. Only refresh tokens are stored, never access tokens.
- Written atomically (temp file in the same directory, `chmod 0600`, then
  rename). The same model as `gh`, `gcloud` and `az`.
- `viya_login(persist = getOption("viyar.persist", TRUE))` saves the
  entry when the server issues a refresh token. `.token_cache$persist`
  remembers the choice, so a refresh that rotates the refresh token
  writes the new one back.
- `viya_token()` gains a step between the in-memory refresh and the
  final error: load the saved entry for `viya_config()$url`, refresh it,
  cache the result. A failed refresh errors with the URL, the reason, and
  "run viya_login() again in the R console". The entry is not deleted,
  because a network failure looks the same as an expired token.
- `viya_config()`: if no URL is set (option, env var or Workbench) and
  exactly one login is saved, use that URL. With two or more, the user
  must choose.
- New export `viya_logout(url = viya_config()$url)`: clears the memory
  cache and that URL's saved entry.

Resolution order is now: `VIYA_TOKEN` (unless expired) -> fresh memory
cache -> Workbench -> memory refresh token -> **saved login** -> error.

### 2. Expired `VIYA_TOKEN`

If `.jwt_exp(VIYA_TOKEN)` is in the past (or within 60 s), warn
"VIYA_TOKEN expired at <time>; ignoring it" and continue down the chain.
A token that isn't a JWT (no `exp`) is still used as-is.

### 3. Clear failures

- **Render-aware sign-in error.** `.viya_no_token_error()` checks
  `getOption("knitr.in.progress")`. During a render it explains that the
  render runs in a new R process and lists the fixes: `viya_login()` once
  in the console, `VIYA_TOKEN` on CI/Connect, Workbench integration.
  It also says when an expired `VIYA_TOKEN` was skipped.
- **HTTP 401 hint.** `.viya_error_body()` adds, on any 401, "Viya
  rejected the access token: it has expired or was issued for another
  server. Run viya_login() again, or replace VIYA_TOKEN." This covers every
  call through `.viya_req()`.
- **No retry on 401/403.** `viya_session()`'s retry loop stops at once on
  an auth error, and its final "could not start" error now carries the
  last attempt's message.
- **`{sas}` chunk failures.** `viya_submit_quarto()` builds its error as:
  - the cause: `SAS job failed (state "error")`, or for a job still
    `running`/`pending`, "did not finish within N seconds";
  - every `ERROR:` line in the log (up to 10), else the last 5 lines;
  - next steps, chosen by case:
    - ERROR lines present: fix them; set `#| viya.output: [log, html]` to
      see the full log in the document;
    - no ERROR lines: an earlier chunk may have failed -- SAS keeps a
      session in error state, so start a fresh `viya_session()`;
    - timeout: raise `#| viya.timeout_s:`;
    - always: `#| viya.error: true` keeps rendering and shows the log.
- **Session-option errors** name the fix: set `#| session: h`, or
  `knitr::opts_chunk$set(session = "h")` once in the setup chunk.

## Testing

All mocked (no network):

- save, read, rotate and delete a saved login, in a temp file
  (`helper-cache.R` points `viyar.credentials_file` at a temp path for
  the whole suite so a developer's real file is never read or written);
  file mode 0600 on Unix;
- `viya_token()` refreshes from a saved login in a cold process;
  a failed refresh errors with the re-login advice;
- `viya_config()` URL fallback with one saved login, none with two;
- expired `VIYA_TOKEN` warns and falls through; non-JWT is kept;
- render-aware error text under `knitr.in.progress`;
- 401 hint; `viya_session()` stops after one 401 attempt;
- `viya_submit_quarto()` error text for each case.

Live check (user, on a real cluster): `viya_login()` in the console, quit
R, `quarto render examples/viya-sas-quarto.qmd` from a shell.

## Risks

- A refresh token on disk is a long-lived credential. Mode 0600 limits it
  to the user's account; `persist = FALSE` / `options(viyar.persist =
  FALSE)` turns it off; `viya_logout()` removes it.
- If SAS Logon rotates refresh tokens, two renders refreshing at the same
  moment can invalidate each other's token. UAA does not rotate by
  default; if it shows up, the fix is a lock file around the refresh.
