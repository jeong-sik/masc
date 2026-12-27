(** What lies at the places of a picture where somebody left words. The engine
    says it, and it is written down beside the words. Where it is missing,
    because there was no engine or it was too slow, it is asked for again. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Pins = Design_studio_pins
module Protocol = Design_studio_protocol

val render : Protocol.shown -> string
(** Identity of the frame picture and its matching measurements. *)

val picture : Kit.t -> Designs.t -> Drafts.t -> string -> Protocol.shown option
(** The picture at this frame, when the draft is drawn. *)

val of_one : Kit.t -> Designs.t -> Pins.t -> Pins.t
(** The same pin, with what lies there if that is known within a second. After
    that the engine is still waited for, and what it says is written down. *)

val of_all : Kit.t -> Designs.t -> Pins.t list -> Pins.t list
(** All of them within the same second. *)
