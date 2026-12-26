(** Turns what the SSE hub delivers into messages and publishes them on the bus. *)

open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

val stream_spec_of_id : Subscriptions.stream_id -> Sse_hub.Stream_spec.t
val stream_id_of_kind : Sse_hub.Stream_spec.kind -> Subscriptions.stream_id

type hub_delivery = Hub_snapshot of Executor_bus.bus_key | Hub_event | Hub_receipt

val decode_hub_event_msgs :
  epoch:Epoch.t ->
  observed_at:Clock.Mono.t ->
  Sse_hub.hub_event ->
  (hub_delivery * Msg.t) list
(** Pure projection from a {!Sse_hub.hub_event} into zero or more bus items.
    What nothing says again is a retained receipt: a workspace mismatch, which
    triggers a re-handshake, an observer handshake and a fleet event. The state
    of the fleet's stream is one too, in its order among those events. A
    [/api/v1/dashboard/logs/stream] frame ([{"reset": ..., "entries": [...]}])
    becomes one [Sse_log_frame]. A view-stream frame that cannot be applied
    becomes an undecodable observer delivery. *)

val publish_hub_messages : Executor_bus.bus -> (hub_delivery * Msg.t) list -> unit

val publish_hub_event : worker:Masc_tui_net.Worker_pool.t -> bus:(Executor_bus.bus_key, Masc_tui_store.Msg.t, Masc_tui_store.Msg.t) Masc_tui_net.Ui_bus.t -> epoch:Masc_tui_core.Epoch.t -> Masc_tui_net.Sse_hub.hub_event -> unit
