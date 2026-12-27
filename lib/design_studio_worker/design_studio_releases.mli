(** What went out: a draft under a version, who had chosen the draft by then,
    and what it is printed for. A release stays as it is. {!Design_records_laws} says what a draft
    would be to those who use the last release, and so which number is next. The
    count goes on from the last version that was given out
    ({!Design_studio_names}), also when its release was never kept. *)

module Bytes = Design_studio_bytes
module Drafts = Design_studio_drafts
module Laws = Design_records_laws
module Names = Design_studio_names
module Pieces = Design_studio_pieces
module Protocol = Design_studio_protocol
module Rounds = Design_studio_rounds
module Store = Design_studio_store

type t = {
  design : string;
  version : Laws.version;
  draft : int;
  kind : Laws.release_kind;  (** What it was to those who used the one before. *)
  chosen : Rounds.choice option;
  print : Protocol.print option;  (** What somebody wanted it printed for. *)
  note : string;
  tar : string;  (** The name of its files, as one of the kept bytes. *)
  bytes : int;  (** How many the tar has. *)
  who : string;
  at : float;
}

val kind_text : Laws.release_kind -> string

val address : t -> string

(** {1 The next one} *)

type plan = {
  version : Laws.version;
  kind : Laws.release_kind;
  chosen : Rounds.choice option;
  print : Protocol.print option;
  since : (t * Pieces.difference) option;  (** The last release, and what is otherwise now. *)
}

type next =
  | There_already of t
      (** The draft went out before, for this print or for any if none is asked
          for, and nobody has chosen it since. Or the last release says the same. *)
  | Goes_out of plan

val next : Store.db -> Names.t -> Bytes.t -> Drafts.t -> print:Protocol.print option -> (next, string) result
(** What this draft would go out as. *)

val keep :
  Store.t -> Names.t -> Bytes.t -> Drafts.t -> plan -> tar:string -> bytes:int -> note:string -> who:string ->
  now:float -> (t option, string) result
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
