(** Ordered replay of the frames after WAL metadata. The file driver owns
    the committed limit. Only [finish] at a batch boundary releases the
    accumulated events and optional physical index to the caller. *)

type t
type pending_event
type failure = Execution_batch_validation.failure

(** Persistent locations for indexed reads and exact append retries.
    Locations retain frame identity, never the raw event payload. *)
module Index : sig
  type t
  type location

  val empty : t

  val location
    :  seq:int
    -> frame_offset:int64
    -> next_offset:int64
    -> payload_digest:string
    -> payload_length:int
    -> location

  val add : t -> location -> t
  val find : t -> int -> location
  val offset : location -> int64
  val seq : location -> int
  val matches : location -> Execution_wal_frame.t -> bool
end

type scan_mode =
  | Rebuild_durable_index
  | Read_only_events

val start
  :  correlation_id:Execution_event.Correlation_id.t
  -> first_offset:int64
  -> committed_seq:int
  -> mode:scan_mode
  -> t

val offset : t -> int64

type step =
  | Advanced of t
  | Decode of pending_event

(** Process the next checksummed frame. An event must be decoded and
    accepted before another frame can advance its batch. *)
val step : t -> Execution_wal_frame.t -> (step, failure) result

val payload : pending_event -> string
val accept : pending_event -> Execution_event.t -> (t, failure) result

(** Complete the pending event, then advance over complete frames already
    present in [following], starting at the end of that event. Stop before
    the first split frame. The caller resumes file I/O at [offset].
    Process each footer and begin frame in order, even within a window. *)
val decode_window
  :  pending_event
  -> following:string
  -> check:(unit -> unit)
  -> decode:(string -> (Execution_event.t, string) result)
  -> (t, failure) result

type boundary =
  | End_of_store
  | Incomplete_frame

(** Return the last sequence, the completed index and events in reverse
    scan order. Snapshot scans skip indexing and return [Index.empty]. *)
val finish : t -> boundary -> (int * Index.t * Execution_event.t list, failure) result

(** Read the physical event inventory, checking frame, batch and envelope
    identities. Payloads remain JSON. No index or executable event escapes. *)
val fold_stored
  :  correlation_id:Execution_event.Correlation_id.t
  -> first_offset:int64
  -> limit:int64
  -> string
  -> init:'a
  -> f:('a -> seq:int -> Yojson.Safe.t -> 'a)
  -> (int * 'a, failure) result

(** Construct the footer described by a begin frame, for writing or
    comparison only. Callers must validate the sequence range and the
    digest of the actual events independently. *)
val footer_of_header : Execution_batch_validation.header -> Execution_batch_validation.footer

val batch_begin_to_string : Execution_batch_validation.header -> string
val batch_commit_to_string : Execution_batch_validation.footer -> string
