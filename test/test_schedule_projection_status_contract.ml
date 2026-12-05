(** The two [projection_status] axes of a dashboard schedule row
    ([keeper_queue_evidence] and [keeper_reaction_evidence]) have one table
    each in [Schedule_contract_values], and the server writes them through
    [*_to_string] (#36009). *)

open Alcotest
module C = Schedule_contract_values

(* Every spelling decodes back to the value that wrote it, so the table has no
   two values sharing a spelling. *)
let test_round_trip () =
  List.iter
    (fun word ->
      match C.queue_projection_status_of_string word with
      | Ok status ->
        check string "queue round trip" word (C.queue_projection_status_to_string status)
      | Error error -> fail (C.decode_error_to_string error))
    C.queue_projection_status_strings;
  List.iter
    (fun word ->
      match C.reaction_projection_status_of_string word with
      | Ok status ->
        check string "reaction round trip" word
          (C.reaction_projection_status_to_string status)
      | Error error -> fail (C.decode_error_to_string error))
    C.reaction_projection_status_strings
;;

(* An unknown word is a decode error on both axes, and a word that belongs
   only to the other axis is unknown here too. *)
let test_unknown_is_refused () =
  let refused name = function
    | Ok _ -> failf "%s was admitted" name
    | Error (_ : C.decode_error) -> ()
  in
  refused "queue future_value" (C.queue_projection_status_of_string "future_value");
  refused "reaction future_value" (C.reaction_projection_status_of_string "future_value");
  refused "queue matched_consumed_ack"
    (C.queue_projection_status_of_string "matched_consumed_ack");
  refused "reaction matched_pending"
    (C.reaction_projection_status_of_string "matched_pending");
  refused "queue empty" (C.queue_projection_status_of_string "")
;;

let () =
  run "schedule_projection_status_contract"
    [ ( "contract"
      , [ test_case "every spelling round-trips" `Quick test_round_trip
        ; test_case "unknown spelling is refused" `Quick test_unknown_is_refused
        ] )
    ]
;;
