open Repo_manager_types

val origin_ref : Branch.t -> string
(** The ref that holds the last fetched state of a branch, [origin/<branch>]. *)

val inspection_timeout_sec : float
(** Total default budget for one request's repository Git inspection. *)

type origin_lookup_error =
  | Origin_missing
  | Origin_lookup_timed_out of string
  | Origin_lookup_failed of string

val origin_lookup_error_to_string : origin_lookup_error -> string

module Inspection_budget : sig
  type t

  val create : ?timeout_sec:float -> unit -> t
  (** Start one monotonic request budget. *)

  val remaining_timeout : t -> (float, string) result
  (** Return the positive timeout still available to the next Git subprocess,
      capped by {!inspection_timeout_sec}. *)
end

type status_summary = {
  changed_files : int;
  staged_files : int;
  unstaged_files : int;
  untracked_files : int;
  conflicted_files : int;
}
(** Summary parsed from Git's porcelain-v1 status contract. *)

type status_file = {
  path : string;
  staged : bool;
  unstaged : bool;
  untracked : bool;
  conflicted : bool;
}
(** One changed path from Git's NUL-delimited porcelain-v1 contract. *)

val clone : repository:repository -> (unit, string) result
(** [clone ~repository] clones [repository.url] into [repository.local_path].
    Over HTTP(S), a transfer that moves less than a byte a second for a minute
    fails with git's own error. *)

val run_git :
  cwd:string ->
  ?env:(string * string) list ->
  ?timeout_sec:float ->
  string list ->
  (string list, string) result
(** [run_git ~cwd args] runs [git -C cwd args] through the repo-manager Git
    execution wrapper and returns non-empty stdout lines. Every git this
    module starts runs no program a repository's configuration names, as far
    as an option can say so: [core.fsmonitor] is off, the pager is off,
    diff, show, log and blame do not run textconv or external diff drivers,
    status, diff, grep and fetch do not enter submodules (one that stands on
    another commit still shows as changed), and no git but those of {!clone}
    and {!fetch} may use a protocol, so a partial clone fetches nothing on
    demand. An [env] takes the place of that last switch. A
    filter driver named by attributes still runs when git reads a work-tree
    file to compare it, so this protects the operator's own repositories,
    not a tree someone else writes. Callers must pass
    argv tokens, never shell text. A failure names the arguments, the exit
    status and standard error, never standard output: a run stopped part-way
    leaves there what it had read. Output that one process capture does not
    keep whole is a failure as well, here and in every reader below: the part
    that is kept would read as a complete answer. *)

type bounded_read_error =
  | Read_timed_out of string  (** Git had not finished and was ended. *)
  | Read_failed of string  (** Git did not start, or did not exit 0. *)
  | Read_too_large of string
      (** Git printed more than one process capture keeps. *)

val run_git_within :
  ?env:(string * string) list ->
  timeout_sec:float ->
  cwd:string ->
  string list ->
  (string list, bounded_read_error) result
(** [run_git] for a reader that takes no lock ([GIT_OPTIONAL_LOCKS=0]) and must
    not wait on a git that hangs: git is ended after [timeout_sec]. The error
    says whether it ran out of time or printed too much, so a reader can tell
    that from a git that answered with a failure. *)

val default_branch :
  ?timeout_sec:float -> local_path:string -> unit -> (Branch.t option, string) result
(** The default branch of [origin], as the repository at [local_path] records
    it ([origin/HEAD]). [None] where it records none, or one it did not fetch,
    and for a folder that is not a checkout itself. Read-only and offline, with
    a bounded timeout. *)

val default_branch_not_recorded : string
(** Why something that needs {!default_branch} was not done where it is [None]. *)

type exact_read_error =
  | Git_failed of string  (** Git did not start, or did not exit 0. *)
  | Output_too_large of string
      (** Git printed more than one process capture keeps
          ([Common.max_process_capture_head_bytes] and its tail), so the bytes
          kept are not what git printed. *)

val run_git_read_only_raw : cwd:string -> string list -> (string, exact_read_error) result
(** [run_git] without splitting: the exact stdout bytes, read with
    [GIT_OPTIONAL_LOCKS=0] and no prompt, for a reader that must keep a
    commit's or a file's bytes as they are. No timeout. *)

val run_git_yes_or_no : cwd:string -> string list -> (bool, string) result
(** A read-only git command that answers with its exit code, as
    [merge-base --is-ancestor] does: [true] for 0 and [false] for 1. Any other
    end is an [Error], so a git that did not start or could not read the
    repository is never taken for a no. *)

val fetch : repository:repository -> (string list, string) result
(** [fetch ~repository] fetches all remotes and returns the list of remote
    branch names. Over HTTP(S), a transfer that moves less than a byte a
    second for a minute fails with git's own error, and the sync records that
    error. *)

val fast_forward : local_path:string -> branch:Branch.t -> (unit, string) result
(** [fast_forward ~local_path ~branch] advances the current branch to the
    {!origin_ref} of [branch] with a hook-suppressed [git merge --ff-only]. Returns
    [Error] (without mutating history) when the move is not a pure fast-forward,
    so a divergent working tree is never overwritten. That ref must already be
    fetched. *)

val get_branches :
  repository:repository -> (string list, string) result
(** [get_branches ~repository] returns all local and remote branch names. *)

val get_origin_url :
  ?timeout_sec:float -> local_path:string -> unit -> (string, origin_lookup_error) result
(** [get_origin_url ~local_path] returns the configured [origin] remote URL
    for the repository at [local_path]. Missing configuration, a bounded
    timeout, and other Git failures remain distinct typed outcomes. *)

type checkout_identity = {
  toplevel : string;
      (** Git's [--show-toplevel] for the queried path: the root of the
          checkout (main tree or linked worktree) that holds it. *)
  git_common_dir : string;
      (** Git's [--git-common-dir]: the shared [.git] directory of the
          repository the checkout belongs to. For a linked worktree
          this is the {e main} checkout's [.git]; for a nested foreign
          clone it is that clone's own [.git]. The pair lets a caller
          decide "worktree of THIS repo" without any path convention
          or remote-URL parsing. *)
}

val checkout_identity :
  ?timeout_sec:float -> local_path:string -> unit -> (checkout_identity, string) result
(** [checkout_identity ~local_path] answers both questions in one
    read-only, bounded git invocation ([--path-format=absolute]).
    Errors mirror [worktree_root]: not a repository, timeout, or
    unexpected output shape. *)

val common_dir :
  ?timeout_sec:float -> local_path:string -> unit -> (string, string) result
(** Read the absolute Git common directory, including for a bare repository or
    an origin pointing at a Git directory. Read-only and bounded by the same
    inspection contract as {!checkout_identity}. *)

val current_branch :
  ?timeout_sec:float -> local_path:string -> unit -> (string, string) result
(** [current_branch ~local_path] returns the short name of the checked-out
    branch via [git rev-parse --abbrev-ref HEAD]. A detached HEAD returns
    ["HEAD"]. Read-only ([GIT_OPTIONAL_LOCKS=0]) with a bounded timeout. *)

val ahead_behind :
  ?timeout_sec:float ->
  local_path:string ->
  branch:Branch.t ->
  unit ->
  (int * int, string) result
(** [ahead_behind ~local_path ~branch] returns [(behind, ahead)]:
    [behind] counts commits reachable from the {!origin_ref} of [branch] but
    not from HEAD, [ahead] the reverse, via
    [git rev-list --left-right --count origin/<branch>...HEAD]. That ref
    must already be fetched. Read-only with a bounded timeout. *)

val status_summary :
  ?timeout_sec:float -> local_path:string -> unit -> (status_summary, string) result
(** [status_summary ~local_path] returns a read-only dirty-tree summary using
    [git --no-optional-locks status --porcelain=v1] with
    [GIT_OPTIONAL_LOCKS=0]. It returns [Error _] instead of inventing a clean
    result when Git cannot inspect the repository. *)

val status_files_at :
  ?timeout_sec:float -> local_path:string -> unit -> (status_file list, string) result
(** [status_files_at ~local_path] returns every staged, unstaged, untracked, or
    conflicted path of the checkout at [local_path]. It runs a read-only status
    command in porcelain-v1's NUL-delimited form, so spaces, newlines,
    non-ASCII bytes, and Git's display quoting never change a path's identity.
    Rename detection is disabled so every row has exactly one path. Workspace
    routes whose Git checkout is not registered in {!Repo_store} read through
    it. The caller remains responsible for proving that [local_path] is the
    requested scope's repository root. *)

(** How the checked-out branch relates to the branch it tracks. *)
type upstream_state =
  | No_upstream  (** The branch has no configured upstream. *)
  | Upstream_gone of string
      (** An upstream is configured but its ref no longer exists, so Git
          reports no ahead/behind counts. *)
  | Tracking of { upstream : string; ahead : int; behind : int }
      (** [ahead] local commits are not on [upstream]; [behind] upstream
          commits are not local. *)

type branch_status =
  | Detached
  | On_branch of { name : string; upstream : upstream_state }

val branch_status_of_porcelain_v2_z : string -> (branch_status, string) result
(** Pure reader for the header records of
    [git status --porcelain=v2 --branch -z]. A missing [branch.head] or a
    malformed [branch.ab] is an [Error _]; it never defaults to a branch. *)

val branch_status_at :
  ?timeout_sec:float -> local_path:string -> unit -> (branch_status, string) result
(** [branch_status_at ~local_path] reads the checked-out branch and its upstream
    counts from one read-only [git status --porcelain=v2 --branch] call. The
    caller remains responsible for proving that [local_path] is the requested
    scope's repository root. *)

val no_commit_yet_at :
  ?timeout_sec:float -> local_path:string -> unit -> (bool, string) result
(** Whether the checked-out branch has no commit yet. [git log] exits 128 there
    and where it cannot read the repository. This is [Ok false] or an [Error _]
    for the second. *)

val no_commit_yet_args : string list
(** The Git command {!no_commit_yet_at} runs, for a checkout read elsewhere. *)

val no_commit_yet_of_porcelain_v2_z : string -> (bool, string) result
(** Reads what {!no_commit_yet_args} printed. *)

(** The commit the checked-out branch is at. *)
type last_commit =
  | Commit_recorded
  | No_commit_yet
  | Commit_unreadable  (** The branch's ref holds no commit name. *)

val last_commit_of_porcelain_v2_z : string -> (last_commit, string) result
(** Reads the headers of [git status --porcelain=v2 --branch -z]. *)

val file_paths_at_bounded :
  ?timeout_sec:float -> local_path:string -> unit -> (string list, bounded_read_error) result
(** {!file_paths_at}, keeping timeout, capture overflow, and other Git failures
    distinct via {!bounded_read_error}. *)

val file_paths_at :
  ?timeout_sec:float -> local_path:string -> unit -> (string list, string) result
(** Enumerate tracked and nonignored untracked paths relative to the checkout
    root, without changing the index. NUL framing preserves exact path bytes;
    repeated index stages produce one path. Deleted tracked paths may still
    appear: the caller checks availability and its own file access policy.
    The caller must establish that [local_path] is its authorised Git root. *)

(** One local branch. *)
type branch_entry = {
  be_name : string;
  be_current : bool;  (** The checked-out branch. A detached HEAD marks none. *)
  be_upstream : upstream_state;
  be_commit_epoch : int;  (** Committer time of the branch tip, Unix seconds. *)
  be_subject : string;  (** First line of the tip commit message. *)
}

type branch_list = {
  bl_entries : branch_entry list;
      (** Newest tip first. A cut list keeps its first [max_entries] branches
          and then the checked-out branch when the cut dropped it. *)
  bl_truncated : bool;  (** More branches existed than [max_entries]. *)
}

val branch_list_of_for_each_ref :
  max_entries:int -> string -> (branch_list, string) result
(** Pure reader for the [for-each-ref] output of {!branches_at}: one line per
    branch, six NUL-separated fields. A malformed record, an unreadable
    ahead/behind field, or counts without an upstream is an [Error _]; none is
    skipped or read as "in step". *)

(** The [for-each-ref] arguments {!branches_at} runs, after Git's global
    options, for a caller that runs Git elsewhere and reads the output with
    {!branch_list_of_for_each_ref}. *)
val branches_for_each_ref_args : string list

val branches_at :
  ?timeout_sec:float ->
  local_path:string ->
  max_entries:int ->
  unit ->
  (branch_list, string) result
(** Local branches of the checkout at [local_path], newest tip first, with each
    one's upstream relation. Read-only ([--no-optional-locks]) and bounded by
    [timeout_sec]. The caller proves that [local_path] is its authorised Git
    root. An empty repository is [Ok] with no entries. *)

(** What a worktree has checked out. *)
type worktree_state =
  | Worktree_branch of string  (** A local branch, without [refs/heads/]. *)
  | Worktree_detached
  | Worktree_bare

val worktree_state_of_head_file : string -> worktree_state option
(** What a checkout has checked out, from the line in its [HEAD] file. [None]
    where the line is not a branch's name or a full commit id as Git writes
    them, so Git has to be asked. *)

(** One linked or main worktree. The directory is reduced to its last path
    component: the list is meant for clients that must not learn the host's
    directory layout. *)
type worktree_entry = {
  wt_name : string;
  wt_main : bool;  (** The first record of git's list is the main worktree. *)
  wt_head : string option;  (** Full commit id. [None] only for a bare entry. *)
  wt_state : worktree_state;
  wt_locked : bool;  (** The lock reason is not kept. *)
  wt_prunable : bool;  (** Git reports the checkout directory as gone. *)
}

type worktree_list = {
  wl_entries : worktree_entry list;  (** In git's order, main worktree first. *)
  wl_truncated : bool;  (** More worktrees existed than [max_entries]. *)
}

(** A worktree with the absolute path Git names it by, where Git ran. For a
    caller that turns the path into a place inside a tree it may show; the path
    itself is not for a client. *)
type located_worktree = {
  lw_path : string;
  lw_entry : worktree_entry;
}

type located_worktree_list = {
  ll_worktrees : located_worktree list;  (** As {!worktree_list}. *)
  ll_truncated : bool;
}

val located_worktrees_of_porcelain :
  max_entries:int -> string -> (located_worktree_list, string) result
(** {!worktree_list_of_porcelain}, with each worktree's path. *)

val worktree_list_of_porcelain :
  max_entries:int -> string -> (worktree_list, string) result
(** Pure reader for [git worktree list --porcelain -z]: fields end at a NUL and
    records at an empty field. A record without a path, without a checkout
    state, with two states, with an unknown field, or cut short is an
    [Error _]; none is skipped. *)

(** The arguments {!worktrees_at} runs, for {!worktree_list_of_porcelain}. *)
val worktree_list_args : string list

val worktrees_at :
  ?timeout_sec:float ->
  local_path:string ->
  max_entries:int ->
  unit ->
  (worktree_list, string) result
(** Worktrees of the repository at [local_path], read-only and bounded by
    [timeout_sec]. [-z] needs git 2.36 or later; an older git fails with its own
    message, which is returned as [Error _]. The caller proves that
    [local_path] is its authorised Git root. *)

val status_snapshot_at :
  ?timeout_sec:float ->
  local_path:string ->
  unit ->
  (status_file list * branch_status, string) result
(** [status_snapshot_at ~local_path] is {!status_files_at} and
    {!branch_status_at} together. Two read-only Git calls, so a concurrent Git
    command can land between them; either failing is an [Error _]. Every route
    that answers a Git changes request reads through this, so none of them can
    answer without the branch. *)

type grep_match = {
  gm_path : string;  (** Relative to the repository root. *)
  gm_line : int;  (** 1-based. *)
  gm_text : string;  (** The matching source line, raw bytes. *)
}

type grep_result = {
  gr_matches : grep_match list;
  gr_truncated : bool;
      (** More matches may exist: rows passed [max_matches], or a file reached
          the per-file cap of 20 rows, where git stops reading it. *)
}

(** The most rows [git grep -m] reads from one file, so one generated file
    cannot fill an answer by itself. A search that runs git elsewhere (a
    Keeper's sandbox) passes the same cap. *)
val grep_max_matches_per_file : int

val grep_result_of_z_output :
  max_matches:int -> string -> (grep_result, string) result
(** Pure reader for [git grep -n -z] output ([path NUL line NUL text LF] per
    row; a path may contain a newline). Keeps the first [max_matches] rows.
    A malformed row is an [Error _] identifying its byte offset without
    including its contents. *)

val join_grep_results : max_matches:int -> grep_result -> grep_result -> grep_result
(** The tracked run's and the untracked run's rows as one answer: one copy of
    each path and line, in path then line order, at most [max_matches], and
    truncated when either run was or the join passed [max_matches]. *)

type grep_term =
  | Literal of string  (** The text anywhere in the line. *)
  | Literal_word of string
      (** The text where no ASCII letter or digit touches it. [_] does not
          count as one. A git built without PCRE cannot ask for this, and
          finds the text anywhere instead. *)

val grep_all_at_bounded :
  ?timeout_sec:float ->
  local_path:string ->
  pathspec:string ->
  terms:grep_term list ->
  ignore_case:bool ->
  max_matches:int ->
  unit ->
  (grep_result, bounded_read_error) result
(** Like {!grep_at_bounded}, matching only lines that contain every one of
    [terms] (passed to [git grep] as [-e p1 --and -e p2 ...]). Both the tracked
    and non-ignored untracked scans share the single [timeout_sec] budget.
    Returns [Error (Read_failed _)] when [terms] is empty or one of them has
    the text [""]. *)

val grep_at_bounded :
  ?timeout_sec:float ->
  local_path:string ->
  pathspec:string ->
  pattern:string ->
  ignore_case:bool ->
  max_matches:int ->
  unit ->
  (grep_result, bounded_read_error) result
(** {!grep_at}, keeping timeout, process capture overflow, and other Git
    failures distinct via {!bounded_read_error}. *)

val grep_at :
  ?timeout_sec:float ->
  local_path:string ->
  pathspec:string ->
  pattern:string ->
  ignore_case:bool ->
  max_matches:int ->
  unit ->
  (grep_result, string) result
(** [grep_at ~local_path ~pathspec ~pattern ~ignore_case ~max_matches ()] is a
    read-only fixed-string search over tracked and non-ignored untracked text
    files under [pathspec] (a literal path relative to [local_path]; [""] is the
    whole repository). [pattern] is never a regular expression and never an
    option. No match is [Ok {gr_matches = []; _}]; Git failing or timing out is an
    [Error _]. If the process capture drops stdout bytes, the search returns
    an [Error _]. At most 20 matches per file are read. Rows are in path, then
    line order. Tracked files are read whether or not an ignore rule matches
    them. The caller remains
    responsible for proving that [local_path] is the requested scope's
    repository root and for dropping paths the operator may not read. *)
