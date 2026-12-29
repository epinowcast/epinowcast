/**
 * Primary event censored discretisation wrapper for epinowcast
 *
 * Wraps the vendored primarycensored Stan functions (see primarycensored.stan)
 * to discretise a parametric reference date delay distribution. This accounts
 * for double interval censoring: a uniform primary event window convolved with
 * a secondary reporting interval, with right truncation at the maximum delay.
 *
 * @ingroup pmf_handlers
 */

/**
 * Translate an epinowcast distribution id to a primarycensored dist_id
 *
 * epinowcast uses model_refp ids (1: exponential, 2: lognormal, 3: gamma)
 * which differ from primarycensored's pcd_stan_dist_id() convention
 * (1: lognormal, 2: gamma, 3: weibull, 4: exponential). This function maps the
 * supported epinowcast ids onto the primarycensored ids.
 *
 * @param dist epinowcast model_refp distribution id.
 *
 * @return The corresponding primarycensored dist_id.
 *
 * @note The exponential (epinowcast id 1) is routed through the
 * primarycensored gamma id (2) as a Gamma(shape = 1) special case, which uses
 * the analytical gamma-uniform solution rather than the slower per-delay
 * integration of primarycensored's standalone exponential id (4).
 *
 * @note The log-logistic distribution is unsupported pending primarycensored
 * support (see https://github.com/epinowcast/primarycensored/issues/321); any
 * other id is rejected.
 */
int enw_to_pcens_dist_id(int dist) {
  if (dist == 1) return 2;  // exponential -> primarycensored gamma (shape 1)
  if (dist == 2) return 1;  // lognormal   -> primarycensored lognormal
  if (dist == 3) return 2;  // gamma       -> primarycensored gamma
  reject(
    "The primarycensored discretisation does not support distribution id ",
    dist, ". Supported distributions are exponential, lognormal and gamma."
  );
}

/**
 * Translate epinowcast (mu, sigma) parameters to primarycensored parameters
 *
 * epinowcast parameterises its parametric reference delay distributions on a
 * transformed scale (e.g. log rate for the exponential, log shape for the
 * gamma). The vendored primarycensored functions expect the native Stan
 * parameterisation. This function performs the translation.
 *
 * @param mu Location parameter on the epinowcast transformed scale.
 *
 * @param sigma Scale parameter on the epinowcast transformed scale.
 *
 * @param dist epinowcast model_refp distribution id.
 *
 * @return A length two array of native primarycensored distribution
 * parameters.
 */
array[] real enw_to_pcens_params(real mu, real sigma, int dist) {
  array[2] real params;
  if (dist == 1) {
    // Exponential: epinowcast uses exp(-mu) as the rate. Routed through the
    // gamma path as Gamma(shape = 1, rate = exp(-mu)), which is identical to
    // Exponential(rate = exp(-mu)) but hits the analytical gamma-uniform
    // solution.
    params[1] = 1;
    params[2] = exp(-mu);
  } else if (dist == 2) {
    // Lognormal: shared (meanlog, sdlog) parameterisation.
    params[1] = mu;
    params[2] = sigma;
  } else if (dist == 3) {
    // Gamma: epinowcast uses exp(mu) as the shape with sigma as the rate;
    // primarycensored gamma takes (shape, rate).
    params[1] = exp(mu);
    params[2] = sigma;
  } else {
    reject("Unsupported distribution id for primarycensored params: ", dist);
  }
  return params;
}

/**
 * Difference a log CDF into a log PMF
 *
 * Computes log((F(d) - F(d - 1)) / F(u)) for each delay. When the delay is
 * short relative to the maximum delay the CDF reaches 1 before the last delay.
 * Rounding then makes F(d) - F(d - 1) zero or negative, so log_diff_exp()
 * returns -inf or NaN and has a non-finite gradient. Where the CDF is flat a
 * floor of 1e-12 * F(d - 1) is therefore added to the difference. This is
 * above the rounding error in the CDF and too small to change the
 * distribution. All other delays use log_diff_exp() unchanged.
 *
 * @param lcdf Vector of log CDF values at delays 1:u.
 *
 * @param u Number of discrete delays (length of lcdf).
 *
 * @return Vector of log probabilities for delays 0:(u - 1), truncated at u.
 * Every delay after the first with non-zero probability is finite.
 */
vector lcdf_to_lprob(vector lcdf, int u) {
  vector[u] lprob;
  lprob[1] = lcdf[1];
  for (d in 2:u) {
    real increase = lcdf[d] - lcdf[d - 1];
    if (is_inf(lcdf[d - 1]) || increase > 1e-4) {
      lprob[d] = log_diff_exp(lcdf[d], lcdf[d - 1]);
    } else {
      lprob[d] = lcdf[d - 1] + log(fmax(expm1(increase), 0) + 1e-12);
    }
  }
  return lprob - lcdf[u];
}

/**
 * Convert a proper discretised log PMF to logit hazards
 *
 * Computes logit hazards from a non-overlapping discretised log PMF (such as
 * the one returned by lcdf_to_lprob()). With p_d the probability of delay d
 * and h_d = p_d / sum_{i >= d} p_i the discrete survival hazard, the logit
 * hazard is log(p_d) - log(sum_{i > d} p_i). Summing the remaining
 * probability, rather than subtracting from 1, keeps the tail accurate.
 *
 * @param lprob Vector of log probabilities, one per discrete delay 0:(u - 1).
 * These must sum to 1 and the last must be finite.
 *
 * @param u Number of discrete delays (length of lprob).
 *
 * @return Vector of logit hazards.
 *
 * @note The final hazard is fixed to 1 (logit hazard +inf) so that all
 * remaining probability mass is reported at the maximum delay.
 */
vector lprob_to_logit_hazard(vector lprob, int u) {
  vector[u] lhaz;
  real remaining = 0;
  lhaz[u] = positive_infinity();
  for (i in 1:(u - 1)) {
    int d = u - i;
    remaining += exp(lprob[d + 1]);
    lhaz[d] = lprob[d] - log(remaining);
  }
  return lhaz;
}

/**
 * Discretise a parametric delay distribution using primary event censoring
 *
 * Computes the log probability mass function of a double interval censored
 * delay distribution using the vendored primarycensored Stan functions and,
 * optionally, converts it to logit hazards.
 *
 * @param mu Location parameter of the parametric distribution (epinowcast
 * transformed scale).
 *
 * @param sigma Scale parameter of the parametric distribution (epinowcast
 * transformed scale).
 *
 * @param dmax Maximum possible delay. The distribution is discretised over
 * delays 0 to (dmax - 1) and normalised over that range.
 *
 * @param dist epinowcast model_refp distribution id (1: exponential,
 * 2: lognormal, 3: gamma).
 *
 * @param ref_as_p Flag indicating whether to return log probabilities directly
 * (1) or to convert to logit hazards (0).
 *
 * @return A vector of logit hazards or log probabilities of the discretised
 * distribution, representing discrete delays from 0 to (dmax - 1).
 *
 * @note Uses a uniform primary event window of width 1 and assumes an integer
 * secondary censoring window of width 1, matching epinowcast's daily
 * discretisation. Right truncation is applied at dmax by lcdf_to_lprob().
 */
vector discretised_pcens_logit_hazard(real mu, real sigma, int dmax, int dist,
                                      int ref_as_p) {
  int pcens_dist = enw_to_pcens_dist_id(dist);
  // All supported distributions (exponential routed via gamma, lognormal,
  // gamma) take two parameters under the primarycensored convention.
  array[2] real params = enw_to_pcens_params(mu, sigma, dist);
  array[0] real primary_params;
  vector[dmax] lprob = lcdf_to_lprob(
    primarycensored_lcdf_vectorized(
      1, dmax, pcens_dist, params, 1.0, 1, primary_params
    ),
    dmax
  );
  if (ref_as_p == 1) {
    return lprob;
  }
  return lprob_to_logit_hazard(lprob, dmax);
}
