(* Real Execute owner -> framed OpenSSH transport -> model-visible output.
   The shim behind {!Ssh_stand_in} answers the protocol; it does not claim
   Linux sandbox enforcement or execute the requested payload. *)
open Alcotest
open Masc

let save path content =
  Fs_compat.mkdir_p (Filename.dirname path);
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel content)

let lines path =
  if not (Sys.file_exists path) then [] else
  let channel = open_in path in
  Fun.protect ~finally:(fun () -> close_in channel) (fun () ->
    let rec read acc = match input_line channel with
      | line -> read (line :: acc)
      | exception End_of_file -> List.rev acc in
    read [])

let read_exact fd length =
  let bytes = Bytes.create length in
  let rec read offset =
    if offset < length then
      let count = Unix.read fd bytes offset (length - offset) in
      if count = 0 then failwith "truncated request frame" else read (offset + count) in
  read 0;
  Bytes.unsafe_to_string bytes

(* Longer than the bounded preview of a stream, which drops its middle. *)
let long_output () =
  let row = Printf.sprintf "row-%08d\n" in
  let kept = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes in
  String.concat "" (List.init (kept / String.length (row 0) + 1) row)

let stub_main () =
  let request_log = Sys.argv.(2) and response_kind = Sys.argv.(3) in
  if Array.mem "--probe" Sys.argv then (
    print_endline (Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"
      ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
      ; capabilities = [Exec_ssh_protocol.observe_capability; Exec_ssh_protocol.effect_box_capability]
      ; release = None; source_identity = None; boot_id = None });
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let length = Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int in
  let frame = header ^ read_exact Unix.stdin length in
  let request, stdin = match Exec_ssh_protocol.decode_request frame with
    | Ok decoded -> decoded
    | Error error -> failwith error in
  let previous = lines request_log in
  let ordinal = List.length previous + 1 in
  let exit_code = match request.argv with
    | ["echo"; "first"] -> 3
    | ["echo"; "second"] -> 7
    | ["git"; "status"] when String.equal response_kind "exit-124" -> 124
    | ["git"; "status"] -> 0
    | "cp" :: _ -> 0
    | _ -> failwith "unexpected fixture command" in
  let row = `Assoc
      ["mode", `String (Exec_ssh_protocol.mode_to_string request.mode)
      ; "cwd", `String request.cwd
      ; "argv", `List (List.map (fun arg -> `String arg) request.argv)
      ; "stdin", `String stdin] in
  save request_log (String.concat "\n" (previous @ [Yojson.Safe.to_string row]) ^ "\n");
  if String.equal response_kind "transport-lost" then (
    print_string (String.make 100_000 'x');
    flush stdout;
    exit 255);
  let shim_refused = List.mem response_kind
      ["shim-refused-missing"; "shim-refused-invalid"; "shim-refused-recorded"; "shim-lost-child"] in
  let timed_out = String.equal response_kind "timed-out-long" in
  let trailer : Exec_ssh_protocol.trailer =
    { v = request.v; exit = (if shim_refused || timed_out then None else Some exit_code)
    ; signal = (if timed_out then Some 15 else None)
    ; timed_out
    ; shim_error = (if shim_refused then Some "fixture shim refusal" else None)
    ; observed_syscalls = [] } in
  let serialized = match response_kind with
    | "recorded" | "exit-124" | "recorded-long" | "timed-out-long" ->
        Exec_ssh_protocol.render_trailer
          ~execution_receipt:{ mode = request.mode; boundary = Sandbox_applied } trailer
    | "refused-sockets" ->
        Exec_ssh_protocol.render_trailer
          ~execution_receipt:{ mode = request.mode; boundary = Sandbox_applied }
          { trailer with observed_syscalls = [41; 41] }
    | "missing" -> Exec_ssh_protocol.render_trailer trailer
    | "shim-refused-missing" -> Exec_ssh_protocol.render_trailer trailer
    | "shim-refused-recorded" ->
        Exec_ssh_protocol.render_trailer
          ~execution_receipt:{ mode = request.mode; boundary = Refused } trailer
    | "shim-lost-child" ->
        Exec_ssh_protocol.render_trailer
          ~execution_receipt:{ mode = request.mode; boundary = Child_ack_unavailable } trailer
    | "shim-refused-invalid" ->
        "\x1e" ^ Yojson.Safe.to_string (`Assoc ["masc_exec_result", `Assoc
          ["v", `Int (Exec_ssh_protocol.int_of_major request.v)
          ; "exit", `Null; "signal", `Null; "timed_out", `Bool false
          ; "shim_error", `String "fixture shim refusal"; "execution_receipt", `Null]]) ^ "\x1e"
    | "invalid" ->
        "\x1e" ^ Yojson.Safe.to_string (`Assoc ["masc_exec_result", `Assoc
          ["v", `Int (Exec_ssh_protocol.int_of_major request.v)
          ; "exit", `Int exit_code; "signal", `Null; "timed_out", `Bool false
          ; "shim_error", `Null; "execution_receipt", `Null]]) ^ "\x1e"
    | _ -> failwith "unknown response fixture" in
  if List.mem response_kind ["recorded-long"; "timed-out-long"]
  then print_string (long_output ())
  else Printf.printf "fixture-call-%d\n" ordinal;
  Printf.eprintf "fixture-stderr-%d\n%s" ordinal serialized;
  exit (if shim_refused then 1 else 0)

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:"")) f

(* [on_dial] is shell text that every ssh runs first. *)
let with_workspace ?(private_home = false) ?on_dial ~response_kind f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_deps.init_eio_clock ~sw env;
  Process_eio.init ~cwd_default:(Eio.Stdenv.fs env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  let base_path = Filename.temp_file "execute-shim-owner-" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  Eio.Switch.on_release sw (fun () ->
    Process_eio.reset_for_testing ();
    Keeper_approval_queue.For_testing.reset_runtime_state ();
    Fs_compat.remove_tree base_path);
  let config = Workspace.default_config base_path in
  let name = "receipt-owner" in
  let meta = match Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String name; "trace_id", `String "receipt-owner-trace"]) with
    | Error error -> fail error
    | Ok meta -> { meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh } in
  (* An approval is delivered to a Keeper that exists. *)
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error error -> fail error);
  let cwd = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p cwd;
  save (Filename.concat base_path ".masc/config/keepers/receipt-owner.toml")
    "[keeper]\ninstructions = \"isolated receipt fixture\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = \"fixture\"\nobservation_run = \"observe\"\n";
  save (Filename.concat base_path ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml Exec_ssh_endpoint.
      { name = "fixture"; host = "fixture.invalid"; user = "masc"
      ; port = default_port
      ; identity_file = default_identity_file ~name:"fixture"
      ; known_hosts_file = default_known_hosts_file ~name:"fixture"
      ; remote_root = "/srv/masc/playground"; connect_timeout_sec = 1
      ; max_concurrent_sessions = 1; env_allowlist = []
      ; channel = Exec_ssh_endpoint.Shell; tenant = None
      ; private_home
      ; allowed_paths = [] });
  Ssh_stand_in.save_registered_keys ~base_path;
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> () | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  (match Keeper_gate_mode.set config ~actor:"fixture" Keeper_gate_mode.Auto_judge with
   | Ok _ -> () | Error error -> fail error);
  let bin_dir = Filename.concat base_path "bin" in
  let request_log = Filename.concat base_path "requests.jsonl" in
  let executable = if Filename.is_relative Sys.executable_name
    then Filename.concat (Sys.getcwd ()) Sys.executable_name else Sys.executable_name in
  let (_ : string) =
    Ssh_stand_in.install ?on_dial ~dir:bin_dir
      ~shim:(Printf.sprintf "#!/bin/sh\nexec %s --ssh-receipt-stub %s %s \"$@\"\n"
        (Filename.quote executable) (Filename.quote request_log) (Filename.quote response_kind)) () in
  with_env "PATH" (bin_dir ^ ":" ^ Option.value (Sys.getenv_opt "PATH") ~default:"") @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let run ?(rewrite = Keeper_shell_tool_command.refuse_reserved_command) ?gate_grant ?replay_gate_input
        ?(cwd = cwd) ?(fields = []) ~always_allow argv =
    Keeper_tool_execute_runtime.handle_tool_execute_with_outcome ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:rewrite ?gate_grant ?replay_gate_input
      ~turn_sandbox_factory:None ~config ~meta:{ meta with always_allow = Some always_allow }
      ~args:(`Assoc (["argv", `List (List.map (fun arg -> `String arg) argv)
                     ; "cwd", `String cwd] @ fields)) () in
  let execute ~always_allow argv =
    let execution = run ~always_allow argv in
    (match execution.disposition with
     | Tool_result.Completed () -> ()
     | Failed _ | Deferred _ -> fail ("Execute did not complete: " ^ execution.raw_output));
    let evidence =
      match Keeper_tool_call_log.execution_evidence_of_metadata execution.metadata with
      | Some evidence -> evidence
      | None -> fail ("completed Execute carried no execution evidence: " ^ execution.raw_output)
    in
    (Yojson.Safe.from_string execution.raw_output, evidence) in
  Ssh_stand_in.as_server ~sw (fun () ->
    f execute (fun () -> List.map Yojson.Safe.from_string (lines request_log)) run base_path)

let field name value = Yojson.Safe.Util.member name value
let text name value = field name value |> Yojson.Safe.Util.to_string
let integer name value = field name value |> Yojson.Safe.Util.to_int

let single_receipt evidence =
  let shim = field "shim_execution_evidence" evidence in
  check string "the ledger evidence records receipt observations" "recorded" (text "status" shim);
  match field "receipts" shim with
  | `List [receipt] -> receipt
  | other -> fail ("expected exactly one per-call receipt: " ^ Yojson.Safe.to_string other)

let assert_payload ~ordinal ~exit_code (payload, evidence) =
  check bool "payload success follows process exit" (exit_code = 0)
    (field "ok" payload |> Yojson.Safe.Util.to_bool);
  check int "actual remote process outcome survives" exit_code
    (field "status" payload |> integer "code");
  check string "exit outcome kind survives" "exit" (field "status" payload |> text "kind");
  check bool "the child exit survives in command evidence" true
    (Yojson.Safe.equal (field "command_result" evidence) (field "status" payload));
  check bool "a child exit does not claim the deadline fired" true (field "timeout" payload = `Null);
  check string "both streams belong to this call"
    (Printf.sprintf "fixture-call-%d\nfixture-stderr-%d\n" ordinal ordinal)
    (text "output" payload);
  check string "the model is told that both streams are whole" "complete"
    (text "output_completeness" payload);
  check int "ledger sees the bytes compared at Execute's inline boundary"
    (String.length (text "output" payload))
    (integer "compared_output_bytes" evidence);
  check bool "this small Execute was not stored by its handler" false
    (field "handler_stored" evidence |> Yojson.Safe.Util.to_bool);
  check bool "the model sees neither measurement" true
    (field "compared_output_bytes" payload = `Null
     && field "handler_stored" payload = `Null);
  check bool "the model still reads its location observation" true
    (match field "execution_location" payload |> field "scope" with
     | `String _ -> true
     | _ -> false);
  (* #32799: the network the command ran under is read beside its exit, as a
     failed Execute already shows it. *)
  check (option string) "the model reads the network mode the call ran under"
    (Some "inherit")
    (field "network_mode" payload |> Yojson.Safe.Util.to_string_option);
  List.iter (fun name ->
    check string (name ^ " is recorded as evidence") "remote_ssh" (text name evidence);
    check bool (name ^ " is not sent to the model") true (field name payload = `Null))
    ["requested_sandbox"; "via"; "sandbox_profile"]

let test_each_owner_call_retains_only_its_own_receipt () =
  with_workspace ~response_kind:"recorded" @@ fun execute requests _run _base_path ->
  let first = execute ~always_allow:true ["echo"; "first"] in
  let second = execute ~always_allow:true ["echo"; "second"] in
  List.iter (fun (ordinal, exit_code, ((payload, evidence) as result)) ->
    assert_payload ~ordinal ~exit_code result;
    let receipt = single_receipt evidence in
    check string "receipt is observed" "observed" (text "status" receipt);
    check string "unboxed effect receipt is preserved" "effect" (field "receipt" receipt |> text "mode");
    check string "effect receipt retains its reported plan" "unrestricted" (field "receipt" receipt |> text "plan");
    check int "each receipt has its own exit" exit_code (field "outcome" receipt |> integer "exit");
    check bool "one usual effect receipt is not sent to the model" true
      (field "shim_execution_evidence" payload = `Null))
    [1, 3, first; 2, 7, second];
  check (list string) "two separate owner calls reached transport" ["effect"; "effect"]
    (List.map (text "mode") (requests ()))

let test_observe_result_is_reused_by_actual_owner () =
  List.iter (fun (response_kind, exit_code) ->
    with_workspace ~private_home:true ~response_kind @@ fun execute requests _run _base_path ->
    let (payload, evidence) as result = execute ~always_allow:false ["git"; "status"] in
    assert_payload ~ordinal:1 ~exit_code result;
    let receipt = single_receipt evidence |> field "receipt" in
    check string "actual observation mode survives owner settlement" "observe" (text "mode" receipt);
    check string "reported box boundary survives" "sandbox_applied" (text "boundary" receipt);
    check bool "an Observe receipt still reaches the model" true
      (Yojson.Safe.equal
         (field "shim_execution_evidence" evidence)
         (field "shim_execution_evidence" payload));
    check (list string) "completed Observe was not dispatched again as Effect" ["observe"]
      (List.map (text "mode") (requests ())))
    [ "recorded", 0; "exit-124", 124 ]

(* The program can hide its network error and exit 0, so the refused calls are
   what tells the Keeper why the answer is empty. A receipt that recorded none
   does not claim there were none. *)
let test_refused_socket_calls_reach_the_model () =
  List.iter (fun (response_kind, refused) ->
    with_workspace ~private_home:true ~response_kind @@ fun execute _requests _run _base_path ->
    let (payload, _) as result = execute ~always_allow:false ["git"; "status"] in
    assert_payload ~ordinal:1 ~exit_code:0 result;
    check (option int) (response_kind ^ ": the model reads what was recorded") refused
      (single_receipt payload |> field "outcome" |> field "refused_socket_calls"
       |> Yojson.Safe.Util.to_int_option))
    ["refused-sockets", Some 2; "recorded", None]

let test_unavailable_receipt_does_not_erase_process_result () =
  List.iter (fun (response_kind, reason) ->
    with_workspace ~response_kind @@ fun execute requests _run _base_path ->
    let (payload, evidence) as result = execute ~always_allow:true ["echo"; "first"] in
    assert_payload ~ordinal:1 ~exit_code:3 result;
    let receipt = single_receipt evidence in
    check bool "an unavailable receipt still reaches the model" true
      (Yojson.Safe.equal
         (field "shim_execution_evidence" evidence)
         (field "shim_execution_evidence" payload));
    check string "receipt availability is explicit" "unavailable" (text "status" receipt);
    check string "exact receipt failure survives" reason (text "reason" receipt);
    check bool "no receipt was invented from the requested mode" true (field "receipt" receipt = `Null);
    check int "receipt absence never causes another dispatch" 1 (List.length (requests ())))
    ["missing", "peer_receipt_missing"; "invalid", "invalid_receipt"]

let with_stream_end f =
  let recorded = ref [] in
  Keeper_keepalive_signal.register_record_execute_stream_end
    (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~status -> recorded := status :: !recorded);
  Fun.protect
    ~finally:(fun () ->
      Keeper_keepalive_signal.register_record_execute_stream_end
        (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~status:_ -> ()))
    (fun () -> f recorded)

let test_box_observation_stream_hides_unapproved_content () =
  with_workspace ~private_home:true ~response_kind:"recorded" @@ fun execute _requests _run _base_path ->
  let events = ref [] in
  Keeper_keepalive_signal.register_record_execute_stream_start
    (fun ~keeper_name:_ ~stream_id ~task_id:_ ~command ->
      events := `Opened (stream_id, command) :: !events);
  Keeper_keepalive_signal.register_record_execute_stream_end
    (fun ~keeper_name:_ ~stream_id ~task_id:_ ~status ->
      events := `Closed (stream_id, status) :: !events);
  Keeper_keepalive_signal.register_record_execute_stream_chunk
    (fun ~keeper_name:_ ~stream_id ~stream:_ chunk ->
      events := `Chunk (stream_id, chunk) :: !events);
  Fun.protect
    ~finally:(fun () ->
      Keeper_keepalive_signal.register_record_execute_stream_start
        (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:_ -> ());
      Keeper_keepalive_signal.register_record_execute_stream_end
        (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~status:_ -> ());
      Keeper_keepalive_signal.register_record_execute_stream_chunk
        (fun ~keeper_name:_ ~stream_id:_ ~stream:_ _ -> ()))
    (fun () ->
      ignore (execute ~always_allow:false ["git"; "status"]);
      match List.rev !events with
      | `Opened (gate_id, "[gate observation]") :: `Closed (closed_id, status)
        :: `Opened (effect_id, command) :: rest ->
        check int "the observation stream closes its own id" gate_id closed_id;
        check bool "the authorized stream has its own identity" true (gate_id <> effect_id);
        check bool "the authorized command is visible only after the gate" true
          (String_util.contains_substring command "git");
        check string "only the observation phase ended" "gate_observation" (text "phase" status);
        check string "the close does not claim effect completion" "observation_ended" (text "outcome" status);
        check bool "the observation stream did not publish output" false
          (List.exists (function `Chunk (id, _) -> id = gate_id | `Opened _ | `Closed _ -> false) rest);
        check bool "authorized output is eventually visible" true
          (List.exists (function `Chunk (id, _) -> id = effect_id | `Opened _ | `Closed _ -> false) rest)
      | _ -> fail "observation did not open and close separately before authorization")

let test_cancelled_box_observation_closes_unknown () =
  with_workspace ~private_home:true ~response_kind:"recorded" @@ fun _execute _requests run _base_path ->
  with_stream_end @@ fun recorded ->
  let command = ref None in
  Fun.protect
    ~finally:(fun () ->
      Keeper_keepalive_signal.register_record_execute_stream_start
        (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:_ -> ()))
    (fun () ->
      let cancelled =
        try
          Eio.Cancel.sub (fun context ->
            Keeper_keepalive_signal.register_record_execute_stream_start
              (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:label ->
                command := Some label;
                Eio.Cancel.cancel context Exit;
                Eio.Fiber.check ());
            ignore (run ~always_allow:false ["git"; "status"]));
          false
        with Eio.Cancel.Cancelled _ -> true
      in
      check bool "cancellation propagates" true cancelled;
      check (option string) "only a fixed label was published" (Some "[gate observation]") !command;
      check (list string) "cancellation closes the observation as unknown" ["unknown"]
        (List.map (text "outcome") !recorded);
      check (list string) "the closed phase is explicit" ["gate_observation"]
        (List.map (text "phase") !recorded))

let test_non_eio_rejection_closes_stream () =
  with_workspace ~response_kind:"recorded" @@ fun _execute _requests run _base_path ->
  with_stream_end @@ fun recorded ->
  Keeper_tool_execute_runtime.For_testing.dispatch_override := Some (fun () ->
    Error (Keeper_tooling.Execute_shell_ir.Gate_reject "fixture rejection"));
  Fun.protect
    ~finally:(fun () -> Keeper_tool_execute_runtime.For_testing.dispatch_override := None)
    (fun () ->
      let result = Eio_unix.run_in_systhread (fun () ->
        check bool "the handler is outside an Eio fiber" true
          (Fs_compat.execution_context () = Fs_compat.Non_eio);
        run ~always_allow:true ["echo"; "first"]) in
      check bool "the original rejection remains visible" true
        (match result.disposition with
         | Tool_result.Failed Tool_result.Runtime_failure -> true
         | Completed _ | Deferred _ | Failed _ -> false);
      check (list string) "the rejected stream closes exactly once" ["gate_reject"]
        (List.map (text "rejected") !recorded))

(* The client may have made the same call again by then. *)
let test_a_withdrawn_command_is_not_sent () =
  with_workspace ~response_kind:"recorded" @@ fun _execute requests run _base_path ->
  with_stream_end @@ fun recorded ->
  let call = Runtime_tool_withdrawal.create () in
  Runtime_tool_withdrawal.withdraw call;
  let result =
    Runtime_tool_withdrawal.during call (fun () -> run ~always_allow:true ["echo"; "first"]) in
  check bool "the command is known not to have run" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  check int "no request was dispatched" 0 (List.length (requests ()));
  check (list string) "the stream says why it ends" ["withdrawn"]
    (List.map (text "rejected") !recorded)

(* The client takes the call back while the Gate has the command in its box. The
   command has run then: an answer that it did not would have it made again. *)
let test_a_withdrawn_call_keeps_the_result_of_its_box () =
  with_workspace ~private_home:true ~response_kind:"recorded" @@ fun _execute requests run _base_path ->
  let call = Runtime_tool_withdrawal.create () in
  Keeper_keepalive_signal.register_record_execute_stream_start
    (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:_ -> Runtime_tool_withdrawal.withdraw call);
  let result =
    Fun.protect
      ~finally:(fun () ->
        Keeper_keepalive_signal.register_record_execute_stream_start
          (fun ~keeper_name:_ ~stream_id:_ ~task_id:_ ~command:_ -> ()))
      (fun () ->
        Runtime_tool_withdrawal.during call (fun () -> run ~always_allow:false ["git"; "status"])) in
  check bool "the client took the call back" true (Runtime_tool_withdrawal.is_withdrawn call);
  check (list string) "the command ran once, in the box" ["observe"]
    (List.map (text "mode") (requests ()));
  check bool "its result is told" true
    (match result.disposition with
     | Tool_result.Completed () -> true
     | Deferred _ | Failed _ -> false)

let check_unknown_command ?(kind = "unknown") (result : Keeper_tool_execution.t) =
  match Keeper_tool_call_log.execution_evidence_of_metadata result.metadata with
  | Some evidence ->
    check string "no process exit was observed" kind
      (field "command_result" evidence |> text "kind")
  | None -> fail "dispatch evidence was lost"

let test_unsent_request_is_proven_pre_effect () =
  with_workspace ~response_kind:"recorded" @@ fun _execute requests run _base_path ->
  with_stream_end @@ fun recorded ->
  let rewrite = function
    | Masc_exec.Shell_ir.Simple stage ->
      let literal = Masc_exec.Shell_ir.Lit ("value", Masc_exec.Shell_ir.default_meta) in
      Ok (Masc_exec.Shell_ir.Simple { stage with env = ["NOT_ALLOWLISTED", literal] })
    | Masc_exec.Shell_ir.Pipeline _ | Masc_exec.Shell_ir.Sequence _ ->
      Error "fixture expected a single stage"
  in
  let result = run ~rewrite ~always_allow:true ["echo"; "first"] in
  check bool "unsent request has a pre-effect failure" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  check int "no request was dispatched" 0 (List.length (requests ()));
  let payload = match result.data with Some data -> data | None -> fail "missing typed data" in
  check_unknown_command result;
  check string "result does not invent a child exit" "request_not_sent"
    (field "status" payload |> text "outcome");
  check (list string) "stream reports the same observation" ["request_not_sent"]
    (List.map (text "outcome") !recorded)

let test_unknown_effect_survives_output_persistence_failure () =
  with_workspace ~response_kind:"transport-lost" @@ fun _execute requests run base_path ->
  with_stream_end @@ fun recorded ->
  let store = Tool_blob_store.create ~base_path in
  save (Tool_blob_store.root_dir store) "not a directory";
  let result = run ~always_allow:true ["echo"; "first"] in
  check int "one request reached the transport" 1 (List.length (requests ()));
  check bool "failed persistence cannot prove the remote effect" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  let payload = Yojson.Safe.from_string result.raw_output in
  check_unknown_command ~kind:"effect_unknown" result;
  check string "output persistence failed" "execute_output_externalization_failed" (text "code" payload);
  check string "synthetic exit is not a process outcome" "unknown" (field "status" payload |> text "outcome");
  check bool "the error names the uncertainty" true
    (String_util.contains_substring (text "error" payload) "unconfirmed");
  check (list string) "stream reports the same observation" ["unknown"]
    (List.map (text "outcome") !recorded)

let capture_files ~base_path =
  Sys.readdir (Keeper_execute_output_files.capture_directory ~base_path) |> Array.to_list

let test_transport_loss_is_unknown_without_replay () =
  with_workspace ~response_kind:"transport-lost" @@ fun _execute requests run base_path ->
  with_stream_end @@ fun recorded ->
  let result = run ~always_allow:true ["echo"; "first"] in
  check int "one request reached the transport" 1 (List.length (requests ()));
  check bool "transport loss is not a process exit" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Effect_outcome_unknown -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  let payload = match result.data with Some data -> data | None -> fail "missing typed data" in
  check_unknown_command ~kind:"effect_unknown" result;
  check string "no exit status is invented" "unknown" (field "status" payload |> text "outcome");
  check bool "message warns the remote effect may have happened" true
    (String_util.contains_substring result.raw_output "may have happened");
  check (list string) "the files of a result nobody publishes are gone" []
    (capture_files ~base_path);
  check (list string) "stream reports the same observation" ["unknown"]
    (List.map (text "outcome") !recorded)

(* The connection never opened. The Keeper reads that nothing was sent, not
   that its command may have run, and goes on with its turn. *)
let test_a_connection_that_never_opened_sent_nothing () =
  with_workspace ~on_dial:"echo 'connection refused' >&2\nexit 255" ~response_kind:"recorded"
  @@ fun _execute requests run _base_path ->
  with_stream_end @@ fun recorded ->
  let result = run ~always_allow:true ["echo"; "first"] in
  check int "no request reached the endpoint" 0 (List.length (requests ()));
  check bool "it is a pre-effect failure" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  check bool "it does not end the turn" false
    (Keeper_tool_failure_boundary.ends_turn Keeper_tool_descriptor.Tool_execute
       result.failure_effect_disposition);
  let payload = match result.data with Some data -> data | None -> fail "missing typed data" in
  check string "the result says it was not sent" "request_not_sent"
    (field "status" payload |> text "outcome");
  check bool "the Keeper reads what ssh said" true
    (String_util.contains_substring (text "output" payload) "connection refused");
  check string "and what stopped it" "connection_not_ready"
    (match field "shim_execution_evidence" payload |> field "receipts" with
     | `List [receipt] -> text "reason" receipt
     | other -> fail ("expected exactly one receipt: " ^ Yojson.Safe.to_string other));
  check (list string) "the stream reports the same observation" ["request_not_sent"]
    (List.map (text "outcome") !recorded)

(* No receipt, a receipt that does not decode, or one that says the shim lost
   sight of the child after it forked: none of them proves nothing ran. *)
let test_shim_refusal_is_not_a_child_exit () =
  List.iter (fun response_kind ->
    with_workspace ~response_kind @@ fun _execute requests run _base_path ->
    with_stream_end @@ fun recorded ->
    let result = run ~always_allow:true ["echo"; "first"] in
    check int "one request reached the shim" 1 (List.length (requests ()));
    check bool "shim refusal does not invent a child exit" true
      (match result.disposition, result.failure_effect_disposition with
       | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Effect_outcome_unknown -> true
       | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
    let payload = match result.data with Some data -> data | None -> fail "missing typed data" in
    check string "the result reports uncertainty" "unknown" (field "status" payload |> text "outcome");
    check (list string) "the stream reports the same observation" ["unknown"]
      (List.map (text "outcome") !recorded))
    ["shim-refused-missing"; "shim-refused-invalid"; "shim-lost-child"]

(* The shim's receipt says it stopped before the program started (a missing
   working directory, most often). The Keeper reads the reason and goes on with
   its turn instead of being told the command may have run. *)
let test_recorded_shim_refusal_proves_nothing_ran () =
  with_workspace ~response_kind:"shim-refused-recorded" @@ fun _execute requests run _base_path ->
  with_stream_end @@ fun recorded ->
  let result = run ~always_allow:true ["echo"; "first"] in
  check int "one request reached the shim" 1 (List.length (requests ()));
  check bool "a refusal before start is pre-effect" true
    (match result.disposition, result.failure_effect_disposition with
     | Tool_result.Failed Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect -> true
     | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false);
  check bool "it does not end the turn" false
    (Keeper_tool_failure_boundary.ends_turn Keeper_tool_descriptor.Tool_execute
       result.failure_effect_disposition);
  check bool "the Keeper reads the shim's reason" true
    (String_util.contains_substring result.raw_output "nothing ran: fixture shim refusal");
  let payload = match result.data with Some data -> data | None -> fail "missing typed data" in
  check_unknown_command result;
  check string "the result says refused" "refused" (field "status" payload |> text "outcome");
  check (list string) "the stream reports the same observation" ["refused"]
    (List.map (text "outcome") !recorded)

let store ~base_path content =
  Agent_core_sha256.to_hex
    (Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
       ~bytes:content ~mime:"text/plain").sha256

let stdin_result sha256 = ["stdin_result", `String sha256]

(* Longer than one page of keeper_artifact_read, which is what the Keeper
   would otherwise page through. *)
let long_result = String.concat "\n" (List.init 20_000 (Printf.sprintf "row-%d"))

(* A command that names the stored result as its stdin reads what this one
   printed, so the store holds all of it: in the box as outside it, and up to
   the time limit when one stopped the command. *)
let test_a_long_output_is_stored_whole () =
  let printed = long_output () in
  List.iter (fun (response_kind, mode, always_allow, stopped) ->
    with_workspace ~private_home:true ~response_kind @@ fun execute requests _run base_path ->
    let payload, evidence = execute ~always_allow ["git"; "status"] in
    let label detail = Printf.sprintf "%s, %s: %s" response_kind mode detail in
    check (list string) (label "the command ran once") [mode] (List.map (text "mode") (requests ()));
    check bool (label "the time limit is named when it stopped the command") stopped
      (field "timeout" payload <> `Null);
    let command = field "command_result" evidence in
    if stopped then (
      check string (label "the result identifies the deadline") "timeout" (text "kind" command);
      check string (label "the default limit was applied") "default" (text "source" command);
      check (float 0.) (label "the same deadline is reported with the stored output")
        Keeper_tool_execute_input.default_timeout_sec
        (field "limit_sec" command |> Yojson.Safe.Util.to_float))
    else
      check bool (label "the command exit survives output storage") true
        (Yojson.Safe.equal command (field "status" payload));
    check string (label "the model is told that both streams are whole") "complete"
      (text "output_completeness" payload);
    check (list (pair string int)) (label "the stored stream is every byte the command printed")
      [store ~base_path printed, String.length printed]
      (Tool_output.normalized_artifact_refs_in_json (field "stdout_artifact" payload)
       |> List.map (fun (reference : Tool_output.artifact_ref) ->
            Agent_core_sha256.to_hex reference.sha256, reference.bytes));
    check (list string) (label "its files are released once the result is stored") []
      (capture_files ~base_path))
    [ "recorded-long", "effect", true, false
    ; "recorded-long", "observe", false, false
    ; "timed-out-long", "effect", true, true
    ; "timed-out-long", "observe", false, true ]

let test_a_stored_result_is_the_commands_stdin () =
  with_workspace ~private_home:true ~response_kind:"recorded" @@ fun _execute requests run base_path ->
  let fields = stdin_result (store ~base_path long_result) in
  ignore (run ~fields ~always_allow:false ["git"; "status"]);
  ignore (run ~fields ~always_allow:true ["echo"; "first"]);
  ignore (run ~always_allow:true ["echo"; "second"]);
  check (list (pair string string)) "both modes read all of it, and a call that names none reads nothing"
    ["observe", long_result; "effect", long_result; "effect", ""]
    (List.map (fun row -> text "mode" row, text "stdin" row) (requests ()))

let test_a_call_without_its_stored_result_runs_nothing () =
  with_workspace ~response_kind:"recorded" @@ fun _execute requests run base_path ->
  let maximum = Masc_exec.Exec_dispatch.max_sandbox_stdin_bytes in
  let too_large = String.init (maximum + 1) (fun i -> Char.chr (65 + (i mod 23))) in
  let oversized = store ~base_path too_large in
  let corrupt = store ~base_path "original bytes" in
  let directory = Tool_blob_store.root_dir (Tool_blob_store.create ~base_path) in
  save (Filename.concat (Filename.concat directory (String.sub corrupt 0 2)) corrupt)
    "unrelated bytes";
  let read args =
    match Keeper_artifact_read.handle_with_page ~base_path ~args with
    | _, Some page ->
      check string "read the original result" oversized (Agent_core_sha256.to_hex page.sha256);
      check int "the page has the original size" (String.length too_large) page.total_bytes;
      check bool "a partial page makes progress" true (not page.eof && page.next_offset > page.offset);
      check string "a bounded slice of the stored bytes"
        (String.sub too_large page.offset (page.next_offset - page.offset)) page.content;
      page
    | _, None -> fail "the suggested arguments did not yield a page"
  in
  List.iter (fun (code, class_, sha256, argv) ->
    let result = run ~fields:(stdin_result sha256) ~always_allow:false argv in
    let output = Yojson.Safe.from_string result.raw_output in
    check string "the refusal names its cause" code (text "code" output);
    if String.equal sha256 oversized then (
      check int "command limit" maximum (integer "max_stdin_bytes" output);
      check int "reported size" (String.length too_large) (integer "total_bytes" output);
      let first = read (field "first_page" output) in
      check int "starts at the beginning" 0 first.offset;
      let second = read (`Assoc ["sha256", `String sha256; "offset", `Int first.next_offset]) in
      check int "same position on continuation" first.next_offset second.offset)
    else
      check bool "no page suggested for this refusal" true (field "first_page" output = `Null);
    check bool (code ^ " is refused before the Gate is asked") true
      (match result.disposition, result.failure_effect_disposition with
       | Tool_result.Failed actual, Tool_result.Proven_pre_effect -> actual = class_
       | (Tool_result.Completed _ | Deferred _ | Failed _), _ -> false))
    [ "stored_result_not_found", Tool_result.Workflow_rejection, String.make 64 'a', ["echo"; "first"]
    ; "stored_result_unreadable", Tool_result.Runtime_failure, corrupt, ["echo"; "first"]
    ; "stored_result_too_large", Tool_result.Policy_rejection, oversized, ["echo"; "first"]
    ; "tool_command_reads_no_stdin", Tool_result.Policy_rejection, store ~base_path "rows", ["masc"; "board"; "list"] ];
  check int "nothing was dispatched" 0 (List.length (requests ()))

(* The approver reads the request long before the command runs. What the
   command reads then is what the request showed, and the blob sweep finds the
   reference that keeps it. *)
let test_an_approved_call_reads_the_stored_result_it_named () =
  with_workspace ~response_kind:"recorded" @@ fun _execute requests run base_path ->
  let get show = function Ok value -> value | Error error -> fail (show error) in
  ignore (Keeper_gate_mode.set (Workspace.default_config base_path) ~actor:"fixture" Keeper_gate_mode.Manual
          |> get Fun.id);
  let sha256 = store ~base_path long_result in
  let fields = ("intent", `String "request_effect") :: stdin_result sha256 in
  let asked = run ~fields ~always_allow:false ["echo"; "first"] in
  check bool "the call waits for an approval" true
    (match asked.disposition with
     | Tool_result.Deferred _ -> true
     | Completed _ | Failed _ -> false);
  let entry =
    match Keeper_approval_queue.list_pending_entries_for_workspace ~base_path
          |> get Keeper_approval_queue_result.storage_error_to_string with
    | [entry] -> entry
    | entries -> failf "expected one pending approval, got %d" (List.length entries) in
  check (list (pair string int)) "the request carries the store's reference to its input"
    [sha256, String.length long_result]
    (Tool_output.normalized_artifact_refs_in_json entry.input
     |> List.map (fun (reference : Tool_output.artifact_ref) ->
          Agent_core_sha256.to_hex reference.sha256, reference.bytes));
  check bool "the request names this host's folder and not the endpoint's, as stored approvals do" false
    (String.starts_with ~prefix:"/srv/masc/playground" (text "cwd" entry.input));
  ignore (Keeper_approval_queue.resolve_with_policy ~base_path ~id:entry.id
            ~decision:Keeper_approval_queue_rules_types.Decision.Approve
            ~source:Keeper_approval_queue_rules_types.Human_operator ()
          |> get Keeper_approval_queue.resolve_error_to_string);
  let gate_grant =
    Keeper_gate.cycle_grant_of_resolution
      { Keeper_event_queue.approval_id = entry.id
      ; decision = Keeper_event_queue.Hitl_approved
      ; channel = Keeper_continuation_channel.unrouted "stored stdin fixture" }
    |> Option.get in
  let approved = run ~gate_grant ~replay_gate_input:entry.input ~fields ~always_allow:false ["echo"; "first"] in
  check bool "the approved call completes" true
    (match approved.disposition with
     | Tool_result.Completed () -> true
     | Failed _ | Deferred _ -> false);
  check (list (pair string string)) "it ran once and read what the request named"
    ["effect", long_result]
    (List.map (fun row -> text "mode" row, text "stdin" row) (requests ()))

(* The command runs in the Keeper's folder on the endpoint, and a path it writes
   relative to that folder is read there. Beside a checkout lies the Keeper's
   own root. Beside the root lies another Keeper, so that path is refused
   before anything is sent. *)
let test_a_relative_path_is_read_from_the_endpoint_folder () =
  with_workspace ~response_kind:"recorded" @@ fun _execute requests run _base_path ->
  let copy_to target =
    run ~cwd:"checkout" ~always_allow:true ["cp"; "notes.txt"; target] in
  let own = copy_to "../notes.txt" in
  check bool ("a path in the Keeper's own root runs: " ^ own.raw_output) true
    (match own.disposition with
     | Tool_result.Completed () -> true
     | Failed _ | Deferred _ -> false);
  let foreign = copy_to "../../another-keeper/notes.txt" in
  check bool ("a path in another Keeper's root is the caller's refusal: " ^ foreign.raw_output) true
    (match foreign.disposition with
     | Tool_result.Failed Tool_result.Policy_rejection -> true
     | Failed _ | Completed () | Deferred _ -> false);
  check bool "it is refused before any effect" true
    (foreign.failure_effect_disposition = Tool_result.Proven_pre_effect);
  check (list string) "only the first one reached the endpoint, in its folder there"
    ["/srv/masc/playground/receipt-owner/checkout"]
    (List.map (text "cwd") (requests ()))

(* A call that waits for no approval runs once, in the box that only observes,
   and what it answers there is the result. That run is judged by the same
   names. *)
let test_an_observed_run_reads_a_relative_path_the_same_way () =
  with_workspace ~private_home:true ~response_kind:"recorded" @@ fun _execute requests run _base_path ->
  List.iter
    (fun target ->
      ignore (run ~cwd:"checkout" ~always_allow:false ["cp"; "notes.txt"; target]))
    ["../notes.txt"; "../../another-keeper/notes.txt"];
  check (list (pair string string)) "only the path in the Keeper's own root was tried"
    ["observe", "/srv/masc/playground/receipt-owner/checkout"]
    (List.map (fun row -> text "mode" row, text "cwd" row) (requests ()))

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--ssh-receipt-stub"
  then stub_main ()
  else Alcotest.run "keeper_execute_shim_evidence"
    ["actual-owner", [
      test_case "each call keeps its own receipt and nonzero exit" `Quick test_each_owner_call_retains_only_its_own_receipt;
      test_case "a long output is stored whole" `Quick test_a_long_output_is_stored_whole;
      test_case "a stored result is the command's stdin" `Quick test_a_stored_result_is_the_commands_stdin;
      test_case "a call without its stored result runs nothing" `Quick test_a_call_without_its_stored_result_runs_nothing;
      test_case "an approved call reads the stored result it named" `Quick test_an_approved_call_reads_the_stored_result_it_named;
      test_case "a relative path is read from the folder on the endpoint" `Quick test_a_relative_path_is_read_from_the_endpoint_folder;
      test_case "an observed run reads a relative path the same way" `Quick test_an_observed_run_reads_a_relative_path_the_same_way;
      test_case "Observe result is reused without Effect redispatch" `Quick test_observe_result_is_reused_by_actual_owner;
      test_case "refused socket calls reach the model" `Quick test_refused_socket_calls_reach_the_model;
      test_case "missing and malformed receipts preserve exit and streams" `Quick test_unavailable_receipt_does_not_erase_process_result;
      test_case "boxed observation publishes no unapproved content" `Quick test_box_observation_stream_hides_unapproved_content;
      test_case "cancelled boxed observation closes unknown" `Quick test_cancelled_box_observation_closes_unknown;
      test_case "non-Eio rejection closes stream" `Quick test_non_eio_rejection_closes_stream;
      test_case "withdrawn command is not sent" `Quick test_a_withdrawn_command_is_not_sent;
      test_case "withdrawn call keeps the result of its box" `Quick test_a_withdrawn_call_keeps_the_result_of_its_box;
      test_case "unsent request is pre-effect" `Quick test_unsent_request_is_proven_pre_effect;
      test_case "a connection that never opened sent nothing" `Quick test_a_connection_that_never_opened_sent_nothing;
      test_case "transport loss remains unknown without replay" `Quick test_transport_loss_is_unknown_without_replay;
      test_case "shim refusal never becomes a child exit" `Quick test_shim_refusal_is_not_a_child_exit;
      test_case "recorded shim refusal proves nothing ran" `Quick test_recorded_shim_refusal_proves_nothing_ran;
      test_case "lost transport and output persistence retain uncertainty" `Quick test_unknown_effect_survives_output_persistence_failure]]
