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

val text : Kit.t -> Kit.seen -> ?find:string -> Tools.what -> from:int -> (Reply.answer, Reply.refusal) result
(** One of its texts, from this byte on, or the places where it says these words. *)

val page : Kit.t -> Kit.seen -> string -> (Reply.answer, Reply.refusal) result
(** One page of several: its markup, and how it lies in its pictures. *)

val text_of_page :
  Kit.t -> Kit.seen -> string -> ?find:string -> Tools.what -> from:int -> (Reply.answer, Reply.refusal) result
(** Its markup or its outline, from this byte on, or the places where it says
    these words. Every other text belongs to the draft or the design, and is read
    as such. *)

val element : Kit.t -> Kit.seen -> Address.element -> from:int -> (Reply.answer, Reply.refusal) result
(** Its markup, and where it lies. *)
