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

module Receipts = struct
  type 'a decision = Resolved of 'a | Outcome_conflict | Tool_conflict
  type 'a t = { latest : 'a; decision : 'a decision }

  let first row = { latest = row; decision = Resolved row }

  let add ~timestamp ~same_tool ~disposition previous row =
    let later a b = if timestamp a > timestamp b then a else b in
    let latest = later previous.latest row in
    let decision =
      if not (same_tool previous.latest row) then Tool_conflict
      else match previous.decision with
      | Tool_conflict -> Tool_conflict
      | Outcome_conflict -> Outcome_conflict
      | Resolved prior ->
        match disposition prior, disposition row with
        | Some Completed, Some Failed | Some Failed, Some Completed -> Outcome_conflict
        | None, None | Some Deferred, Some Deferred
        | Some Completed, Some Completed | Some Failed, Some Failed -> Resolved (later prior row)
        | Some _, None | Some (Completed | Failed), Some Deferred -> previous.decision
        | None, Some _ | Some Deferred, Some (Completed | Failed) -> Resolved row
    in
    { latest; decision }
end

let valid_duration = Measured_samples.valid

let rank percentile ~count = Tool_rank_laws.rank percentile count
