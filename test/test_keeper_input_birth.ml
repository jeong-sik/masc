open Alcotest
open Masc
module Birth = Keeper_input_birth
module Checkpoint = Keeper_checkpoint_store
module Registry = Keeper_owner_registry
let ok show = function Ok value -> value | Error cause -> fail (show cause)
let born result = ok Birth.error_to_string result
let stored result = ok Keeper_chat_operation_store.error_to_string result
let registered result = ok Registry.command_error_to_string result
let contents path = In_channel.with_open_bin path In_channel.input_all
let rec remove path = match Unix.lstat path with
  | {Unix.st_kind=Unix.S_DIR;_} -> Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path); Unix.rmdir path
  | {Unix.st_kind=(S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK);_} -> Unix.unlink path
let with_workspace f = Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "input-birth-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> remove base_path) (fun () ->
    let config = Workspace.default_config base_path in
    ignore (Workspace.init config ~agent_name:(Some "input-birth-test"));
    let path = Keeper_chat_operation_store.path_for_keeper ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name:"imp" in
    Fs_compat.mkdir_p (Filename.dirname path);
    let store = Keeper_chat_operation_store.open_or_create ~path |> stored in
    Keeper_chat_operation_store.close store |> stored;
    let db = Sqlite3.db_open path in
    let result = Sqlite3.exec db "UPDATE input_history SET basis='prior_unavailable'" in
    check bool "fixture retains unknown prior history" true (result=Sqlite3.Rc.OK);
    check bool "fixture database closed" true (Sqlite3.db_close db);
    f config)
let with_inventory ?(operation_runner=None) config f = Eio.Switch.run @@ fun sw ->
  ignore (Registry.install_from_store ~sw ~operation_runner config
    |> ok Registry.install_error_to_string);
  f ()
let under_intake config f = match Keeper_shutdown_intake_fence.run_durable_intake_if_open
    ~base_path:config.Workspace.base_path ~keeper_name:"imp" f with
  | Intake_committed value -> value
  | Intake_shutdown_reserved _ -> fail "fixture intake unexpectedly reserved"
let initial config intake_token =
  let creation = Birth.generate ~keeper_name:"imp" () |> ok Fun.id in
  let reserved = Birth.reserve_session ~base_path:config.Workspace.base_path ~intake_token creation |> born in
  let session = Keeper_context_core.create_session ~base_dir:(Birth.session_root reserved)
    ~session_id:(Keeper_id.Trace_id.to_string (Birth.trace_id creation)) in
  let checkpoint,outcome = Keeper_context_core.save_agent_core_checkpoint_classified
    ~base_path:config.Workspace.base_path
    ~runtime_id:"test-runtime" ~keeper_name:"imp" ~agent_name:"imp" ~session
    ~ctx:(Keeper_context_core.create ~eio:true ~system_prompt:"Original initial prompt")
    |> ok (Keeper_context_core.checkpoint_write_error_to_string ~persistence_error_to_string:Fun.id) in
  let seed = Birth.retain_initial reserved ~checkpoint ~outcome |> born in
  let fixture = Masc_test_deps.meta_of_json_fixture
    (`Assoc ["name",`String "imp";"trace_id",`String checkpoint.session_id;
      "activation_mode",`String "manual"]) |> ok Fun.id in
  let meta = {fixture with Keeper_meta_contract.keeper_id=Some (Birth.keeper_uid creation)} in
  creation,reserved,seed,meta,checkpoint,session
let observe config trace_id = Registry.input_checkpoint ~base_path:config.Workspace.base_path ~keeper_name:"imp" ~trace_id |> registered
let unknown config =
  let trace_id = Keeper_id.Trace_id.of_string "trace-unresolved-original" |> ok Fun.id in
  match observe config trace_id with
  | Keeper_chat_operation_store.Prior_input_unavailable -> ()
  | Input_unobserved | Input_observed _ -> fail "new birth erased the unrelated historical floor"
let create config intake_token seed meta =
  match Registry.create_meta ~base_path:config.Workspace.base_path ~intake_token ~initial_input:seed meta |> registered with
  | Some committed -> committed
  | None -> fail "creation did not publish metadata"
let run_input config meta checkpoint session =
  match Registry.run_autonomous_turn ~base_path:config.Workspace.base_path ~keeper_name:"imp" (fun () ->
    let producer = Keeper_input_checkpoint_producer.prepare ~base_path:config.base_path ~keeper_name:"imp"
      ~session_dir:session.Keeper_types.session_dir ~trace_id:meta.Keeper_meta_contract.runtime.trace_id
      ~source:(Some (Keeper_turn_history.Full checkpoint)) |> ok Keeper_input_checkpoint_producer.error_to_string in
    ignore (Keeper_input_checkpoint_producer.publish_autonomous producer (Keeper_turn_history.Full checkpoint)
      |> ok Keeper_input_checkpoint_producer.error_to_string)) |> registered with
  | `Ran () -> () | `Busy _ | `Interrupted -> fail "created trace could not enter the actual input producer"
let test_created_trace_dispatches_and_restarts () = with_workspace (fun config ->
  let meta,checkpoint,session = with_inventory config (fun () ->
    under_intake config (fun intake_token ->
      let _,_,seed,meta,checkpoint,session = initial config intake_token in
      let committed = create config intake_token seed meta in
      (match observe config meta.runtime.trace_id with
       | Input_observed _ -> () | Input_unobserved | Prior_input_unavailable -> fail "birth did not install its exact predecessor");
      (match Registry.create_meta ~base_path:config.Workspace.base_path ~intake_token ~initial_input:seed meta with
       | Error _ -> () | Ok _ -> fail "birth replay recreated a nonempty Owner");
      unknown config;
      run_input config committed checkpoint session;
      committed,checkpoint,session)) in
  with_inventory config (fun () -> unknown config; run_input config meta checkpoint session))
let test_expired_birth_is_not_reconstructed () = with_workspace (fun config ->
  with_inventory config (fun () ->
    let _,_,seed,meta,_,_ = under_intake config (initial config) in
    (match Registry.create_meta ~base_path:config.Workspace.base_path ~initial_input:seed meta with
     | Error _ -> () | Ok _ -> fail "expired creation authority was reconstructed from existing files");
    (match observe config meta.runtime.trace_id with
     | Prior_input_unavailable -> () | Input_unobserved | Input_observed _ -> fail "expired birth granted input authority");
    unknown config))
let test_changed_initial_or_incarnation_is_refused () =
  List.iter (fun change -> with_workspace (fun config -> with_inventory config (fun () ->
    under_intake config (fun intake_token ->
      let _,_,seed,meta,_,session = initial config intake_token in
      let canonical = Checkpoint.agent_core_checkpoint_path ~session_dir:session.session_dir ~session_id:session.session_id in
      let meta = change meta canonical in
      let before = contents canonical in
      (match Registry.create_meta ~base_path:config.Workspace.base_path ~intake_token ~initial_input:seed meta with
       | Error _ -> () | Ok _ -> fail "stale initial evidence granted input authority");
      check string "refusal preserves current checkpoint bytes" before (contents canonical);
      (match observe config meta.runtime.trace_id with
       | Prior_input_unavailable -> () | Input_unobserved | Input_observed _ -> fail "stale initial evidence installed a predecessor");
      unknown config))))
    [(fun meta canonical ->
        let checkpoint = Checkpoint.load_agent_core_exact_snapshot ~session_dir:(Filename.dirname canonical)
          ~session_id:(Keeper_id.Trace_id.to_string meta.Keeper_meta_contract.runtime.trace_id)
          |> ok Checkpoint.checkpoint_ref_load_error_to_string |> Checkpoint.exact_snapshot_checkpoint in
        Out_channel.with_open_bin canonical (fun out -> output_string out
          (Agent_core.Checkpoint.to_string {checkpoint with system_prompt=Some "later edit"})); meta);
     (fun meta _ -> {meta with Keeper_meta_contract.keeper_id=Some (Keeper_id.Uid.generate ())})]
let test_session_collision_preserves_existing_evidence () = with_workspace (fun config ->
  under_intake config (fun intake_token ->
    let creation,_,_,_,_,session = initial config intake_token in
    let canonical = Checkpoint.agent_core_checkpoint_path ~session_dir:session.session_dir ~session_id:session.session_id in
    let before = contents canonical in
    (match Birth.reserve_session ~base_path:config.Workspace.base_path ~intake_token creation with
     | Error cause -> check bool (Birth.error_to_string cause) true (cause=Birth.Session_already_present)
     | Ok _ -> fail "an existing session was accepted as a new birth");
    check string "collision never rewrites the original checkpoint" before (contents canonical)))
let test_uncertain_registration_never_publishes_metadata () =
  List.iter (fun (arm,clear,committed) -> with_workspace (fun config ->
  with_inventory config (fun () ->
    (* Materialise an empty Owner without granting an input relation. *)
    let _,_,expired,expired_meta,_,_ = under_intake config (initial config) in
    (match Registry.create_meta ~base_path:config.Workspace.base_path ~initial_input:expired expired_meta with
     | Error _ -> () | Ok _ -> fail "expired seed unexpectedly created metadata");
    let owner = Registry.get ~base_path:config.base_path ~keeper_name:"imp" |> ok Registry.lookup_error_to_string in
    under_intake config (fun intake_token ->
      let _,_,seed,meta,_,_ = initial config intake_token in
      arm ();
      Fun.protect ~finally:clear (fun () ->
        (match Registry.create_meta ~base_path:config.base_path ~intake_token ~initial_input:seed meta with
         | Error _ -> () | Ok _ -> fail "uncertain registration published metadata");
        check bool "uncertain registration keeps the Owner empty" true
          (Option.is_none (Keeper_owner.projection owner).meta);
        (match observe config meta.runtime.trace_id,committed with
         | Input_observed _,true | Prior_input_unavailable,false -> ()
         | (Input_unobserved | Input_observed _ | Prior_input_unavailable),_ ->
           fail "failed creation misreported the actual committed input relation");
        let path = Keeper_chat_operation_store.path_for_keeper ~keepers_runtime_dir:(Workspace.keepers_runtime_dir config) ~keeper_name:"imp" in
        let execute sql =
          let db = Sqlite3.db_open ~mode:`NO_CREATE path in
          Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close db : bool)) (fun () ->
            check bool "fixture database edit" true (Sqlite3.exec db sql=Sqlite3.Rc.OK)) in
        execute "CREATE TABLE foreign_contract (value TEXT)";
        (match Keeper_owner.wake_operation_drain owner with
         | Error _ -> () | Ok () -> fail "operation integrity damage was not fenced");
        execute "DROP TABLE foreign_contract";
        let _,_,next_seed,next_meta,_,_ = initial config intake_token in
        (match Registry.create_meta ~base_path:config.base_path ~intake_token ~initial_input:next_seed next_meta with
         | Error _ -> () | Ok _ -> fail "new birth bypassed sticky integrity fence");
        (match Registry.input_checkpoint ~base_path:config.base_path ~keeper_name:"imp"
          ~trace_id:next_meta.runtime.trace_id with
         | Error _ -> () | Ok _ -> fail "closed sticky Owner unexpectedly supplied a read");
        (match Keeper_chat_operation_inspection.inspect_outstanding ~path |> stored with
         | Missing_store -> fail "integrity refusal removed the journal"
         | Stored_operations {input_checkpoints;input_history;_} ->
           check bool "read-only primary inspection preserves prior floor" true
             (input_history=Keeper_chat_operation_store.Prior_input_history_unavailable);
           check bool "fenced creation wrote no next trace relation" false
             (List.exists (fun (reference : Keeper_checkpoint_ref.t) ->
               Keeper_id.Trace_id.equal reference.trace_id next_meta.runtime.trace_id) input_checkpoints));
        check bool "no child starts through the uncertain creation" true
          (Option.is_none (Keeper_owner.turn_in_flight owner)))))))
    [(fun () -> Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_before_commit),
      Keeper_chat_operation_store.For_testing.clear_commit_fault,false;
     (fun () -> Keeper_chat_operation_store.For_testing.fail_next_commit Keeper_chat_operation_store.For_testing.Fail_after_commit),
      Keeper_chat_operation_store.For_testing.clear_commit_fault,true]
let writer_record (config : Workspace.config) =
  Keeper_session_record.place ~base_path:config.base_path ~keeper_name:"imp"
;;

let test_born_session_records_first_writer () =
  with_workspace @@ fun config ->
  under_intake config @@ fun intake_token ->
  let _, _, _, _, _, _ = initial config intake_token in
  let place = writer_record config in
  check bool "new trace has a verified empty writer record" true
    (Keeper_session_record.record place = Outside_text_laws.Recorded []);
  let writers = [ Outside_text_laws.Slack_account (Some "T", "U") ] in
  Keeper_session_record.enter place writers |> ok Fun.id;
  check bool "the first Slack writer is retained" true
    (Keeper_session_record.record place = Outside_text_laws.Recorded writers)
;;

let with_existing_session f =
  with_workspace @@ fun config ->
  under_intake config @@ fun intake_token ->
  let creation, _, _, _, _, session = initial config intake_token in
  let place = writer_record config in
  let path = Keeper_session_record.path place in
  Unix.unlink path;
  let enter writers =
    Keeper_session_record.enter_turn place ~trace_id:(Birth.trace_id creation) ~number:1
      ~made_in:[] writers
    |> ok Fun.id
  in
  f config session path enter
;;

let test_existing_empty_session () =
  with_existing_session @@ fun config _ path enter ->
  let place = writer_record config in
  Keeper_session_record.enter place [] |> ok Fun.id;
  check bool "a tool cannot start an unrecorded session" false (Sys.file_exists path);
  let slack = Outside_text_laws.Slack_account (Some "T", "U") in
  let discord = Outside_text_laws.Discord_account "D" in
  enter [ slack ];
  enter [ discord; slack ];
  check bool "the first writer survives the next turn" true
    (Keeper_session_record.record place = Outside_text_laws.Recorded [ discord; slack ]);
  check int "the two lines of a start and two entries" 4
    (List.length (Keeper_session_record.read_lines place |> ok Fun.id))
;;

let test_existing_record_is_not_replaced text () =
  with_existing_session @@ fun _ _ path enter ->
  Out_channel.with_open_bin path (fun ch -> output_string ch text);
  enter [ Outside_text_laws.Discord_account "D" ];
  check string "prior record preserved byte for byte" text (contents path)
;;

(* The history is older than its record: the start says so, and the writers
   nobody named stay beside the ones who arrive. *)
let starts_midway what config arrived =
  check bool what true
    (Keeper_session_record.record (writer_record config)
     = Outside_text_laws.Recorded (arrived @ [ Outside_text_laws.Unknown_writer ]))
;;

let test_checkpoint_starts_midway () =
  with_existing_session @@ fun config session _ enter ->
  let ctx =
    Keeper_context_core.create ~eio:true ~system_prompt:"prompt"
    |> fun ctx ->
    Keeper_context_core.append ctx (Agent_core.Types.make_message ~role:System [ Text "prior result" ])
  in
  ignore (Keeper_context_core.save_agent_core_checkpoint_classified
    ~base_path:config.Workspace.base_path ~runtime_id:"test-runtime"
    ~keeper_name:"imp" ~agent_name:"imp" ~session ~ctx
    |> ok (Keeper_context_core.checkpoint_write_error_to_string ~persistence_error_to_string:Fun.id));
  let discord = [ Outside_text_laws.Discord_account "D" ] in
  enter discord;
  starts_midway "a retained System result is history" config discord
;;

let test_missing_checkpoint_starts_midway () =
  with_existing_session @@ fun config session _ enter ->
  let canonical = Checkpoint.agent_core_checkpoint_path
      ~session_dir:session.Keeper_types.session_dir ~session_id:session.session_id in
  Unix.unlink canonical;
  let discord = [ Outside_text_laws.Discord_account "D" ] in
  enter discord;
  starts_midway "absence is not an empty checkpoint" config discord
;;

let test_reused_keeper_name prepare () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace.base_path in
  prepare base_path;
  under_intake config @@ fun intake_token ->
  let creation, _, _, _, _, _ = initial config intake_token in
  starts_midway "name still carries history at creation" config [];
  let discord = [ Outside_text_laws.Discord_account "D" ] in
  Keeper_session_record.enter_turn (writer_record config)
    ~trace_id:(Birth.trace_id creation) ~number:1 ~made_in:[] discord |> ok Fun.id;
  starts_midway "the next input cannot erase prior writers" config discord
;;

(* The tool-call log goes by the Keeper's name, and a purge leaves its rows.
   What the deleted Keeper wrote there after it read a guest does not reach the
   new one, which sees its own calls and the message that woke it. *)
let test_a_new_keeper_is_shown_nothing_of_the_old_one () =
  let module Calls = Keeper_own_recent_actions in
  let module Scope = Keeper_world_observation_message_scope in
  with_workspace @@ fun config ->
  let base_path = config.Workspace.base_path in
  Fun.protect ~finally:Keeper_tool_call_log.reset_for_testing @@ fun () ->
  Keeper_tool_call_log.init ~base_path ();
  let refused ~trace ~turn tool_name =
    Keeper_tool_call_log.log_call ~keeper_name:"imp" ~tool_name ~input:(`Assoc [])
      ~output_text:"refused" ~duration_ms:1.0 ~wire_outcome:Tool_result.Error ~trace_id:trace
      ~keeper_turn_id:turn ();
    Keeper_tool_call_log.flush_now ()
  in
  refused ~trace:"trace-deleted" ~turn:3 "tool_of_the_old_keeper";
  under_intake config @@ fun intake_token ->
  let creation, _, _, meta, _, _ = initial config intake_token in
  let trace_id = Birth.trace_id creation in
  let calls () =
    let conversation =
      Keeper_session_record.conversation (writer_record config) ~trace_id |> ok Fun.id
    in
    Calls.collect ~conversation ~keeper_name:"imp" ~max_turns:10
    |> ok Fun.id
    |> List.concat_map (fun (turn : Calls.turn) ->
      List.map (fun (call : Calls.call) -> call.tool) turn.calls)
  in
  check (list string) "no call of the deleted Keeper" [] (calls ());
  Keeper_chat_store.append_user_message ~base_dir:base_path ~keeper_name:"imp" ~content:"hello"
    ~surface:(Surface_ref.Dashboard { session_id = None }) ();
  refused ~trace:(Keeper_id.Trace_id.to_string trace_id) ~turn:1 "tool_of_the_new_keeper";
  check (list string) "the calls of its first turn" [ "tool_of_the_new_keeper" ] (calls ());
  check (list string) "the message that woke it" [ "hello" ]
    (Scope.collect_recent_direct_conversation ~config ~meta ()
     |> List.map (fun (line : Scope.recent_direct_line) -> line.content))
;;

let prior_turn base_path =
  let module Store = Keeper_canonical_turn_store in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  ignore (Store.commit_turn ~keepers_dir ~keeper_id:"imp"
    ~turn_id:(Ids.Turn_id.of_string "old:turn") ~input_speaker:None
    ~runtime_kind:Store.Agent_core_http ~runtime_id:"test-runtime"
    ~user_input:"prior request" ~tool_calls_json:(`List []) ~assistant_output:"prior reply"
    ~usage_json:(`Assoc []) ~created_at:1. () |> ok Store.store_error_to_string)
;;

let prior_client base_path =
  let module Store = Keeper_official_client_session_store in
  let tool_surface_sha256 =
    Store.tool_surface_sha256 ~native_posture:Runtime_native_tools.Native_none []
  in
  ignore (Store.claim ~base_path ~keeper_name:"imp" ~expected:None
    ~client_kind:Codex ~owner_epoch:(Store.process_epoch ()) ~runtime_id:"codex.default"
    ~tool_surface_sha256 ~updated_at:1. |> ok Fun.id)
;;

(* A schedule can store its message before the Keeper's first turn. No record
   takes the writers of the message then, and that turn is given it. *)
let waiting_result base_path =
  Keeper_session_record.enter_late
    (Keeper_session_record.place ~base_path ~keeper_name:"imp")
    (Keeper_session_record.Stored_row { made_in = []; trace_id = None })
    ~store:(fun () ->
      Keeper_client_tool_outbox.retain ~base_path ~keeper_name:"imp"
        ~origin:(Keeper_continuation_channel.unrouted "test receipt")
        { thread_id = "schedule"; turn_id = "turn"; call_id = "call"; tool_name = "schedule"
        ; arguments = Unknown; response = `String "the message of a schedule" })
  |> ok Fun.id
;;

let () = run "Keeper input trace birth"
  ["creation authority",[
    test_case "new trace records the first Slack writer" `Quick test_born_session_records_first_writer;
    test_case "existing empty trace records its inputs once" `Quick test_existing_empty_session;
    test_case "preserve a partial writer row" `Quick (test_existing_record_is_not_replaced "partial");
    test_case "preserve a malformed writer row" `Quick (test_existing_record_is_not_replaced "bad\n");
    test_case "retained System message starts the record midway" `Quick test_checkpoint_starts_midway;
    test_case "missing checkpoint starts the record midway" `Quick test_missing_checkpoint_starts_midway;
    test_case "a new Keeper is shown nothing of a deleted one" `Quick
      test_a_new_keeper_is_shown_nothing_of_the_old_one;
    test_case "canonical turn survives reuse of a name" `Quick (test_reused_keeper_name prior_turn);
    test_case "official session survives reuse of a name" `Quick (test_reused_keeper_name prior_client);
    test_case "a result stored before the first turn starts the record midway" `Quick
      (test_reused_keeper_name waiting_result);
    test_case "created trace runs the input producer before and after restart" `Quick test_created_trace_dispatches_and_restarts;
    test_case "expired birth is not reconstructed from absence or files" `Quick test_expired_birth_is_not_reconstructed;
    test_case "changed initial source and Keeper incarnation refuse registration" `Quick test_changed_initial_or_incarnation_is_refused;
    test_case "failed registration preserves actual evidence and respects integrity fences" `Quick test_uncertain_registration_never_publishes_metadata;
    test_case "session collision preserves existing checkpoint evidence" `Quick test_session_collision_preserves_existing_evidence]]
