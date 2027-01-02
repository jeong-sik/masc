(** A Keeper's checkout, listed, searched and asked read-only Git questions
    where it lives (#57136).

    The host's file finder and content search ask Git about a checkout on
    this host. A microVM or remote_ssh Keeper's checkout is on its endpoint,
    so the same Git commands run there, through the read lane
    {!Keeper_sandbox_read_backend} reads files with: a microVM guest only if
    it is already running, an SSH endpoint read-only.

    The checkout is the nearest directory holding [.git] from the one asked
    about up to the Keeper's root, never above it, as on the host. Every
    file Git names is then checked on the endpoint: only a regular file
    counts, with its size and the physical path it resolves to, as
    components under the root. A caller drops a file whose physical path
    names a secret the host would refuse ({!Keeper_sandbox_tree_read}).

    What this is and is not: on a guest or an SSH endpoint Git runs as the
    Keeper's own identity, so whatever it runs or reads the Keeper could
    already run or read itself. That is not a privilege boundary. The
    confidential-name filter is a policy that keeps secrets sitting in the
    tree out of the operator's answers; it is not a defense against the
    Keeper. Each command still names the repository and the work tree
    ([GIT_DIR], [GIT_WORK_TREE]), reads no system or global configuration,
    and turns off the fsmonitor hook, lazy fetch ([GIT_NO_LAZY_FETCH], read
    from Git 2.44; Ubuntu 24.04's 2.43 ignores it), textconv, submodule
    recursion and the pager, so an ordinary checkout answers about itself.

    What stays possible, all bounded by what the lane's identity can read
    on the endpoint: repository data that points outside the root (an
    index, alternates, a commondir or a gitfile) can serve text from there;
    a program the repository configures can still run where Git calls one;
    and reading and checking are separate commands, so a file can change
    between the grep and the check. *)

(** Why the endpoint answered nothing, each with its own exit code. *)
type refusal =
  | Directory_missing  (** Nothing at the path. *)
  | Not_a_directory  (** The path names something other than a directory. *)
  | Enter_failed  (** The directory could not be entered. *)
  | Outside_root  (** The directory entered lies outside the Keeper's root. *)
  | Unresolved  (** The root or the directory could not be resolved. *)
  | Root_moved  (** The root no longer resolves to the directory it was configured as. *)
  | Git_missing  (** The endpoint has no [git]. *)
  | No_repository  (** No [.git] between the directory and the Keeper's root. *)
  | Git_failed  (** Git exited with an error. *)
  | Repository_unreadable
      (** The checkout's [.git] is a link, or neither a directory nor a
          readable gitfile. *)
  | Check_failed  (** Checking the files Git named failed. *)
  | File_missing  (** A Git question about a file that must exist found none. *)

val exit_of_refusal : refusal -> int
val refusal_of_exit : int -> refusal option
val refusal_to_string : refusal -> string

(** A regular file Git named, as the endpoint sees it. *)
type regular_file = {
  path : string;  (** As Git printed it, relative to the checkout. *)
  size : int;  (** Bytes, after following a symlink. *)
  physical : string list option;
      (** Where the name resolves, as components under the root; [None] when
          it resolves outside it. *)
}

(** {1 The file finder} *)

type catalog = {
  checkout : string list;  (** The checkout, as physical components under the root. *)
  files : regular_file list;  (** Git's tracked and non-ignored untracked regular files. *)
}

(** The [sh] argv that finds the checkout owning [dir] under [root], lists
    its files with [git ls-files] and checks each on the endpoint. The
    output is the checkout's physical path and a NUL, then batches
    [b NUL count NUL] followed by [count] paths, [count] sizes and [count]
    physical paths, each ended by NUL. The batches stop at [max_bytes]. *)
val files_argv : root:string -> dir:string -> max_bytes:int -> string list

val files :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  max_bytes:int ->
  timeout_sec:float ->
  unit ->
  (catalog, refusal Keeper_sandbox_tree_read.error) result

(** {1 The content search} *)

type scope =
  | Tracked
  | Untracked_not_ignored

(** A search's answer. Built after the listing's types, so [checkout] and
    [files] name this record unless the type says otherwise. *)
type found = {
  checkout : string list;  (** As in {!catalog}. *)
  result : Repo_git.grep_result;
      (** Both scopes joined, paths relative to the checkout. *)
  files : regular_file list;  (** The regular files among the matched paths. *)
}

(** The [sh] argv that finds the checkout owning [dir] under [root] and runs
    one [git grep] scope over [dir] there, as {!Repo_git.grep_at} runs it:
    fixed string, line numbers, text files only, NUL-framed rows,
    {!Repo_git.grep_max_matches_per_file} per file. The output is the
    checkout's physical path and a NUL, then Git's rows, stopped at
    [max_bytes]. No match (exit 1 with nothing on stderr) is not a
    failure. *)
val grep_argv :
  root:string ->
  dir:string ->
  scope:scope ->
  pattern:string ->
  ignore_case:bool ->
  max_bytes:int ->
  string list

(** The [sh] argv that checks [paths], relative to [checkout] (a physical
    directory under [root]), on the endpoint: the batch format of
    {!files_argv}, for the regular files among them. *)
val check_argv : root:string -> checkout:string -> string list -> string list

(** Read the batches {!files_argv} and {!check_argv} print after their
    first field. *)
val parse_batches : root:string -> string -> (regular_file list, string) result

(** Search [host_path], a directory under the Keeper's playground: the
    tracked scope and the untracked one, then the matched files checked in
    groups of 200 paths, one command each, so no command's arguments grow
    with the answer. *)
val search :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  pattern:string ->
  ignore_case:bool ->
  max_matches:int ->
  max_bytes:int ->
  timeout_sec:float ->
  unit ->
  (found, refusal Keeper_sandbox_tree_read.error) result

(** {1 One read-only Git question}

    The branch list, the worktree list, a file's log, blame and diff: one
    Git command in the checkout owning a directory, with the environment
    and switches described at the top, the caller's arguments, and the
    output bounded. *)

(** What the command is about: the checkout as a whole, or one file in the
    directory, given to Git as its literal path below the checkout. *)
type pathspec =
  | No_path
  | File of { name : string; must_exist : bool }
      (** [name] is a path below the directory. With [must_exist], a missing
          file is {!File_missing} rather than Git's own answer. *)

type git_answer = {
  git_root : string;
      (** The Keeper's root as the sandbox spells it, for an absolute path in
          [git_output]. Not for a client. *)
  git_checkout : string list;  (** The checkout, as physical components under the root. *)
  git_directory : string list;
      (** The directory asked about, physical: where a link on the way led. *)
  git_output : string;  (** Git's standard output, below the bound. *)
}

(** A regular working-tree file snapshot captured without following symlinks
    in the same sandbox command as [git diff], verified unchanged in
    [(dev, ino, size, mtime_ns, ctime_ns, realpath, content)] immediately
    before and immediately after [git diff]. *)
type file_snapshot = {
  snapshot_opened : string list;
      (** Where the opened file resolved, as physical components under the root. *)
  snapshot_dev : int64;
  snapshot_ino : int64;
  snapshot_size : int;
  snapshot_mtime_ns : int64;
  snapshot_ctime_ns : int64;
  snapshot_content : string;
}

(** The immutable [<base_ref>:<path>] blob read in the same sandbox command
    when a consistent working-tree snapshot was captured. *)
type base_blob =
  | Base_blob of string
  | Base_absent
  | Base_unreadable

type git_diff_snapshot_answer = {
  diff_git : git_answer;
  diff_snapshot : file_snapshot option;
  diff_base_blob : base_blob;
}

(** The [sh] argv that captures a pre-diff regular-file snapshot, runs
    [git --no-pager --literal-pathspecs -c core.fsmonitor=false] with [args]
    and [-- <path>], verifies the post-diff snapshot matches in
    [(dev, ino, size, mtime_ns, ctime_ns, realpath, content)], and reads the
    immutable [<base_ref>:<path>] blob when unchanged. When [python3] is not
    available on the endpoint, falls back gracefully to plain [git] with
    [diff_snapshot = None]. *)
val git_diff_with_snapshot_argv :
  root:string ->
  dir:string ->
  file_name:string ->
  must_exist:bool ->
  base_ref:string ->
  max_bytes:int ->
  file_max_bytes:int ->
  string list ->
  string list

(** Run a working-tree [git diff] together with an atomic pre/post file
    snapshot and [<base_ref>:<path>] base blob read in one sandbox command. *)
val git_diff_with_snapshot :
  ?purpose:Keeper_sandbox_remote.dispatch_purpose ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  file_name:string ->
  must_exist:bool ->
  base_ref:string ->
  max_bytes:int ->
  file_max_bytes:int ->
  timeout_sec:float ->
  string list ->
  (git_diff_snapshot_answer, refusal Keeper_sandbox_tree_read.error) result

(** The [sh] argv that finds the checkout owning [dir] under [root] and runs
    [git --no-pager --literal-pathspecs -c core.fsmonitor=false] with
    [args], then [-- <path>] for a {!File}. The output is the checkout's
    physical path and a NUL, the directory's and a NUL, then Git's standard
    output, stopped at [max_bytes]. *)
val git_argv :
  root:string -> dir:string -> pathspec:pathspec -> max_bytes:int -> string list -> string list

(** Ask Git in the checkout owning [host_path], a directory under the
    Keeper's playground. Output that reaches [max_bytes] fails: a cut log or
    diff reads as a complete one. Only the automatic lookup after a tool
    result uses [File_attribution]. Ordinary Git calls are Keeper commands. *)
val git :
  ?purpose:Keeper_sandbox_remote.dispatch_purpose ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_path:string ->
  pathspec:pathspec ->
  max_bytes:int ->
  timeout_sec:float ->
  string list ->
  (git_answer, refusal Keeper_sandbox_tree_read.error) result

(** When each of [checkouts], paths below the Keeper's root [host_root], was
    last worked in: the second Git last wrote its index, which checking out,
    staging and committing do. A file edited and not staged does not move it.
    A checkout without an index, or one that cannot be read, is not in the
    answer. *)
val last_worked :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  host_root:string ->
  timeout_sec:float ->
  string list ->
  (int Set_util.StringMap.t, refusal Keeper_sandbox_tree_read.error) result

(** A command's run: its exit code (0 or a refusal's) and its output. *)
type run = string list -> (int * string, refusal Keeper_sandbox_tree_read.error) result

(** The listing and the search with the command run by [run] instead of the
    Keeper's lane, so a test runs the scripts on a local tree. An empty
    [pattern] is refused before anything runs. *)
module For_testing : sig
  val files_with :
    run:run ->
    root:string ->
    dir:string ->
    max_bytes:int ->
    (catalog, refusal Keeper_sandbox_tree_read.error) result

  val search_with :
    run:run ->
    root:string ->
    dir:string ->
    pattern:string ->
    ignore_case:bool ->
    max_matches:int ->
    max_bytes:int ->
    (found, refusal Keeper_sandbox_tree_read.error) result

  val git_with :
    run:run ->
    root:string ->
    dir:string ->
    pathspec:pathspec ->
    max_bytes:int ->
    string list ->
    (git_answer, refusal Keeper_sandbox_tree_read.error) result

  val git_diff_with_snapshot_with :
    run:run ->
    root:string ->
    dir:string ->
    file_name:string ->
    must_exist:bool ->
    base_ref:string ->
    max_bytes:int ->
    file_max_bytes:int ->
    string list ->
    (git_diff_snapshot_answer, refusal Keeper_sandbox_tree_read.error) result

  val last_worked_with :
    run:run ->
    root:string ->
    string list ->
    (int Set_util.StringMap.t, refusal Keeper_sandbox_tree_read.error) result
end
