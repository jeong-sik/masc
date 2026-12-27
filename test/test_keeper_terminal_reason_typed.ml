(* The end of a Keeper turn, from the typed reason to everything written about
   it. Each subject is its own module. *)

let () =
  Alcotest.run
    "how a Keeper turn ends"
    (List.concat
       [ Test_keeper_terminal_reason_typed_spelling.suites
       ; Test_keeper_terminal_reason_typed_turn_success.suites
       ; Test_keeper_terminal_reason_typed_disposition.suites
       ; Test_keeper_terminal_reason_typed_held_alternative.suites
       ; Test_keeper_terminal_reason_typed_effect_review.suites
       ; Test_keeper_terminal_reason_typed_codecs.suites
       ; Test_keeper_terminal_reason_typed_receipt_row.suites
       ; Test_keeper_terminal_reason_typed_decision_rows.suites
       ; Test_keeper_terminal_reason_typed_usage_totals.suites
       ])
;;
