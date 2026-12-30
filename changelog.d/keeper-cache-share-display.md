### Fixed

- Usage and the terminal distinguish a partial cache hit such as 99.74%
  from a complete hit, even when a share is within 0.01% of an endpoint.
  Invalid pairs are excluded before combining samples.
- The terminal reads the daily figure and hourly cache chart from one
  24-hour snapshot. A short or missing series no longer supplies the day.
- An empty model trend no longer hides the operator's separately reported
  runtime usage for the day.
