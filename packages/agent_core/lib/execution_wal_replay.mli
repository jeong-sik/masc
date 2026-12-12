(** Ordered replay of the frames after WAL metadata. The file driver owns
    the committed limit and any index under construction. Only [finish] at
    a batch boundary returns the accumulated events. *)

type t
type pending_event
type failure = Execution_batch_validation.failure

val start
  :  correlation_id:Execution_event.Correlation_id.t
  -> first_offset:int64
  -> committed_seq:int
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

(** On success return the last sequence and events in reverse scan order. *)
val finish : t -> boundary -> (int * Execution_event.t list, failure) result

(** Construct the footer described by a begin frame, for writing or
    comparison only. Callers must validate the sequence range and the
    digest of the actual events independently. *)
val footer_of_header : Execution_batch_validation.header -> Execution_batch_validation.footer

val batch_begin_to_string : Execution_batch_validation.header -> string
val batch_commit_to_string : Execution_batch_validation.footer -> string
