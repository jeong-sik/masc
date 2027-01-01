(** Admin-only durable observations of exact-output work, including original
    domain work executed through an Addon. Input/output values are exact.
    A logical lane identity does not select or enable a current executor. *)

(** A run's lane. Verifier reviews have separate Task and Goal registries and
    are excluded here, including on replay. *)
type lane =
  | Librarian
  | Hitl_auto_judge
  | Board_attention
  | Candle_appraiser

val run_lane : lane -> Lane_run_identity.t
(** Logical identity of the original observation, independent of its current
    executor or model configuration. *)

val lane_id : lane -> string
(** Wire/storage key of {!run_lane}. *)

val lane_of_standalone : Standalone_lane.t -> lane option
(** Projects the job's identity through {!lane_of_run_lane}. *)

val lane_of_run_lane : Lane_run_identity.t -> lane option
(** [None] for Verifier, which has its own registries, and for
    [Librarian_memory], [Workspace_memory_curator] and
    [Workspace_memory_reader], which have no per-question runs. [Librarian] is the working-context pass. *)

type outcome =
  | Succeeded
  | Cancelled
  | Failed of
      { code : string
      ; detail : string
      }

val server_restarted_code : string
(** The [Failed] code of a run the server found still running when it
    restarted and closed on replay. Replay does not know which slot the run
    had reached, so such a run names none. *)

type persistence_state =
  | Not_persisted
  | Durability_unknown

type persistence_failure =
  { detail : string
  ; state : persistence_state
  }

(** Token usage of one run's answering provider attempt, as the provider's
    own response parser reported it. [input_tokens] is the inclusive prompt
    total (it already counts the cache components); [cost_usd] is a
    provider-reported charge, [None] when the wire carried none. [None] on
    the status field means the run's transport reported no usage at all
    (CLI slot, vendor-system-one judging, or a body without a usage report).
    Each captured HTTP visit in [slot_observations] can also carry its own
    report, including on a rejected predecessor. A run's answering usage
    refers to the same generation as its answering visit. *)
type usage = Agent_core.Types.api_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  ; cost_usd : float option
  }

type completion_origin = Producer | Restart_replay
(** [Restart_replay] describes only the observation fiber lost at restart,
    never the original durable domain request or a producer terminal. *)

type run_status =
  | Running
  | Completed of
      { outcome : outcome
      ; origin : completion_origin
      ; elapsed_s : float option
          (** [None] means the original duration was not measured. *)
      ; output : Yojson.Safe.t
      ; selected_slot : string option
      ; usage : usage option
      }
  | Completion_persistence_failed of
      { intended_outcome : outcome
      ; elapsed_s : float option
          (** [None] means the original duration was not measured. *)
      ; output : Yojson.Safe.t
      ; selected_slot : string option
      ; usage : usage option
      ; failure : persistence_failure
      }

type run_input = Exact_input of Yojson.Safe.t

type payload_read_error =
  | Source_unavailable of string
  | Missing_registration
  | Missing_completion
  | Invalid_payload of string
      (** The run's payload file is not the size or SHA-256 its row recorded,
          or is not JSON. *)
  | Snapshot_changed

type payload_availability =
  | Available
  | Not_loaded
  | Unavailable of payload_read_error

val payload_read_error_to_string : payload_read_error -> string
val input_to_yojson : run_input -> Yojson.Safe.t
val slot_observations_to_json : Exact_lane_slot_observation.t list -> Yojson.Safe.t

type run =
  { run_id : string
  ; lane : lane
  ; actor : string
  ; started_at : float
  ; input : run_input
  ; status : run_status
  ; slot_observations : (Exact_lane_slot_observation.t list, string) result option
      (** [None]: no retained slot observations. [Error]: diagnostic metadata
          is unreadable; the original run's outcome/output remain intact. *)
  ; input_availability : payload_availability
  ; output_availability : payload_availability option
      (** [None] only while [Running]. Every terminal status states whether
          its output could be read, without changing the recorded outcome. *)
  }

type t

type completion_error =
  | Unknown_run
  | Invalid_selected_slot
  | Invalid_elapsed_duration
  | Persistence_failed of persistence_failure

val completion_error_to_string : completion_error -> string

(** Current-only durable registry with the closed [run_input] contract. The log
    row records a run's identity and outcome and the size and SHA-256 of its
    input and output; the values are in [<log dir>/<payload_dirname>/<run_id>/]
    [input-<sha256>.json] and [output-<sha256>.json]. *)
val storage_filename : string

val payload_dirname : string
(** Payload ownership is scoped to the same storage generation as the log.
    Replay cleanup never traverses a different generation's payload root. *)

val with_payload_removals
  :  t
  -> root:string
  -> (unit -> 'a)
  -> 'a * (string -> bool)
(** [with_payload_removals t ~root read] returns [read ()] and the names
    this registry actually removed from its own payload root during that
    read. Any registration overlapping the read rules the id out, even
    one already writing when the read began. The end of the observation
    and entry to registration share one lock. A missing path, a failed
    removal or a startup cleanup does not count. No lock spans [read]. *)

val max_completed_retained : int
(** How many completed runs survive a replay, PER LANE. Running entries are
    kept regardless, so this bounds finished work only; the bound is applied
    within each lane so the busiest lane (librarian) cannot evict the
    quietest lane's history (compaction fires only on a capacity refusal —
    lane audit W8).

    Derived from the page size of the surface that reads this store rather than
    copied from the sibling registries, which retain 64 and have no paging UI.
    A test pins that relation. *)

val compact_retained_log : t -> Run_registry_core.live_compaction_result
(** Stream-compact the live log under the registry mutation lock so evicted
    completed entries and superseded rows are removed without disturbing
    active [Running] entries, retained completions, or verified retired pairs.
    Live evictions also invoke this in batches of [max 1 (max_completed_retained / 10)]
    evictions. *)

val cut_replay_log : execute:bool -> string -> Run_registry_core.cut_report
(** Deployment-time store cut for {!storage_filename}. See
    {!Run_registry_core.Make.cut_replay_log}. *)

type payload_sweep_counts =
  { examined_root_entries : int
  ; unlinked_entries : int
  ; removed_run_directories : int
  ; failed_root_entries : int
  }
(** [unlinked_entries] counts successful descriptor-relative unlinks, including non-directory
    entries and symlinks; it is not a byte or regular-file count.
    [removed_run_directories] counts successful descriptor-relative directory removals separately.
    A failed root entry is counted once, including a partially removed directory;
    successful effects before its failure remain in the other counters. The directory of a run
    whose row names a file that is not in it is one too: nothing is removed there, because the
    row's digest may be damaged and the file no row names may be the one it meant. *)

type payload_sweep_status =
  | Not_attempted
  | Replay_not_trusted
  | Root_absent
  | Root_unavailable
  | Swept of payload_sweep_counts
  | Sweep_scope_failed of payload_sweep_counts
(** [Replay_not_trusted] means the existing replay gate refused cleanup.
    [Root_absent] means the root lookup observed [ENOENT]; [Root_unavailable]
    means lookup or listing failed and the existing warning identifies it.
    [Swept] visited the listed root entries. It opened neither the directory of
    a retired run nor that of a run whose completion its producer recorded; a
    file that an earlier attempt to complete such a run left behind stays until
    the run is evicted. Nonzero [failed_root_entries] means
    partial failure, not a successful complete cleanup. [Sweep_scope_failed]
    preserves the completed traversal's counts if root-scope settlement fails;
    this is a root resource failure, not another failed root entry. *)

type startup_observation =
  { replay : Run_registry_core.replay_status
  ; payload_sweep : payload_sweep_status
  }

val startup_observation : t -> startup_observation
(** Immutable observation of this instance's construction/replay and startup
    payload sweep. A pure read: no filesystem, replay, cleanup or payload read.
    Later mutations do not update it. Compaction success is not observed by
    this contract; neither replay EOF nor sweep completion proves compaction.
    [create] records [Not_attempted], even when given a persistence path. *)

val create : ?path:string -> unit -> t
val replay : string -> t
(** Startup sweep binds the payload root and the run directories it opens
    through no-follow descriptors. Unreferenced leaf links in them are
    unlinked, never traversed. The
    existing typed replay gate and retained digest names remain authoritative.
    This per-pass binding is not a boot lease or atomic inode-conditional unlink. *)

val register_running
  :  t
  -> run_id:string
  -> lane:lane
  -> actor:string
  -> started_at:float
  -> input:run_input
  -> unit
(** Raises [Invalid_argument] when [run_id] is not one path segment. *)

val mark_completed
  :  t
  -> run_id:string
  -> outcome:outcome
  -> elapsed_s:float
  -> selected_slot:string option
  -> ?usage:usage
  -> ?slot_observations:Exact_lane_slot_observation.t list
  -> output:Yojson.Safe.t
  -> unit
  -> (unit, completion_error) result
(** Record an observation-plane completion without taking ownership of the
    caller's primary lifecycle. Persistence failures are returned rather than
    raised. The durable core entry remains [Running], while [get]/[list_runs]
    expose [Completion_persistence_failed] with an explicit durability state;
    callers never silently present a terminal run as still executing. The
    completion has [origin=Producer] and [elapsed_s=Some elapsed_s]. A replay
    interruption has [origin=Restart_replay] and no measured duration. Unknown
    duration is never zero and must not enter latency or finish-time statistics.
    The labelled [selected_slot] argument forces every producer to state its lane
    attribution. It names the last bound HTTP attempt, or the successful CLI
    slot after HTTP exhaustion. Vendor System One runs before either and leaves
    it [None]; its provenance remains in [output]. Blank slot identities are
    rejected.

    [usage] is the answering attempt's provider-reported token counts; omit it
    when the run's transport produced none (CLI slot, vendor judging, missing
    wire report). Non-finite or negative measured duration is rejected. *)

val mark_completed_unmeasured
  :  t
  -> run_id:string
  -> outcome:outcome
  -> selected_slot:string option
  -> ?usage:usage
  -> ?slot_observations:Exact_lane_slot_observation.t list
  -> output:Yojson.Safe.t
  -> unit
  -> (unit, completion_error) result
(** Record the actual producer terminal when its original duration was not
    measured, including a retained terminal recovered after restart. Records
    [Producer] and [elapsed_s=None]; observer/retry wall clocks cannot supply
    the missing duration. Persistence and slot validation match [mark_completed].
    This is an unconditional observation write, not durable reconciliation. *)

val list_runs : t -> run list

val get : t -> run_id:string -> run option

(** Called after a registry mutation is durable/in-memory-visible. The server
    installs an SSE broadcast of the changed run kind; tests and library-only
    users keep the no-op default. *)
val change_observer_fn : (unit -> unit) Atomic.t

type global_install_error = Already_installed

val global : unit -> t
val install_global : t -> (unit, global_install_error) result
