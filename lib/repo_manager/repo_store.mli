open Repo_manager_types

val install_written_observer : (base_path:string -> unit) -> unit
(** Install the process-wide observer every catalog write calls after it
    attempts to write [.masc/config/repositories.toml] (RFC-0480 §3.4). A
    write that reports an error may already have replaced the file, so the
    attempt is reported however it ends. The observer runs under the catalog
    file lock: it must not yield and must not raise. *)

type unreadable_row = private
  { row_id : repository_id
  ; row : Otoml.t  (** As the file holds it. *)
  ; reason : string
      (** Why it is no repository, with the names of the file, the row and the
          field. *)
  }

type catalog =
  { repositories : repository list
  ; unreadable : unreadable_row list
  }
(** The rows of [.masc/config/repositories.toml]. A row that cannot be read
    stands beside the others and does not take them away. {!remove} takes it
    out of the file; every other change writes it back as it was. *)

val empty : catalog

val load_all : base_path:string -> (catalog, string) result
(** [load_all ~base_path] reads [.masc/config/repositories.toml]. Returns
    [Ok empty] if the file does not exist, and [Error _] if it cannot be read
    or is no TOML table of repositories. The file is read on every call. Bytes
    other than the last ones read or written are decoded on the worker pool,
    and the call waits for that. *)

val all_read : catalog -> (unit, string) result
(** [Error] with the reasons when a row could not be read. A reader that is
    about to say that an address or a folder belongs to no registered
    repository asks this first: the row that was not read may be the one. *)

val save_all : base_path:string -> repository list -> (unit, string) result
(** [save_all ~base_path repos] writes [repos] to
    [.masc/config/repositories.toml], replacing any previous content. *)

val find : base_path:string -> repository_id -> (repository, string) result
(** [find ~base_path id] returns the repository with the given [id]. The error
    says that there is none, or why its row could not be read. *)

val validate_local_path : base_path:string -> string -> (unit, string) result
(** Whether a repository may be registered at this [local_path]. {!add} asks
    it, the updates ask it of a path that changes, and {!git_folder} asks it of
    a stored row. A blank path is refused, and so is a Keeper's folder: git
    runs in a registered folder on this host, and starts programs that the
    files there name ({!Repo_git}). *)

val add : base_path:string -> repository -> (repository, string) result
(** [add ~base_path repo] adds [repo] to the store. If a repository with the
    same [id] already exists, returns an error. [default_branch] is read from
    the folder at [local_path], like the times it is not taken from [repo]. *)

val remove : base_path:string -> repository_id -> (unit, string) result
(** [remove ~base_path id] removes the repository with the given [id], also
    when its row cannot be read. *)

val update_status :
  base_path:string -> repository_id -> repository_status -> (unit, string) result
(** [update_status ~base_path id status] updates the status of the repository
    with the given [id]. *)

val start_sync_if :
  base_path:string ->
  repository_id ->
  (repository -> bool) ->
  (repository option, string) result
(** [start_sync_if ~base_path id due] stores [Cloning] when [due] holds for the
    row as it is stored now, and returns that row. [None] when it does not hold
    or the repository is gone; nothing is written then. *)

val end_sync :
  base_path:string -> repository_id -> repository_status -> (unit, string) result
(** [end_sync ~base_path id status] stores how a sync ended, in place of a
    status that only a sync writes: the [Cloning] of its start, or the [Error]
    of one that ran beside it. An [Active] or [Paused] was set during the sync,
    such as by an operator, and stays. *)

val update :
  base_path:string -> repository_id -> repository -> (repository, string) result
(** [update ~base_path id repo] replaces the repository with the given [id]
    with [repo] and forces [repo.id = id]. Preserves the original [created_at]
    and stamps a fresh [updated_at]. [default_branch] stays as it is stored;
    with another [local_path] it is read from that folder.
    Returns the persisted repository record. *)

val update_if_current :
  base_path:string ->
  repository_id ->
  matches:(repository -> bool) ->
  repository ->
  (repository option, string) result
(** Match the existing row under the write lock, preserving its status.
    Absence or a mismatch returns [Ok None] without writing. *)

val record_default_branches :
  base_path:string -> (repository * Branch.t option) list -> (unit, string) result
(** Stores what the folder of each repository said of its default branch. A row
    that is gone, or has another folder by now, is passed over. Nothing is
    written when every row has it already. *)

val refresh_default_branches : base_path:string -> (unit, string) result
(** Reads the default branch from the folder of every repository and records
    it. A folder that is gone or holds no checkout, or in which git must not
    work ({!git_folder}), says none. Where git failed, the reason is logged and the row stays. *)

val default_branch_at : catalog -> string -> Branch.t option
(** [default_branch_at catalog url] is the default branch of the repository at
    [url], as the checkouts registered at that address say it. A checkout that
    says none is passed over. [None] when no checkout says, or two differ.
    Apply it to [catalog] once for many addresses. *)

val list_branches :
  base_path:string -> repository_id -> (string list, string) result
(** [list_branches ~base_path id] lists branch names for the repository.
    This delegates to the git layer and will be wired once {!Repo_git} is
    available. *)

val local_path : base_path:string -> repository -> string
(** [local_path ~base_path repo] returns the absolute path to the repository's
    local checkout. If [repo.local_path] is already absolute, it is returned
    as-is; otherwise it is resolved relative to [base_path]. It is for showing
    the path and for telling checkouts apart; git works in {!git_folder}. *)

val git_folder : base_path:string -> repository -> (string, string) result
(** The folder that {!local_path} leads to, its links followed, for git to work
    in; or why git must not ({!validate_local_path}). A stored row can name a
    Keeper's folder: one edited by hand, or registered before that was
    refused. *)

val discover_repositories : base_path:string -> (repository list, string) result
(** [discover_repositories ~base_path] scans [base_path] for git repositories
    (directories containing [.git] up to depth 4) and returns a list of
    candidate {!repository} records inferred from their [origin] remote URL.
    Discovery walks the filesystem directly and resolves remotes through the
    repository git runner, avoiding shell [find] fan-out.

    Directories under [.masc/] and repositories already registered in
    [repositories.toml] are excluded, so the scan does not start while a row of
    that file cannot be read. This function is read-only and is
    intended for Phase 1 onboarding where the operator confirms discovered
    repositories before adding them to the store. *)

module For_testing : sig
  val discover_repositories_with_budget :
    origin_budget_sec:float ->
    base_path:string ->
    (repository list, string) result

  val discover_repositories_with_budget_after_scan :
    before_origin_inspection:(unit -> unit) ->
    origin_budget_sec:float ->
    base_path:string ->
    (repository list, string) result

  val discovery_skip_log_line :
    abs_repo_dir:string -> detail:string -> string
end

val register_discovered : base_path:string -> (repository list, string) result
(** [register_discovered ~base_path] scans [base_path] for git repositories
    using {!discover_repositories} and automatically persists each candidate.
    Repositories that already exist (same [id]) may be skipped; store failures
    are returned to the caller as [Error _]. On success, returns the list of
    newly registered repositories.

    This is the operator-facing bulk registration path used by the repository
    discovery HTTP API. *)
