open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

let test_run_context_binds_generation_before_agent_core_checkpoint () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let base_dir = temp_dir () in
  Eio.Switch.on_release sw (fun () -> cleanup_dir base_dir);
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String "generation-context" ])
    with
    | Ok meta -> meta
    | Error detail -> fail ("meta fixture failed: " ^ detail)
  in
  let shared_context = Agent_core.Context.create () in
  let run_context =
    Keeper_run_context.prepare_run_context
      ~config:(Workspace.default_config base_dir)
      ~meta
      ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
      ~base_dir
      ~runtime_id:"unconfigured-test-runtime"
      ~shared_context
      ()
    |> function
    | Ok context -> context
    | Error (Keeper_run_context.Checkpoint_unread error) ->
      fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
    | Error (Keeper_run_context.Base_prompt_unavailable error) ->
      fail (Keeper_run_context.base_prompt_error_to_string error)
    | Error (Keeper_run_context.Prompt_unrenderable detail) ->
      fail ("unexpected prompt failure: " ^ detail)
    | Error (Keeper_run_context.Turn_system_unreadable detail) ->
      fail ("unexpected turn system failure: " ^ detail)
  in
  check bool "caller-owned context remains the AGENT_CORE context" true
    (run_context.shared_context == shared_context);
  let agent =
    Agent_core.Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:(Agent_core.Types.default_config ~model:"test-model")
      ~context:run_context.shared_context
      ()
  in
  let (_ : Agent_core.Checkpoint.t) = Agent_core.Agent.checkpoint agent in
  ()

let with_run_checkpoint f =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_dir) @@ fun () ->
  let meta =
    match Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "read-error-context" ]) with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session_dir = Filename.concat base_dir session_id in
  Fs_compat.mkdir_p session_dir;
  let checkpoint = make_checkpoint ~session_id ~turn_count:1 ~marker:"saved memory" in
  save_ok ~session_dir checkpoint "seed young Keeper history";
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let config = Workspace.default_config base_dir in
  let prepare ?checkpoint () =
    let admitted =
      Option.map
        (fun checkpoint -> { Keeper_turn_start.checkpoint; recorded_system = None })
        checkpoint
    in
    Keeper_run_context.prepare_run_context ~config ~meta
      ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
      ~base_dir ~runtime_id:"unconfigured-test-runtime" ?admitted ()
  in
  f ~config ~meta ~base_dir ~session_dir ~checkpoint ~path ~prepare
;;

let prepare_error_to_string = function
  | Keeper_run_context.Checkpoint_unread error ->
    Keeper_checkpoint_store.checkpoint_load_error_to_string error
  | Keeper_run_context.Base_prompt_unavailable error ->
    Keeper_run_context.base_prompt_error_to_string error
  | Keeper_run_context.Prompt_unrenderable detail -> detail
  | Keeper_run_context.Turn_system_unreadable detail -> detail
;;

(* Raw file edits can break an already registered slot. The override API
   refuses these values before they reach the turn, so the fixture edits an
   isolated keeper.md after first preparing successfully. It never changes
   the override table, and restores the original directory after the case. *)
let test_unrenderable_prompt_refuses_preparation_typed ~key ~body ~worldview () =
  with_run_checkpoint
  @@ fun ~config ~meta ~base_dir ~session_dir:_ ~checkpoint ~path ~prepare ->
  let original_dir =
    match Prompt_registry.get_markdown_dir () with
    | Some dir -> dir
    | None -> fail "the prompt refusal fixture needs the shipped prompt directory"
  in
  let original_overrides = Prompt_registry.override_entries () in
  let prompt_dir = Filename.concat base_dir "prompt-fixture" in
  Fs_compat.mkdir_p prompt_dir;
  let prompt_path = Filename.concat prompt_dir "keeper.md" in
  let valid_body = "Shared Keeper fixture contract" in
  let valid_worldview = "World fixture contract" in
  let write body worldview =
    Fs_compat.save_file prompt_path
      (Printf.sprintf
         {|---
description: Keeper refusal fixture
---
%s

### worldview
%s

### identity (vars: keeper_name)
<identity>{{keeper_name}}</identity>

### workspace (vars: workspace_root)
<workspace>{{workspace_root}}</workspace>

### tags.system_open
<system>

### tags.system_close
</system>

### tags.instructions_open
<instructions>

### tags.instructions_close
</instructions>
|}
         body worldview)
  in
  let require_prepared () =
    match prepare () with
    | Error error -> fail (prepare_error_to_string error)
    | Ok ctx ->
      check int "preparation retains the saved turn count" 1 ctx.start_turn_count;
      check bool "preparation retains the saved messages" true
        (Keeper_context_runtime.messages_of_context ctx.ctx_work = checkpoint.messages);
      ctx
  in
  write valid_body valid_worldview;
  Fun.protect
    ~finally:(fun () -> Prompt_registry.set_markdown_dir original_dir)
    (fun () ->
      Prompt_registry.set_markdown_dir prompt_dir;
      ignore (require_prepared ());
      let original_checkpoint = Fs_compat.load_file path in
      write body worldview;
      let resolved = Prompt_registry.resolve_prompt key in
      check (option string) "the edited file is not shadowed by an override"
        None resolved.override_value;
      let detail =
        match prepare () with
        | Ok _ -> fail "preparation admitted an unrenderable prompt"
        | Error (Keeper_run_context.Prompt_unrenderable detail) ->
          check bool "the refusal names the edited slot" true
            (String_util.contains_substring detail key);
          detail
        | Error error -> fail ("wrong refusal: " ^ prepare_error_to_string error)
      in
      let prompt_built = ref false in
      let settlement =
        Keeper_agent_run.run_turn ~keeper_turn_id:1 ~approval_admission:Keeper_approval_origin.Unavailable ~config ~meta ~base_dir ~chat_writer:(Lazy.from_val Slack_turn_admission_laws.Not_slack) ~release_post:(fun _ ~draft:_ -> Ok ())
          ~publication_recovery:
            { Keeper_publication_recovery_availability.provider =
                Keeper_publication_recovery_availability.non_runtime_provider
            ; keeper_name = meta.name }
          ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
          ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ())
          ~max_context:4096
          ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
            prompt_built := true;
            fail "an invalid shared prompt reached model prompt construction")
          ~user_message:"continue the saved work"
          ~speaker:(Keeper_turn_principal.Spoke (Person Owner))
          ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
          ~resume:Keeper_turn_resume.Admitted_input
          ~skill_snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture")
          ~tool_authority:
            (Keeper_turn_tool_authority.capture ~config ~keeper_name:meta.name
               ~snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture"))
          ~runtime_id:"unconfigured-test-runtime" ()
      in
      (match settlement.Keeper_agent_run.result with
       | Error (Agent_core.Error.Config (InvalidConfig { field; detail = reported })) ->
         check string "typed prompt refusal" "keeper.prompt" field;
         check string "the diagnosed cause survives" detail reported
       | Error error -> fail (Agent_core.Error.to_string error)
       | Ok _ -> fail "an unrenderable prompt allowed a turn");
      check bool "no model prompt or dispatch was reached" false !prompt_built;
      check string "refusal preserves saved checkpoint bytes" original_checkpoint
        (Fs_compat.load_file path);
      write valid_body valid_worldview;
      let resumed = require_prepared () in
      check bool "the next preparation reads the repaired primary slot" true
        (String_util.contains_substring resumed.system.Keeper_turn_system.text valid_body);
      check string "repair preparation also preserves checkpoint bytes"
        original_checkpoint (Fs_compat.load_file path));
  check (option string) "the prompt directory is restored" (Some original_dir)
    (Prompt_registry.get_markdown_dir ());
  check bool "other prompt overrides are untouched" true
    (original_overrides = Prompt_registry.override_entries ())
;;

(* The same young Keeper has a valid history before and after a failed read.
   A rejected owned-file read models a temporary filesystem fault without
   relying on process privileges or a race. The production turn entrypoint
   must return before building a prompt or reaching a checkpoint writer. *)
let test_checkpoint_read_error_stops_turn ~io_failure () =
  with_run_checkpoint
  @@ fun ~config ~meta ~base_dir ~session_dir ~checkpoint ~path ~prepare ->
  let original = Fs_compat.load_file path in
  let held = path ^ ".held" in
  if io_failure then (
    Unix.rename path held;
    Unix.symlink held path)
  else Fs_compat.save_file path "{ unreadable checkpoint";
  let unread_bytes = Fs_compat.load_file path in
  let expected_error =
    match Keeper_checkpoint_store.load_agent_core ~session_dir
      ~session_id:checkpoint.session_id with
    | Error (Keeper_checkpoint_store.Io_error _ as error) when io_failure -> error
    | Error (Keeper_checkpoint_store.Parse_error _ as error) when not io_failure -> error
    | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
    | Ok _ -> fail "fixture did not cause a checkpoint read error"
  in
  let prompt_built = ref false in
  let result =
    Keeper_agent_run.run_turn ~keeper_turn_id:1 ~approval_admission:Keeper_approval_origin.Unavailable ~config ~meta ~base_dir ~chat_writer:(Lazy.from_val Slack_turn_admission_laws.Not_slack) ~release_post:(fun _ ~draft:_ -> Ok ())
      ~publication_recovery:
        { Keeper_publication_recovery_availability.provider =
            Keeper_publication_recovery_availability.non_runtime_provider
        ; keeper_name = meta.name }
      ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
      ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ())
      ~max_context:4096
      ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
        prompt_built := true;
        fail "a failed checkpoint read reached prompt construction")
      ~user_message:"continue the saved work"
      ~speaker:(Keeper_turn_principal.Spoke (Person Owner))
      ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
      ~resume:Keeper_turn_resume.Admitted_input
      ~skill_snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture")
      ~tool_authority:
        (Keeper_turn_tool_authority.capture ~config ~keeper_name:meta.name
           ~snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture"))
      ~runtime_id:"unconfigured-test-runtime" ()
  in
  let result = result.Keeper_agent_run.result in
  (match result with
   | Error (Agent_core.Error.Io (FileOpFailed { op; path = failed_path; detail })) ->
     check string "the failed operation is a checkpoint load" "load checkpoint" op;
     check string "the failure names the canonical file" path failed_path;
     check string "the store's diagnosed cause survives"
       (Keeper_checkpoint_store.checkpoint_load_error_to_string expected_error) detail
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "an unreadable checkpoint allowed a turn");
  check bool "no prompt or model turn ran" false !prompt_built;
  check string "the failed turn did not overwrite the saved file" unread_bytes
    (Fs_compat.load_file path);
  if io_failure then (Unix.unlink path; Unix.rename held path)
  else Fs_compat.save_file path original;
  match prepare () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    check int "the next tick resumes the original turn count" 1 ctx.start_turn_count;
    check bool "the next tick keeps the original messages" true
      (Keeper_context_runtime.messages_of_context ctx.ctx_work = checkpoint.messages)
;;

(* #38354. A constitution ledger that exists but cannot be read stops the turn
   on the same not-dispatched path as an unreadable checkpoint: no prompt is
   built, so none is sent without the world's articles. Nothing is recorded
   against the ledger, so the next tick after it reads again prepares
   normally, with the articles in its prompt. *)
let test_unreadable_constitution_stops_turn_and_the_next_tick_resumes () =
  with_run_checkpoint
  @@ fun ~config ~meta ~base_dir ~session_dir:_ ~checkpoint:_ ~path:_ ~prepare ->
  let base_path = config.Workspace.base_path in
  let ledger = World_constitution_store.ledger_path ~base_path in
  Fs_compat.mkdir_p ledger;
  let prompt_built = ref false in
  let settlement =
    Keeper_agent_run.run_turn ~keeper_turn_id:1 ~approval_admission:Keeper_approval_origin.Unavailable ~config ~meta ~base_dir ~chat_writer:(Lazy.from_val Slack_turn_admission_laws.Not_slack) ~release_post:(fun _ ~draft:_ -> Ok ())
      ~publication_recovery:
        { Keeper_publication_recovery_availability.provider =
            Keeper_publication_recovery_availability.non_runtime_provider
        ; keeper_name = meta.name }
      ~profile_defaults:Keeper_types_profile_defaults.empty_keeper_profile_defaults
      ~turn_ctx_cell:(Keeper_tool_call_log.create_turn_ctx_cell ())
      ~max_context:4096
      ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
        prompt_built := true;
        fail "an unreadable constitution reached prompt construction")
      ~user_message:"continue the saved work"
      ~speaker:(Keeper_turn_principal.Spoke (Person Owner))
      ~opening:(Keeper_turn_opening.Message { person_caller = None; dashboard_sender = None })
      ~resume:Keeper_turn_resume.Admitted_input
      ~skill_snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture")
      ~tool_authority:
        (Keeper_turn_tool_authority.capture ~config ~keeper_name:meta.name
           ~snapshot:(Skill_catalog_snapshot.config_unreadable ~detail:"unused fixture"))
      ~runtime_id:"unconfigured-test-runtime" ()
  in
  (match settlement.Keeper_agent_run.result with
   | Error (Agent_core.Error.Io (FileOpFailed { op; path = failed_path; detail = _ })) ->
     check string "the failed operation is the constitution read"
       "load constitution ledger" op;
     check string "the failure names the ledger" ledger failed_path
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "an unreadable constitution allowed a turn");
  check bool "no prompt or model turn ran" false !prompt_built;
  Unix.rmdir ledger;
  (* The read admits a norm only from an author the roster names, and the
     roster is the persisted Keeper metadata. *)
  let meta_path = Keeper_types_profile.keeper_meta_path config meta.name in
  Fs_compat.mkdir_p (Filename.dirname meta_path);
  Yojson.Safe.to_file meta_path (Keeper_meta_json.meta_to_json meta);
  let article = "open before you record" in
  let written =
    match
      World_constitution_types.make
        ~id:(World_constitution_types.Article_id.generate ())
        ~text:article ~author:meta.name ~at:0.0 ~evidence:[]
    with
    | Ok written -> written
    | Error invalid -> fail (World_constitution_types.invalid_to_string invalid)
  in
  (match
     World_constitution_store.append_at ~base_path ~expected_end_offset:0
       (World_constitution_types.Added written)
   with
   | Ok () -> ()
   | Error error -> fail (World_constitution_store.append_error_to_string error));
  let carries text =
    let n = String.length text and m = String.length article in
    let rec scan i =
      i + m <= n && (String.equal (String.sub text i m) article || scan (i + 1))
    in
    scan 0
  in
  match prepare () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    check bool "the next tick's prompt carries the article" true
      (carries ctx.system.Keeper_turn_system.text)
;;

(* #38354: an autonomous turn sends the base prompt the run context built, not
   a second render. Whatever the caller's callback returns lands in the
   dynamic context only. *)
let test_autonomous_turn_sends_the_run_context_base_prompt () =
  with_run_checkpoint
  @@ fun ~config ~meta ~base_dir:_ ~session_dir:_ ~checkpoint:_ ~path:_ ~prepare ->
  match prepare () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    let world_state = "## Current World State\nfixture frame" in
    let prompt_ctx =
      Keeper_run_prompt.build_turn_context ~ctx
        ~build_turn_prompt:(fun ~base_system_prompt:_ ~messages:_ ->
          { Keeper_agent_prompt_metrics.dynamic_context = world_state
          ; dynamic_context_for_tools = None })
        ~user_message:"Continue."
        ~input_metadata:
          (Keeper_input_speaker.metadata
             (Keeper_input_speaker.Host_prompt
                (Keeper_input_speaker.Autonomous_wake { answered_asks = [] })))
        ~config ~meta
        ~turn_ref:
          (Ids.Turn_ref.make
             ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
             ~absolute_turn:2)
        ~history_user_source:Keeper_types_support.World_state_prompt
        ~user_turn_record:Keeper_run_prompt.Skip_already_checkpointed_user_turn
        ~start_turn_count:ctx.start_turn_count
    in
    check string "the request's system prompt is the run context's base prompt"
      ctx.system.Keeper_turn_system.text
      prompt_ctx.Keeper_run_prompt.turn_system.Keeper_turn_system.text;
    check string "the callback's text rides the dynamic context"
      world_state prompt_ctx.Keeper_run_prompt.dynamic_context
;;

(* Production ACP -> Agent Core HTTP failover proof: a Keeper with an existing
   HTTP checkpoint ("hello" / "saved memory") runs an ACP turn recorded in
   Keeper_canonical_turn_store; the next HTTP prepare_run_context hydrates ONLY
   the missing ACP turn into ctx_work without duplicating the earlier checkpoint. *)
let test_prepare_run_context_hydrates_acp_canonical_turn () =
  with_run_checkpoint
  @@ fun ~config ~meta ~base_dir:_ ~session_dir:_ ~checkpoint:_ ~path:_ ~prepare ->
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  let require_c = function
    | Ok v -> v
    | Error err -> fail (Keeper_canonical_turn_store.store_error_to_string err)
  in
  ignore
    (Keeper_canonical_turn_store.commit_turn ~input_speaker:None
       ~keepers_dir
       ~keeper_id:meta.name
       ~turn_id:(Ids.Turn_id.of_string "trace-http:1")
       ~runtime_kind:Keeper_canonical_turn_store.Agent_core_http
       ~runtime_id:"glm:1"
       ~user_input:"hello"
       ~tool_calls_json:(`List [])
       ~assistant_output:"saved memory"
       ~usage_json:(`Assoc [])
       ~created_at:10.0
       ()
     |> require_c);
  ignore
    (Keeper_canonical_turn_store.commit_turn ~input_speaker:None
       ~keepers_dir
       ~keeper_id:meta.name
       ~turn_id:(Ids.Turn_id.of_string "acp:sess-failover:2")
       ~runtime_kind:Keeper_canonical_turn_store.Acp_cli
       ~runtime_id:"antigravity_acp:opus"
       ~user_input:"ACP failover user prompt"
       ~tool_calls_json:(`List [])
       ~assistant_output:"ACP failover assistant conclusion"
       ~usage_json:(`Assoc [])
       ~created_at:20.0
       ()
     |> require_c);
  match prepare () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    let msgs = Keeper_context_runtime.messages_of_context ctx.ctx_work in
    let texts =
      msgs
      |> List.concat_map (fun (m : Agent_core.Types.message) ->
        List.filter_map (function Agent_core.Types.Text s -> Some s | _ -> None) m.content)
    in
    let count needle =
      List.length (List.filter (fun s -> String_util.contains_substring s needle) texts)
    in
    check int "checkpoint HTTP turn appears once (not duplicated)" 1 (count "saved memory");
    check int "canonical ACP failover turn hydrated into HTTP ctx_work" 1
      (count "ACP failover assistant conclusion")
;;

let test_unreadable_path_is_not_an_absent_checkpoint () =
  with_run_checkpoint
  @@ fun ~config:_ ~meta:_ ~base_dir:_ ~session_dir:_ ~checkpoint:_ ~path ~prepare ->
  let held = path ^ ".held" in
  Unix.rename path held;
  Unix.symlink (path ^ ".missing") path;
  (match prepare () with
   | Error (Keeper_run_context.Checkpoint_unread (Keeper_checkpoint_store.Io_error _)) -> ()
   | Error error -> fail (prepare_error_to_string error)
   | Ok _ -> fail "a failed path lookup was treated as an absent checkpoint");
  check bool "the unreadable canonical path was not replaced" true
    ((Unix.lstat path).Unix.st_kind = Unix.S_LNK);
  Unix.unlink path;
  Unix.rename held path
;;

let test_superseded_context_can_start_fresh () =
  with_run_checkpoint
  @@ fun ~config:_ ~meta:_ ~base_dir:_ ~session_dir ~checkpoint ~path ~prepare ->
  let (_ : string) = with_canonical_at_version ~session_dir
      ~session_id:checkpoint.session_id
      ~version:(Agent_core.Checkpoint.checkpoint_version - 1) in
  let original = Fs_compat.load_file path in
  match prepare () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    check int "the deliberate version cut starts fresh" 0 ctx.start_turn_count;
    check bool "restart evidence follows the first accepted save" true
      (ctx.saved_history = Keeper_run_context.Saved_history_superseded);
    check string "preparation alone does not replace the old checkpoint" original
      (Fs_compat.load_file path)
;;

let test_admitted_checkpoint_is_the_run_history_source () =
  with_run_checkpoint
  @@ fun ~config:_ ~meta:_ ~base_dir:_ ~session_dir:_ ~checkpoint ~path ~prepare ->
  Fs_compat.save_file path "{ unreadable checkpoint";
  match prepare ~checkpoint () with
  | Error error -> fail (prepare_error_to_string error)
  | Ok ctx ->
    check int "the admitted continuation retains its turn count" 1 ctx.start_turn_count;
    check bool "the admitted continuation supplies its full history" true
      (Keeper_context_runtime.messages_of_context ctx.ctx_work = checkpoint.messages);
    check string "preparation does not write the canonical file" "{ unreadable checkpoint"
      (Fs_compat.load_file path)
;;

let suites =
  [ ( "run context"
    , [ test_case "run context binds generation before AGENT_CORE checkpoint" `Quick
            test_run_context_binds_generation_before_agent_core_checkpoint
      ; test_case "unrenderable fragment refuses the turn and recovers" `Quick
            (test_unrenderable_prompt_refuses_preparation_typed
               ~key:Prompt_names.keeper_worldview
               ~body:"Shared Keeper fixture contract"
               ~worldview:"broken {{unresolved_test_variable}}")
      ; test_case "unrenderable primary prompt refuses the turn and recovers" `Quick
            (test_unrenderable_prompt_refuses_preparation_typed
               ~key:Prompt_names.keeper
               ~body:"broken {{unresolved_test_variable}}"
               ~worldview:"World fixture contract")
      ; test_case "empty primary prompt refuses the turn and recovers" `Quick
            (test_unrenderable_prompt_refuses_preparation_typed
               ~key:Prompt_names.keeper ~body:""
               ~worldview:"World fixture contract")
      ; test_case "checkpoint I/O failure stops the turn and preserves history" `Quick
            (test_checkpoint_read_error_stops_turn ~io_failure:true)
      ; test_case "checkpoint parse failure stops the turn and preserves history" `Quick
            (test_checkpoint_read_error_stops_turn ~io_failure:false)
      ; test_case "an unreadable constitution stops the turn and the next tick resumes"
            `Quick test_unreadable_constitution_stops_turn_and_the_next_tick_resumes
      ; test_case "an autonomous turn sends the run context's base prompt" `Quick
            test_autonomous_turn_sends_the_run_context_base_prompt
      ; test_case "an unreadable path is not an absent checkpoint" `Quick
            test_unreadable_path_is_not_an_absent_checkpoint
      ; test_case "a deliberate checkpoint version cut still starts fresh" `Quick
            test_superseded_context_can_start_fresh
      ; test_case "an admitted checkpoint is the continuation history source" `Quick
            test_admitted_checkpoint_is_the_run_history_source
      ; test_case "prepare_run_context hydrates ACP canonical turn without duplicating checkpoint" `Quick
            test_prepare_run_context_hydrates_acp_canonical_turn
      ] )
  ]
