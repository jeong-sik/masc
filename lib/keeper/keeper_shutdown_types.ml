module Operation_id = struct
  type t = string

  let prefix = "shutdown-"
  (* NDT-OK: UUID entropy is an operation identity only. No lifecycle
     decision branches on the generated contents. *)
  let rng = Random.State.make_self_init () (* NDT-OK: identity entropy only *)
  let rng_mutex = Eio.Mutex.create ()

  let generate () =
    let uuid = Eio.Mutex.use_ro rng_mutex (fun () -> Uuidm.v4_gen rng ()) in
    prefix ^ Uuidm.to_string uuid
  ;;

  let of_string value =
    let prefix_length = String.length prefix in
    if
      String.length value = prefix_length + 36
      && String.starts_with ~prefix value
    then
      match Uuidm.of_string (String.sub value prefix_length 36) with
      | Some _ -> Ok value
      | None -> Error (Printf.sprintf "invalid Keeper shutdown operation id: %S" value)
    else Error (Printf.sprintf "invalid Keeper shutdown operation id: %S" value)
  ;;

  let to_string value = value
  let equal = String.equal
end

type meta_disposition =
  | Retain_operator_pause
  | Remove_meta

type dashboard_purge_context =
  { requested_name : string
  }

type cleanup_reason =
  | Operator_stop_retain_meta
  | Operator_stop_remove_meta
  | Supervisor_cleanup
  | Dashboard_keeper_purge of dashboard_purge_context

type completion_action =
  | Supervisor_cleaned
  | Dashboard_keeper_purged

(* Per-Keeper stores outside the Keeper's runtime directory that a purge
   removes by path alone. Each is keyed by the Keeper's name, so a same-name
   successor would read what is left as its own. *)
type keeper_path_store =
  | Tool_usage_file
  | Memory_digest_file
  | Memory_search_index
  | Memory_archive_file
  | Compaction_store
  | Ask_log
  | External_attention_log
  | Chat_events_dir
  | Turn_events_dir
  | Host_exchange_dir
  | Volume_repairs_dir

type dashboard_purge_artifact =
  | Keeper_metrics_store_artifact
  | Keeper_root_logs_artifact
  | Keeper_runtime_directory_artifact
  | Keeper_memory_current_artifact
  | Keeper_memory_source_current_artifact
  | Keeper_working_context_recall_artifact
  | Keeper_working_context_artifact
  | Keeper_memory_log_artifact
  | Keeper_memory_formation_archive_artifact
  | Keeper_memory_log_lock_artifact
  | Keeper_memory_writer_lock_artifact
  | Keeper_memory_events_artifact
  | Keeper_playground_bundles_artifact
  | Keeper_runtime_configuration_artifact
  | Keeper_configuration_artifact
  | Keeper_chat_store_artifact
  | Keeper_board_attention_candidates_artifact
  | Keeper_board_attention_partitions_artifact
  | Keeper_path_store_artifact of keeper_path_store
  | Keeper_private_client_folders_artifact
  | Keeper_tool_approval_artifact
  | Keeper_approval_rules_artifact
  | Keeper_identity_and_secrets_artifact
  | Agent_artifact_bundle of string list

type completion_receipt =
  | Completion_not_requested
  | Completion_pending of completion_action
  | Completion_delivery_failed of { action : completion_action; detail : string }
  | Completion_delivered of completion_action

type cleanup_intent =
  { reason : cleanup_reason
  ; remove_session : bool
  }

type lane_ownership =
  | Registered_lane of Keeper_lane.Id.t
  | Dormant_meta

type admission_lane =
  | Autonomous
  | Chat

type active_turn =
  { lane : admission_lane option
  ; admitted_at : float option
  ; observed_turn_id : int option
  ; observation_started_at : float option
  }

type turn_disposition =
  | No_inflight_turn
  | Inflight_effect_unknown of active_turn

type failure_stage =
  | Task_discovery
  | Record_persist
  | Turn_cancel
  | Lane_cancel
  | Turn_join
  | Lane_join
  | Record_update
  | Unhandled_worker
  | Task_settlement
  | Pending_confirm_cleanup
  | Approval_summary_retirement
  | Meta_read
  | Meta_update
  | Meta_remove
  | Session_remove
  | Registry_unregister
[@@deriving enumerate]

type failure =
  { stage : failure_stage
  ; detail : string
  }

type blocked_replay =
  | Replay_unsettled_tasks
  | Replay_settled_tasks

type boot_replay_abandonment =
  | Newer_operation of Operation_id.t
  | Keeper_trace_changed
  | Keeper_claimed_new_tasks of Keeper_id.Task_id.t list

type lane_outcome =
  | Lane_completed
  | Lane_shutdown_requested
  | Lane_cancelled_by_parent of string
  | Lane_failed of string

type terminal =
  | Terminal_stopped
  | Terminal_crashed of string

type join_evidence =
  { lane_outcome : lane_outcome
  ; terminal : terminal
  ; cleanup_error : string option
  }

type cleanup_evidence =
  { settled_task_ids : Keeper_id.Task_id.t list
  ; pending_confirms_removed : int
  ; meta_snapshot_digest : Keeper_meta_json.Snapshot_digest.t
  }

type finalization_evidence =
  { cleanup : cleanup_evidence
  ; meta_removed : bool
  ; session_removed : bool
  ; registry_unregistered : bool
  ; completion : completion_receipt
  }

type absent_owner_acknowledgement =
  { finalization : finalization_evidence
  ; prior_revision : int
  ; prior_updated_at : string
  ; prior_operation_sha256 : string
  ; actor : string
  ; reason : string
  ; acknowledged_at : string
  ; backlog_version : int
  }

(* Boot recovery's own observation of a finalized retained-metadata stop
   whose Keeper owner and metadata are both gone. The owner registry answers
   [Owner_not_found] on every boot for such a record, so retrying the
   admission release cannot succeed; the retain contract did not hold, so
   the record is not settled and reclaimed like a removal either. The
   finalization is kept exactly as written and [observed_at] is when
   recovery found the absence. The operator acknowledgement may follow. *)
type owner_absence =
  { finalization : finalization_evidence
  ; observed_at : string
  }

type supersession =
  | Operator_blocked_purge_released of { actor : string }
  | Operator_metadata_update of { actor : string }
  | Operator_reconciliation_accepted of
      { actor : string
      ; unreconciled_turn : active_turn
      }
  | Boot_replay_abandoned of
      { blocked : failure
      ; abandonment : boot_replay_abandonment
      }

type phase =
  | Prepared
  | Joining_lanes
  | Joined_idle
  | Finalizing_tasks of Keeper_id.Task_id.t list
  | Cleanup_ready of cleanup_evidence
  | Reconciliation_required of active_turn
  | Finalized of finalization_evidence
  | Owner_absent of owner_absence
  | Operator_absence_acknowledged of absent_owner_acknowledgement
  | Blocked of failure
  | Superseded of supersession

type t =
  { schema_version : int
  ; revision : int
  ; operation_id : Operation_id.t
  ; keeper_name : string
  ; lane_ownership : lane_ownership
  ; trace_id : Keeper_id.Trace_id.t
  ; actor : string
  ; cleanup_intent : cleanup_intent
  ; turn_disposition : turn_disposition
  ; expected_backlog_version : int
  ; owned_task_ids : Keeper_id.Task_id.t list
  ; join_evidence : join_evidence option
  ; phase : phase
  ; created_at : string
  ; updated_at : string
  }

type invariant_error =
  | Schema_version_mismatch of
      { expected_schema_version : int
      ; actual_schema_version : int
      }
  | Finalized_meta_removed_mismatch of
      { expected_meta_removed : bool
      ; actual_meta_removed : bool
      }
  | Finalized_session_removed_mismatch of
      { expected_session_removed : bool
      ; actual_session_removed : bool
      }
  | Finalized_completion_mismatch of cleanup_reason * completion_receipt
  | Superseded_cleanup_reason_mismatch of cleanup_reason
  | Invalid_absence_acknowledgement of string
  | Invalid_owner_absence of string

let schema_version = 8

(* A [Blocked] shutdown holds the admission fence only while the failure left
   durable truth half-torn-down. The stages below failed before cleanup
   touched metadata, session or registry, so boot recovery replays them from
   a phase whose remaining steps are safe to run again
   ([Keeper_shutdown_runtime.recover_operation_with_corrupt_owner_fence]).
   Between boots they do not hold the fence. When a replay fails again, a
   supervisor cleanup still lets the Keeper boot; an operator's stop or purge
   keeps it fenced for that process.

   [Replay_unsettled_tasks]: the failure came before or without task
   settlement. [Task_discovery] and [Record_persist] have no producer that
   settles anything, and [Meta_read] is the metadata read that opens
   settlement. Replay re-derives which owned tasks already carry this
   operation's release receipt and settles the rest.

   [Replay_settled_tasks]: [Meta_update] and [Pending_confirm_cleanup] are
   produced only by cleanup preparation, which runs after settlement returned
   every owned task. Replay resumes with all owned tasks settled, so no task
   is released twice.

   Every other stage mutated task ownership, lanes, metadata, session or
   registry, keeps the fence, and is not replayed. *)
let failure_stage_boot_replay = function
  | Task_discovery
  | Record_persist
  | Meta_read -> Some Replay_unsettled_tasks
  | Meta_update
  | Pending_confirm_cleanup -> Some Replay_settled_tasks
  | Turn_cancel
  | Lane_cancel
  | Turn_join
  | Lane_join
  | Record_update
  | Unhandled_worker
  | Task_settlement
  | Approval_summary_retirement
  | Meta_remove
  | Session_remove
  | Registry_unregister -> None
;;

let failure_stage_requires_admission_fence stage =
  match failure_stage_boot_replay stage with
  | None -> true
  | Some (Replay_unsettled_tasks | Replay_settled_tasks) -> false
;;

let boot_replay operation =
  match operation.phase with
  | Blocked { stage; _ } -> failure_stage_boot_replay stage
  | Prepared
  | Joining_lanes
  | Joined_idle
  | Finalizing_tasks _
  | Cleanup_ready _
  | Reconciliation_required _
  | Finalized _
  | Owner_absent _
  | Operator_absence_acknowledged _
  | Superseded _ -> None
;;

let created_after later earlier =
  match
    ( Masc_domain.parse_iso8601_opt later.created_at
    , Masc_domain.parse_iso8601_opt earlier.created_at )
  with
  | Some later_created, Some earlier_created ->
    Float.compare later_created earlier_created > 0
  | None, _ | _, None -> false
;;

let boot_replay_abandonment_to_string = function
  | Newer_operation operation_id ->
    "newer_operation:" ^ Operation_id.to_string operation_id
  | Keeper_trace_changed -> "keeper_trace_changed"
  | Keeper_claimed_new_tasks task_ids ->
    "keeper_claimed_new_tasks:"
    ^ String.concat "," (List.map Keeper_id.Task_id.to_string task_ids)
;;

let requires_admission_fence operation =
  match operation.phase with
  | Finalized { completion = (Completion_pending _ | Completion_delivery_failed _); _ } -> true
  | Finalized
      { completion = (Completion_not_requested | Completion_delivered _); _ }
  | Superseded _
  | Owner_absent _
  | Operator_absence_acknowledged _ -> false
  | Blocked { stage; _ } -> failure_stage_requires_admission_fence stage
  | Prepared
  | Joining_lanes
  | Joined_idle
  | Finalizing_tasks _
  | Cleanup_ready _
  | Reconciliation_required _ -> true
;;

let cleanup_reason_label = function
  | Operator_stop_retain_meta -> "operator_stop_retain_meta"
  | Operator_stop_remove_meta -> "operator_stop_remove_meta"
  | Supervisor_cleanup -> "supervisor_cleanup"
  | Dashboard_keeper_purge _ -> "dashboard_keeper_purge"
;;

let meta_disposition_of_cleanup_reason = function
  | Operator_stop_retain_meta -> Retain_operator_pause
  | Supervisor_cleanup -> Remove_meta
  | Operator_stop_remove_meta
  | Dashboard_keeper_purge _ -> Remove_meta
;;

let completion_action_to_string = function
  | Supervisor_cleaned -> "supervisor_cleaned"
  | Dashboard_keeper_purged -> "dashboard_keeper_purged"
;;

let completion_action_of_string = function
  | "supervisor_cleaned" -> Ok Supervisor_cleaned
  | "dashboard_keeper_purged" -> Ok Dashboard_keeper_purged
  | value -> Error (Printf.sprintf "unknown Keeper shutdown completion action: %S" value)
;;

let completion_action_equal left right =
  match left, right with
  | Supervisor_cleaned, Supervisor_cleaned
  | Dashboard_keeper_purged, Dashboard_keeper_purged -> true
  | Supervisor_cleaned, Dashboard_keeper_purged
  | Dashboard_keeper_purged, Supervisor_cleaned -> false
;;

let completion_action_of_cleanup_reason = function
  | Supervisor_cleanup -> Some Supervisor_cleaned
  | Dashboard_keeper_purge _ -> Some Dashboard_keeper_purged
  | Operator_stop_retain_meta
  | Operator_stop_remove_meta -> None
;;

let completion_receipt_kind = function
  | Completion_not_requested -> "not_requested"
  | Completion_pending _ -> "pending"
  | Completion_delivery_failed _ -> "delivery_failed"
  | Completion_delivered _ -> "delivered"
;;

let invariant_error_to_string = function
  | Schema_version_mismatch
      { expected_schema_version; actual_schema_version } ->
    Printf.sprintf
      "shutdown schema version mismatch: expected %d, actual %d"
      expected_schema_version
      actual_schema_version
  | Finalized_meta_removed_mismatch
      { expected_meta_removed; actual_meta_removed } ->
    Printf.sprintf
      "shutdown finalized meta evidence mismatch: expected removed=%b, actual=%b"
      expected_meta_removed
      actual_meta_removed
  | Finalized_session_removed_mismatch
      { expected_session_removed; actual_session_removed } ->
    Printf.sprintf
      "shutdown finalized session evidence mismatch: expected removed=%b, actual=%b"
      expected_session_removed
      actual_session_removed
  | Finalized_completion_mismatch (cleanup_reason, completion) ->
    Printf.sprintf
      "shutdown finalized completion mismatch: cleanup_reason=%s, completion=%s"
      (cleanup_reason_label cleanup_reason)
      (completion_receipt_kind completion)
  | Invalid_absence_acknowledgement detail -> detail
  | Invalid_owner_absence detail -> detail
  | Superseded_cleanup_reason_mismatch cleanup_reason ->
    Printf.sprintf
      "shutdown supersession requires operator_stop_retain_meta, actual=%s"
      (cleanup_reason_label cleanup_reason)
;;

let rec validate operation =
  if not (Int.equal operation.schema_version schema_version)
  then
    Error
      (Schema_version_mismatch
         { expected_schema_version = schema_version
         ; actual_schema_version = operation.schema_version
         })
  else
    match operation.phase with
    | Operator_absence_acknowledged ack ->
      if operation.cleanup_intent.reason <> Operator_stop_retain_meta
         || operation.turn_disposition <> No_inflight_turn
         || ack.finalization.completion <> Completion_not_requested
         || (match operation.join_evidence with
             | Some { terminal = Terminal_stopped; cleanup_error = None; _ } -> false
             | None
             | Some { terminal = Terminal_crashed _; _ }
             | Some { terminal = Terminal_stopped; cleanup_error = Some _; _ } -> true)
         || List.exists (fun id -> not (List.exists (Keeper_id.Task_id.equal id)
               ack.finalization.cleanup.settled_task_ids)) operation.owned_task_ids
         || ack.prior_revision < 0 || operation.revision <> ack.prior_revision + 1
         || ack.backlog_version < 0
         || String.trim ack.actor = "" || String.trim ack.reason = ""
         || ack.prior_updated_at = "" || ack.acknowledged_at <> operation.updated_at
      then Error (Invalid_absence_acknowledgement "invalid retained absence acknowledgement")
      else validate { operation with phase = Finalized ack.finalization }
    | Owner_absent absence ->
      if operation.cleanup_intent.reason <> Operator_stop_retain_meta
         || absence.observed_at <> operation.updated_at
      then Error (Invalid_owner_absence "invalid recorded owner absence")
      else validate { operation with phase = Finalized absence.finalization }
    | Finalized evidence ->
      let expected_meta_removed =
        match meta_disposition_of_cleanup_reason operation.cleanup_intent.reason with
        | Remove_meta -> true
        | Retain_operator_pause -> false
      in
      if not (Bool.equal evidence.meta_removed expected_meta_removed)
      then
        Error
          (Finalized_meta_removed_mismatch
             { expected_meta_removed
             ; actual_meta_removed = evidence.meta_removed
             })
      else if
        not
          (Bool.equal
             evidence.session_removed
             operation.cleanup_intent.remove_session)
      then
        Error
          (Finalized_session_removed_mismatch
             { expected_session_removed = operation.cleanup_intent.remove_session
             ; actual_session_removed = evidence.session_removed
             })
      else
        (match
           completion_action_of_cleanup_reason operation.cleanup_intent.reason,
           evidence.completion
         with
         | None, Completion_not_requested -> Ok ()
         | Some expected, Completion_pending actual
         | Some expected, Completion_delivery_failed { action = actual; _ }
         | Some expected, Completion_delivered actual
           when completion_action_equal expected actual -> Ok ()
         | ( (None | Some _)
           , (( Completion_not_requested
              | Completion_pending _
              | Completion_delivery_failed _
              | Completion_delivered _ ) as completion) ) ->
           Error
             (Finalized_completion_mismatch
                (operation.cleanup_intent.reason, completion)))
    | Superseded (Operator_metadata_update _ | Operator_reconciliation_accepted _) ->
      (match operation.cleanup_intent.reason with
       | Operator_stop_retain_meta -> Ok ()
       | ( Operator_stop_remove_meta
         | Supervisor_cleanup
         | Dashboard_keeper_purge _ ) as cleanup_reason ->
         Error (Superseded_cleanup_reason_mismatch cleanup_reason))
    | Superseded (Operator_blocked_purge_released _) ->
      (* The mirror of the arm above: this release exists only for a purge, so
         every other intent is as wrong here as a purge is there. *)
      (match operation.cleanup_intent.reason with
       | Dashboard_keeper_purge _ -> Ok ()
       | ( Operator_stop_retain_meta
         | Operator_stop_remove_meta
         | Supervisor_cleanup ) as cleanup_reason ->
         Error (Superseded_cleanup_reason_mismatch cleanup_reason))
    | Superseded (Boot_replay_abandoned _) ->
      (* Boot recovery abandons a replay for any intent it would have
         replayed, so every cleanup reason is valid here. *)
      Ok ()
    | Prepared
    | Joining_lanes
    | Joined_idle
    | Finalizing_tasks _
    | Cleanup_ready _
    | Reconciliation_required _
    | Blocked _ -> Ok ()
;;

let option_equal equal left right =
  match left, right with
  | None, None -> true
  | Some left, Some right -> equal left right
  | None, Some _
  | Some _, None -> false
;;

let admission_lane_equal left right =
  match left, right with
  | Autonomous, Autonomous
  | Chat, Chat -> true
  | Autonomous, Chat
  | Chat, Autonomous -> false
;;

let active_turn_equal left right =
  option_equal admission_lane_equal left.lane right.lane
  && option_equal Float.equal left.admitted_at right.admitted_at
  && option_equal Int.equal left.observed_turn_id right.observed_turn_id
  && option_equal Float.equal left.observation_started_at right.observation_started_at
;;

let turn_disposition_equal left right =
  match left, right with
  | No_inflight_turn, No_inflight_turn -> true
  | Inflight_effect_unknown left, Inflight_effect_unknown right ->
    active_turn_equal left right
  | No_inflight_turn, Inflight_effect_unknown _
  | Inflight_effect_unknown _, No_inflight_turn -> false
;;

let dashboard_purge_context_equal
    (left : dashboard_purge_context)
    (right : dashboard_purge_context)
  =
  String.equal left.requested_name right.requested_name
;;

let cleanup_reason_equal left right =
  match left, right with
  | Operator_stop_retain_meta, Operator_stop_retain_meta
  | Operator_stop_remove_meta, Operator_stop_remove_meta
  | Supervisor_cleanup, Supervisor_cleanup -> true
  | Dashboard_keeper_purge left, Dashboard_keeper_purge right ->
    dashboard_purge_context_equal left right
  | Operator_stop_retain_meta,
    ( Operator_stop_remove_meta
    | Supervisor_cleanup
    | Dashboard_keeper_purge _ )
  | Operator_stop_remove_meta,
    ( Operator_stop_retain_meta
    | Supervisor_cleanup
    | Dashboard_keeper_purge _ )
  | Supervisor_cleanup,
    ( Operator_stop_retain_meta
    | Operator_stop_remove_meta
    | Dashboard_keeper_purge _ )
  | Dashboard_keeper_purge _,
    ( Operator_stop_retain_meta
    | Operator_stop_remove_meta
    | Supervisor_cleanup ) ->
    false
;;

let dashboard_purge_artifact_plan ~keeper_name context =
  let agent_aliases =
    [ context.requested_name; keeper_name ]
    |> List.filter_map String_util.trim_nonempty
    |> List.sort_uniq String.compare
  in
  [ Keeper_metrics_store_artifact
  ; Keeper_root_logs_artifact
    (* Memory OS sidecars live next to the toml in the config keepers
       directory, outside the runtime directory removed below: without
       explicit entries a purged keeper leaves its ordinary/source-bound
       snapshots and journal behind, and a later keeper with the same name
       inherits them. *)
  ; Keeper_memory_current_artifact
  ; Keeper_memory_source_current_artifact
  ; Keeper_working_context_recall_artifact
  ; Keeper_working_context_artifact
    (* The commit log names the snapshot its last line left. Left behind, a
       later keeper with the same name boots against a snapshot that is gone
       and its Memory store stops. The retained formation segments and the
       locks go with it, after the writer has ended. *)
  ; Keeper_memory_log_artifact
  ; Keeper_memory_formation_archive_artifact
  ; Keeper_memory_log_lock_artifact
  ; Keeper_memory_writer_lock_artifact
  ; Keeper_memory_events_artifact
    (* A Keeper can change sandbox profiles across lifetimes. Remove every
       backend-scoped root for the exact name so a same-name successor cannot
       inherit files from an earlier Docker, microVM, or SSH lane. *)
  ; Keeper_playground_bundles_artifact
  ; Keeper_runtime_configuration_artifact
  ; Keeper_configuration_artifact
    (* The chat store is a top-level per-keeper file
       (.masc/keeper_chat/<name>.jsonl), so it sits outside the runtime
       directory removed below. Without an explicit entry a purged keeper
       leaves its conversation behind and a later keeper with the same name
       reads it as its own history. *)
  ; Keeper_chat_store_artifact
    (* Board attention keeps one candidate ledger and one partition ledger
       per keeper under .masc/board_attention_candidates and
       .masc/board_attention_partitions. Left behind, a same-name successor
       inherits the old Ready roots and quarantines and judges another
       keeper's queue as its own. *)
  ; Keeper_board_attention_candidates_artifact
  ; Keeper_board_attention_partitions_artifact
    (* Stores keyed by the Keeper's name that sit outside the runtime
       directory. A same-name successor restores the tool counts at launch,
       sees the old asks as its own and is woken by their answers, reads the
       old Memory history and compaction anchor, reads the old attention
       items, chat/turn event journals, host exchange files, and volume
       repair receipts. The digest and the search index are rebuilt, and hold
       the old claims until then. *)
  ; Keeper_path_store_artifact Tool_usage_file
  ; Keeper_path_store_artifact Memory_digest_file
  ; Keeper_path_store_artifact Memory_search_index
  ; Keeper_path_store_artifact Memory_archive_file
  ; Keeper_path_store_artifact Compaction_store
  ; Keeper_path_store_artifact Ask_log
  ; Keeper_path_store_artifact External_attention_log
  ; Keeper_path_store_artifact Chat_events_dir
  ; Keeper_path_store_artifact Turn_events_dir
  ; Keeper_path_store_artifact Host_exchange_dir
  ; Keeper_path_store_artifact Volume_repairs_dir
    (* Turns read the tool approval stance by Keeper name. Left behind, a
       successor of a Keeper that ran without approval runs without it too. *)
  ; Keeper_tool_approval_artifact
    (* Exact Always Allowed rules in gate/always-allowed.json match by Keeper
       name, operation, and request fingerprint. Left behind, a same-name
       successor passes the Gate without approval. *)
  ; Keeper_approval_rules_artifact
    (* Attached external-service tool catalogs, OAuth client bindings, and the
       workspace-scoped secret directory form one credential/tool pair. Leaving
       both lets a same-name successor inherit the external services; leaving
       only one leaves offered tools that fail to authenticate. *)
  ; Keeper_identity_and_secrets_artifact
    (* The official clients' folders are in the user config directory, by the
       Keeper's name. Left behind, a same-name successor works among the old
       Keeper's files, and its hosts start on the old conversations. After the
       approvals and the secrets: a host that has not ended yet can still write
       here, and the purge stops at a folder it cannot empty. *)
  ; Keeper_private_client_folders_artifact
  ; Agent_artifact_bundle agent_aliases
    (* The runtime directory holds the record of who wrote the conversation
       ({!Keeper_session_record}). It goes last: a purge that stops part way
       leaves no turns or summaries without it. *)
  ; Keeper_runtime_directory_artifact
  ]
;;

let cleanup_intent_equal (left : cleanup_intent) (right : cleanup_intent) =
  cleanup_reason_equal left.reason right.reason
  && Bool.equal left.remove_session right.remove_session
;;

let lane_ownership_equal left right =
  match left, right with
  | Registered_lane left, Registered_lane right -> Keeper_lane.Id.equal left right
  | Dormant_meta, Dormant_meta -> true
  | Registered_lane _, Dormant_meta
  | Dormant_meta, Registered_lane _ -> false
;;

let immutable_fields_equal left right =
  Int.equal left.schema_version right.schema_version
  && Operation_id.equal left.operation_id right.operation_id
  && String.equal left.keeper_name right.keeper_name
  && lane_ownership_equal left.lane_ownership right.lane_ownership
  && Keeper_id.Trace_id.equal left.trace_id right.trace_id
  && String.equal left.actor right.actor
  && cleanup_intent_equal left.cleanup_intent right.cleanup_intent
  && turn_disposition_equal left.turn_disposition right.turn_disposition
  && List.equal Keeper_id.Task_id.equal left.owned_task_ids right.owned_task_ids
  && String.equal left.created_at right.created_at
;;

let admission_lane_to_string = function
  | Autonomous -> "autonomous"
  | Chat -> "chat"
;;

let admission_lane_of_string = function
  | "autonomous" -> Ok Autonomous
  | "chat" -> Ok Chat
  | value -> Error (Printf.sprintf "unknown Keeper shutdown admission lane: %S" value)
;;

(* Projection for status surfaces: the phase name only, no payload. A
   consumer waiting for the operation to reach a terminal reads this; the
   evidence carried by [Finalized]/[Cleanup_ready] stays in the record. *)
let phase_to_string = function
  | Prepared -> "prepared"
  | Joining_lanes -> "joining_lanes"
  | Joined_idle -> "joined_idle"
  | Finalizing_tasks _ -> "finalizing_tasks"
  | Cleanup_ready _ -> "cleanup_ready"
  | Reconciliation_required _ -> "reconciliation_required"
  | Finalized _ -> "finalized"
  | Owner_absent _ -> "owner_absent"
  | Operator_absence_acknowledged _ -> "operator_absence_acknowledged"
  | Blocked _ -> "blocked"
  | Superseded _ -> "superseded"
;;


let failure_stage_to_string = function
  | Task_discovery -> "task_discovery"
  | Record_persist -> "record_persist"
  | Turn_cancel -> "turn_cancel"
  | Lane_cancel -> "lane_cancel"
  | Turn_join -> "turn_join"
  | Lane_join -> "lane_join"
  | Record_update -> "record_update"
  | Unhandled_worker -> "unhandled_worker"
  | Task_settlement -> "task_settlement"
  | Pending_confirm_cleanup -> "pending_confirm_cleanup"
  | Approval_summary_retirement -> "approval_summary_retirement"
  | Meta_read -> "meta_read"
  | Meta_update -> "meta_update"
  | Meta_remove -> "meta_remove"
  | Session_remove -> "session_remove"
  | Registry_unregister -> "registry_unregister"
;;

let failure_stage_of_string value =
  match List.find_opt (fun v -> String.equal (failure_stage_to_string v) value) all_of_failure_stage with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "unknown Keeper shutdown failure stage: %S" value)
;;
