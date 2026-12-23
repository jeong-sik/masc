(* Board catchup, the Owner-internal turn and durable ACK use production code.
   The fixture seeds the runtime registry and
   supplies a loopback model response to Board previews with scheduled
   work. The receipt cases call the cycle directly. The final phase runs
   the outer loop while a chat owns the slot. No sandbox tools are invoked. *)
open Masc
(* These tests check how the Board routes a text, not who is declared: every
   name with the shape of a Keeper name stands for itself. *)
let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
;;

let require condition detail = if not condition then failwith detail
let get render = function Ok value -> value | Error error -> failwith (render error)
let save path text = Fs_compat.mkdir_p (Filename.dirname path); Fs_compat.save_file path text
let json path value = save path (Yojson.Safe.pretty_to_string value ^ "\n")
let keeper_name = "board-ack-probe"
let other_name = "board-ack-control"

let initialize_runtime ~base_path (server : Exact_output_fixture.test_server) =
  let model_id = "board-ack-protocol-fixture" in
  let catalog_path = Filename.concat base_path "model-catalog.toml" in
  save catalog_path (Printf.sprintf
    "[[models]]\nmodel_id = %S\nprovider_name = \"fixture\"\nbase = \"openai_chat\"\nmax_context_tokens = 1048576\nmax_output_tokens = 128\nsupports_tools = true\nsupports_native_streaming = true\n"
    model_id);
  Llm_provider.Model_catalog.load_file catalog_path |> get Fun.id
  |> (fun models -> Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:(None)));
  let path = Filename.concat
    (Filename.concat (Filename.concat base_path Common.masc_dirname) "config")
    "runtime.toml" in
  save path (Printf.sprintf
    "[runtime]\ndefault = \"main\"\n[providers.fixture]\nprotocol = \"openai-compatible-http\"\nendpoint = %S\n[runtime.orders.main]\nsteps = [{ service = \"fixture\", model = %S }]\n[runtime.services.fixture.models.%S]\nmax-context = 1048576\ntools-support = false\n"
    server.Exact_output_fixture.base_url model_id model_id);
  match Runtime.init_default_degraded_report ~config_path:path with
  | Ok Runtime.Initialized -> ()
  | Ok (Runtime.Initialized_degraded _) -> failwith "fixture runtime is degraded"
  | Error error -> failwith (Runtime.strict_init_error_to_string error)

let install_keeper config name =
  save (Filename.concat (Config_dir_resolver.keepers_dir_for_base_path
    ~base_path:config.Workspace.base_path) (name ^ ".toml"))
    "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nnetwork_mode = \"none\"\nactivation_mode = \"autonomous\"\ninstructions = \"Acknowledge the synthetic Board message. Do not call tools.\"\n";
  let meta = Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name", `String name; "trace_id", `String ("trace-" ^ name)])
    |> get Fun.id in
  let created = Keeper_owner_registry.create_meta
    ~base_path:config.base_path meta
    |> get Keeper_owner_registry.command_error_to_string in
  require (Option.is_some created) "Owner did not persist the Keeper";
  let meta = match Keeper_meta_store.read_effective_meta config name |> get Fun.id with
    | Some meta -> meta | None -> failwith "effective Keeper metadata is absent" in
  require (meta.sandbox_profile = Keeper_types_profile_sandbox.Docker)
    "effective Keeper profile is not Docker";
  require (meta.network_mode = Keeper_types_profile_sandbox.Network_none)
    "effective Keeper network mode changed";
  let registry_entry =
    Keeper_registry.For_testing.register ~base_path:config.base_path name meta
  in
  meta, registry_entry

let queue config name =
  Keeper_registry_event_queue.snapshot_result ~base_path:config.Workspace.base_path name
  |> get Fun.id

let queue_count config name = Keeper_event_queue.length (queue config name)

let evidence config stimulus_id =
  match Keeper_reaction_ledger.event_queue_reaction_evidence_result
    ~base_path:config.Workspace.base_path ~keeper_name ~stimulus_id
    |> get Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string with
  | Keeper_reaction_ledger.Evidence_complete evidence -> evidence
  | Keeper_reaction_ledger.Evidence_quarantined _ -> failwith "reaction evidence quarantined"

let enqueue_schedule ~base_path schedule_id =
  let due_at = Time_compat.now () in
  let message = "Observe " ^ schedule_id in
  let payload =
    `Assoc ["kind", `String Schedule_supported_kinds.keeper_wake;
      "body", `Assoc ["keeper_name", `String keeper_name; "message", `String message;
                      "urgency", `String "immediate"]]
  in
  let actor : Schedule_domain.actor =
    { id = "board-probe"; kind = System; display_name = None }
  in
  let request =
    Schedule_domain.create_request ~schedule_id ~requested_by:actor ~scheduled_by:actor
      ~requested_at:due_at ~due_at ~payload ~source:System_request () |> get Fun.id
  in
  let occurrence_id =
    Schedule_occurrence_id.make ~schedule_id ~schedule_instance_id:request.schedule_instance_id
      ~due_at ~payload_digest:(Schedule_domain.payload_digest request.payload)
    |> Schedule_occurrence_id.to_string
  in
  let recipient, stimulus =
    Keeper_schedule_input.for_occurrence ~request ~occurrence_id ~due_at ~arrived_at:due_at
    |> get Fun.id
  in
  require (String.equal recipient keeper_name) "wrong schedule recipient";
  let module Queue = Keeper_registry_event_queue in
  (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name stimulus with
   | Queue.Stimulus_enqueued -> ()
   | Queue.Stimulus_already_present -> failwith "expected a fresh scheduled wake"
   | Queue.Stimulus_shutdown_reserved op -> failwith (Queue.shutdown_reserved_detail op)
   | Queue.Stimulus_storage_error detail -> failwith detail);
  Keeper_reaction_ledger.record_event_queue_stimulus ~base_path ~keeper_name stimulus;
  let check_request texts =
    let matches row =
      List.for_all (fun (key, value) ->
        Astring.String.is_infix ~affix:(Printf.sprintf "%s=%S" key value) row)
        ["schedule_id", schedule_id; "occurrence_id", occurrence_id; "message", message]
    in
    require (List.exists (fun text -> List.exists matches (String.split_on_char '\n' text)) texts)
      ("the provider did not receive the scheduled occurrence and its message: " ^ schedule_id)
  in
  Keeper_reaction_ledger.stimulus_id_of_event_queue stimulus, check_request
;;

let observe_deadline (outcome : Keeper_heartbeat_loop.keepalive_turn_outcome) =
  let module Signal = Keeper_keepalive_signal in
  let module Loop = Keeper_heartbeat_loop.For_testing in
  let initial = Signal.adaptive_idle_init ~now:0. ~warmup_sec:220. in
  let after = Loop.adaptive_idle_after_cycle ~rollover:outcome.rollover ~wake:outcome.wake
      ~cycle_status:outcome.cycle_status ~decided_channel:outcome.decided_channel
      ~due_schedule:outcome.due_schedule ~now:203. initial in
  let remaining ~now = Signal.adaptive_idle_remaining ~now ~base_interval_sec:1800. in
  let wait = remaining ~now:203. after in
  let now = 203. +. wait in
  let next = Loop.adaptive_idle_after_cycle ~wake:Keeper_world_observation.Periodic_tick
      ~cycle_status:Keeper_heartbeat_loop.Turn_cycle_turn_succeeded
      ~decided_channel:(Some Keeper_world_observation.Scheduled_autonomous)
      ~due_schedule:Keeper_heartbeat_loop.No_due_schedule_served ~now after in
  wait, remaining ~now next
;;

let completed_record config =
  let store = Keeper_types_support.keeper_turn_record_store config keeper_name in
  match Dated_jsonl.read_recent_result store 1 |> get Dated_jsonl.read_error_to_string with
  | [Dated_jsonl.Parsed row] ->
    let record = Turn_record.of_json row |> get Fun.id in
    require (record.finish_reason = Some
      (Keeper_execution_receipt.stop_reason_to_string (Runtime_agent.Completed { provider_turn_ordinal = 17 })))
      "actual turn did not record Completed";
    row
  | [] | _ :: _ -> failwith "one strict completed TurnRecord was required"

let run base_path prompt_root =
  require (not (Filename.is_relative base_path)) "base path must be absolute";
  require (not (Sys.file_exists base_path)) "base path must be new";
  require (not (Filename.is_relative prompt_root)) "prompt root must be absolute";
  require (Sys.file_exists (Filename.concat prompt_root "keeper.md")) "prompt root is invalid";
  Unix.mkdir base_path 0o700;
  let base_path = Unix.realpath base_path in
  Unix.chdir base_path;
  Config_dir_resolver.reset ();
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Fs_compat.set_fs env#fs;
  require (Fs_compat.has_fs ()) "FileSystem is not installed";
  require (Fs_compat.execution_context () = Fs_compat.Eio_fiber) "not an Eio FileSystem caller";
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.set_net env#net;
  Eio_context.set_mono_clock env#mono_clock;
  Process_eio.init ~cwd_default:Eio.Path.(env#fs / base_path)
    ~proc_mgr:env#process_mgr ~clock:env#clock;
  (* This probe drives native requests without server bootstrap; its root
     switch owns the same durable execution capability for the whole run. *)
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
    |> get Runtime_agent_execution_runtime.initialization_error_to_string;
  Masc_test_deps.ensure_rng_initialized ();
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  let catalog_snapshot = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () ->
    Board_dispatch.reset_for_test ();
    Board.reset_global_for_test ();
    Keeper_registry.For_testing.clear ();
    Runtime.For_testing.restore runtime_snapshot;
    Llm_provider.Catalog_snapshot.publish catalog_snapshot);
  let config = Workspace.default_config base_path in
  (match config.backend with
   | Workspace.FileSystem _ -> ()
   | Workspace.Memory _ -> failwith "probe requires a FileSystem workspace backend");
  ignore (Workspace.init config ~agent_name:(Some "board-probe-operator") : string);
  (* The call ledger is initialized by the server bootstrap, which this probe
     does not run; initialize it to capture the probe's actual tool receipts. *)
  Keeper_tool_call_log.init ~base_path ();
  require (String.equal (Unix.realpath config.base_path) base_path) "Workspace escaped probe base";
  save (Filename.concat base_path "filesystem-proof.txt") "isolated FileSystem\n";
  require (Eio.Path.load Eio.Path.(env#fs / base_path / "filesystem-proof.txt")
    = "isolated FileSystem\n") "FileSystem write/read disagree";
  let gates = Queue.create () in
  let hold_next_reply () =
    let entered, signal_entered = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    Eio.Switch.on_release sw (fun () -> ignore (Eio.Promise.try_resolve signal_release ()));
    Queue.add (signal_entered, release) gates;
    entered, signal_release
  in
  let provider_entered, signal_release_provider = hold_next_reply () in
  let on_request_before_reply () =
    match Queue.take_opt gates with
    | None -> ()
    | Some (entered, release) ->
      Eio.Promise.resolve entered ();
      Eio.Promise.await release
  in
  let server = Exact_output_fixture.start_server
    ~on_request_before_reply ~sw ~net:env#net ~clock:env#clock
    (* Keeper's progress observer uses the streaming Agent Core path. *)
    (Exact_output_fixture.Stream_reply
      {|data: {"id":"board-ack","model":"board-ack-protocol-fixture","choices":[{"index":0,"delta":{"role":"assistant","content":"Synthetic Board message observed."},"finish_reason":null}]}

data: {"id":"board-ack","model":"board-ack-protocol-fixture","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"usage":{"prompt_tokens":7,"completion_tokens":5,"total_tokens":12}}

data: [DONE]

|}) in
  initialize_runtime ~base_path server;
  Prompt_registry.clear ();
  Prompt_registry.set_markdown_dir prompt_root;
  Prompt_defaults.init ();
  Masc_test_deps.init_unified_tool_registry ();
  Keeper_registry.For_testing.clear ();
  let chat_started, signal_chat_started = Eio.Promise.create () in
  (* A later phase holds a chat turn in the slot: each queued hold is taken
     by the next chat the Owner starts. *)
  let holds = Queue.create () in
  let operation_runner : Keeper_owner.operation_runner =
    { ready = (fun ~keeper_name:_ -> true)
    ; execute =
        (fun ~sw:_ ~keeper_name:_ ~claim ->
          let operation = claim () |> get Keeper_owner.error_to_string in
          let operation = match operation with
            | Some operation -> operation
            | None -> failwith "queued chat was not claimable" in
          (match Queue.take_opt holds with
           | Some (signal_held, release_held) ->
             Eio.Promise.resolve signal_held ();
             Eio.Promise.await release_held
           | None -> ignore (Eio.Promise.try_resolve signal_chat_started operation.operation_id));
          Keeper_owner.Operation_succeeded { outcome_ref = "chat-after-board" })
    ; on_execution_settled =
        (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations:_ ~execution:_ -> ())
    ; on_interrupted_by_restart = (fun ~keeper_name:_ ~operations:_ -> ()); on_queued_operation_cancelled = (fun ~keeper_name:_ ~operations:_ -> ())
    } in
  ignore (Keeper_owner_registry.install_from_store ~sw
    ~operation_runner:(Some operation_runner)
    config |> get Keeper_owner_registry.install_error_to_string);
  let meta, registry_entry = install_keeper config keeper_name in
  (* The control Keeper receives no cycle, so it never starts a sandbox. *)
  ignore (install_keeper config other_name);
  Eio.Switch.on_release sw (fun () ->
    let cleanup = Keeper_turn_sandbox_runtime.teardown_keeper_sandbox_by_name
      ~timeout_sec:Exact_output_fixture.fixture_wait_seconds ~config
      ~keeper_name:meta.name ~backend:meta.sandbox_profile
      ?microvm_backend:meta.microvm_backend () in
    json (Filename.concat base_path "sandbox-cleanup.json")
      (match cleanup with Ok () -> `Assoc ["ok", `Bool true]
       | Error detail -> `Assoc ["ok", `Bool false; "error", `String detail]);
    ignore (cleanup |> get Fun.id));
  Masc_test_deps.with_publication_recovery_registry ~sw ~fs:env#fs
    ~registry_root:(Workspace.masc_dir config) @@ fun publication_registry ->
  let ctx : _ Keeper_types_profile.context =
    { config; agent_name = "board-probe-operator"; sw; clock = env#clock
    ; proc_mgr = Some env#process_mgr; net = Some env#net
    ; publication_recovery_provider = Masc_test_deps.publication_recovery_provider publication_registry } in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  (* Initialize at an existing head, then deliberately miss the live hook. *)
  ignore (Board_dispatch.create_post ~author:"synthetic-user" ~content:"cursor baseline"
    ~post_kind:Board.Human_post ~visibility:Board.Internal () |> get Board.Post_publication_failure.to_string);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta);
  Board_dispatch.set_board_signal_hook (fun _ -> ());
  let content = "@" ^ keeper_name ^ " Atlas staging uses PostgreSQL 15." in
  let post = Board_dispatch.create_post ~author:"synthetic-user" ~content
    ~post_kind:Board.Human_post ~visibility:Board.Internal () |> get Board.Post_publication_failure.to_string in
  let post_id = Board.Post_id.to_string post.id in
  require (queue_count config keeper_name = 0) "disabled live hook unexpectedly delivered";
  let caught_up, _, _ = Keeper_world_observation.collect_board_events ~base_path ~meta in
  require (caught_up = []) "catchup returned an ephemeral addressed event";
  require (queue_count config keeper_name = 1) "missed live mention was not durably caught up";
  Board_dispatch.set_board_signal_hook
    (Keeper_keepalive_signal.wakeup_relevant_keeper_for_board_signal ~config);
  require (queue_count config other_name = 0) "direct mention reached the unaddressed Keeper";
  let pending = Keeper_event_queue.to_list (queue config keeper_name) in
  let stimulus_id = match pending with
    | [stimulus] -> Keeper_reaction_ledger.stimulus_id_of_event_queue stimulus
    | _ -> failwith "expected one durable Board stimulus" in
  let shared_context = Agent_core.Context.create () in
  let cycle meta = Keeper_heartbeat_loop.run_keepalive_unified_turn
    ~periodic_due:(fun () -> false) ~ctx ~registry_entry
    ~meta_after_triage:meta
    ~pending_board_events:[] ~stop:(Atomic.make false) ~proactive_warmup_elapsed:true
    ~shared_context ~deferred_runtime_lane:(fun ~assignment_id:_ -> None)
    ~on_deferred_runtime_consumed:(fun _ -> ())
    ~settle_deferred_runtime_lane:(function
      | Some _ -> failwith "unexpected runtime failover"
      | None -> ()) in
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta);
  require (Keeper_event_queue.to_list (queue config keeper_name) = pending)
    "advanced catchup cursor lost or duplicated the still-pending source";
  let second_done, signal_second_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve signal_second_done (cycle meta));
  Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds
    (fun () -> Eio.Promise.await provider_entered);
  let operation_id = Keeper_chat_operation.Operation_id.of_string
    "kmsg-person-waiting-for-board-turn" |> get Fun.id in
  let thread_id = "keeper:" ^ keeper_name in
  let continuation_channel =
    Keeper_continuation_channel.dashboard ~thread_id |> get Fun.id in
  let source =
    Keeper_chat_operation_payload.source_to_json
      ~submitted_by:"operator" ~thread_id ~continuation_channel
      ~surface:(Surface_ref.Dashboard { session_id = None })
      ~channel:"" ~channel_user_id:"" ~channel_user_name:""
      ~channel_workspace_id:"" ~conversation_id:None
      ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
      ~sender_keeper:None ~user_row_origin:Keeper_chat_store.Needs_append
    |> get Fun.id in
  (match Keeper_chat_operation_payload.source_of_json source with
   | Ok { submitted_by = "operator"; sender_keeper = None;
          surface = Surface_ref.Dashboard _; _ } -> ()
   | Ok _ | Error _ -> failwith "queued source was not a person Dashboard chat");
  let input =
    Keeper_chat_operation_payload.input_to_json
      ~message:"Answer after the current Board turn"
      ~user_blocks:[] ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let accepted = Keeper_owner_registry.submit_operation
    ~base_path ~keeper_name ~operation_id ~source ~input
    |> get Keeper_owner_registry.command_error_to_string in
  require (accepted.queued_count = 1) "person's message was not queued";
  (* The earlier queue racer polled once a second and cancelled the provider
     before its first event. This fixture keeps response headers withheld for
     more than three such polls, then lets the original turn finish. *)
  Eio.Time.sleep env#clock 3.5;
  let provider_still_owned_turn = Option.is_none (Eio.Promise.peek second_done) in
  let chat_still_waiting = Option.is_none (Eio.Promise.peek chat_started) in
  ignore (Eio.Promise.try_resolve signal_release_provider ());
  let second = Eio.Time.with_timeout_exn env#clock
    Exact_output_fixture.fixture_wait_seconds
    (fun () -> Eio.Promise.await second_done) in
  require provider_still_owned_turn
    "queued chat cancelled the provider before its first event";
  require chat_still_waiting "queued chat started before the provider settled";
  let started_chat = Eio.Time.with_timeout_exn env#clock
    Exact_output_fixture.fixture_wait_seconds
    (fun () -> Eio.Promise.await chat_started) in
  require (Keeper_chat_operation.Operation_id.equal started_chat operation_id)
    "another chat ran at the provider completion boundary";
  require (second.stimuli_acked) "actual completed turn did not ACK its source";
  require (second.decided_channel = Some Keeper_world_observation.Reactive
           && second.due_schedule = Keeper_heartbeat_loop.No_due_schedule_served)
    "the Board-only turn needed a schedule";
  require (queue_count config keeper_name = 0) "source remains queued after completion";
  require (Exact_output_fixture.post_count server = 1) "expected exactly one model request";
  let row = completed_record config in
  json (Filename.concat base_path "completed-turn-record.json") row;
  let request = match Exact_output_fixture.request_bodies server with
    | [body] -> Yojson.Safe.from_string body | _ -> failwith "expected one captured request" in
  json (Filename.concat base_path "provider-input.json") request;
  let open Yojson.Safe.Util in
  require (member "stream" request = `Bool true)
    "the fixture did not exercise the streaming Keeper request";
  let request_texts = request |> member "messages" |> to_list
    |> List.map (fun message -> message |> member "content" |> to_string) in
  (* Production renders admitted Board evidence as quoted row fields. *)
  require (List.exists
    (Astring.String.is_infix ~affix:(Printf.sprintf "post_id=%S" post_id)) request_texts)
    "the actual request omitted the admitted Board post identity";
  require (List.exists
    (Astring.String.is_infix ~affix:(Printf.sprintf "preview=%S" content)) request_texts)
    "the actual request omitted the short Board preview";
  let settled = evidence config stimulus_id in
  (* Board input is persisted in the queue checked above. Its reaction ledger
     records the ACK; Schedule/HITL turn reactions are a different contract.
     Completion above comes from the actual TurnRecord. *)
  require (settled.event_queue_ack_seen && not settled.event_queue_cancelled_seen)
    (Printf.sprintf "Board ACK missing for %s (rows=%d, cancelled=%b)"
       stimulus_id settled.matched_record_count settled.event_queue_cancelled_seen);
  (* Inspect the next intake only: an empty queue does not forbid unrelated
     autonomous work, so another model turn would not itself prove redelivery. *)
  let third = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
    ~ctx ~meta_after_triage:second.meta ~pending_board_events:[] in
  require (Keeper_heartbeat_source_batch.count third.source_batch = 0)
    "the completed source was admitted again";
  require (queue_count config keeper_name = 0 && queue_count config other_name = 0)
    "next tick repeated delivery";
  require (Exact_output_fixture.post_count server = 1) "intake unexpectedly dispatched";
  require ((evidence config stimulus_id).matched_record_count = settled.matched_record_count)
    "empty next intake added another reaction or ACK";
  (* A later batch contains four distinct sources on the same post. Replay
     contributes one identical comment, which must not hide the other three. *)
  let comment_body = "@" ^ keeper_name ^ " identical follow-up" in
  let add_comment ?(author = "synthetic-user") () = Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author
      ~content:comment_body () |> get Board.show_board_error in
  (* #52239: different authors may post the same body under the same parent,
     so both distinct comment identities remain covered. *)
  let first_comment = add_comment () in
  let second_comment = add_comment ~author:"synthetic-user-2" () in
  let edit body = Board_dispatch.update_post ~post_id ~editor:"synthetic-user"
      ~content:body ~title:"edited thread" ~body () |> get Board.show_board_error in
  let first_edit = edit ("@" ^ keeper_name ^ " first edit") in
  let second_edit = edit ("@" ^ keeper_name ^ " second edit") in
  require (first_edit.content_updated_at <> second_edit.content_updated_at)
    "two actual persisted edits must carry distinct content update times";
  let pending = Keeper_event_queue.to_list (queue config keeper_name) in
  require (List.length pending = 4) "distinct comments/edits were lost before intake";
  let replay = Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path
      ~meta:second.meta (List.hd pending) |> get
        Keeper_world_observation_board_signal.unavailable_to_string in
  let replay = match replay with Some event -> event | None -> failwith "comment replay missing" in
  let intake = Masc_test_deps.with_file_owned_values
      [ ( Env_config_keeper.KeeperAdmissionBounds.max_events_env_key
        , string_of_int (List.length pending) )
      ] (fun () ->
        Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
          ~ctx ~meta_after_triage:second.meta ~pending_board_events:[replay]) in
  require (Keeper_heartbeat_source_batch.count intake.source_batch = 4)
    "actual intake did not admit all four sources";
  require (List.length intake.pending_board_events = 4)
    "intake merged distinct post events or duplicated exact replay";
  let comments, edits = List.fold_left
    (fun (comments, edits) (event : Keeper_world_observation.pending_board_event) ->
      match event.event_kind with
      | Keeper_world_observation.Board_comment_added (_, { Board_dispatch.comment_id; _ }) ->
        Board.Comment_id.to_string comment_id :: comments, edits
      | Keeper_world_observation.Board_post_updated _ -> comments, event.updated_at :: edits
      | _ -> failwith "unexpected event kind in follow-up intake")
    ([], []) intake.pending_board_events in
  require (List.sort String.compare comments = List.sort String.compare
      [Board.Comment_id.to_string first_comment.id; Board.Comment_id.to_string second_comment.id])
    "same-body comment identities were not both shown";
  require (List.sort Float.compare edits = List.sort Float.compare
      [first_edit.content_updated_at; second_edit.content_updated_at])
    "distinct edit identities were not both shown";
  require (queue_count config keeper_name = 4)
    "preparing observations prematurely acknowledged queued sources";
  require (Exact_output_fixture.post_count server = 1) "intake unexpectedly ran a model";
  (* #46120 review P2. The heartbeat's request waits behind a chat turn that
     holds the slot. *)
  let within f = Eio.Time.with_timeout_exn env#clock Exact_output_fixture.fixture_wait_seconds f in
  let hold () =
    let held, signal_held = Eio.Promise.create () in
    let release, signal_release = Eio.Promise.create () in
    Queue.add (signal_held, release) holds;
    held, signal_release in
  let submit_chat id =
    let operation_id = Keeper_chat_operation.Operation_id.of_string id |> get Fun.id in
    ignore (Keeper_owner_registry.submit_operation ~base_path ~keeper_name ~operation_id ~source ~input
      |> get Keeper_owner_registry.command_error_to_string) in
  (* The Owner answers commands in mailbox order, so once this read returns
     it holds a request forked before it. *)
  let await_request_kept () =
    ignore (Keeper_owner_registry.list_queued_operations ~base_path ~keeper_name
      ~after_sequence:None ~limit:1 |> get Keeper_owner_registry.command_error_to_string) in
  let last_request_texts () =
    match List.rev (Exact_output_fixture.request_bodies server) with
    | [] -> failwith "no captured request"
    | body :: _ -> Yojson.Safe.from_string body |> member "messages" |> to_list
      |> List.map (fun message -> message |> member "content" |> to_string) in
  Masc_test_deps.with_file_owned_values
    [ Env_config_keeper.KeeperAdmissionBounds.max_events_env_key, "8" ] @@ fun () ->
  (* A request kept behind the chat turn starts with what reached the durable
     queue while it waited, and with the wake read when it starts. The suffix
     kept for the assignment is dropped while it waits; read before the wait,
     the cycle would run for a cause it no longer has. *)
  let held, release_held = hold () in
  submit_chat "kmsg-holds-the-slot";
  within (fun () -> Eio.Promise.await held);
  let suffix = Keeper_turn_driver.For_testing.make_deferred_runtime_lane
    ~assignment_id:"board-ack" ~failed_runtime_id:"lane-a" ~next_runtime_id:"lane-b"
    ~later_runtime_ids:[] ~failure:(Agent_core.Error.Internal "test failure") in
  (* The cycle reads the suffix when it begins and again when its turn
     starts. The first read finds the suffix; by the second it was dropped. *)
  let suffix_reads = ref 0 in
  let first_read, signal_first_read = Eio.Promise.create () in
  let kept_done, signal_kept_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve signal_kept_done
      (Keeper_heartbeat_loop.run_keepalive_unified_turn
        ~periodic_due:(fun () -> false) ~ctx ~registry_entry ~meta_after_triage:second.meta
        ~pending_board_events:[] ~stop:(Atomic.make false) ~proactive_warmup_elapsed:true
        ~shared_context
        ~deferred_runtime_lane:(fun ~assignment_id:_ ->
          incr suffix_reads;
          if !suffix_reads = 1
          then (Eio.Promise.resolve signal_first_read (); Some suffix)
          else None)
        ~on_deferred_runtime_consumed:(fun _ -> ())
        ~settle_deferred_runtime_lane:(fun _ -> ())));
  (* The cycle offers its request right after the first read, before it
     yields, so a read sent once the first read is seen returns after the
     Owner holds the request. *)
  within (fun () -> Eio.Promise.await first_read);
  await_request_kept ();
  let late = "@" ^ keeper_name ^ " Atlas production uses PostgreSQL 16." in
  ignore (Board_dispatch.create_post ~author:"synthetic-user" ~content:late
    ~post_kind:Board.Human_post ~visibility:Board.Internal () |> get Board.Post_publication_failure.to_string);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:second.meta);
  require (queue_count config keeper_name = 5) "the mention posted while the request waited was not queued";
  let served_id, check_served = enqueue_schedule ~base_path "board-ack-served-with-reaction" in
  require (Exact_output_fixture.post_count server = 1) "the kept request ran before the chat turn ended";
  Eio.Promise.resolve release_held ();
  let kept = within (fun () -> Eio.Promise.await kept_done) in
  require (!suffix_reads = 2) "the cycle did not read the suffix again when its turn started";
  require (kept.wake = Keeper_world_observation.Attention_wake)
    "the kept turn used the wake read before it waited";
  require (Exact_output_fixture.post_count server = 2) "the kept request did not run its own turn";
  require (List.exists (Astring.String.is_infix ~affix:(Printf.sprintf "preview=%S" late))
    (last_request_texts ())) "the kept turn omitted the mention that arrived while it waited";
  check_served (last_request_texts ());
  require kept.stimuli_acked "the kept turn did not ACK its sources";
  require (kept.decided_channel = Some Keeper_world_observation.Reactive)
    "the Board reaction lost its primary channel";
  require (kept.due_schedule = Keeper_heartbeat_loop.Due_schedule_served)
    "the completed schedule did not serve its boundary";
  require (observe_deadline kept = (1800., 1800.))
    "the successful boundary must also preserve this reaction";
  let served = evidence config served_id in
  require (served.turn_started_seen && served.event_queue_ack_seen
           && not served.event_queue_cancelled_seen)
    "the simultaneous scheduled input has no matching ACK";
  require (queue_count config keeper_name = 0) "the kept turn left sources queued";
  (* Hold a third request after dispatch. A concurrent cancellation
     withdraws the schedule while the Board mention still needs an ACK. *)
  let third_content = "@" ^ keeper_name ^ " Confirm the deployment target." in
  ignore (Board_dispatch.create_post ~author:"synthetic-user" ~content:third_content
    ~post_kind:Board.Human_post ~visibility:Board.Internal () |> get Board.Post_publication_failure.to_string);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:kept.meta);
  let third_id = match Keeper_event_queue.to_list (queue config keeper_name) with
    | [stimulus] -> Keeper_reaction_ledger.stimulus_id_of_event_queue stimulus
    | _ -> failwith "expected the new Board mention before scheduling"
  in
  let cancelled = "board-ack-cancel-during-turn" in
  let cancelled_id, check_cancelled = enqueue_schedule ~base_path cancelled in
  let entered, release = hold_next_reply () in
  let done_, finished = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finished (cycle kept.meta));
  within (fun () -> Eio.Promise.await entered);
  require (evidence config cancelled_id).turn_started_seen
    "the schedule did not enter the same turn as the mention";
  let withdrawn = Keeper_registry_event_queue.cancel_scheduled_wakes_result
    ~base_path keeper_name ~applied_at:(Time_compat.now ())
    ~schedule_ids:[cancelled] ~reason:"withdrawn during model execution"
    |> get Fun.id in
  require (withdrawn = 1) "the running schedule was not withdrawn";
  Eio.Promise.resolve release ();
  let third = within (fun () -> Eio.Promise.await done_) in
  require (Exact_output_fixture.post_count server = 3) "the cancellation retried the turn";
  check_cancelled (last_request_texts ());
  require (List.exists (Astring.String.is_infix ~affix:(Printf.sprintf "preview=%S" third_content))
    (last_request_texts ())) "the withdrawn schedule's sibling was missing from the request";
  require (third.stimuli_acked && (evidence config third_id).event_queue_ack_seen)
    "withdrawal blocked the independent Board receipt";
  require (third.decided_channel = Some Keeper_world_observation.Reactive
           && third.due_schedule = Keeper_heartbeat_loop.No_due_schedule_served)
    "the cancelled occurrence advanced the self-wake";
  require (observe_deadline third = (17., 1800.))
    "the reaction must keep the earlier boundary after a withdrawal";
  let withdrawn = evidence config cancelled_id in
  require (withdrawn.event_queue_cancelled_seen && not withdrawn.event_queue_ack_seen)
    "the cancelled schedule received a completion receipt";
  require (queue_count config keeper_name = 0) "the withdrawn schedule remained pending";
  (* The heartbeat loop itself: while its request waits behind a chat turn,
     its chores clock keeps publishing presence. *)
  let loop_held, release_loop_held = hold () in
  submit_chat "kmsg-holds-the-slot-for-the-loop";
  within (fun () -> Eio.Promise.await loop_held);
  (match Runtime_params.set Runtime_settings.keeper_keepalive_interval_sec 1 with
   | Ok () -> () | Error detail -> failwith detail);
  Eio.Switch.on_release sw (fun () ->
    Runtime_params.clear Runtime_settings.keeper_keepalive_interval_sec);
  let presence () = Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string HeartbeatSuccesses) ~labels:[ "keeper", keeper_name ] () in
  let stop = Atomic.make false in
  let cadence_sleeping = Atomic.make false in
  let loop_done, signal_loop_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Keeper_heartbeat_loop.run_heartbeat_loop ~proactive_warmup_sec:0 ~registry_entry ctx third.meta stop
      ~wakeup:(Keeper_wake_flag.create ~base_path:"/sleep-test" ~keeper:"sleep-test") ~cadence_sleeping;
    Eio.Promise.resolve signal_loop_done ());
  (* The loop's first cycle asks for its turn at once. A loop whose request
     the Owner keeps never reaches its sleep; one sent away busy would sleep
     and raise [cadence_sleeping]. *)
  Eio.Time.sleep env#clock 1.0;
  let presence_while_waiting = presence () in
  let slept = ref false in
  for _ = 1 to 70 do
    if Atomic.get cadence_sleeping then slept := true;
    Eio.Time.sleep env#clock 0.05
  done;
  require (not !slept) "the loop slept instead of waiting for its turn";
  require (presence () -. presence_while_waiting >= 2.0)
    "the chores clock stopped while the loop's request waited";
  require (Exact_output_fixture.post_count server = 3) "the loop's request ran before the chat turn ended";
  Atomic.set stop true;
  Eio.Promise.resolve release_loop_held ();
  within (fun () -> Eio.Promise.await loop_done);
  (* A turn without rows is named by what its cycle was decided for. The first
     finds nothing but the boundary the Keeper keeps itself; the second finds a
     message in the chat store, which no queue row carries. A person's Keeper is
     admitted for the first and refused for the second. *)
  let named what ~periodic_due (meta : Keeper_meta_contract.keeper_meta) =
    let requests = Exact_output_fixture.post_count server in
    let turn = within (fun () ->
      Keeper_heartbeat_loop.run_keepalive_unified_turn
        ~periodic_due:(fun () -> periodic_due) ~ctx ~registry_entry ~meta_after_triage:meta
        ~pending_board_events:[] ~stop:(Atomic.make false) ~proactive_warmup_elapsed:true
        ~shared_context ~deferred_runtime_lane:(fun ~assignment_id:_ -> None)
        ~on_deferred_runtime_consumed:(fun _ -> ())
        ~settle_deferred_runtime_lane:(fun _ -> ())) in
    require (Exact_output_fixture.post_count server = requests + 1) (what ^ " ran no turn");
    match Keeper_registry.get ~base_path keeper_name with
    | Some { last_completed_turn = Some { ct_wake; _ }; _ } -> turn, ct_wake
    | Some { last_completed_turn = None; _ } | None -> failwith (what ^ " left no completed turn") in
  let own, own_wake = named "the Keeper's own boundary" ~periodic_due:true third.meta in
  require (own.decided_channel = Some Keeper_world_observation.Scheduled_autonomous
           && own_wake = Keeper_registry.Proactive_tick)
    "the Keeper's own turn was named for something else";
  let request_id = Keeper_chat_delivery_identity.Request_id.of_string "mention-without-a-row"
    |> get Fun.id in
  ignore (Keeper_chat_store.append_user_message_once ~base_dir:base_path ~keeper_name
    ~delivery_key:(Keeper_chat_delivery_identity.Workspace_message request_id)
    ~content:("@" ^ keeper_name ^ " no queue row carries this") ~surface:Surface_ref.Agent
    ~speaker:(Keeper_chat_store.agent_session_speaker "synthetic-user") () |> get Fun.id);
  let asked, asked_wake = named "the message" ~periodic_due:false own.meta in
  require (asked.decided_channel = Some Keeper_world_observation.Reactive
           && asked_wake = Keeper_registry.Woken [])
    "a turn a message opened was named for the Keeper's own schedule";
  let summary = `Assoc
    ["post_id", `String post_id; "keeper", `String keeper_name
    ; "model_response", `String "synthetic loopback protocol"
    ; "completed_ack", `Bool true
    ; "next_tick_duplicate", `Bool false
    ; "http_requests", `Int (Exact_output_fixture.post_count server)] in
  json (Filename.concat base_path "probe-result.json") summary;
  print_endline (Yojson.Safe.to_string summary)

let test_board_source_is_acked_after_completed_turn () =
  let prompt_root = Masc_test_deps.source_path "config/prompts" |> Unix.realpath in
  let base_path = Filename.temp_dir "keeper-board-turn-ack-" "" |> Unix.realpath in
  Unix.rmdir base_path;
  let cwd = Sys.getcwd () in
  Fun.protect
    ~finally:(fun () ->
      Sys.chdir cwd;
      Config_dir_resolver.reset ();
      Masc_test_deps.cleanup_test_workspace base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
      Masc_test_deps.with_process_env "XDG_CONFIG_HOME"
        (Some (Filename.concat base_path "xdg-config"))
      @@ fun () ->
      run base_path prompt_root)

let () =
  Alcotest.run "keeper_board_turn_ack"
    [ "continuity",
      [ Alcotest.test_case "missed live Board source survives catchup until real turn ACK"
          `Quick test_board_source_is_acked_after_completed_turn ] ]
