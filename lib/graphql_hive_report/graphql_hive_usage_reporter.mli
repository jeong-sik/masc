(** Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4): a
    bounded buffer of usage records in memory and the fiber that sends them
    to Hive.

    - {b Collect.} {!add} only queues what a request gives; it never waits
      on the network or computes. A full buffer drops its oldest record and
      counts it as "buffer full". Each interval first turns the queued items
      into records with [prepare], outside the lock.
    - {b Send.} Every interval one batch of the oldest records, at most
      {!Graphql_hive_usage_report.max_report_bytes}, goes out.
    - {b 200} with [{id, operations: {accepted, rejected}}] summing to the
      batch: [accepted] count as sent, [rejected] as "Hive rejected".
      Any other 200 body: the batch is gone (Hive took it), its records count
      as "result unknown", and sending stops until the process restarts.
    - {b No response, 5xx}: the batch returns to the front of the buffer and
      goes again next interval; a return that overflows drops the oldest and
      counts them as "buffer full". An answer over {!max_answer_bytes} is
      judged by its status: a 200 is "result unknown", other statuses as
      below.
    - {b 429}: the batch returns to the front of the buffer and sending waits
      out a cooldown before the next attempt — at least the response's
      [Retry-After] header (delta-seconds or IMF-fixdate) when present, and
      capped exponential backoff ([60s], [120s], ..., capped at [3600s]) on
      consecutive 429s, resetting on a non-429 outcome or a new token record.
      Ticks during cooldown still prepare queued items but skip batch
      serialization and HTTP POST. After 429 the shutdown does not send.
    - {b 413}: the batch is halved, front half first; when a half fails, every
      unsent half returns in order. 413 for one record stops.
    - {b Anything else} stops with the batch returned. Every interval the
      [hive_usage] record is read; another record resumes.
    - The token is never logged and never put in a status. *)

type settings =
  { endpoint : string  (** [usage_url], a slash, the target *)
  ; usage : Graphql_hive_settings.usage
  }

val enabled : Graphql_hive_settings.t option -> settings option
(** [Some] only when the target and every layer 3 key read. Otherwise no
    buffer exists; {!Graphql_hive_settings.problems} already names the key. *)

val max_answer_bytes : int
(** The most of Hive's answer body read: a 200 is a few counts, a 400 a list
    of schema errors. *)

(** Why the last batch goes again next interval. *)
type retry =
  | No_response of Masc_http_client.failure
      (** No pool, no connection, no answer in time, or a broken exchange. *)
  | Server_error of int

type stop =
  | Refused of
      { status : int
      ; body : string  (** cut *)
      }
  | Answer_too_large of
      { status : int
      ; limit : int
      }
  | Not_sent of Masc_http_client.failure
      (** The HTTP client refused the request before sending it. *)
  | Unreadable_answer of
      { body : string
      ; reason : string
      }
  | Count_mismatch of
      { accepted : int
      ; rejected : int
      ; records : int
      }

type 'stamp mode =
  | Sending
  | Retrying of retry
  | Rate_limited  (** 429 at the last send *)
  | Waiting_for_token of string
      (** The [hive_usage] record stopped reading after start; why. *)
  | Stopped_until_new_record of
      { stamp : 'stamp
      ; stop : stop
      }
  | Stopped_until_restart of stop

type counts =
  { sent : int
  ; buffer_full : int
  ; hive_rejected : int
  ; result_unknown : int
  }

(** A send that did not end in a counted 200. *)
type failure =
  | Will_retry of retry
  | Quota_exceeded  (** 429 *)
  | Stopped of stop

type failed =
  { at : float
  ; failure : failure
  }

(** What the operator's Hive status read shows of layer 3 (RFC §3.4,
    "상태"). Counts start at 0 with the process; [started_at] says from
    when. When the mode is [Retrying], [Rate_limited] or a stop,
    [last_failure] is the answer that put it there: nothing is sent while
    stopped. *)
type status =
  { started_at : float  (** when this buffer began to collect *)
  ; mode : unit mode
  ; counts : counts
  ; buffered : int  (** as {!buffered} *)
  ; oldest_unsent_at : float option
        (** when the oldest record Hive has not taken entered the buffer,
            the batch being sent included; [None] when there is none *)
  ; last_success_at : float option  (** the last counted 200 *)
  ; last_failure : failed option
  }

(** Where the server's layer 3 stands, for the status read. The server
    installs it once; the status itself stays in the buffer. *)
type running =
  | Not_started  (** the engine is not ready yet, or layer 3 is off *)
  | Token_unread of string
      (** the [hive_usage] record did not read at start, so there is no
          buffer; why *)
  | Started of (unit -> status)
  | Ended of Graphql_hive_fiber.ended
      (** the sending fiber died by an exception: requests no longer add and
          nothing is sent until a restart *)

val install_running : running -> unit
val running : unit -> running

type ('item, 'stamp) t

val create :
  capacity:int ->
  max_bytes:int ->
  prepare:('item -> Graphql_hive_usage_report.record option) ->
  yield:(unit -> unit) ->
  read_token:(unit -> 'stamp Graphql_hive_publisher.token) ->
  same_stamp:('stamp -> 'stamp -> bool) ->
  post:
    (headers:(string * string) list ->
     body:string ->
     (Masc_http_client.response, Masc_http_client.failure) result) ->
  request_id:(unit -> string) ->
  now:(unit -> float) ->
  (('item, 'stamp) t, string) result
(** Reads the token once: without a [hive_usage] record there is no buffer,
    and the error says why. [capacity] bounds the buffer in items and
    [max_bytes] in bytes: what {!add} gives for an item, and the size of its
    operation and map entry once it is a record. Past either the oldest goes and
    counts as "buffer full". The batch being sent and the items being
    prepared are outside both. [prepare] gives [None] for an item that
    makes no record; [yield] runs before each item is prepared. [now] is the
    clock of {!status}. *)

val add : ('item, 'stamp) t -> bytes:int -> 'item -> unit
(** [bytes] is the text the item holds. An item over the whole byte bound is
    not kept and counts alone as "buffer full". *)

val tick : ('item, 'stamp) t -> 'stamp mode option
(** One interval: prepare, read the record, then send at most one batch
    (with its halves after a 413). If the send raises, the unsent records
    return to the buffer first. [Some mode] when the mode changed kind, or
    a stop came back after a new record: one log line per change, not per
    retry. *)

val shutdown : ('item, 'stamp) t -> unit
(** The last send: one batch, unless stopped, after a 429 or without a token.
    {!buffered} is then how many records were not sent. *)

val mode : ('item, 'stamp) t -> 'stamp mode
val counts : ('item, 'stamp) t -> counts
val buffered : ('item, 'stamp) t -> int
(** Items and records waiting, the batch being sent and the items being
    prepared included. *)

val status : ('item, 'stamp) t -> status

val failure_to_string : failure -> string
(** Hive's answer text in it is already cut; never holds the token. *)

val mode_to_string : 'stamp mode -> string
(** For the log; never holds the token. *)
