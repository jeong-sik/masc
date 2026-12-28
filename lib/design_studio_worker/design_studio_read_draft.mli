(** One draft as a Keeper reads it. Nothing is drawn for it, except for the
    report and the outline, which are made of a drawing. *)

module Address = Design_studio_address
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools

val whole : Kit.t -> keeper:string -> Designs.t -> Drafts.t -> (Reply.answer, Reply.refusal) result
(** What there is already. The texts are cut where the answer ends, and each says
    how to read on. *)

val text : Kit.t -> keeper:string -> Kit.seen -> ?find:string -> Tools.what -> from:int -> (Reply.answer, Reply.refusal) result
(** One of its texts, from this byte on, or the places where it says these words. *)

val element : Kit.t -> Kit.seen -> which:Address.which -> Address.element -> from:int ->
  (Reply.answer, Reply.refusal) result
(** Its markup, and where it lies. *)
