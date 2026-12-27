(** Where a cited record lives, one shape per source kind. The material
    writes each pin with {!to_text} and the log reads it back with
    {!parse}, so a pin has one spelling: [to_text] of a parsed pin is the
    text it was parsed from. *)

module Kind : sig
  type t = Board_post | Board_comment | Repo_file | Commit | Wiki_page | Pr | Pr_comment | Artifact | Task | Goal | World_fact

  val all : t list
  val to_string : t -> string
  (** [board_post], [board_comment], [repo_file], [commit], [wiki_page],
      [pr], [pr_comment], [artifact], [task], [goal], [world_fact]: the [kind] a log
      line and the material carry. *)

  val of_string : string -> t option
end

type t = private
  | Board_post of { post_id : string }  (** [p-<hex>] *)
  | Board_comment of { post_id : string; comment_id : string }  (** [p-<hex>/c-<hex>] *)
  | Repo_file of { commit : string; path : string }  (** [<commit>:<path>] *)
  | Commit of { commit : string }  (** 40 or 64 lowercase hex digits *)
  | Wiki_page of { name : string; revision : int }  (** [<name>@<revision>] *)
  | Artifact of { id : string; revision : int }  (** [<published artifact id>@<revision>] *)
  | Task of { id : string; digest : string }  (** [<id>@<snapshot sha256>] *)
  | Goal of { id : string; digest : string }  (** [<id>@<snapshot sha256>] *)
  | World_fact of { id : string; digest : string }  (** [<id>@<snapshot sha256>] *)
  | Pr of { number : int; merge_commit : string }  (** [<number>@<commit>] *)
  | Pr_review of { number : int; review_id : int }  (** [<number>/r<id>], kind [pr_comment] *)
  | Pr_comment of { number : int; comment_id : int }  (** [<number>/c<id>], kind [pr_comment] *)

val kind : t -> Kind.t
val to_text : t -> string

val parse : Kind.t -> string -> (t, [> Addon_records_errors.log_error ]) result
(** The pin [text] names for a source of [kind], read strictly; a text of
    another shape is refused as ["'<text>' is not a <kind> pin"]. A Board
    id is its prefix and then lowercase hex. A commit is a full SHA-1 or
    SHA-256 id in lowercase hex. A repository path is not empty, does not
    start with [/] and has no [..] segment. A wiki page name is lowercase
    a-z, digits and [-], with no [-] at either end. Numbers are ASCII
    digits with no leading zero, at least 1 and within 63 bits; Python
    also took other Unicode digits and any size. *)

val parse_named : string -> string -> (t, [> Addon_records_errors.log_error ]) result
(** {!parse} with the kind as the log spells it. An unknown kind is
    refused as ["source.kind <kind> is not a kind this package cites"]. *)
