type measure =
  { message_bytes : int
  ; history_bytes : int
  }

type 'e within_error =
  | Budget_refused
  | Compose_failed of 'e

type 'e failure =
  | Over of Runtime_acp_client.message_over_limit
  | Failed of 'e

let over ~max_bytes (measure : measure) : Runtime_acp_client.message_over_limit =
  { message_bytes = measure.message_bytes; max_bytes }
;;

(* The history a message carried, less what the message is over by. The
   framing around each history message is dropped with it, so the next
   message is at least as far under the limit as this one was over. *)
let next_budget ~max_bytes ~budget (measure : measure) =
  Int.max 0 (Int.min budget measure.history_bytes - (measure.message_bytes - max_bytes))
;;

let fit ~max_bytes ~compose_whole ~compose_within =
  let rec within ~budget ~last =
    match compose_within ~history_budget:budget with
    | Error Budget_refused -> Error (Over (over ~max_bytes last))
    | Error (Compose_failed error) -> Error (Failed error)
    | Ok (value, measure) when measure.message_bytes <= max_bytes -> Ok value
    | Ok (_, measure) ->
      let next = next_budget ~max_bytes ~budget measure in
      if next < budget
      then within ~budget:next ~last:measure
      else Error (Over (over ~max_bytes measure))
  in
  match compose_whole () with
  | Error error -> Error (Failed error)
  | Ok (value, measure) when measure.message_bytes <= max_bytes -> Ok value
  | Ok (_, measure) ->
    within ~budget:(next_budget ~max_bytes ~budget:measure.history_bytes measure) ~last:measure
;;
