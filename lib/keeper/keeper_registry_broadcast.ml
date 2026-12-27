(** SSE broadcast helpers for keeper lifecycle events. No registry state
    touched. *)

let phase_changed_event = "keeper_phase_changed"
let composite_changed_event = "keeper_composite_changed"

let phase_changed ~name ~prev_phase ~new_phase ~event ~ts_unix =
  Sse_announcement.send ~event:phase_changed_event ~keeper_name:name (fun () ->
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (`Assoc
            [ "type", `String phase_changed_event
            ; "name", `String name
            ; "prev_phase", `String (Keeper_state_machine.phase_to_string prev_phase)
            ; "new_phase", `String (Keeper_state_machine.phase_to_string new_phase)
            ; "event", `String (Keeper_state_machine.event_to_string event)
            ; "ts_unix", `Float ts_unix
            ]))
      (Keeper_event_topic.of_keeper_name name))
;;

(* Signal-only freshness tick: name + timestamp. The authoritative read
   model is the per-keeper composite HTTP endpoint; consumers must
   re-fetch [/api/v1/keepers/:name/composite]. See
   docs/SYSTEM-EVENT-AND-SNAPSHOT-INVENTORY.md §Read Model Rules. *)
let composite_changed ~name ~ts_unix =
  Sse_announcement.send ~event:composite_changed_event ~keeper_name:name (fun () ->
    let json =
      `Assoc
        [ "type", `String composite_changed_event
        ; "name", `String name
        ; "ts_unix", `Float ts_unix
        ]
    in
    Option.iter
      (fun about ->
        Sse.broadcast_to ~about Sse.Observers json;
        Sse.broadcast_presence ~about json)
      (Keeper_event_topic.of_keeper_name name))
;;
