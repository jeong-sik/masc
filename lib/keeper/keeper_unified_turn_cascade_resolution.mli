(** Keeper_unified_turn_cascade_resolution — Telemetry-event publishing
    for the end of a unified keeper cycle that has no lane candidate left.

    Publishes a [telemetry_event] on the MASC Event_bus each time a unified
    keeper cycle ends without another lane candidate to try, with the reason
    it stopped. Direct [masc_keeper_msg] turns do not publish it.

    [Keeper_event_bridge] stores the event under [.masc/agent-core-events/]
    and relays it to dashboard subscribers.

    @since task-786 *)

val publish_cascade_resolution :
  keeper_name:string ->
  runtime_id:string ->
  reason:string ->
  error_kind:string option ->
  error_message:string option ->
  unit
(** Publishes a [telemetry_event] with payload
    [{ keeper_name, runtime_id, reason, error_kind, error_message,
       timestamp }]. *)
