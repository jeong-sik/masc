(** What came of a draft, in words: its drawing, or why there is none, and what
    is otherwise than in the draft that it came from. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Kit = Design_studio_kit
module Protocol = Design_studio_protocol
module Reply = Design_studio_reply

type t

val of_draft : Kit.t -> Designs.t -> Drafts.t -> fetch:bool -> until:unit Eio.Promise.t Lazy.t -> t
(** It is drawn now if it was not yet. Both as {!Drawings.make} has them. *)

val drawn : t -> (Protocol.drawn, Drawings.trouble) result

val not_drawn : string -> Drawings.trouble -> string * string list
(** Why the draft with this address has no drawing, as a clause, and lines with
    what else there is to say of it. *)

val lacks : Protocol.drawn -> called:string -> told:string -> string list
(** That a drawing is not the last word, when it is not. The texts name it and
    say where to read what it lacks. *)

val columns : string
(** How to read the picture of a whole page. *)

val short : t -> Reply.part list
(** The report, with the longest lists cut, and where all of it is. *)

val whole : t -> string
