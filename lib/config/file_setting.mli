(** Settings that runtime.toml alone feeds and every consumer reads at each
    use. A default is in the runtime.toml this build carries
    ({!Shipped_runtime_toml}). The rows of {!Keeper_runtime_setting_registry}
    hold the range of each: the loader refuses a file with a value outside it,
    so a reader returns the value as it is. *)

type 'a t = private
  { store_name : string  (** Its name in the boot store; no environment variable feeds it. *)
  ; toml_key : string
  ; read : unit -> 'a
  }

val read : 'a t -> 'a

(** {1 What a turn carries} *)

val own_board_posts_max : int t
(** How many of the Keeper's own newest Board posts the world observation
    carries; [0] carries none. The Board event collector leaves out posts the
    Keeper wrote itself, so without them a Keeper never sees what it published
    and can post the same content every cycle: 23 of 26 posts in one hour were
    near-duplicates in production. Relevance and novelty stay the model's
    decisions; there is no dedup gate. *)

val fleet_messages_max : int t
(** How many unaddressed workspace announcements the world observation carries;
    [0] carries none. A person's Keeper is also shown at most this many
    mentions. *)

val own_calls_per_turn : int t
(** Individual calls shown in each recent turn. The first, last and latest
    refusal each get a place. The ledger and refusal counts stay complete. *)

val minimum_own_calls_per_turn : int

val own_turns_max : int t
(** How many recent turns supply this Keeper's own actions and how many
    earlier admissions are searched for a repeated work event. [0] disables
    both. The shipped depth is ten. An action turn renders at a median 1.6 KB. *)

val checkpoint_save_min_interval_sec : float t
(** Minimum seconds between mid-turn [After_tool_results_appended] and
    message-appending [After_context_injection] checkpoint writes; [0.0] writes
    at every boundary. Turn close, [After_assistant_collected] (including open
    tool calls), input-wait changes and rejected-response drops always write. *)

val redact_account_names : bool t
(** Whether account names mined from Keeper secret files (a [user:] login in a
    GitHub hosts.yml) are masked in chat text and tool output. Tokens and
    passwords are always masked ([Keeper_secret_redaction.credential_shaped_key]).
    Off as shipped: the miner reads every [key: value] line of a secret file,
    so a GitHub account name, public in every repository address, came back as
    [REDACTED] throughout chat prose. *)

(** {1 Approvals} *)

val approval_wait_sec : float t
(** Seconds to wait in chat. With [0.0], Patchbay questions for people go
    to the Gate and ordinary chat questions wait for the operator. *)

val approval_late_window_sec : float t
(** Seconds to answer after timeout and, separately, to use that answer.
    [0.0] disables late answers for newly timed-out waits. *)

val judge_max_concurrent : int t
(** Automatic approval judgements that run at once for one Keeper. They do not
    block the Keeper. *)

val judge_thinking_blocks : int t
(** How many of the Keeper's newest [thinking] blocks the judge is given; [0]
    gives none. Thinking was 51% of the bundle's message blocks when measured
    (23.2 kB of 85.6 kB), and it is also where a Keeper writes down the limits
    it set itself, which the judge has cited when it refused. The newest are
    kept because a limit is the one it just wrote down. *)

val judge_stderr_bytes : int t
(** Bytes of a refused observe run's stderr tail kept on the approval row for
    the judge. The refusal is the last thing a program reports, and the row is
    durable while a program can print megabytes before it. *)

val judge_reads_instructions_and_results : bool t
(** Off by default. When enabled, approval and patch judges can read the turn's
    tool results and the inputs of Skill, listing and attached service calls.
    Media questions can include calls since reader setup. The approval judge
    also receives Keeper and group instructions and the description of a tool
    whose effect the host does not know. A judge can use another provider. *)

(** {1 Starting Keepers} *)

val keeper_retry_sec : int t
(** Seconds before a Keeper that did not start with the server is tried
    again. *)

(** {1 Records} *)

val task_archive_retention_days : int t
(** Days a finished task stays in the live backlog before the maintenance pass
    moves it to [tasks-archive.json]. The archive takes the task before the
    backlog drops it ([Workspace_gc.archive_terminal_tasks]), and a task that
    is not finished stays whatever its age. *)

val checkpoint_history_retained : int t
(** Past checkpoints of a session kept beside the canonical one. Each is a
    whole checkpoint, 111 MB on a live Keeper, and one dashboard checkpoint
    request decodes every one beyond the newest, which is what caps the
    range. *)

val completion_review_retention_days : int t
(** Days the record of a completion review stays after its verdict reached the
    Task: the record, the original it reviewed and its folder under
    [verifier-executions]. A review that has not ended that way stays whatever
    its age. The verdict and its reason stay in the [verdicts] ledger, but task
    history does not read that one: once the Task ledger has dropped the verdict
    too, it answers [not_observed]. Among 5,272 reviews kept from 2026-11-15 to
    2026-12-30, no folder was written more than 7.4 hours after it was made. *)

val webhook_retention_days : int t
(** Days a webhook stays in the inbox after it, or a repeat of it, last
    arrived. Until then its body can be read and a repeat is known as one. The
    daily pass removes it, so it can stay up to a day longer, and one that
    still waits to be routed, or to be read by a Keeper, stays whatever its
    age. From 2026-12-16 to 2026-12-27 Keepers used a stored webhook in 27,171
    tool calls: two came more than seven hours after it arrived, and both were
    refused. *)

(** {1 Cleaning up what Keepers leave behind} *)

val cleanup_interval_sec : float t
(** Seconds between two passes. One pass goes over every Keeper when either
    kind of cleanup is on. A changed value holds after the wait under way. *)

val cleanup_builds : bool t
(** Whether Dune build folders ([_build]) unused for a while are removed inside
    the running microVM of a resting Keeper. A [.masc-keep-build] file beside
    one keeps it. *)

val cleanup_builds_retention_sec : float t
(** A build folder is removed when its newest entry is older than this. *)

val cleanup_remote : bool t
(** Whether entries directly under a [remote_ssh] Keeper's work root that
    nobody touched for a while are removed on that endpoint. An entry with a
    commit the remote does not have or a stash, one whose name starts with a
    dot and one a live process uses are kept; uncommitted and untracked files
    are not. *)

val cleanup_remote_retention_sec : float t
(** An entry is removed when every file in it is older than this, by the later
    of its mtime and ctime. *)

val cleanup_remote_timeout_sec : float t
(** Seconds one Keeper's cleanup may run on the endpoint. Past it the endpoint
    stops: what is removed stays removed, and the rest waits for the next pass.
    The sweep holds the Keeper's cleanup reservation until it returns, so the
    shipped value stays in minutes. A report run over the three largest review
    roots (700 to 2,400 entries) took 1 to 2 s, and each git repository it
    inspects can add a 20 s ls-remote. *)
