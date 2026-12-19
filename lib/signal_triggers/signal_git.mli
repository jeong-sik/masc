(** A Git work tree's head, branch and tags as a [git_watch] watch reads
    them from git's output ([probe_git_repo] and [diff_git_state] of
    [watchers.py]). Each reader takes a command's exit code and its output
    as it came, read as the bridge read it
    ({!Signal_text.decode_text_mode}). Running git
    and polling stay with the caller. *)

type failure =
  | Not_a_work_tree  (** [rev-parse --is-inside-work-tree] did not answer [true]. *)
  | Head_failed of int  (** [rev-parse --verify -q HEAD] exited with neither 0 nor 1. *)
  | Branch_failed of int  (** [symbolic-ref --short -q HEAD] exited with neither 0 nor 1. *)
  | Tags_failed of int  (** [tag --list] exited with other than 0. *)

val check_work_tree : exit_code:int -> string -> (unit, failure) result
(** [git rev-parse --is-inside-work-tree]: exit 0 and [true] once
    stripped. *)

val head : exit_code:int -> string -> (string option, failure) result
(** [git rev-parse --verify -q HEAD]: the output stripped on exit 0,
    [None] on exit 1 (a branch with no commit yet). *)

val branch : exit_code:int -> string -> (string option, failure) result
(** [git symbolic-ref --short -q HEAD]: the output stripped on exit 0,
    [None] on exit 1 (a detached head). *)

type tags

val tags : exit_code:int -> string -> (tags, failure) result
(** [git tag --list]: each line stripped, empty ones left out. *)

type t = { head : string option; branch : string option; tags : tags }

type event = private
  | Branch_changed of { previous : string option; branch : string option; head : string option }
  | Commit_changed of { previous : string option; head : string option; branch : string option }
  | Tags_changed of { added : string list; removed : string list; branch : string option; head : string option }
      (** Each list sorted by code point and in full. *)

val diff : previous:t -> t -> event list
(** A changed branch, then a changed head, then tags added or removed,
    each with the branch and head now. *)

val signal : repo:string -> event -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [git_watch] signal, without [trigger_kind] and [observed_at]:
    [transport] ([git_watch]), [event] ([branch_changed],
    [commit_changed] or [tags_changed]), the event's fields as Python
    named them, then [repo], the work tree's directory name. A tag list
    holds its first 50; [added_count] and [removed_count] hold the
    lengths. *)
