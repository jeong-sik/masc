(** Unit tests for [Keeper_path_check_error]. *)

open Keeper_path_check_error

(* The rejected path is whatever the caller asked for, and a tool argument can
   carry a newline. The logs are line-delimited JSON, so one such rejection
   became three lines: a counter read it as three events and the trailing two
   were dropped as unparseable (#30338, seen 2026-08-24). Every variant that
   renders a path is checked, not just the one that was observed. *)
let test_message_is_one_line () =
  let hostile = "/ws/repos/masc\r slot\n storage\ttail" in
  List.iter
    (fun (label, error) ->
       let message = to_message error in
       String.iter
         (fun c ->
            if c = '\n' || c = '\r' || c = '\t' then
              Alcotest.failf "%s renders a control character: %S" label message)
         message)
    [ ( "path blocked (keeper command)"
      , Path_outside_whitelist
          { path = hostile; for_keeper_command = true } )
    ; ( "path blocked"
      , Path_outside_whitelist
          { path = hostile; for_keeper_command = false } )
    ]
;;

let () =
  Alcotest.run
    "keeper_path_check_error"
    [ ( "one line"
      , [ Alcotest.test_case
            "a path with newlines renders on one line"
            `Quick
            test_message_is_one_line
        ] )
    ]
;;
