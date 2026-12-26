(** What came of a draft, in words: its drawing, or why there is none, and what
    is otherwise than in the draft that it came from. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Foundation = Design_studio_foundation
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply

val origin : Drafts.t -> string list
(** Who made it, and out of what. *)

val state : Kit.t -> Designs.t -> Drafts.t -> string
(** How its promises stand, or why there is no drawing. *)

type t

val of_draft : Kit.t -> Kit.seen -> fetch:bool -> t
(** It is drawn now if it was not yet, as {!Drawings.make} has it. What is
    otherwise since the draft before is told of a draft, and not of a release. *)

val drawn : t -> (Protocol.drawn, Drawings.trouble) result

val of_a_flaw : Foundation.flaw -> string * string list
(** What is wrong with a foundation, as a clause, and the lines that it is in. *)

val not_drawn : string -> Drawings.trouble -> string * string list
(** Why the draft with this address has no drawing, as a clause, and lines with
    what else there is to say of it. *)

val undone : string -> so:string -> Drawings.trouble -> Reply.refusal
(** Of something that needs the drawing of the draft with this address: that it
    was not done, in the words of [so], and why. *)

val lacks : Protocol.drawn -> called:string -> told:string -> string list
(** That a drawing is not the last word, when it is not. The texts name it and
    say where to read what it lacks. *)

val short : t -> Reply.part list
(** The report, with the longest lists cut, and where all of it is. *)

val whole : t -> string
