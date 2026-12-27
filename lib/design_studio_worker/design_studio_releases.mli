(** What went out: a draft under a version, and who had chosen the draft by
    then. A release stays as it is. {!Design_records_laws} says what a draft
    would be to those who use the last release, and so which number is next. The
    count goes on from the last version that was given out
    ({!Design_studio_names}), also when its release was never kept. *)

module Drafts = Design_studio_drafts
module Laws = Design_records_laws
module Names = Design_studio_names
module Pieces = Design_studio_pieces
module Rounds = Design_studio_rounds
module Store = Design_studio_store

type t = {
  design : string;
  version : Laws.version;
  draft : int;
  kind : Laws.release_kind;  (** What it was to those who used the one before. *)
  chosen : Rounds.choice option;
  note : string;
  tar : string;  (** The name of its files, as one of the kept bytes. *)
  bytes : int;  (** How many the tar has. *)
  who : string;
  at : float;
}

val kind_text : Laws.release_kind -> string

val address : t -> string

(** {1 The next one} *)

(** What the records say when a draft is to go out. *)
type standing = {
  chosen : Rounds.choice option;  (** Who has chosen the draft by now. *)
  out_as : t option;  (** It went out before, and nobody has chosen it since. *)
  last : (t * Drafts.t) option;  (** The last release, and the draft that it was made of. *)
  given_out : Laws.version option;
}

val standing : Store.db -> Names.t -> Drafts.t -> (standing, string) result

type plan = {
  standing : standing;
  version : Laws.version;
  kind : Laws.release_kind;
  since : (t * Pieces.difference) option;  (** The last release, and what is otherwise now. *)
}

type next =
  | There_already of t  (** The draft itself, or another one that is the same. *)
  | Goes_out of plan

val next : standing -> was:(t * Pieces.t) option -> now:Pieces.t -> (next, string) result
(** What a draft with the pieces [now] would go out as. [was]: the last release
    with its own. *)

val round_of : Rounds.choice option -> int option
(** The round in which somebody chose a draft. *)

val keep :
  Store.t -> Names.t -> Drafts.t -> plan -> tar:string -> bytes:int -> note:string -> who:string -> now:float ->
  (t option, string) result
(** Once the tar is among the kept bytes. [None], and nothing is kept: something
    was released or chosen since the plan was made, and the tar has a number or a
    choice that is no longer right.

    The version is given out before the release is kept, because a version must
    never mean two things. When keeping it fails after that, there is no release,
    and its version is used up: what the same draft would go out as next has the
    version after it. *)

(** {1 Reading them} *)

val of_design : Store.db -> string -> (t list, string) result
(** The newest first. *)

val newest : Store.db -> most:int -> (t list, string) result
(** Of all designs, the newest first. *)

val newest_of_each : Store.db -> (t list, string) result
(** The last one of each design. The newest first. *)

val has_tar : Store.db -> string -> (bool, string) result
(** Whether the kept bytes with this name are the files of a release. *)
