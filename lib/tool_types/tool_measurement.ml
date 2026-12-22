type disposition = Completed | Deferred | Failed
type percentile = Tool_rank_laws.percentile = P50 | P90 | P95 | P99

let disposition = function
  | Tool_result.Completed _ -> Completed
  | Tool_result.Deferred _ -> Deferred
  | Tool_result.Failed _ -> Failed

let disposition_of_string raw =
  Result.map disposition (Tool_result.unit_disposition_of_string raw)

let valid_duration value = Float.is_finite value && value >= 0.

let rank percentile ~count = Tool_rank_laws.rank percentile count
