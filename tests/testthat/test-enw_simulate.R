test_that("enw_simulate() validates the growth rate length", {
  pobs <- enw_example("preprocessed")
  expect_error(
    enw_simulate(pobs, model = NULL),
    "growth_rate"
  )
  expect_error(
    enw_simulate(
      pobs,
      growth_rate = c(0.1, 0.2),
      expectation = enw_expectation(r = ~1, data = pobs),
      model = NULL
    ),
    "must have length 1"
  )
})

# A stand-in for a compiled model that records the arguments it is sampled
# with and returns a run with the given return code and draws
stub_model <- function(return_code = 0L, pp_obs = c(1, 2), threads = FALSE) {
  calls <- new.env()
  list(
    calls = calls,
    cpp_options = function() list(stan_threads = threads),
    sample = function(...) {
      calls$args <- list(...)
      list(
        return_codes = function() return_code,
        metadata = function() list(stan_variables = "pp_obs"),
        draws = function(variables, format) {
          posterior::draws_matrix(`pp_obs[1]` = pp_obs)
        }
      )
    }
  )
}

test_that("enw_simulate() errors when the run fails", {
  pobs <- enw_example("preprocessed")
  expect_error(
    suppressMessages(enw_simulate(
      pobs, growth_rate = 0, model = stub_model(return_code = 1L)
    )),
    "simulation failed"
  )
  expect_error(
    suppressMessages(enw_simulate(
      pobs, growth_rate = 0, model = stub_model(return_code = NA_integer_)
    )),
    "simulation failed"
  )
})

test_that("enw_simulate() errors when simulated counts are NaN", {
  pobs <- enw_example("preprocessed")
  expect_error(
    suppressMessages(enw_simulate(
      pobs, growth_rate = 0, model = stub_model(pp_obs = c(1, NaN))
    )),
    "missing or NaN"
  )
  expect_s3_class(
    suppressMessages(enw_simulate(
      pobs, growth_rate = 0, model = stub_model()
    )),
    "epinowcast"
  )
})

test_that("enw_simulate() forward-generates from fixed parameters", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0.05,
    parameters = list(
      refp_mean_int = 1.5, refp_sd_int = 0.5, sqrt_phi = 0.5
    ),
    reference = enw_reference(~1, data = pobs),
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  ))

  expect_s3_class(sims, "epinowcast")
  expect_identical(class(sims$fit[[1]])[1], "CmdStanMCMC")

  # The supplied growth rate and parameter were used (not sampled)
  expect_equal(
    sims$fit[[1]]$summary("r")$mean[1], 0.05,
    tolerance = 1e-6
  )
  expect_equal(
    sims$fit[[1]]$summary("refp_mean_int")$mean, 1.5,
    tolerance = 1e-6
  )

  # Synthetic nowcast observations were generated. The nowcast spans
  # min(dmax, t) time points per group.
  data_list <- sims$data[[1]]
  expected_rows <- min(data_list$dmax, data_list$t) * data_list$g
  pp_inf <- sims$fit[[1]]$summary("pp_inf_obs")
  expect_identical(nrow(pp_inf), as.integer(expected_rows))
  expect_true(all(pp_inf$mean >= 0))
})

test_that("enw_simulate() draws > 1 gives replicate spread with fixed params", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0.05,
    parameters = list(refp_mean_int = 1.5, refp_sd_int = 0.5),
    reference = enw_reference(~1, data = pobs),
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model,
    draws = 100
  ))

  # The fixed parameter is identical across replicates
  expect_equal(
    sims$fit[[1]]$summary("refp_mean_int")$sd, 0,
    tolerance = 1e-8
  )
  # The observation model produces a spread across replicates
  pp_inf <- as.data.table(sims$fit[[1]]$summary("pp_inf_obs", sd))
  expect_true(any(pp_inf$sd > 0))
})

test_that("enw_simulate() growth rate sets the trajectory direction", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  sim_growing <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0.2,
    parameters = list(refp_mean_int = 1.5, refp_sd_int = 0.5),
    reference = enw_reference(~1, data = pobs),
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  ))
  sim_declining <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = -0.2,
    parameters = list(refp_mean_int = 1.5, refp_sd_int = 0.5),
    reference = enw_reference(~1, data = pobs),
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  ))

  growing <- sim_growing$fit[[1]]$summary("pp_inf_obs")$mean
  declining <- sim_declining$fit[[1]]$summary("pp_inf_obs")$mean
  expect_gt(growing[length(growing)], declining[length(declining)])
})

test_that("the growth rate override exactly replaces the modelled r", {
  skip_on_cran()
  skip_on_local()

  # expr_r_override wires the supplied trajectory directly into the `r`
  # transformed parameter
  # (inst/stan/epinowcast.stan), bypassing the regression entirely. Since
  # this is a deterministic assignment (no observation-model noise), the
  # fixed-parameter draws must reproduce the supplied trajectory exactly,
  # point for point, not just in direction.
  pobs <- enw_example("preprocessed")
  expectation <- enw_expectation(r = ~1, data = pobs)
  expr_len <- expectation$data$expr_t * pobs$groups[[1]]
  true_r <- seq(-0.1, 0.15, length.out = expr_len)

  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = true_r,
    parameters = list(refp_mean_int = 1.5, refp_sd_int = 0.5),
    reference = enw_reference(~1, data = pobs),
    expectation = expectation,
    model = model,
    draws = 5
  ))

  r_mean <- sims$fit[[1]]$summary("r")$mean
  expect_equal(r_mean, true_r, tolerance = 1e-6)
})
