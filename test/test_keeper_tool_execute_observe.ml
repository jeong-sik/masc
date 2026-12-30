(* Boxed tool execution: result projection followed by a feature scenario
   through the Gate and the production Execute dispatch selector. *)

open Alcotest
module Dispatch = Masc_exec.Exec_dispatch
module Stage = Masc.Keeper_tool_execute_observe
module Target = Masc.Keeper_sandbox_shell_ir_target
module Gate = Masc.Keeper_gate

let host_exit code = Dispatch.Host_process (Process_eio.Child_status (Unix.WEXITED code))

let observe_run = Keeper_types_profile_sandbox.Observe

let boxed () =
  Target.Boxed { target = Masc_exec.Sandbox_target.host (); run = observe_run }
;;

let trailer_of_status status : Exec_ssh_protocol.trailer =
  let exit, signal = match status with
    | Unix.WEXITED code -> Some code, None
    | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> None, Some signal in
  { v = Exec_ssh_protocol.newest; exit; signal; timed_out = false; shim_error = None
  ; observed_syscalls = [] }
;;

(* These Gate/dispatch tests use a controlled receipt fixture. The actual
   Linux boundary is exercised by test_exec_shim_observe. *)
let create_stage ~route ~dispatch =
  let evidence = ref [] in
  Stage.create ~route ~execution_evidence:(fun () -> !evidence)
    ~dispatch:(fun target ->
      let result = dispatch target in
      (match route (), result with
       | Target.Boxed { run; _ }, Ok result ->
           let mode = match run with
             | Keeper_types_profile_sandbox.Observe -> Exec_ssh_protocol.Observe
             | Keeper_types_profile_sandbox.Guest_local -> Exec_ssh_protocol.Guest_local in
           evidence := [ Masc.Keeper_sandbox_remote.Execution_observed
             ({ mode; boundary = Exec_ssh_protocol.Sandbox_applied },
              trailer_of_status (Dispatch.process_status result.Dispatch.status)) ]
       | _ -> ());
      result)
;;

let process_result status =
  { Dispatch.status = Dispatch.Target_status status; stdout = "out"; stderr = "err"; output_files = None }
;;

let result status = Ok (process_result status)

let observation_label = function
  | Gate.Observed_result { run; result } ->
    Printf.sprintf "result:%s %s"
      (Keeper_types_profile_sandbox.observation_run_to_string run)
      result.stdout
  | Gate.Observed_refused { status = Unix.WEXITED code; stderr } ->
    Printf.sprintf "refused exit=%d stderr=%s" code stderr
  | Gate.Observed_refused { status = Unix.WSIGNALED signal; stderr } ->
    Printf.sprintf "refused signal=%d stderr=%s" signal stderr
  | Gate.Observed_refused { status = Unix.WSTOPPED signal; stderr } ->
    Printf.sprintf "refused stopped=%d stderr=%s" signal stderr
  | Gate.Observed_partly_refused { refusal_kind } ->
    "partly refused, a stage's box applied "
    ^ Keeper_approval_queue_rules_types.observed_refusal_kind_to_string refusal_kind
  | Gate.Observation_unavailable reason -> "unavailable " ^ reason
;;

let observation = testable (fun fmt o -> Format.pp_print_string fmt (observation_label o)) ( = )

(* Exit 0 is clean, and the result is kept for the caller: the gate that
   allows on it must not run the call again. *)
let test_a_clean_run_is_kept_for_the_caller () =
  let stage = create_stage ~route:boxed ~dispatch:(fun _ -> result (Unix.WEXITED 0)) in
  check observation "clean, and it says which box"
    (Gate.Observed_result { run = observe_run; result = process_result (Unix.WEXITED 0) })
    (Stage.observe stage ());
  (* The box the route named is the box the gate is told about: a guest_local
     route answers guest_local, so the audit row can say so. *)
  let local =
    create_stage
      ~route:(fun () ->
        Target.Boxed
          { target = Masc_exec.Sandbox_target.host ()
          ; run = Keeper_types_profile_sandbox.Guest_local
          })
      ~dispatch:(fun _ -> result (Unix.WEXITED 0))
  in
  check observation "guest_local travels"
    (Gate.Observed_result
       { run = Keeper_types_profile_sandbox.Guest_local
       ; result = process_result (Unix.WEXITED 0)
       })
    (Stage.observe local ());
  match Stage.outcome stage with
  | Some (Gate.Observed_result { result; _ }) ->
    check string "the run's output" "out" result.stdout
  | _ -> fail "a clean run left nothing for the caller"
;;

let test_a_non_zero_run_is_returned_with_its_stderr () =
  List.iter (fun status ->
    let stage = create_stage ~route:boxed ~dispatch:(fun _ -> result status) in
    let expected = Gate.Observed_result { run = observe_run; result = process_result status } in
    check observation "actual status and outputs survive" expected (Stage.observe stage ());
    check (option observation) "settled output remains available" (Some expected) (Stage.outcome stage))
    [ Unix.WEXITED 1; Unix.WEXITED 2; Unix.WEXITED 127; Unix.WSIGNALED 15 ]
;;

let test_missing_or_refused_box_receipt_is_not_payload_evidence () =
  List.iter (fun evidence ->
    let stage = Stage.create ~route:boxed ~execution_evidence:(fun () -> evidence)
      ~dispatch:(fun _ -> result (Unix.WEXITED 0)) in
    match Stage.observe stage () with
    | Gate.Observation_unavailable _ | Gate.Observed_refused _ -> ()
    | _ -> fail "an unacknowledged box was accepted as a restricted payload result")
    [ []; [ Masc.Keeper_sandbox_remote.Execution_observed
        ({ mode = Exec_ssh_protocol.Observe; boundary = Exec_ssh_protocol.Setup_failed },
         trailer_of_status (Unix.WEXITED 127)) ] ]
;;

(* Execute publishes and then releases the output files of the run it answers
   with. A run that is not the answer leaves none behind. *)
let test_a_run_that_is_not_the_answer_leaves_no_output_files () =
  let capture_dir = Filename.temp_dir "unanswered-observation-" "" in
  let left () = Array.to_list (Sys.readdir capture_dir) in
  Fun.protect
    ~finally:(fun () ->
      List.iter (fun name -> Unix.unlink (Filename.concat capture_dir name)) (left ());
      Unix.rmdir capture_dir)
    (fun () ->
      List.iter
        (fun boundaries ->
          let (), files =
            Process_output_capture.with_capture ~capture_dir (fun capture ->
              Process_output_capture.append capture ~stream:Process_output_capture.Stdout "out")
          in
          check bool "the run wrote files" true (left () <> []);
          let stage =
            Stage.create
              ~route:boxed
              ~execution_evidence:(fun () ->
                List.map
                  (fun boundary ->
                    Masc.Keeper_sandbox_remote.Execution_observed
                      ( { mode = Exec_ssh_protocol.Observe; boundary }
                      , trailer_of_status (Unix.WEXITED 127) ))
                  boundaries)
              ~dispatch:(fun _ ->
                Ok
                  { (process_result (Unix.WEXITED 127)) with
                    Masc_exec.Exec_dispatch.output_files = Some files
                  })
          in
          ignore (Stage.observe stage () : Gate.observation);
          check (list string) "no file is left" [] (left ()))
        [ []
        ; [ Exec_ssh_protocol.Setup_failed ]
        ; [ Exec_ssh_protocol.Sandbox_applied; Exec_ssh_protocol.Refused_write ]
        ])
;;

(* Each way the child can fail to build the box reaches the gate as its own
   kind. A setup failure is not folded into the unattributed kind: the child
   exited before starting the program, and the judge is told which step
   failed. *)
let test_each_box_refusal_keeps_its_kind () =
  List.iter
    (fun (boundary, expected) ->
      let label = Keeper_approval_queue_rules_types.observed_refusal_kind_to_string expected in
      let stage =
        Stage.create
          ~route:boxed
          ~execution_evidence:(fun () ->
            [ Masc.Keeper_sandbox_remote.Execution_observed
                ( { mode = Exec_ssh_protocol.Observe; boundary }
                , trailer_of_status (Unix.WEXITED 127) )
            ])
          ~dispatch:(fun _ -> result (Unix.WEXITED 127))
      in
      match Stage.observe stage () with
      | Gate.Observed_refused { refusal_kind; status; _ } ->
        check bool (label ^ " kind") true (refusal_kind = expected);
        check bool (label ^ " status") true (status = Unix.WEXITED 127)
      | Gate.Observed_result _
      | Gate.Observed_partly_refused _
      | Gate.Observation_unavailable _ ->
        failf "%s did not reach the gate as a refusal" label)
    [ Exec_ssh_protocol.Refused_socket, Gate.Socket_rule_not_applied
    ; Exec_ssh_protocol.Refused_write, Gate.Write_rule_not_applied
    ; Exec_ssh_protocol.Setup_failed, Gate.Setup_failed
    ; Exec_ssh_protocol.Refused, Gate.Unattributed
    ]
;;

(* A multi-stage request leaves one receipt per stage. When one stage's box
   applied and another stage's box could not be built, the request is
   not a refusal in which nothing started, whichever order the stages came
   in. When every stage was refused it is, and the first stage's kind is the
   one reported. *)
let test_a_refusal_beside_an_applied_box_is_not_a_refusal () =
  let receipt boundary =
    Masc.Keeper_sandbox_remote.Execution_observed
      ( { mode = Exec_ssh_protocol.Observe; boundary }
      , trailer_of_status (Unix.WEXITED 0) )
  in
  let observe_with evidence =
    Stage.observe
      (Stage.create
         ~route:boxed
         ~execution_evidence:(fun () -> evidence)
         ~dispatch:(fun _ -> result (Unix.WEXITED 127)))
      ()
  in
  check observation "applied, then refused"
    (Gate.Observed_partly_refused { refusal_kind = Gate.Write_rule_not_applied })
    (observe_with
       [ receipt Exec_ssh_protocol.Sandbox_applied; receipt Exec_ssh_protocol.Refused_write ]);
  check observation "refused, then applied but exec failed"
    (Gate.Observed_partly_refused { refusal_kind = Gate.Setup_failed })
    (observe_with
       [ receipt Exec_ssh_protocol.Setup_failed; receipt Exec_ssh_protocol.Exec_failed ]);
  check observation "every stage refused, first kind kept"
    (Gate.Observed_refused
       { status = Unix.WEXITED 127; stderr = "err"; refusal_kind = Gate.Socket_rule_not_applied })
    (observe_with
       [ receipt Exec_ssh_protocol.Refused_socket; receipt Exec_ssh_protocol.Refused ]);
  check observation "an unacknowledged stage outweighs a refusal"
    (Gate.Observation_unavailable "enforced_box_not_acknowledged")
    (observe_with
       [ receipt Exec_ssh_protocol.Refused_write; receipt Exec_ssh_protocol.Child_ack_unavailable ])
;;

(* No box means no dispatch: the reason travels, the fake dispatch is never
   reached. *)
let test_no_box_is_unavailable_without_dispatching () =
  let stage =
    create_stage
      ~route:(fun () -> Target.No_box "docker_observe_unsupported: no shim")
      ~dispatch:(fun _ -> fail "dispatched with no box")
  in
  check observation "unavailable, in the route's words"
    (Gate.Observation_unavailable "docker_observe_unsupported: no shim")
    (Stage.observe stage ())
;;

(* A dispatch the typed gate refused before anything ran is unavailable
   under the gate's own closed tag, never read as clean or refused. *)
let test_a_refused_dispatch_is_unavailable_under_its_tag () =
  let stage =
    create_stage
      ~route:boxed
      ~dispatch:(fun _ -> Error (Keeper_tooling.Execute_shell_ir.Gate_reject "x"))
  in
  check observation "gate_reject" (Gate.Observation_unavailable "gate_reject") (Stage.observe stage ());
  let path =
    create_stage
      ~route:boxed
      ~dispatch:(fun _ -> Error (Keeper_tooling.Execute_shell_ir.Path_reject "y"))
  in
  check observation "path_reject" (Gate.Observation_unavailable "path_reject") (Stage.observe path ())
;;

(* Gate -> boxed dispatch -> the Execute owner's authorised-dispatch path.
   The injected route runs a real subprocess on a temporary host tree. This
   exercises settlement and replay selection, not Linux box enforcement:
   the failing child writes first and exits afterwards, just as a guest-local
   script can write before a denied network operation. *)
let with_execution_workspace f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock env;
  (* The IR below supplies an absolute temporary cwd outside the checkout.
     Process_eio appends it to this capability; an absolute path does not
     escape the confinement of Stdenv.cwd. Host subprocess fixtures need
     Stdenv.fs so Linux can open the real temporary working directory. *)
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.fs env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  let base_path = Filename.temp_file "guest-local-settlement-" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  Eio.Switch.on_release sw (fun () ->
    Process_eio.reset_for_testing ();
    Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
    Fs_compat.remove_tree base_path);
  (match Masc.Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  let config = Masc.Workspace.default_config base_path in
  (match Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Auto_judge with
   | Ok _ -> ()
   | Error error -> fail error);
  f base_path
;;

(* The command as Execute hands it to the Gate and to the dispatcher. *)
let command ~base_path ~sandbox argv =
  match argv with
  | [] -> fail "the scenario needs a concrete command"
  | program :: args ->
    (match Masc_exec.Exec_program.of_string program with
     | Ok bin -> Keeper_tooling.Execute_shell_ir.simple_bin ~cwd_raw:base_path ~sandbox bin args
     | Error _ -> fail "the scenario program is not an executable name")
;;

let execute_through_gate
      ?(observed_secret_files = fun () -> [])
      ?(prepare_secret_files = fun () -> Ok [])
      ?(sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh)
      ?(intent = Masc.Keeper_tool_execute_typed_input.Auto)
      ?base_host_env ?cycle_grant ?route
      ~run ~argv base_path =
  let dispatch_count = ref 0 in
  let dispatch target =
    incr dispatch_count;
    Keeper_tooling.Execute_shell_ir.dispatch
      ~workdir:base_path ~sandbox:target ?base_host_env
      (command ~base_path ~sandbox:target argv)
  in
  let target = Masc_exec.Sandbox_target.host () in
  let route = Option.value route ~default:(fun () -> Target.Boxed { target; run }) in
  let stage = create_stage ~route ~dispatch in
  let request : Gate.request =
    { keeper_name = "settlement"
    ; operation = "tool_execute"
    ; effect_kind = Outside_text_laws.Runs_code
    ; input = `Assoc [ "input", `Assoc [ "argv", `List (List.map (fun arg -> `String arg) argv)
          ; "intent", `String (match intent with Masc.Keeper_tool_execute_typed_input.Auto -> "auto" | Request_effect -> "request_effect") ] ]
    ; call_summary = None
    ; base_path
    ; causal_context = None
    ; task_id = None
    ; continuation_channel = None
    ; sandbox_profile = Some sandbox_profile
    }
  in
  let decision =
    Gate.decide ~intent ?cycle_grant
      ~shell_ir:(command ~base_path ~sandbox:target argv)
      ~keeper_always_allow:false ~observe:(Stage.observe stage) request
  in
  let chunks = ref [] in
  let result =
    match decision with
    | Gate.Allow { source; _ } ->
      (match
         Masc.Keeper_tool_execute_route.secret_files_for_source
           ~source ~observed:observed_secret_files ~prepare:prepare_secret_files
       with
       | Ok _ -> ()
       | Error error -> fail ("identity preparation replaced the execution result: " ^ error));
      (match
         Stage.dispatch_authorized ~source
           ~on_output_chunk:(fun chunk -> chunks := chunk :: !chunks)
           ~dispatch:(fun () -> Some (dispatch target))
       with
       | Some (Ok result) -> Some result
       | Some (Error _) | None ->
         fail "the real Execute dispatcher rejected the authorised request")
    | Gate.Deferred _ -> None
    | Gate.Refused _ | Gate.Unavailable _ -> fail "Gate persistence was unavailable"
  in
  let pending =
    match Masc.Keeper_approval_queue.pending_count_for_keeper_in_workspace
            ~base_path ~keeper_name:"settlement" with
    | Ok count -> count
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  decision, result, !dispatch_count, pending, List.rev !chunks
;;

let test_guest_local_failure_returns_the_execution_once () =
  with_execution_workspace @@ fun base_path ->
  let prepared = ref 0 in
  let observed = ref 0 in
  let _, result, count, pending, chunks =
    execute_through_gate ~run:Keeper_types_profile_sandbox.Guest_local
      ~observed_secret_files:(fun () -> incr observed; [ "bound-snapshot/hosts.yml" ])
      ~prepare_secret_files:(fun () -> incr prepared; Error "github_app_token_refresh_failed")
      ~argv:[ "sh"; "-c"; "printf x >> append.txt; printf 'partial output\\n'; printf 'network refused\\n' >&2; exit 124" ]
      base_path
  in
  check int "the full command was dispatched once" 1 count;
  check int "no approval can replay the command" 0 pending;
  check int "the executed guest's identity is read once" 1 !observed;
  check int "a later token refresh cannot overwrite the result" 0 !prepared;
  let ic = open_in_bin (Filename.concat base_path "append.txt") in
  let appended = Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic)) in
  check string "the completed prefix appended once" "x" appended;
  match result with
  | None -> fail "guest-local failure was deferred instead of returned"
  | Some result ->
    check bool "guest-local preserves a real exit 124" true (result.status = host_exit 124);
    check string "stdout survives" "partial output\n" result.stdout;
    check string "stderr survives" "network refused\n" result.stderr;
    check bool "Execute streams the same result without a second dispatch" true
      (chunks = [ `Stdout result.stdout; `Stderr result.stderr ])
;;

let test_successful_boxed_results_are_not_reexecuted () =
  List.iter
    (fun run ->
      with_execution_workspace @@ fun base_path ->
      let _, result, count, pending, _ =
        execute_through_gate ~run ~argv:[ "sh"; "-c"; "printf 'read result\\n'" ] base_path
      in
      check int "one dispatch" 1 count;
      check int "no approval" 0 pending;
      match result with
      | Some result ->
        check bool "exit zero" true (result.status = host_exit 0);
        check string "original output" "read result\n" result.stdout
      | None -> fail "successful boxed run was deferred")
    [ Keeper_types_profile_sandbox.Observe; Keeper_types_profile_sandbox.Guest_local ]
;;

let test_explicit_effect_request_enters_gate_without_observe_or_write () =
  with_execution_workspace @@ fun base_path ->
  let decision, result, count, pending, chunks = execute_through_gate
    ~intent:Masc.Keeper_tool_execute_typed_input.Request_effect
    ~run:Keeper_types_profile_sandbox.Observe
    ~argv:[ "sh"; "-c"; "printf changed > requested-effect.txt" ] base_path in
  check int "no Observe or effect before permission" 0 count;
  check bool "effect file absent" false (Sys.file_exists (Filename.concat base_path "requested-effect.txt"));
  check int "durable permission request" 1 pending;
  check bool "no fabricated result" true (result = None && chunks = []);
  match decision with Gate.Deferred _ -> () | _ -> fail "effect intent authorized itself"
;;

let test_unverified_microvm_guest_local_reaches_the_judge_without_running () =
  with_execution_workspace @@ fun base_path ->
  let probe_script = Filename.concat base_path "capable-shim" in
  let probe = Exec_ssh_protocol.render_probe
    { name = "masc-exec-shim"
    ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
    ; capabilities = [ Exec_ssh_protocol.observe_capability ]
    ; release = None
    ; source_identity = None
    ; boot_id = None }
  in
  let oc = open_out probe_script in
  output_string oc (Printf.sprintf "#!/bin/sh\nprintf '%%s' %s\n" (Filename.quote probe));
  close_out oc;
  Unix.chmod probe_script 0o755;
  let transport : Masc.Keeper_sandbox_remote.container_exec =
    { prefix = [ probe_script ]; probe_prefix = None
    ; container_name = "unverified"; shim_path = "/shim" }
  in
  let endpoint = Masc.Keeper_sandbox_remote.of_container_exec
    ~base_path ~keeper_name:"settlement" ~remote_root:"/masc-work"
    ~gh_config_dir:"/identity" ~injected_env:[] ~env_allowlist:[]
    ~connect_timeout_sec:1 ~max_concurrent_sessions:1 transport
  in
  let route () =
    Target.observe_route_for_endpoint ~run:Keeper_types_profile_sandbox.Guest_local
      ~timeout_sec:2.0 ~target_of_runner:(fun _ -> Masc_exec.Sandbox_target.host ()) endpoint
  in
  let decision, result, count, pending, chunks = execute_through_gate
    ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm
    ~route ~run:Keeper_types_profile_sandbox.Guest_local
    ~argv:[ "sh"; "-c"; "printf changed > unverified-guest-local.txt" ] base_path
  in
  check int "the command has not run" 0 count;
  check bool "no work-volume write before a decision" false
    (Sys.file_exists (Filename.concat base_path "unverified-guest-local.txt"));
  check int "the request reaches the approval queue" 1 pending;
  check bool "no result was fabricated" true (result = None && chunks = []);
  match decision with
  | Gate.Deferred _ -> ()
  | Gate.Allow _ | Gate.Refused _ | Gate.Unavailable _ -> fail "unverified guest-local execution did not defer"
;;

let test_approved_effect_replay_consumes_one_exact_grant () =
  with_execution_workspace @@ fun base_path ->
  let module AQ = Masc.Keeper_approval_queue in
  (* Approval delivery requires an existing Keeper recipient. *)
  let recipient = `Assoc
    [ "name", `String "settlement"; "trace_id", `String "trace-settlement" ] in
  (match Masc_test_deps.meta_of_json_fixture recipient with
   | Error detail -> fail detail
   | Ok meta ->
       match Masc.Keeper_meta_store.replace_snapshot
           (Masc.Workspace.default_config base_path) meta with
       | Ok () -> ()
       | Error detail -> fail detail);
  let intent = Masc.Keeper_tool_execute_typed_input.Request_effect in
  let argv = [ "sh"; "-c"; "printf x >> approved-effect.txt" ] in
  let first, _, _, _, _ = execute_through_gate ~intent ~run:observe_run ~argv base_path in
  let approval_id = match first with Gate.Deferred { approval_id; _ } -> approval_id
    | _ -> fail "effect request should await authorization" in
  (match AQ.resolve_with_policy ~base_path ~id:approval_id
      ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> () | Error error -> fail (AQ.resolve_error_to_string error));
  let queue = match Masc.Keeper_registry_event_queue.snapshot_result ~base_path "settlement" with
    | Ok queue -> queue | Error detail -> fail detail in
  let grant = Keeper_event_queue.to_list queue |> List.find_map
    (fun (stimulus : Keeper_event_queue.stimulus) -> match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution when resolution.approval_id = approval_id ->
          Gate.cycle_grant_of_resolution resolution
      | _ -> None)
    |> function
    | Some grant -> grant
    | None -> fail "approved request did not deliver its exact replay grant to the Keeper" in
  let decision, result, count, _, _ = execute_through_gate ~intent ~cycle_grant:grant
    ~run:observe_run ~argv base_path in
  check int "approved effect dispatches once" 1 count;
  check bool "approved effect returns output" true (Option.is_some result);
  (match decision with Gate.Allow { source = Gate.One_shot_resolution id; _ } ->
      check string "same approval owns the effect" approval_id id
    | _ -> fail "explicit effect bypassed one-shot authority");
  let _, repeated, repeat_count, _, _ = execute_through_gate ~intent ~cycle_grant:grant
    ~run:observe_run ~argv base_path in
  check int "consumed approval cannot replay effect" 0 repeat_count;
  check bool "second delivery awaits its own permission" true (Option.is_none repeated);
  let path = Filename.concat base_path "approved-effect.txt" in
  check string "side effect happened exactly once" "x" (Fs_compat.load_file path)
;;

let test_effect_capable_auto_request_waits_and_runs_once_after_approval () =
  with_execution_workspace @@ fun base_path ->
  let module AQ = Masc.Keeper_approval_queue in
  let recipient = `Assoc
    [ "name", `String "settlement"; "trace_id", `String "trace-settlement" ] in
  (match Masc_test_deps.meta_of_json_fixture recipient with
   | Error detail -> fail detail
   | Ok meta ->
     match Masc.Keeper_meta_store.replace_snapshot (Masc.Workspace.default_config base_path) meta with
     | Ok () -> ()
     | Error detail -> fail detail);
  let input_path = Filename.concat base_path "-input" in
  let output_path = Filename.concat base_path "-output" in
  let oc = open_out input_path in
  output_string oc "one\none\ntwo\n";
  close_out oc;
  let argv = [ "uniq"; "--"; "-input"; "-output" ] in
  let execute ?cycle_grant () = execute_through_gate
    ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm
    ?cycle_grant ~run:observe_run ~argv base_path in
  let first, result, count, pending, _ = execute () in
  check int "no observation or effect before judgment" 0 count;
  check int "a decision is pending" 1 pending;
  check bool "no output before judgment" false (Sys.file_exists output_path);
  check bool "no premature result" true (Option.is_none result);
  let approval_id = match first with Gate.Deferred { approval_id; _ } -> approval_id
    | Gate.Allow _ | Gate.Refused _ | Gate.Unavailable _ -> fail "effect-capable command bypassed judgment" in
  (match AQ.resolve_with_policy ~base_path ~id:approval_id
      ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> () | Error error -> fail (AQ.resolve_error_to_string error));
  let queue = match Masc.Keeper_registry_event_queue.snapshot_result ~base_path "settlement" with
    | Ok queue -> queue | Error detail -> fail detail in
  let grant = Keeper_event_queue.to_list queue |> List.find_map
    (fun (stimulus : Keeper_event_queue.stimulus) -> match stimulus.payload with
      | Keeper_event_queue.Hitl_resolved resolution when resolution.approval_id = approval_id ->
        Gate.cycle_grant_of_resolution resolution
      | _ -> None)
    |> function Some grant -> grant | None -> fail "approved request has no exact replay grant" in
  let decision, result, count, _, _ = execute ~cycle_grant:grant () in
  check int "the approved command ran once" 1 count;
  check bool "the approved execution returned a result" true (Option.is_some result);
  (match decision with
   | Gate.Allow { source = Gate.One_shot_resolution id; _ } ->
     check string "the grant belongs to this request" approval_id id
   | Gate.Allow _ | Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _ -> fail "the exact grant did not authorize execution");
  check string "the approved effect reached the output" "one\ntwo\n" (Fs_compat.load_file output_path);
  let _, result, count, _, _ = execute ~cycle_grant:grant () in
  check int "the consumed grant cannot run the command again" 0 count;
  check bool "reused grant did not return a second result" true (Option.is_none result)
;;

let test_git_diff_nonzero_is_a_result_without_judge () =
  with_execution_workspace @@ fun base_path ->
  let write name text = let oc = open_out (Filename.concat base_path name) in output_string oc text; close_out oc in
  write "before.txt" "before\n";
  write "after.txt" "after\n";
  List.iter (fun (right, expected) ->
    let _, result, count, pending, _ = execute_through_gate ~run:Keeper_types_profile_sandbox.Observe
      ~argv:[ "git"; "diff"; "--no-index"; "--no-ext-diff"; "--no-textconv";
              "--exit-code"; "before.txt"; right ] base_path in
    check int "one restricted dispatch" 1 count;
    check int "diff does not wait for a Judge" 0 pending;
    match result with
    | Some result -> check bool "diff keeps actual exit" true (result.status = host_exit expected)
    | None -> fail "diff output was hidden behind a permission request")
    [ "before.txt", 0; "after.txt", 1 ]
;;

let test_observe_failure_returns_without_effect_authorization () =
  with_execution_workspace @@ fun base_path ->
  let decision, result, count, pending, chunks =
    execute_through_gate ~run:Keeper_types_profile_sandbox.Observe
      ~argv:[ "sh"; "-c"; "printf 'restricted failure\\n' >&2; exit 23" ] base_path
  in
  check int "one observation dispatch" 1 count;
  check int "payload failure is not a permission request" 0 pending;
  (match result with
   | Some result -> check bool "nonzero remains nonzero" true (result.status = host_exit 23)
   | None -> fail "completed payload was deferred");
  check bool "stderr reaches the Keeper" true (chunks <> []);
  match decision with
  | Gate.Allow { source = Gate.Observed_in_box { run = Keeper_types_profile_sandbox.Observe; _ }; _ } -> ()
  | _ -> fail "restricted execution acquired effect authority"
;;

let test_observed_capture_is_returned_without_second_child () =
  with_execution_workspace @@ fun base_path ->
  let argv =
    [ "sh"; "-c"; "printf x >> append.txt; printf 'captured stdout\\n'; printf 'captured stderr\\n' >&2" ]
  in
  let dispatch_count = ref 0 in
  let dispatch _ =
    incr dispatch_count;
    let (status, stdout, stderr), files =
      Process_output_capture.with_capture
        ~capture_dir:(Filename.concat base_path "capture") (fun capture ->
          Process_eio.run_argv_with_completion
            ~cwd:base_path ~output_capture:capture
            ~on_stdout_chunk:(fun _ -> ()) ~on_stderr_chunk:(fun _ -> ()) argv)
    in
    Ok { Dispatch.status = Dispatch.Host_process status; stdout; stderr; output_files = Some files }
  in
  let target = Masc_exec.Sandbox_target.host () in
  let stage = create_stage ~route:(fun () -> Target.Boxed { target; run = observe_run }) ~dispatch in
  let request : Gate.request =
    { keeper_name = "settlement"
    ; operation = "tool_execute"
    ; effect_kind = Outside_text_laws.Runs_code
    ; input = `Assoc [ "input", `Assoc [ "argv", `List (List.map (fun arg -> `String arg) argv) ] ]
    ; call_summary = None
    ; base_path
    ; causal_context = None
    ; task_id = None
    ; continuation_channel = None
    ; sandbox_profile = Some Keeper_types_profile_sandbox.Remote_ssh
    }
  in
  let decision =
    Gate.decide
      ~shell_ir:(command ~base_path ~sandbox:target argv)
      ~keeper_always_allow:false ~observe:(Stage.observe stage) request
  in
  let original =
    match Stage.outcome stage with
    | Some (Gate.Observed_result { result = { output_files = Some files; _ }; _ }) -> files
    | _ -> fail "the actual observation did not retain its captured files"
  in
  let returned =
    match decision with
    | Gate.Allow { source = Gate.Observed_in_box _ as source; _ } ->
      (match Stage.dispatch_authorized ~source ~on_output_chunk:(fun _ -> ())
               ~dispatch:(fun () -> Some (dispatch target)) with
       | Some (Ok result) -> result
       | Some (Error _) | None -> fail "observed capture was rejected")
    | Gate.Allow _ | Gate.Deferred _ | Gate.Refused _ | Gate.Unavailable _ ->
      fail "successful observation was not used as the authorization source"
  in
  check int "one actual child execution" 1 !dispatch_count;
  check string "the child appended once" "x"
    (In_channel.with_open_bin (Filename.concat base_path "append.txt") In_channel.input_all);
  (match Masc.Keeper_approval_queue.pending_count_for_keeper_in_workspace
           ~base_path ~keeper_name:"settlement" with
   | Ok count -> check int "no Judge or replay is pending" 0 count
   | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
  check bool "the original completed status survives" true (returned.status = host_exit 0);
  match returned.output_files with
  | None -> fail "authorized dispatch discarded the actual captured files"
  | Some files ->
    check bool "authorization preserves the same captured file receipt" true (files == original);
    let complete expected = function
      | Process_output_capture.Complete_file { path; byte_length } ->
        check int "EOF length survives" (String.length expected) byte_length;
        check string "the original file is still readable" expected
          (In_channel.with_open_bin path In_channel.input_all)
      | Process_output_capture.Redirected_file _ | Process_output_capture.Incomplete_file _ | Process_output_capture.Capture_failed _ ->
        fail "a completed child did not leave an EOF-confirmed capture"
    in
    complete "captured stdout\n" files.stdout;
    complete "captured stderr\n" files.stderr
;;

let test_manual_approval_does_not_prepare_identity () =
  with_execution_workspace @@ fun base_path ->
  (match
     Masc.Keeper_gate_mode.set (Masc.Workspace.default_config base_path)
       ~actor:"test" Masc.Keeper_gate_mode.Manual
   with
   | Ok _ -> ()
   | Error error -> fail error);
  let _, result, count, pending, _ =
    execute_through_gate ~run:Keeper_types_profile_sandbox.Guest_local
      ~observed_secret_files:(fun () -> fail "manual approval read an execution identity")
      ~prepare_secret_files:(fun () -> fail "manual approval refreshed an identity")
      ~argv:[ "sh"; "-c"; "printf x >> append.txt" ] base_path
  in
  check int "not dispatched before approval" 0 count;
  check int "the original approval remains pending" 1 pending;
  check bool "no fabricated execution result" true (Option.is_none result)
;;

let write_scenario_file path contents =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc contents)
;;

let read_scenario_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

(* Setup and the measured dispatch own exactly the same child environment.
   Inherited Git directory/config/helper overrides must not redirect a
   fixture's writes or change the behavior it is measuring. *)
let scenario_git_env base_path =
  [| "PATH=" ^ Sys.getenv "PATH"
   ; "HOME=" ^ Filename.concat base_path "scenario-home"
   ; "XDG_CONFIG_HOME=" ^ Filename.concat base_path "scenario-home"
   ; "GIT_CONFIG_NOSYSTEM=1"
   ; "GIT_CONFIG_GLOBAL=" ^ Filename.concat base_path "empty-git-config"
   ; "LANG=C"
  |]
;;

let scenario_git base_path args =
  let status, stdout, stderr =
    Process_eio.run_argv_with_stdin_and_status_split
      ~cwd:base_path ~env:(scenario_git_env base_path)
      ~stdin_content:"" ("git" :: args)
  in
  match status with
  | Unix.WEXITED 0 -> stdout
  | _ -> failf "Git scenario setup failed: %s" stderr
;;

let prepare_git_scenario base_path =
  Unix.mkdir (Filename.concat base_path "scenario-home") 0o700;
  write_scenario_file (Filename.concat base_path "empty-git-config") "";
  let git args = scenario_git base_path args in
  check string "initialise isolated repository" ""
    (git [ "-c"; "init.templateDir="; "init"; "-q" ]);
  check string "bind scenario identity" ""
    (git [ "config"; "user.name"; "Execution scenario" ]);
  check string "bind scenario email" ""
    (git [ "config"; "user.email"; "execution@example.invalid" ]);
  let empty_hooks = Filename.concat base_path "empty-hooks" in
  Unix.mkdir empty_hooks 0o700;
  check string "no external setup hooks" ""
    (git [ "config"; "core.hooksPath"; empty_hooks ]);
  write_scenario_file (Filename.concat base_path "tracked.txt") "before\n";
  check string "stage initial content" "" (git [ "add"; "tracked.txt" ]);
  check string "commit fixture" ""
    (git [ "-c"; "commit.gpgsign=false"; "commit"; "-q"; "-m"; "fixture" ]);
  write_scenario_file (Filename.concat base_path "tracked.txt") "after\n"
;;

let require_boxed_git ~run ~argv base_path =
  let decision, result, count, pending, chunks =
    execute_through_gate ~sandbox_profile:Keeper_types_profile_sandbox.Micro_vm
      ~base_host_env:(scenario_git_env base_path)
      ~run ~argv base_path
  in
  (match decision with
   | Gate.Allow { source = Gate.Observed_in_box execution; _ } ->
     check bool "the configured observation mode survives" true (execution.run = run)
   | Gate.Allow { source; _ } ->
     failf "Git effects were assumed static: %s" (Gate.authorization_source_to_string source)
   | Gate.Deferred _ -> fail "successful Git observation paid a Judge turn"
   | Gate.Refused _ | Gate.Unavailable _ -> fail "Git scenario gate persistence failed");
  check int "one execution, no replay" 1 count;
  check int "no Judge queue entry" 0 pending;
  match result with
  | None -> fail "the Git execution lost its result"
  | Some result ->
    check bool "real Git exit zero" true (result.status = host_exit 0);
    let expected_chunks =
      (if result.stdout = "" then [] else [ `Stdout result.stdout ])
      @ (if result.stderr = "" then [] else [ `Stderr result.stderr ])
    in
    check bool "original output reaches Execute once" true (chunks = expected_chunks);
    result
;;

(* This route uses a real subprocess on an isolated tree. It proves
   classification, Gate selection and result settlement, not Linux Observe
   enforcement. The effectful cases explicitly use Guest_local. *)
let test_git_reads_use_the_box_without_a_judge_or_replay () =
  List.iter
    (fun argv ->
      with_execution_workspace @@ fun base_path ->
      prepare_git_scenario base_path;
      let result = require_boxed_git ~run:observe_run ~argv base_path in
      check string "the tracked file is named" "tracked.txt\n" result.stdout)
    [ [ "git"; "diff"; "--name-only" ]
    ; [ "sh"; "-c"; "git diff --name-only" ]
    ; [ "git"; "ls-files" ]
    ; [ "sh"; "-c"; "git ls-files" ]
    ]
;;

let test_git_status_uses_observation_without_judge () =
  List.iter (fun argv ->
    with_execution_workspace @@ fun base_path ->
    prepare_git_scenario base_path;
    let result = require_boxed_git ~run:observe_run ~argv base_path in
    check string "ordinary status retains its result" " M tracked.txt\n" result.stdout)
    [ ["git"; "status"; "--porcelain"; "--untracked-files=no"]
    ; ["sh"; "-c"; "git status --porcelain --untracked-files=no"] ]
;;

let test_git_output_and_reflog_effects_are_executed_once () =
  with_execution_workspace @@ fun base_path ->
  prepare_git_scenario base_path;
  let run = Keeper_types_profile_sandbox.Guest_local in
  let output =
    require_boxed_git ~run
      ~argv:[ "git"; "diff"; "--name-only"; "--output=patch.txt" ] base_path
  in
  check string "Git directed its output to the requested file" "" output.stdout;
  check string "the actual file effect survives" "tracked.txt\n"
    (read_scenario_file (Filename.concat base_path "patch.txt"));
  let reflog = Filename.concat base_path ".git/logs/HEAD" in
  check bool "the fixture has a real reflog entry" true
    (String.length (read_scenario_file reflog) > 0);
  let expired =
    require_boxed_git ~run
      ~argv:[ "git"; "reflog"; "expire"; "--expire=all"; "--all" ] base_path
  in
  check string "reflog command output" "" expired.stdout;
  check string "the reflog mutation really happened" "" (read_scenario_file reflog)
;;

let test_repository_configured_git_helper_is_not_assumed_readonly () =
  with_execution_workspace @@ fun base_path ->
  prepare_git_scenario base_path;
  let helper = Filename.concat base_path "diff-helper" in
  write_scenario_file helper
    "#!/bin/sh\nprintf x >> helper-invocations\nprintf 'helper result\\n'\n";
  Unix.chmod helper 0o700;
  check string "repository configuration supplies the helper" ""
    (scenario_git base_path [ "config"; "diff.external"; Filename.quote helper ]);
  let result =
    require_boxed_git ~run:Keeper_types_profile_sandbox.Guest_local
      ~argv:[ "git"; "diff" ] base_path
  in
  check string "the actual helper output survives" "helper result\n" result.stdout;
  check string "the configured helper ran exactly once" "x"
    (read_scenario_file (Filename.concat base_path "helper-invocations"))
;;

let () =
  run
    "keeper_tool_execute_observe"
    [ ( "stage"
      , [ test_case "a clean run is kept for the caller" `Quick test_a_clean_run_is_kept_for_the_caller
        ; test_case "a non-zero run returns its status and stderr" `Quick
            test_a_non_zero_run_is_returned_with_its_stderr
        ; test_case "missing/refused receipts cannot prove a box" `Quick
            test_missing_or_refused_box_receipt_is_not_payload_evidence
        ; test_case "a run that is not the answer leaves no output files" `Quick
            test_a_run_that_is_not_the_answer_leaves_no_output_files
        ; test_case "each box refusal keeps its kind" `Quick
            test_each_box_refusal_keeps_its_kind
        ; test_case "a refusal beside an applied box is not a refusal" `Quick
            test_a_refusal_beside_an_applied_box_is_not_a_refusal
        ; test_case "no box is unavailable without dispatching" `Quick
            test_no_box_is_unavailable_without_dispatching
        ; test_case "a refused dispatch is unavailable under its tag" `Quick
            test_a_refused_dispatch_is_unavailable_under_its_tag
        ] )
    ; ( "execution-settlement"
      , [ test_case "guest-local failure returns its partial execution once" `Quick
            test_guest_local_failure_returns_the_execution_once
        ; test_case "successful boxed results are not reexecuted" `Quick
            test_successful_boxed_results_are_not_reexecuted
        ; test_case "observed output files survive authorization without a second child" `Quick
            test_observed_capture_is_returned_without_second_child
        ; test_case "effect request waits for permission before any execution" `Quick
            test_explicit_effect_request_enters_gate_without_observe_or_write
        ; test_case "unverified microVM guest_local reaches the judge without running" `Quick
            test_unverified_microvm_guest_local_reaches_the_judge_without_running
        ; test_case "approved effect replay consumes one exact grant" `Quick
            test_approved_effect_replay_consumes_one_exact_grant
        ; test_case "effect-capable auto request waits and runs once after approval" `Quick
            test_effect_capable_auto_request_waits_and_runs_once_after_approval
        ; test_case "git diff keeps changed and unchanged exit statuses" `Quick
            test_git_diff_nonzero_is_a_result_without_judge
        ; test_case "Observe payload failure returns without effect authorization" `Quick
            test_observe_failure_returns_without_effect_authorization
        ; test_case "manual approval does not prepare identity" `Quick
            test_manual_approval_does_not_prepare_identity
        ] )
    ; ( "git-effect-scenarios"
      , [ test_case "ordinary Git status uses one observation without Judge" `Quick
            test_git_status_uses_observation_without_judge
        ; test_case "Git argv and shell reads use one box without a Judge" `Quick
            test_git_reads_use_the_box_without_a_judge_or_replay
        ; test_case "Git output and reflog changes retain their actual effects" `Quick
            test_git_output_and_reflog_effects_are_executed_once
        ; test_case "repository-configured Git helper executes exactly once" `Quick
            test_repository_configured_git_helper_is_not_assumed_readonly
        ] )
    ]
;;
