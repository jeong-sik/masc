(** What a Keeper hears of a draft that it has made: what came of it, a picture,
    and what is broken. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer :
  Kit.t -> Designs.t -> Drafts.t -> is_kept:string -> see:string list -> remarks:string list -> Reply.answer
(** Draws it if that is still to be done. [is_kept] says whether this call made
    it or an earlier one, [see] names the frames whose picture is wanted, and
    [remarks] stand under the first lines. *)
