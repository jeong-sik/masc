(** What a Keeper hears of a draft that it has made: what came of it, a picture,
    and what is broken. *)

module Drafts = Design_studio_drafts
module Kit = Design_studio_kit
module Reply = Design_studio_reply

val answer :
  Kit.t -> keeper:string -> Design_studio_designs.t -> Drafts.t -> is_kept:string -> tell_habits:bool ->
  see:string list -> remarks:string list -> Reply.answer
(** Draws it if that is still to be done. [is_kept] says whether this call made
    it or an earlier one, [see] names the frames whose picture is wanted, and
    [remarks] stand under the first lines. [tell_habits] where the call decided
    what the draft looks like: what it has in common with others is told then. Told
    again after every change, it would not be read any more. *)
