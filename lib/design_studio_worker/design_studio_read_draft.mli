(** One draft as a Keeper reads it. Nothing is drawn for it, except for the
    report and the outline, which are made of a drawing. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val whole : Kit.t -> keeper:string -> Designs.t -> Drafts.t -> (Reply.answer, Reply.refusal) result
(** What there is already. The texts are cut where the answer ends, and each says
    how to read on. *)

val text : Kit.t -> Designs.t -> Drafts.t -> Tools.what -> from:int -> (Reply.answer, Reply.refusal) result
(** One of its texts, from this byte on. *)

val element : Kit.t -> Designs.t -> Drafts.t -> string -> from:int -> (Reply.answer, Reply.refusal) result
(** The markup of the element with this mark, and where it lies. *)
