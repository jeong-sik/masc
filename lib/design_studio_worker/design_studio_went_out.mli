(** What went out, as a Keeper reads it. All of it is open to every Keeper. *)

module Carried = Design_studio_carried
module Designs = Design_studio_designs
module Kit = Design_studio_kit
module Releases = Design_studio_releases
module Reply = Design_studio_reply

val newest : Kit.t -> (string list, Reply.refusal) result
(** The newest release of each design, a line each. Of a long list, where the
    rest is. *)

val of_a_design : Designs.t -> Releases.t list -> string list
(** The same of its releases. *)

val everywhere : Kit.t -> from:int -> (Reply.answer, Reply.refusal) result
val of_design : Kit.t -> Designs.t -> from:int -> (Reply.answer, Reply.refusal) result
(** All of them. *)

val of_release : Kit.t -> Releases.t -> (Reply.answer, Reply.refusal) result
(** Its story, what did not come along, and what its files are. *)

val carried : Kit.t -> Releases.t -> (string * Carried.t, Reply.refusal) result
(** Its tar, and what is in it. *)

val handed_over : Releases.t -> string * Carried.t -> string list -> Reply.answer
(** The same as {!of_release} under these lines, with the tar beside it unless
    it is too large for a Keeper. *)

val file : Kit.t -> Releases.t -> string -> from:int -> (Reply.answer, Reply.refusal) result
(** One of its files, or the tar with all of them. A text is shown. Anything
    else comes as a file, and so does a text that is longer than an answer. *)
