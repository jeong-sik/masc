open Alcotest
open Masc

module Q = Keeper_event_queue
module A = Keeper_external_attention

let contains ~needle haystack =
  let nl = String.length needle in
  let hl = String.length haystack in
  let rec loop i =
    (i + nl <= hl)
    && (String.equal (String.sub haystack i nl) needle || loop (i + 1))
  in
  nl = 0 || loop 0
;;

let test_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String name
         ; "trace_id", `String ("trace-" ^ name)
         ])
  with
  | Ok meta -> meta
  | Error detail -> failf "meta fixture failed: %s" detail
;;

let enqueue_exn ~base_path keeper_name source =
  match
    Keeper_registry_event_queue.enqueue_durable_result
      ~base_path
      keeper_name
      source
  with
  | Ok () -> ()
  | Error detail -> failf "durable enqueue failed: %s" detail
;;

(* --- cycle_outcome fixtures for Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome ---

   These build the minimum valid [Keeper_heartbeat_loop_cycle.cycle_outcome]
   payload for each branch under test. *)

let completed_outcome meta : Keeper_heartbeat_loop_cycle.cycle_outcome =
  Keeper_heartbeat_loop_cycle.Completed { meta }
;;

let failed_outcome ~source_disposition ~route ~deferred_runtime_lane meta
  : Keeper_heartbeat_loop_cycle.cycle_outcome
  =
  Keeper_heartbeat_loop_cycle.Failed
    { meta
    ; failure =
        { Keeper_unified_turn.error = Agent_core.Error.Internal "test fixture"
        ; runtime_id = Some "test-runtime"
        ; route
        ; source_disposition
        ; deferred_runtime_lane
        }
    }
;;

let discord_surface ~channel_id =
  A.Discord
    { guild_id = Some "guild-batch"
    ; channel_id
    ; channel_name = None
    ; parent_channel_id = None
    ; thread_id = None
    }
;;

(* What a gateway does with a message: record it, then queue the row that names
   it. *)
let record_and_name ~base_path ~channel (item : A.item) : Q.stimulus =
  (match A.record_original ~base_path item with
   | Ok (`Recorded _) -> ()
   | Ok (`Duplicate _) -> failf "unexpected duplicate external attention: %s" item.event_id
   | Error detail -> failf "external attention record failed: %s" detail);
  match channel with
  | Error detail -> failf "channel fixture failed: %s" detail
  | Ok channel ->
    { Q.post_id = item.event_id
    ; urgency = Q.Low
    ; arrived_at = item.received_at
    ; payload = Q.Connector_attention { event_id = item.event_id; channel }
    }
;;

(* Mirrors [server_discord_in_process_gateway.handle_ambient]: every ambient
   message is recorded as its own [Keeper_external_attention] item and
   enqueued as its own [Connector_attention] stimulus whose channel carries
   [reply_to_message_id = message_id] — the message's OWN id, distinct per
   message. That is exactly why [Keeper_continuation_channel.same_route]
   cannot be the batching predicate: two pending messages from the same
   conversation never share a [same_route] value. [same_conversation]
   (channel_id-only) is what lets this batch form at all. *)
let connector_attention_stimulus
      ~base_path ~keeper_name ~channel_id ~message_id ~arrived_at ~content
  : Q.stimulus
  =
  let event_id = Printf.sprintf "evt-%s-%s" channel_id message_id in
  let item : A.item =
    { A.event_id
    ; dedupe_key = event_id
    ; keeper_name
    ; conversation =
        { conversation_id = "discord:" ^ channel_id
        ; surface = discord_surface ~channel_id
        }
    ; external_message =
        Some
          { surface = discord_surface ~channel_id
          ; message_id
          ; reply_to_message_id = None
          }
    ; source_label = "discord"
    ; actor =
        { actor_id = Some "user-batch"
        ; display_name = Some "Batch User"
        ; authority = Keeper_chat_store.External
        ; account = None
        }
    ; urgency = A.Ambient
    ; content_preview = content
    ; content_ref = None
    ; received_at = arrived_at
    ; metadata = [ "route", "ambient" ]
    ; attachments = None
    }
  in
  record_and_name ~base_path item
    ~channel:
      (Keeper_continuation_channel.discord
         ~guild_id:(Some "guild-batch")
         ~channel_id
         ~parent_channel_id:None
         ~thread_id:None
         ~reply_to_message_id:message_id
         ~user_id:"user-batch"
         ())
;;

(* A colleague's Slack post that calls the owner. A cable from the Keeper's
   [out.owner_mention] brings it. *)
let owner_call_stimulus ~base_path ~keeper_name ~arrived_at =
  let event_id = "owner-call" in
  let channel_id = "C111" in
  let team_id = Some "T123" in
  let surface = A.Slack { team_id; channel_id; channel_name = None; thread_ts = None } in
  let item : A.item =
    { A.event_id
    ; dedupe_key = event_id
    ; keeper_name
    ; conversation = { conversation_id = "slack:" ^ channel_id; surface }
    ; external_message =
        Some { surface; message_id = "1700000000.000100"; reply_to_message_id = None }
    ; source_label = "slack"
    ; actor =
        { actor_id = Some "UCOLLEAGUE"
        ; display_name = Some "Colleague"
        ; authority = Keeper_chat_store.External
        ; account = None
        }
    ; urgency = A.Ambient
    ; content_preview = "when does it ship?"
    ; content_ref = None
    ; received_at = arrived_at
    ; metadata = [ "route", Slack_message_admission.(route_name Owner_mention_route) ]
    ; attachments = None
    }
  in
  record_and_name ~base_path item
    ~channel:
      (Keeper_continuation_channel.slack ~sender_team_id:team_id ~team_id ~channel_id
         ~thread_ts:None ~user_id:"UCOLLEAGUE")
;;

(* The patch whose cable brings those posts. [`Unread] writes a file nobody can
   parse, which could hold any cable. *)
let write_owner_call_patch ~base_path ~keeper_name cable =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let path = Patchbay_toml.patch_file_path ~config_root ~id:"calls" in
  Fs_compat.mkdir_p (Filename.dirname path);
  let wired ~enabled =
    Printf.sprintf
      {|[patch]
name = "Calls"
operator_authority = true
enabled = %b
[[cables]]
id = "owner-called"
from = "keeper:%s.out.owner_mention"
to = "keeper:%s.in.inbox"
wake = "now"
when = "channel:any"
|}
      enabled keeper_name keeper_name
  in
  Fs_compat.save_file path
    (match cable with
     | `On -> wired ~enabled:true
     | `Off -> wired ~enabled:false
     | `Unread -> "[[cables]\n")
;;

(* A Board_signal distractor that is never expected to be read: it exists
   only to prove the batch filter skips a non-[Connector_attention] entry
   sitting between two conversation matches instead of taking a naive
   contiguous prefix. It shares the connector entries' [Low] urgency so the
   pending list keeps it between them: a [Normal] entry would sort ahead of
   both and be admitted first, which is urgency order working as designed,
   not the case this fixture isolates. *)
let board_distractor_stimulus ~post_id ~arrived_at : Q.stimulus =
  { Q.post_id
  ; urgency = Q.Low
  ; arrived_at
  ; payload =
      Q.Board_signal
        { kind = Q.Post_created
        ; author = "external-author"
        ; title = "distractor"
        ; content = "never consumed by this suite"
        ; hearth = None
        ; updated_at = None
        ; audience = Keeper_event_queue.Audience_discoverable
        }
  }
;;

let board_attention_stimulus ~label ~arrived_at : Q.stimulus =
  let post =
    match
      Board_dispatch.create_post
        ~author:"external-batch-author"
        ~title:label
        ~content:("content-" ^ label)
        ~post_kind:Board.Human_post
        ~visibility:Board.Internal
        ()
    with
    | Ok post -> post
    | Error error ->
      failf "failed to create Board batch source: %s" (Board.Post_publication_failure.to_string error)
  in
  let post_id = Board.Post_id.to_string post.id in
  { Q.post_id
  ; urgency = Q.Normal
  ; arrived_at
  ; payload =
      Q.Board_attention
        { candidate_id = "candidate-" ^ label
        ; signal =
            { kind = Q.Post_created
            ; author = "external-batch-author"
            ; title = label
            ; content = "content-" ^ label
            ; hearth = None
            ; updated_at = Some post.updated_at
            ; audience = Keeper_event_queue.Audience_discoverable
            }
        ; admission = Q.Judged_relevant
        }
  }
;;

let scheduled_wake_stimulus ~occurrence ~arrived_at : Q.stimulus =
  let occurrence_id = Printf.sprintf "occurrence-%d" occurrence in
  { Q.post_id = occurrence_id
  ; urgency = Q.Immediate
  ; arrived_at
  ; payload =
      Q.Schedule_due
        { occurrence_id
        ; schedule_instance_id = "instance-batch"
        ; schedule_id = "schedule-batch"
        ; due_at = arrived_at
        ; payload_digest = "digest-batch"
        ; title = Some "batch schedule"
        ; message = "scheduled batch work"
        ; result_delivery = None
        }
  }
;;

let with_ctx ?mode keeper_name f =
  Eio_main.run
  @@ fun env ->
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock env;
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run
  @@ fun sw ->
  let base_path = Masc_test_deps.setup_test_workspace () in
  Masc_test_deps.adopt_workspace base_path;
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ())
  @@ fun () ->
  let config = Workspace.default_config base_path in
  let meta = test_meta keeper_name in
  let meta = match mode with
    | None -> meta | Some activation_mode -> {meta with activation_mode} in
  ignore (Keeper_registry.For_testing.register ~base_path keeper_name meta);
  let ctx : _ Keeper_types_profile.context =
    { config
    ; agent_name = "connector-attention-batch-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  f ~base_path ~keeper_name ~meta ~ctx
;;

(* The Owner a source turn asks about chat readiness. *)
let start_owner ~(ctx : _ Keeper_types_profile.context) ~base_path ~meta
      ~operation_runner =
  (match
     Keeper_owner_registry.install_from_store
       ~sw:ctx.sw ~operation_runner ctx.config
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
  match Keeper_owner_registry.create_meta ~base_path meta with
  | Ok (Some _) -> ()
  | Ok None -> fail "owner fixture metadata disappeared"
  | Error error -> fail (Keeper_owner_registry.command_error_to_string error)
;;

(* Settle a batch as a completed turn does: through the loop's own disposition,
   then one terminal write per admitted source. *)
let complete_batch ~base_path ~keeper_name ~meta batch =
  match Keeper_heartbeat_loop.batch_disposition_of_cycle_outcome
    (Some (completed_outcome meta)) with
  | Keeper_heartbeat_loop.Batch_ack_completed ->
    List.iter (fun selection ->
      match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:1000. ~selection with
      | Ok (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Acked _ | Keeper_registry_event_queue.Already_acked _)) -> ()
      | Ok _ -> fail "completion did not settle the admitted source"
      | Error detail -> fail detail)
      (Keeper_heartbeat_source_batch.selections batch)
  | _ -> fail "completed turn did not use normal batch settlement"
;;

let with_hitl_ctx keeper_name f =
  with_ctx keeper_name (fun ~base_path ~keeper_name ~meta ~ctx ->
    start_owner ~ctx ~base_path ~meta ~operation_runner:None;
    (match Keeper_approval_queue.install_persistence ~base_path with
     | Ok _ -> ()
     | Error error -> fail (Keeper_approval_queue_result.install_error_to_string error));
    f ~base_path ~keeper_name ~meta ~ctx)
;;

let hitl_ok = function Ok value -> value | Error detail -> fail detail

let approve_host_replay ~base_path ~keeper_name ~channel request =
  let tool_name = Keeper_gate.network_read_gate_operation in
  let input = `Assoc
    [ "capability", `String "web_search"
    ; "input", `Assoc [ "query", `String request ] ] in
  ignore (Keeper_tool_in_process_runtime.network_read_replay_of_gate_input input |> hitl_ok);
  let submission = Keeper_approval_queue.submit_pending
    ~origin:Keeper_approval_origin.unavailable ~base_path ~keeper_name ~tool_name ~input
    ~call_summary:None ~continuation_channel:channel ()
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string |> hitl_ok in
  ignore (Keeper_approval_queue.resolve_with_policy ~base_path ~id:submission.approval_id
    ~decision:Keeper_approval_queue_rules_types.Decision.Approve
    ~source:Keeper_approval_queue_rules_types.Human_operator ()
    |> Result.map_error Keeper_approval_queue.resolve_error_to_string |> hitl_ok);
  submission.approval_id, tool_name, input
;;

let hitl_id (source : Q.stimulus) = match source.payload with
  | Q.Hitl_resolved resolution -> resolution.approval_id
  | _ -> fail "expected an actual HITL queue source"
;;

let hitl_queue ~base_path ~keeper_name =
  Keeper_registry_event_queue.snapshot_result ~base_path keeper_name |> hitl_ok |> Q.to_list
;;
