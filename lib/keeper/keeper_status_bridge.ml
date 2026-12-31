(** Keeper status bridge helpers. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile


let workspace_surface_json (meta : keeper_meta) =
  `Assoc
    [ "mention_targets", Json_encode.string_list meta.mention_targets
    ; "board_interests", Json_encode.string_list meta.board_interests
    ]
;;

let live_override_details (meta : keeper_meta) (defaults : keeper_profile_defaults)
  : Keeper_status_bridge_override.t list
  =
  let default_string default live =
    match default with
    | Some value when String.trim live = "" -> value
    | _ -> live
  in
  let default_nonempty_string_list default live =
    match default, live with
    | values, [] when values <> [] -> values
    | _, values -> values
  in
  (* A list default of [] declares no preference, so it is never overridden. *)
  let differs_from_list_default default live = default <> [] && default <> live in
  let instructions =
    let live = default_string defaults.instructions meta.instructions in
    match defaults.instructions with
    | Some default when default <> live ->
      [ Keeper_status_bridge_override.Instructions { default; live } ]
    | Some _ | None -> []
  in
  let mention_targets =
    let default = defaults.mention_targets in
    let live = default_nonempty_string_list default meta.mention_targets in
    if differs_from_list_default default live
    then [ Keeper_status_bridge_override.Mention_targets { default; live } ]
    else []
  in
  let board_interests =
    let default = defaults.board_interests in
    let live = default_nonempty_string_list default meta.board_interests in
    if differs_from_list_default default live
    then [ Keeper_status_bridge_override.Board_interests { default; live } ]
    else []
  in
  let activation_mode =
    let live = meta.activation_mode in
    match defaults.activation_mode with
    | Some default when default <> live ->
      [ Keeper_status_bridge_override.Activation_mode { default; live } ]
    | Some _ | None -> []
  in
  List.concat
    [ instructions; mention_targets; board_interests; activation_mode ]
;;

let live_override_fields (meta : keeper_meta) (defaults : keeper_profile_defaults)
  : string list
  =
  live_override_details meta defaults |> List.map Keeper_status_bridge_override.field_name
;;

let runtime_registry_entry (config : Workspace_utils.config) name =
  Keeper_registry.get ~base_path:config.base_path name
;;

let trace_of (meta : keeper_meta) = Keeper_id.Trace_id.to_string meta.runtime.trace_id

let trace_changed_reason = "The Keeper registration or trace changed during this read. Refresh the Keeper."

let matches_trace ~trace_id = function
  | None -> true
  | Some (entry : Keeper_registry.registry_entry) ->
    String.equal trace_id (trace_of entry.meta)
;;

let matching_entry config (meta : keeper_meta) =
  let entry = runtime_registry_entry config meta.name in
  if matches_trace ~trace_id:(trace_of meta) entry then entry else None
;;

let runtime_phase (config : Workspace_utils.config) (meta : keeper_meta) =
  Option.map (fun entry -> entry.Keeper_registry.phase) (matching_entry config meta)
;;

let runtime_keepalive_running (config : Workspace_utils.config) (meta : keeper_meta) =
  Keeper_status_runtime.keepalive_running_of_phase (runtime_phase config meta)
;;

let runtime_keepalive_started_at (config : Workspace_utils.config) (meta : keeper_meta) =
  Option.map (fun (entry : Keeper_registry.registry_entry) -> entry.started_at)
    (matching_entry config meta)
;;

(* ── Structured blocker classification ──────────────────────── *)
(* The runtime blocker surface and its class are defined in
   [Keeper_status_bridge_blocker]. *)


include Keeper_status_bridge_blocker

(* Some live failures establish a person's next action before a receipt
   exists. Keep the cause and the intervention in a single projection. *)
let failure_observation (failure : Keeper_registry.failure_reason)
  : string * Keeper_execution_receipt.intervention option =
  match failure with
  | Turn_consecutive_failures _ -> "turn", None
  | Provider_runtime_error _ -> "provider", None
  | Turn_effect_review { reason; _ } ->
    Keeper_turn_disposition.effect_review_kind, Some (Review_effect reason)
  | Turn_configuration_error _ -> "configuration", Some Repair_configuration
  | Fiber_unresolved _ -> "fiber", None
  | Exception _ -> "exception", None
  | Operator_interrupt -> "operator_interrupt", None
;;


type runtime_blocker_observation =
  { surface : runtime_blocker_surface
  ; failed_at_unix : float option
  }

(* A turn or fiber cause names a more specific blocker than a failing
   heartbeat, so it leads when both are present. *)
let runtime_blocker_observation_of_entry
      ~latest_receipt
      (entry : Keeper_registry.registry_entry)
  =
  let heartbeat () =
    Option.map
      (fun (failure : Keeper_registry.heartbeat_failure) ->
         { surface = runtime_blocker_surface_of_heartbeat_failure failure
         ; failed_at_unix = Some failure.last_failed_at
         })
      entry.heartbeat_failure
  in
  match entry.last_failure_reason with
  | Some reason ->
    (match runtime_blocker_surface_of_failure_reason ~latest_receipt reason with
     | Some surface -> Some { surface; failed_at_unix = entry.last_failure_at }
     | None -> heartbeat ())
  | None -> heartbeat ()
;;

(* The one blocker the registry cannot hold: Execute failing on a lane whose
   Keeper keeps completing turns writes no turn or heartbeat failure, so the
   registry answers "clear" while nothing runs. It is read from the lane's own
   last observation, not stored: a later probe or dispatch that the lane
   delivers replaces it. A Keeper with no remote lane has no observation to
   read. A call can name another endpoint, and one that did not answer there
   leaves the Keeper's own lane as it was. A failure is left out only when the
   declaration shows it was elsewhere; one that does not read hides nothing.
   A guest of another build blocks nothing: the Keeper's next Execute replaces
   it. A guest that did not start comes first, because the one it was to
   replace can still answer. *)
let sandbox_lane_blocker_observation
      (config : Workspace_utils.config)
      (meta : keeper_meta)
  =
  let is_elsewhere endpoint =
    match meta.sandbox_profile with
    | Keeper_types_profile_sandbox.Remote_ssh ->
      Keeper_sandbox_ssh.is_another_endpoint ~base_path:config.base_path ~keeper_name:meta.name
        endpoint
    | Keeper_types_profile_sandbox.Micro_vm | Keeper_types_profile_sandbox.Docker -> false
  in
  let blocked ~at ~endpoint ~detail =
    Some
      { surface = runtime_blocker_surface_of_lane_failure ~endpoint ~detail
      ; failed_at_unix = Some at
      }
  in
  let last_request () =
    match
      Keeper_sandbox_remote.lane_standing ~base_path:config.base_path ~keeper_name:meta.name
    with
    | Some (Keeper_sandbox_remote.Lane_failed { at; endpoint; detail })
      when not (is_elsewhere endpoint) -> blocked ~at ~endpoint ~detail
    | Some
        ( Keeper_sandbox_remote.Lane_failed _
        | Keeper_sandbox_remote.Lane_answering _
        | Keeper_sandbox_remote.Lane_other_build _ )
    | None -> None
  in
  match meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Docker -> None
  | Keeper_types_profile_sandbox.Remote_ssh -> last_request ()
  | Keeper_types_profile_sandbox.Micro_vm ->
    (match
       Keeper_guest_start_failure.find ~base_path:config.base_path ~keeper_name:meta.name
     with
     | Some { Keeper_guest_start_failure.at; endpoint; detail } ->
       blocked ~at ~endpoint ~detail
     | None -> last_request ())
;;

module Receipt = Keeper_execution_receipt

let reference_turn ~trace_id registry_entry =
  if not (matches_trace ~trace_id registry_entry) then Some Receipt.Other_trace
  else
    Option.bind registry_entry (fun entry ->
      match Keeper_composite_observer.live_turn_observation entry, entry.last_completed_turn with
      | Some live, _ ->
        Some (Receipt.During { number = live.turn_id; started_at = live.started_at })
      | None, Some last ->
        Some (Receipt.After { number = last.ct_turn_id; ended_at = last.ct_ended_at })
      | None, None -> None)
;;

let operator_actions ~trace_id ~registry_entry receipt =
  let turn = reference_turn ~trace_id registry_entry in
  let failure_precedes_turn, intervention =
    match registry_entry with
    | Some entry when turn <> Some Receipt.Other_trace ->
      let intervention =
        Option.bind entry.last_failure_reason (fun reason -> snd (failure_observation reason))
      in
      entry.failure_precedes_turn, intervention
    | Some _ | None -> None, None
  in
  Receipt.operator_actions ?turn ?failure_precedes_turn ~trace_id ~intervention receipt
;;

let blocker_of_entry config meta ~registry_entry ~latest_receipt =
  (* The registry is the only writer of a runtime blocker; the meta field that
     used to shadow it was written on one failure path and cleared on the next
     success, so it reported a past instant as a present state. A registry
     cause leads: it is the one the Keeper's own turns raised. *)
  match Option.bind registry_entry (runtime_blocker_observation_of_entry ~latest_receipt) with
  | Some _ as registry -> registry
  | None -> sandbox_lane_blocker_observation config meta
;;

let read_diagnosis config (meta : keeper_meta) ~registry_entry () =
  let trace_id = trace_of meta in
  let turn = reference_turn ~trace_id registry_entry in
  Receipt.observe_latest config meta.name |> Receipt.diagnosis_for_trace ?turn ~trace_id
;;

(* A decision is a closed pair, so a sentence made from it alone quotes nothing
   the Keeper did, and every reader gets the same one. *)
let operator_blocker_with_code ~code ((kind, reason) as decision : Receipt.operator_disposition) =
  let surface blocker_class headline =
    Some { blocker_class; headline; summary = Lazy.from_val headline; diagnostic = None }
  in
  if not (Receipt.needs_operator_broadcast kind) then None
  else
    match reason with
    | Reason_provider_attempt_effect_fenced | Reason_tool_correction_lost
    | Reason_terminal_effect_failed ->
      Option.bind (Receipt.effect_review_of_disposition decision) (fun cause ->
        match code with
        | Some code -> Some (effect_review_blocker ~reason:cause ~code ~detail:None ~runtime_id:None)
        | None -> surface Blocked_by_effect_review (Keeper_turn_disposition.effect_review_summary cause))
    | Reason_authorization_refused ->
      surface Blocked_by_turn_configuration_error
        "The runtime refused authorization. Check the account and its permissions."
    | Reason_config_invalid ->
      surface Blocked_by_turn_configuration_error
        "Correct the Keeper configuration before the next attempt."
    | Reason_official_client_session_refused ->
      surface Blocked_by_turn_failures
        "Check the official client session before the next attempt."
    | Reason_provider_runtime_error ->
      surface Blocked_by_provider_runtime_error
        "The provider rejected this request. Inspect its refusal before retrying."
    | Reason_transcript_corruption ->
      surface Blocked_by_turn_failures
        "Inspect the damaged turn transcript before retrying."
    | Reason_unmapped_runtime_state ->
      surface Blocked_by_turn_failures
        "The runtime did not identify the outcome. Inspect the execution receipt."
    | Reason_healthy | Reason_degraded_retry
    | Reason_runtime_fallback | Reason_transient_runtime_retry | Reason_internal_error
    | Reason_input_required | Reason_cancelled | Reason_phase_skipped | Reason_accept_rejected -> None
;;

let operator_blocker = operator_blocker_with_code ~code:None

(* Only a turn failure is superseded. A workspace heartbeat can still be
   failing and a remote lane still unavailable. Never reuse the previous
   report's timestamp, detail or signature for the new action. *)
let visible_entry (actions : Receipt.operator_actions) registry_entry =
  if actions.reference = Some Receipt.Other_trace then None
  else match actions.report with
  | Active_report _ | Unreported -> registry_entry
  | Superseded_by_receipt | Decision_review ->
    Option.map (fun entry -> Keeper_registry_error_tracking.with_failure_reason entry None)
      registry_entry
;;

let blocker_with_actions config meta ~registry_entry ~latest_receipt ~terminal
    (actions : Receipt.operator_actions) =
  let selected_blocker =
    match actions.report with
    | Active_report _ | Unreported -> None
    | Decision_review | Superseded_by_receipt ->
      let code = Option.map Keeper_turn_terminal.code terminal in
      Option.bind actions.effective (operator_blocker_with_code ~code)
  in
  match selected_blocker with
  | Some surface -> Some { surface; failed_at_unix = None }
  | None -> blocker_of_entry config meta ~registry_entry ~latest_receipt
;;

let effective_fault_of_entry ~entry ~latest_receipt runtime_blocker =
  let streak_fault =
    match entry with
    | Some
        { Keeper_registry.phase = Running
        ; turn_failure_streak = Some { count; since = _ }
        ; _
        } ->
      runtime_blocker_surface_of_failure_reason
        ~latest_receipt
        (Keeper_registry.Turn_consecutive_failures count)
    | Some
        { Keeper_registry.phase =
            Offline | Draining | Paused | Stopped | Crashed | Restarting
        ; turn_failure_streak = Some _ | None
        ; _
        }
    | Some { Keeper_registry.phase = Running; turn_failure_streak = None; _ }
    | None -> None
  in
  match runtime_blocker with
  | Some { blocker_class; _ } ->
    (match owner_of_class blocker_class with
     | Owner_next_attempt | Owner_person -> runtime_blocker
     | Owner_nobody ->
       (match streak_fault with
        | Some _ -> streak_fault
        | None -> runtime_blocker))
  | None -> streak_fault
;;

type runtime_reading =
  { registry_entry : Keeper_registry.registry_entry option
  ; blocker : runtime_blocker_observation option
  ; fault : runtime_blocker_surface option
  ; keepalive_running : bool
  ; receipt : Keeper_execution_receipt.latest_observation
  ; actions : Keeper_execution_receipt.operator_actions
  ; latest_decision : Yojson.Safe.t option
  ; turn : Keeper_runtime_trust_turn.t
  }

let trace_changed (reading : runtime_reading) =
  reading.actions.reference = Some Receipt.Other_trace
;;

let registration_matches config (meta : keeper_meta) reading =
  not (trace_changed reading)
  && match reading.registry_entry, runtime_registry_entry config meta.name with
     | None, None -> true
     | Some previous, Some current ->
       Keeper_lane.Id.equal (Keeper_lane.id previous.lane) (Keeper_lane.id current.lane)
       && String.equal (trace_of current.meta) (trace_of meta)
     | Some _, None | None, Some _ -> false
;;

let keepalive_json reading =
  if trace_changed reading then `Null else `Bool reading.keepalive_running
;;

type turn_problem =
  { reason : Keeper_attention_reason.t
  ; detail : string
  ; completeness : Dashboard_projection_read.completeness
  }

(* A failed read must be retried. A damaged verdict is a complete
   observation. Both need inspection before a new turn can be advised. *)
let turn_problem reading =
  let unreadable detail =
    Some { reason = Keeper_attention_reason.Turn_read_failure; detail
         ; completeness = Dashboard_projection_read.Partial detail }
  in
  if trace_changed reading then unreadable trace_changed_reason
  else
    match reading.turn.issue with
    | Some (Store_unreadable _ as issue) -> unreadable (Keeper_runtime_trust_turn.issue_to_wire issue)
    | Some ((Invalid_receipt_disposition | Invalid_decision_terminal | Conflicting_effect_review) as issue) ->
      Some { reason = Keeper_attention_reason.Invalid_turn_verdict
           ; detail = Keeper_runtime_trust_turn.issue_to_wire issue
           ; completeness = Dashboard_projection_read.Complete }
    | None -> None
;;

let completeness_of_problem = function
  | Some problem -> problem.completeness
  | None -> Dashboard_projection_read.Complete
;;

let read_completeness reading = completeness_of_problem (turn_problem reading)

let runtime_attention ~(meta : keeper_meta) reading =
  let attention = attention_of_blocker ~disposition:reading.actions.effective
      ~wakes_on_its_own:(reading.keepalive_running && not meta.paused) reading.fault in
  match attention, turn_problem reading with
  | Attention_blocked _, _ | _, None -> attention, None
  | (Attention_clear | Attention_retrying), Some problem ->
    (* [detail] is the label of a closed problem, so this sentence quotes
       nothing either. *)
    let headline =
      match Option.bind reading.actions.effective operator_blocker with
      | Some blocker -> blocker.headline
      | None -> "Cannot verify the latest turn (" ^ problem.detail ^ "). Inspect the Keeper before retrying."
    in
    Attention_blocked { headline; summary = Lazy.from_val headline }, Some problem
;;

let with_read_diagnostics reading json =
  match read_completeness reading with
  | Complete -> json
  | Partial _ as completeness ->
    Dashboard_projection_read.json_with_read_diagnostics { json; completeness }
;;

let fault_and_keepalive ~registry_entry ~latest_receipt ~disposition surface =
  let phase = Option.map (fun entry -> entry.Keeper_registry.phase) registry_entry in
  let keepalive = Keeper_status_runtime.keepalive_running_of_phase phase in
  (* A verified intervention precedes a failure count. It cannot
     displace a registry or lane failure, or create a registry report. *)
  let attention_surface =
    match surface with
    | Some _ -> surface
    | None when keepalive -> Option.bind disposition operator_blocker
    | None -> None
  in
  effective_fault_of_entry ~entry:registry_entry ~latest_receipt attention_surface, keepalive
;;

let read_runtime ?decision ?receipt (config : Workspace_utils.config) (meta : keeper_meta) ~registry_entry =
  let module Turn = Keeper_runtime_trust_turn in
  let decision = match decision with
    | Some result -> result
    | None -> Turn.observe_decision ~config ~keeper_name:meta.name
  in
  let receipt = match receipt with
    | None -> Receipt.observe_latest config meta.name
    | Some observation -> observation
  in
  let trace_id = trace_of meta in
  let proposed = operator_actions ~trace_id ~registry_entry receipt in
  let turn = Turn.select ~trace_id ~actions:proposed ~decision ~receipt in
  let latest_decision = Result.value ~default:None decision in
  let failure =
    match registry_entry with
    | None | Some { last_failure_reason = None; _ } -> Receipt.No_live_failure
    | Some { failure_precedes_turn = Some inherited; _ } -> Receipt.Inherited_by inherited
    | Some { failure_precedes_turn = None; _ } -> Receipt.Current_failure
  in
  let actions = Turn.select_actions ~failure turn proposed in
  let latest_receipt () =
    Receipt.diagnosis_for_trace ?turn:actions.reference ~trace_id receipt
  in
  (* Project only the report displaced by the selected evidence.
     Independent heartbeat failures remain on the observed entry. *)
  let registry_entry = visible_entry actions registry_entry in
  let blocker =
    if actions.reference = Some Receipt.Other_trace then None
    else blocker_with_actions config meta ~registry_entry ~latest_receipt ~terminal:turn.terminal actions
  in
  let surface = Option.map (fun observation -> observation.surface) blocker in
  let fault, keepalive_running =
    fault_and_keepalive ~registry_entry ~latest_receipt ~disposition:actions.effective surface
  in
  { registry_entry; blocker; fault; keepalive_running; receipt; actions; latest_decision; turn }
;;

let observe_runtime config (meta : keeper_meta) =
  let decision = Keeper_runtime_trust_turn.observe_decision ~config ~keeper_name:meta.name in
  let receipt = Receipt.observe_latest config meta.name in
  let registry_entry = runtime_registry_entry config meta.name in
  read_runtime ~decision ~receipt config meta ~registry_entry
;;

let runtime_blocker_observation_opt (config : Workspace_utils.config) (meta : keeper_meta) =
  match runtime_registry_entry config meta.name with
  | Some entry when not (matches_trace ~trace_id:(trace_of meta) (Some entry)) -> None
  | Some { failure_precedes_turn = Some _; _ } ->
    (* Refresh the registry after the receipt read. The report may have
       been reasserted while the store yielded. *)
    (observe_runtime config meta).blocker
  | (Some { failure_precedes_turn = None; _ } | None) as registry_entry ->
    blocker_of_entry config meta ~registry_entry ~latest_receipt:(read_diagnosis config meta ~registry_entry)
;;

let runtime_lifecycle_reading (config : Workspace_utils.config) (meta : keeper_meta) =
  Option.map Keeper_registry.Lifecycle_reading.of_entry
    (matching_entry config meta)
;;

let runtime_blocker_surface_opt config meta =
  Option.map
    (fun (observation : runtime_blocker_observation) -> observation.surface)
    (runtime_blocker_observation_opt config meta)
;;

let runtime_blocker_fields_json_of_surface ~words surface =
  let surface = if words then surface else Option.map runtime_blocker_without_words surface in
  match surface with
  | Some blocker ->
    [ "runtime_blocker_class", `String (runtime_blocker_class_to_string blocker.blocker_class)
    ; "runtime_blocker_summary", `String (Lazy.force blocker.summary)
    ; "runtime_blocker_signature", Json_encode.string_opt (runtime_blocker_signature blocker)
    ]
  | None ->
    [ "runtime_blocker_class", `Null
    ; "runtime_blocker_summary", `Null
    ; "runtime_blocker_signature", `Null
    ]
;;

let runtime_blocker_fields_json (config : Workspace_utils.config) (meta : keeper_meta) =
  runtime_blocker_fields_json_of_surface ~words:true (runtime_blocker_surface_opt config meta)
;;

let state_of_surface (meta : keeper_meta) runtime_blocker =
  let pause_state = if meta.paused then "paused" else "active" in
  let blocker_state =
    match runtime_blocker with
    | Some _ -> "blocked"
    | None -> "clear"
  in
  [ "pause_state", `String pause_state; "runtime_blocker_state", `String blocker_state ]
;;

type approval_queue_attention =
  | Approval_queue_ready of int
  | Approval_queue_unavailable of Keeper_approval_queue_result.storage_error

(* Why the queue did not read names a path of this computer and can quote the
   stored call that could not be decoded. *)
let approval_queue_state_json ~words = function
  | Approval_queue_ready (_ : int) ->
    Keeper_approval_queue_result.approval_queue_ready_state_json
  | Approval_queue_unavailable error ->
    (match Keeper_approval_queue_result.approval_queue_unavailable_state_json error with
     | `Assoc fields when not words -> `Assoc (List.remove_assoc "operator_detail" fields)
     | state -> state)
;;

let attention_of_surface_reading
      ~disposition
      ~keepalive_running
      ~(meta : keeper_meta)
      (fault : runtime_blocker_surface option)
      approval_queue
  : Keeper_attention_reason.t option
  =
  let module R = Keeper_attention_reason in
  match approval_queue with
  | Approval_queue_unavailable _ -> Some R.Approval_queue_unavailable
  | Approval_queue_ready pending_approval_count when pending_approval_count > 0 ->
    Some R.Approval_pending
  | Approval_queue_ready _ ->
    if meta.paused
    then (
      match fault with
      | Some { blocker_class; _ } when owner_of_class blocker_class <> Owner_nobody ->
        Some R.Paused_on_blocker
      | Some _ | None -> Some R.Paused)
    else (
      match attention_of_blocker ~disposition ~wakes_on_its_own:keepalive_running fault with
      | Attention_retrying -> None
      | Attention_clear ->
        if not keepalive_running then Some R.Keepalive_stopped else None
      | Attention_blocked _ ->
        (match fault with
         | Some { blocker_class = Blocked_by_provider_runtime_error; _ } ->
           Some R.Provider_runtime_error
         | Some { blocker_class = Blocked_by_effect_review; _ } ->
           Some R.Effect_review_required
         | Some { blocker_class = Blocked_by_unresolved_fiber; _ } ->
           Some R.Fiber_unresolved
         | Some { blocker_class = Blocked_by_sandbox_lane; _ } ->
           if keepalive_running then Some R.Sandbox_lane_failed else Some R.Keepalive_stopped
         | Some
             { blocker_class =
                 ( Blocked_by_heartbeat_failures
                 | Blocked_by_turn_failures
                 | Blocked_by_turn_configuration_error
                 | Blocked_by_exception
                 | Blocked_by_operator_interrupt )
             ; _
             } -> Some R.Runtime_blocked
         | None -> None))
;;

let attention_of_reading meta reading approval_queue =
  if trace_changed reading then None, Dashboard_projection_read.Partial trace_changed_reason
  else
    let completeness =
      match approval_queue with
      | Approval_queue_ready _ -> Dashboard_projection_read.Complete
      | Approval_queue_unavailable error ->
        Partial (Keeper_approval_queue_result.storage_error_to_string error)
    in
    let attention =
      attention_of_surface_reading ~meta ~disposition:reading.actions.effective
        ~keepalive_running:reading.keepalive_running reading.fault approval_queue
    in
    let problem = turn_problem reading in
    let attention =
      match attention with
      | Some _ -> attention
      | None -> Option.map (fun problem -> problem.reason) problem
    in
    attention, Dashboard_projection_read.combine_completeness
      (completeness_of_problem problem) completeness
;;

let attention_fields_json_of
      (meta : keeper_meta)
      approval_queue
      (attention : Keeper_attention_reason.t option)
  =
  let pending_approval_count =
    match approval_queue with
    | Approval_queue_ready count -> `Int count
    | Approval_queue_unavailable _ -> `Null
  in
  [ "needs_attention", `Bool (Option.is_some attention)
  ; ( "attention_reason"
    , Json_encode.string_opt
        (Option.map Keeper_attention_reason.to_wire attention) )
  ; ( "next_human_action"
    , Json_encode.string_opt
        (Option.map Keeper_attention_reason.next_human_action attention) )
  ; (* The rows of the operator's snapshot and digest carry these fields too,
       and their reader may not read every Keeper. The trust record says why
       the queue did not read. *)
    "approval_queue_state", approval_queue_state_json ~words:false approval_queue
  ; "pending_approval_count", pending_approval_count
  ; (* Typed pause reason surfaced as its stable wire form. [attention_reason]
       above collapses every pause to the single label "paused"; this field
       preserves {i why} the keeper is latched (operator pause, dead
       tombstone, runtime latch, …) for the dashboard. [`Null] when no reason
       was recorded. *)
    ( "latched_reason"
    , match meta.latched_reason with
      | Some reason -> `String (Keeper_latched_reason.to_wire reason)
      | None -> `Null )
  ]
;;

let json_string_opt_member = Json_util.get_string_nonempty
;;

let assoc_upsert fields key value =
  let rec loop acc = function
    | [] -> List.rev ((key, value) :: acc)
    | (existing_key, _) :: rest when String.equal existing_key key ->
      List.rev_append acc ((key, value) :: rest)
    | field :: rest -> loop (field :: acc) rest
  in
  loop [] fields
;;

let attention_fields_with_runtime_trust attention_fields runtime_trust =
  let existing_needs_attention =
    match List.assoc_opt "needs_attention" attention_fields with
    | Some (`Bool value) -> value
    | _ -> false
  in
  let trust_needs_attention =
    Safe_ops.json_bool_opt "needs_attention" runtime_trust |> Option.value ~default:false
  in
  if existing_needs_attention || not trust_needs_attention
  then attention_fields
  else (
    let attention_reason =
      match List.assoc_opt "attention_reason" attention_fields with
      | Some (`String value) when String.trim value <> "" -> Some value
      | _ ->
        (match json_string_opt_member runtime_trust "attention_reason" with
         | Some _ as value -> value
         | None -> json_string_opt_member runtime_trust "disposition_reason")
    in
    let next_human_action =
      match List.assoc_opt "next_human_action" attention_fields with
      | Some (`String value) when String.trim value <> "" -> Some value
      | _ ->
        (* The last terminal action is history. Only the current verdict can
           authorize a retry, including after a failed evidence read. *)
        (match json_string_opt_member runtime_trust "next_human_action" with
         | Some _ as value -> value
         | None -> Some Keeper_attention_reason.inspect_runtime_trust)
    in
    let attention_fields = assoc_upsert attention_fields "needs_attention" (`Bool true) in
    let attention_fields =
      assoc_upsert
        attention_fields
        "attention_reason"
        (Json_encode.string_opt attention_reason)
    in
    assoc_upsert
      attention_fields
      "next_human_action"
      (Json_encode.string_opt next_human_action))
;;

(* A revision orders writes to one operation only. New operations start
   at revision 0 and the timestamp can have only second precision. If the
   newest operations disagree, there is no single phase to display. *)
let newest_shutdown_phase operations =
  let open Keeper_shutdown_types in
  let rec collect latest = function
    | [] -> Option.bind latest snd
    | (operation : t) :: tail ->
      (match Masc_domain.parse_iso8601_opt operation.created_at with
       | None -> None
       | Some created ->
         let next =
           match latest with
           | Some (at, _) when created < at -> latest
           | Some (at, phase) when Float.equal at created ->
             if Option.exists (String.equal (phase_to_string operation.phase)) phase
             then latest
             else Some (at, None)
           | Some _ | None -> Some (created, Some (phase_to_string operation.phase))
         in
         collect next tail)
  in
  collect None operations
;;

let shutdown_reading config keeper_name =
  match Keeper_shutdown_store.list_for_keeper ~config ~keeper_name with
  | Error _ | Ok [] -> None, None
  | Ok operations ->
    (* Any retained operation can fence admission, even if a newer one
       settled or two operations were created in the same second. *)
    newest_shutdown_phase operations,
    Some (List.exists Keeper_shutdown_types.requires_admission_fence operations)
;;

(* The whole surface: [masc_keeper_status] answers it to who may read the Keeper
   and leaves it out for everyone else. *)
let runtime_surface_of_reading config (meta : keeper_meta) (reading : runtime_reading)
      ~attention_fields =
  let registry_entry = reading.registry_entry in
  let keepalive_running = reading.keepalive_running in
  let surface = Option.map (fun observation -> observation.surface) reading.blocker in
  let fiber_health =
    match Keeper_registry.fiber_health_of_entry registry_entry with
    | Fiber_unknown when keepalive_running -> Fiber_alive
    | (Fiber_alive | Fiber_zombie | Fiber_unknown) as health -> health
  in
  let phase =
    match registry_entry with
    | Some entry -> Some (Keeper_state_machine.phase_to_string entry.phase)
    | None -> None
  in
  let shutdown_operation_phase, shutdown_admission_fence =
    shutdown_reading config meta.name
  in
  `Assoc
    ([ "paused", `Bool meta.paused
     ; "keepalive_running", keepalive_json reading
     ; ( "phase", Json_encode.string_opt phase )
     ; ( "shutdown_operation_phase"
       , Json_encode.string_opt shutdown_operation_phase )
     ; ( "shutdown_admission_fence"
       , match shutdown_admission_fence with
         | None -> `Null
         | Some fenced -> `Bool fenced )
     ; "fiber_health", `String (Keeper_status_runtime.string_of_fiber_health fiber_health)
     ]
     @ state_of_surface meta surface
     @ runtime_blocker_fields_json_of_surface ~words:true surface
     @ attention_fields)
  |> with_read_diagnostics reading
;;

let existing_path_json ?source path =
  let fields = [ "path", `String path; "exists", `Bool (Fs_compat.file_exists path) ] in
  let fields =
    match source with
    | Some value -> ("source", `String value) :: fields
    | None -> fields
  in
  `Assoc (List.rev fields)
;;

let optional_existing_path_json ?source = function
  | Some path -> existing_path_json ?source path
  | None -> `Null
;;

(* on-disk runtime JSON is no longer generated or
   consumed. [runtime_runtime_json_path] / [runtime_runtime_json_editable]
   dropped from the status payload because there is no runtime JSON
   sibling to point at. Source identity is now fully described by the
   TOML path + the single-arm [source_kind]. *)
let override_field_source_json ~default_source_kind ~default_manifest_path override =
  let default_value = Keeper_status_bridge_override.default_value_json override in
  let default_missing =
    match default_value with
    | `Null -> true
    | _ -> false
  in
  let default_manifest_exists =
    match default_manifest_path with
    | Some path -> Fs_compat.file_exists path
    | None -> false
  in
  `Assoc
    [ "field", `String (Keeper_status_bridge_override.field_name override)
    ; "source", `String "live_meta"
    ; "live_source", `String "runtime_overlay"
    ; "default_source", Json_encode.string_opt default_source_kind
    ; "default_source_kind", Json_encode.string_opt default_source_kind
    ; "default_manifest_path", Json_encode.string_opt default_manifest_path
    ; "default_manifest_exists", `Bool default_manifest_exists
    ; "default_missing", `Bool default_missing
    ; "default_value", default_value
    ; "live_value", Keeper_status_bridge_override.live_value_json override
    ]
;;

type source_provenance =
  { overrides : Keeper_status_bridge_override.t list
  ; live_meta_path : string
  ; default_manifest_path : string option
  ; default_source_kind : string option
  ; default_config_error : Keeper_types_profile.keeper_toml_config_error option
  ; resolution : Config_dir_resolver.resolution
  }

let source_provenance config (meta : keeper_meta) =
  let snapshot =
    keeper_default_source_snapshot ~base_path:config.Workspace.base_path meta.name
  in
  { overrides = live_override_details meta snapshot.defaults
  ; live_meta_path = keeper_meta_path config meta.name
  ; default_manifest_path = snapshot.defaults.manifest_path
  ; default_source_kind = snapshot.source_kind
  ; default_config_error =
      Option.map
        (Keeper_types_profile.keeper_toml_config_error_of_load_error
           ~keeper_name:meta.name)
        snapshot.config_error
  ; resolution =
      Config_dir_resolver.resolve_for_base_path ~base_path:config.Workspace.base_path
  }
;;

let active_config_root provenance = provenance.resolution.config_root.path

let active_config_root_source provenance =
  Config_dir_resolver.source_to_string provenance.resolution.config_root.source
;;

let source_provenance_json config (meta : keeper_meta) =
  let provenance = source_provenance config meta in
  let { overrides
      ; live_meta_path
      ; default_manifest_path
      ; default_source_kind
      ; default_config_error
      ; resolution
      }
    =
    provenance
  in
  let override_fields = List.map Keeper_status_bridge_override.field_name overrides in
  `Assoc
    ([ "live_meta_path", `String live_meta_path
     ; "live_meta", existing_path_json ~source:"runtime_overlay" live_meta_path
     ; "default_manifest_path", Json_encode.string_opt default_manifest_path
     ; ( "default_manifest"
       , optional_existing_path_json ?source:default_source_kind default_manifest_path )
     ; "default_source_kind", Json_encode.string_opt default_source_kind
     ; ( "default_config_error"
       , Json_encode.option
           Keeper_types_profile.keeper_toml_config_error_to_json
           default_config_error )
     ; "active_config_root", `String (active_config_root provenance)
     ; "active_config_root_source", `String (active_config_root_source provenance)
     ; "config_resolution", Config_dir_resolver.to_json resolution
     ; "precedence", `List [ `String "live_meta"; `String "keeper_config" ]
     ]
     @ [ "has_live_override", `Bool (override_fields <> [])
       ; "override_fields", Json_encode.string_list override_fields
       ; ( "override_field_sources"
         , `List
             (List.map
                (override_field_source_json ~default_source_kind ~default_manifest_path)
                overrides) )
       ])
;;
