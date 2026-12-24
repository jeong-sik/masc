(** The routes that hold a connection open. When it ends they connect again,
    after the wait that {!Signal_flow_laws.retry} gives: one second, then twice
    as long each time, up to 15. Each runs until it is cancelled. *)

module Delivery = Signal_bridge_delivery

val mqtt : Delivery.t -> Signal_bridge_source.broker -> Signal_triggers.Mqtt.subscription -> unit
val sse : Delivery.t -> Signal_bridge_web.url -> token:string option -> unit
