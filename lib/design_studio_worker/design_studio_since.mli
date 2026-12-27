(** What is otherwise in a draft than in the one that it was made from. The
    engine says what differs between their drawings, and {!Design_studio_judge}
    what of that somebody asked for. Nothing of it is kept. *)

module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Judge = Design_studio_judge
module Kit = Design_studio_kit

(** Why nobody can tell. *)
type trouble =
  | Unread  (** The records cannot be read. *)
  | Gone  (** They do not have the draft before, or what was done to it. *)
  | Other_frames  (** The two were not drawn at one size in common. *)
  | Unanswered of Engine.trouble

val edit : Kit.t -> Drafts.t -> parent:int -> (Drafts.t * Drafts.change, trouble) result
(** The draft before, and what was done to it. *)

val told :
  Kit.t -> Drafts.change -> before:Drawings.made -> after:Drawings.made -> (Judge.since, trouble) result
(** Of the drawings of both, as {!Drawings.pair} gives them. Only the engine that
    made them is asked. *)
