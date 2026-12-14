local_token_cache <- function(.env = parent.frame()) {
  old <- as.list(.token_cache, all.names = TRUE)
  rm(list = ls(envir = .token_cache, all.names = TRUE), envir = .token_cache)
  withr::defer({
    rm(list = ls(envir = .token_cache, all.names = TRUE), envir = .token_cache)
    list2env(old, .token_cache)
  }, envir = .env)
}

# Point saved logins at a file that doesn't exist, so no test reads or
# writes a developer's real ~/.config/R/viyar/credentials.json -- and a
# real saved login can't make viya_config() pick up a URL mid-test.
# Tests that need a file use local_cred_file().
if (is.null(getOption("viyar.credentials_file")))
  options(viyar.credentials_file =
            file.path(tempdir(), "viyar-tests-no-such-dir", "credentials.json"))

local_cred_file <- function(.env = parent.frame()) {
  path <- file.path(withr::local_tempdir(.local_envir = .env), "credentials.json")
  withr::local_options(viyar.credentials_file = path, .local_envir = .env)
  path
}

# A minimal unsigned JWT carrying only an `exp` claim.
mk_jwt <- function(exp) {
  payload <- as.character(jsonlite::toJSON(list(exp = exp), auto_unbox = TRUE))
  seg <- chartr("+/", "-_", sub("=+$", "", openssl::base64_encode(charToRaw(payload))))
  paste("h", seg, "s", sep = ".")
}
