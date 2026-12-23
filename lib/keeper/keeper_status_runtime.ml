(** Keeper_status_runtime — keeper health/diagnostic state,
    quiet-hours logic, and surface status helpers.
    Metrics summary aggregation is in Keeper_status_metrics. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile

(* How long after creation a keeper with no recorded turn still reads as
   starting up rather than as never started ([classify_keeper_quiet_reason]). *)
let agent_staleness_threshold_s = 120.0

(* A turn record is emitted after a cycle completes, so its freshness window
   carries the cycle's own execution time on top of the configured sleep. Two
   separate numbers: how long a cycle may take, and the floor the window never
   drops below however short the cadence is configured. *)
let turn_cycle_execution_slack_s = 120.0
let turn_record_freshness_floor_s = 300.0

let keeper_turn_record_freshness_slo_s ~keepalive_interval_s =
  Float.max
    turn_record_freshness_floor_s
    (keepalive_interval_s +. turn_cycle_execution_slack_s)
;;

let keeper_turn_record_source_health
      ~skipped_rows
      ~live_turn_in_progress
      ~latest_age_s
      ~freshness_slo_s
  =
  match latest_age_s, live_turn_in_progress with
  | None, _ when skipped_rows > 0 -> "incompatible", "incompatible_rows"
  (* A turn is running, so the age of the newest finished record says nothing
     about whether this store is keeping up — the record for the running turn
     has not been written yet. This used to report "ok", which also means "the
     newest record is inside the SLO", and the dashboard could not tell the two
     apart: it recomputed the age, found it over the SLO, read the response as
     a contract violation and dropped the whole payload (#28720). *)
  | _, true -> "live", ""
  | None, false -> "empty", "no_entries"
  | Some age, false when age > freshness_slo_s ->
    "stale", "freshness_slo_exceeded"
  | Some _, false -> "ok", ""
;;

(* The tool-call sources answer the same question one rung higher up. A
   telemetry coverage gap is a fact about the pipeline that wrote the rows,
   so it outranks how fresh the newest row is: a store can be perfectly
   current about the window it did record and still be missing an hour.

   A gap the store has since caught up past is history, not a verdict. That
   test is [source_ts >= gap_ts], and it is the rule
   Dashboard_tool_source_freshness.active_coverage_gaps applies to the same
   stores. It is here rather than left to callers because the two surfaces
   disagreed while it was: an append that failed and recovered ten seconds
   later left /api/v1/keepers/:name/tool-calls reporting coverage_gap while
   the tool-quality aggregate over the same store reported ok, for as long
   as the gap row stayed in the window.

   This existed twice, copied byte for byte into two handlers in
   server_dashboard_http_keeper_api.ml, each carrying its own inner ladder
   that was this module's ladder minus the two cases it does not reach. *)
let keeper_tool_call_source_health ~gap ~latest_ts ~latest_age_s
      ~freshness_slo_s
  =
  let unrecovered =
    match gap, latest_ts with
    (* A gap with no timestamp cannot be shown to be recovered, so it
       stands. Refusing to judge is the safer of the two answers here. *)
    | Some (Some gap_ts, _), Some source_ts
      when Float.compare source_ts gap_ts >= 0 -> None
    | gap, _ -> gap
  in
  match unrecovered with
  | Some (_, reason) -> ("coverage_gap", reason)
  | None ->
    (* No skipped rows and no live turn: those two answers belong to the
       turn-record store, which knows about them. A tool-call source that
       has rows and is inside the window is plainly "ok". *)
    keeper_turn_record_source_health ~skipped_rows:0
      ~live_turn_in_progress:false ~latest_age_s ~freshness_slo_s
;;

let keeper_metric_producer_active ~base_path =
  Keeper_registry.all ~base_path ()
  |> List.exists (fun (entry : Keeper_registry.registry_entry) ->
       Option.is_some entry.current_turn_observation
       ||
       match entry.phase with
       | Keeper_state_machine.Running ->
         (match Keeper_registry.failure_observation entry with
          | Keeper_registry.Failure_observed _ -> Atomic.get entry.cadence_sleeping
          | Keeper_registry.No_failure_observed -> false)
       | Keeper_state_machine.Offline
       | Keeper_state_machine.Draining
       | Keeper_state_machine.Paused
       | Keeper_state_machine.Stopped
       | Keeper_state_machine.Crashed
       | Keeper_state_machine.Restarting -> false)
;;

let string_of_fiber_health = function
  | Fiber_alive -> "alive"
  | Fiber_zombie -> "zombie"
  | Fiber_unknown -> "unknown"

let keeper_health_to_string = function
  | KH_healthy -> "healthy"
  | KH_idle -> "idle"
  | KH_failing -> "failing"
  | KH_offline -> "offline"
  | KH_unknown -> "unknown"

(** Issue #8670: strict parser returning [None] on unknown strings so
    drift (producer typo, future variant) is visible to callers instead
    of silently masquerading as [KH_offline]. Mirrors the #8636 lenient
    parser pattern (option-typed reverse route on the parse boundary). *)
let keeper_health_of_string_opt = function
  | "healthy" -> Some KH_healthy
  | "idle" -> Some KH_idle
  | "failing" -> Some KH_failing
  | "offline" -> Some KH_offline
  | _ -> None

let keeper_health_of_diagnostic_string ~source = function
  | Some raw -> (
      match keeper_health_of_string_opt raw with
      | Some health -> health
      | None ->
          Log.Keeper.warn
            "%s: unknown keeper health wire string %S -> KH_unknown (#8670)"
            source
            raw;
          KH_unknown)
  | None ->
      Log.Keeper.warn "%s: missing keeper health wire string -> KH_unknown (#8670)" source;
      KH_unknown

let json_string_opt key json = Json_util.get_string_nonempty json key

let json_float_opt key json = Safe_ops.json_float_opt key json

type reply_delivery_status =
  | Reply_never
  | Reply_awaiting
  | Reply_delivered

let reply_delivery_status_to_string = function
  | Reply_never -> "never"
  | Reply_awaiting -> "awaiting_reply"
  | Reply_delivered -> "delivered"

let keeper_reply_snapshot_of_history (history_items : Yojson.Safe.t list) =
  let normalize_content item =
    match json_string_opt "content" item with
    | Some value -> value
    | None -> Option.value ~default:"" (json_string_opt "preview" item)
  in
  let update_last role ts content ((last_user, last_assistant) as acc) =
    match Keeper_context_core_message_json.role_of_string_opt (String.lowercase_ascii role) with
    | Some Agent_core.Types.User ->
      (Some (ts, content), last_assistant)
    | Some Agent_core.Types.Assistant ->
      (last_user, Some (ts, content))
    | Some (Agent_core.Types.System | Agent_core.Types.Tool) | None -> acc
  in
  let last_user, last_assistant =
    List.fold_left
      (fun acc item ->
        match item with
        | `Assoc _ ->
            let role = Json_util.get_string item "role" in
            let ts_unix =
              match json_float_opt "ts_unix" item with
              | Some ts when ts > 0.0 -> Some ts
              | _ -> json_float_opt "timestamp" item
            in
            let content = normalize_content item in
            (match role, ts_unix with
            | Some role, Some ts -> update_last role ts content acc
            | _ -> acc)
        | _ -> acc)
      (None, None) history_items
  in
  let status, ts_json, preview_json =
    match last_user, last_assistant with
    | None, None -> (Reply_never, `Null, `Null)
    | Some (user_ts, _), Some (assistant_ts, preview) when assistant_ts >= user_ts ->
        (Reply_delivered, `Float assistant_ts, `String preview)
    | Some _, Some (assistant_ts, preview) ->
        (Reply_awaiting, `Float assistant_ts, `String preview)
    | Some _, None -> (Reply_awaiting, `Null, `Null)
    | None, Some (assistant_ts, preview) ->
        (Reply_delivered, `Float assistant_ts, `String preview)
  in
  (`String (reply_delivery_status_to_string status), ts_json, preview_json)

(* Wire vocabularies shared with the dashboard. Both are closed here so a new
   case cannot reach the wire without the compiler naming every consumer. *)
type keeper_quiet_reason =
  | Proactive_disabled
  | Keepalive_not_running
  | Starting_up
  | Never_started

let keeper_quiet_reason_to_string = function
  | Proactive_disabled -> "disabled"
  | Keepalive_not_running -> "not_running"
  | Starting_up -> "startup"
  | Never_started -> "never_started"

let keeper_quiet_reason_of_string_opt = function
  | "disabled" -> Some Proactive_disabled
  | "not_running" -> Some Keepalive_not_running
  | "startup" -> Some Starting_up
  | "never_started" -> Some Never_started
  | _ -> None

type keeper_next_action_path =
  | Recover
  | Probe
  | Direct_message

let keeper_next_action_path_to_string = function
  | Recover -> "recover"
  | Probe -> "probe"
  | Direct_message -> "direct_message"

let classify_keeper_quiet_reason ~(meta : Keeper_meta_contract.keeper_meta) ~keepalive_running ~now_ts =
  if not (Keeper_lifecycle_gate_env.enabled Keeper_lifecycle_gate.Proactive meta) then
    Some Proactive_disabled
  else if not keepalive_running then
    Some Keepalive_not_running
  else if meta.runtime.usage.total_turns = 0 && meta.runtime.proactive_rt.count_total = 0 then
    let keeper_age_s =
      match Workspace_resilience.Time.parse_iso8601_opt meta.created_at with
      | Some created_ts when created_ts > 0.0 -> max 0.0 (now_ts -. created_ts)
      | _ -> 0.0
    in
    if keeper_age_s <= agent_staleness_threshold_s then Some Starting_up
    else Some Never_started
  else None

(* "Is the keepalive running" is a liveness question, so it is answered by
   the phase in which the keepalive fiber is alive and cycling: Running,
   whether or not its turns are failing. A keeper with no registry entry has
   no keepalive. *)
let keepalive_running_of_phase (phase : Keeper_state_machine.phase option) =
  match phase with
  | Some phase -> Keeper_state_machine.can_execute_turn phase
  | None -> false

(* Health is a projection of facts the runtime already holds, read from one
   registry entry: the lifecycle phase, the turn and heartbeat failure
   observations, and whether any turn has been recorded. Nothing is stored. No
   clock: a keeper in the middle of a long turn is as healthy as one that just
   finished, and a stopped one reads offline the moment its phase says so.

   A phase that cannot run turns wins. A phase that can is failing exactly
   while a failure observation is present, whichever lane's turn wrote it, so
   health and [last_failure] read the same facts. Before this, health followed
   a phase only autonomous cycles moved: one failed autonomous turn left
   code-reviewer "failing" for 1h38m after a chat turn succeeded and
   [last_failure] went null (2026-12-03). *)
let keeper_health_state ~meta
      ~(lifecycle : Keeper_registry.Lifecycle_reading.t option)
  : keeper_health =
  let running_health () =
    if meta.runtime.usage.total_turns = 0
       && meta.runtime.proactive_rt.count_total = 0
    then KH_idle
    else KH_healthy
  in
  match lifecycle with
  | Some
      { Keeper_registry.Lifecycle_reading.phase = Keeper_state_machine.Running
      ; failure
      } ->
    (match failure with
     | Keeper_registry.Failure_observed _ -> KH_failing
     | Keeper_registry.No_failure_observed -> running_health ())
  | Some
      { Keeper_registry.Lifecycle_reading.phase =
          ( Keeper_state_machine.Offline
          | Keeper_state_machine.Draining
          | Keeper_state_machine.Paused
          | Keeper_state_machine.Stopped
          | Keeper_state_machine.Crashed
          | Keeper_state_machine.Restarting )
      ; failure = _
      }
  | None -> KH_offline

let keeper_next_action_path ~(health_state : keeper_health) ~quiet_reason =
  match health_state with
  | KH_offline -> Recover
  (* Probe: read the latest runtime error first. A failure observation says
     turns or heartbeats are failing, not that a restart fixes them; a
     provider that refuses the request refuses the restarted keeper too. The
     next successful turn removes the turn observation and recovered presence
     removes the heartbeat one, so health returns on its own. A refusal that
     repeats every turn keeps the observation. The ladder below would answer
     Direct_message, and a message only queues one more turn behind the
     failing ones. A restart stays the operator's call: see
     [keeper_recoverable]. *)
  | KH_failing -> Probe
  (* An unreadable health reading is probed first, like a failing one:
      recovery decisions need a reading, not a guess. *)
  | KH_unknown -> Probe
  | KH_healthy | KH_idle -> (
      match quiet_reason with
      | Some Keepalive_not_running -> Recover
      | Some Proactive_disabled -> Recover
      | Some Starting_up -> Probe
      | Some Never_started | None -> Direct_message)

let keeper_diagnostic_summary ~meta ~(health_state : keeper_health) ~quiet_reason =
  match health_state with
  | KH_offline ->
      "Keeper is not in a healthy reply state. Probe or recover before relying on automation."
  | KH_failing ->
      "Keeper turns are failing. Read the latest runtime error before recovering or relying on automation."
  | KH_unknown ->
      "Keeper health could not be read. Probe the latest runtime state before relying on automation."
  | KH_healthy | KH_idle -> (
      match quiet_reason with
      | Some Proactive_disabled ->
          "Keeper proactive automation is disabled. Direct messages still work, but scheduled social ticks will stay quiet."
      | Some Keepalive_not_running ->
          "Keeper keepalive is enabled, but its loop is not running."
      | Some Never_started ->
          "Keeper metadata exists but no reply turn has been recorded yet."
      | Some Starting_up | None ->
          "Keeper is reachable. Send a direct message for an immediate response.")

(* The keeper "surface status" is the display status that
   [keeper_surface_status] derives from keeper health. It is carried on the wire
   as a string and re-classified by the server row patcher. Close it into a sum
   so the producer builds it exhaustively and consumers match via
   [surface_status_of_string_opt]. "paused" is not part of this domain; it is
   an operator override applied one layer above. *)
type surface_status =
  | Surface_active
  | Surface_offline
  | Surface_idle

let surface_status_to_string = function
  | Surface_active -> "active"
  | Surface_offline -> "offline"
  | Surface_idle -> "idle"

let surface_status_of_string_opt s =
  match String.lowercase_ascii (String.trim s) with
  | "active" -> Some Surface_active
  | "offline" -> Some Surface_offline
  | "idle" -> Some Surface_idle
  | _ -> None

type control_plane_status =
  | Cp_surface of surface_status
  | Cp_paused

let control_plane_status_to_string = function
  | Cp_surface surface -> surface_status_to_string surface
  | Cp_paused -> "paused"

let control_plane_status_of_string_opt s =
  match String.lowercase_ascii (String.trim s) with
  | "paused" -> Some Cp_paused
  | _ -> Option.map (fun surface -> Cp_surface surface) (surface_status_of_string_opt s)

(* Health as the diagnostic reports it. An unreadable diagnostic (missing
   field or a word outside the closed set) is [KH_unknown] with a warning:
   distinct from [KH_offline], which is a known keepalive-not-running
   reading, so drift stays visible instead of masquerading as offline. *)
let keeper_diagnostic_health ~(diagnostic : Yojson.Safe.t) ~source =
  keeper_health_of_diagnostic_string ~source (json_string_opt "health_state" diagnostic)

let keeper_surface_status ~(diagnostic : Yojson.Safe.t) =
  let health_state =
    keeper_diagnostic_health ~diagnostic ~source:"keeper_surface_status"
  in
  let surface =
    match health_state with
    | KH_healthy -> Surface_active
    (* A failing keeper is still executing turns. The display word stays the
       one for that; health carries the failure, read from the failure
       observations while the phase stays Running. *)
    | KH_failing -> Surface_active
    | KH_idle -> Surface_idle
    (* [KH_unknown] groups with offline at this display layer only; the
       health value itself stays distinct for every other reader. *)
    | KH_offline | KH_unknown -> Surface_offline
  in
  surface_status_to_string surface

(* [recoverable] says whether [keeper_recover] may restart the keeper;
   [next_action_path] says what to do first. They agree except for a failing
   keeper: its first step is reading the error, and its restart is still
   available to an operator who has read it. *)
let keeper_recoverable ~(health_state : keeper_health) ~next_action_path =
  match health_state with
  | KH_failing -> true
  | KH_offline | KH_unknown | KH_healthy | KH_idle -> (
      match next_action_path with
      | Recover -> true
      | Probe | Direct_message -> false)

let keeper_diagnostic_observation
    ~(meta : keeper_meta)
    ~(lifecycle : Keeper_registry.Lifecycle_reading.t option)
    ~(history_items : Yojson.Safe.t list)
    ~(now_ts : float) : Dashboard_projection_read.observation =
  let keepalive_running =
    keepalive_running_of_phase
      (Option.map
         (fun (reading : Keeper_registry.Lifecycle_reading.t) -> reading.phase)
         lifecycle)
  in
  let quiet_reason = classify_keeper_quiet_reason ~meta ~keepalive_running ~now_ts in
  let health_state = keeper_health_state ~meta ~lifecycle in
  let next_action_path = keeper_next_action_path ~health_state ~quiet_reason in
  let last_reply_status, last_reply_at, last_reply_preview =
    keeper_reply_snapshot_of_history history_items
  in
  (* The deleted workspace-agent projection was the only producer for this
     field. Do not reinterpret the display-oriented proactive reason as an
     error classifier. *)
  let last_error = `Null in
  let json = `Assoc
    [
      ("health_state", `String (keeper_health_to_string health_state));
      ( "quiet_reason",
        Json_util.string_opt_to_json
          (Option.map keeper_quiet_reason_to_string quiet_reason) );
      ("next_action_path",
       `String (keeper_next_action_path_to_string next_action_path));
      ("recoverable", `Bool (keeper_recoverable ~health_state ~next_action_path));
      ("summary", `String (keeper_diagnostic_summary ~meta ~health_state ~quiet_reason));
      ("last_reply_status", last_reply_status);
      ("last_reply_at", last_reply_at);
      ("last_reply_preview", last_reply_preview);
      ("last_error", last_error);
      ("keepalive_running", `Bool keepalive_running);
    ]
  in
  let next_deadline_unix = match quiet_reason with
    | Some Starting_up ->
        (match Workspace_resilience.Time.parse_iso8601_opt meta.created_at with
         | Some created when created > 0.0 ->
             let deadline = Float.next_after (created +. agent_staleness_threshold_s) infinity in
             if Float.is_finite deadline && deadline > now_ts then Some deadline else None
         | Some _ | None -> None)
    | Some (Proactive_disabled | Keepalive_not_running | Never_started) | None -> None
  in
  {json; next_deadline_unix; completeness = Dashboard_projection_read.Complete}

let keeper_diagnostic_json ~meta ~lifecycle ~history_items ~now_ts =
  (keeper_diagnostic_observation ~meta ~lifecycle ~history_items ~now_ts).json

(** Derive pipeline stage directly from the Keeper lifecycle phase. *)
let pipeline_stage_of_phase (phase : Keeper_state_machine.phase) : string =
  match phase with
  | Keeper_state_machine.Offline -> "offline"
  | Keeper_state_machine.Running -> "idle"
  | Keeper_state_machine.Draining -> "draining"
  | Keeper_state_machine.Paused -> "paused"
  | Keeper_state_machine.Stopped -> "offline"
  | Keeper_state_machine.Crashed -> "crashed"
  | Keeper_state_machine.Restarting -> "restarting"

(** Explain the lossy [pipeline_stage] label without changing its wire value.
    Consumers that need exact lifecycle authority should read [lifecycle_phase];
    this field explains why two phases can share a single stage label. *)
let pipeline_stage_detail_of_phase (phase : Keeper_state_machine.phase) : string =
  match phase with
  | Keeper_state_machine.Offline -> "launch_pending_no_fiber"
  | Keeper_state_machine.Running -> "phase_running_idle"
  | Keeper_state_machine.Draining -> "graceful_shutdown_draining"
  | Keeper_state_machine.Paused -> "operator_paused"
  | Keeper_state_machine.Stopped -> "clean_stop_terminal"
  | Keeper_state_machine.Crashed -> "crashed_restart_candidate"
  | Keeper_state_machine.Restarting -> "supervisor_restart_requested"
