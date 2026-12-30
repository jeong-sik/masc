(* The dispatcher's result, before the process status used for display.
   Real calls through Gate and the SSH transport are covered by
   test_keeper_tool_execute_observe and test_keeper_execute_shim_evidence. *)

open Alcotest
module Dispatch = Masc_exec.Exec_dispatch
module Input = Masc.Keeper_tool_execute_input
module Report = Masc.Keeper_tool_execute_exit_report

let report ?(timeout_budget = Input.Default Input.default_timeout_sec) completion =
  Report.of_completion ~completion ~timeout_budget
;;

let test_completed_commands () =
  List.iter
    (fun status ->
       List.iter
         (fun completion ->
            let r = report completion in
            check bool "only a zero exit is ok" (status = Unix.WEXITED 0) r.ok;
            check bool "the exact child status survives" true
              (Masc.Exec_core.process_status_of_json r.status = Ok status);
            check bool "no exit or signal implies a timeout" true (r.timeout_fields = []))
         [ Dispatch.Host_process (Process_eio.Child_status status)
         ; Dispatch.Target_status status
         ])
    [ Unix.WEXITED 0; Unix.WEXITED 2; Unix.WEXITED 124; Unix.WEXITED 127
    ; Unix.WSIGNALED Sys.sigkill; Unix.WSTOPPED Sys.sigstop ]
;;

let test_observed_deadlines () =
  List.iter
    (fun completion ->
       List.iter
         (fun (timeout_budget, source) ->
            let r = report ~timeout_budget completion in
            check bool "an interrupted run did not succeed" false r.ok;
            let timeout = Yojson.Safe.Util.member "timeout" (`Assoc r.timeout_fields) in
            check string "the limit source survives"
              source Yojson.Safe.Util.(timeout |> member "source" |> to_string);
            check (float 0.) "the applied limit survives"
              19. Yojson.Safe.Util.(timeout |> member "limit_sec" |> to_float))
         [ Input.Default 19., "default"; Input.Named_by_caller 19., "timeout_sec" ])
    [ Dispatch.Host_process (Process_eio.Deadline_expired Timeout_origin.Spawn)
    ; Dispatch.Transport_failure (Masc_exec.Sandbox_target.Runner_deadline Timeout_origin.Command)
    ; Dispatch.Transport_failure Masc_exec.Sandbox_target.Payload_timed_out
    ; Dispatch.Budget_exhausted
    ]
;;

let test_missing_status () =
  List.iter
    (fun completion ->
       let r = report completion in
       check bool "no process confirmed success" false r.ok;
       check string "no child exit is invented" "unknown"
         Yojson.Safe.Util.(r.status |> member "outcome" |> to_string);
       check bool "no timeout was observed" true (r.timeout_fields = []))
    [ Dispatch.Host_process Process_eio.Runner_failed
    ; Dispatch.Transport_failure Masc_exec.Sandbox_target.Lane_unavailable
    ; Dispatch.Dispatch_failure 124
    ]
;;

let () =
  Alcotest.run "keeper_tool_execute_exit_report"
    [ ( "completion"
      , [ test_case "a child can exit 124 itself" `Quick test_completed_commands
        ; test_case "only observed deadlines report a limit" `Quick test_observed_deadlines
        ; test_case "missing process status stays unknown" `Quick test_missing_status
        ] )
    ]
;;
