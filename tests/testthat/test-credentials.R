no_workbench <- function(.env = parent.frame()) {
  withr::local_envvar(VIYA_TOKEN = "", VIYA_URL = "", POSIT_PRODUCT = "",
                      RS_SERVER_ADDRESS = "", .local_envir = .env)
  withr::local_options(viyar.url = NULL, .local_envir = .env)
  testthat::local_mocked_bindings(
    findOAuthIntegration = function(...) stop("not in Workbench"),
    .package = "rstudioapi", .env = .env)
}

test_that("a saved login round-trips, keyed by URL without a trailing slash", {
  path <- local_cred_file()
  .viya_cred_save("https://viya.example.com/", "my-client", "RT1")

  expect_true(file.exists(path))
  got <- .viya_cred_get("https://viya.example.com")
  expect_equal(got$client_id, "my-client")
  expect_equal(got$refresh_token, "RT1")
  expect_null(.viya_cred_get("https://other.example.com"))
})

test_that("the credentials file is readable only by its owner", {
  skip_on_os("windows")
  path <- local_cred_file()
  .viya_cred_save("https://viya.example.com", "c", "RT")
  expect_equal(as.character(file.mode(path)), "600")
})

test_that("saving a second URL keeps the first; deleting removes only one", {
  local_cred_file()
  .viya_cred_save("https://a.example.com", "c", "RTa")
  .viya_cred_save("https://b.example.com", "c", "RTb")
  expect_setequal(names(.viya_cred_read()),
                  c("https://a.example.com", "https://b.example.com"))

  expect_true(.viya_cred_delete("https://a.example.com"))
  expect_false(.viya_cred_delete("https://a.example.com"))
  expect_equal(names(.viya_cred_read()), "https://b.example.com")
})

test_that("an unreadable credentials file warns and counts as empty", {
  path <- local_cred_file()
  writeLines("{not json", path)
  expect_warning(out <- .viya_cred_read(), "unreadable")
  expect_equal(out, list())
})

test_that(".viya_cache_token saves the refresh token only when persist is on", {
  local_cred_file()
  local_token_cache()
  .viya_cache_token(list(access_token = "AT", refresh_token = "RT"),
                    "c", "https://viya.example.com", persist = FALSE)
  expect_null(.viya_cred_get("https://viya.example.com"))

  .viya_cache_token(list(access_token = "AT", refresh_token = "RT"),
                    "c", "https://viya.example.com", persist = TRUE)
  expect_equal(.viya_cred_get("https://viya.example.com")$refresh_token, "RT")
})

test_that("a rotated refresh token is written back after a refresh", {
  local_cred_file()
  local_token_cache()
  .viya_cache_token(list(access_token = "AT", refresh_token = "RT1"),
                    "c", "https://viya.example.com", persist = TRUE)
  # A later refresh in the same session inherits the persist choice.
  .viya_cache_token(list(access_token = "AT2", refresh_token = "RT2"), "c")
  expect_equal(.viya_cred_get("https://viya.example.com")$refresh_token, "RT2")
})

test_that("viya_token() signs in from a saved login in a fresh process", {
  no_workbench()
  local_cred_file()
  local_token_cache()
  withr::local_options(viyar.url = "https://viya.example.com")
  .viya_cred_save("https://viya.example.com", "my-client", "RT-saved")

  new_access <- mk_jwt(as.numeric(Sys.time()) + 36000)
  seen <- NULL
  httr2::local_mocked_responses(function(req) {
    seen <<- req
    httr2::response_json(status = 200, body = list(
      access_token = new_access, refresh_token = "RT-new"))
  })

  expect_equal(viya_token(), new_access)
  expect_equal(seen$url, "https://viya.example.com/SASLogon/oauth/token")
  expect_equal(as.character(seen$body$data$refresh_token), "RT-saved")
  expect_equal(as.character(seen$body$data$client_id), "my-client")
  expect_equal(.viya_cred_get("https://viya.example.com")$refresh_token, "RT-new")
})

test_that("a saved login that can't be refreshed says to run viya_login() again", {
  no_workbench()
  local_cred_file()
  local_token_cache()
  withr::local_options(viyar.url = "https://viya.example.com")
  .viya_cred_save("https://viya.example.com", "my-client", "RT-old")
  httr2::local_mocked_responses(function(req)
    httr2::response_json(status = 401, body = list(
      error = "invalid_token", error_description = "Invalid refresh token (expired)")))

  expect_error(viya_token(), "saved Viya login.*could not be refreshed.*viya_login")
  # The entry is kept: a network failure looks the same as an expired token.
  expect_false(is.null(.viya_cred_get("https://viya.example.com")))
})

test_that("viya_config() uses the URL of the only saved login when none is set", {
  no_workbench()
  local_cred_file()
  .viya_cred_save("https://viya.example.com", "c", "RT")
  expect_equal(viya_config()$url, "https://viya.example.com")

  .viya_cred_save("https://other.example.com", "c", "RT")
  expect_equal(viya_config()$url, "")
})

test_that("viya_logout() clears memory and deletes the saved login", {
  local_cred_file()
  local_token_cache()
  .viya_cache_token(list(access_token = "AT", refresh_token = "RT"),
                    "c", "https://viya.example.com", persist = TRUE)

  expect_message(out <- viya_logout("https://viya.example.com"), "Deleted")
  expect_true(out)
  expect_null(.token_cache$tok)
  expect_null(.viya_cred_get("https://viya.example.com"))
})
