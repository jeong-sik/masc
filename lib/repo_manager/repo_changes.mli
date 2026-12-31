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
  | No_shared_commit of {
      default_branch : string;
      default_branch_commit : string;
      head : string;
      shallow : bool;
          (** The checkout holds only the last commits of a branch, so the one
              both hold may be missing from it. *)
    }
  | Forked_at of {
      default_branch : string;  (** [origin/main]. *)
      fork : string;  (** The commit both hold. *)
      head : string;
    }

val fork_args : default_branch -> string list
val fork_of_output : string -> (fork, string) result

val fetched_fork_args : default_branch:string -> head:string -> string list
(** The last commit [head] holds of those the default branch was at when it
    was fetched. It needs no commit in between, so it also answers for work
    begun in a shallow checkout. Git exits 1 where there is none.

    [head] may have left the default branch later, at a commit no fetch
    stopped at. What changed since then includes what the default branch
    changed up to there: {!also_in} takes out the files it still holds as they
    are in [head]. One it changed again stays, and the checkout does not hold
    what would tell. *)

val fetched_fork_of_output : string -> (string option, string) result

val committed_args : since:string -> head:string -> string list
(** Compares two commits, and reads no file's content. *)

val committed_of_output : string -> (change changed_path list, string) result

val also_in : 'other changed_path list -> 'change changed_path list -> 'change changed_path list
(** [also_in others rows] is the [rows] whose path is one of [others]. *)
