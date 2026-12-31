open Repo_manager_types

type advance_outcome =
  | Advanced of { onto : Branch.t; behind : int }
      (** Working tree fast-forwarded onto [origin/<onto>], the default branch;
          [behind] is the commit count covered by the move. *)
  | Already_current
      (** HEAD already contains [origin/<default_branch>]. *)
  | Skipped_dirty of { staged : int; unstaged : int; conflicted : int }
      (** Tracked local modifications present — the move was skipped to
          preserve them. *)
  | Skipped_not_on_default_branch of { default : Branch.t; current : string }
      (** The clone has a non-default branch (or detached HEAD, reported as
          ["HEAD"]) checked out — the move was skipped. *)
  | Fast_forward_refused of { behind : int; reason : string }
      (** [git merge --ff-only] declined the move (divergent history or an
          untracked file would be overwritten); the tree is unchanged. *)
  | Advance_inspect_failed of { reason : string }
      (** A read-only git inspection (rev-list / rev-parse / status) failed, or
          the checkout records no default branch of [origin]; the tree is
          unchanged. *)

val advance_outcome_label : advance_outcome -> string
(** Stable wire/log label for each [advance_outcome] constructor. *)

val sync_repository :
  base_path:string -> repository -> (advance_outcome, string) result
(** [sync_repository ~base_path repo] fetches the repository, records the
    default branch its checkout names after that, then advances the checked-out
    default branch to that of [origin] (work-preserving; see
    {!advance_outcome}). Status becomes [Active] on
    fetch success and [Error msg] on fetch/clone failure, unless it was
    changed during the sync ({!Repo_store.end_sync}), and [Error msg] where git
    must not work in the folder ({!Repo_store.git_folder}). Advance-stage
    skips and refusals are typed outcomes, not errors, because the refs are
    current after a successful fetch. *)

val should_sync : repository -> syncing:bool -> now:int64 -> bool
(** Whether a periodic pass syncs [repo]: [repo.auto_sync] is enabled, it is
    not [Paused], [syncing] is [false] (this process is not syncing it), and
    [repo.sync_interval] seconds have passed since [repo.updated_at]. A
    [Cloning] that is not [syncing] was left by a sync that stored no end; it
    is due at once. *)

val sync_all :
  base_path:string ->
  now:int64 ->
  ((repository * (advance_outcome, string) result) list, string) result
(** [sync_all ~base_path ~now] loads the repositories whose row can be read,
    syncs each one that {!should_sync} when its turn comes, and returns those
    with how their sync ended. A row that cannot be read is logged. [Error]
    is a catalog that could not be read as a whole. *)
