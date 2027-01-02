module Http = Http_server_eio

val add_routes : Http.Router.t -> Http.Router.t

(** Where a Keeper's tree is: a host directory the sandbox mounts (Docker),
    or the Keeper's endpoint (microVM, remote_ssh), named by the host
    spelling of its playground, which holds none of the tree (#57136). *)
type keeper_tree =
  | Host_tree of string
  | Sandbox_tree of string

(** How a request's workspace was resolved. [`Sandbox name] is a Keeper
    whose tree is in its sandbox: the children, file, files, search,
    branches, worktrees, log, blame and diff routes read it there, git status
    answers as for a playground (404), and a save is refused.
    [`RepositoryMissing id] is a registered repository with no folder to open:
    it is not on disk, or {!Repo_store.git_folder} refuses it.
    [`KeeperUnknown name] is a name no Keeper has, or a Keeper the caller may
    not open: one answer for both, so it does not say which. *)
type source =
  [ `Project
  | `Repository of string
  | `RepositoryMissing of string
  | `RepositoryUnknown of string
  | `Playground of string
  | `PlaygroundMissing of string
  | `KeeperUnknown of string
  | `Sandbox of string ]

val resolve_workspace_base :
  state:Mcp_server.server_state ->
  uri:Uri.t ->
  string * source
(** The absolute workspace tree a request's relative paths hang off, from
    the [?repo_id=] / [?keeper=] query params, plus the source tag naming how
    it was resolved.

    A Keeper's tree opens to the caller the gate bound to this fiber
    ({!Server_auth_context.current}) when {!Keeper_access.check} lets that
    caller do [Sandbox_or_stop] to the Keeper; a PAT needs
    [Manage_own_keeper] for it too. The caller is judged before the Keeper's
    metadata is read. A refused caller, and a request with no bound caller,
    get [`KeeperUnknown].

    This is the anchor for every repo-relative path the dashboard sends.
    Missing/unknown scoped sources retain the project base; the routes reject
    those source tags before resolving or reading a file, rather than serving a
    same-named project file. *)

(** Pure dispatch logic for the [?keeper=<name>] query param. Exposed
    for unit testing — production code goes through {!add_routes}. *)
val classify_keeper_query :
  project_base:string ->
  lookup_keeper_tree:(string -> keeper_tree option) ->
  exists_dir:(string -> bool) ->
  string option ->
  string * [ `Project
           | `Playground of string
           | `PlaygroundMissing of string
           | `KeeperUnknown of string
           | `Sandbox of string ]

(** Pure dispatch logic for repository-aware workspace queries.
    [repo_param] takes precedence over [keeper_param], matching the
    dashboard repository picker. *)
val classify_workspace_query :
  project_base:string ->
  lookup_repository:(string -> (string, string) result option) ->
  lookup_keeper_tree:(string -> keeper_tree option) ->
  exists_dir:(string -> bool) ->
  repo_param:string option ->
  keeper_param:string option ->
  string * source

(** Encode the workspace source tag as the [X-Workspace-Source] header
    so the frontend can render hints (e.g. "Playground 없음 — 프로젝트로
    fallback") without parsing the JSON body. Exposed for unit
    testing. *)

val source_header : source -> (string * string) list

(** [rel_under base safe] returns the path of [safe] relative to [base],
    handling [base = "/"], trailing slashes, and the [safe = base] case
    (returns [""]). Caller must have already enforced the prefix
    invariant via the workspace-file resolver. Exposed for unit testing. *)
val rel_under : string -> string -> string

(** [component_is_confidential name] is [true] when a single path
    component [name] names a secret or agent-internal store that must not
    be served by the file read routes nor listed in the file tree
    ([.git], [.masc]*, [.env]*, [*.env], [.ssh], any name containing
    "credentials"). Delegates to {!Workspace_confidential_path.component_is_confidential},
    shared by the workspace-file resolver, {!host_level}, and {!Global_search}.
    Exposed for unit testing. *)
val component_is_confidential : string -> bool

type path_rejection =
  | Path_traversal
      (** [..]/[.] component or a lexical prefix escape. *)
  | Confidential_component of string
      (** A path component matched {!component_is_confidential}. *)
  | Symlink_escape
      (** A symlink whose real target resolves outside the base. *)

type workspace_file_read_error =
  | File_not_found
  | File_not_regular
  | File_changed_during_open
  | File_too_large of int
  | File_read_failed of string
(** Typed result from the workspace file endpoint's validated read path.
    [File_changed_during_open] means the lstat/open/fstat identity check
    did not match, so the route rejects the path without reading it. *)

type workspace_file_save_error =
  | Save_invalid_path
  | Save_conflict
  | Save_too_large
  | Save_read_failed of workspace_file_read_error
  | Save_write_failed of Fs_compat.capability_write_error
  | Save_recovery_unavailable of Keeper_publication_recovery_availability.unavailable
  | Save_recovery_release_failed of {
      save_result : (Agent_core_sha256.t, workspace_file_save_error) result;
      release_failure : Fs_compat.Publication_recovery.lane_release_failure;
    }
  | Save_io_failed of { publication_may_have_started : bool; detail : string }
(** Existing-file optimistic writes compare the revision under a shared
    resolved-path lock. Non-cooperating external writers must own their own
    exclusion; this is not a filesystem transaction against arbitrary writers.
    Revision comparison and publication use the same pinned root and parent
    capabilities. Publication uses the process recovery registry; its typed
    outcome retains uncertainty and simultaneous lane-release failure. *)

type workspace_file_catalog = {
  catalog_root : string;
  catalog_paths : string list;
}
(** Checkout root and exact file paths, both relative to the selected workspace.
    Paths obey the same confidentiality and symlink policy as file reads. *)

(** The checkout that owns a directory and its local branches. [branches_root]
    is relative to the selected workspace. *)
type workspace_branches = {
  branches_root : string;
  branches_list : Repo_git.branch_list;
}

type workspace_branches_error =
  | Branches_invalid_path
  | Branches_directory_unavailable
  | Branches_repository_unavailable
  | Branches_failed of string

(** The checkout that owns a directory and the worktrees of its repository.
    [worktrees_root] is relative to the selected workspace. *)
type workspace_worktrees = {
  worktrees_root : string;
  worktrees_list : Repo_git.worktree_list;
}

type workspace_worktrees_error =
  | Worktrees_invalid_path
  | Worktrees_directory_unavailable
  | Worktrees_repository_unavailable
  | Worktrees_failed of string

type workspace_file_catalog_error =
  | Catalog_invalid_path
  | Catalog_directory_unavailable
  | Catalog_repository_unavailable
  | Catalog_scan_failed of string

(** One matching line of a content search. [sm_path] is relative to the
    workspace base, the address [/api/v1/workspace/file] takes. [sm_text] is
    valid UTF-8 cut to at most 300 bytes at a character boundary. *)
type workspace_search_match = {
  sm_path : string;
  sm_line : int;  (** 1-based. *)
  sm_text : string;
}

type workspace_search = {
  search_root : string;
  search_matches : workspace_search_match list;  (** At most 200. *)
  search_truncated : bool;
      (** More readable matches may exist: past the 200 returned, or a file
          that reached git's per-file cap of 20 rows. *)
}

type workspace_search_error =
  | Search_invalid_query
  | Search_invalid_path
  | Search_directory_unavailable
  | Search_repository_unavailable
  | Search_failed of string

(** [tree_node_limit_of_query value] applies the children route's
    [limit] query parameter defaulting and [1, max_tree_node_limit] clamp.
    A missing value is the route default, and one that is not an integer an
    [Error] that names [limit]. Exposed for unit testing. *)
val tree_node_limit_of_query : string option -> (int, string) result

(** The largest [limit] the children route honours; a larger request is
    clamped to it. The TUI asks for exactly this many and treats a full
    page as "more not listed". *)
val max_tree_node_limit : int

(** One level of the host directory [dir], under the workspace tree [base], as
    the children route answers it: at most [max_nodes] nodes at [depth],
    directories first, without the names the tree never shows. A symlink is
    listed and cannot be expanded. Exposed for regression testing. *)
val host_level :
  base:string -> depth:int -> max_nodes:int -> string -> Yojson.Safe.t list

(** [valid_git_ref s] is [true] iff [s] is a non-empty, ≤256-char string
    drawn from the conservative ref/SHA charset, not starting with ["-"] and
    without [".."]. Used to refuse query-string values that could be parsed as
    git options (e.g. [?base_ref=-L1,9999]) or that name a range. Exposed for
    unit testing. *)
val valid_git_ref : string -> bool

module For_testing : sig
  (** White-box helpers for route-level regression tests. Not part of the
      stable/public workspace API. *)

  val sanitize_log_value : ?max_bytes:int -> string -> string

  val observe_workspace_route_failure :
    ?warn_on_failure:bool -> site:string -> path:string -> exn -> unit

  val repository_owning : base:string -> path:string -> string option
  (** The repository that owns [path], searched upward from the file and
      stopped at [base].

      git does not stop. Asked about a file under a playground that keeps its
      clones in [repos/<id>/], it finds no repository at the playground root,
      walks past it, and answers from whichever repository encloses MASC's own
      checkout -- where the path does not exist, so it prints nothing and a
      modified file reads as unchanged (#30322).

      [base] is the far edge because it is where the caller's authority ends:
      the query named a keeper or a repository, and an answer from outside
      that is not an answer to the question asked. *)

  val workspace_branches :
    base:string ->
    path:string ->
    (workspace_branches, workspace_branches_error) result
  (** Local branches of the checkout containing directory [path], stopping at
      [base], newest tip first and at most 200. *)

  val workspace_branches_json : workspace_branches -> Yojson.Safe.t
  (** The [GET /api/v1/git/branches] body: [{root; branches; truncated}]. *)

  val workspace_worktrees :
    base:string ->
    path:string ->
    (workspace_worktrees, workspace_worktrees_error) result
  (** Worktrees of the repository whose checkout contains directory [path],
      stopping at [base], in git's order with the main worktree first and at
      most 500. Each entry keeps only its directory's last name. *)

  val workspace_worktrees_json : workspace_worktrees -> Yojson.Safe.t
  (** The [GET /api/v1/git/worktrees] body: [{root; worktrees; truncated}]. A
      worktree row is [{name; main; head; state; branch; locked; prunable}]
      where [state] is ["branch"], ["detached"] or ["bare"], and [head] and
      [branch] are [null] when absent. *)

  val workspace_search :
    base:string ->
    path:string ->
    query:string ->
    ignore_case:bool ->
    (workspace_search, workspace_search_error) result
  (** Fixed-string search of the checkout containing directory [path],
      stopping at [base]. Only files the file reader would serve are
      reported, including its size limit; a [query] with a line break or control character, outside 2
      to 200 bytes, or not valid UTF-8 is [Search_invalid_query]. *)

  val workspace_file_catalog :
    base:string ->
    path:string ->
    (workspace_file_catalog, workspace_file_catalog_error) result
  (** List the checkout containing directory [path], stopping at [base].
      Includes tracked and nonignored untracked regular files across that
      checkout, rather than only the directory's immediate children. *)

  type safe_workspace_file

  (** Resolve to both the lexical path used for Git pathspecs and the
      realpath-resolved target used for file I/O. The concrete fields
      stay abstract so tests exercise the same read helper as routes. *)
  val resolve_workspace_file :
    string -> string -> (safe_workspace_file, path_rejection) result

  (** Read a resolved workspace file through lstat/open/fstat identity
      checks and a caller-supplied byte ceiling. *)
  val load_workspace_file_content :
    ?max_bytes:int ->
    safe_workspace_file ->
    (string, workspace_file_read_error) result

  val workspace_file_revision :
    base:string -> safe_workspace_file -> string -> Agent_core_sha256.t
  (** Bind original bytes to the canonical workspace root and resolved target. *)

  val save_workspace_file :
    publication_recovery:Keeper_publication_recovery_availability.provider ->
    base:string -> path:string -> expected_revision:Agent_core_sha256.t -> content:string ->
    (Agent_core_sha256.t, workspace_file_save_error) result
  (** Replace an existing permitted file, preserving ordinary permission bits.
      Success returns the revision of the committed bytes. *)

  val save_workspace_file_before_publication :
    before_publication:(unit -> unit) ->
    publication_recovery:Keeper_publication_recovery_availability.provider ->
    base:string -> path:string -> expected_revision:Agent_core_sha256.t -> content:string ->
    (Agent_core_sha256.t, workspace_file_save_error) result
  (** Exercise a directory/root change after revision comparison, before staging,
      while the production root and parent capabilities are held. *)
end

module For_testing_diff : sig
  (** White-box helpers for the [/api/v1/git/diff] query contract. Not part
      of the stable/public workspace API. *)

  (** Lowercase hex, 4 to 64 digits. *)
  val valid_commit_hash : string -> bool

  (** [git_args_of_params ~base_ref ~commit] is the Git argument list the route
      runs for the optional [base_ref] and [commit] query parameters, before
      the file's path, or the message of the 400 it answers. [commit] and
      [base_ref] are exclusive; neither means the working tree against [HEAD]. *)
  val git_args_of_params
    :  base_ref:string option
    -> commit:string option
    -> (string list, string) result

  (** [diff_payload_of_params ~base_ref ~commit ~file_revision ~path diff_lines]
      renders the [/api/v1/git/diff] JSON payload for [diff_lines] including
      the additive [anchor] metadata object ([kind], optional [base_ref],
      optional [commit], and optional [file_revision] bound to the diff target
      version: working-tree file for [uncommitted]/[since_fork], immutable
      [<commit>:<path>] blob for [commit]). *)
  val diff_payload_of_params
    :  base_ref:string option
    -> commit:string option
    -> file_revision:string option
    -> path:string
    -> string list
    -> (Yojson.Safe.t, string) result

  (** Run the host [/api/v1/git/diff] computation on [path] under [base],
      invoking [on_after_before_snapshot] right after the pre-diff snapshot
      and [on_after_git_diff] right after [git diff] returns so tests can
      deterministically exercise concurrent edits and ABA races. *)
  val host_diff_payload_with_hooks
    :  on_after_before_snapshot:(unit -> unit)
    -> on_after_git_diff:(unit -> unit)
    -> base:string
    -> path:string
    -> base_ref:string option
    -> commit:string option
    -> (Yojson.Safe.t, string) result

  (** Pure consistency check proving whether [diff_lines] transforms
      [base_blob] into [snapshot_content] (closing even same-tick ABA races). *)
  val diff_consistent_with_snapshot
    :  base_blob:[ `Blob of string | `Absent | `Unreadable ]
    -> snapshot_content:string
    -> path:string
    -> string list
    -> (bool, string) result
end

module For_testing_sandbox : sig
  (** White-box helper for the children of a Keeper whose tree is
      in its sandbox (#57136). Not part of the stable/public workspace API. *)

  (** [nodes_of_listing ~base ~depth ~max_nodes ~dir listing] is [listing]
      of [dir] (a host spelling under [base]) as tree nodes at [depth]: the
      names the tree hides dropped, directories first, at most [max_nodes]. *)
  val nodes_of_listing :
    base:string ->
    depth:int ->
    max_nodes:int ->
    dir:string ->
    Keeper_sandbox_tree_read.listing ->
    Yojson.Safe.t list

  (** Whether a place a sandbox read reached, as components under the
      Keeper's root, may be shown: none of them names a secret. *)
  val sandbox_place_shown : string list -> bool
end

module For_testing_sandbox_git : sig
  (** White-box helper for the file finder and the search of a Keeper whose
      tree is in its sandbox. Not part of the stable/public workspace API. *)

  (** [sandbox_vetted ?max_bytes ~base ~checkout file] is the base-relative
      path the file route takes for a file Git named in the checkout at
      [checkout] (components under the Keeper's root), or [None] where the
      host would refuse it: a spelling the file reader reads as another file,
      a confidential component in the name or the place it resolves to, a
      place outside the tree, or a size past [max_bytes]. *)
  val sandbox_vetted :
    ?max_bytes:int ->
    base:string ->
    checkout:string list ->
    Keeper_sandbox_tree_search.regular_file ->
    string option

  (** A sandbox Git view's file path below its checkout: the directory's
      physical components past the checkout's, then [file_name]. *)
  val sandbox_git_rel : Keeper_sandbox_tree_search.git_answer -> string -> string

  (** Git's output as the host runner gives it: lines, empty ones dropped. *)
  val git_output_lines : string -> string list

  (** The [git rev-list] arguments that list the earlier contents of a file
      a sandbox blame reads; the file's pathspec follows them. *)
  val blame_history_args : string list

  (** The same for a sandbox diff of [base_ref] or [commit], as the diff
      route reads its parameters. [Error] where the route refuses them. *)
  val diff_history_args :
    base_ref:string option -> commit:string option -> (string list, string) result

  (** Whether [git rev-list --missing=print]'s lines name an object the
      checkout does not hold. *)
  val history_missing : string list -> bool

  (** The finder's answer from a sandbox listing: every file vetted, paths
      relative to [base]. [Error] when the checkout itself names a secret. *)
  val catalog_answer :
    base:string -> Keeper_sandbox_tree_search.catalog -> (workspace_file_catalog, string) result

  (** The search's answer from a sandbox search: a row is kept only where its
      file was checked and vets. *)
  val search_answer :
    base:string -> Keeper_sandbox_tree_search.found -> (workspace_search, string) result

  (** What Git answered in a sandbox, for the views below with a test's Git in
      its place. *)
  type 'answer answered =
    ('answer, Keeper_sandbox_tree_search.refusal Keeper_sandbox_tree_read.error) result

  (** The [GET /api/v1/git/checkouts] body for a Keeper where a scan found
      [checkouts], each with its path, the number of its repository and
      {!Keeper_sandbox_remote_checkouts.found_checkout.lone_state}:
      [{folders; complete}], a folder being
      [{path; state; branch; worked_at_ms}] where [state] is ["branch"],
      ["detached"] or ["unread"], and [worked_at_ms] is [null] where the time
      is not known. The latest worked in is first and the ones without a time
      are last. For a repository without a [lone_state], [ask] runs Git in the
      checkout at [folder_path], the first one of its repository, and in the
      next one where that one is gone or Git fails in it. [last_worked]
      answers as {!Keeper_sandbox_tree_search.last_worked}. Runs in an Eio
      fiber. *)
  val work_folders :
    ask:(folder_path:string -> string list -> Keeper_sandbox_tree_search.git_answer answered) ->
    last_worked:(string list -> int Set_util.StringMap.t answered) ->
    checkouts:(string * int * Repo_git.worktree_state option) list ->
    Yojson.Safe.t

  (** The [GET /api/v1/git/changes] body for the checkout [ask] runs Git in:
      [{root; uncommitted; committed}]. A list of changes is
      [{files; total; withheld}] and a file [{path; change}], its path
      relative to [base]. [committed.kind] is ["since_fork"], which has the
      [fork] commit and its [changes], ["nothing_shared"],
      ["fork_not_fetched"] (a shallow checkout that does not prove the fork) or
      ["since_unknown"]. [default_branch_at] is asked for the address of
      [origin] where the checkout does not record the default branch. Needs an
      Eio fiber. *)
  val work_changes :
    ask:(string list -> Keeper_sandbox_tree_search.git_answer answered) ->
    default_branch_at:(string -> Repo_manager_types.Branch.t option) ->
    base:string ->
    (Yojson.Safe.t, string) result

  (** Git's lines about one file and its path below the checkout. Without
      [must_exist], a file whose folder is gone is asked about from the nearest
      folder above it. *)
  val file_view :
    ask:
      (host_dir:string ->
       pathspec:Keeper_sandbox_tree_search.pathspec ->
       Keeper_sandbox_tree_search.git_answer answered) ->
    base:string ->
    path:string ->
    must_exist:bool ->
    (string list * string, string) result
end
