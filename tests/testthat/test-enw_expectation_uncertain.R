# Model level tests for uncertain delay distributions (#177, #178).
skip_on_cran()
skip_on_local()

build_fully_reported <- function(y, start = "2021-01-01") {
  dates <- data.table::as.IDate(start) + seq_along(y) - 1L
  dt <- data.table::data.table(
    reference_date = dates, report_date = dates, confirm = cumsum(y)
  )
  dt <- enw_complete_dates(dt, max_delay = 2)
  enw_preprocess_data(dt, max_delay = 2)
}

fit_uncertain <- function(pobs, expectation, ...) {
  reference <- enw_reference(
    ~0,
    non_parametric = ~ 0 + (1 | delay), data = pobs
  )
  suppressMessages(epinowcast(
    pobs,
    expectation = expectation, reference = reference,
    fit = enw_fit_opts(
      chains = 2, parallel_chains = 2, iter_warmup = 500,
      iter_sampling = 500, pp = FALSE, show_messages = FALSE,
      refresh = 0, adapt_delta = 0.95, seed = 1
    ),
    ...
  ))
}

# Expected observations from the full model at given parameter values
expected_obs <- function(expectation, pobs, init = NULL, pars = list()) {
  captured <- suppressMessages(epinowcast(
    pobs,
    expectation = expectation, model = NULL,
    fit = enw_fit_opts(
      sampler = function(init, data, ...) {
        data.table::data.table(init = list(init), data = list(data))
      },
      pp = FALSE
    )
  ))
  if (is.null(init)) {
    init <- captured$init[[1]]()
    # The model samples the centred intercept, which has no initial value
    init$expr_r_int_c <- array(0.02)
  }
  init <- utils::modifyList(init, pars)
  fit <- suppressMessages(compiled$sample(
    data = captured$data[[1]], init = list(init), fixed_param = TRUE,
    chains = 1, threads_per_chain = 1, iter_sampling = 1, refresh = 0,
    show_messages = FALSE, sig_figs = 12
  ))
  list(
    init = init,
    exp_lobs = as.vector(fit$draws("exp_lobs", format = "matrix"))
  )
}

compiled <- suppressMessages(enw_model(verbose = FALSE))

test_that("uncertain and fixed delays give the same expected observations at
           the same parameter values", {
  pobs <- enw_example("preprocessed")
  uncertain <- distspec::Normal(1, 1)
  families <- list(
    exponential = list(
      par = 0.3,
      fixed = distspec::Exponential(rate = 0.3, max = 10),
      uncertain = distspec::Exponential(rate = uncertain, max = 10)
    ),
    lognormal = list(
      par = c(1.2, 0.5),
      fixed = distspec::LogNormal(meanlog = 1.2, sdlog = 0.5, max = 10),
      uncertain = distspec::LogNormal(
        meanlog = uncertain, sdlog = uncertain, max = 10
      )
    ),
    gamma = list(
      par = c(3, 0.8),
      fixed = distspec::Gamma(shape = 3, rate = 0.8, max = 10),
      uncertain = distspec::Gamma(shape = uncertain, rate = uncertain, max = 10)
    ),
    part_fixed = list(
      par = 3,
      fixed = distspec::Gamma(shape = 3, rate = 0.8, max = 10),
      uncertain = distspec::Gamma(shape = uncertain, rate = 0.8, max = 10)
    )
  )
  for (family in families) {
    fixed <- expected_obs(
      enw_expectation(
        ~ 1 + rw(week),
        generation_time = family$fixed,
        latent_reporting_delay = family$fixed, data = pobs
      ),
      pobs
    )
    pars <- list()
    for (i in seq_along(family$par)) {
      pars[[paste0("expr_gt_par", i)]] <- array(family$par[i])
      pars[[paste0("expl_lrd_par", i)]] <- array(family$par[i])
    }
    uncertain_obs <- expected_obs(
      enw_expectation(
        ~ 1 + rw(week),
        generation_time = family$uncertain,
        latent_reporting_delay = family$uncertain, data = pobs
      ),
      pobs,
      init = fixed$init, pars = pars
    )
    expect_equal(uncertain_obs$exp_lobs, fixed$exp_lobs, tolerance = 1e-6)
  }
})

test_that("an uncertain delay with a very tight prior agrees with the same
           fixed distribution", {
  set.seed(7)
  y <- rpois(40, 100 * exp(0.03 * seq_len(40)))
  pobs <- build_fully_reported(y)
  tight <- function(x) distspec::Normal(x, 0.001)
  summarise_growth <- function(gt, lrd) {
    fit <- fit_uncertain(
      pobs,
      enw_expectation(
        ~1,
        generation_time = gt, latent_reporting_delay = lrd, data = pobs
      )
    )
    expect_lt(fit$max_rhat, 1.1)
    fit$fit[[1]]$summary("expr_r_int", "mean", "sd")
  }
  fixed <- summarise_growth(
    distspec::LogNormal(1.2, 0.5, max = 8),
    distspec::Gamma(shape = 3, rate = 1, max = 8)
  )
  uncertain <- summarise_growth(
    distspec::LogNormal(tight(1.2), tight(0.5), max = 8),
    distspec::Gamma(shape = tight(3), rate = tight(1), max = 8)
  )
  expect_lt(abs(uncertain$mean - fixed$mean), 0.25 * fixed$sd)
  expect_equal(uncertain$sd, fixed$sd, tolerance = 0.2)
})

test_that("an uncertain latent reporting delay is recovered (#177)", {
  set.seed(42)
  shape <- 4
  rate <- 1.5
  dmax <- 8L
  pmf <- .enw_as_pmf(distspec::Gamma(shape = shape, rate = rate, max = dmax))

  # A purely exponential latent series so the delay is identifiable from the
  # observations (a flexible latent process would trade off against the delay)
  tn <- 100L
  latent <- 300 * exp(0.05 * seq_len(tn))
  obs <- vapply(seq_len(tn), function(s) {
    d <- 0:(dmax - 1)
    keep <- s - d >= 1
    sum(latent[s - d[keep]] * pmf[d[keep] + 1])
  }, numeric(1))
  pobs <- build_fully_reported(rpois(tn, obs))

  nowcast <- fit_uncertain(
    pobs,
    enw_expectation(
      r = ~1,
      latent_reporting_delay = distspec::Gamma(
        shape = distspec::Normal(4, 1), rate = distspec::Normal(1.5, 0.4),
        max = dmax
      ),
      data = pobs
    )
  )
  draws <- nowcast$fit[[1]]$summary(c("expl_lrd_par1", "expl_lrd_par2"))
  expect_lt(nowcast$max_rhat, 1.1)
  # 90% credible intervals should cover the truth
  expect_true(all(draws$q5 < c(shape, rate)))
  expect_true(all(draws$q95 > c(shape, rate)))
})

test_that("an uncertain generation time samples and mixes (#178)", {
  set.seed(101)
  # The generation time is only weakly identified from incidence alone (see
  # #178), so this checks sampling with an informative prior and not recovery
  gmax <- 12L
  pmf <- .enw_as_pmf(
    distspec::LogNormal(1.5, 0.4, max = gmax),
    drop_zero = TRUE
  )
  n <- length(pmf)
  tn <- 70L
  inc <- numeric(tn)
  inc[seq_len(n)] <- 30
  for (t in (n + 1):tn) {
    inc[t] <- 1.1 * sum(rev(inc[(t - n):(t - 1)]) * pmf)
  }
  pobs <- build_fully_reported(rpois(tn, inc))

  nowcast <- fit_uncertain(
    pobs,
    enw_expectation(
      r = ~ rw(week),
      generation_time = distspec::LogNormal(
        meanlog = distspec::Normal(1.5, 0.1),
        sdlog = distspec::Normal(0.4, 0.05), max = gmax
      ),
      data = pobs
    )
  )
  draws <- nowcast$fit[[1]]$summary(c("expr_gt_par1", "expr_gt_par2"))
  expect_true(all(is.finite(draws$mean)))
  expect_true(all(draws$rhat < 1.1))
})

test_that("other families, fixed parameters, and replaced priors sample", {
  set.seed(3)
  pobs <- build_fully_reported(rpois(40, 100 * exp(0.03 * seq_len(40))))
  expectation <- enw_expectation(
    ~1,
    generation_time = distspec::Exponential(
      rate = distspec::LogNormal(meanlog = log(0.3), sdlog = 0.1), max = 8
    ),
    latent_reporting_delay = distspec::Gamma(
      shape = distspec::Normal(3, 0.2), rate = 1, max = 8
    ),
    data = pobs
  )
  nowcast <- fit_uncertain(
    pobs, expectation,
    priors = list(expl_lrd_par1 = distspec::Gamma(shape = 400, rate = 100))
  )
  expect_lt(nowcast$max_rhat, 1.1)
  # The data say little about the delays so the priors should be recovered
  draws <- nowcast$fit[[1]]$summary(c("expr_gt_par1", "expl_lrd_par1"))
  expect_identical(draws$variable, c("expr_gt_par1[1]", "expl_lrd_par1[1]"))
  expect_equal(draws$mean, c(0.3, 4), tolerance = 0.1)
})
