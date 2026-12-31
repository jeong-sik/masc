(** Core of the [masc-exec-shim] remote execution shim (Phase 1 SSH remote
    execution lane).

    The shim is a tiny synchronous process supervisor that runs on the
    remote Linux host, invoked by sshd as the fixed remote command
    [masc-exec-shim].  It reads ONE framed request from its stdin (decoded
    with {!Exec_ssh_protocol.decode_request}, so the wire format can never
    drift from the keeper-side runner), executes the payload under a
    supervised child, streams the child's stdout/stderr through verbatim,
    and appends a result trailer ({!Exec_ssh_protocol.render_trailer}) to
    its own STDERR, after the child's stderr. Interactive requests keep child
    stdin open and forward later channel bytes. Underlying channel EOF always
    cancels the execution, rather than half-closing the child's input.

    Interactive supervision uses bounded nonblocking queues in both directions.
    A blocked output cannot prevent child cancellation or the per-call timeout.

    Both supervisors report output that the peer has not taken by the end of
    the post-reap grace as an incomplete transport, never as a successful
    complete payload stream. A framed run stopped on [timeout_sec] is reported
    as timed out either way. The final trailer writer reuses that cleanup
    grace duration with its own deadline, not the supervisor's already elapsed
    drain deadline. If it cannot finish, the shim exits nonzero and the peer
    has no complete receipt.

    Both supervisors receive at most one Observe notification per ready
    multiplex iteration, then service stream I/O and cancellation again.
    The seccomp receive ioctl is not made nonblocking by [O_NONBLOCK]. A
    withdrawn notification leaves the sole receiver with [ENOENT]; that and
    interruption retain the listener. A response only denies that received
    notification id and never inspects target memory.

    When Observe selects user notifications, failure to prepare the listener
    transfer socket refuses the request before the payload is forked. Scratch
    is removed and the trailer reports [Refused]; the static socket filter
    must never be omitted without installing its notification replacement.

    Design notes:

    - {b No eio.}  The shim is statically linked for Linux (musl); it is a
      single-threaded [Unix.select] loop and stays dependency-minimal
      ([exec_ssh_protocol] + [unix] only).

    - {b Supervision.}  The child is [fork]ed and calls [setsid()], so its
      process-group id equals its pid; the parent reaps by killing the
      {e process group} ([kill (-pid) sig]).  On Linux the child also sets
      [PR_SET_PDEATHSIG = SIGKILL] pre-exec via the C stub, which covers
      the shim itself dying first.  [PR_SET_PDEATHSIG] is Linux-only; on
      other platforms the stub is a no-op and the process-group kill
      policy below is the primary reaper.

    - {b Kill policy.}  {!kill_policy} is a pure decision function mapping
      a trigger to an ordered action list; the supervision loop merely
      interprets it, so the SIGTERM → grace → SIGKILL escalation is unit
      tested without real signals.

    - {b Trailer and exit codes.}  On a shim-level failure (undecodable
      frame, config problem, jail violation) the shim appends a trailer
      whose [shim_error] is set and exits [1] — never [0], so a shim
      failure can never masquerade as a payload success.  When the
      payload was supervised to completion (exit, signal, or timeout
      kill) and its output was delivered, the shim appends the trailer
      and exits [0]; the trailer carries the payload outcome.

    {b Shim error codes} (the [shim_error] string always starts with one
    of these, or with a codec error code from [Exec_ssh_protocol]):
    - [remote_ssh_path_jail_violation] — requested cwd escapes the
      configured jail root (or cannot be resolved);
    - [remote_ssh_shim_config_error] — config file absent, unparseable, or
      invalid;
    - [remote_ssh_shim_error] — other shim-internal failures (e.g. empty
      argv, fork failure);
    - [output_incomplete] — the payload ran, and the peer did not get all
      of its output.  The text says how the payload ended. *)

(** {1 Structured shim errors} *)

module Error : sig
  type kind =
    | Jail_violation
    | Config_error
    | Effect_box_error
    | Shim_error

  type t = {
    kind : kind;
    detail : string;
  }

  val code : kind -> string
  val make : kind -> string -> t
  val to_string : t -> string
end

(** {1 Environment synthesis}

    The payload's environment is synthesized server-side: a documented
    minimal base env ({!default_base_path} for [PATH]; [HOME], [USER],
    [TMPDIR] taken from the shim's own environment when present, else the
    defaults [/tmp], ["masc"], [/tmp]), then the endpoint's declared
    environment ([env_file=], {!endpoint_env}), then the endpoint-allowlisted
    request entries and the runner-owned [GH_CONFIG_DIR],
    [GIT_TERMINAL_PROMPT] and Keeper commit-name
    ({!Exec_ssh_protocol.keeper_git_author_env_names}) entries.  A reserved-name denylist is NEVER accepted
    from the wire — the denylist beats both allowlists. *)

val default_base_path : string
(** [= "/usr/local/bin:/usr/bin:/bin"].  The payload's [PATH] unless the
    endpoint's config names one ([path=], see {!config}); the wire can never
    influence it. *)

val default_payload_path : string list
(** {!default_base_path} split on [:]. *)

val is_executable_file : string -> bool
(** [true] when [path] is a regular file this process may execute. *)

val resolve_program :
  payload_path:string list ->
  is_executable:(string -> bool) ->
  string ->
  string option
(** The file the shim executes for a request's program name. A name
    containing ['/'] is returned as given. Otherwise the first directory of
    [payload_path] (the endpoint's [path=], or {!default_payload_path}) holding
    an entry for which [is_executable] holds names it; [None] when none does.

    The shim does not leave this to [Unix.execvpe]: that searches the shim
    process's own [PATH], not the [PATH] in the environment it is given, so a
    tool that lives only in a [path=] directory was never found. *)

type endpoint_env = private (string * string) list
(** The environment an endpoint's operator declares for every payload, read
    from the file the shim config's [env_file=] names: what a person logged in
    on that host runs with and the minimal base env does not carry (a venv's
    [VIRTUAL_ENV], a CUDA [LD_LIBRARY_PATH]).  It is endpoint-resident like
    [path=], so {!Exec_ssh_protocol.denylisted_env_name} does not apply to it:
    an operator may declare [LD_LIBRARY_PATH].  [PATH] is refused — [path=]
    is also the list {!resolve_program} searches, and one source keeps the
    payload's [PATH] and that search the same.  Built only by
    {!parse_env_file}.

    In a boxed run ([observe], [guest_local]) [HOME] and [TMPDIR] are the
    run's scratch directory ({!scratch_env}) whatever the file declares.
    Other directories the file names lie outside the box: under [observe]
    a payload's writes there are refused. *)

val no_endpoint_env : endpoint_env
(** The endpoint declares nothing: no [env_file=]. *)

val parse_env_file : path:string -> string -> (endpoint_env, Error.t) result
(** docker's [--env-file] grammar without its host-lookup form.  One
    [NAME=VALUE] per line; [NAME] is [[A-Za-z_][A-Za-z0-9_]*] starting at the
    first column; [VALUE] is the rest of the line byte for byte (untrimmed,
    may contain [=]).  One ['\r'] before the line end is dropped, as docker's
    line reader drops it, so a file with CRLF endings declares the same
    values.  Blank lines and lines whose first non-blank character is ['#']
    are skipped.  A line without [=] (docker's "take it from the reader's
    environment", which here would be an sshd session's), an invalid name,
    [PATH], a GitHub token name ({!Exec_ssh_protocol.github_token_env_names}:
    one token would make every keeper on the endpoint one GitHub identity), a
    name the runner sets for each request ([GH_CONFIG_DIR],
    [GIT_TERMINAL_PROMPT], [GIT_AUTHOR_NAME], [GIT_COMMITTER_NAME]), a value holding a NUL byte, or a name declared
    twice is rejected with {!Error.Config_error} ([remote_ssh_shim_config_error]).

    [path] is the file the content was read from and appears only in the
    error.  The error prints that path, the line number, and only the fixed
    names it refuses ([PATH], the GitHub token names, [GH_CONFIG_DIR],
    [GIT_TERMINAL_PROMPT], [GIT_AUTHOR_NAME], [GIT_COMMITTER_NAME]) — never other text from the line, since a
    malformed line may be a secret value. *)

val synthesize_env :
  path:string ->
  endpoint_env:endpoint_env ->
  base_env:(string * string) list ->
  allowlist:string list ->
  request_env:(string * string) list ->
  (string * string) list
(** [synthesize_env ~endpoint_env ~base_env ~allowlist ~request_env] is the
    payload's full environment: the minimal base env (see above; [base_env] is
    the shim's own process environment — the function itself is pure and
    performs no process-state lookups; [path] is the payload [PATH], the
    endpoint config's [payload_path] joined on [:]), with [endpoint_env]
    replacing or adding its names,
    then each non-denylisted request entry overlaid
    when its name is in [allowlist] or is one of the runner-owned
    [GH_CONFIG_DIR], [GIT_TERMINAL_PROMPT], [GIT_AUTHOR_NAME] and
    [GIT_COMMITTER_NAME] names.  A request entry whose
    name collides with a base or endpoint name replaces that value.  Duplicate names in
    [request_env] are last-wins.  The result has unique keys; order is
    unspecified. *)

(** {1 Kill policy} *)

val kill_grace_sec : float
(** [= 2.0].  Grace between SIGTERM and SIGKILL to the payload's process
    group. *)

type kill_trigger =
  | On_eof  (** shim stdin reached EOF (ssh channel closed/cancelled) *)
  | On_timeout  (** [timeout_sec] wall-clock budget expired *)
  | On_child_exit  (** payload process reaped; reap leftover group members *)

type kill_action =
  | Sigterm_pgid  (** send SIGTERM to the payload's process group *)
  | Wait_grace of float  (** wait this many seconds before the next action *)
  | Sigkill_pgid  (** send SIGKILL to the payload's process group *)

val kill_policy : ?grace_sec:float -> kill_trigger -> kill_action list
(** Pure decision function, asserted by unit tests (no real signals):
    - [On_eof] and [On_timeout] →
      [[Sigterm_pgid; Wait_grace grace; Sigkill_pgid]] — no remote
      orphans, including for quiet payloads such as [sleep 600];
    - [On_child_exit] → [[Sigkill_pgid]] — the payload itself is already
      reaped; a final SIGKILL to the group reaps grandchildren that
      inherited its pipes/session (a no-op when the group is gone). *)

(** {1 Waitpid status → trailer} *)

val host_signal_number : int -> int
(** Converts an OCaml abstract signal code ([Sys.sig*] constants and the
    signal reported by [Unix.WSIGNALED] are portable codes, {e not} host
    OS signal numbers) to the host OS signal number, via the runtime's
    own conversion table.  [host_signal_number Sys.sigkill = 9] and
    [host_signal_number Sys.sigterm = 15] on Linux and macOS. *)

val trailer_of_status :
  ?observed_syscalls:int list ->
  v:Exec_ssh_protocol.major -> timed_out:bool -> Unix.process_status -> Exec_ssh_protocol.trailer
(** Maps a reaped child status to the result trailer: [WEXITED n] →
    [exit = Some n], [WSIGNALED n] → [signal = Some] of the {b host OS}
    signal number (via {!host_signal_number} — the wire must carry 9 or
    15, never OCaml's abstract codes).  ([WSTOPPED] cannot occur: the
    shim never passes [WUNTRACED] to [waitpid]; it is mapped like
    [WSIGNALED] defensively.)  The result always satisfies the codec's
    trailer invariants (exactly one of [exit]/[signal] set,
    [shim_error = None]).  [observed_syscalls] defaults to [[]]; a
    caller running Observe mode passes the supervisor drain's
    accumulated syscall numbers through to carry them in the same
    typed result rather than a side-channel text line. *)

(** {1 Server-side path jail}

    Defense in depth: the runner-side gate is layer 1, the shim
    re-applies the jail without trusting the wire.  The jail root comes
    from a local config file, never from the request. *)

val jail_error_code : string
(** [= Error.code Error.Jail_violation] ([= "remote_ssh_path_jail_violation"]). *)

val config_error_code : string
(** [= Error.code Error.Config_error] ([= "remote_ssh_shim_config_error"]). *)

(** [Ok ()] iff [cwd] — after [realpath] normalization of both paths —
    equals [root] or is a descendant of it (component-boundary aware).
    [Error] carries {!Error.Jail_violation} when [cwd] escapes the jail OR
    cannot be resolved (nonexistent path, realpath failure). *)
val check_cwd_jail : root:string -> cwd:string -> (unit, Error.t) result

val check_request_root_jail
  :  config_root:string
  -> request_root:string
  -> (unit, Error.t) result
(** Whether the jail a request asked for is inside the widest one this host
    allows.

    One host runs endpoints for several Keepers and each has its own root, so
    the shim cannot read the jail from its own config -- doing that makes
    every root but one read as an escape. The request names the jail and this
    keeps it from naming one the host never granted. *)

(** {1 Shim config file}

    The shim learns its jail root from a local file — first
    [$MASC_EXEC_SHIM_CONFIG] when set (used by tests and fixtures), else
    [/etc/masc-exec-shim.conf].  Format: one [key=value] per line, ['#']
    comments and blank lines ignored, keys and values trimmed.  Known
    keys:

    - [remote_root] (required) — absolute path of the playground jail
      root;
    - [env_allowlist] (optional) — comma-separated request-env names the
      shim will overlay (server-side copy of the endpoint allowlist);
      absent means no request env is accepted.

    [path] is optional: a [:]-separated list of absolute directories that
    replaces the payload [PATH] outright. It exists for endpoints whose tools
    live outside the fixed default -- an Apple [container] guest keeps [dune]
    under [/home/opam/.opam/5.5/bin] -- and it is the endpoint operator's
    statement (the file is endpoint-resident), never the wire's. An empty or
    relative entry is rejected.

    [env_file] is optional: the absolute path of a file declaring the
    payload's environment ({!endpoint_env}, grammar in {!parse_env_file}).
    The shim reads it for every request and refuses the request with
    [remote_ssh_shim_config_error] when it is not a regular file, cannot be
    read, is malformed, or fails {!refuse_endpoint_file}.

    [read_roots] and [write_roots] are optional: [:]-separated lists of
    absolute directories, read like [path]. They are the endpoint operator's
    granted roots for the Effect box ({!build_effect_box}); absent means none.
    The Effect box grants only what is named, and it must keep every Keeper
    to its own root, so the config is refused when it is read for any of these
    (RFC effect-mode-stays-inside-the-keeper-root D2 and D3; {!parse_config}
    lists them with the rest):
    a [read_roots] or [write_roots] entry that is [remote_root], holds it or
    lies inside it, which would hand one payload the whole jail or a Keeper's
    part of it; a [remote_root] that is, holds or lies inside a system read
    root ({!effect_system_read_roots}); a granted root under the shared tmp
    directory, or a [read_roots] entry under a [write_roots] entry, since
    every payload of the endpoint can write there; a [path] entry under a
    [write_roots] entry, for the same reason; a [path] entry outside the
    system read roots and [read_roots], since a program the box cannot read
    and execute fails every request before it starts; and an [env_file] under
    the shared tmp directory or a [write_roots] entry, since a payload could
    rewrite what the next one is given as its environment. Paths are compared
    as spelled (repeated slashes, [.] and [..] folded), not resolved. A request
    root that a link resolves under a system read root is refused when the
    request runs ({!build_effect_box}). A path value that holds a NUL byte is
    rejected: the kernel ends a path there.

    Unknown keys, duplicate keys, a missing/relative/empty [remote_root],
    a malformed [path], [read_roots] or [write_roots], a relative or empty
    [env_file] or [scratch_root], any of the refusals above, or a config
    path that is not a regular file, fails {!refuse_endpoint_file} or cannot
    be read are all rejected with [remote_ssh_shim_config_error] and the shim
    refuses to execute.  Only a
    regular file is read, and that and its owner and mode are decided before
    reading, so a FIFO at the path is refused rather than waited on.  An
    error names a key or a line number, never text from the file. *)

type config =
  { remote_root : string
  ; env_allowlist : string list
  ; payload_path : string list  (** [path=] entries, or {!default_payload_path}. *)
  ; env_file : string option  (** [env_file=], absolute; [None] when absent. *)
  ; scratch_root : string
    (** [scratch_root=] (absolute): where a boxed run gets its one writable
        directory, which is also the payload's HOME and TMPDIR and is removed
        after the run. Absent means {!Exec_ssh_protocol.default_scratch_root},
        where the microvm boot mounts the guest's in-memory filesystem. *)
  ; read_roots : string list
    (** [read_roots=] entries as written, absolute; [[]] when absent. *)
  ; write_roots : string list
    (** [write_roots=] entries as written, absolute; [[]] when absent. *)
  }

val jail_for_request
  :  config:config
  -> request:Exec_ssh_protocol.request
  -> (unit, Error.t) result
(** The jail one request runs in: its own root must sit inside the host's, and
    its cwd inside its own.

    Exposed so the composition is testable, not only the two halves. Those
    halves passed their tests while the dispatcher still judged every cwd
    against the host's single root, which is what made a second endpoint's own
    directory read as an escape. *)

val parse_config : string -> (config, Error.t) result
(** The config text as the shim reads it, or {!Error.Config_error}
    ([remote_ssh_shim_config_error]) with what is wrong. Besides a malformed
    line or value, it refuses what the Effect box could not keep to one Keeper (RFC
    effect-mode-stays-inside-the-keeper-root D2 and D3): a granted root that is
    [remote_root], holds it or lies inside it; a [remote_root] inside a system
    read root ({!effect_system_read_roots}); a granted root under the shared
    tmp directory; a [read_roots] entry under a [write_roots] entry; a [path]
    entry under a [write_roots] entry; a [path] entry outside the system read
    roots and [read_roots]; and an [env_file] under the shared tmp directory or
    a [write_roots] entry. An error names a key, a line or an entry's number,
    never a path from the file. *)

val render_config : config -> string
(** Serialize a decoded config, including the endpoint-owned tool path,
    environment file, scratch root and the granted roots that are declared.
    Bootstrap replaces the declared root and allowlist without erasing these
    host settings. It does not read its result again: a granted root that
    overlaps the root Bootstrap wrote is refused by the shim on every
    request, when it reads the config. *)

type endpoint_file_writers =
  | Its_group
  | Every_user
  | Its_group_and_every_user

type endpoint_file_refusal =
  | Owned_by of int  (** the file's owner uid: neither root nor the shim's *)
  | Writable_by of endpoint_file_writers  (** who besides the owner may write it *)

val refuse_endpoint_file :
  euid:int -> owner:int -> perm:int -> endpoint_file_refusal option
(** Why the config file or an env file with owner uid [owner] and permission
    bits [perm] is refused by a shim whose effective uid is [euid]; [None]
    when it may be read.  Whoever writes the config names the payload [PATH]
    and the env file, and whoever writes the env file sets every payload's
    environment, so the rule for both is sshd's StrictModes: the owner is
    root or [euid], and neither its group nor every user may write it.  An
    owner outside those two is reported first.  A file owned by the shim's
    own account passes, but that account runs the payloads and they can
    rewrite it: keep both files root-owned [0644]. *)

val read_config_file : string -> (config, Error.t) result
(** The config at a path through {!parse_config}.
    {!Error.Config_error} when the path is not a regular file, when
    {!refuse_endpoint_file} refuses its owner or mode (both decided before the
    file is read), or when it cannot be read.  The shim reads
    [$MASC_EXEC_SHIM_CONFIG] or [/etc/masc-exec-shim.conf] through it. *)

val read_env_file : string option -> (endpoint_env, Error.t) result
(** {!no_endpoint_env} for [None]; otherwise the named file through
    {!parse_env_file}.  {!Error.Config_error} when the path is not a
    regular file, when {!refuse_endpoint_file} refuses its owner or mode (both
    decided before the file is read), or when it cannot be read.  The error
    names the path, and the owner uid or the mode, as a number. *)

val payload_env :
  config:config ->
  base_env:(string * string) list ->
  request_env:(string * string) list ->
  ((string * string) list, Error.t) result
(** The environment one request's payload runs with: [config]'s [env_file]
    read and layered by {!synthesize_env} under [config]'s [path=] and
    [env_allowlist].  Exposed so the composition the dispatcher runs is
    testable, like {!jail_for_request}. *)

(** {1 The box} *)

val box_minimum_abi : int
(** The oldest Landlock ABI any box runs on: the one that added
    LANDLOCK_ACCESS_FS_TRUNCATE. Without it a direct truncate(2) passes a
    ruleset that refuses writes, so one Keeper could empty another Keeper's
    token file, and an observation any file its account may write. *)

val observe_supported : unit -> bool
(** Whether this kernel lets the shim box an Observe or Guest_local payload:
    Landlock ABI >= {!box_minimum_abi} and seccomp filtering, read through the
    syscalls themselves. Always [false] off Linux. *)

val effect_box_supported : unit -> bool
(** Whether this kernel lets the shim box an Effect payload: Landlock ABI >=
    {!box_minimum_abi}. The box is a Landlock ruleset alone and asks
    nothing of seccomp. Whether this host lets the shim create the ruleset is
    known when a request builds one ({!build_effect_box}). Always [false] off
    Linux. *)

val user_notif_supported : unit -> bool
(** Whether this kernel accepts [SECCOMP_FILTER_FLAG_NEW_LISTENER] (Linux
    >= 5.0). Observe uses a listener installed in the payload child and
    transferred to the supervisor, which records attempts it denies. This
    probe does not establish that the transfer channel can be prepared: its
    failure refuses the request before payload fork. The probe forks a
    throwaway child that tries
    to install an allow-all listener filter and exits without running a
    payload; the calling thread's own seccomp state is never touched
    (installing a filter can only add restrictions, so the flag cannot be
    probed in-process without a side effect that outlives the probe).
    Always [false] off Linux. *)

(** The box a payload runs in. *)
type box =
  | Observe_box
      (** Landlock: writes only under the run's scratch or to the verified
          /dev/null; seccomp: [socket(2)] answers EPERM. *)
  | Guest_local_box  (** seccomp: [socket(2)] answers EPERM; writes stay in the box. *)
  | Effect_box
      (** A Landlock allowlist: the request root, /tmp and the granted roots
          writable, the system read roots read-only, sockets left alone
          ({!build_effect_box}). *)
  | Terminal_box  (** [Effect_box] with /dev open, for a shell on a PTY. *)

type execution_plan =
  | Run_boxed of box
  | Refuse_observe_unsupported
  | Refuse_effect_unsupported

val plan_for_mode : supported:bool -> effect_supported:bool -> Exec_ssh_protocol.mode -> execution_plan
(** [Effect] gets the Effect box; [Observe], [Guest_local] and [Terminal] get theirs.
    There is no unboxed run: a box this kernel cannot build is a refusal.
    Pure, so the decision is pinned by a test on every host. *)

val effect_box_unsupported_code : string
(** [= "effect_box_unsupported"]: the [shim_error] of an Effect request
    refused because this host cannot build the box. *)

val effect_box_error_code : string
(** [= Error.code Error.Effect_box_error] ([= "effect_box_error"]): the
    [shim_error] prefix of an Effect request refused because a root of its box
    could not be granted. *)

(** {2 The Effect box}

    RFC effect-mode-stays-inside-the-keeper-root. Keepers on one endpoint run
    as one Unix account, each with its own GitHub token under its root. The
    Observe box grants "/" and takes writes away, which cannot hold a payload
    that has to write; the Effect box grants only what it names, so another
    Keeper's root is refused by the kernel. The parent builds the ruleset
    before the fork, so a root that cannot be granted is known while the
    request can still be refused with its reason; the child only puts it on,
    and a failure there is the ordinary setup failure. *)

val effect_system_read_roots : string list
(** What the box opens read-only besides the request root, /tmp and the
    granted roots. One list serves the box and the config check. A path this
    host does not have gets no rule. *)

type resolved_places = {
  writable : string -> bool;
      (** Under the shared tmp or a [write_roots] entry, as the paths resolve. *)
  inside_jail : string -> bool;
      (** The endpoint's [remote_root] itself or a path under it. *)
  above_jail : string -> bool;
      (** A directory that holds [remote_root]. *)
}

val resolved_places : jail:string -> write_roots:string list -> resolved_places
(** Where the paths of one request resolve to. A [remote_root] that is not
    on this host belongs to no place: both jail rules answer [false] for
    every path. {!run} has already refused such a request before it comes
    here. *)

val check_resolved_targets :
  places:resolved_places -> write_roots:string list -> read_roots:string list ->
  payload_path:string list -> env_file:string option -> (unit, Error.t) result
(** The config's rules read again on the resolved paths, when the request
    runs, before {!build_effect_box}. {!parse_config} compares spellings and
    cannot see a link in a parent directory; the program lookup follows links.
    So, of the entries that are on this host: no [write_roots] or [read_roots]
    entry may resolve inside [remote_root] or to a directory above it, where
    it would open another Keeper's root; no [read_roots] entry, [path] entry
    or the [env_file] may resolve under a [write_roots] entry or the shared
    tmp directory, where every payload of the endpoint can replace what the
    next one runs or is given; no [path] entry may resolve inside
    [remote_root] or to a directory above it, where every Keeper of the
    endpoint could plant a program. [Ok] when none does. [Error] carries
    {!Error.Effect_box_error} and names the key and the entry's number, never a
    path. Raises nothing: a path that is not on this host takes no part. *)

val check_resolved_program : places:resolved_places -> string -> (unit, Error.t) result
(** The program a lookup in [path] has found for the name the request gives
    without a slash, read again where it resolves. It may not resolve under a
    [write_roots] entry or the shared tmp directory, nor inside
    [remote_root]: a link in a clean directory can name a program where every
    Keeper can write or in another Keeper's root. [Ok] for a program that
    resolves elsewhere; [Error] carries {!Error.Effect_box_error} for one that
    does not resolve at all, as the lookup has just found it. The caller applies
    it to a looked-up program only: one the request names with a slash is the
    Keeper's own choice, and one that a shell or an interpreter the request runs
    looks up later is not read. *)

type effect_box = {
  ruleset : Unix.file_descr;
  absent_write_roots : int list;
}
(** One Effect request's box. [ruleset] is put on by the child and closed by
    the caller. [absent_write_roots] are the numbers, ascending, of the
    [write_roots] entries that are not on this host and so got no rule; []
    when the box holds every entry the config declares. *)

val build_effect_box :
  request_root:string -> read_roots:string list -> write_roots:string list ->
  (effect_box, Error.t) result
(** The ruleset of one Effect request, with every rule added: the system read
    roots and character devices, the request root, /tmp, then [write_roots]
    writable and [read_roots] read-only. The caller closes
    [effect_box.ruleset] once the child has put the box on.

    [Error] carries {!Error.Effect_box_error}. A root the config declares
    is named by its key and its entry's number, never its path. The system
    roots, the devices and /tmp are fixed names of this shim, not config
    text, and are named. Raises nothing else: a failed grant is an [Error].

    The request root and the roots the config declares are opened without
    following a link and must be directories: a link standing at one is
    refused, not followed, because a payload that can write its directory
    could point it at another Keeper's root. The system roots follow links,
    as a merged-/usr host needs. The request root is also refused when it
    resolves under a system read root, which the box opens to every payload.

    A [write_roots] entry that is not on this host gets no rule, is listed in
    {!effect_box.absent_write_roots}, and the box is still built: a guest has
    its build volume on one backend and not on another, while the host's
    config names it for both, and a write root only adds access. A [read_roots]
    entry that is not there is an [Error], since [path] may name the toolchain
    under it. *)

val effect_tmp_directory : string -> string option
(** The directory an Effect payload gets as TMPDIR, [.tmp] under its root,
    made [0700] when missing. [None] when it is not there and cannot be made,
    or when a file or a symlink stands at the path. *)

val effect_env :
  root:string -> ?tmpdir:string -> (string * string) list -> (string * string) list
(** The payload environment with HOME at the request root and TMPDIR at
    {!effect_tmp_directory}'s directory when there is one. Keepers on one
    endpoint share an account, and a HOME they all may write lets one
    Keeper's [.gitconfig] run a command inside another Keeper's box. *)

val child_boundary_of_ack : string -> Exec_ssh_protocol.execution_boundary
(** Decode the fixed child-owned status-pipe protocol: setup acknowledgement,
    exec failure after setup, setup failure, or a setup refusal attributed
    by the child to one of its own rules ("N" socket filter, "W" Landlock
    write ruleset). Empty/invalid/incomplete bytes mean unavailable
    evidence, never applied restrictions. *)

exception Sandbox_refused_socket
(** The child's seccomp socket filter could not be installed: the box did
    NOT apply. Raised in the forked child before exec, caught by {!spawn}
    and reported as the "N" acknowledgement. *)

exception Sandbox_refused_write
(** The child's Landlock write ruleset could not be installed: the box did
    NOT apply. Reported as the "W" acknowledgement. *)

type box_outcome =
  | Box_applied  (** Every requested rule applied. *)
  | Box_refused_no_new_privs  (** [PR_SET_NO_NEW_PRIVS] failed; no rule was tried. *)
  | Box_refused_write  (** The Landlock write ruleset could not be installed. *)
  | Box_refused_socket  (** The seccomp socket filter could not be installed. *)
(** What {!restrict_self} reports. The C stub returns these constructors as
    the integers 0..3 in this order, so the order is part of the contract
    with [enum shim_box_outcome] in observe_stub.c. *)

val restrict_self : string -> bool -> bool -> box_outcome
(** [restrict_self scratch deny_fs deny_net] puts the box on the calling
    process and everything it execs, for good: [no_new_privs], then the
    Landlock write ruleset when [deny_fs] (writes only under [scratch] and
    to the verified /dev/null; a link at [scratch] refuses the ruleset), then
    the seccomp socket filter when [deny_net]. The first step that fails ends
    the call and is the answer; the steps after it are not applied. Call it
    only in a forked child. Off Linux it raises [Unix.Unix_error ENOSYS]. *)

val scratch_env : scratch:string -> (string * string) list -> (string * string) list
(** The payload environment with HOME and TMPDIR pointing at the scratch. *)

val remove_scratch : string -> unit
(** Removes the scratch of a boxed run with everything in it. A child does it
    with the run's own box on, so nothing outside the scratch is removed,
    wherever a name in it leads by then. What cannot be removed stays. Off
    Linux there is no box, and only an empty scratch is removed. *)

val trace_request : mode:Exec_ssh_protocol.mode -> plan:string -> string list -> unit
(** [trace_request ~mode ~plan argv] adds one line for a request to the trace:
    [requests.log] in the directory [masc-shim-<uid>] of the temporary
    directory. Payloads run as this user and may change what stands at these
    names at any time. The line goes into a directory and a file of this user
    that were judged by themselves, never through a link, or it is left out.
    Never raises on a trace it cannot write. *)

(** {1 Standard descriptors} *)

type standard_descriptor =
  | Standard_input
  | Standard_output
  | Standard_error

val closed_standard_descriptors : unit -> standard_descriptor list
(** The standard descriptors of this process that name no open file, in
    descriptor order; empty when all three are open. Read with [fstat], so a
    closed one is one that answers [EBADF]. A shim run reads its request
    from fd 0, writes to fds 1 and 2, and wires its payload's standard
    descriptors from pipes it opens; a closed one would hand its number to
    one of those pipes. *)

val closed_standard_descriptor_exit_code : int
(** [3]: the exit code of a shim run started while
    {!closed_standard_descriptors} is not empty. Nothing is written, since
    stderr may be the closed one. Distinct from the shim's other exits:
    [0] after the payload's trailer, [1] after a shim-failure trailer and
    [2] for usage. *)

val reserve_missing_standard_descriptors : unit -> unit
(** Fill closed standard descriptors with close-on-exec null descriptors.
    Call once at detached agent startup before opening other descriptors.
    Already-open standard streams retain their original destinations. *)

(** {1 Entry points} *)

val probe : unit -> Exec_ssh_protocol.probe
(** The shim identity.  Its semantic-version major is derived from
    {!Exec_ssh_protocol.protocol_version}, which is the compatibility value
    checked by the SSH runner. [source_identity] is
    {!Source_identity.current}. [capabilities] carries
    {!Exec_ssh_protocol.observe_capability} exactly when {!observe_supported}
    is true on this host, {!Exec_ssh_protocol.effect_box_capability} exactly
    when {!effect_box_supported} is, and
    {!Exec_ssh_protocol.interactive_stdin_capability} for this build's
    interactive input contract. *)

val main : unit -> unit
(** [masc-exec-shim --probe] prints {!probe} via
    {!Exec_ssh_protocol.render_probe} and exits [0];
    [masc-exec-shim --serve SOCKET UID:GID] and
    [masc-exec-shim --serve-vsock UID:GID] reserve missing standard
    descriptors and run the guest agent ({!Shim_agent.main} or
    {!Shim_agent.main_vsock}). With no arguments runs [run], or exits
    {!closed_standard_descriptor_exit_code} before reading anything when
    {!closed_standard_descriptors} is not empty; anything else prints usage
    and exits [2]. *)
