(** The runtime history's rows, kept between reads.

    A one-pass read went through every Keeper's [decisions.jsonl] and every
    cost day file the window touched. Kept, each file is read whole the first
    time and afterwards only the rows it gained
    ({!Dated_jsonl.fold_file_appended_entries_result}); a rotated or rewritten
    file is read again from its start. Each read drops the rows that left the
    window, so a reading equals what a one-pass read at the same moment
    gives. A decision log last written before the window starts is not
    opened and not kept ({!Model_inference_metrics_reader.written_before_window});
    once written again it is read from its start.

    The value is immutable: {!refresh} returns a new one. *)

open Model_inference_metrics_entry

type t

val empty : t

type reading =
  { entries : raw_entry list  (** One per inference, decisions and costs merged. *)
  ; cost_read : cost_read_result
  ; decision_read : (unit, decision_read_error) result
  }

val refresh : base_path:string -> now:float -> window_minutes:int -> t -> t * reading
(** Read what the files gained since [t] read them, and answer the window
    that ends at [now]. A decision log that does not read this time keeps what
    it said before and makes the reading [Decision_files_unreadable].

    The reading is physically the one before it while the files gained only
    rows it does not count and no row left the window, so what a caller
    computed from it still holds. *)

val next_change : t -> window_minutes:int -> after:float -> float option
(** The first instant after [after] at which a kept row leaves the window, a
    kept decision log with rows that carry no time or a log that did not read
    leaves it, or a kept cost day file leaves its date range, so the answer
    changes with no write. *)

val max_cached_windows : int
(** Maximum [(base_path, window_minutes)] entries kept in the shared LRU. *)

val max_cached_staleness_s : float
(** Maximum age of a shared kept entry before it is dropped on access. *)

type shared_reading =
  { observed_at : float
  ; kept : t
  ; reading : reading
  }

val load_shared : base_path:string -> window_minutes:int -> now:float -> fallback:t -> t
(** Load the kept state for [(base_path, window_minutes)] when fresh and at or
    before [now], or [fallback] otherwise. *)

val peek_shared : base_path:string -> window_minutes:int -> t option
(** Zero-I/O peek of the most recently stored kept state for
    [(base_path, window_minutes)], regardless of staleness TTL. *)

val install_shared_observer : (base_path:string -> window_minutes:int -> unit) -> unit
(** Register a process-wide observer called after a shared refresh stores new
    kept rows. *)

val refresh_shared :
  ?name:string ->
  ?fallback:(float * t) ->
  base_path:string ->
  window_minutes:int ->
  now:float ->
  unit ->
  shared_reading
(** Refresh [(base_path, window_minutes)] through the shared LRU at the exact
    supplied [now], serialized per workspace across windows without sharing
    live-clock single-flight entries (so historical or mock timestamps never
    leak to live readers). *)

val refresh_shared_now :
  ?name:string ->
  ?fallback:(float * t) ->
  base_path:string ->
  window_minutes:int ->
  unit ->
  shared_reading
(** Live-clock counterpart to {!refresh_shared}. Uses two-stage single-flight
    coalescing before pool submission plus per-workspace serialization across
    windows, sampling {!Time_compat.now} when the flight runner starts so
    concurrent live callers share one scan and one [observed_at]. *)

module For_testing : sig
  val reset_shared : unit -> unit
  (** Clear the process-wide shared kept LRU. *)

  val with_refresh_hook :
    (base_path:string -> window_minutes:int -> unit) -> (unit -> 'a) -> 'a
  (** Observe each underlying shared refresh immediately before {!refresh}
      scans disk; restores the previous hook on return or exception. *)
end
