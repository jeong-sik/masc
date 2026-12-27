(** In what drafts are the same and in what they differ, as their pictures show
    it. The engine measures, and what counts as the same is decided here. It is
    told in words, and never keeps a draft from anybody. *)

module Aspect = Design_studio_aspect
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Rounds = Design_studio_rounds

type t
(** Of every two of some drafts, each two at the widest frame that both were
    drawn at. *)

val of_drafts : Kit.t -> Designs.t -> (Drafts.t * Drawings.made) list -> ((t, string) result, Reply.refusal) result
(** The refusal: this call has waited for long enough, and the same call again
    goes on from there. The other [Error] is a clause with what stands in the
    way of comparing them at all. *)

val differ : t -> Aspect.t list
(** In what any two of them are not the same. *)

val common : t -> Rounds.common option
(** What is the same in every two. [None] when there are no two. *)

val told :
  Designs.t -> Decides.t -> t -> numbers:int list -> foundations:(int * Foundation.t) list -> string list
(** For the Keeper that put these numbers before a person: when some of them leave
    nothing to choose in what the person decides, or two of them something else
    besides that. A draft without a foundation is not among the [foundations]. *)

val beside : Kit.t -> Designs.t -> Drafts.t -> string list
(** Whether this draft stands on the skeleton of another one that somebody may
    choose instead of it. Nothing is drawn for that. *)
