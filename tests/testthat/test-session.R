.ctx_resp <- function() httr2::response_json(status = 200, body = list(
  items = list(list(id = "ctx1", name = "SAS Studio compute context"))))

test_that("viya_session() stops at once on a 401 instead of retrying", {
  testthat::local_mocked_bindings(viya_reachable = function(...) TRUE)
  calls <- 0
  httr2::local_mocked_responses(function(req) {
    if (grepl("/compute/contexts", req$url) && !grepl("/sessions", req$url))
      return(.ctx_resp())
    calls <<- calls + 1
    httr2::response(status = 401, body = charToRaw(""))
  })
  expect_error(
    viya_session(token = "t", url = "https://viya.example.com", wait = 0),
    "rejected the access token")
  expect_equal(calls, 1)
})

test_that("viya_session()'s final error carries the last attempt's message", {
  testthat::local_mocked_bindings(viya_reachable = function(...) TRUE)
  httr2::local_mocked_responses(function(req) {
    if (grepl("/compute/contexts", req$url) && !grepl("/sessions", req$url))
      return(.ctx_resp())
    httr2::response_json(status = 500, body = list(
      message = "process initialization failed"))
  })
  expect_error(
    suppressMessages(viya_session(token = "t", url = "https://viya.example.com",
                                  tries = 2, wait = 0)),
    "after 2 attempts. Last error: .*process initialization failed")
})
