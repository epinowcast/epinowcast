test_that("module starting values are all named after sampled parameters", {
  code <- readLines(
    system.file("stan", "epinowcast.stan", package = "epinowcast")
  )
  start <- grep("^parameters", code)
  end <- grep("^}", code)
  block <- sub("//.*", "", code[start:min(end[end > start])])
  declared <- trimws(sub(";.*", "", grep(";", block, value = TRUE)))
  declared <- sub(".*[^A-Za-z0-9_]", "", declared)

  pobs <- enw_example("preprocessed")
  # Return the starting values rather than fitting the model
  return_inits <- function(init, ...) {
    data.table::data.table(init = list(init()))
  }
  inits <- suppressWarnings(suppressMessages(epinowcast(pobs,
    reference = enw_reference(~1, non_parametric = ~ 1 + delay, data = pobs),
    report = enw_report(~ (1 | day_of_week), data = pobs),
    expectation = enw_expectation(~ 1 + rw(week), data = pobs),
    missing = enw_missing(~1, data = pobs),
    fit = enw_fit_opts(sampler = return_inits),
    model = NULL
  )))$init[[1]]

  # These are transformed parameters
  known <- c(declared, "refp_mean", "refp_sd", "phi")
  expect_identical(setdiff(names(inits), known), character(0))
})
