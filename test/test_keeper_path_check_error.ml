(** Unit tests for [Keeper_path_check_error]. *)

open Keeper_path_check_error

let test_message_prefix_is_lowercase_prefix_of_message () =
  let variants =
    [ Path_outside_whitelist { path = "x"; for_keeper_command = true }
    ; Path_outside_whitelist { path = "x"; for_keeper_command = false }
    ; Cwd_not_directory { path = "x"; hint = None }
    ]
  in
  List.iter
    (fun v ->
      let msg = to_message v in
      let pfx = message_prefix v in
      let lowered = String.lowercase_ascii msg in
      Alcotest.(check bool)
        (Printf.sprintf "message_prefix %S is a starts_with-prefix of lowered message" pfx)
        true
        (String.length lowered >= String.length pfx
         && String.sub lowered 0 (String.length pfx) = pfx))
    variants
;;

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
    ; ( "cwd not directory"
      , Cwd_not_directory
          { path = hostile; hint = None } )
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
    ; ( "message_prefix"
      , [ Alcotest.test_case
            "is lowercase prefix of message"
            `Quick
            test_message_prefix_is_lowercase_prefix_of_message
        ] )
    ]
;;
