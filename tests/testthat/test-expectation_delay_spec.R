test_that(".expectation_delay_spec normalises a fixed PMF", {
  spec <- .expectation_delay_spec(c(0.2, 0.5, 0.3), "delay")
  expect_identical(spec$n, 3L)
  expect_identical(spec$dist, 0L)
  expect_equal(spec$total, 1)
  expect_identical(spec$pmf, c(0.2, 0.5, 0.3))
})

test_that(".expectation_delay_spec accepts a list of PMFs", {
  spec <- .expectation_delay_spec(
    list(c(0.4, 0.6), c(0.5, 0.5)), "delay"
  )
  expect_identical(spec$n, 2L)
  expect_identical(spec$dist, 0L)
})

uncertain_lognormal <- function(...) {
  distspec::LogNormal(
    meanlog = distspec::Normal(1.6, 0.05), sdlog = distspec::Normal(0.4, 0.1),
    ...
  )
}

test_that(".expectation_delay_spec uses parameter distributions as priors", {
  spec <- .expectation_delay_spec(uncertain_lognormal(max = 15), "delay")
  expect_identical(spec$dist, 2L)
  expect_identical(spec$n, 15L)
  expect_length(spec$pmf, 15)
  expect_identical(spec$prior[[1]], distspec::Normal(1.6, 0.05))
  expect_identical(spec$prior[[2]], distspec::Normal(0.4, 0.1))
  expect_identical(spec$distribution, c("Normal", "Zero truncated normal"))
  expect_identical(
    spec$description[1], "meanlog of the lognormal delay distribution"
  )

  spec <- .expectation_delay_spec(
    distspec::Gamma(
      shape = distspec::LogNormal(1, 0.1),
      rate = distspec::Gamma(shape = 20, rate = 20), max = 10
    ),
    "delay"
  )
  expect_identical(spec$dist, 3L)
  expect_identical(spec$prior[[1]], distspec::LogNormal(1, 0.1))
  expect_identical(spec$prior[[2]], distspec::Gamma(shape = 20, rate = 20))
  expect_identical(spec$distribution, rep("Zero truncated normal", 2))

  spec <- .expectation_delay_spec(
    distspec::Exponential(rate = distspec::Normal(0.3, 0.05), max = 10),
    "delay"
  )
  expect_identical(spec$dist, 1L)
  expect_identical(spec$prior[[1]], distspec::Normal(0.3, 0.05))
  expect_identical(spec$distribution[1], "Zero truncated normal")
})

test_that(".expectation_delay_spec drops day zero of an uncertain delay", {
  delay <- uncertain_lognormal(max = 15)
  spec <- .expectation_delay_spec(delay, "delay", drop_zero = TRUE)
  fixed <- .expectation_delay_spec(
    distspec::LogNormal(1.6, 0.4, max = 15), "delay",
    drop_zero = TRUE
  )
  expect_identical(spec$n, 14L)
  expect_identical(spec$n, fixed$n)
})

test_that(".expectation_delay_spec holds numeric parameters fixed", {
  spec <- .expectation_delay_spec(
    distspec::LogNormal(
      meanlog = distspec::Normal(1.6, 0.05), sdlog = 0.4, max = 15
    ),
    "delay"
  )
  expect_identical(spec$prior[[2]], distspec::Fixed(0.4))
  expect_identical(spec$distribution, c("Normal", "Fixed"))
  expect_identical(.enw_prior_dist_id(spec$prior[[2]]), 0L)
  expect_error(
    .expectation_delay_spec(
      distspec::LogNormal(distspec::Normal(1.6, 0.05), 0, max = 15), "delay"
    ),
    "sdlog of delay"
  )
  expect_error(
    .expectation_delay_spec(
      distspec::LogNormal(-0.5, distspec::Normal(0.4, 0.05), max = 15), "delay"
    ),
    "meanlog of delay"
  )
})

test_that(".expectation_delay_spec rejects uncertain delays that the model
           cannot represent", {
  expect_error(
    .expectation_delay_spec(uncertain_lognormal(), "delay"), "bounded"
  )
  expect_error(
    .expectation_delay_spec(uncertain_lognormal(max = 10.5), "delay"),
    "whole number"
  )
  expect_error(
    .expectation_delay_spec(uncertain_lognormal(cdf_max = 0.99), "delay"),
    "cdf_max"
  )
  expect_error(
    .expectation_delay_spec(
      uncertain_lognormal(max = 10, cdf_max = 0.99), "delay"
    ),
    "cdf_max"
  )
  expect_error(
    .expectation_delay_spec(uncertain_lognormal(max = 1), "delay"),
    "at least 2"
  )
  expect_error(
    .expectation_delay_spec(
      uncertain_lognormal(max = 2), "delay",
      drop_zero = TRUE
    ),
    "at least 3"
  )
  expect_error(
    .expectation_delay_spec(
      uncertain_lognormal(max = 5) + distspec::Gamma(2, 1, max = 5), "delay"
    ),
    "single distribution"
  )
  expect_error(
    .expectation_delay_spec(
      distspec::Weibull(
        shape = distspec::Normal(2, 0.1), scale = distspec::Normal(3, 0.1),
        max = 10
      ),
      "delay"
    ),
    "weibull"
  )
  expect_error(
    .expectation_delay_spec(list(uncertain_lognormal(max = 5)), "delay"),
    "fixed \\(numeric\\) parameters"
  )
})

test_that(".expectation_delay_spec rejects unsupported parameter priors", {
  expect_error(
    .expectation_delay_spec(
      distspec::LogNormal(
        distspec::LogNormal(0.3, 0.1), distspec::Normal(0.4, 0.05),
        max = 10
      ),
      "delay"
    ),
    "meanlog of delay"
  )
  expect_error(
    .expectation_delay_spec(
      distspec::LogNormal(
        distspec::Normal(1.6, 0.1, max = 2), distspec::Normal(0.4, 0.05),
        max = 10
      ),
      "delay"
    ),
    "must not be bounded"
  )
  expect_error(
    .expectation_delay_spec(
      distspec::Exponential(
        rate = distspec::Normal(distspec::Normal(0.3, 0.1), 0.1), max = 10
      ),
      "delay"
    ),
    "rate of delay"
  )
})

test_that(".expectation_delay_spec rejects malformed fixed PMFs", {
  expect_error(
    .expectation_delay_spec(numeric(0), "delay"),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(c(0.5, -0.5), "delay"),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(c(0.5, NA), "delay"),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(c(0.5, Inf), "delay"),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(c(0, 0), "delay"),
    "delay"
  )
})

test_that(".expectation_delay_spec rejects malformed PMF lists", {
  expect_error(
    .expectation_delay_spec(list(), "delay"),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(
      list(c(0.5, 0.5), c(0, 0)), "delay"
    ),
    "delay"
  )
  expect_error(
    .expectation_delay_spec(
      list(c(0.5, 0.5), c(0.5, -0.5)), "delay"
    ),
    "delay"
  )
})
