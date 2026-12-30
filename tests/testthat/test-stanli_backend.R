skip_if_no_stanli <- function() {
  testthat::skip_if_not_installed("stanli", "0.45.0")
}

test_that("enw_model() checks the backend", {
  expect_error(enw_model(backend = "other"), "must be one of")
})

test_that("enw_model() explains how to install stanli", {
  local_mocked_bindings(
    requireNamespace = function(...) FALSE,
    .package = "base"
  )
  expect_error(enw_model(backend = "stanli"), "stanli.*is required")
})

test_that("enw_model() returns the model path when not compiling for stanli", {
  skip_if_no_stanli()
  path <- enw_model(backend = "stanli", compile = FALSE, verbose = FALSE)
  expect_true(file.exists(path))
})

test_that("enw_pathfinder() errors clearly for a stanli model", {
  skip_if_no_stanli()
  model <- enw_model(backend = "stanli", verbose = FALSE)
  expect_error(enw_pathfinder(list(), model = model), "cmdstanr")
})

test_that("epinowcast() reproduces the example fit using stanli", {
  skip_on_cran()
  skip_on_local()
  skip_if_no_stanli()

  pobs <- enw_example("preprocessed")
  expected <- enw_example("nowcast")
  nowcast <- suppressMessages(epinowcast(pobs,
    report = enw_report(~ 1 + (1 | day_of_week), data = pobs),
    fit = enw_fit_opts(
      sampler = silent_enw_sample, save_warmup = FALSE, pp = TRUE,
      chains = 2, iter_warmup = 500, iter_sampling = 500, refresh = 0,
      seed = 1
    ),
    model = enw_model(backend = "stanli", verbose = FALSE)
  ))

  expect_s3_class(nowcast$fit[[1]], "stanli_cstanfit")
  expect_lt(nowcast$per_divergent_transitions, 0.05)
  expect_lt(nowcast$max_rhat, 1.05)
  expect_gt(nowcast$run_time, 0)

  stanli_fit <- summary(nowcast, type = "fit")
  cmdstan_fit <- summary(expected, type = "fit")
  expect_setequal(stanli_fit$variable, cmdstan_fit$variable)

  stanli_now <- summary(nowcast)
  cmdstan_now <- summary(expected)
  expect_identical(stanli_now$reference_date, cmdstan_now$reference_date)
  expect_diff_abs_lt_per(stanli_now$median, cmdstan_now$median, 0.1)
})
