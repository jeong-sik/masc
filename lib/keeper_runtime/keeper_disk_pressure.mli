(** Observation-only filesystem-space facts.

    This module never admits, delays, pauses, or rejects Keeper work. It
    records actual typed [ENOSPC] failures, probes filesystem capacity via
    POSIX [statvfs(2)], and projects an observational health classification
    for [/health?full=1]. *)

type disk_snapshot =
  { path : string
  ; filesystem : string
  ; total_bytes : int
  ; used_bytes : int
  ; available_bytes : int
  ; capacity_percent : float
  ; available_percent : float
  ; mounted_on : string
  }

type snapshot_result =
  | Snapshot of disk_snapshot
  | Probe_error of string

(** Observational disk health classification. Never used to gate, throttle,
    or reject Keeper work. *)
type health_status =
  | Healthy
  | Low_space
  | Critical_space
  | Exhausted_enospc
  | Probe_unavailable

val low_space_available_pct : float
val critical_space_available_pct : float
val critical_space_available_bytes : int
val enospc_recent_window_sec : float

(** How much room one measured filesystem has left, by the thresholds above.
    The host health classification and every other reader of a snapshot
    share this one cut. *)
type space_level =
  | Roomy
  | Low
  | Critical

val space_level : disk_snapshot -> space_level

(** [statvfs(2)] on exactly [path]: no walk to an existing parent and no
    cached probe. A missing or unreadable path is a [Probe_error]. *)
val probe_directory : string -> snapshot_result

val health_status_to_string : health_status -> string
val classify_health :
  ?now:float ->
  enospc_observations:int ->
  last_enospc_ts:float option ->
  snapshot_result ->
  health_status

val note_exception : ?site:string -> exn -> unit
(** Record and log only typed [Unix_error (ENOSPC, _, _)]. *)

val snapshot_ttl_sec : float
(** How long one [statvfs(2)] probe is reused. *)

type reading =
  { health : health_status
  ; probe_error : string option
  ; used_half_percents : int option
      (** The used share counted in half-percent steps, rounded down. A
          reader that rounds the share to a whole percent, or compares it
          with a whole-percent threshold, sees a change only across a step. *)
  ; enospc_observations : int
  }
(** What a reader of {!snapshot_json} would notice changing: the
    classification, a probe failure, the used share and the count of
    [ENOSPC] failures. Byte counts that move within a step are left out, so
    comparing two readings does not report every write. *)

val reading_of_snapshot :
  ?now:float ->
  enospc_observations:int ->
  last_enospc_ts:float option ->
  snapshot_result ->
  reading

val reading : ?now:float -> masc_root:string -> unit -> reading
(** Probe [masc_root] (reusing a probe younger than {!snapshot_ttl_sec}) and
    read the recorded [ENOSPC] failures. *)

val equal_reading : reading -> reading -> bool

val reset_for_tests : unit -> unit
val observation_fields : unit -> (string * Yojson.Safe.t) list
val snapshot_json : ?now:float -> masc_root:string -> unit -> Yojson.Safe.t
(** The observation of [masc_root] for a reader that polls, reusing a probe
    younger than {!snapshot_ttl_sec}. The cache keeps the probe that ended
    last, so a probe that started first and ended last replaces a newer
    value. A reader that must see a value measured after a given moment uses
    {!measure}. *)

(** Why {!observation.health} is not {!Healthy}. *)
type status_reason =
  | Low_disk_space
  | Critical_disk_space
  | Disk_probe_unavailable
  | Storage_space_exhausted_enospc

type observation =
  { masc_root : string
  ; health : health_status
  ; status_reasons : status_reason list
  ; enospc_total : int  (** [ENOSPC] failures since the process started. *)
  ; last_enospc_ts : float option
  ; filesystem : snapshot_result
  }

val operator_action_required_of_health : health_status -> bool

val measure : masc_root:string -> unit -> observation
(** Probe [masc_root], or its nearest existing parent, now. It neither reads
    nor fills the probe cache, so the answer is measured during the call. *)

val observation_to_json : observation -> Yojson.Safe.t
(** The JSON {!snapshot_json} answers. *)
