(** New drafts. All that a draft says is on the disk before anything is drawn,
    and the same call by the same Keeper makes one draft however often it comes.
    A refusal has kept nothing. *)

module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Foundation = Design_studio_foundation
module Imports = Design_studio_imports
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

type 'a sent := 'a * (string * Yojson.Safe.t) list
(** With the arguments by which the call is known. *)

val draw : Kit.t -> keeper:string -> Tools.draw sent -> (Reply.answer, Reply.refusal) result
val edit : Kit.t -> keeper:string -> Tools.edit sent -> (Reply.answer, Reply.refusal) result

(** {1 What another way to make one needs} *)

val call : who:string -> string -> (string * Yojson.Safe.t) list -> string list -> Drafts.call
(** Known by the name of its tool, by what was sent and by the bytes that this
    points at. *)

(** The design that a draft is for. *)
type whose =
  | There of Designs.t
  | New of { name : string; brief : string; owner : string option }

val whose : Kit.t -> keeper:string -> string -> string option -> (whose, Reply.refusal) result
(** The one with this name when the Keeper comes into it, or a new one with this
    brief. *)

val lang_of : whose -> string
val brief_stays : whose -> string option -> string list
(** What to say to a brief for a design that has another one. *)

type kept = private {
  design : Designs.t;
  n : int;
  is_kept : string;  (** Whether this call made it or an earlier one. *)
  see : string list;
  remarks : string list;
}

val once :
  Kit.t -> Drafts.call -> whose -> see:string list option -> (unit -> (kept, Reply.refusal) result) ->
  (kept, Reply.refusal) result
(** What this call made when it came before, or else what it makes now. *)

type base
(** The draft that a page goes on from. *)

(** A page as a whole. What is [None] is as in [base], as in the design, or as
    usual, whichever there is. *)
type page = {
  base : base option;
  sheet : string option;
  foundation : (Foundation.t * string option) option;  (** With the draft whose whole one it is. *)
  parts : (string * string) list option;
  pictures : Words.picture list option;
  fonts : Words.font list option;
  frames : string list option;
  lang : string option;
  note : string;
  see : string list option;
  read_off : Imports.t option;  (** When it was made elsewhere. *)
}

val draw_anew : Kit.t -> Drafts.call -> whose -> remarks:string list -> page -> (kept, Reply.refusal) result
val found : Kit.t -> Designs.t -> int -> (Drafts.t, Reply.refusal) result

val receipt : Kit.t -> kept -> Reply.answer
(** For the Keeper that made it. This draws the draft. *)
