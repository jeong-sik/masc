(** The physical frame shared by append, recovery and read-only replay.
    This module neither opens a file nor decides which bytes are committed. *)

type kind =
  | Metadata
  | Batch_begin
  | Event_record
  | Batch_commit

val header_size : int

type header = private
  { kind : kind
  ; payload_offset : int64
  ; next_offset : int64
  ; payload_length : int
  ; payload_digest : string
  }

(** Decode a complete header at [offset] within an exclusive [limit].
    [Ok None] means the payload extends past the limit. *)
val decode_header : offset:int64 -> limit:int64 -> string -> (header option, string) result

type t = private
  { kind : kind
  ; payload : string
  ; payload_offset : int64
  ; next_offset : int64
  ; payload_digest : string
  }

(** Check the returned bytes even after the large-frame streaming pass. *)
val verify : header -> string -> (t, string) result

(** Verify one complete frame from an immutable, already owned byte string.
    Like [feed_stored_payload], this needs no Eio scheduler. *)
val read_stored : offset:int64 -> limit:int64 -> string -> (t, string) result

val feed_stored_payload : Agent_core_sha256.ctx -> string -> Agent_core_sha256.ctx

val sha256_raw : string -> string
val encode_header_with_digest : kind -> payload_length:int -> string -> string
val encode : kind -> string -> string

(** Feed the length-prefixed payload into the enclosing batch's digest. *)
val feed_payload_digest : Agent_core_sha256.ctx -> string -> Agent_core_sha256.ctx

(** Hash the same length-prefixed bytes for a batch containing one event.
    A payload larger than one input window retains its cooperative yields. *)
val single_payload_digest : string -> Agent_core_sha256.t
