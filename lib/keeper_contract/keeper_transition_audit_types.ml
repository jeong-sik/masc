(** Keeper_transition_audit_types — types and JSON serialization extracted
    from [Keeper_transition_audit] (605 LoC).
    Ring buffer, store, and recording operations remain in the parent.
    @since Keeper 500-line decomposition *)

(* tla-lint: file-scope: structured audit trail types for FSM transitions. *)

type transition_outcome =
  | Transition_applied

let transition_outcome_to_string = function
  | Transition_applied -> "applied"

let transition_outcome_of_string = function
  | "applied" -> Some Transition_applied
  | _ -> None

type transition_record =
  { events_fired : Keeper_state_machine.event list
  ; selected_event : Keeper_state_machine.event
  ; prev_phase : Keeper_state_machine.phase
  ; new_phase : Keeper_state_machine.phase
  ; transition_outcome : transition_outcome
  ; wall_clock_at_decision : float
  }

let event_type_of_event event =
  match Keeper_state_machine_json.event_to_json event with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String value) -> value
     | _ -> Keeper_state_machine.event_to_string event)
  | _ -> Keeper_state_machine.event_to_string event
;;

let to_json (r : transition_record) : Yojson.Safe.t =
  let event_type = event_type_of_event r.selected_event in
  `Assoc
    [ "events_fired", `List (List.map Keeper_state_machine_json.event_to_json r.events_fired)
    ; "selected_event", Keeper_state_machine_json.event_to_json r.selected_event
    ; "event_type", `String event_type
    ; "prev_phase", Keeper_state_machine_json.phase_to_json r.prev_phase
    ; "new_phase", Keeper_state_machine_json.phase_to_json r.new_phase
    ; "transition_outcome", `String (transition_outcome_to_string r.transition_outcome)
    ; "wall_clock_at_decision", `Float r.wall_clock_at_decision
    ]
;;

type completed_turn_outcome =
  | Turn_substantive
  | Turn_deferred
  | Turn_rested
  | Turn_failed
  | Turn_cancelled

type turn_wake =
  | Proactive_tick
  | Woken of string list
  | Chat_request

let wake_kind_and_stimuli = function
  | Proactive_tick -> "proactive_tick", []
  | Woken stimuli -> "woken", stimuli
  | Chat_request -> "chat_request", []
;;

type completed_turn_record =
  { turn_id : int
  ; started_at : float
  ; ended_at : float
  ; outcome : completed_turn_outcome
  ; wake : turn_wake option
  }

type fsm_action =
  | Fsm_initial
  | Fsm_action of Turn_fsm.transition_action

let fsm_action_to_string = function
  | Fsm_initial -> "initial"
  | Fsm_action action -> Turn_fsm.transition_action_label action

let fsm_action_of_string word =
  let all =
    Fsm_initial :: List.map (fun action -> Fsm_action action) Turn_fsm.all_transition_actions
  in
  List.find_opt (fun action -> String.equal word (fsm_action_to_string action)) all

type turn_fsm_transition_record =
  { turn_fsm_turn_id : int
  ; turn_fsm_prev_state : string
  ; turn_fsm_new_state : string
  ; turn_fsm_action : fsm_action
  ; turn_fsm_stop_signaled_before : bool option
  ; turn_fsm_stop_signaled_after : bool option
  ; turn_fsm_wall_clock_at : float
  }

let completed_turn_outcome_to_json = function
  | Turn_substantive -> `String "substantive"
  | Turn_deferred -> `String "deferred"
  | Turn_rested -> `String "rested"
  | Turn_failed -> `String "failed"
  | Turn_cancelled -> `String "cancelled"
;;

let completed_turn_outcome_of_json = function
  | `String "substantive" -> Some Turn_substantive
  | `String "deferred" -> Some Turn_deferred
  | `String "rested" -> Some Turn_rested
  | `String "failed" -> Some Turn_failed
  | `String "cancelled" -> Some Turn_cancelled
  | _ -> None
;;

let completed_turn_to_json (r : completed_turn_record) : Yojson.Safe.t =
  let wake_fields =
    match r.wake with
    | None -> []
    | Some wake ->
      let kind, stimuli = wake_kind_and_stimuli wake in
      [ "wake", `Assoc [ "kind", `String kind; "stimulus_kinds", Json_util.json_string_list stimuli ] ]
  in
  `Assoc
    ([ "turn_id", `Int r.turn_id
     ; "started_at", `Float r.started_at
     ; "ended_at", `Float r.ended_at
     ; "outcome", completed_turn_outcome_to_json r.outcome
     ] @ wake_fields)
;;

let turn_fsm_transition_to_json (r : turn_fsm_transition_record) : Yojson.Safe.t =
  `Assoc
    [ "turn_id", `Int r.turn_fsm_turn_id
    ; "prev_state", `String r.turn_fsm_prev_state
    ; "new_state", `String r.turn_fsm_new_state
    ; "action", `String (fsm_action_to_string r.turn_fsm_action)
    ; ( "stop_signaled_before"
      , Json_util.bool_opt_to_json r.turn_fsm_stop_signaled_before )
    ; "stop_signaled_after", Json_util.bool_opt_to_json r.turn_fsm_stop_signaled_after
    ; "wall_clock_at", `Float r.turn_fsm_wall_clock_at
    ]
;;

let turn_fsm_transition_of_json = function
  | `Assoc fields ->
    let open Result.Syntax in
    let surface = "turn_fsm_transition" in
    let json = `Assoc fields in
    let allowed =
      [ "turn_id"
      ; "prev_state"
      ; "new_state"
      ; "action"
      ; "stop_signaled_before"
      ; "stop_signaled_after"
      ; "wall_clock_at"
      ]
    in
    let require_optional_bool field =
      match List.assoc_opt field fields with
      | Some `Null -> Ok None
      | Some (`Bool value) -> Ok (Some value)
      | Some value ->
        Error
          (Printf.sprintf
             "%s.%s must be a bool or null, got %s"
             surface
             field
             (Json_util.kind_name value))
      | None -> Error (Printf.sprintf "%s.%s is required" surface field)
    in
    let* () = Json_util.reject_unknown_fields ~surface ~allowed fields in
    let* turn_fsm_turn_id = Json_util.require_int json "turn_id" in
    let* turn_fsm_prev_state = Json_util.require_string json "prev_state" in
    let* turn_fsm_new_state = Json_util.require_string json "new_state" in
    let* turn_fsm_action_word = Json_util.require_string json "action" in
    let* turn_fsm_action =
      match fsm_action_of_string turn_fsm_action_word with
      | Some action -> Ok action
      | None ->
        Error
          (Printf.sprintf
             "turn_fsm_transition.action names no turn FSM action: %S"
             turn_fsm_action_word)
    in
    let* turn_fsm_stop_signaled_before =
      require_optional_bool "stop_signaled_before"
    in
    let* turn_fsm_stop_signaled_after =
      require_optional_bool "stop_signaled_after"
    in
    let* turn_fsm_wall_clock_at = Json_util.require_float json "wall_clock_at" in
    Ok
      { turn_fsm_turn_id
      ; turn_fsm_prev_state
      ; turn_fsm_new_state
      ; turn_fsm_action
      ; turn_fsm_stop_signaled_before
      ; turn_fsm_stop_signaled_after
      ; turn_fsm_wall_clock_at
      }
  | json ->
    Error
      (Printf.sprintf
         "turn_fsm_transition must be an object, got %s"
         (Json_util.kind_name json))
;;

let turn_wake_of_json = function
  | `Assoc fields as json ->
    (match List.assoc_opt "kind" fields, Json_util.json_string_list_member_strict "stimulus_kinds" json with
     | Some (`String "proactive_tick"), Some [] -> Some Proactive_tick
     | Some (`String "woken"), Some stimuli -> Some (Woken stimuli)
     | Some (`String "chat_request"), Some [] -> Some Chat_request
     | _ -> None)
  | _ -> None
;;

let completed_turn_of_json = function
  | `Assoc fields ->
    let wake = Option.bind (List.assoc_opt "wake" fields) turn_wake_of_json in
    (match
       ( List.assoc_opt "turn_id" fields
       , List.assoc_opt "started_at" fields
       , List.assoc_opt "ended_at" fields
       , List.assoc_opt "outcome" fields )
     with
     | ( Some (`Int turn_id)
       , Some (`Float started_at)
       , Some (`Float ended_at)
       , Some outcome_json ) ->
       (match completed_turn_outcome_of_json outcome_json with
        | Some outcome -> Some { turn_id; started_at; ended_at; outcome; wake }
        | None -> None)
     | ( Some (`Int turn_id)
       , Some (`Int started_at)
       , Some (`Int ended_at)
       , Some outcome_json ) ->
       (match completed_turn_outcome_of_json outcome_json with
        | Some outcome ->
          Some
            { turn_id
            ; started_at = float_of_int started_at
            ; ended_at = float_of_int ended_at
            ; outcome
            ; wake
            }
        | None -> None)
     | _ -> None)
  | _ -> None
;;

(* ================================================================ *)
(* In-memory ring buffer for recent transitions                     *)
