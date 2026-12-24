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

type scan
(** A journal observation bound to its Keeper. *)

val scan : keepers_dir:string -> keeper_id:string -> scan
(** Capture the journal before consulting the snapshot. *)

val finish : scan -> t
(** Resolve the captured segment against the available snapshot. A newer
    commit can confirm the closing balance without extending the segment.
    Only {!read} updates the retained observation used on read failure. *)

val read : keepers_dir:string -> keeper_id:string -> t
(** Read the Keeper's commit log and project its hourly fact trend. A missing
    commit log returns no commits and no read error. Use the ordinary
    stock of the exact snapshot named by the tail, a confirmed one-step
    replay whose reconstructed bytes match the journal, or the stock
    proved by a linked successor. If an equal or newer revision lacks
    that evidence, a contiguous journal rooted in empty memory can
    supply its own counts. A conflicting replay base
    never justifies applying the pending line. An unreadable or absent
    snapshot also requires an independently known empty opening.

    Only the newest segment linked by sequence, revision and snapshot
    digests can contribute. Adoption and compaction start a new segment.
    No earlier balance is inferred across a contradictory addition,
    removal or reobservation of an ordinary fact. Zero means
    the Keeper held no ordinary facts. Read errors, skipped rows and the
    last dated success are independent of the available counts. *)

val within : now:float -> facts_at_hour list -> facts_at_hour list
(** The points in the {!trend_hours} clock hours that end with [now]'s hour.
    A point after [now]'s hour is left out too. *)

val facts_by_hour_to_json : facts_at_hour list -> Yojson.Safe.t
(** An array of [{"recorded_at", "facts"}] objects in the order given. *)

val recent_inline
  :  keepers_dir:string
  -> keeper_id:string
  -> limit:int
  -> ((int * (Librarian_log.commit * int, Librarian_log_store.undecodable) result) list, string) result
(** Read the last [limit] committed or undecodable records in journal order
    on the caller's I/O worker. Each pair holds its byte offset and either
    the decode error or a commit with ordinary effects and the number of
    ordinary facts retained through that change. [Error _] when the journal
    or the snapshot that anchors those numbers cannot be read, or the two
    contradict each other. *)
