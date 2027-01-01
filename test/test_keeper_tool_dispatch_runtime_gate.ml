open Alcotest
open Test_keeper_tool_dispatch_runtime_fixture

(* What the operator's window currently says. The store takes the window as an
   argument -- it is reachable from a raw Domain, where reading a setting
   raises -- so every caller names it. These cases are not about the window and
   pass what production passes. *)
let history_retained () =
  File_setting.(read checkpoint_history_retained)

module Workspace = Masc.Workspace

(* Model responses are a real app-server process fixture. Gate authority and
   replay below use the existing Keeper dispatcher and durable stores. *)
let native_gate_fixture ?(refuse_resumed_input=false) ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~deferred () =
  let write path text = Out_channel.with_open_bin path (fun out -> output_string out text) in
  let capture = Filename.concat config.Workspace.base_path "native-gate-requests.jsonl" in
  let command = Filename.concat config.base_path "native-gate-codex" in
  write command (Printf.sprintf {|#!/usr/bin/env python3
import json, sys
if '--masc-warmup' in sys.argv:
    sys.exit(0)
capture = %S
refuse_resumed_input = %s
resumed = False
turn = 'original-turn'
def emit(x): print(json.dumps(x), flush=True)
def finish():
    item = {'type':'agentMessage','id':'final','text':'native Gate fixture finished','phase':'final_answer'}
    emit({'method':'item/completed','params':{'threadId':'gate-thread','turnId':turn,'completedAtMs':1,'item':item}})
    emit({'method':'turn/completed','params':{'threadId':'gate-thread','turn':{'id':turn,'items':[item],'status':'completed'}}})
for line in sys.stdin:
    r = json.loads(line)
    with open(capture,'a') as out: out.write(json.dumps(r)+'\n')
    method, ident = r.get('method'), r.get('id')
    if method == 'initialize':
        emit({'id':ident,'result':{'userAgent':'fixture/0.147.0','codexHome':'/tmp/codex','platformFamily':'unix','platformOs':'linux'}})
    elif method == 'account/read':
        emit({'id':ident,'result':{'account':{'type':'chatgpt','email':'fixture@example.test','planType':'pro'},'requiresOpenaiAuth':True}})
    elif method in ('thread/start','thread/resume'):
        resumed = method == 'thread/resume'
        turn = 'resumed-turn' if resumed else 'original-turn'
        emit({'id':ident,'result':{'thread':{'id':'gate-thread'},'model':'gate-fixture'}})
    elif method == 'thread/inject_items':
        emit({'id':ident,'result':{}})
    elif method == 'turn/start' and resumed and refuse_resumed_input:
        emit({'id':ident,'error':{'code':-32602,'message':'Input exceeds the maximum length','data':{'input_error_code':'input_too_large','actual_chars':2000000,'max_chars':1048576}}})
    elif method == 'turn/start':
        emit({'id':ident,'result':{'turn':{'id':turn}}})
        if resumed: finish()
        else: emit({'id':'gate-call','method':'item/tool/call','params':{'threadId':'gate-thread','turnId':turn,'callId':'gate-call','tool':'WebSearch','namespace':None,'arguments':{}}})
    elif method is None and ident == 'gate-call': finish()
|} capture (if refuse_resumed_input then "True" else "False"));
  Unix.chmod command 0o700;
  let config_path = Filename.concat config.base_path "native-gate-runtime.toml" in
  write config_path (Printf.sprintf {|
[providers.official]
protocol = "codex-app-server"
command = %S
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "primary" }]
[runtime.orders.gate]
steps = [{ service = "codex", model = "gate-fixture" }]
[runtime.services.codex.models.gate-fixture]
max-context = 400000
[runtime.services.codex.models.primary]
max-context = 400000
|} command);
  let executions = ref 0 in
  let tool = Agent_core.Tool.create ~name:"WebSearch" ~description:"Actual deferred Gate receipt" ~parameters:[]
    (fun _ -> incr executions;
      Ok {Agent_core.Types.content=deferred.Masc.Keeper_tool_execution.raw_output; content_blocks=None; _meta=None}) in
  let run ?continuation ?(goal_blocks=None) ?(on_runtime_ready=(fun () -> ())) ~goal ~on_transmitted () =
    let saved = Runtime_config_commit.For_testing.snapshot () in
    (* The Keeper's Codex folder is made in the user config directory. *)
    Masc_test_deps.with_user_config_dir @@ fun _ ->
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
      (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
      on_runtime_ready ();
      let native_runtime = match Runtime.get_runtime_by_id "official.gate-fixture" with
        | Some runtime -> runtime
        | None -> fail "native Gate fixture runtime missing" in
      let native_config = match native_runtime.Runtime_instance.execution with
        | Runtime_execution.Codex_app_server config -> config
        | Agent_core _ | Claude_code _ | Acp _ ->
          fail "native Gate fixture runtime missing" in
      Masc.Keeper_codex_runtime.run ~read_retained_media:None ~outbox_viewer:Masc.Keeper_client_tool_outbox.Unowned_only ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id })
        ~context_window:(Some (Runtime_instance.max_context_of_runtime native_runtime))
        ~configured_reasoning_effort:native_runtime.model.reasoning_effort
        ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
          ~runtime:native_runtime) ?official_client_continuation:continuation
        ~runtime_id:"official.gate-fixture" ~keeper_name:meta.Masc.Keeper_meta_contract.name
        ~turn_start:(Masc.Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~history_front:Masc.Keeper_turn_history.starts_whole
        ~pre_tool_rejects:(ref []) ~base_path:config.base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path:config.base_path) ~goal ~goal_blocks
        ~system_prompt:"Inspect the exact Gate result and continue the original operation after its resolution."
        ~tools:[tool] ~initial_messages:[] ~model_input_projection:None
        ~on_transmitted_model_input:on_transmitted ~hooks:None ~context_injector:None
        ~context:(Some (Agent_core.Context.create ())) ~event_bus:None ~raw_trace:None ~on_event:None
        ~effect_cell:(Masc.Keeper_official_client_attempt.Effect_cell.create ())
        ~account:(Masc_test_deps.authorized_account native_config.account_home)
        ~config:native_config ()) in
  run, capture, executions

(* What hands a resolved approval to the request that waits for it. *)
type handed_over_by =
  | The_reconciliation
  | A_heartbeat_cycle
  | A_server_start

let test_direct_gate_current_history_resume ?(handed_over_by=The_reconciliation) ?(failed_producer=false) ?(source_unavailable=false) ?(retention_rollover=false) ?(advance_native=false) ?(recover_binding=false) ?(recover_retention=false) ?one_shot ?(native_output_rejected=false) ?(native_resume_refused=false) ?(native_blocks=false) ?(native=false) ?(checkpoint_failure=false) ?(runtime_failure=false) ?(binding_failure=false) decision () =
  with_exec_fixture ~process:native ~bind_eio_context:native "direct_gate_current_history"
    (fun ~config ~meta ~publication_recovery ~ctx_work ->
      let require label = function Ok value -> value | Error _ -> fail (label ^ " failed") in
      let module Registry = Masc.Keeper_owner_registry in
      let module Gate = Masc.Keeper_direct_gate_continuation in
      let module Checkpoint = Masc.Keeper_checkpoint_store in
      let base_path = config.Workspace.base_path and keeper_name = meta.name in
      let owner = Registry.get ~base_path ~keeper_name |> require "owner" in
      let operation_id = Keeper_chat_operation.Operation_id.of_string "original-gate-operation"
        |> require "operation ID" in
      let input = `Assoc ["message", `String "Finish the original research";
        "task_id", `String "research-task"; "attachments", `List [`String "original-attachment"];
        "channel", `String "original-channel"] in
      let canonical = Keeper_chat_operation.canonical_json input |> require "canonical input" in
      Registry.submit_operation ~base_path ~keeper_name ~operation_id ~source:(`Assoc []) ~input:canonical
        |> require "submit original" |> ignore;
      let claimed = Masc.Keeper_owner.claim_next_operation owner |> require "claim original" in
      check bool "original claim" true (Option.is_some claimed);
      Masc.Keeper_gate_mode.set config ~actor:"test" Masc.Keeper_gate_mode.Manual |> require "manual mode" |> ignore;
      check bool "non-Gate errors do not require a fabricated producer receipt" false
        (Gate.suspend ~source:(Error "no checkpoint was produced") ~config ~keeper_name ~operation_id
          ~session_dir:"unused-with-no-gate" ~session_id:"unused-with-no-gate" ~approval_ids:[] () |> require "no Gate transition");
      let human_review = match one_shot with Some `Human_review -> true | Some `Ordinary | None -> false in
      let one_shot = Option.is_some one_shot in
      let operation = if human_review then Masc.Keeper_gate.(scoped_review_operation Person_only) else "unreplayed_operation" in
      let one_shot_request : Masc.Keeper_gate.request =
        {keeper_name; operation; effect_kind=Outside_text_laws.Writes_outside; call_summary=None;
         input=`Assoc ["message", `String "Exact one-shot input"];
         base_path; sandbox_profile=None; causal_context=None; task_id=None;
         continuation_channel=None} in
      let request_review ?cycle_grant () =
        let authorize ~answer ~(approved : Keeper_approval_queue_rules_types.pending_approval) =
          if answer = Masc.Keeper_approval_queue_grant.Answered_by_person "reviewer"
             && Yojson.Safe.equal approved.input one_shot_request.input
          then Masc.Keeper_gate.Eligible else Masc.Keeper_gate.Ineligible in
        Masc.Keeper_gate.decide_review ?cycle_grant ~authorize one_shot_request |> require "request human review" in
      let deferred = if one_shot then (
        let decision = if human_review then request_review ()
          else Masc.Keeper_gate.decide ~keeper_always_allow:false one_shot_request in
        match decision with
        | Masc.Keeper_gate.Deferred {approval_id; _} ->
          Masc.Keeper_tool_execution.deferred_external_effect_data ~approval_id
            (Masc.Keeper_gate.decision_to_yojson decision)
        | _ -> fail "one-shot fixture did not defer")
        else execute_call_on_full_surface ~config ~meta ~publication_recovery ~ctx_work
          ~gate_context:(fun () -> {Masc.Keeper_gate.turn_id=Some 18; origin=Keeper_approval_origin.unavailable; snapshot=(fun () -> `Assoc [])})
          ~name:"WebSearch" ~input:(`Assoc ["query", `String "original research evidence"; "limit", `Int 1]) () in
      let approval_id = match deferred.deferred_kind with
        | Some (Masc.Keeper_tool_execution.External_effect_deferred {approval_id=Some id}) -> id
        | None | Some Masc.Keeper_tool_execution.Generic_deferred
        | Some (Masc.Keeper_tool_execution.External_effect_deferred {approval_id=None}) -> fail "producer lost typed Gate identity" in
      let native_settlement = ref None in
      let native_fixture = if native then Some (native_gate_fixture ~refuse_resumed_input:native_resume_refused ~config ~meta ~deferred ()) else None in
      let () = match native_fixture with
        | None -> ()
        | Some (run, _, executions) ->
          let actual = run ~goal:"Finish the original research" ~on_transmitted:(fun _ -> ()) () in
          native_settlement := actual.Masc.Keeper_codex_runtime.outcome.settled_session;
          (match actual.Masc.Keeper_codex_runtime.outcome.result with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
          check int "native tool receives the actual deferred Gate receipt once" 1 !executions in
      let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
      let root = Masc.Keeper_fs.session_base_dir config in
      ignore (Masc.Keeper_fs.ensure_dir root);
      let session_dir = Filename.concat root session_id in
      ignore (Masc.Keeper_fs.ensure_dir session_dir);
      let context = Agent_core.Context.create_sync () in
      let scope = Keeper_execution_scope_id.direct_operation operation_id in
      let frame = Keeper_repetition_snapshot.admit Keeper_repetition_snapshot.empty
        (Keeper_repetition_snapshot.Fresh scope) |> require "original scope" in
      let frame = if native then
        let observation = Keeper_repetition_snapshot.observation ~tool_name:"Write"
          ~input_fingerprint:(Some (Agent_core_sha256.digest_string "prior input"))
          ~output_fingerprint:(Some (Agent_core_sha256.digest_string "prior output"))
          |> require "prior applied effect" in
        Keeper_repetition_snapshot.record frame ~scope observation |> require "prior effect ownership"
        else frame in
      let saved_frame = if native then
        let other = Keeper_chat_operation.Operation_id.of_string "old-agent-core-operation" |> require "old operation" in
        Keeper_repetition_snapshot.admit frame (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation other))
          |> require "old canonical scope" else frame in
      Masc.Keeper_repetition_scope.save context saved_frame;
      (* A turn can read the history from a message that names its turn on. *)
      let names_turn turn (message : Agent_core.Types.message) =
        { message with metadata =
            [ Masc.Keeper_turn_ref_metadata.canonical_key
            , `String (Printf.sprintf "%s#%d" session_id turn) ] } in
      let newer_message = names_turn 2 (Agent_core.Types.user_msg "Independent newer user context") in
      let original = Masc.Keeper_context_runtime.checkpoint_of_context ctx_work in
      let original = {original with Agent_core.Checkpoint.session_id; context;
        messages=[names_turn 1 (Agent_core.Types.user_msg "Finish the original research");
          Agent_core.Types.assistant_msg "Earlier completed effect receipt remains available"]} in
      Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir original |> require "original checkpoint" |> ignore;
      if checkpoint_failure then (
        let channel = open_out_bin (Filename.concat session_dir "accepted-checkpoints") in
        output_string channel "retention destination is not a directory";
        close_out channel);
      let runtime_lane = if runtime_failure then Some
        (Masc.Keeper_walk_order.restore_deferred_runtime_lane ~assignment_id:"frozen-direct-assignment"
          ~failed_runtime_id:"primary.fixture" ~next_runtime_id:"alternate.fixture"
          ~later_runtime_ids:["final.fixture"]
          ~failure:(Agent_core.Error.Internal "fixture typed runtime failure")) else None in
      let source = if native then
        Gate.Returned_official_client {settled_session=(match !native_settlement with Some value -> value | None -> fail "native producer dropped settlement");frame}
        else if failed_producer || runtime_failure then
          Gate.Captured_agent_core (Masc.Keeper_turn_history.exact_snapshot ~expected_session_id:meta.runtime.trace_id (Masc.Keeper_turn_history.Full original) |> require "failed producer immutable capture")
        else Gate.Returned_agent_core (Masc.Keeper_turn_history.Full original) in
      let unavailable_path = if not source_unavailable then None else
        Some (if native then Masc.Keeper_official_client_session_store.path ~base_path ~keeper_name |> require "native source path"
          else Checkpoint.agent_core_checkpoint_path ~session_dir ~session_id) in
      Option.iter (fun path -> Unix.rename path (path ^ ".held")) unavailable_path;
      let suspend () = Gate.suspend ~source:(Ok source) ?runtime_lane ~config ~keeper_name ~operation_id ~session_dir ~session_id ~approval_ids:[approval_id] () in
      check bool "actual yield parks the same operation" true
        ((if binding_failure then Masc.Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path suspend
          else suspend ()) |> require "suspend");
      Option.iter (fun path -> Unix.rename (path ^ ".held") path) unavailable_path;
      check bool "unresolved request is not claimable" true
        ((Masc.Keeper_owner.claim_next_operation owner |> require "pending claim") = None);
      if checkpoint_failure || binding_failure then (
        let binding = match Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "durable binding" with
          | Some value -> value | None -> fail "missing unresolved Gate binding" in
        check bool "producer approval identity retained before lookup" true (binding.approval_ids = [approval_id]);
        check bool "only an observed exact source becomes a recovery candidate" (not binding_failure)
          (Option.is_some binding.unconfirmed_wait);
        (match runtime_lane, binding.runtime_suffix with
         | None, None -> ()
         | Some expected, Some actual ->
           check string "runtime assignment retained without checkpoint authority" expected.assignment_id actual.assignment_id;
           check bool "runtime suffix retained without checkpoint authority" true
             (expected.next_runtime_id :: expected.later_runtime_ids = actual.next_runtime_id :: actual.later_runtime_ids)
         | None, Some _ | Some _, None -> fail "lost frozen suffix during Gate binding failure");
        let original_operation = Registry.exact_operation ~base_path ~keeper_name operation_id |> require "retained original" in
        check bool "retention failure preserves original input" true
          (match original_operation with Some (operation : Keeper_chat_operation.t) -> operation.input=Some canonical | None -> false);
        check bool "unconfirmed checkpoint is explicit nonterminal state" true
          ((Gate.pending ~base_path ~keeper_name ~operation_id |> require "pending reconciliation")
           = Some Gate.Checkpoint_reconciliation);
        Masc.Keeper_approval_queue.resolve_with_policy ~base_path ~id:approval_id ~decision
          ~source:Keeper_approval_queue_rules_types.Auto_judge () |> require "resolved despite retention failure" |> ignore;
        (if binding_failure then
           Masc.Keeper_approval_queue.For_testing.with_unavailable_workspace ~base_path
             (fun () -> Gate.reconcile ~config ~meta)
         else Gate.reconcile ~config ~meta) |> require "do not invent checkpoint";
        check bool "approval cannot authorize missing checkpoint replay" true
          ((Masc.Keeper_owner.claim_next_operation owner |> require "no blind retry") = None);
        if retention_rollover then (
          let independent = Keeper_chat_operation.Operation_id.of_string "independent-history-rollover" |> require "rollover operation" in
          let independent_frame = Keeper_repetition_snapshot.admit frame
            (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation independent)) |> require "rollover scope" in
          for index = 1 to 20 do
            let context = Agent_core.Context.create_sync () in
            Masc.Keeper_repetition_scope.save context independent_frame;
            let later = {original with Agent_core.Checkpoint.context;
              turn_count=original.turn_count + index;
              messages=original.messages @ List.init index (fun offset ->
                Agent_core.Types.user_msg ("Independent history " ^ string_of_int (offset + 1)));
              created_at=original.created_at +. float_of_int index} in
            (match Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
              ~history_retained:(history_retained ()) ~session_dir later |> require "rolling history during accepted-store outage" with
             | Checkpoint.Saved _ -> ()
             | _ -> fail "rolling history was not installed")
          done);
        if recover_retention then (
          Unix.unlink (Filename.concat session_dir "accepted-checkpoints");
          if retention_rollover then (
            let binding = Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "durable original payload" |> Option.get in
            let reference = match Keeper_semantic_execution.preparation_checkpoint binding.preparation with
              | Keeper_semantic_execution.Agent_core reference -> reference
              | Keeper_semantic_execution.Official_client _ -> fail "rollover changed source owner" in
            let holds_original name =
              let bytes = In_channel.with_open_bin (Filename.concat session_dir name) In_channel.input_all in
              match Checkpoint.exact_snapshot_of_head_bytes ~session_dir
                ~expected_session_id:reference.Keeper_checkpoint_ref.trace_id bytes with
              | Ok snapshot -> Keeper_checkpoint_ref.equal reference (Checkpoint.exact_snapshot_reference snapshot)
              | Error _ -> false in
            check bool "original source was actually pruned from rolling history" false
              (List.exists holds_original (Checkpoint.list_agent_core_history_files ~session_dir)))));
      if advance_native then (
        let module Native = Masc.Keeper_official_client_session_store in
        let expected = Native.load ~base_path ~keeper_name |> require "original native owner" |> Option.get in
        let claimed = Native.claim ~base_path ~keeper_name ~expected:(Some expected)
          ~client_kind:expected.client_kind ~runtime_id:expected.runtime_id
          ~owner_epoch:(Native.process_epoch ()) ~tool_surface_sha256:expected.tool_surface_sha256
          ~updated_at:100. |> require "independent native claim" in
        let active = Native.mark_active ~base_path ~keeper_name ~expected:claimed
          ~session_id:"independent-native-session" ~updated_at:101. |> require "independent native session" in
        let starting = Native.mark_turn_starting ~base_path ~keeper_name ~expected:active
          ~session_id:"independent-native-session" ~updated_at:101.5 |> require "independent native admission" in
        let started = Native.mark_turn_started ~base_path ~keeper_name ~expected:starting
          ~session_id:"independent-native-session" ~turn_id:"independent-native-turn"
          ~turn_count:(expected.turn_count + 1) ~updated_at:102. |> require "independent native turn" in
        Native.settle ~base_path ~keeper_name ~expected:started ~session_id:"independent-native-session"
          ~turn_id:"independent-native-turn" ~updated_at:103. |> require "independent native settlement" |> ignore;
        Gate.reconcile ~config ~meta |> require "reconcile after the replacement";
        check bool "the decision releases the request although its conversation is replaced" true
          (Option.is_some (Masc.Keeper_owner.claim_next_operation owner |> require "claim the decided request"));
        (match Gate.load ~config ~meta ~operation_id ~session_dir ~from:(fun () -> 0) with
         | Error (Gate.Next_turn_goes_on (Gate.Conversation_elsewhere _)) -> ()
         | Error (Gate.Next_turn_goes_on (Gate.Could_not_go_on why) | Gate.Wait_unreadable why) -> fail why
         | Error (Gate.Decision_unusable _) -> fail "the replaced conversation cost the request its decision"
         | Ok _ -> fail "a later native session took the place of the original one");
        check bool "the refused request keeps its answer for the next turn" true
          (match Registry.direct_gate_state ~base_path ~keeper_name ~operation_id |> require "refused wait" with
           | Some {Keeper_semantic_execution.resolution=Some _; _} -> true
           | Some {Keeper_semantic_execution.resolution=None; _} | None -> false));
      if recover_binding then (
        Gate.reconcile ~config ~meta |> require "recover original preparation after authority repair";
        check bool "repaired preparation leaves unresolved binding state" true
          ((Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "repaired binding") = None));
      if (not checkpoint_failure && not binding_failure) || recover_retention || recover_binding then (
      (* A different completed turn appends history while the original waits. *)
      let newer_context = if recover_retention then (
        let independent = Keeper_chat_operation.Operation_id.of_string "independent-during-retention-failure" |> require "independent operation" in
        let context = Agent_core.Context.create_sync () in
        let independent_frame = Keeper_repetition_snapshot.admit frame
          (Keeper_repetition_snapshot.Fresh (Keeper_execution_scope_id.direct_operation independent)) |> require "independent scope" in
        Masc.Keeper_repetition_scope.save context independent_frame; context) else original.context in
      let intermediate = if retention_rollover then List.init 20 (fun offset ->
        Agent_core.Types.user_msg ("Independent history " ^ string_of_int (offset + 1))) else [] in
      let newer = {original with Agent_core.Checkpoint.messages=original.messages @ intermediate @
        [newer_message];
        turn_count=original.turn_count + (if retention_rollover then 21 else 1);
        context=newer_context; created_at=original.created_at +. 21.} in
      (match Checkpoint.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir newer |> require "newer history" with
       | Checkpoint.Saved _ -> ()
       | _ -> fail "newer history was not installed");
      let before_reconcile = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
        |> require "current checkpoint before reconciliation" in
      Gate.reconcile ~config ~meta |> require "pending reconciliation";
      let after_reconcile = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
        |> require "current checkpoint after reconciliation" in
      check bool "source retention leaves the newer canonical unchanged" true
        (Keeper_checkpoint_ref.equal (Checkpoint.exact_snapshot_reference before_reconcile)
           (Checkpoint.exact_snapshot_reference after_reconcile));
      if not recover_retention && not recover_binding then (
        check bool "no resolution invented" true
          ((Masc.Keeper_owner.claim_next_operation owner |> require "still pending") = None);
        (if human_review then
           let reviewer = Masc.Keeper_approval_reviewer.For_testing.dashboard @@ fun ~keeper ->
             check string "review names the suspended Keeper" keeper_name keeper;
             Some (Authz_types.User_id.of_string "reviewer" |> require "reviewer identity") in
           Masc.Keeper_approval_queue.resolve_as_reviewer ~base_path ~id:approval_id ~decision ~reviewer ()
         else Masc.Keeper_approval_queue.resolve_with_policy ~base_path ~id:approval_id ~decision
           ~source:Keeper_approval_queue_rules_types.Auto_judge ())
        |> require "authoritative resolution" |> ignore)
      else if recover_retention then (
        check bool "confirmed recovery leaves unresolved binding state" true
          ((Registry.direct_gate_binding ~base_path ~keeper_name ~operation_id |> require "reconciled binding") = None);
        let state = Registry.direct_gate_state ~base_path ~keeper_name ~operation_id |> require "confirmed exact wait" |> Option.get in
        let reference = match state.waiting.checkpoint with Keeper_semantic_execution.Agent_core value -> value
          | Keeper_semantic_execution.Official_client _ -> fail "Agent Core source changed owner" in
        let retained = Checkpoint.load_retained_exact_snapshot ~session_dir ~reference |> require "history bytes became durable continuation" in
        check bool "exact original history was restored, not the newer canonical" true
          ((Checkpoint.exact_snapshot_checkpoint retained).messages = original.messages));
      (match decision with
       | Keeper_approval_queue_rules_types.Decision.Approve -> ()
       | Keeper_approval_queue_rules_types.Decision.Reject _ ->
         Masc.Keeper_approval_queue.For_testing.reset_runtime_state ();
         Masc.Keeper_approval_queue.install_persistence ~base_path |> require "restore rejected authority" |> ignore);
      let in_a_lane run =
        let env = match Eio_context.get_env_opt () with
          | Some env -> env | None -> fail "the native fixture binds the Eio env" in
        let registry_entry = match Masc.Keeper_registry.get ~base_path keeper_name with
          | Some entry -> entry | None -> fail "the fixture registers its Keeper" in
        (* The cycle names its wake from the meta's runtime assignment, so the
           default runtime is installed as at server start. *)
        let saved = Runtime_config_commit.For_testing.snapshot () in
        Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) @@ fun () ->
        (match Runtime.init_default
                 ~config_path:(Filename.concat config.base_path "native-gate-runtime.toml") with
         | Ok () -> () | Error detail -> fail detail);
        Eio.Switch.run @@ fun sw ->
        let ctx : _ Masc.Keeper_types_profile.context =
          { config; agent_name = "operator"; sw; clock = Eio.Stdenv.clock env
          ; proc_mgr = None; net = None
          ; publication_recovery_provider = Masc_test_deps.non_runtime_publication_recovery_provider } in
        run ctx registry_entry in
      (match handed_over_by with
       | The_reconciliation -> Gate.reconcile ~config ~meta |> require "resolution wake"
       | A_heartbeat_cycle ->
         (* An approval wakes the Keeper, and only the heartbeat's event line
            requester consumes that wake. The cycle it starts resolves the
            Gate before asking for a turn (#55659 review P1). The Owner of a
            paused Keeper refuses that turn, so the cycle stops there. *)
         in_a_lane (fun ctx registry_entry ->
           let set_paused command =
             Masc.Keeper_owner.apply_meta owner command |> require "pause or resume" |> ignore in
           set_paused (Masc.Keeper_owner_reducer.Pause
             { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }; updated_at = "pause" });
           ignore (Masc.Keeper_heartbeat_loop.run_keepalive_unified_turn
             ~periodic_due:(fun () -> false) ~ctx ~registry_entry ~meta_after_triage:meta
             ~stop:(Atomic.make false)
             ~shared_context:(Agent_core.Context.create_sync ())
             ~deferred_runtime_lane:(fun ~assignment_id:_ -> None)
             ~on_deferred_runtime_consumed:(fun _ -> ())
             ~settle_deferred_runtime_lane:(fun _ -> ())
             : Masc.Keeper_heartbeat_loop.keepalive_turn_outcome);
           set_paused (Masc.Keeper_owner_reducer.Resume { updated_at = "resume" }))
       | A_server_start ->
         (* A lane that was told to stop does what comes before its first
            cycle and no more. *)
         in_a_lane (fun ctx registry_entry ->
           let lane_start = Masc.Keeper_keepalive_signal.lane_start ~keeper_name Server_start in
           Masc.Keeper_heartbeat_loop.run_heartbeat_loop
             ~registry_entry:{ registry_entry with lane_start } ctx meta
             (Atomic.make true)
             ~wakeup:(Masc.Keeper_wake_flag.create ~base_path ~keeper:keeper_name)
             ~cadence_sleeping:(Atomic.make false)));
      let claimed : Keeper_chat_operation.t =
        match Masc.Keeper_owner.claim_next_operation owner |> require "reclaim original" with
        | Some operation -> operation | None -> fail "resolved original request not ready" in
      check bool "same operation and complete original input" true
        (Keeper_chat_operation.Operation_id.equal operation_id claimed.operation_id && claimed.input=Some canonical);
      let load_admission () =
        match Gate.load ~config ~meta ~operation_id ~session_dir
                ~from:(fun () -> List.length original.messages) with
        | Ok (Some value) -> value
        | Ok None -> fail "missing Gate admission"
        | Error
            ( Gate.Wait_unreadable why | Gate.Decision_unusable why
            | Gate.Next_turn_goes_on (Gate.Conversation_elsewhere why | Gate.Could_not_go_on why) ) ->
          failf "admit current history: %s" why
      in
      let admission =
        match runtime_lane with
        | None -> load_admission ()
        | Some _ ->
          let runtime_config = Filename.concat base_path "gate-retry-runtime.toml" in
          Out_channel.with_open_text runtime_config (fun channel ->
            Printf.fprintf channel {|
[runtime]
default = "main"

[runtime.assignments]
%S = "frozen-direct-assignment"

[providers.primary]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.alternate]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"

[providers.final]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:3"

[runtime.orders.main]
steps = [{ service = "primary", model = "fixture" }]

[runtime.orders.frozen-direct-assignment]
steps = [
  { service = "primary", model = "fixture" },
  { service = "alternate", model = "fixture" },
  { service = "final", model = "fixture" },
]

[runtime.services.primary.models.fixture]
max-context = 200000
tools-support = false

[runtime.services.alternate.models.fixture]
max-context = 200000
tools-support = false

[runtime.services.final.models.fixture]
max-context = 200000
tools-support = false
|} keeper_name);
          let saved = Runtime_config_commit.For_testing.snapshot () in
          Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
            (match Runtime.init_default ~config_path:runtime_config with
             | Ok () -> ()
             | Error detail -> failf "initialize Gate retry fixture: %s" detail);
            load_admission ())
      in
      (match runtime_lane, Gate.runtime_lane admission with
       | None, None -> ()
       | Some expected, Some actual ->
         check string "same frozen runtime assignment survives approval" expected.assignment_id actual.assignment_id;
         check bool "frozen candidate suffix survives approval" true
           (expected.next_runtime_id :: expected.later_runtime_ids = actual.next_runtime_id :: actual.later_runtime_ids)
       | None, Some _ | Some _, None -> fail "simultaneous Gate/runtime obligation lost");
      let history = match Gate.installed admission with
        | Some installed ->
          (* The outcome of an approval that the host does not act on is put
             into the whole history. Otherwise the request goes on from where
             it stopped, unless the message there names no turn. *)
          let whole = one_shot || retention_rollover || (match decision with
            | Keeper_approval_queue_rules_types.Decision.Reject _ -> true
            | Keeper_approval_queue_rules_types.Decision.Approve -> false) in
          let history = Masc.Keeper_turn_history.installed_history installed in
          check int "the first message the request goes on with"
            (if whole then 0 else List.length original.messages)
            (Masc.Keeper_turn_history.first_message history);
          let stored = Checkpoint.load_agent_core_exact_snapshot ~session_dir ~session_id
            |> require "history stored for the request" |> Checkpoint.exact_snapshot_messages in
          check bool "the stored history keeps the original messages" true
            (List.take (List.length original.messages) stored = original.messages);
          history
        | None -> Masc.Keeper_turn_history.Full original in
      let checkpoint = Masc.Keeper_turn_history.checkpoint history in
      if not native then check bool "newer history survives" true
        (List.mem newer_message checkpoint.messages);
      let native_replay_delivery = ref None in
      let checkpoint = match decision with
        | Keeper_approval_queue_rules_types.Decision.Reject _ -> checkpoint
        | Keeper_approval_queue_rules_types.Decision.Approve ->
          let resolution = Gate.resolution admission in
          let grant = match Masc.Keeper_gate.cycle_grant_of_resolution resolution with
            | Some value -> value | None -> fail "no approved grant" in
          let replay () = Masc.Keeper_gate_replay.replay_approved_effect ~config ~meta ~publication_recovery
            ~turn_sandbox_factory:(Masc_test_deps.fixture_turn_sandbox_factory ~config ~meta)
            ~release_post:no_answer_cable
            ~grant ~approval_id () in
          let outcome = Masc.Tool_misc.with_web_search_simulation_for_test
            ~outcomes:["searxng", `Hits ["Research evidence", "https://example.com/evidence", "actual source evidence"]]
            replay in
          native_replay_delivery := Some (approval_id, outcome);
          (match outcome with
           | Masc.Keeper_gate_replay.Not_applicable when one_shot -> ()
           | Masc.Keeper_gate_replay.Applied _ when not one_shot -> ()
           | Masc.Keeper_gate_replay.Applied _ | Masc.Keeper_gate_replay.Not_applicable | Masc.Keeper_gate_replay.Applied_with_warning _
           | Masc.Keeper_gate_replay.Failed _ | Masc.Keeper_gate_replay.Indeterminate _
           | Masc.Keeper_gate_replay.Repair_required _ | Masc.Keeper_gate_replay.Resolution_absent _ ->
             fail (Masc.Keeper_gate_replay.outcome_to_string outcome));
          (* A second entry uses the consumed grant's saved outcome. *)
          ignore (replay ());
          let model = Masc.Keeper_gate_replay.user_message_with_hitl_resolution ~base_path
            ~user_message:"Finish the original research" (Some resolution) in
          if one_shot then (
            check bool "one-shot instruction has no invented replay evidence" true
              (model.replay_evidence = []);
            check bool "one-shot instruction retains typed approval" true
              (model.instruction_resolutions = [ resolution ]);
            if not native then
              check bool "the history tells the model to make its approved call" true
                (List.exists (fun (message : Agent_core.Types.message) ->
                   message.content = model.resolution_blocks) checkpoint.messages);
            checkpoint)
          else
            let evidence = match model.replay_evidence with
              | [ value ] -> value
              | [] | _ :: _ :: _ -> fail "replay evidence is not singular" in
            let identity, message = Masc.Keeper_gate_replay.approval_input evidence |> require "evidence identity" in
            if native then checkpoint else
            Masc.Keeper_approval_input_checkpoint.admit ~keeper_name:meta.name ~session_dir ~identity ~message
              history |> require "durable model evidence" in
      (match native_fixture with
       | Some (run, capture, executions) ->
         let check_runtime_selection () =
           check (option string) "fixture primary differs from the runtime that actually yielded"
             (Some "main")
             (Masc.Keeper_meta_contract.runtime_route_of_keeper_name meta.name);
           check (option string) "production direct-turn selection resumes actual fallback runtime"
             (Some "official.gate-fixture")
             (Masc.Keeper_turn_resume.runtime_id (Gate_decision admission)) in
         let continuation = Gate.official_client admission |> Option.get in
         let execution = Masc.Keeper_repetition_scope.Execution.direct_operation operation_id in
         Masc.Keeper_repetition_scope.Execution.resume execution continuation.frame |> require "restore original native scope";
         let prepared_target = Agent_core.Context.create () in
         Masc.Keeper_repetition_scope.Execution.prepare execution ~source:original.context
           ~target:prepared_target |> require "original observations survive stale canonical scope";
         let prior = Masc.Keeper_repetition_scope.load prepared_target |> require "prepared scope frame"
           |> fun frame -> Keeper_repetition_snapshot.observations frame
             ~scope:(Masc.Keeper_repetition_scope.Execution.scope execution)
           |> require "original scope observations" in
         check bool "prior applied effect remains in original scope" true
           (List.map (fun (observation : Keeper_repetition_snapshot.observation) ->
              observation.tool_name) prior = ["Write"]);
         let prepared_prompt = "Finish the original research\n\nContext added to this turn stays in it." in
         let model = Masc.Keeper_gate_replay.compose_model_message ~base_path
           ~user_message:prepared_prompt
           ~inputs:[ resolution_input_exn (Gate.resolution admission) !native_replay_delivery ] in
         (* Only an approved resolution can own a replay, so the unrelated
            input stays approved even when the admitted decision is a denial. *)
         let unrelated = { (Gate.resolution admission) with approval_id = "unrelated-repair";
           decision = Keeper_event_queue.Hitl_approved } in
         let unrelated_outcome = Masc.Keeper_gate_replay.Repair_required
           { operation = "tool_execute"; stage = Resolution_lookup; detail = "unrelated repair" } in
         let mixed = Masc.Keeper_gate_replay.compose_model_message ~base_path
           ~user_message:prepared_prompt
           ~inputs:
             [ resolution_input_exn (Gate.resolution admission) !native_replay_delivery
             ; resolution_input_exn unrelated (Some (unrelated.approval_id, unrelated_outcome)) ] in
         (match Gate.observe_native_input ~prepared:mixed ~config
           ~user_message:"Finish the original research" admission ~transmitted:mixed.text with
          | Error _ -> ()
          | Ok () -> fail "direct Gate accepted a second resolution with no evidence projection");
         (match !native_replay_delivery with
          | None | Some (_, Masc.Keeper_gate_replay.Not_applicable) ->
            let require_instruction_rejected label hitl_resolution =
              let wrong = Masc.Keeper_gate_replay.compose_model_message ~base_path
                ~user_message:prepared_prompt
                ~inputs:(Option.to_list hitl_resolution
                  |> List.map (fun resolution -> resolution_input_exn resolution None)) in
              match Gate.observe_native_input ~prepared:wrong ~config
                ~user_message:"Finish the original research" admission ~transmitted:wrong.text with
              | Error _ -> () | Ok () -> fail label in
            require_instruction_rejected "plain input without resolution was admitted" None;
            let wrong_resolution = {(Gate.resolution admission) with approval_id="another-approval"} in
            require_instruction_rejected "unrelated resolution identity was admitted" (Some wrong_resolution)
          | Some (_, outcome) ->
            let reread = Masc.Keeper_gate_replay.user_message_with_hitl_resolution ~base_path
              ~user_message:prepared_prompt (Some (Gate.resolution admission)) in
            check bool "fresh delivery and reread have distinct journal wording" true (model.text <> reread.text);
            let wrong = Masc.Keeper_gate_replay.append_model_evidence ~approval_id:"another-approval"
              ~user_message:prepared_prompt outcome in
            (match Gate.observe_native_input ~prepared:wrong ~config
               ~user_message:"Finish the original research" admission ~transmitted:wrong.text with
             | Error _ -> () | Ok () -> fail "unrelated replay identity was admitted"));
         let before = Fs_compat.load_file capture in
         let changed = {continuation with tool_surface_sha256=Agent_core_sha256.digest_string "changed tools"} in
         let refused = run ~continuation:changed ~on_runtime_ready:check_runtime_selection ~goal:model.text ~on_transmitted:(fun _ -> fail "changed contract transmitted") () in
         let module Refusal = Keeper_official_client_session_refusal in
         let refusal = match refused.Masc.Keeper_codex_runtime.outcome.result with
           | Error e ->
             (match Refusal.of_core_error e with
              | Some Refusal.Gate_continuation_unresumable -> e
              | Some _ | None -> fail (Agent_core.Error.to_string e))
           | Ok _ -> fail "changed native Gate contract was admitted" in
         check string "changed surface is rejected before process dispatch" before (Fs_compat.load_file capture);
         let finish = Gate.finish_run ~config ~keeper_name ~operation_id in
         (match finish ~model_answered:true ~goes_on:true admission (Ok ()) with
          | Error _, Gate.Left -> ()
          | _ -> fail "a run that sent nothing took the decision");
         let rejected_before_send = Error (Agent_core.Error.Internal "fixture output rejected before transmission") in
         check bool "untransmitted failure preserves original error" true
           (finish ~model_answered:false ~goes_on:true admission rejected_before_send
            = (rejected_before_send, Gate.Left));
         check bool "untransmitted failure preserves Gate obligation" true
           ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id
             |> require "untransmitted obligations") <> []);
         check bool "a request that the client refused leaves its decision to the next turn" true
           ((Gate.failed_run_end ~config ~keeper_name ~run_error:refusal (admission, Gate.Left)
             |> require "refused continuation end")
            = Gate.Goes_to_next_turn (Refusal.to_string Refusal.Gate_continuation_unresumable));
         let waiting = Masc.Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name
           |> require "wake before transmission" in
         List.iter (fun (selection : Keeper_event_queue_state.pending_selection) ->
           match selection.source.payload with
           | Keeper_event_queue.Hitl_resolved resolution when resolution.approval_id = approval_id ->
             check bool "untransmitted input wake remains actionable" true
               ((Masc.Keeper_heartbeat_stimulus_intake.reconcile_spent_selection ~config ~keeper_name selection
                 |> require "untransmitted wake reconciliation")
                = Masc.Keeper_heartbeat_stimulus_intake.Selection_actionable)
           | _ -> ()) waiting;
         (* A request without [message] holds its original only in User_text
            blocks; the resumed adapter receives those blocks and the prepared
            resolution blocks, the same arguments Keeper_agent_run passes. *)
         let original_blocks = [Agent_core.Types.Text "Finish the original research"] in
         (* The flat string carries the original and the resolution fragment, and
            each replay also appends its own artifact marker block so a
            structured input keeps the exact owner (#52601). The marker is not
            part of the flat rendering: the fragment itself names the sha256. *)
         let resolution_block_text block = Agent_core.Types.text_of_content [block] in
         let instruction_blocks, marker_blocks =
           List.partition
             (fun block -> not (Tool_output.is_marker (resolution_block_text block)))
             model.resolution_blocks in
         check string "string input is the original followed by the same resolution fragments"
           (String.concat "\n\n"
              (prepared_prompt :: List.map resolution_block_text instruction_blocks))
           model.text;
         check bool "each extra resolution block is one replay artifact marker" true
           (List.length marker_blocks = List.length model.replay_evidence);
         (match model.replay_evidence with
          | [ evidence ] ->
            check bool "structured resume appends the block the Agent Core path appends" true
              (model.resolution_blocks = Masc.Keeper_gate_replay.append_model_evidence_block evidence [])
          | [] | _ :: _ :: _ -> ());
         if native_blocks then (
           match Gate.observe_native_input ~blocks:(original_blocks @ [Agent_core.Types.Text model.text])
                   ~prepared:model ~config ~user_message:"Finish the original research" admission
                   ~transmitted:model.text with
           | Error _ -> ()
           | Ok () -> fail "structured input repeating the original was admitted");
         let goal_blocks = if native_blocks then Some (original_blocks @ model.resolution_blocks) else None in
         let check_approval label expected =
           if one_shot then (
             let delivery = Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
               |> require label in
             check bool label true (delivery.progress = expected)) in
         let resumed = run ~continuation ~goal_blocks ~goal:model.text ~on_transmitted:(fun _ ->
           Gate.observe_native_input ?blocks:goal_blocks ~prepared:model ~config ~user_message:"Finish the original research" admission ~transmitted:model.text
             |> require "actual native input transmission";
           check_approval "transmission leaves the approval usable in the resumed turn" Unspent) () in
         if native_resume_refused then (
           (* The app-server refuses the resumed Gate input for size (#50398).
              Nothing can carry the continuation, so the operation ends with
              that refusal, not as a Gate that failed to persist. *)
           let failure = match resumed.Masc.Keeper_codex_runtime.outcome.result with
             | Error (Agent_core.Error.Api (Agent_core.Retry.InvalidRequest
                 {reason=Agent_core.Retry.Request_body_refused_by_provider {status=413}; _}) as failure) -> failure
             | Error e -> fail ("resume refusal lost its typed size: " ^ Agent_core.Error.to_string e)
             | Ok _ -> fail "a resume refused for input size completed" in
           check bool "refused resume keeps its own error and leaves its decision" true
             (finish ~model_answered:false ~goes_on:true admission (Error failure) = (Error failure, Gate.Left));
           check bool "refused resume leaves its Gate obligation undischarged" true
             ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id
               |> require "refused obligations") <> []);
           (match Masc.Keeper_official_client_session_store.load ~base_path ~keeper_name
                  |> require "refused native session" with
            | Some {Masc.Keeper_official_client_session_store.phase=Masc.Keeper_official_client_session_store.Recovery_required
                {failure=Masc.Keeper_official_client_session_store.Protocol_failed; _}; _} -> ()
            | Some _ | None -> fail "refused resume did not leave a Protocol_failed session record");
           let run_failure = (Keeper_request_failure.of_core_error failure).cause in
           match Gate.failed_run_end ~config ~keeper_name ~run_error:failure (admission, Gate.Left)
                 |> require "end of a resume refused for its size" with
           | Gate.Ends_with (Keeper_request_failure.Core {category=Agent_core.Error.Api_category; _} as cause) ->
             check bool "operation ends with the refusal itself" true (cause = run_failure)
           | Gate.Ends_with _ | Gate.Goes_to_next_turn _ ->
             fail "a refused Gate continuation ended with another cause than its refusal"
           | Gate.Stays_open -> fail "a refused official-client Gate continuation was suspended again")
         else (
         (match resumed.Masc.Keeper_codex_runtime.outcome.result with Ok _ -> () | Error e -> fail (Agent_core.Error.to_string e));
         if one_shot then (
           check bool "a turn that stopped for newer work takes its unused approval along" true
             (finish ~model_answered:true ~goes_on:true admission (Ok ()) = (Ok (), Gate.Taken_along));
           check_approval "what goes on can still make the call" Unspent);
         if native_output_rejected then (
           let rejected = Error (Agent_core.Error.Internal "fixture output rejected after native settlement") in
           check bool "output error survives durable Gate input settlement" true
             (finish ~model_answered:true ~goes_on:true admission rejected = (rejected, Gate.Received)))
         else check bool "settled native replay evidence" true
           (finish ~model_answered:true ~goes_on:false admission (Ok ()) = (Ok (), Gate.Received));
         check_approval "the settled turn closes its unused approval without a host replay" (Spent None);
         check int "original deferred effect call is never rerun" 1 !executions;
         let requests = In_channel.with_open_bin capture In_channel.input_lines |> List.map Yojson.Safe.from_string in
         let request name = List.filter (fun row -> Yojson.Safe.Util.member "method" row = `String name) requests in
         let gate_result = List.find (fun row -> Yojson.Safe.Util.member "id" row = `String "gate-call") requests in
         check bool "exact durable Gate receipt reaches the native model" true
           (Yojson.Safe.Util.(gate_result |> member "result" |> member "contentItems")
            = `List [`Assoc ["type", `String "inputText"; "text", `String deferred.raw_output]]);
         check int "one original native thread" 1 (List.length (request "thread/start"));
         let resume = List.hd (request "thread/resume") in
         check string "original native thread resumed" continuation.session_id Yojson.Safe.Util.(resume |> member "params" |> member "threadId" |> to_string);
         let turn = List.hd (List.rev (request "turn/start")) in
         let inputs = Yojson.Safe.Util.(turn |> member "params" |> member "input" |> to_list) in
         let expected_input_text = match goal_blocks with
           | Some blocks -> String.concat "\n" (List.map (fun block -> Agent_core.Types.text_of_content [block]) blocks)
           | None -> model.text in
         check bool "decoded native request contains the complete prepared replay input" true
           (List.exists (fun row -> Yojson.Safe.Util.member "text" row = `String expected_input_text) inputs);
         let wire_text = List.filter_map (fun row -> Yojson.Safe.Util.(member "text" row |> to_string_option)) inputs
           |> String.concat "\n" in
         let rec occurrences ?(pos=0) needle = match String_util.find_substring ~pos wire_text needle with
           | None -> 0 | Some at -> 1 + occurrences ~pos:(at + String.length needle) needle in
         check int "native model receives the original input once" 1 (occurrences "Finish the original research");
         check bool "native model receives each resolution fragment once" true
           (let fragments =
              List.filter
                (fun block -> not (Tool_output.is_marker (Agent_core.Types.text_of_content [block])))
                model.resolution_blocks in
            fragments <> [] && List.for_all (fun block ->
              occurrences (Agent_core.Types.text_of_content [block]) = 1) fragments))
       | None ->
      let run_error = Agent_core.Error.Internal "fixture run failed" in
      let run_failure = (Keeper_request_failure.of_core_error run_error).cause in
      let finish = Gate.finish_run ~config ~keeper_name ~operation_id in
      let end_of_a_failed_run decided =
        Gate.failed_run_end ~config ~keeper_name ~run_error decided
        |> require "end of a failed run" in
      check bool "a run that failed before it had the decision leaves it" true
        (finish ~model_answered:false ~goes_on:true admission (Error run_error)
         = (Error run_error, Gate.Left));
      check bool "a run that left the decision ends the request" true
        (end_of_a_failed_run (admission, Gate.Left) = Gate.Ends_with run_failure);
      Gate.discharge ~config ~keeper_name ~operation_id ~user_message:"Finish the original research"
        ~checkpoint admission |> require "discharge only admitted evidence";
      Gate.discharge ~config ~keeper_name ~operation_id ~user_message:"Finish the original research"
        ~checkpoint admission |> require "same admitted evidence survives a same-operation runtime setup retry";
      if one_shot then (
        (* The provider refused the first request, so the model read nothing,
           and no other runtime is left. *)
        check bool "an unanswered run that cannot go on leaves its decision" true
          (finish ~model_answered:false ~goes_on:false admission (Error run_error)
           = (Error run_error, Gate.Left));
        List.iter (fun model_answered ->
          check bool "a run that goes on elsewhere takes its unused approval along" true
            (finish ~model_answered ~goes_on:true admission (Error run_error)
             = (Error run_error, Gate.Taken_along))) [ false; true ];
        check bool "its request does not end" true
          (end_of_a_failed_run (admission, Gate.Taken_along) = Gate.Stays_open);
        let delivery = Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
          |> require "approval after those runs" in
        check bool "none of these runs closed the approval" true (delivery.progress = Unspent);
        check bool "none of these runs settled the continuation slot" false
          (Masc.Keeper_approval_queue.continuation_settled_chat_projection_present
             ~base_path ~keeper_name ~approval_id));
      (* The run is over, or a server stop cut it. The request alone says what
         the run that goes on still owes. *)
      let taken_along = Gate.reload ~config ~keeper_name ~operation_id
        |> require "the approval that goes along" in
      check bool "only a call that the Keeper makes itself is still owed" one_shot
        (Option.is_some taken_along);
      let admission = Option.value taken_along ~default:admission in
      if human_review then (
        let cycle_grant = Masc.Keeper_gate.cycle_grant_of_resolution (Gate.resolution admission)
          |> Option.get in
        match request_review ~cycle_grant () with
        | Masc.Keeper_gate.Allow _ -> ()
        | Masc.Keeper_gate.Deferred _ | Masc.Keeper_gate.Refused _ | Masc.Keeper_gate.Unavailable _ ->
          fail "the run that goes on lost the approval of its call");
      (* A used approval is settled however the run ends. An unused one is
         closed by a run that was answered and has nothing left to do. *)
      let used = human_review in
      let ended = if used then Error run_error else Ok () in
      check bool "the last run settles the approval and keeps its result" true
        (finish ~model_answered:(not used) ~goes_on:used admission ended = (ended, Gate.Received));
      check bool "a request that is past its approval may wait for the next one" true
        (end_of_a_failed_run (admission, Gate.Received) = Gate.Stays_open));
      if not native_resume_refused then (
      check bool "all Gate obligations accounted" true
        ((Registry.direct_gate_obligations ~base_path ~keeper_name ~operation_id |> require "obligations") = []);
      check bool "the approval's continuation slot is settled" true
        (Masc.Keeper_approval_queue.continuation_settled_chat_projection_present
           ~base_path ~keeper_name ~approval_id);
      let selections = Masc.Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name |> require "remaining approval wake" in
      let approval_selection = List.find_opt (fun (selection : Keeper_event_queue_state.pending_selection) ->
        match selection.source.payload with
        | Keeper_event_queue.Hitl_resolved resolution -> resolution.approval_id = approval_id
        | _ -> false) selections in
      (match approval_selection with
       | None -> fail "fixture lost its pending Gate wake before reconciliation"
       | Some selection ->
         match Masc.Keeper_heartbeat_stimulus_intake.reconcile_spent_selection ~config ~keeper_name selection
           |> require "retire completed direct continuation wake" with
         | Masc.Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
           Alcotest.fail "unexpected tool-result selection"
         | Masc.Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
         | Masc.Keeper_heartbeat_stimulus_intake.Selection_actionable
         | Masc.Keeper_heartbeat_stimulus_intake.Absent_grant_retired _ -> fail "completed Gate requested another model turn");
      if one_shot then (
        (match Masc.Keeper_approval_queue.approved_resolution_delivery ~base_path ~id:approval_id
           |> require "the approval after its turn" with
         | { progress = Spent None; _ } -> ()
         | _ -> fail "the turn left its approval open or invented a result");
        let next =
          if human_review then request_review ()
          else Masc.Keeper_gate.decide ~keeper_always_allow:false one_shot_request in
        match next with
        | Masc.Keeper_gate.Deferred {approval_id=next; reason=Human_requested; _} ->
          check bool "the next identical call asks again" true (next <> approval_id)
        | _ -> fail "the next call reused the approval of an ended turn");
      Masc.Keeper_owner.succeed_running_operation owner ~operation_id ~outcome_ref:"same-operation-completed"
        |> require "same operation completion" |> ignore)))

let suites =
  [ ( "direct_gate_resume"
    , [ test_case "retention IO repair recovers exact original history before replay" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~recover_retention:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "an Agent Core request makes its approved call itself" `Quick
        (test_direct_gate_current_history_resume ~one_shot:`Ordinary Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "an Agent Core request keeps its human review until its run ends" `Quick
        (test_direct_gate_current_history_resume ~one_shot:`Human_review Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "native one-shot approval delivers input and preserves exact grant" `Quick
        (test_direct_gate_current_history_resume ~native:true ~one_shot:`Ordinary Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "native Gate expires an unused human review only when the resumed turn settles" `Quick
        (test_direct_gate_current_history_resume ~native:true ~one_shot:`Human_review Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "native Gate input settles despite rejected output" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_output_rejected:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "official-client Gate resume refused for input size ends with that refusal" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_resume_refused:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "official-client structured Gate input sends the original once with its resolution" `Quick
        (test_direct_gate_current_history_resume ~native:true ~native_blocks:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "official-client Gate resumes original native session and exact replay" `Quick
        (test_direct_gate_current_history_resume ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "a heartbeat cycle resolves an approved Gate before its turn" `Quick
        (test_direct_gate_current_history_resume ~handed_over_by:A_heartbeat_cycle ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "a server start resolves an approved Gate before its first cycle" `Quick
        (test_direct_gate_current_history_resume ~handed_over_by:A_server_start ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "official-client Gate preserves authoritative denial" `Quick
        (test_direct_gate_current_history_resume ~native:true (Keeper_approval_queue_rules_types.Decision.Reject "declined by authority"))
      ; test_case "unavailable Gate authority retains original input and runtime suffix" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "unprepared Gate recovers original input after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "unprepared Gate recovers frozen runtime suffix after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "failed producer captured checkpoint survives unavailable source and original runtime suffix" `Quick
        (test_direct_gate_current_history_resume ~failed_producer:true ~source_unavailable:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "returned Agent Core checkpoint survives unavailable source store at Gate yield" `Quick
        (test_direct_gate_current_history_resume ~source_unavailable:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "returned native settlement survives unavailable source store at Gate yield" `Quick
        (test_direct_gate_current_history_resume ~source_unavailable:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "unprepared native Gate rejects a later independent native session" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~advance_native:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "unprepared native Gate recovers original runtime and session after authority repair" `Quick
        (test_direct_gate_current_history_resume ~binding_failure:true ~recover_binding:true ~native:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "unretained checkpoint keeps frozen runtime suffix without replay" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "new Gate and runtime failure retain both obligations" `Quick
        (test_direct_gate_current_history_resume ~runtime_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "pending original bytes survive rolling checkpoint pruning during retention outage" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true ~recover_retention:true ~retention_rollover:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "checkpoint retention failure preserves nonterminal original input" `Quick
        (test_direct_gate_current_history_resume ~checkpoint_failure:true Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "approved Gate resumes same input with newer history and exact replay" `Quick
        (test_direct_gate_current_history_resume Keeper_approval_queue_rules_types.Decision.Approve)
      ; test_case "denied Gate resumes same input with authoritative denial" `Quick
        (test_direct_gate_current_history_resume (Keeper_approval_queue_rules_types.Decision.Reject "declined by authority"))
      ] )
  ]
