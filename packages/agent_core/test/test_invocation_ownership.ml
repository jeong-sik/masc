(** Public calls can nest in a hook. Names and a shared fiber do not give
    the nested call permission to write its parent's execution journal. *)
open Agent_core

let with_journal f =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let runtime =
    Agent.create_execution_runtime ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> Result.get_ok in
  let path = Filename.temp_file "agent-journal-owner" ".dir" in
  Sys.remove path;
  let dir = Eio.Path.(env#fs / path) in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree ~missing_ok:true dir);
  let locator = ref None in
  let store = Agent.execution_store ~runtime ~dir ~on_scope_ready:(fun current ->
    locator := Some current; Ok ()) () in
  let latest () =
    let projection =
      Agent.open_execution_projection ~runtime ~dir (Option.get !locator)
      |> Result.get_ok in
    match Agent.Execution_projection.latest_checkpoint projection with
    | Ok None -> None
    | Ok (Some current) -> Some (Checkpoint_snapshot.checkpoint current.snapshot |> Result.get_ok)
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  f ~sw ~net:env#net ~store ~latest
;;

let pause _ =
  Hooks.ElicitInput {question="which";schema=None;timeout_s=None}
;;

let create ~net ?(name="same") ?checkpoint_sink ?(options=Agent.default_options) before_turn =
  let options = {options with hooks={Hooks.empty with before_turn=Some before_turn}} in
  Agent.create ~media_store:(History.Memory_store.create ()) ~net ~options ?checkpoint_sink
    ~config:{ (Types.default_config ~model:"test-model") with name } ()
;;

let expect_pause = function
  | Error (Error.Agent (Error.InputRequired _)) -> ()
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok _ -> Alcotest.fail "expected input request"
;;

let before_failure ~sw ~net ~store action =
  let ran = ref false in
  let agent = create ~net (fun _ ->
      action ();
      ran := true;
      failwith "stop before provider") in
  (match Agent.run ~sw ~execution_store:store agent "outer" with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "hook failure should end the run");
  Alcotest.(check bool) "hook completed" true !ran
;;

let test_foreign_answer name () =
  with_journal @@ fun ~sw ~net ~store ~latest ->
  let waiting = create ~net ~name pause in
  expect_pause (Agent.run ~sw waiting "foreign");
  let pending = Option.get (Agent.pending_input waiting) in
  let accepted = ref false in
  before_failure ~sw ~net ~store (fun () ->
    accepted := Agent.provide_input waiting pending Hooks.Declined = Ok ());
  Alcotest.(check bool) "unrelated in-memory answer succeeds" true !accepted;
  Alcotest.(check bool) "the other continuation settled" true
    (Agent.pending_input waiting = None && List.length (Agent.state waiting).messages = 2);
  Alcotest.(check bool) "no foreign checkpoint in outer journal" true (latest () = None)
;;

let test_nested_pause () =
  with_journal @@ fun ~sw ~net ~store ~latest ->
  let child = create ~net pause in
  before_failure ~sw ~net ~store (fun () ->
    expect_pause (Agent.run ~sw child "inner"));
  Alcotest.(check bool) "inner call owns a wait" true (Option.is_some (Agent.pending_input child));
  Alcotest.(check bool) "unrelated nested call cannot write parent journal" true (latest () = None)
;;

let test_own_pause () =
  with_journal @@ fun ~sw ~net ~store ~latest ->
  let agent = create ~net pause in
  expect_pause (Agent.run ~sw ~execution_store:store agent "own");
  let checkpoint = Option.get (latest ()) in
  Alcotest.(check bool) "owner retains its exact request in the journal" true
    (Option.is_some checkpoint.pending_input &&
     checkpoint.pending_input = Agent.pending_input agent &&
     checkpoint.messages = (Agent.state agent).messages)
;;

let test_foreign_delegate () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let calls = ref 0 in
  let response () = incr calls; Provider_mock.text_response "delegated" [] in
  let transport = Llm_provider.Llm_transport.custom
      { complete_sync=(fun _ -> {response=Ok (response ());latency_ms=None})
      ; complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> Ok (response ())) } in
  let options = {Agent.default_options with transport=Some transport;
    provider_config=Some (Provider_mock.to_provider_config ())} in
  let invoke = ref ignore and refused = ref false in
  let parent = create ~net:env#net ~options (fun event -> !invoke (); pause event) in
  invoke := (fun () ->
    let delegate = Option.get (Tool_set.find "research" (Agent.tools parent)) in
    let foreign = create ~net:env#net (fun event ->
      refused := Result.is_error (Tool.execute delegate (`Assoc ["prompt",`String "foreign"]));
      pause event) in
    expect_pause (Agent.run ~sw foreign "inner"));
  let target = {Handoff.name="research";description="temporary";
                config=Types.default_config ~model:"test-model";tools=[]} in
  expect_pause (Agent.run_with_handoffs ~sw parent ~targets:[target] "outer");
  Alcotest.(check bool) "nested caller cannot dispatch a borrowed delegate" true !refused;
  Alcotest.(check int) "no provider call" 0 !calls
;;

let test_save_diagnostics ~refuse () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let committed = ref None and attempts = ref 0 and deny = ref false in
  let checkpoint_sink (snapshot : Agent.checkpoint_snapshot) =
    incr attempts;
    if !deny then Error "cannot save"
    else (committed := Some snapshot.checkpoint; Ok ()) in
  let agent = create ~net:env#net ~checkpoint_sink pause in
  expect_pause (Agent.run ~sw agent "input");
  let pending = Option.get (Agent.pending_input agent) in
  deny := refuse;
  Log.clear_sinks ();
  Log.set_global_level Log.Debug;
  Log.add_sink (fun _ -> failwith "log unavailable");
  let result = Fun.protect
      ~finally:(fun () -> Log.clear_sinks (); Log.set_global_level Log.Info)
      (fun () -> Agent.provide_input agent pending Hooks.Declined) in
  let saved = Option.get !committed in
  Alcotest.(check bool) "memory and storage agree" true
    (saved.pending_input = Agent.pending_input agent &&
     saved.messages = (Agent.state agent).messages);
  (match result with
   | Ok () when not refuse ->
     Alcotest.(check bool) "another reply cannot replace the durable answer" true
       (Agent.provide_input agent pending Hooks.Timeout =
         Error (Agent.Input_not_current Agent_input_request.No_pending_request))
   | Error (Agent.Input_checkpoint_failed _) when refuse ->
     Alcotest.(check bool) "the old wait survives" true (saved.pending_input = Some pending)
   | _ -> Alcotest.fail "the sink result must reach the caller");
  Alcotest.(check int) "one install and one response attempt" 2 !attempts
;;

let test_second_prompt ~wrong_first () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let runtime = Agent.create_execution_runtime ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
      |> Result.get_ok in
  let path = Filename.temp_file "handoff-restore" ".dir" in
  Sys.remove path;
  let root = Eio.Path.(env#fs / path) in
  let fresh = Eio.Path.(root / "original") and copy = Eio.Path.(root / "restart") in
  List.iter (fun dir -> Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir) [fresh;copy];
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree ~missing_ok:true root);
  let wal dir = Eio.Path.(dir / "events.v1.wal") in
  let locator = ref None and saved = ref None and calls = ref 0 in
  let checkpoint_sink (snapshot : Agent.checkpoint_snapshot) =
    if snapshot.stage = Agent.After_assistant_collected && Option.is_some !locator then (
      (* Capture the durable prefix while the root is still open. *)
      saved := Some (Checkpoint.to_string snapshot.checkpoint);
      List.iter (fun name ->
        Eio.Path.save ~create:(`Exclusive 0o600) Eio.Path.(copy / name)
          (Eio.Path.load Eio.Path.(fresh / name))) ["events.v1.wal"; "events.v1.commit"]);
    Ok () in
  let transport = Llm_provider.Llm_transport.custom
      { complete_sync=(fun _ ->
          incr calls;
          {response=Ok (Provider_mock.text_response "done" []); latency_ms=None})
      ; complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ ->
          Alcotest.fail "replay dispatched a provider") } in
  let options = {Agent.default_options with transport=Some transport;
    provider_config=Some (Provider_mock.to_provider_config ())} in
  let media_store = History.Memory_store.create () in
  let agent = Agent.create ~media_store ~net:env#net ~options ~checkpoint_sink
      ~config:(Types.default_config ~model:"test-model") () in
  let run ?execution_store agent input =
    Agent.run_with_handoffs ~sw ?execution_store ~targets:[] agent input in
  let ok = function Ok _ -> () | Error error -> Alcotest.fail (Error.to_string error) in
  ok (run agent "previous");
  let store = Agent.execution_store ~runtime ~dir:fresh ~on_scope_ready:(fun value ->
    locator := Some (Agent.execution_locator_to_yojson value); Ok ()) () in
  ok (run ~execution_store:store agent "current");
  let encoded = Option.get !locator in
  let original = Agent.execution_locator_of_yojson encoded |> Result.get_ok in
  let checkpoint = Checkpoint.of_string (Option.get !saved) |> Result.get_ok in
  let restored = Agent.resume ~net:env#net ~media_store ~options ~checkpoint ()
      |> Result.get_ok in
  let published = ref None in
  let reopen ?(after_exit=false) locator =
    let resume = if after_exit then Agent.Resume_after_writer_exit locator
      else Agent.Resume_writer_exit_unproven locator in
    Agent.execution_store ~runtime ~dir:copy ~resume
      ~on_scope_ready:(fun value ->
        published := Some (Agent.execution_locator_to_yojson value); Ok ()) () in
  let resume = reopen original in
  if wrong_first then (
    let snapshot () =
      Eio.Path.load (wal copy), Eio.Path.load Eio.Path.(copy / "events.v1.commit") in
    let before = snapshot () in
    let rejected = function
      | Error (Error.Config (Error.InvalidConfig {field="execution_store.resume";_})) -> ()
      | Error error -> Alcotest.fail (Error.to_string error)
      | Ok _ -> Alcotest.fail "mismatched prompt reopened the later journal" in
    rejected (run ~execution_store:resume restored "previous");
    let fields = Yojson.Safe.Util.to_assoc encoded in
    let prompt = Yojson.Safe.Util.to_assoc (List.assoc "prompt" fields) in
    let body = List.remove_assoc "prompt" fields in
    let replace name value = `Assoc (("prompt", `Assoc
        ((name, value) :: List.remove_assoc name prompt)) :: body) in
    let malformed =
      [ `Assoc body
      ; `Assoc (("prompt", `Null) :: body)
      ; `Assoc (("prompt", `Assoc prompt) :: fields)
      ; replace "index" (`Int (-1))
      ; replace "sha256" (`String "truncated")
      ; replace "extra" (`Bool true) ] in
    List.iter (fun json ->
      Alcotest.(check bool) "malformed prompt evidence refused" true
        (Result.is_error (Agent.execution_locator_of_yojson json))) malformed;
    let reopen_json json = Agent.execution_locator_of_yojson json |> Result.get_ok |> reopen in
    let plain = `Assoc ["version", `Int 1; "run_id", List.assoc "run_id" fields] in
    let unbound = Agent.execution_locator_of_yojson plain |> Result.get_ok in
    rejected (run ~execution_store:(reopen unbound) restored "previous");
    (* Even a matching message and proof of writer exit cannot supply the
       prompt binding absent from an old locator. *)
    rejected (run ~execution_store:(reopen unbound) restored "current");
    rejected (run ~execution_store:(reopen ~after_exit:true unbound) restored "current");
    rejected (run ~execution_store:(reopen_json (replace "index" (`Int 0))) restored "previous");
    rejected (run ~execution_store:(reopen_json (replace "index" (`Int max_int))) restored "current");
    let changed = reopen_json (replace "sha256" (`String (String.make 64 '0'))) in
    rejected (Agent.run_turn_stream ~sw ~execution_store:changed ~on_event:ignore restored);
    let messages = List.mapi (fun i (message : Types.message) ->
      if i = 2 then {message with metadata=["different", `Bool true]} else message)
        checkpoint.messages in
    let altered = Agent.resume ~net:env#net ~media_store ~options
        ~checkpoint:{checkpoint with messages} () |> Result.get_ok in
    rejected (run ~execution_store:resume altered "current");
    Alcotest.(check bool) "refused before publication or journal mutation" true
      (!published=None && before=snapshot ()));
  ok (run ~execution_store:resume restored "current");
  Alcotest.(check bool) "resume republishes the exact locator" true (!published=Some encoded);
  Alcotest.(check int) "only the two original provider calls" 2 !calls;
  Alcotest.(check bool) "restored the second completed turn" true
    ((Agent.state restored).messages = checkpoint.messages &&
     match Agent.lifecycle restored with Some {status=Completed;_} -> true | _ -> false)
;;

let () =
  Alcotest.run "Invocation ownership"
    [ "prompt",
      [ Alcotest.test_case "resume the second handoff" `Quick (test_second_prompt ~wrong_first:false)
      ; Alcotest.test_case "refuse the first handoff input" `Quick (test_second_prompt ~wrong_first:true)
      ]
    ; "diagnostics",
      [ Alcotest.test_case "committed" `Quick (test_save_diagnostics ~refuse:false)
      ; Alcotest.test_case "refused" `Quick (test_save_diagnostics ~refuse:true)
      ]
    ; "journal",
      [ Alcotest.test_case "same-name agent" `Quick (test_foreign_answer "same")
      ; Alcotest.test_case "different agent" `Quick (test_foreign_answer "different")
      ; Alcotest.test_case "nested pause" `Quick test_nested_pause
      ; Alcotest.test_case "owner can pause" `Quick test_own_pause
      ]
    ; "handoff", [Alcotest.test_case "borrowed during a live call" `Quick test_foreign_delegate]
    ]
;;
