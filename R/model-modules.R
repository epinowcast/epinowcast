#' Reference date logit hazard reporting  model module
#'
#' @description
#' Specifies the reference date reporting delay model using parametric
#' and/or non-parametric hazard formulations.
#'
#' @param parametric A formula (as implemented in [enw_formula()]) describing
#' the parametric reference date delay model. This can use features
#' defined by report date as defined in `metareference` as produced by
#' [enw_preprocess_data()]. Note that this formula will be applied to all
#' summary statistics of the chosen parametric distribution but each summary
#' parameter will have separate effects. Set to `~0` to disable the parametric
#' component (internally converted to `~1` with distribution set to "none").
#' See [enw_formula()] for details on formula syntax including fixed effects,
#' random effects, and random walks.
#'
#' @param distribution A character vector describing the parametric delay
#' distribution to use. Current options are: "none", "lognormal", "gamma",
#' and "exponential", with the default being "lognormal". These distributions
#' are discretised using the double interval censoring approach from the
#' [primarycensored](https://primarycensored.epinowcast.org) package, which
#' accounts for primary event censoring, secondary interval censoring, and
#' right truncation. The log-logistic distribution is not currently supported,
#' pending log-logistic support in `primarycensored` (see
#' <https://github.com/epinowcast/primarycensored/issues/321>). See
#' `vignette("distributions")` for details.
#'
#' @param non_parametric A formula (as implemented in [enw_formula()])
#' describing the non-parametric logit hazard model. This can use features
#' defined by reference date and by delay. It draws on a linked `data.frame`
#' using `metareference` and `metadelay` as produced by [enw_preprocess_data()].
#' When an effect per delay is specified this approximates the Cox proportional
#' hazards model in discrete time with a single strata. Set to `~0` to disable
#' the non-parametric component (internally converted to `~1` and flagged as
#' inactive). When used in conjunction with a parametric model it often makes
#' sense to disable the intercept to ensure model identifiability
#' (e.g., `~ 0 + (1 | delay)`). See [enw_formula()] for details on formula
#' syntax.
#'
#' @return A list containing the supplied formulas, data passed into a list
#' describing the models, a `data.table` describing the priors used (with a
#' `prior` column of `<dist_spec>` objects from the `distspec` package, see
#' [enw_replace_priors()], plus `mean` and `sd` columns derived from `prior`
#' for backwards compatibility with code that reads the numeric prior
#' location and scale directly), and a function that takes the output data
#' and priors and returns a function that can be used to sample from a
#' tightened version of the prior distribution.
#'
#' @inheritParams enw_obs
#' @family modelmodules
#' @importFrom cli cli_abort
#' @export
#' @examples
#' # Parametric model with a lognormal distribution
#' enw_reference(
#'   parametric = ~1, distribution = "lognormal",
#'   data = enw_example("preprocessed")
#' )
#'
#' # Non-parametric model with a random effect per delay
#' enw_reference(
#'   parametric = ~0, non_parametric = ~ 1 + (1 | delay),
#'   data = enw_example("preprocessed")
#' )
#'
#' # Combined parametric and non-parametric model
#' enw_reference(
#'   parametric = ~1, non_parametric = ~ 0 + (1 | delay_cat),
#'   data = enw_example("preprocessed")
#' )
enw_reference <- function(
  parametric = ~1,
  distribution = c("lognormal", "none", "exponential", "gamma"),
  non_parametric = ~0, data
) {
  # When max_delay = 1 (no delays), reject non-trivial delay models
  if (data$max_delay[[1]] == 1 &&
    (as_string_formula(parametric) != "~0" ||
      as_string_formula(non_parametric) != "~0")) {
    cli::cli_abort(paste0(
      "Reference date models cannot be used with ",
      "{.arg max_delay} = 1 (no reporting delays to model)"
    ))
  }

  if (as_string_formula(parametric) == "~0") {
    distribution <- "none"
    parametric <- ~1
  }
  distribution <- match.arg(distribution)
  if ((as_string_formula(non_parametric) == "~0") &&
    distribution == "none" && data$max_delay[[1]] > 1) {
    cli::cli_abort(
      paste0(
        "A non-parametric model must be specified if no parametric model ",
        "is specified"
      )
    )
  }
  if (as_string_formula(non_parametric) == "~0") {
    non_parametric <- ~1
    model_refnp <- 0
  } else {
    model_refnp <- 1
  }

  distribution <- data.table::fcase(
    distribution == "none", 0,
    distribution == "exponential", 1,
    distribution == "lognormal", 2,
    distribution == "gamma", 3
  )
  # Define parametric model
  pform <- enw_formula(parametric, data$metareference[[1]], sparse = TRUE)
  check_design_matrix_sparsity(
    pform$fixed$design,
    name = "parametric reference date effects"
  )

  pdata <- enw_formula_as_data_list(
    pform,
    prefix = "refp", drop_intercept = TRUE
  )
  pdata$model_refp <- distribution

  # Define non-parametric model
  metanp <- merge(
    data.table::copy(data$metareference[[1]])[, delay := NULL][, id := 1],
    data.table::copy(data$metadelay[[1]])[, id := 1],
    by = "id",
    allow.cartesian = TRUE
  )[, id := NULL]

  npform <- enw_formula(
    non_parametric, metanp,
    sparse = FALSE
  )
  check_design_matrix_sparsity(
    npform$fixed$design,
    name = "non-parametric reference date effects"
  )

  npdata <- enw_formula_as_data_list(
    npform,
    prefix = "refnp", drop_intercept = TRUE
  )
  npdata$model_refnp <- model_refnp

  # Map models to output
  out <- list()
  out$formula$parametric <- pform$formula
  out$formula$non_parametric <- npform$formula
  out$data <- c(pdata, npdata)
  out$priors <- .enw_prior_table(
    variable = c(
      "refp_mean_int", "refp_sd_int", "refp_mean_beta_sd", "refp_sd_beta_sd",
      "refp_arima_sigma", "refp_arima_sd_sigma", "refp_arima_pacf",
      "refp_gp_rho", "refp_gp_alpha", "refp_gp_sd_alpha",
      "refnp_int", "refnp_beta_sd", "refnp_arima_sigma", "refnp_arima_pacf",
      "refnp_gp_rho", "refnp_gp_alpha"
    ),
    description = c(
      "Log mean intercept for parametric reference date delay",
      "Log standard deviation for the parametric reference date delay",
      "Standard deviation of scaled pooled parametric mean effects",
      "Standard deviation of scaled pooled parametric sd effects",
      "Scale of the ARIMA latent residual on the parametric reference mean",
      "Scale of the ARIMA latent residual on the parametric reference sd",
      .arima_pacf_prior_description("parametric reference"),
      .gp_rho_prior_description("parametric reference"),
      .gp_alpha_prior_description("parametric reference mean"),
      .gp_alpha_prior_description("parametric reference sd"),
      "Intercept for non-parametric reference date delay",
      "Standard deviation of scaled pooled non-parametric effects",
      paste(
        "Standard deviation of the ARIMA latent residual on",
        "non-parametric reference logit hazards"
      ),
      .arima_pacf_prior_description("non-parametric reference"),
      .gp_rho_prior_description("non-parametric reference"),
      .gp_alpha_prior_description("non-parametric reference")
    ),
    distribution = c(
      "Normal", rep("Zero truncated normal", 3),
      "Zero truncated normal", "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal", "Zero truncated normal",
      "Normal", "Zero truncated normal", "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal"
    ),
    prior = list(
      distspec::Normal(mean = 1, sd = 1),
      distspec::Normal(mean = 0.5, sd = 1),
      .beta_sd_prior(),
      .beta_sd_prior(),
      .arima_sigma_prior(),
      .arima_sigma_prior(),
      .arima_pacf_prior(),
      .gp_rho_prior(),
      .gp_alpha_prior(),
      .gp_alpha_prior(),
      distspec::Normal(mean = 0, sd = 1),
      .beta_sd_prior(),
      .arima_sigma_prior(),
      .arima_pacf_prior(),
      .gp_rho_prior(),
      .gp_alpha_prior()
    )
  )
  out$inits <- function(data, priors) {
    priors <- .enw_priors_as_init_list(priors)
    fn <- function() {
      init <- list(
        refp_mean_int = numeric(0),
        refp_sd_int = numeric(0),
        refp_mean_beta = numeric(0),
        refp_sd_beta = numeric(0),
        refp_mean_beta_sd = numeric(0),
        refp_sd_beta_sd = numeric(0),
        refnp_int = numeric(0),
        refnp_beta = numeric(0),
        refnp_beta_sd = numeric(0)
      )
      if (data$model_refp > 0) {
        init$refp_mean_int <- array(rnorm(
          1, priors$refp_mean_int_p[1], priors$refp_mean_int_p[2] / 10
        ))
      }
      if (data$model_refp > 1) {
        init$refp_sd_int <- array(abs(
          rnorm(1, priors$refp_sd_int_p[1], priors$refp_sd_int_p[2] / 10)
        ))
      }
      init$refp_mean <- rep(init$refp_mean_int, data$refp_fnrow)
      init$refp_sd <- rep(init$refp_sd_int, data$refp_fnrow)
      if (data$refp_fncol > 0) {
        init$refp_mean_beta <- array(
          rnorm(data$refp_fncol, 0, 0.01)
        )
        if (data$model_refp > 1) {
          init$refp_sd_beta <- array(
            rnorm(data$refp_fncol, 0, 0.01)
          )
        }
      }
      if (data$refp_rncol > 0) {
        init$refp_mean_beta_sd <- array(abs(rnorm(
          data$refp_rncol, priors$refp_mean_beta_sd_p[1],
          priors$refp_mean_beta_sd_p[2] / 10
        )))
        if (data$model_refp > 1) {
          init$refp_sd_beta_sd <- array(abs(rnorm(
            data$refp_rncol, priors$refp_sd_beta_sd_p[1],
            priors$refp_sd_beta_sd_p[2] / 10
          )))
        }
      }
      # refp always declares `refp_arima_sd_sigma` (size 0 unless the
      # parametric sd is modelled), so always declare its init default;
      # the fill is gated on `model_refp > 1` inside `.arima_inits()`.
      init <- c(init, .arima_inits(
        data, priors, "refp",
        with_sd_sigma = TRUE
      ))
      init <- c(init, .gp_inits(
        data, priors, "refp",
        with_sd_alpha = TRUE
      ))
      if (data$model_refnp > 0) {
        if (data$refnp_fintercept > 0) {
          init$refnp_int <- array(rnorm(
            1, priors$refnp_int_p[1], priors$refnp_int_p[2] / 10
          ))
        }
        if (data$refnp_fncol > 0) {
          init$refnp_beta <- array(rnorm(data$refnp_fncol, 0, 0.01))
        }
        if (data$refnp_rncol > 0) {
          init$refnp_beta_sd <- array(abs(rnorm(
            data$refnp_rncol, priors$refnp_beta_sd_p[1],
            priors$refnp_beta_sd_p[2] / 10
          )))
        }
      }
      # ARIMA term parameters for non-parametric reference logit hazards
      init <- c(init, .arima_inits(data, priors, "refnp"))
      init <- c(init, .gp_inits(data, priors, "refnp"))
      init
    }
    fn
  }
  out
}

#' Report date logit hazard reporting  model module
#'
#' @param non_parametric A formula (as implemented in [enw_formula()])
#' describing the non-parametric logit hazard model for report date effects.
#' This can use features defined by report date as defined in `metareport` as
#' produced by [enw_preprocess_data()]. Note that the intercept for this model
#' is set to 0 as it should be used for specifying report date related hazards
#' rather than time-invariant hazards, which should instead be modelled using
#' the `non_parametric` argument of [enw_reference()]. Set to `~0` to disable
#' (internally converted to `~1` and flagged as inactive). See [enw_formula()]
#' for details on formula syntax.
#'
#' @param structural A `data.table` describing the known reporting structure
#' (e.g., weekday-only reporting). This should be created using
#' [enw_dayofweek_structural_reporting()] for day-of-week patterns, or
#' [enw_structural_reporting_metadata()] as a base for custom patterns.
#' The data.table must have columns: `.group`, `date`, `report_date`, and
#' `report` (binary indicator where 1 = reporting occurs). This is particularly
#' useful for modeling fixed reporting cycles, such as Wednesday-only reporting.
#' Set to `NULL` to disable (default).
#'
#' @inherit enw_reference return
#' @inheritParams enw_obs
#' @inheritParams enw_formula
#' @importFrom cli cli_abort
#' @family modelmodules
#' @export
#' @examples
#' # Basic report model
#' enw_report(data = enw_example("preprocessed"))
#'
#' \dontrun{
#' # With Wednesday-only reporting structure
#' pobs <- enw_example("preprocessed")
#' structural <- enw_dayofweek_structural_reporting(
#'   pobs,
#'   day_of_week = "Wednesday"
#' )
#' enw_report(structural = structural, data = pobs)
#' }
enw_report <- function(non_parametric = ~0, structural = NULL, data) {
  # When max_delay = 1 (no delays), reject non-trivial report models
  if (data$max_delay[[1]] == 1 &&
    (as_string_formula(non_parametric) != "~0" ||
      !is.null(structural))) {
    cli::cli_abort(paste0(
      "Report date models, including structural reporting, ",
      "cannot be used with ",
      "{.arg max_delay} = 1 (no reporting delays to model)"
    ))
  }
  if (as_string_formula(non_parametric) == "~0") {
    non_parametric <- ~1
  }

  form <- enw_formula(non_parametric, data$metareport[[1]], sparse = TRUE)
  check_design_matrix_sparsity(
    form$fixed$design,
    name = "report date effects"
  )

  data_list <- enw_formula_as_data_list(
    form,
    prefix = "rep", drop_intercept = TRUE
  )

  # Check for structural model and define
  if (!is.null(structural)) {
    # Convert data.table to nested list of matrices
    structural <- .structural_reporting_to_matrices(structural, data)

    data_list$rep_agg_p <- 1L
    # Precompute aggregation lookups for Stan
    arrays <- .precompute_aggregation_lookups(
      structural,
      n_groups = data$groups[[1]],
      n_times = data$time[[1]],
      max_delay = data$max_delay
    )
    data_list$rep_agg_n_selected <- arrays$n_selected
    data_list$rep_agg_selected_idx <- arrays$selected_idx
  } else {
    data_list$rep_agg_p <- 0L
    data_list$rep_agg_n_selected <- array(0L, dim = c(0, 0, 0))
    data_list$rep_agg_selected_idx <- array(0L, dim = c(0, 0, 0, 0))
  }

  # map report date effects to groups and times
  rep_t <- nrow(data$metareport[[1]]) %/% data$groups[[1]]
  if (rep_t * data$groups[[1]] != nrow(data$metareport[[1]])) {
    cli::cli_abort("Report metadata is not rectangular across groups.")
  }
  data_list$rep_findex <- t(
    matrix(data_list$rep_findex, ncol = data$groups[[1]], nrow = rep_t)
  )
  data_list$rep_t <- rep_t
  data_list$model_rep <- as.numeric(
    as_string_formula(non_parametric) != "~1"
  )

  out <- list()
  out$formula$non_parametric <- form$formula
  out$data <- data_list
  out$priors <- .enw_prior_table(
    variable = c(
      "rep_beta_sd", "rep_arima_sigma", "rep_arima_pacf",
      "rep_gp_rho", "rep_gp_alpha"
    ),
    description = c(
      "Standard deviation of scaled pooled report date effects",
      paste(
        "Standard deviation of the ARIMA latent residual on",
        "report-time logit hazards"
      ),
      .arima_pacf_prior_description("report-time logit hazards"),
      .gp_rho_prior_description("report-time logit hazards"),
      .gp_alpha_prior_description("report-time logit hazards")
    ),
    distribution = c(
      "Zero truncated normal", "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal"
    ),
    prior = list(
      .beta_sd_prior(),
      .arima_sigma_prior(),
      .arima_pacf_prior(),
      .gp_rho_prior(),
      .gp_alpha_prior()
    )
  )
  out$inits <- function(data, priors) {
    priors <- .enw_priors_as_init_list(priors)
    fn <- function() {
      init <- list(
        rep_beta = numeric(0),
        rep_beta_sd = numeric(0)
      )
      if (data$rep_fncol > 0) {
        init$rep_beta <- array(rnorm(data$rep_fncol, 0, 0.01))
      }
      if (data$rep_rncol > 0) {
        init$rep_beta_sd <- array(abs(rnorm(
          data$rep_rncol, priors$rep_beta_sd_p[1],
          priors$rep_beta_sd_p[2] / 10
        )))
      }
      init <- c(init, .arima_inits(data, priors, "rep"))
      init <- c(init, .gp_inits(data, priors, "rep"))
      init
    }
    fn
  }
  out
}

#' Normalise a delay input to a common specification
#'
#' Internal helper used by [enw_expectation()] to handle both fixed PMFs and
#' delays estimated in the model.
#'
#' @param x A numeric PMF, a `<dist_spec>`, or a list of either.
#' @param arg The argument name, used for error messages.
#' @param drop_zero Logical, defaults to `FALSE`. Should the probability of a
#' delay of zero days be dropped (as required for a generation time)?
#'
#' @return A list with elements `pmf` (the PMF or list of PMFs, a uniform
#' placeholder when uncertain), `n` (its length), `total` (the sum of each
#' PMF), `dist` (Stan distribution id, 0 when fixed), and `prior`,
#' `distribution`, and `description` (the prior table entries of the two
#' delay parameters, placeholders when these are not estimated).
#' @noRd
.expectation_delay_spec <- function(x, arg, drop_zero = FALSE) {
  if (inherits(x, "dist_spec") && .enw_is_uncertain(x)) {
    return(.uncertain_delay_spec(x, arg, drop_zero = drop_zero))
  }
  varying <- is.list(x) && !inherits(x, "dist_spec")
  pmfs <- purrr::map(
    if (varying) x else list(x), .enw_as_pmf, arg = arg, drop_zero = drop_zero
  )
  valid <- vapply(pmfs, function(p) {
    is.numeric(p) && length(p) > 0 && all(is.finite(p)) && all(p >= 0) &&
      sum(p) > 0
  }, logical(1))
  if (length(pmfs) == 0 || !all(valid)) {
    cli::cli_abort(paste0(
      "{.arg {arg}} must be a numeric PMF (or a non-empty list of PMFs) with ",
      "finite, non-negative values and a positive sum"
    ))
  }
  c(
    list(
      pmf = if (varying) pmfs else pmfs[[1]], n = length(pmfs[[1]]),
      total = vapply(pmfs, sum, numeric(1)), dist = 0L
    ),
    .unused_delay_priors(arg)
  )
}

# Placeholder prior table entries for delay parameters that are not estimated.
# The Stan model needs these as data but does not use them.
.unused_delay_priors <- function(arg) {
  list(
    prior = list(
      distspec::Normal(mean = 1, sd = 1), distspec::Normal(mean = 0.5, sd = 1)
    ),
    distribution = c("Normal", "Zero truncated normal"),
    description = paste(
      c("First", "Second"), "parameter of the",
      gsub("_", " ", arg, fixed = TRUE),
      "distribution (only used when uncertain)"
    )
  )
}

#' Specification of a delay with uncertain parameters
#'
#' The distribution is discretised in the Stan model (see `delay_log_pmf()` in
#' `inst/stan/functions/primarycensored_pmf.stan`). Its natural parameters, as
#' defined by `distspec`, are the model parameters, so the distributions given
#' for them are used directly as priors. Anything the model cannot represent
#' exactly is an error.
#'
#' @inheritParams .expectation_delay_spec
#' @return As for `.expectation_delay_spec()`.
#' @noRd
.uncertain_delay_spec <- function(x, arg, drop_zero = FALSE) {
  if (distspec::ndist(x) != 1) {
    cli::cli_abort(paste0(
      "{.arg {arg}} must be a single distribution when it has uncertain ",
      "parameters, not a sum of distributions"
    ))
  }
  # Ids and natural parameters (in order) of the families the Stan model
  # can discretise
  families <- list(
    exp = list(id = 1L, name = "exponential", par = "rate"),
    lognormal = list(id = 2L, name = "lognormal", par = c("meanlog", "sdlog")),
    gamma = list(id = 3L, name = "gamma", par = c("shape", "rate"))
  )
  family <- families[[distspec::get_distribution(x)]]
  if (is.null(family)) {
    cli::cli_abort(paste0(
      "{.arg {arg}} must be a {.fn distspec::LogNormal}, ",
      "{.fn distspec::Gamma}, or {.fn distspec::Exponential} distribution ",
      "when it has uncertain parameters, not a ",
      "{.val {distspec::get_distribution(x)}} distribution"
    ))
  }
  n <- .uncertain_delay_length(x, arg, drop_zero = drop_zero)
  out <- c(
    list(pmf = rep(1 / n, n), n = n, total = 1, dist = family$id),
    .unused_delay_priors(arg)
  )
  parameters <- distspec::get_parameters(x)
  for (i in seq_along(family$par)) {
    par <- family$par[i]
    name <- paste(par, "of", arg)
    out$description[i] <- paste(
      par, "of the", family$name, gsub("_", " ", arg, fixed = TRUE),
      "distribution"
    )
    out$distribution[i] <- if (par == "meanlog") {
      "Normal"
    } else {
      "Zero truncated normal"
    }
    prior <- parameters[[par]]
    if (is.numeric(prior)) {
      .check_fixed_delay_par(prior, name)
      prior <- distspec::Fixed(prior)
      out$distribution[i] <- "Fixed"
    }
    .enw_check_prior(prior, out$distribution[i], name)
    out$prior[[i]] <- prior
  }
  out
}

# Length of the PMF of an uncertain delay. The length has to be known before
# fitting, so it must come from `max` and not from `cdf_max`.
.uncertain_delay_length <- function(x, arg, drop_zero = FALSE) {
  cdf_max <- attr(x, "cdf_max", exact = TRUE)
  if (!is.null(cdf_max) && cdf_max < 1) {
    cli::cli_abort(paste0(
      "{.arg {arg}} must be bounded with {.arg max} and not {.arg cdf_max} ",
      "when it has uncertain parameters, as the bound would vary with the ",
      "parameters"
    ))
  }
  max_delay <- attr(x, "max", exact = TRUE)
  min_max <- 2 + drop_zero
  if (is.null(max_delay) || !is.finite(max_delay) || max_delay < min_max ||
    max_delay != round(max_delay)) {
    cli::cli_abort(paste0(
      "{.arg {arg}} must be a bounded {.cls dist_spec} with a whole number ",
      "{.arg max} of at least {min_max} (e.g. {.code max = 15}) when it has ",
      "uncertain parameters"
    ))
  }
  as.integer(max_delay - drop_zero)
}

# Fixed parameters are stored as `distspec::Fixed()`, which cannot be negative.
.check_fixed_delay_par <- function(x, name) {
  if (length(x) != 1 || !is.finite(x) || x < 0 ||
    (x == 0 && !startsWith(name, "meanlog"))) {
    cli::cli_abort(c(
      "The fixed {name} must be a single finite positive number",
      i = "Use a distribution with a small standard deviation for other values"
    ))
  }
  invisible(NULL)
}

#' Map convolution-matrix nonzeros to PMF indices
#'
#' Internal helper used by [enw_expectation()] for uncertain latent reporting
#' delays. The latent delay convolution matrix has a fixed sparsity pattern
#' (depending only on the delay length and number of time points); only the
#' nonzero values change when the PMF is rebuilt per posterior sample. This
#' returns, for each nonzero element in compressed sparse row (CSR, row-major)
#' order, the index of the PMF entry that supplies its value, so that the CSR
#' weights can be rebuilt in-model from a sampled PMF while reusing the
#' precomputed integer sparsity pattern. Using a value-stable index map (rather
#' than re-extracting the sampled matrix) keeps the nonzero count constant even
#' when the PMF tail underflows to exactly zero.
#'
#' @param rd_n Integer length of the reporting delay PMF (delays 0:(rd_n - 1)).
#' @param ft Integer number of latent time points (`t + rd_n - 1`).
#'
#' @return An integer array giving the PMF index (1:`rd_n`) for each nonzero of
#' the convolution matrix in CSR row-major order.
#' @noRd
.conv_pmf_index_map <- function(rd_n, ft) {
  # Convolution matrix with values = PMF index, matching the Stan
  # convolution_matrix() placement (column s holds pmf[1:l] from row s).
  idx_mat <- convolution_matrix(
    seq_len(rd_n), ft,
    include_partial = FALSE
  )
  # CSR is row-major: iterate rows, left to right within each row.
  w_idx <- as.integer(t(idx_mat)[t(idx_mat) != 0])
  array(w_idx)
}

#' Validate and assemble susceptible-depletion population settings
#'
#' Internal helper for [enw_expectation()] that validates the population
#' arguments and returns the Stan data components controlling the
#' susceptible-depletion adjustment.
#'
#' @return A list with the population Stan data components (`use`, `uncertain`,
#' `fixed`, `floor`) and, when uncertain, the per-group LogNormal prior
#' parameters (`prior_medianlog`, a length-`groups` vector, and `prior_sdlog`).
#' `fixed` is always length `groups` (one initial susceptible population per
#' group).
#'
#' @inheritParams enw_expectation
#' @importFrom cli cli_abort cli_warn
#' @noRd
.check_expectation_population <- function(population, population_floor,
                                          population_uncertain, population_cv,
                                          generation_time, groups) {
  if (!is.numeric(population_floor) || length(population_floor) != 1 ||
    !is.finite(population_floor) || population_floor < 0) {
    cli::cli_abort(
      "`population_floor` must be a single non-negative finite number."
    )
  }
  out <- list(
    use = 0L, uncertain = 0L, fixed = rep(0, groups),
    floor = as.numeric(population_floor)
  )
  if (is.null(population)) {
    if (isTRUE(population_uncertain)) {
      cli::cli_abort(
        "`population` must be supplied when `population_uncertain` is TRUE."
      )
    }
    return(out)
  }
  population <- .check_population_values(population, groups)
  if (length(generation_time) == 1) {
    extra <- if (isTRUE(population_uncertain)) {
      paste(
        "The uncertain (fitted) population request is also ignored in this",
        "case."
      )
    } else {
      ""
    }
    cli::cli_warn(
      paste(
        "`population` is ignored for the daily growth rate model",
        "(`generation_time = 1`); a renewal process",
        "(`length(generation_time) > 1`) is required for",
        "susceptible-depletion adjustment.", extra
      )
    )
    return(out)
  }
  out$use <- 1L
  out$fixed <- population
  if (isTRUE(population_uncertain)) {
    out <- .expectation_population_prior(out, population, population_cv)
  }
  out
}

#' Validate and recycle per-group population values
#'
#' Internal helper for [.check_expectation_population()] that checks the
#' supplied `population` is a positive numeric of length 1 or `groups`, and
#' returns a length-`groups` vector. A length-1 value is recycled across groups
#' with an explicit warning when more than one group is present.
#'
#' @param population The supplied population value(s).
#' @param groups Number of groups.
#'
#' @return A length-`groups` numeric vector of initial susceptible populations.
#'
#' @importFrom cli cli_abort cli_warn
#' @noRd
.check_population_values <- function(population, groups) {
  if (!is.numeric(population) || !all(is.finite(population)) ||
    any(population <= 0) || !length(population) %in% c(1L, groups)) {
    cli::cli_abort(paste(
      "`population` must be `NULL`, a single positive finite number, or a",
      "positive finite numeric vector with one value per group",
      "(length {groups})."
    ))
  }
  if (length(population) == 1L && groups > 1L) {
    cli::cli_warn(paste(
      "A single `population` value was supplied but there are {groups}",
      "groups; recycling it as each group's initial susceptible population.",
      "Supply a length-{groups} vector to set group-specific populations."
    ))
    population <- rep(population, groups)
  }
  as.numeric(population)
}

#' Add the LogNormal population prior to the population settings
#'
#' Internal helper for [.check_expectation_population()] that validates
#' `population_cv` and adds the LogNormal prior parameters for an estimated
#' initial susceptible population.
#'
#' @param out The population settings list under construction.
#' @param population The supplied (positive) length-`groups` population vector.
#' Each group is fitted independently from its own LogNormal prior whose median
#' equals that group's supplied value, sharing the CV-derived log sd.
#' @param population_cv The natural-scale coefficient of variation.
#'
#' @return `out` with `uncertain`, `prior_medianlog` (a length-`groups` vector)
#' and `prior_sdlog` set.
#'
#' @importFrom cli cli_abort
#' @noRd
.expectation_population_prior <- function(out, population, population_cv) {
  if (!is.numeric(population_cv) || length(population_cv) != 1 ||
    !is.finite(population_cv) || population_cv <= 0) {
    cli::cli_abort("`population_cv` must be a single positive finite number.")
  }
  out$uncertain <- 1L
  # Per-group LogNormal: median = population, natural-scale CV = population_cv.
  out$prior_sdlog <- sqrt(log1p(population_cv^2))
  out$prior_medianlog <- log(population)
  out
}

#' Assemble susceptible-depletion Stan data entries
#'
#' Internal helper for [enw_expectation()] that turns the validated population
#' settings (from [.check_expectation_population()]) into the Stan data entries
#' controlling the susceptible-depletion adjustment.
#'
#' @param pop A list returned by [.check_expectation_population()].
#'
#' @return A named list of Stan data entries (`pop_use`, `pop_uncertain`,
#' `pop_fixed`, `pop_floor`).
#'
#' @noRd
.expectation_population_data <- function(pop) {
  list(
    pop_use = pop$use,
    pop_uncertain = pop$uncertain,
    pop_fixed = pop$fixed,
    pop_floor = pop$floor
  )
}

#' Initial values for the parameters of an uncertain delay
#'
#' @param data The Stan data list.
#' @param priors Prior means and standard deviations from
#' `.enw_priors_as_init_list()`.
#' @param prefix Prefix of the delay in the Stan model, `"expr_gt"` or
#' `"expl_lrd"`.
#'
#' @return A named list of initial values, of length 0 for parameters that are
#' not estimated. These are parameters the distribution does not have, and
#' fixed parameters (which have a prior standard deviation of 0).
#' @noRd
.delay_inits <- function(data, priors, prefix) {
  dist <- data[[paste0(prefix, "_dist")]]
  init <- purrr::map(1:2, function(i) {
    prior <- priors[[paste0(prefix, "_par", i, "_p")]]
    if (!isTRUE(dist >= i) || prior[2] == 0) {
      return(numeric(0))
    }
    value <- rnorm(1, prior[1], prior[2] / 10)
    # All parameters except the meanlog of a lognormal have a lower bound of
    # 1e-3 in the Stan model. Values at the bound are rejected.
    if (i == 2 || dist != 2) {
      value <- max(value, prior[2] / 10, 1e-3 + 1e-6)
    }
    array(value)
  })
  names(init) <- paste0(prefix, "_par", 1:2)
  init
}

#' Sample initial values for the expectation model module
#'
#' Internal helper used as the `inits` component of [enw_expectation()]'s
#' output. Extracted to a top-level function (rather than a closure defined
#' inline) to keep [enw_expectation()] within the package's cyclomatic
#' complexity limit; it has no dependency on `enw_expectation()`'s other
#' local variables, taking only the assembled Stan `data` list and `priors`
#' table.
#'
#' @param data The Stan data list assembled by [enw_expectation()] (and the
#' other model modules combined with it).
#' @param priors A `data.table` of priors, as returned by
#' [enw_priors_as_data_list()] once converted, or passed through
#' [enw_priors_as_data_list()] internally.
#'
#' @return A zero-argument function that, when called, returns a list of
#' initial values for the expectation model's Stan parameters.
#'
#' @noRd
.expectation_inits <- function(data, priors) {
  priors <- .enw_priors_as_init_list(priors)
  fn <- function() {
    init <- list(
      expr_beta = numeric(0),
      expr_beta_sd = numeric(0),
      expr_lelatent_int = matrix(
        purrr::map2_dbl(
          as.vector(priors$expr_lelatent_int_p[1]),
          as.vector(priors$expr_lelatent_int_p[2]),
          function(x, y) {
            rnorm(1, x, y * 0.1)
          }
        ),
        nrow = data$expr_gt_n, ncol = data$g
      ),
      expr_r_int = numeric(0),
      expl_beta = numeric(0),
      expl_beta_sd = numeric(0)
    )
    if (data$expr_fncol > 0) {
      init$expr_beta <- array(rnorm(data$expr_fncol, 0, 0.01))
    }
    if (data$expr_rncol > 0) {
      init$expr_beta_sd <- array(abs(rnorm(
        data$expr_rncol, priors$expr_beta_sd_p[1],
        priors$expr_beta_sd_p[2] / 10
      )))
    }
    if (data$expr_fintercept > 0) {
      init$expr_r_int <- array(rnorm(
        1, priors$expr_r_int_p[1], priors$expr_r_int_p[2] * 0.1
      ))
    }
    init <- c(init, .delay_inits(data, priors, "expr_gt"))
    init <- c(init, .delay_inits(data, priors, "expl_lrd"))
    init <- c(init, .arima_inits(data, priors, "expr"))
    init <- c(init, .gp_inits(data, priors, "expr"))
    if (isTRUE(data$expr_pop_uncertain == 1)) {
      init$expr_pop_est <- array(.enw_rlnorm_init(
        data$g, as.vector(priors$expr_pop_p[1, ]),
        as.vector(priors$expr_pop_p[2, ])
      ))
    }
    if (data$expl_fncol > 0) {
      init$expl_beta <- array(rnorm(data$expl_fncol, 0, 0.01))
    }
    init <- c(init, .arima_inits(data, priors, "expl"))
    init <- c(init, .gp_inits(data, priors, "expl"))
    if (data$expl_rncol > 0) {
      init$expl_beta_sd <- array(abs(rnorm(
        data$expl_rncol, priors$expl_beta_sd_p[1],
        priors$expl_beta_sd_p[2] / 10
      )))
    }
    init
  }
  fn
}

#' Expectation model module
#'
#' @param r A formula (as implemented in [enw_formula()]) describing
#' the generative process used for expected incidence. This can use features
#' defined by reference date as defined in `metareference` as produced by
#' [enw_preprocess_data()]. By default this is set to use a daily random effect
#' by group. This parameterisation is highly flexible and may not be the
#' most appropriate choice when data is sparsely reported or reporting delays
#' are substantial. In these settings an alternative could be a group-specific
#' weekly random walk (specified as `rw(week, by = .group)`). Setting to
#' `~0` will produce an error as an expectation model is required. See
#' [enw_formula()] for details on formula syntax.
#'
#' @param generation_time A numeric vector that sums to 1 and defaults to 1.
#' Describes the weighting to apply to previous generations (i.e as part of a
#' renewal equation), with the first entry the weight of the previous day.
#' When set to 1 (the default) this corresponds to modelling
#' the daily growth rate. Alternatively a bounded `<dist_spec>` from the
#' `distspec` package (e.g. `distspec::Gamma(mean = 4, sd = 3, max = 15)`),
#' which is discretised to a daily probability mass function (PMF) using
#' [distspec::discretise()]. As the renewal equation has no weight for the
#' current day, the probability of a delay of zero days is dropped and the
#' PMF renormalised. The parameters of the distribution can themselves be
#' distributions, in which case they are estimated (see Details).
#'
#' @param observation A formula (as implemented in [enw_formula()]) describing
#' the modifiers used to adjust expected observations. This can use features
#' defined by reference date as defined in `metareference` as produced by
#' [enw_preprocess_data()]. By default no modifiers are used but a common choice
#' might be to adjust for the day of the week. Note that as the baseline is
#' no modification, an intercept is always used and is set to 0. Set to `~0`
#' to disable observation modifiers (internally converted to `~1` and flagged
#' as inactive). See [enw_formula()] for details on formula syntax.
#'
#' @param latent_reporting_delay A numeric vector that defaults to 1.
#' Describes the weighting to apply to past and current latent expected
#' observations (from most recent to least). This can be used both to convolve
#' based on some assumed reporting delay and to rescale observations (by
#' multiplying a probability mass function by some fraction) to account
#' ascertainment etc. A list of PMFs can be provided to allow for time-varying
#' PMFs, with one PMF (all of the same length) per modelled time point. This
#' is the length of the modelled time period plus the length of each PMF
#' minus one, as the period is extended to cover the delay. A bounded
#' `<dist_spec>` from
#' the `distspec` package (e.g. `distspec::LogNormal(mean = 5, sd = 2,
#' max = 15)`) can be used in place of a PMF (including within a list) and
#' is discretised using [distspec::discretise()] with the first entry the
#' probability of a delay of zero days. The parameters of a single
#' `<dist_spec>` can themselves be distributions, in which case they are
#' estimated (see Details).
#'
#' @param population Optional initial susceptible population for the
#' susceptible-depletion adjustment of the renewal process. Defaults to `NULL`
#' (no adjustment). When supplied, transmission is scaled by the remaining
#' susceptible fraction so \code{Rt} bends down as the pool depletes. A single
#' value is recycled across groups (with a warning) or a length-`groups` vector
#' sets per-group values; groups are independent well-mixed populations. Only
#' used on the renewal path (\code{length(generation_time) > 1}). Adapted from
#' \code{EpiNow2::rt_opts(pop = ...)}.
#'
#' @param population_floor Numeric, defaulting to 1. Minimum susceptible
#' population used as a numerical-stability floor on the transmission-rate
#' denominator. Ignored when `population` is `NULL`.
#'
#' @param population_uncertain Logical, defaulting to `FALSE`. If `TRUE`, the
#' population is estimated, fitted independently per group from a per-group
#' LogNormal prior with median equal to that group's `population` value and
#' coefficient of variation `population_cv`. Ignored when `population` is
#' `NULL`.
#'
#' @param population_cv Numeric, defaulting to 0.1. Coefficient of variation of
#' the LogNormal population prior when `population_uncertain` is `TRUE`.
#'
#' @param ... Additional parameters passed to [enw_add_metaobs_features()]. The
#' same arguments as passed to `enw_preprocess_data()` should be used here.
#'
#' @details
#' # Uncertain delays
#'
#' A `generation_time` or `latent_reporting_delay` with parameters that are
#' distributions, such as `distspec::LogNormal(meanlog = distspec::Normal(1.6,
#' 0.05), sdlog = distspec::Normal(0.4, 0.05), max = 15)`, is estimated.
#' The parameter distributions are the priors, and the PMF is discretised in
#' the model for each posterior sample in the same way as a fixed distribution.
#'
#' [distspec::LogNormal()], [distspec::Gamma()], and [distspec::Exponential()]
#' are supported and must be bounded by a whole number `max`.
#' The model estimates the natural parameters (`meanlog` and `sdlog`, `shape`
#' and `rate`, or `rate`), so distributions should be given for these.
#' If they are given for other parameters, such as the mean and standard
#' deviation, `distspec` approximates the natural parameters with a warning.
#' The prior for `meanlog` must be a [distspec::Normal()]. The other parameters
#' are positive (with a lower bound of 0.001) and can also have
#' [distspec::LogNormal()], [distspec::Gamma()], or [distspec::Exponential()]
#' priors. A parameter given as a positive number is held fixed. A negative
#' `meanlog` cannot be fixed when `sdlog` is a distribution.
#'
#' The parameters are named `expr_gt_par1` and `expr_gt_par2` for the
#' generation time, and `expl_lrd_par1` and `expl_lrd_par2` for the latent
#' reporting delay, in the order above. Their priors can be replaced as for
#' any other prior (see [enw_replace_priors()]). The generation time is only
#' weakly identified by incidence data so usually needs informative priors.
#'
#' @inherit enw_report return
#' @inheritParams enw_obs
#' @family modelmodules
#' @importFrom purrr map2_dbl
#' @importFrom cli cli_abort
#' @export
#' @examples
#' enw_expectation(data = enw_example("preprocessed"))
#'
#' # A renewal process with a generation time defined using distspec
#' enw_expectation(
#'   r = ~ 1 + rw(week),
#'   generation_time = distspec::Gamma(mean = 4, sd = 3, max = 15),
#'   data = enw_example("preprocessed")
#' )
#'
#' # A renewal process with an uncertain generation time
#' enw_expectation(
#'   r = ~ 1 + rw(week),
#'   generation_time = distspec::LogNormal(
#'     meanlog = distspec::Normal(1.6, 0.05),
#'     sdlog = distspec::Normal(0.4, 0.05), max = 15
#'   ),
#'   data = enw_example("preprocessed")
#' )
enw_expectation <- function(r = ~ 0 + (1 | day:.group), generation_time = 1,
                            observation = ~1, latent_reporting_delay = 1,
                            population = NULL,
                            population_floor = 1,
                            population_uncertain = FALSE,
                            population_cv = 0.1,
                            data, ...) {
  if (as_string_formula(r) == "~0") {
    cli::cli_abort("An expectation model formula for r must be specified")
  }
  if (as_string_formula(observation) == "~0") {
    observation <- ~1
  }
  # Fixed PMFs are used as supplied. Uncertain delays are discretised in the
  # Stan model, so carry a placeholder PMF of the right length here.
  gt <- .expectation_delay_spec(
    generation_time, "generation_time", drop_zero = TRUE
  )
  lrd <- .expectation_delay_spec(
    latent_reporting_delay, "latent_reporting_delay"
  )
  if (abs(sum(gt$pmf) - 1) > 1e-3) {
    cli::cli_abort("The generation time must sum to 1")
  }
  pop <- .check_expectation_population(
    population, population_floor, population_uncertain,
    population_cv, gt$pmf, data$groups[[1]]
  )

  # Set up growth rate features
  r_features <- data$metareference[[1]]
  if (lrd$n > 1) {
    r_features <- enw_extend_date(
      r_features,
      days = lrd$n - 1, direction = "start"
    )
    suppressWarnings(enw_add_metaobs_features(r_features, ...))
  }
  r_features <- r_features[
    date >= (min(date) + gt$n)
  ]

  # Growth rate indicator variables & generation time terms
  r_list <- list(
    r_seed = gt$n,
    gt_n = gt$n,
    lrgt = log(rev(gt$pmf)),
    gt_dist = gt$dist,
    t = nrow(r_features) / data$groups[[1]],
    obs = 0
  )

  r_list$g <- cumsum(
    rep(r_list$t, data$groups[[1]])
  ) - r_list$t
  r_list$ft <- r_list$t + r_list$r_seed

  # Susceptible-depletion (population) adjustment data.
  r_list <- c(r_list, .expectation_population_data(pop))

  # Initial prior for seeding observations, scaled by the latent reporting
  # delay (the first PMF applies to the seeding period when time-varying)
  latest_matrix <- latest_obs_as_matrix(data$latest[[1]])
  seed_obs <- (latest_matrix[1, ] + 1) * lrd$total[1]
  seed_obs <- purrr::map(seed_obs, ~ rep(log(.), r_list$gt_n))
  seed_obs <- round(unlist(seed_obs), 1)

  # Growth rate model formula
  r_form <- enw_formula(r, r_features, sparse = FALSE)
  check_design_matrix_sparsity(r_form$fixed$design, name = "r")

  r_data <- enw_formula_as_data_list(
    r_form,
    prefix = "expr", drop_intercept = TRUE
  )

  # Observation indicator variables
  obs_list <- list(
    lrd_n = lrd$n,
    lrd = convolution_matrix(lrd$pmf, r_list$ft, include_partial = FALSE),
    lrd_dist = lrd$dist,
    # For an uncertain delay the CSR weights are rebuilt in the Stan model.
    # This maps each nonzero to the PMF entry that supplies its value.
    lrd_w_idx = if (lrd$dist == 0) {
      array(1L)
    } else {
      .conv_pmf_index_map(lrd$n, r_list$ft)
    }
  )
  obs_list$lrd_w_n <- length(obs_list$lrd_w_idx)

  obs_list$obs <- as.numeric(
    any(lrd$total != 1) || obs_list$lrd_n != 1 ||
      as_string_formula(observation) != "~1"
  )
  # Observation formula
  obs_form <- enw_formula(observation, data$metareference[[1]], sparse = FALSE)
  check_design_matrix_sparsity(
    obs_form$fixed$design,
    name = "observation"
  )

  obs_data <- enw_formula_as_data_list(
    obs_form,
    prefix = "expl", drop_intercept = TRUE
  )

  out <- list()
  out$formula$r <- r_form$formula
  out$formula$observation <- obs_form$formula
  out$data_raw$r <- r_features
  out$data_raw$observation <- data$metareference[[1]]

  names(r_list) <- paste0("expr_", names(r_list))
  names(obs_list) <- paste0("expl_", names(obs_list))
  out$data <- c(r_list, r_data, obs_list, obs_data)

  # Per-group LogNormal prior (log scale) on the initial susceptible
  # population. This is always supplied as data (so `expr_pop_p` exists in the
  # Stan data, one column per group) but is only used when the population is
  # estimated (`pop$uncertain == 1`). When the population is fixed or absent a
  # placeholder prior is used for every group.
  groups <- data$groups[[1]]
  pop_medianlog <- rlang::`%||%`(pop$prior_medianlog, rep(0, groups))
  if (length(pop_medianlog) == 1L) {
    pop_medianlog <- rep(pop_medianlog, groups)
  }
  pop_sdlog <- rlang::`%||%`(pop$prior_sdlog, 1)

  out$priors <- .enw_prior_table(
    variable = c(
      "expr_r_int", "expr_beta_sd",
      rep("expr_lelatent_int", length(seed_obs)),
      "expr_arima_sigma", "expr_arima_pacf",
      "expr_gp_rho", "expr_gp_alpha",
      "expr_gt_par1", "expr_gt_par2",
      rep("expr_pop", groups),
      "expl_beta_sd",
      "expl_arima_sigma", "expl_arima_pacf",
      "expl_gp_rho", "expl_gp_alpha",
      "expl_lrd_par1", "expl_lrd_par2"
    ),
    dimension = c(
      1, 1, seq_along(seed_obs), 1, 1, 1, 1, 1, 1, seq_len(groups),
      1, 1, 1, 1, 1, 1, 1
    ),
    description = c(
      "Intercept of the log growth rate",
      "Standard deviation of scaled pooled log growth rate effects",
      rep(
        paste0(
          "Intercept for initial log observations ",
          "(ordered by group and then time)"
        ),
        length(seed_obs)
      ),
      "Standard deviation of the ARIMA latent residual on log growth rate",
      .arima_pacf_prior_description("log growth rate"),
      .gp_rho_prior_description("log growth rate"),
      .gp_alpha_prior_description("log growth rate"),
      gt$description,
      rep(
        paste(
          "Initial susceptible population (per group) for the",
          "susceptible-depletion adjustment (LogNormal, log scale; only used",
          "when estimated)"
        ),
        groups
      ),
      "Standard deviation of scaled pooled log growth rate effects",
      paste(
        "Standard deviation of the ARIMA latent residual on log",
        "latent-to-obs proportion"
      ),
      .arima_pacf_prior_description("log latent-to-obs proportion"),
      .gp_rho_prior_description("log latent-to-obs proportion"),
      .gp_alpha_prior_description("log latent-to-obs proportion"),
      lrd$description
    ),
    distribution = c(
      "Normal", "Zero truncated normal", rep("Normal", length(seed_obs)),
      "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal",
      gt$distribution,
      rep("Log normal", groups),
      "Zero truncated normal",
      "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal",
      lrd$distribution
    ),
    prior = c(
      list(
        distspec::Normal(mean = 0, sd = 0.2),
        .beta_sd_prior()
      ),
      purrr::map(seed_obs, ~ distspec::Normal(mean = ., sd = 1)),
      list(
        .arima_sigma_prior(),
        .arima_pacf_prior(),
        .gp_rho_prior(),
        .gp_alpha_prior()
      ),
      gt$prior,
      purrr::map(
        pop_medianlog,
        function(medianlog) {
          distspec::LogNormal(meanlog = medianlog, sdlog = pop_sdlog)
        }
      ),
      list(
        .beta_sd_prior(),
        .arima_sigma_prior(),
        .arima_pacf_prior(),
        .gp_rho_prior(),
        .gp_alpha_prior()
      ),
      lrd$prior
    )
  )
  out$inits <- .expectation_inits
  out
}

#' Missing reference data model module
#'
#' @param formula A formula (as implemented in [enw_formula()]) describing
#' the missing data proportion on the logit scale by reference date. This can
#' use features defined by reference date as defined in `metareference` as
#' produced by [enw_preprocess_data()]. Set to `~0` to disable the missing
#' data model when no missingness is present (the model is not estimated in
#' this case). When a model is specified, an intercept is always required.
#' See [enw_formula()] for details on formula syntax.
#'
#' @inherit enw_reference return
#' @inheritParams enw_obs
#' @inheritParams enw_formula
#' @family modelmodules
#' @importFrom data.table setorderv dcast
#' @importFrom purrr map
#' @importFrom cli cli_abort cli_warn
#' @export
#' @examples
#' # Missingness model with a fixed intercept only
#' enw_missing(data = enw_example("preprocessed"))
#'
#' # No missingness model specified
#' enw_missing(~0, data = enw_example("preprocessed"))
enw_missing <- function(formula = ~1, data) {
  if (nrow(data$missing_reference[[1]]) == 0 &&
    as_string_formula(formula) != "~0") {
    cli::cli_abort(
      paste0(
        "A missingness model has been specified, but no observations ",
        "with missing reference date are in the preprocessed data."
      )
    )
  }

  if (as_string_formula(formula) == "~0") {
    # empty data list required by stan
    data_list <- enw_formula_as_data_list(
      prefix = "miss", drop_intercept = FALSE
    )
    data_list$missing_reference <- numeric(0)
    data_list$obs_by_report <- numeric(0)
    data_list$miss_st <- numeric(0)
    data_list$miss_cst <- numeric(0)
    data_list$model_miss <- 0
    data_list$miss_obs <- 0
  } else {
    # Make formula for effects
    form <- enw_formula(formula, data$metareference[[1]], sparse = FALSE)
    check_design_matrix_sparsity(
      form$fixed$design,
      name = "missing"
    )
    data_list <- enw_formula_as_data_list(
      form,
      prefix = "miss",
      drop_intercept = TRUE
    )

    # Get report dates that cover all reference dates up to the max delay
    rep_w_complete_ref <- enw_reps_with_complete_refs(
      data$new_confirm[[1]],
      max_delay = data$max_delay,
      by = ".group"
    )

    # Get the indexes for when grouped observations start and end
    miss_lookup <- coerce_dt(rep_w_complete_ref)
    data_list$miss_st <- miss_lookup[, n := seq_len(.N), by = ".group"]
    data_list$miss_st <- data_list$miss_st[, .(n = max(n)), by = ".group"]$n
    data_list$miss_cst <- miss_lookup[, n := seq_len(.N)]
    data_list$miss_cst <- data_list$miss_cst[, .(n = max(n)), by = ".group"]$n

    # Get (and order) reported cases with a missing reference date
    missing_reference <- coerce_dt(data$missing_reference[[1]])
    data.table::setkeyv(missing_reference, c(".group", "report_date"))
    data_list$missing_reference <- coerce_dt(missing_reference)[
      rep_w_complete_ref,
      on = c("report_date", ".group")
    ][, confirm]

    # Build a look up between reports and reference dates
    reference_by_report <- enw_reference_by_report(
      missing_reference,
      reps_with_complete_refs = rep_w_complete_ref,
      metareference = data$metareference[[1]],
      max_delay = data$max_delay
    )
    data_list$obs_by_report <- as.matrix(reference_by_report[, -1])

    # Add indicator and length/shape variables
    data_list$model_miss <- 1
    data_list$miss_obs <- length(data_list$missing_reference)
  }

  out <- list()
  out$formula <- as_string_formula(formula)
  out$data <- data_list
  # Define default priors
  out$priors <- .enw_prior_table(
    variable = c(
      "miss_int", "miss_beta_sd", "miss_arima_sigma", "miss_arima_pacf",
      "miss_gp_rho", "miss_gp_alpha"
    ),
    description = c(
      paste(
        "Intercept on the logit scale for the proportion missing",
        "reference dates"
      ),
      paste(
        "Standard deviation of scaled pooled logit missing reference",
        "date effects"
      ),
      paste(
        "Standard deviation of the ARIMA latent residual on",
        "missing-reference logit proportion"
      ),
      .arima_pacf_prior_description("missing-reference logit proportion"),
      .gp_rho_prior_description("missing-reference logit proportion"),
      .gp_alpha_prior_description("missing-reference logit proportion")
    ),
    distribution = c(
      "Normal", "Zero truncated normal", "Zero truncated normal", "Uniform",
      "Log normal", "Zero truncated normal"
    ),
    prior = list(
      distspec::Normal(mean = 0, sd = 1),
      .beta_sd_prior(),
      .arima_sigma_prior(),
      .arima_pacf_prior(),
      .gp_rho_prior(),
      .gp_alpha_prior()
    )
  )
  # Define a function for sampling from the priors and data
  out$inits <- function(data, priors) {
    priors <- .enw_priors_as_init_list(priors)
    fn <- function() {
      init <- list(
        miss_int = numeric(0),
        miss_beta = numeric(0),
        miss_beta_sd = numeric(0)
      )
      if (data$model_miss) {
        init$miss_int <- array(
          rnorm(1, priors$miss_int_p[1], priors$miss_int_p[2])
        )
        if (data$miss_fncol > 0) {
          init$miss_beta <- array(rnorm(data$miss_fncol, 0, 0.01))
        }
        if (data$miss_rncol > 0) {
          init$miss_beta_sd <- array(abs(rnorm(
            data$miss_rncol, priors$miss_beta_sd_p[1],
            priors$miss_beta_sd_p[2] / 10
          )))
        }
      }
      init <- c(init, .arima_inits(data, priors, "miss"))
      init <- c(init, .gp_inits(data, priors, "miss"))
      init
    }
    fn
  }
  out
}

#' Setup observation model and data
#'
#' @param family Character string, the observation model to use in the
#' likelihood; enforced by [base::match.arg()]. By default this is a
#' negative binomial with a quadratic mean-variance
#' relationship ("negbin"). Negative binomial with a linear
#' mean-variance relationship ("negbin1d") and Poisson ("poisson") are
#' also available. This is ignored when `delay_only = TRUE`, in which case the
#' delay-only multinomial likelihood is used regardless of `family`; supplying
#' a `family` alongside `delay_only = TRUE` emits a warning.
#'
#' @param observation_indicator A character string, the name of the column in
#' the data that indicates whether an observation is observed or not (using a
#' logical variable) and therefore whether or not it should be used in the
#' likelihood. This variable should be present in the data input to
#' [enw_preprocess_data()]. It can be generated using `flag_observation` in
#' [enw_complete_dates()] or it can be created directly using
#' [enw_flag_observed_observations()]. If either of these approaches are used
#' then the variable will be name `.observed`. Default is `NULL`.
#'
#' @param delay_only Logical, defaults to `FALSE`. If `TRUE`, fit only the
#' reporting-delay distribution conditional on the known per-reference-date
#' totals, treating those totals as fixed truth. The latent process and
#' per-cell observation model are replaced by a (truncated) multinomial over
#' the reported cells of each reference date, so `family` is ignored. With
#' final retrospective totals
#' this is the plain multinomial; with running totals observed up to some
#' horizon the renormalisation over the observed delay range gives the
#' truncated multinomial. An `observation_indicator` is supported and
#' renormalises over all delays up to the observation cutoff. Because the
#' known totals override the expected observations, the latent process is
#' inert; [epinowcast()] therefore minimises the expectation automatically, so
#' a delay-only fit is just `epinowcast(data, obs = enw_obs(delay_only = TRUE,
#' data = data))` with no separate expectation module to configure. This mode
#' estimates delays and does not nowcast (refit with the full model for a
#' nowcast). Not compatible with the missing reference model. See the delay
#' estimation vignette for a worked example.
#' Based on the conditional delay likelihood of Kalbfleisch and Lawless
#' (\doi{10.1080/01621459.1989.10478780}) and Höhle and an der Heiden
#' (\doi{10.1111/biom.12194}).
#'
#' @param data Output from [enw_preprocess_data()].
#'
#' @return A list as required by stan.
#' @family modelmodules
#' @export
#' @examples
#' enw_obs(data = enw_example("preprocessed"))
#' # Delay-only model conditional on known totals
#' enw_obs(delay_only = TRUE, data = enw_example("preprocessed"))
enw_obs <- function(family = c("negbin", "negbin1d", "poisson"),
                    observation_indicator = NULL, delay_only = FALSE, data) {
  family_supplied <- !missing(family)
  family <- match.arg(family)

  # The delay-only likelihood is a (truncated) multinomial and does not use a
  # per-cell observation family. Warn if a family was supplied alongside it and
  # then ignore it.
  if (delay_only) {
    if (family_supplied) {
      cli::cli_warn(
        c(
          paste(
            "{.arg family} is ignored when {.code delay_only = TRUE}."
          ),
          i = paste(
            "The delay-only model uses a multinomial likelihood, so the",
            "observation family is not used."
          )
        )
      )
    }
    family <- "poisson"
  }

  # copy new confirm for processing
  new_confirm <- coerce_dt(
    data$new_confirm[[1]],
    required_cols = c(
      "reference_date", "delay", "confirm", observation_indicator
    )
  )
  data.table::setkeyv(new_confirm, c(".group", "reference_date", "delay"))
  check_observation_indicator(new_confirm, observation_indicator)

  # filter out observations beyond the maximum observation
  new_confirm <- add_max_observed_delay(new_confirm, observation_indicator)
  filt_new_confirm <- new_confirm[delay <= max_obs_delay]

  # Add a look up for observations
  filt_new_confirm[, lookup := seq_len(.N)]

  # Filter out missing observations
  if (!is.null(observation_indicator)) {
    filt_new_confirm <- filt_new_confirm[(get(observation_indicator))]
  }

  # Format indexing and observed data
  # See stan code for docs on what all of these are
  proc_data <- list(
    n = nrow(filt_new_confirm),
    t = data$time[[1]],
    s = data$snapshots[[1]],
    g = data$groups[[1]],
    groups = 1:data$groups[[1]]
  )

  # Add in incidence observation metadata
  proc_data <- c(
    proc_data,
    extract_obs_metadata(
      new_confirm,
      observation_indicator = observation_indicator
    )
  )

  # Add in maximum delay indexes
  proc_data <- c(
    proc_data,
    list(
      dmax = data$max_delay,
      sdmax = rep(data$max_delay, data$snapshots[[1]]),
      csdmax = cumsum(rep(data$max_delay, data$snapshots[[1]])),
      obs = as.matrix(data$reporting_triangle[[1]][, -(1:2)])
    )
  )

  # Add in observations in flat format without missing observations
  proc_data$flat_obs <- filt_new_confirm$new_confirm

  # Add link between flat observations and complete ones
  proc_data$flat_obs_lookup <- filt_new_confirm$lookup

  # How do observations relate to where we are in the data
  # Add matrix of latest observed data
  proc_data$latest_obs <- latest_obs_as_matrix(data$latest[[1]])

  # Add a switch for the observation model
  proc_data$model_obs <- data.table::fcase(
    family == "poisson", 0,
    family == "negbin", 1,
    family == "negbin1d", 2
  )

  # Delay-only model: fit the delay distribution conditional on the known
  # totals (supplied as log totals by reference date, and as integer totals
  # by snapshot for the residual category) via a multinomial.
  proc_data$model_delay_only <- as.integer(delay_only)
  proc_data$dlo_ltotal <- delay_only_ltotal(data, delay_only)
  proc_data$dlo_total <- delay_only_total(data, delay_only)

  out <- list()
  out$family <- family
  out$data <- proc_data
  out$priors <- .enw_prior_table(
    variable = "sqrt_phi",
    description = "One over the square root of the reporting overdispersion",
    distribution = "Zero truncated normal",
    prior = list(distspec::Normal(mean = 0, sd = 0.5))
  )
  out$inits <- function(data, priors) {
    priors <- .enw_priors_as_init_list(priors)
    fn <- function() {
      init <- list(
        sqrt_phi = numeric(0),
        phi = numeric(0)
      )
      if (data$model_obs > 0) {
        init$sqrt_phi <- array(
          abs(rnorm(1, priors$sqrt_phi_p[1], priors$sqrt_phi_p[2] / 10))
        )
        init$phi <- 1 / (init$sqrt_phi^2)
      }
      init
    }
    fn
  }
  out
}

#' Format model fitting options for use with stan
#'
#' @param sampler A function that creates an object that be used to extract
#' posterior samples from the specified model. By default this is [enw_sample()]
#' which makes use of [cmdstanr::sample()].
#'
#' @param nowcast Logical, defaults to `TRUE`. Should a nowcast be made using
#' posterior predictions of the unobserved future reported notifications.
#'
#' @param pp Logical, defaults to `FALSE`. Should posterior predictions be made
#' for observed data. Useful for evaluating the performance of the model.
#'
#' @param likelihood Logical, defaults to `TRUE`. Should the likelihood be
#' included in the model
#'
#' @param likelihood_aggregation Character string, aggregation over which
#' stratify the likelihood when `threads_per_chain` is greater than 1; enforced
#' by [base::match.arg()]. Currently supported options:
#'  * "snapshots" which aggregates over report dates and groups (i.e the lowest
#' level that observations are reported at),
#'  * "groups" which aggregates across user defined groups.
#'
#' Note that some model modules override this setting depending on model
#' requirements. For example, the [enw_missing()] module model forces
#' "groups" option. Generally, Users should typically want the default
#' "snapshots" aggregation.
#'
#' @param threads_per_chain Integer, defaults to `1`. The number of threads to
#' use within each MCMC chain. If this is greater than `1` then components of
#' the likelihood will be calculated in parallel within each chain.
#'
#' @param debug Logical, defaults to `FALSE`. Should within model debug
#' information be returned.
#'
#' @param output_loglik Logical, defaults to `FALSE`. Should the
#' log-likelihood be output. Disabling this will speed up fitting
#' if evaluating the model fit is not required.
#'
#' @param sparse_design Logical, defaults to `FALSE`. Should a sparse design
#' matrices be used for all design matrices. This reduces memory requirements
#' and may reduce computation time when fitting models with very sparse
#' design matrices (90% or more zeros).
#'
#' @param ... Additional arguments to pass to the fitting function being used
#' by [epinowcast()]. By default this will be [enw_sample()] and so `cmdstanr`
#' options should be used.
#'
#' @return A list containing the specified sampler function, data as a list
#' specifying the fitting options to use, and additional arguments to pass
#' to the sampler function when it is called.
#'
#' @importFrom data.table fcase
#' @family modelmodules
#' @export
#' @examples
#' # Default options along with settings to pass to enw_sample
#' enw_fit_opts(iter_sampling = 1000, iter_warmup = 1000)
enw_fit_opts <- function(sampler = epinowcast::enw_sample,
                         nowcast = TRUE, pp = FALSE, likelihood = TRUE,
                         likelihood_aggregation = c("snapshots", "groups"),
                         threads_per_chain = 1L,
                         debug = FALSE, output_loglik = FALSE,
                         sparse_design = FALSE, ...) {
  if (pp) {
    nowcast <- TRUE
  }
  likelihood_aggregation <- match.arg(likelihood_aggregation)
  likelihood_aggregation <- fcase(
    likelihood_aggregation == "snapshots", 0,
    likelihood_aggregation == "groups", 1
  )

  out <- list(sampler = sampler)
  out$data <- list(
    debug = as.numeric(debug),
    likelihood = as.numeric(likelihood),
    likelihood_aggregation = likelihood_aggregation,
    parallelise_likelihood = as.integer(threads_per_chain > 1),
    pp = as.numeric(pp),
    cast = as.numeric(nowcast),
    ologlik = as.numeric(output_loglik),
    sparse_design = as.integer(sparse_design)
  )
  out$args <- list(threads_per_chain = threads_per_chain, ...)
  out
}
