(** The routes that look at something again and again and tell what changed
    ({!Signal_watch_laws.watch}). The first look tells nothing. A look that
    fails is reported once for each trouble, and what was seen before it stays.
    Each runs until it is cancelled or, for those that must not lose a change,
    until masc refuses one. *)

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
