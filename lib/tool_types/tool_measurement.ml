type disposition = Completed | Deferred | Failed
type percentile = P50 | P95 | P99

let disposition = function
  | Tool_result.Completed _ -> Completed
  | Tool_result.Deferred _ -> Deferred
  | Tool_result.Failed _ -> Failed

let disposition_of_string raw =
  Result.map disposition (Tool_result.unit_disposition_of_string raw)

let valid_duration value = Float.is_finite value && value >= 0.

let rank percentile ~count =
  if count <= 0 then None
  else
    let percent = match percentile with P50 -> 50 | P95 -> 95 | P99 -> 99 in
    let last = count - 1 in
    (* Scale only the remainder. Both products fit in an int even for
       the largest representable population, with no rounding in floats. *)
    Some ((last / 100 * percent) + (((last mod 100 * percent) + 50) / 100))
