type repository_id = string
[@@deriving yojson, show, eq]

(** The address of a repository, as git takes it. *)
module Git_url : sig
  type t = private string

  val of_string : string -> (t, string) result
  (** The text without the blanks around it. [Error] is the end of a sentence
      that starts with the name of the field: the text is blank, holds a NUL
      byte, or starts with [-], which git would read as an option. *)
end

(** A branch by its short name, without [refs/heads/] or a remote. *)
module Branch : sig
  type t = private string

  val of_string : string -> (t, string) result
  (** The rule of {!Git_url.of_string}. *)

  val equal : t -> t -> bool
end

(** A full Git commit name in the spelling of [%H]. The name alone
    establishes neither existence nor reachability in a repository. *)
module Commit_id : sig
  type t = private string

  val of_string : string -> t option
  val equal : t -> t -> bool
end

(** The seconds between two periodic syncs of a repository. *)
module Sync_interval : sig
  type t = private int

  val zero : t
  (** Every pass of the periodic sync. *)

  val default : t
  (** Five minutes, for a request that gives none. *)

  val of_int : int -> (t, string) result
  (** [Error], as {!Git_url.of_string} words it, below zero. *)
end

type repository_status =
  | Active
  | Paused
  | Cloning
  | Error of string
[@@deriving yojson, show, eq]

val status_wire_name : repository_status -> string
(** The word a client reads this status by. *)

val status_error_message : repository_status -> string option
(** The cause [Error] carries, which the word alone does not say. *)

type repository = {
  id : repository_id;
  name : string;
  url : Git_url.t;
  local_path : string;
  aliases : string list;
  default_branch : Branch.t option;
      (** The default branch of [origin], as the folder at [local_path] recorded
          it when it was last read. [None] where it says none. *)
  keepers : string list;
  status : repository_status;
  auto_sync : bool;
  sync_interval : Sync_interval.t;
  created_at : int64;
  updated_at : int64;
}
