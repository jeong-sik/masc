(** gRPC subscribe mux: routes broadcast payloads to the TUI stream kinds. *)

type kind = Sse_hub.Stream_spec.kind

module Spec = Sse_hub.Stream_spec

(* Keep in sync with the observer wire decoder ([wire_observer.ml]): every
   arm of [decode_agent_core_kind] (listed in their wire form, under the
   [agent_core:] payload-type prefix) and the typed-event match, except the
   open prefix families ([is_lane_addon_event_type] and the [agent_core:]
   suffixes not enumerated), which the server's equality filter cannot
   express. Unfiltered subscriptions (empty filter) still route those via
   [kinds_for_type]. *)
let observer_types =
  [ "agent_core:agent_cancelled"
  ; "agent_core:agent_completed"
  ; "agent_core:agent_failed"
  ; "agent_core:agent_input_required"
  ; "agent_core:agent_started"
  ; "agent_core:agent_yielded"
  ; "approval:pending"
  ; "approval:resolved"
  ; "approval:summary_updated"
  ; "approval_rules_changed"
  ; "dashboard_observation_changed"
  ; "fusion_run_status"
  ; "gate_connector_changed"
  ; "gate_external_mode_changed"
  ; "gate_mode_changed"
  ; "goal_projection_changed"
  ; "keeper_asks_changed"
  ; "keeper_chat_appended"
  ; "keeper_chat_operation_event"
  ; "keeper_heartbeat"
  ; "keeper_memory_journal_appended"
  ; "keeper_roster_changed"
  ; "keeper_row_changed"
  ; "keeper_tool_approval_mode_changed"
  ; "keeper_tool_approval_waits_changed"
  ; "keeper_tool_call"
  ; "keeper_turn_changed"
  ; "keeper_turn_complete"
  ; "keeper_turn_preview_changed"
  ; "keeper_turn_succeeded"
  ; "keeper_waiting_inventory_changed"
  ; "operator_pending_confirm_invalidated"
  ; "pending_confirms_changed"
  ; "agent_core:relay_subscription_loss"
  ; "runtime_config_changed"
  ; "schedule_store_changed"
  ; "schedule_store_invalidated"
  ; "scheduled_automation_changed"
  ; "agent_core:telemetry_event"
  ; "agent_core:tool_approval_completed"
  ; "agent_core:tool_called"
  ; "agent_core:tool_completed"
  ; "transport_health_snapshot"
  ; "agent_core:turn_completed"
  ; "agent_core:turn_ready"
  ; "agent_core:turn_started"
  ; "tui_v2_dataset_changed"
  ; "workspace_dataset_changed"
  ]

(** The presence snapshot that doubles as fleet state: the keeper heartbeat
    snapshot broadcasts carry ["type", "keeper_heartbeat"]. *)
let fleet_types = [ "keeper_heartbeat" ]

let event_types_for_kind (kind : kind) : string list =
  match kind with
  | Spec.Observer -> observer_types
  | Spec.Fleet -> fleet_types
  | Spec.Model_metrics | Spec.Tool_metrics_series | Spec.Logs _ -> []

let event_types_for_desired (desired : Spec.t list) : string list =
  let seen = Hashtbl.create 64 in
  let out = ref [] in
  List.iter
    (fun (spec : Spec.t) ->
       List.iter
         (fun t ->
            if not (Hashtbl.mem seen t) then (
              Hashtbl.replace seen t ();
              out := t :: !out))
         (event_types_for_kind spec.kind))
    desired;
  List.rev !out
;;

let payload_type (payload : Yojson.Safe.t) : string option =
  match payload with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String t) -> Some t
     | _ -> None)
  | _ -> None
;;

let is_lane_addon_type (t : string) : bool =
  String.starts_with ~prefix:"lane_addon" t
  || String.starts_with ~prefix:"masc:lane:" t
;;

(* Agent-core events ride the [agent_core:] payload-type prefix; the decoder
   matches the suffix after it ([decode_agent_core_kind]), so route the
   whole family to Observer even for suffixes not enumerated above. *)
let is_agent_core_type (t : string) : bool =
  String.starts_with ~prefix:"agent_core:" t
;;

(** Any payload-type string the decoder would map to an observer-kind event
    feeds Observer — including future/unknown types, which
    [decode_typed_event] decodes as [Other] on the SSE path. (Fleet rides its
    own hub, so an unknown broadcast type is never fleet.) *)
let kinds_for_type (t : string) : kind list =
  let observer =
    List.mem t observer_types || is_lane_addon_type t || is_agent_core_type t
  in
  let fleet = List.mem t fleet_types in
  match observer, fleet with
  | true, true -> [ Spec.Observer; Spec.Fleet ]
  | true, false -> [ Spec.Observer ]
  | false, true -> [ Spec.Fleet ]
  | false, false -> [ Spec.Observer ]
;;

let route_payload (payload : Yojson.Safe.t) : kind list =
  match payload_type payload with
  | Some t -> kinds_for_type t
  | None -> []
;;

(** The SSE framing the server emits per broadcast: [data:] lines, joined by
    newlines, then a blank line. Comments and control lines carry no payload. *)
let parse_event_text (text : string) : Yojson.Safe.t option =
  let data =
    List.filter_map
      (fun line ->
        let line = String.trim line in
        if String.starts_with ~prefix:"data:" line then
          Some (String.trim (String.sub line 5 (String.length line - 5)))
        else None)
      (String.split_on_char '\n' text)
  in
  if data = []
  then None
  else (
    let joined = String.concat "\n" data in
    try Some (Yojson.Safe.from_string joined)
    with Yojson.Json_error _ -> None)
;;

let classify_event_text (text : string) : (kind list * Yojson.Safe.t) option =
  Option.map (fun payload -> (route_payload payload, payload)) (parse_event_text text)
;;
