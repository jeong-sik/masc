(* DOS lane tools — the lane's tools through the shared worker implementation.

   The machine needs no image from outside: the tests assemble a COM program
   of their own, so CI carries no game. What they pin: the no-machine
   refusal, the inventory listing, that a loaded program's screen text comes
   back readable, that empty keyboard polling is observed, that a key reaches the
   guest and lands in the ledger under the caller's name, that a key name the
   machine has no key for is refused before anything is pressed, the per-call
   step cap, memory reads, and the read-only classification. *)

let () =
  Alcotest.run "dos-lane-tools"
    (List.concat
       [ Test_dos_tools_inventory.suites
       ; Test_dos_tools_machine.suites
       ; Test_dos_tools_controller.suites
       ; Test_dos_tools_checkpoints.suites
       ])
