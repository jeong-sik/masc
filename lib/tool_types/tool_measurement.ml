type disposition = Completed | Deferred | Failed
type percentile = Tool_rank_laws.percentile = P50 | P90 | P95 | P99

let disposition = function
  | Tool_result.Completed _ -> Completed
  | Tool_result.Deferred _ -> Deferred
  | Tool_result.Failed _ -> Failed

let disposition_of_string raw =
  Result.map disposition (Tool_result.unit_disposition_of_string raw)

let disposition_to_string value =
  Tool_result.string_of_disposition
    (match value with
     | Completed -> Tool_result.Completed ()
     | Deferred -> Tool_result.Deferred ()
     | Failed -> Tool_result.Failed ())

let disposition_to_yojson value = `String (disposition_to_string value)

let disposition_of_yojson = function
  | `String value -> disposition_of_string value
  | _ -> Error "tool disposition must be a string"

let pp_disposition fmt value =
  Format.pp_print_string fmt (disposition_to_string value)

let terminal_success = function
  | Completed -> Some true
  | Deferred -> None
  | Failed -> Some false

let terminal_outcome = function
  | Completed -> Tool_result.Ok
  | Deferred -> Tool_result.Unknown
  | Failed -> Tool_result.Error

let valid_duration = Measured_samples.valid

let rank percentile ~count = Tool_rank_laws.rank percentile count
