# Compiled here and not in setup.R, as other test files rebuild the model with
# different options
if (not_on_cran() && on_ci()) {
  model <- enw_model()
}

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

test_that("enw_simulate() only sets threads if the model uses them", {
  pobs <- enw_example("preprocessed")
  threaded <- stub_model(threads = TRUE)
  suppressMessages(enw_simulate(pobs, growth_rate = 0, model = threaded))
  expect_identical(threaded$calls$args$threads_per_chain, 1L)
  unthreaded <- stub_model(threads = FALSE)
  suppressMessages(enw_simulate(pobs, growth_rate = 0, model = unthreaded))
  expect_null(unthreaded$calls$args$threads_per_chain)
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

test_that("enw_simulate() treats a zero scale as no variation (#941)", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  reference <- enw_reference(~ 1 + rw(week), data = pobs)
  n_weeks <- reference$data$refp_arima_T
  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0,
    parameters = list(
      refp_mean_int = 1.5, refp_sd_int = 0.5,
      refp_arima_z = matrix(rep(1, n_weeks), n_weeks, 1),
      refp_arima_sigma = array(0.1), refp_arima_sd_sigma = array(0)
    ),
    reference = reference,
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  ))
  refp_sd <- as.numeric(sims$fit[[1]]$draws("refp_sd"))
  expect_equal(refp_sd, rep(0.5, length(refp_sd)), tolerance = 1e-6)
  refp_mean <- as.numeric(sims$fit[[1]]$draws("refp_mean"))
  expect_gt(diff(range(refp_mean)), 0.1)
})

test_that("enw_simulate() takes intercepts on their original scale", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  reference <- enw_reference(
    ~ 1 + week, non_parametric = ~ 1 + delay, data = pobs
  )
  missing_model <- enw_missing(~ 1 + week, data = pobs)
  sims <- suppressWarnings(suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0,
    parameters = list(
      refp_mean_int = 1.5, refp_sd_int = 0.5,
      refp_mean_beta = array(0.05), refp_sd_beta = array(0),
      refnp_int = -0.5, refnp_beta = array(0.01),
      miss_int = -2, miss_beta = array(0.1)
    ),
    reference = reference,
    missing = missing_model,
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  )))
  get <- function(x) as.numeric(sims$fit[[1]]$draws(x))
  expect_equal(get("refp_mean_int"), 1.5, tolerance = 1e-6)
  expect_equal(get("refnp_int"), -0.5, tolerance = 1e-6)
  expect_equal(get("miss_int"), -2, tolerance = 1e-6)
  expect_equal(
    get("refp_mean"), 1.5 + 0.05 * reference$data$refp_fdesign[, 1],
    tolerance = 1e-6, ignore_attr = TRUE
  )
  expect_equal(
    get("refnp_lh"), -0.5 + 0.01 * reference$data$refnp_fdesign[, 1],
    tolerance = 1e-6, ignore_attr = TRUE
  )
  expect_equal(
    get("miss_ref_lprop"),
    plogis(-2 + 0.1 * missing_model$data$miss_fdesign[, 1], log.p = TRUE),
    tolerance = 1e-6, ignore_attr = TRUE
  )
})

test_that("enw_simulate() starts a random walk from the intercept", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  reference <- enw_reference(~ 1 + rw(week), data = pobs)
  n_weeks <- reference$data$refp_arima_T
  z <- seq(-1, 1, length.out = n_weeks)
  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0,
    parameters = list(
      refp_mean_int = 1.5, refp_sd_int = 0.5,
      refp_arima_z = matrix(z, n_weeks, 1),
      refp_arima_sigma = array(0.1), refp_arima_sd_sigma = array(0.05)
    ),
    reference = reference,
    expectation = enw_expectation(r = ~1, data = pobs),
    model = model
  ))
  expect_equal(
    as.numeric(sims$fit[[1]]$draws("refp_mean_int")), 1.5,
    tolerance = 1e-6
  )
  expect_equal(
    as.numeric(sims$fit[[1]]$draws("refp_mean")),
    (1.5 + 0.1 * cumsum(z))[reference$data$refp_arima_flat_idx],
    tolerance = 1e-6
  )
})

test_that("enw_simulate() works for weekly data and short delays", {
  skip_on_cran()
  skip_on_local()

  start <- as.IDate("2024-01-01")
  make_pobs <- function(n, max_delay, timestep) {
    step <- get_internal_timestep(timestep)
    obs <- data.table::CJ(
      reference_date = start + step * seq(0, n - 1),
      delay = seq(0, max_delay - 1)
    )
    obs[, report_date := reference_date + step * delay][, delay := NULL]
    obs <- obs[report_date <= start + step * (n - 1)][, confirm := 0L]
    suppressWarnings(
      enw_preprocess_data(obs, max_delay = max_delay, timestep = timestep)
    )
  }
  # A generation time and latent delay longer than one week (#938)
  weekly <- make_pobs(20, 6, "week")
  sims <- suppressMessages(enw_simulate(
    weekly,
    growth_rate = 0,
    parameters = list(refp_mean_int = 0, refp_sd_int = 0.5),
    expectation = enw_expectation(
      r = ~1, generation_time = c(0.2, 0.5, 0.3),
      latent_reporting_delay = c(0.6, 0.4), data = weekly
    ),
    model = model
  ))
  expect_length(sims$fit[[1]]$draws("exp_lobs"), 20)

  # Delays much shorter than the maximum delay (#939)
  daily <- make_pobs(80, 56, "day")
  delays <- list(
    exponential = list(refp_mean_int = 0),
    lognormal = list(refp_mean_int = log(2), refp_sd_int = 0.3),
    gamma = list(refp_mean_int = log(1.5), refp_sd_int = 1)
  )
  for (dist in names(delays)) {
    for (report in list(~1, ~ (1 | day_of_week))) {
      sims <- suppressMessages(enw_simulate(
        daily,
        growth_rate = 0,
        parameters = c(
          delays[[dist]], list(expr_lelatent_int = matrix(log(100)))
        ),
        reference = enw_reference(~1, distribution = dist, data = daily),
        report = enw_report(report, data = daily),
        model = model
      ))
      expect_gt(sum(sims$fit[[1]]$draws("pp_obs")), 1000)
    }
  }
})

test_that("enw_simulate() final counts do not use the input counts", {
  skip_on_cran()
  skip_on_local()

  pobs <- enw_example("preprocessed")
  sims <- suppressMessages(enw_simulate(
    pobs,
    growth_rate = 0,
    parameters = list(
      expr_lelatent_int = matrix(log(10)),
      refp_mean_int = 1.5, refp_sd_int = 0.5
    ),
    reference = enw_reference(~1, data = pobs),
    model = model
  ))
  # The first nowcast date has every delay reported, so its final count is the
  # sum of its simulated reports
  dates <- pobs$new_confirm[[1]][order(reference_date), reference_date]
  first <- max(dates) - pobs$max_delay + 1
  pp_obs <- as.numeric(sims$fit[[1]]$draws("pp_obs"))
  expect_equal(
    as.numeric(sims$fit[[1]]$draws("pp_inf_obs[1,1]")),
    sum(pp_obs[dates == first])
  )
})
