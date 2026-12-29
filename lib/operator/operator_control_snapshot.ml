include Operator_pending_confirm
include Operator_digest

(* Keeper runtime identity fields extracted to
   [Operator_control_snapshot_identity_fields] (godfile decomp). *)
let keeper_runtime_identity_fields = Operator_control_snapshot_identity_fields.keeper_runtime_identity_fields
let keeper_current_task_field = Operator_control_snapshot_identity_fields.keeper_current_task_field
(* action_result_status + confirmation_state + action_log_entry types,
   stringifiers, and persistence helpers extracted to
   [Operator_control_snapshot_action_log] (godfile decomp). The
   include flows through to [Operator_control] via
   [Operator_control_action] in the existing include chain. *)
include Operator_control_snapshot_action_log

(* remote_confirm_ttl_seconds + context helpers
   extracted to [Operator_control_snapshot_runtime_status] (godfile decomp). *)
let remote_confirm_ttl_seconds = Operator_control_snapshot_runtime_status.remote_confirm_ttl_seconds
let remote_client_type_of_context = Operator_control_snapshot_runtime_status.remote_client_type_of_context
let operator_server_profile_json = Operator_control_snapshot_runtime_status.operator_server_profile_json


let recent_messages_json config =
  Workspace.get_messages_raw config ~since_seq:0 ~limit:20
  |> List.map Masc_domain.message_to_yojson
  |> fun rows -> `List rows
;;

(* Concurrency cap for parallel keeper snapshot fibers.
   Originally 4 to guard against memory bursts when many keepers are
   processed simultaneously.  Live measurement via #8829 over 48 samples
   showed this cap was the dominant cost, not the per-keeper I/O:

       wait avg=1334ms max=4424ms   (queued on semaphore)
       work avg=604ms  max=3088ms   (meta/agent/profile I/O + JSON)
       ratio wait/work = 2.21x

   Raising to 16 matches the current fleet size so no fiber queues on
   the semaphore in the common case.  The original memory concern was
   written when keepers were a new surface; modern machines absorb the
   per-fiber JSON construction (~50 fields × 16 keepers ≈ a few MB)
   without visible pressure. *)
let _keeper_snapshot_max_concurrency = 16

let _keeper_sem = Eio.Semaphore.make _keeper_snapshot_max_concurrency

(* PR-C2: encapsulate [Eio.Semaphore.acquire]/[release] inside a single
   helper scope so the slot is released even when the body raises
   non-Cancelled exceptions (which the previous on_release callback could
   not guarantee -- a [Log.Dashboard.info] failure inside the callback
   would skip the release and leak the slot).

   - [wait_ms] measures contention on the acquire call.
   - [work_ms] measures the body's wall time.
   - The 500ms threshold log fires only on the *normal-exit* path:
     Cancelled propagation skips the log to avoid double-reporting;
     the exception itself carries the unwind trace.

   No typed state machine is introduced -- the slot itself is
   encapsulated by the helper, so there is no counter/state to
   desynchronise.  Mirrors PR-B/PR-C1 in spirit (no separate counter
   for the per-fiber slot) but expressed as a scope rather than a
   state transition. *)
let with_keeper_slot ~sem ~name f =
  let t_wait_start = Time_compat.now () in
  Eio.Semaphore.acquire sem;
  let t_work_start = Time_compat.now () in
  let wait_ms = (t_work_start -. t_wait_start) *. 1000.0 in
  (* fun-protect-finally-ok: Eio.Semaphore.release is non-suspending
     (Atomic.incr + run-queue wake, no fiber switch). *)
  Fun.protect

    ~finally:(fun () -> Eio.Semaphore.release sem)
    (fun () ->
       try
         let v = f () in
         let work_ms = (Time_compat.now () -. t_work_start) *. 1000.0 in
         if work_ms > 500.0 || wait_ms > 500.0
         then
           Log.Dashboard.info
             "[keepers_json:%s] wait=%.0fms work=%.0fms"
             name
             wait_ms
             work_ms;
         v
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | exn ->
         let work_ms = (Time_compat.now () -. t_work_start) *. 1000.0 in
         if work_ms > 500.0 || wait_ms > 500.0
         then
           Log.Dashboard.info
             "[keepers_json:%s] wait=%.0fms work=%.0fms (exn: %s)"
             name
             wait_ms
             work_ms
             (Operator_control_snapshot_trust.failure_class_of_exn exn);
         raise exn)
;;

(* The stored meta of a Keeper, as the snapshot reads it: from the Keeper's
   Owner when the Owner stands for the meta file, and from the file
   otherwise ([Keeper_stored_meta.read] says when that is). The Keeper rows
   and the walk that names the Keepers meant to keep running both read it
   here, so the two go by one meta within a snapshot. *)
let stored_meta config name =
  Keeper_stored_meta.read config name ~read_file:(fun () ->
    match Keeper_meta_store.read_meta_presence config name with
    | Ok (Meta_present meta) -> Ok (Some meta)
    | Ok Meta_absent -> Ok None
    (* A file this binary does not decode is a Keeper it cannot show, not a
       Keeper that was removed. *)
    | Ok (Meta_not_current detail) | Error detail -> Error detail)
;;

let effective_meta_with_profile_snapshot profile_snapshot (meta : Keeper_meta_contract.keeper_meta) =
  match Keeper_types_profile.snapshot_profile_defaults profile_snapshot meta.name with
  | Ok defaults ->
    (match Keeper_meta_contract.effective_meta_of_profile_defaults defaults meta with
     | Ok effective -> effective
     | Error _ -> meta)
  | Error _ -> meta
;;

(* What one Keeper name became in [keepers_json]. *)
type keeper_row_outcome =
  | Keeper_row of Yojson.Safe.t
  | Keeper_gone (** metadata absent: removed after the name was listed *)
  | Keeper_unread of Keeper_snapshot_unread.t

(* Why a Keeper has no row quotes its files or an exception. Its name and the
   step that failed are for every reader. *)
let unread_detail ~words detail =
  if words then detail else "the Keeper's row could not be made"
;;

let keepers_json ~caller ~profile_snapshot ~keeper_names (config : Workspace.config) =
  (* A name list that did not read has no name to build a row for, and no
     name to put in [unread] either. The section says so in its own field
     rather than reading as a fleet of none (#38120). *)
  let names, listing =
    match keeper_names with
    | Ok names -> names, Keeper_snapshot_unread.Listed
    | Error detail -> [], Keeper_snapshot_unread.Unreadable detail
  in
  let keeper_keepalive_interval_s =
    Env_config_keeper.KeeperKeepalive.interval_sec ()
    |> float_of_int
  in
  let keeper_snapshot_interval_s =
    Env_config_keeper.KeeperRuntime.snapshot_sec () |> float_of_int
  in
  (* Parallel keeper I/O with concurrency cap: at most
     _keeper_snapshot_max_concurrency fibers run simultaneously.
     Without this cap, 9+ keepers doing concurrent file I/O + JSON
     construction can cause memory spikes. *)
  let observe_keeper, read_approval_queue =
    Operator_control_snapshot_trust.fleet_rows ~keeper_names:names ~profile_snapshot ~config
  in
  let n = List.length names in
  let results = Array.make n Keeper_gone in
  Eio.Fiber.all
    (List.mapi
       (fun idx name () ->
          Eio.Switch.run
          @@ fun _keeper_sw ->
          (* PR-C2: pair acquire/release inside a single [with_keeper_slot]
            scope instead of the previous
            [Eio.Switch.on_release (fun () -> Eio.Semaphore.release ...)]
            pattern.  The on_release callback is *cancel-safe* (it fires on
            both normal exit and Cancel.Cancelled unwind) but its [release]
            was *not exception-safe* -- a [Log.Dashboard.info] failure inside
            the callback would skip the release and leak the slot.  Fun.protect
            is exception-safe, never double-releases, and matches PR-B's
            typed-state pattern (no separate counter, lifecycle absorbed by
            the helper).

            Two-phase timing: [wait_ms] measures semaphore contention
            (acquire delay), [work_ms] measures per-keeper I/O cost.
            We log only when either half exceeds 500ms so healthy
            snapshots stay quiet.  The log is part of the *success path*
            inside [with_keeper_slot]; Cancelled propagation skips it. *)
          with_keeper_slot ~sem:_keeper_sem ~name (fun () ->
            (* Every reader gets the row. What a Keeper's fault, turns and
               stores say in their own words is for who may read that Keeper. *)
            let reads keeper =
              Keeper_access.check_in_process
                ~caller
                ~scope:Keeper_access_scope.Private_read
                ~keeper
            in
            (* Whom an exception quotes: the listed Keeper, and once its metadata
               is read the Keeper that the metadata names. *)
            let quoted = ref name in
            let t_work_start = Time_compat.now () in
            (* Per-sub-op timing for #8822: attribute ~3100ms snapshot cost.
              Threshold 300ms — lower than outer 500ms for more data. *)
            let dt_meta = ref 0.0 in
            let dt_audit = ref 0.0 in
            let dt_phase = ref 0.0 in
            let dt_trust = ref 0.0 in
          let emit_timing_log total_work =
            if total_work > 0.3
            then
              Log.Dashboard.info
                "[keepers_json:%s] sub-op: meta=%.0fms \
                 audit=%.0fms phase=%.0fms trust=%.0fms total=%.0fms"
                name
                (!dt_meta *. 1000.0)
                (!dt_audit *. 1000.0)
                (!dt_phase *. 1000.0)
                (!dt_trust *. 1000.0)
                (total_work *. 1000.0)
          in
          results.(idx)
          <- (try
                let t0 = Time_compat.now () in
                match stored_meta config name with
                | Error detail ->
                  Keeper_unread
                    { Keeper_snapshot_unread.name
                    ; reason =
                        Keeper_snapshot_unread.Meta_read_failed
                          (unread_detail ~words:(reads name) detail)
                    }
                | Ok None -> Keeper_gone
                | Ok (Some meta) ->
                  let meta = effective_meta_with_profile_snapshot profile_snapshot meta in
                  (* The row quotes the Keeper that its metadata names. *)
                  quoted := meta.name;
                  let words = reads meta.name in
                  dt_meta := Time_compat.now () -. t0;
                  let t_trust = Time_compat.now () in
                  let runtime_trust, reading = observe_keeper ~words ~meta in
                  dt_trust := Time_compat.now () -. t_trust;
                  let approval_queue = read_approval_queue ~keeper_name:meta.name in
                  let t_phase = Time_compat.now () in
                  if not (Keeper_status_bridge.registration_matches config meta reading) then
                    Keeper_unread
                      { Keeper_snapshot_unread.name
                      ; reason = Keeper_snapshot_unread.Meta_read_failed
                          Keeper_status_bridge.trace_changed_reason
                      }
                  else
                  let registry_lifecycle =
                    Option.map Keeper_registry.Lifecycle_reading.of_entry reading.registry_entry
                  in
                  let registry_phase =
                    Option.map
                      (fun (reading : Keeper_registry.Lifecycle_reading.t) -> reading.phase)
                      registry_lifecycle
                  in
                  let phase_str =
                    match registry_phase with
                    | Some p -> `String (Keeper_state_machine.phase_to_string p)
                    | None when meta.paused -> `String "paused"
                    | None -> `Null
                  in
                  dt_phase := Time_compat.now () -. t_phase;
                  let now_ts = Time_compat.now () in
                  let reply =
                    if words then
                      Operator_keeper_reply.read ~scope:Overview ~base_dir:config.base_path ~keeper_name:meta.name
                    else Keeper_status_runtime.Reply_not_read
                  in
                  let diagnostic =
                    Keeper_status_runtime.keeper_diagnostic_json
                      ~meta ~lifecycle:registry_lifecycle ~reply ~now_ts
                  in
                  let attention, (_ : Dashboard_projection_read.completeness) =
                    Keeper_status_bridge.attention_of_reading meta reading approval_queue
                  in
                  let attention_fields =
                    Keeper_status_bridge.attention_fields_json_of meta approval_queue attention
                  in
                  let blocker_fields =
                    Option.map (fun obs -> obs.Keeper_status_bridge.surface) reading.blocker
                    |> Keeper_status_bridge.runtime_blocker_fields_json_of_surface ~words
                  in
                  let keepalive_running = reading.keepalive_running in
                  let created_ts =
                    Workspace_resilience.Time.parse_iso8601_opt meta.created_at
                    |> Option.value ~default:0.0
                  in
                  let last_turn_ago_s =
                    Keeper_status_metrics.age_seconds_opt
                      ~now_ts meta.runtime.usage.last_turn_ts
                  in
                  let last_proactive_ago_s =
                    Keeper_status_metrics.age_seconds_opt
                      ~now_ts meta.runtime.proactive_rt.last_ts
                  in
                  let last_activity_ts =
                    List.fold_left
                      max
                      0.0
                      [ meta.runtime.usage.last_turn_ts
                      ; meta.runtime.proactive_rt.last_ts
                      ; created_ts
                      ]
                  in
                  let last_activity_ago_s =
                    Keeper_status_metrics.age_seconds_opt ~now_ts last_activity_ts
                  in
                  let t_audit = Time_compat.now () in
                  let tool_audit = Operator_control_snapshot_tool_audit.read config meta in
                  dt_audit := Time_compat.now () -. t_audit;
                  let status =
                    if meta.paused
                    then Keeper_status_runtime.paused_status
                    else
                      Keeper_status_runtime.keeper_health_state
                        ~meta ~lifecycle:registry_lifecycle
                      |> Keeper_status_runtime.keeper_surface_status
                  in
                  let pipeline_stage =
                    if meta.paused
                    then "paused"
                    else
                      match registry_phase with
                      | Some phase -> Keeper_status_runtime.pipeline_stage_of_phase phase
                      | None -> "offline"
                  in
                  let context_reading =
                    Keeper_context_observation_projection.context_reading
                      ~config
                      ~keeper_name:meta.name
                      ~current_trace_id:
                        (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                  in
                  let row =
                    `Assoc
                      ([ "runtime_class", `String "keeper"
                       ; "pipeline_stage", `String pipeline_stage
                       ; "phase", phase_str
                       ; "name", `String meta.name
                       ; ( "trace_id"
                         , `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                         )
                       ; "status", `String status
                         (* The display word for the health in this diagnostic. *)
                       ; "diagnostic", diagnostic
                       ; "paused", `Bool meta.paused
                       ; "pause_state", `String (if meta.paused then "paused" else "active")
                       ; "turn_count", `Int meta.runtime.usage.total_turns
                       ; ( "recent_turns"
                         , Keeper_turn_pulse.recent_turns_json
                             ~base_path:config.Workspace.base_path
                             ~keeper_name:meta.name )
                       ; ( "keeper_keepalive_interval_s"
                         , `Float keeper_keepalive_interval_s )
                       ; ( "keeper_snapshot_interval_s"
                         , `Float keeper_snapshot_interval_s )
                         ; "last_turn_ago_s", Json_encode.float_opt last_turn_ago_s
                         ; "last_proactive_ago_s", Json_encode.float_opt last_proactive_ago_s
                         ; "last_activity_ago_s", Json_encode.float_opt last_activity_ago_s
                       ]
                       @ keeper_runtime_identity_fields meta
                       @ [ keeper_current_task_field meta ]
                       @ [ "keepalive_running", `Bool keepalive_running ]
                       @ Operator_control_snapshot_tool_audit.row_fields ~words tool_audit
                       @ [ "activation_mode", Keeper_activation_mode.to_yojson meta.activation_mode
                         ; "updated_at", `String meta.updated_at
                         ; "created_at", `String meta.created_at
                         ]
                       @ Keeper_context_observation_projection.fields_of_reading
                           context_reading
                       @ [ ( "last_turn_usage"
                           , Keeper_context_observation_projection
                             .last_turn_usage_json
                               ~base_path:config.base_path
                               meta )
                         ]
                       @ blocker_fields
                       @ attention_fields
                       @ [ "runtime_trust", runtime_trust.json ])
                  in
                  emit_timing_log (Time_compat.now () -. t_work_start);
                  Keeper_row row
              with
              | Eio.Cancel.Cancelled _ as e -> raise e
              | exn ->
                let detail = Printexc.to_string exn in
                Log.Dashboard.error
                  "keepers_json fiber error (%s): %s"
                  name
                  (Operator_control_snapshot_trust.failure_class_of_exn exn);
                Keeper_unread
                  { Keeper_snapshot_unread.name
                  ; reason =
                      Keeper_snapshot_unread.Row_raised
                        (unread_detail ~words:(reads !quoted) detail)
                  })))
       names);
  let outcomes = Array.to_list results in
  let rows =
    List.filter_map
      (function
        | Keeper_row row -> Some row
        | Keeper_gone | Keeper_unread _ -> None)
      outcomes
  in
  (* A Keeper whose row could not be built is still a Keeper: its name was
     listed. Leaving it out of [items] alone makes it vanish from every reader
     of the rows with nothing saying so (#38090), so it is reported beside the
     rows. A name whose metadata is gone ([Keeper_gone]) was removed, not
     unread. *)
  let unread =
    List.filter_map
      (function
        | Keeper_unread unread -> Some unread
        | Keeper_row _ | Keeper_gone -> None)
      outcomes
  in
  let declarations =
    match Keeper_meta_store.persisted_keeper_names_result config with
    | Error _ ->
      Log.Dashboard.warn
        "operator snapshot leaves out the Keepers only declared: persisted_keeper_names_unreadable";
      []
    | Ok persisted_names ->
      (* A metadata row may have been removed after this projection read it.
         Keep its initial name reserved until the next snapshot, so the same
         response cannot contain both its runtime and declaration rows. *)
      Keeper_declared_roster.missing ~base_path:config.base_path
        ~persisted_names:(List.sort_uniq String.compare (names @ persisted_names))
      |> List.map Keeper_declared_roster.to_json
  in
  let rows = rows @ declarations in
  `Assoc
    [ "count", `Int (List.length rows)
    ; "items", `List rows
    ; ( Keeper_snapshot_unread.section_field
      , `List (List.map Keeper_snapshot_unread.to_json unread) )
    ; Keeper_snapshot_unread.listing_field, Keeper_snapshot_unread.listing_to_json listing
    ]
;;

let persistent_agents_json = Operator_control_snapshot_persistent_agents.persistent_agents_json

(* snapshot_view variant + parser extracted to
   [Operator_control_snapshot_view] (godfile decomp). *)
type snapshot_view = Operator_control_snapshot_view.snapshot_view =
  | Summary
  | Keepers
  | Messages
  | Full

let valid_snapshot_view_strings = Operator_control_snapshot_view.valid_snapshot_view_strings
let snapshot_view_of_string_opt = Operator_control_snapshot_view.snapshot_view_of_string_opt

let compute_snapshot ~actor ~view ~include_messages ~include_keepers ~caller
      (config : Workspace.config)
  =
  let t0 = Time_compat.now () in
  let timing_records = ref [] in
  let timed label f =
    let t_start = Time_compat.now () in
    let result = f () in
    let elapsed = Time_compat.now () -. t_start in
    timing_records := (label, elapsed) :: !timing_records;
    if elapsed > 0.5
    then Log.Dashboard.info "[snapshot_json] %s: %.0fms" label (elapsed *. 1000.0);
    result
  in
  let initialized = Workspace.is_initialized config in
  let trace_id = trace_id "ops" in
  let view =
    match Option.bind view snapshot_view_of_string_opt with
    | Some view -> view
    | None -> Full
  in
  let include_keepers =
    include_keepers
    &&
    match view with
    | Summary | Keepers | Full -> true
    | Messages -> false
  in
  let include_messages =
    include_messages
    &&
    match view with
    | Summary | Messages | Full -> true
    | Keepers -> false
  in
  let confirm_scope =
    timed "pending_confirms" (fun () -> pending_confirm_scope ?actor ~caller config)
  in
  let summary_fields =
    timed "summary_fields" (fun () ->
      if
        initialized
        &&
        match view with
        | Summary | Full -> true
        | Keepers | Messages -> false
      then
        [ ( "attention_summary"
          , summary_of_attention_items
              (workspace_attention_items confirm_scope.all_entries) )
        ]
      else [])
  in
  let keeper_names_listing =
    if initialized && include_keepers
    then Keeper_meta_store.keeper_names_result config
    else Ok []
  in
  let keeper_names = Result.value keeper_names_listing ~default:[] in
  let profile_snapshot, persistent_keeper_names =
    if initialized && include_keepers
    then (
      (* The [keepers] section names the Keepers whose metadata did not read. *)
      let snapshot, (persistent, (_ : Keeper_snapshot_unread.t list)) =
        Keeper_meta_store.persistent_agent_names_with_profiles
          config ~read_meta:(stored_meta config)
      in
      Some snapshot, persistent)
    else None, []
  in
  (* The Board-attention status reads per named Keeper. With no list it has
   no name to read; the listing failure is reported once, in the [keepers]
   section. A ledger it could not read, or read with rows left out, is named
   in the status itself. *)
  let board_attention_status =
    timed "board_attention_status" (fun () ->
      let status : Keeper_board_attention_status.t =
        if initialized && include_keepers
        then Keeper_board_attention_status.read ~base_path:config.base_path ~keeper_names
        else { keepers = []; errors = [] }
      in
      Keeper_board_attention_status.to_yojson status)
  in
  let result =
    `Assoc
      ([ "trace_id", `String trace_id
       ; "server_profile", operator_server_profile_json
       ; "inference_inflight", Inference_inflight_observation.snapshot_json ()
       ; "workspace", Operator_control_snapshot_workspace.workspace_json config
       ; "board_attention_status", board_attention_status
       ]
       @ (let empty_section = `Assoc [ "count", `Int 0; "items", `List [] ] in
          let keepers_json_value =
            timed "keepers_json" (fun () ->
              match profile_snapshot with
              | Some profile_snapshot ->
                keepers_json ~caller ~profile_snapshot ~keeper_names:keeper_names_listing
                  config
              | None ->
                (* No Keeper name was read, so none went unread. *)
                `Assoc
                  [ "count", `Int 0
                  ; "items", `List []
                  ; Keeper_snapshot_unread.section_field, `List []
                  ; ( Keeper_snapshot_unread.listing_field
                    , Keeper_snapshot_unread.listing_to_json
                        Keeper_snapshot_unread.Not_listed )
                  ])
          in
          let persistent_agents_json_value =
            timed "persistent_agents_json" (fun () ->
              if initialized && include_keepers
              then (
                let keeper_rows =
                  match keepers_json_value with
                  | `Assoc fields ->
                    (match List.assoc_opt "items" fields with
                     | Some (`List rows) -> rows
                     | _ -> [])
                  | _ -> []
                in
                persistent_agents_json
                  ~keeper_names:persistent_keeper_names
                  ~keeper_rows)
              else empty_section)
          in
          [ "keepers", keepers_json_value
          ; "persistent_agents", persistent_agents_json_value
          ])
       @ [ ( "recent_messages"
           , if initialized && include_messages
             then recent_messages_json config
             else `List [] )
         ]
       @ [ ( "pending_confirm_envelope"
           , `Assoc
               [ ( "items"
                 , `List (List.map pending_confirm_to_yojson confirm_scope.visible_entries) )
               ; "summary", pending_confirm_summary_json_of_scope confirm_scope
               ] )
         ]
       @ [ "available_actions", available_actions_json
         ; "recent_actions", recent_actions_json config
         ]
       @ summary_fields)
  in
  let elapsed_total = Time_compat.now () -. t0 in
  if elapsed_total > 1.0
  then (
    Log.Dashboard.info
      "[snapshot_json] total: %.0fms (keepers=%d)"
      (elapsed_total *. 1000.0)
      (List.length keeper_names);
    List.iter
      (fun (label, dt) ->
         if dt > 0.1
         then Log.Dashboard.info "[snapshot_json]   %s: %.0fms" label (dt *. 1000.0))
      (List.rev !timing_records));
  result
;;

(* Every read computes: the operator CAS commands take the versions this
   answers, so an answer from before the last write would refuse them. *)
let snapshot_json ?actor ?view ?(include_messages = true) ?(include_keepers = true) ~caller
      config
  =
  Pool_work.submit
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       compute_snapshot ~actor ~view ~include_messages ~include_keepers ~caller config))
;;
