type measure =
  { message_bytes : int
  ; history_bytes : int
  }

type 'e within_error =
  | Budget_refused
  | Compose_failed of 'e

type 'e failure =
  | Over of Runtime_acp_protocol.message_over_limit
  | Failed of 'e

let over ~max_bytes (measure : measure) : Runtime_acp_protocol.message_over_limit =
  { message_bytes = measure.message_bytes; max_bytes }
;;

(* Linearly step below [measure.history_bytes] by the message's excess over
   [max_bytes] when that stays inside [(low, high)]; otherwise bisect the
   remaining bracket so framing overshoot or [Budget_refused] at small
   budgets still tests intermediate budgets before giving up. *)
let pick_budget ~max_bytes ~low ~high (measure : measure) =
  let linear =
    Int.min (high - 1) measure.history_bytes - (measure.message_bytes - max_bytes)
  in
  if linear > low && linear < high
  then linear
  else low + ((high - low) / 2)
;;

let fit ~max_bytes ~compose_whole ~compose_within =
  let rec search ~low ~high ~last =
    if low + 1 >= high
    then Error (Over (over ~max_bytes last))
    else (
      let budget = pick_budget ~max_bytes ~low ~high last in
      match compose_within ~history_budget:budget with
      | Error (Compose_failed error) -> Error (Failed error)
      | Error Budget_refused -> search ~low:budget ~high ~last
      | Ok (value, measure) when measure.message_bytes <= max_bytes -> Ok value
      | Ok (_, measure) ->
        let high = Int.min budget (Int.max 0 measure.history_bytes) in
        search ~low ~high ~last:measure)
  in
  match compose_whole () with
  | Error error -> Error (Failed error)
  | Ok (value, measure) when measure.message_bytes <= max_bytes -> Ok value
  | Ok (_, measure) ->
    search ~low:(-1) ~high:(Int.max 1 measure.history_bytes) ~last:measure
;;
