(** What a Keeper's Memory commit log ([<keeper>.memory-log.jsonl]) says for
    the memory health row: the newest Librarian commit time and the facts the
    Keeper held after each hour's last commit. A historical time outside
    RFC 3339 contributes the row's delta but cannot date a success or
    displace an hour from the trend. *)

type facts_at_hour =
  { recorded_at : float  (** [at] of the hour's last committed line *)
  ; facts : int  (** facts held after that commit *)
  }

val trend_hours : int
(** 168, a week of clock hours. *)

type skipped_rows
(** Undecodable complete commit log rows encountered in one scan. *)

val skipped_rows_message : skipped_rows -> string
(** Count, first byte offset and error category, without any log contents. *)

type t =
  { last_success_at : float option
  ; facts_by_hour : facts_at_hour list
      (** Oldest first, one point per clock hour with a committed line from
          any cause, over the {!trend_hours} hours that end with the newest
          such hour. *)
  ; read_error : string option
      (** A failed inspection or read of the commit log. *)
  ; skipped_rows : skipped_rows option
      (** [None] when the latest inspection did not skip complete rows.
          Readable commits after a skipped row still contribute to the trend. *)
  }

val read : keepers_dir:string -> keeper_id:string -> t
(** Read the Keeper's commit log and project its hourly fact trend. A missing
    commit log returns no commits and no read error. Match the snapshot
    count to the last scanned revision. If the two cannot be aligned, or
    the snapshot is missing and a contiguous log from an empty starting
    balance cannot be established, the hourly list is empty. The last
    dated success and any skipped-row report remain available. A gap in
    commit sequence numbers or adoption of a different snapshot prevents
    the newer count from being projected onto earlier lines. *)

val within : now:float -> facts_at_hour list -> facts_at_hour list
(** The points in the {!trend_hours} clock hours that end with [now]'s hour.
    A point after [now]'s hour is left out too. *)

val facts_by_hour_to_json : facts_at_hour list -> Yojson.Safe.t
(** An array of [{"recorded_at", "facts"}] objects in the order given. *)
