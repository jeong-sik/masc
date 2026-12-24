(** The routes that look at something again and again and tell what changed
    ({!Signal_watch_laws.to_tell}). The first look tells nothing. A look that
    fails is reported once for each trouble, and what was seen before it stays.
    What masc does not take is told again after the next look
    ({!Signal_watch_laws.settle}), so masc catches up on where things stand and
    not on what came and went meanwhile. What masc refuses does not keep the rest
    waiting ({!Signal_watch_laws.in_turn}). What it left unanswered is sent again
    first, as the same signal, so masc hears it once, except with [slack_v1]
    and [stripe_v1], which carry no delivery id. This is kept in memory: a
    bridge that starts again begins with a first look. Each route runs until it
    is cancelled. *)

module Delivery = Signal_bridge_delivery

val bluetooth : Delivery.t -> string -> unit
val thunderbolt_usb : Delivery.t -> string -> unit
(** The devices whose name or id holds this text. *)

val files : Delivery.t -> string -> unit
(** The files of a folder, without those of its folders. *)

val presence : Delivery.t -> Signal_bridge_address.t option -> unit
(** The Wi-Fi network, and whether this address answers. *)

val git : Delivery.t -> string -> every:float -> unit
val http : Delivery.t -> Signal_bridge_web.url -> token:string option -> every:float -> unit
val processes : Delivery.t -> string -> every:float -> unit
val power : Delivery.t -> low:int -> every:float -> unit
