(** Layer 3 of RFC the-registry-knows-who-reads-each-field (§3.4): a
    bounded buffer of usage records in memory and the fiber that sends them
    to Hive.

    - {b Collect.} {!add} never waits on the network. A full buffer drops
      its oldest record and counts it as "buffer full".
    - {b Send.} Every interval one batch of the oldest records, at most
      {!Graphql_hive_usage_report.max_report_bytes}, goes out.
    - {b 200} with [{id, operations: {accepted, rejected}}] summing to the
      batch: [accepted] count as sent, [rejected] as "Hive rejected".
      Any other 200 body: the batch is gone (Hive took it), its records count
      as "result unknown", and sending stops until the process restarts.
    - {b No response, 5xx, 429}: the batch returns to the front of the
      buffer and goes again next interval; a return that overflows drops the
      oldest and counts them as "buffer full". After 429 the shutdown does
      not send.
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

type stop =
  | Refused of
      { status : int
      ; body : string  (** cut *)
      }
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
  | Rate_limited  (** 429 at the last send *)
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

type 'stamp t

val create :
  capacity:int ->
  read_token:(unit -> 'stamp Graphql_hive_publisher.token) ->
  same_stamp:('stamp -> 'stamp -> bool) ->
  post:
    (headers:(string * string) list ->
     body:string ->
     (Masc_http_client.response, Masc_http_client.failure) result) ->
  request_id:(unit -> string) ->
  'stamp t
(** [capacity] bounds the buffer; the batch being sent is outside it. *)

val add : 'stamp t -> Graphql_hive_usage_report.record -> unit

val tick : 'stamp t -> unit
(** One interval: read the record, then send at most one batch (with its
    halves after a 413). If the send raises, the unsent records return to
    the buffer first. *)

val shutdown : 'stamp t -> int
(** Sends one batch unless stopped or after a 429, and returns how many
    records were not sent. *)

val mode : 'stamp t -> 'stamp mode
val counts : 'stamp t -> counts
val buffered : 'stamp t -> int
(** Records waiting, the batch being sent included. *)

val mode_to_string : 'stamp mode -> string
(** For the log; never holds the token. *)
