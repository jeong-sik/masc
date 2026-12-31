(** What a checkout holds that its repository's default branch does not: the
    files not committed, and the files committed since the two parted.

    Each reading is the arguments of one read-only Git command and the reader
    of its output, for a caller that runs Git elsewhere (a Keeper's sandbox).
    Every path is relative to the checkout, NUL-framed by Git, so its bytes are
    the file's own. *)

type change =
  | Added
  | Modified
  | Deleted
  | Type_changed  (** A file became a link, or the other way round. *)

(** How a path differs from the last commit. *)
type uncommitted =
  | Tracked of change
  | New_file
      (** A file with no committed side: Git does not track it, or nothing is
          committed yet. [git diff HEAD] does not show it. *)
  | Unmerged
  | Nested_repository
      (** A folder that is a repository of its own. Git does not look inside. *)

type 'change changed_path = {
  path : string;
  change : 'change;
}

val uncommitted_args : string list
(** Lists each new file, not the new folder that holds it. *)

val uncommitted_of_output : string -> (uncommitted changed_path list, string) result
(** Reads what {!uncommitted_args} printed. A file taken out of the index and
    left in place is two rows of one path: [Tracked Deleted] and [New_file].
    A branch whose ref holds no commit name is an error, not one without a
    commit. *)

(** Which branch of [origin] is the default one. *)
type default_branch =
  | Recorded  (** The one the checkout records ([origin/HEAD]). *)
  | Named of Repo_manager_types.Branch.t

(** Where [HEAD] parted from the default branch of [origin], as last fetched. *)
type fork =
  | Fork_unknown
      (** The checkout does not record the default branch, or did not fetch
          the one named, or has no commit yet. *)
  | No_shared_commit of { default_branch : string }
  | Fork_not_fetched of { default_branch : string }
      (** The checkout is shallow, and the history it holds has no commit of
          both, or several and not which of them came last. *)
  | Forked_at of {
      default_branch : string;  (** [origin/main]. *)
      default_branch_commit : string;
      fork : string;  (** The commit both hold. *)
      head : string;
      shallow : bool;
          (** [fork] is the last commit both hold of the history that was
              fetched. {!history_cut_args} asks whether it is of the whole. *)
    }

val fork_args : default_branch -> string list
val fork_of_output : string -> (fork, string) result

val history_cut_args : default_branch_commit:string -> head:string -> string list
(** Asks a shallow checkout for a commit held by one of the two and not by
    both, whose parents were not fetched. With none, all that either has since
    the fork is there, and the fork is the one the whole history gives. With
    one, a later fork may lie behind it: Git reaches an older one the other way
    round a merge. *)

val history_cut_of_output : string -> bool

val committed_args : fork:string -> head:string -> string list
(** Compares two commits, and reads no file's content. *)

val committed_of_output : string -> (change changed_path list, string) result
