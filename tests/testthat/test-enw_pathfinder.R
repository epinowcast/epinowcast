test_that("enw_pathfinder() uses the thread argument of the model method", {
  new <- list(pathfinder = function(data, init, threads = NULL,
                                    num_threads = NULL) {
    list(threads = threads, num_threads = num_threads)
  })
  old <- list(pathfinder = function(data, init, num_threads = NULL) {
    list(num_threads = num_threads)
  })
  fit <- function(model) {
    enw_pathfinder(
      list(),
      model = model, diagnostics = FALSE, threads_per_chain = 2
    )$fit[[1]]
  }
  expect_identical(fit(new), list(threads = 2, num_threads = NULL))
  expect_identical(fit(old), list(num_threads = 2))
})
