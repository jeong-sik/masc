(* What one event does to a Keeper's writer (RFC librarian-call-only-proposes
   §9.2, §9.3): each row of the writer's table and of the current ask's
   result, a late answer, a direct write while an ask is out, and an
   operator's act. No model is called: each ask's result is made here. *)

let () =
  Alcotest.run "librarian_machine"
    (List.concat
       [ Test_librarian_machine_reading.suites
       ; Test_librarian_machine_transitions.suites
       ; Test_librarian_machine_room.suites
       ; Test_librarian_machine_operator.suites
       ])
