open Alcotest

(* A reader of the status gets back the status that was written, and an
   object it did not write is an error rather than a guessed exit. *)
let test_process_status_round_trips () =
  let same a b =
    match a, b with
    | Unix.WEXITED x, Unix.WEXITED y
    | Unix.WSIGNALED x, Unix.WSIGNALED y
    | Unix.WSTOPPED x, Unix.WSTOPPED y -> x = y
    | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _ -> false
  in
  List.iter
    (fun status ->
      match
        Masc.Exec_core.process_status_of_json
          (Masc.Exec_core.process_status_to_json status)
      with
      | Ok read -> check bool "the written status reads back" true (same status read)
      | Error detail -> fail detail)
    [ Unix.WEXITED 0; Unix.WEXITED 2; Unix.WSIGNALED Sys.sigkill; Unix.WSTOPPED Sys.sigstop ];
  List.iter
    (fun json ->
      check bool (Yojson.Safe.to_string json) true
        (Result.is_error (Masc.Exec_core.process_status_of_json json)))
    [ `Assoc [ "kind", `String "exit" ]
    ; `Assoc [ "kind", `String "exit"; "code", `String "0" ]
    ; `Assoc [ "kind", `String "vanished"; "code", `Int 0 ]
    ; `Assoc [ "code", `Int 0 ]
    ; `String "exit 0"
    ]
;;

let test_process_completion_evidence () =
  let module Exec = Masc.Exec_core in
  let field name completion =
    Yojson.Safe.Util.member name (Exec.process_completion_to_json completion) in
  List.iter (fun code ->
    let status = Unix.WEXITED code in
    let completion = Process_eio.Child_status status in
    check bool "the status came from a real child" true
      (Exec.process_status_of_json (field "status" completion) = Ok status))
    [124; 127];
  List.iter (fun origin ->
    let completion = Process_eio.Deadline_expired origin in
    check string "deadline preserves the observed phase" (Timeout_origin.to_label origin)
      (Yojson.Safe.Util.to_string (field "origin" completion));
    check bool "deadline invents no child" true (field "status" completion = `Null))
    Timeout_origin.[Spawn; Command];
  check bool "a runner failure invents no exit 127" true
    (field "status" Process_eio.Runner_failed = `Null)
;;

let () =
  run
    "exec_core"
    [ ( "process_status"
      , [ test_case "process status round trips" `Quick test_process_status_round_trips
        ; test_case "observations preserve child and runner evidence" `Quick test_process_completion_evidence ] )
    ]
;;
