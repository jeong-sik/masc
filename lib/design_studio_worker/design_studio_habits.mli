(** What a page has in common with others, such as a cream ground. That is no
    fault, and nobody sees it in one page alone. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol

val lines : Kit.t -> keeper:string -> Designs.t -> Drafts.t -> Protocol.drawn -> string list
(** With pages that models and people made, as the engine says it, and with the
    other designs here. Of each of them the newest draft counts that is drawn.
    Those are left out that this Keeper does not come into, since a number tells
    of them, too, and those with a foundation of the same name, since they are
    meant to look alike. *)
