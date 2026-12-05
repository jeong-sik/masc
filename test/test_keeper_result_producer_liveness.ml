open Alcotest
open Masc
module Outbox = Keeper_client_tool_outbox
let get = function Ok value -> value | Error detail -> fail detail
let keeper_name = "producer-owner"
let retain producer =
  get (Outbox.retain_host_result producer ~invocation_index:0 ~call_id:"same-client-id"
    ~tool_name:"effect" ~arguments:(Outbox.Known (`Assoc ["owner",`String keeper_name]))
    ~response:(`Assoc ["content",`String "ORIGINAL_EFFECT_RESULT"]))
let load base_path = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt)
let ids base_path = Outbox.receipt_ids (load base_path)

let with_workspace f =
  let base_path = Filename.temp_dir "keeper-result-producer-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)

let test_same_process_owner_and_independent_result () = with_workspace (fun base_path ->
  Eio_main.run (fun env ->
    Fs_compat.set_fs env#fs;
    Eio.Switch.run (fun sw ->
      let producer = get (Outbox.start_host_producer ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~sw ~base_path ~keeper_name
        ~runtime_label:"active-producer" ~turn_count:1) in
      retain producer;
      check (list string) "own live result is not a wake or consumption source" [] (ids base_path);
      let independent : Outbox.receipt =
        {thread_id="finished-vendor";turn_id="finished-turn";call_id="other-original";
         tool_name="independent";arguments=Outbox.Known (`Assoc []);response=`String "independent-result"} in
      get (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name independent);
      let ready = load base_path in
      check int "independent result remains available" 1 (List.length (Outbox.receipt_ids ready));
      get (Outbox.acknowledge ready);
      check (list string) "closing inspection and ACK leave the live producer's result out"
        [] (ids base_path)));
  let ready = load base_path in
  check int "normal scope end exposes the original result" 1 (List.length (Outbox.receipt_ids ready));
  check bool "original returned bytes survived" true
    (String_util.contains_substring (String.concat "" (Outbox.developer_context ready))
      "ORIGINAL_EFFECT_RESULT");
  get (Outbox.acknowledge ready);
  check (list string) "only exact completed consumption removes the original" [] (ids base_path))

let test_cancellation_releases_owner_without_consuming () = with_workspace (fun base_path ->
  let raised = match
    Eio_main.run (fun env ->
      Fs_compat.set_fs env#fs;
      Eio.Switch.run (fun sw ->
        let producer = get (Outbox.start_host_producer ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~sw ~base_path ~keeper_name
          ~runtime_label:"cancelled-producer" ~turn_count:2) in
        retain producer;
        check (list string) "producer is active before cancellation" [] (ids base_path);
        raise Exit))
  with
  | () -> false
  | exception Exit -> true in
  check bool "original owner exception propagates" true raised;
  check int "cancelled owner releases its exact original without ACK" 1 (List.length (ids base_path)))

let test_cancelled_owner_excludes_results_until_protected_worker_drains () = with_workspace (fun base_path ->
  Eio_main.run (fun env -> Eio.Switch.run (fun outer_scope ->
    Fs_compat.set_fs env#fs;
    let owner_ready, signal_owner_ready = Eio.Promise.create () in
    let worker_ready, signal_worker_ready = Eio.Promise.create () in
    let worker_draining, signal_worker_draining = Eio.Promise.create () in
    let worker_release, release_worker = Eio.Promise.create () in
    let owner_done, signal_owner_done = Eio.Promise.create () in
    Eio.Fiber.fork ~sw:outer_scope (fun () ->
      let original_interrupt =
        match Eio.Switch.run (fun owner_scope ->
            let producer = get (Outbox.start_host_producer ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~sw:owner_scope ~base_path ~keeper_name
              ~runtime_label:"protected-settlement-producer" ~turn_count:3) in
            Eio.Fiber.fork ~sw:owner_scope (fun () ->
              Eio.Promise.resolve signal_worker_ready ();
              try Eio.Fiber.await_cancel () with
              | Eio.Cancel.Cancelled _ as exn ->
                Eio.Cancel.protect (fun () ->
                  (* A real worker can publish its completed original while
                     the cancelled owner is still draining its settlement. *)
                  retain producer;
                  Eio.Promise.resolve signal_worker_draining ();
                  Eio.Promise.await worker_release);
                raise exn);
            Eio.Promise.await worker_ready;
            Eio.Promise.resolve signal_owner_ready owner_scope;
            Eio.Fiber.await_cancel ())
        with
        | () -> false
        | exception exn when Keeper_registry_types.is_operator_interrupt exn -> true in
      Eio.Promise.resolve signal_owner_done original_interrupt);
    let owner_scope = Eio.Promise.await owner_ready in
    Eio.Switch.fail owner_scope Keeper_registry_types.Operator_interrupt;
    Eio.Promise.await worker_draining;
    Fun.protect ~finally:(fun () -> Eio.Promise.resolve release_worker ()) (fun () ->
      check bool "owner cannot finish while protected settlement is blocked" true
        (Eio.Promise.peek owner_done=None);
      check (list string) "outside consumer cannot load original during protected worker drain"
        [] (ids base_path));
    check bool "the owner's original typed cancellation survives worker drain" true
      (Eio.Promise.await owner_done);
    let ready = load base_path in
    check int "switch release exposes the original only after every worker drains" 1
      (List.length (Outbox.receipt_ids ready));
    check bool "worker settlement retains its exact returned bytes without ACK" true
      (String_util.contains_substring (String.concat "" (Outbox.developer_context ready))
        "ORIGINAL_EFFECT_RESULT"))))

(* A tool call that outlives its turn, such as one running on the ACP MCP
   bridge, writes its result after the turn's switch has closed (#56760). *)
let test_result_written_after_switch_release_loads () = with_workspace (fun base_path ->
  Eio_main.run (fun env ->
    Fs_compat.set_fs env#fs;
    let producer = Eio.Switch.run (fun sw ->
      get (Outbox.start_host_producer ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~sw ~base_path ~keeper_name
        ~runtime_label:"outlived-turn-producer" ~turn_count:1)) in
    retain producer;
    let ready = load base_path in
    check int "a result written after its turn ended is offered to the next turn" 1
      (List.length (Outbox.receipt_ids ready));
    get (Outbox.acknowledge ready);
    check (list string) "acknowledging it retires the original" [] (ids base_path)))

(* The same order through the host projection a real runtime uses: the ACP
   MCP bridge runs the call on the client pool's switch, after the turn's
   [result_scope] has closed (#56760). *)
let test_projected_call_after_its_turn_ended_reaches_the_next_turn () =
  with_workspace (fun base_path ->
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      Masc_test_deps.init_eio_clock ~sw env;
      Fs_compat.set_fs env#fs;
      let effect_tool = Agent_core.Tool.create ~name:"effect" ~description:"Return one result"
          ~parameters:[] (fun _ -> Ok {Agent_core.Types.content="ORIGINAL_EFFECT_RESULT";
            content_blocks=None;_meta=None}) in
      let terminal_error = ref None in
      let tool = Eio.Switch.run (fun result_scope ->
        match Keeper_official_client_host.dynamic_tools ~continuation_channel:None ~result_scope:(Some result_scope)
            ~base_path ~arrived_stimuli:Keeper_official_client_host.Arrived_stimuli_disabled
            ~content_transport:Runtime_official_client_tool.Mcp ~accepts_image_input:true
            ~tool_approval:None ~runtime_label:"outlived-turn-host" ~keeper_name ~turn_count:1
            ~tools:[effect_tool] ~loading_plan:Keeper_official_client_host.All_on_demand
            ~hooks:Agent_core.Hooks.empty ~event_bus:None ~context_injector:None
            ~context:(Some (Agent_core.Context.create_sync ()))
            ~terminal_effect_state:(fun () -> Keeper_tools_agent_core.Terminal_effect_open)
            ~terminal_error ~pre_tool_rejects:(ref []) ~raw_trace_run:None () with
        | Ok ([tool], Some _) -> tool
        | Ok _ -> fail "one projected tool with a running producer expected"
        | Error error -> fail (Agent_core.Error.to_string error)) in
      let (_ : Keeper_official_client_host.dynamic_tool_result) =
        tool.call ~call_id:"outlived-turn-call" (`Assoc []) in
      check (option string) "retention reports no failure" None !terminal_error;
      let ready = load base_path in
      check int "the call's result is offered to the next turn" 1
        (List.length (Outbox.receipt_ids ready));
      check bool "the next turn reads the call's returned bytes" true
        (String_util.contains_substring (String.concat "" (Outbox.developer_context ready))
          "ORIGINAL_EFFECT_RESULT"))))

let () = run "Keeper result producer liveness"
  ["ownership",[
    test_case "same process owner excludes itself while independent results progress" `Quick
      test_same_process_owner_and_independent_result;
    test_case "owner cancellation preserves and exposes original result" `Quick
      test_cancellation_releases_owner_without_consuming;
    test_case "cancelled owner excludes results through protected worker drain" `Quick
      test_cancelled_owner_excludes_results_until_protected_worker_drains;
    test_case "result written after its switch closed loads" `Quick
      test_result_written_after_switch_release_loads;
    test_case "projected call after its turn ended reaches the next turn" `Quick
      test_projected_call_after_its_turn_ended_reaches_the_next_turn]]
