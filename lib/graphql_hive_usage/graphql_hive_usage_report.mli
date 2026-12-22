(** The usage report Hive takes, as data (RFC
    the-registry-knows-who-reads-each-field §3.4). No I/O here.

    The shape follows [@graphql-hive/core] 0.24.0, the client the RFC pins:
    [esm/client/usage.js:94-110] (one operation), [:118-126] (one map entry),
    [:150-158] (the body), [:142-148] (the [x-usage-api-version: 2] header),
    [esm/client/agent.js:61] ([Authorization: Bearer]), and Hive's Usage
    Report JSON Schema (the-guild.dev/graphql/hive/docs/api-reference/
    usage-reports, read 2026-12-22): a map entry has at least one field, a
    client has both name and version, no other keys. *)

(** Both headers or none: the reference client sends a client only when it
    has both ([usage.js:437-445]). Only {!client_of_headers} makes one, so
    each value is within its bound, valid UTF-8, and free of control
    bytes. *)
type client = private
  { name : string
  ; version : string
  }

val client_name_header : string
(** [x-graphql-client-name]: the name header masc's own clients send. *)

val client_version_header : string
(** [x-graphql-client-version] *)

val client_name_headers : string list
(** [x-graphql-client-name], then [graphql-client-name] ([usage.js:412]). *)

val client_version_headers : string list
(** [x-graphql-client-version], then [graphql-client-version] ([usage.js:413]). *)

val client_of_headers : max_bytes:int -> (string -> string option) -> client option
(** Reads a request's client as the reference does ([usage.js:414-446]): for
    each of name and version the first header in its list that the request
    carries, and a client only when both are there. [header] looks one name
    up. masc also asks each value to be at most [max_bytes] long, valid
    UTF-8, and without a control byte (below 0x20, or 0x7F); if either is
    not, the request has no client, as when a header is missing. *)

val client_bytes : client -> int
(** The name's and the version's length, which a record weighs on top of its
    document. *)

type entry
(** A map entry: what a document read, under its key. *)

type record
(** One executed operation, ready to report. *)

val entry :
  request_operation_name:string option ->
  document:Graphql_parser.document ->
  coordinates:string list ->
  entry option
(** [None] when [coordinates] is empty: Hive refuses a map entry without
    fields, and a valid operation selects at least one field.

    The map entry is {!Graphql_hive_normalize.document}, the operation name
    and [coordinates]. The name is the request's, else the first operation's
    in the document, else ["anonymous"] ([usage.js:179-180]). An entry
    depends on these three only, so a cache can keep it.

    The map key is the SHA-1 hex of the entry itself (normalized text, name
    and sorted coordinates). The reference client hashes the document AST
    and keeps the first request's coordinates ([usage.js:407-408]); masc
    counts [!] coordinates per request, so one document can have several
    entries and the key has to tell them apart. Within a report the key
    joins an operation to its map entry. *)

val record :
  entry ->
  timestamp_ms:int ->
  duration_ns:int ->
  errors_total:int ->
  client:client option ->
  document_id:string option ->
  record
(** [document_id] is the persisted document id the request named, sent as
    [persistedDocumentHash]. The operation then carries no [client], as in
    the reference ([usage.js:260-267]): Hive reads the client's name and
    version from the id's first two parts.

    The operation is [ok] when [errors_total] is [0]. Hive takes
    [errorsTotal] up to {!max_errors_total}; a larger count is sent as that
    bound. *)

val timestamp_ms : record -> int
val max_errors_total : int

val key : record -> string
(** Its map entry's key. *)

val operation_bytes : record -> int
(** What its operation adds to {!body}, measured once when it was made. *)

val entry_bytes : record -> int
(** What its map entry adds to {!body}: once per key in a body, measured
    once when the entry was made. *)

val max_report_bytes : int
(** 15 MB less 64 KiB for the body's own braces and counts: Hive refuses
    larger reports. *)

val body : record list -> string
(** The version 2 report: [size], [map] and [operations]. *)

val request_headers : token:string -> request_id:string -> (string * string) list
(** [Authorization], [Content-Type], [X-Usage-API-Version: 2] and
    [X-Request-Id]. *)

(** What a [200] answer says. *)
type answer =
  | Counted of
      { accepted : int
      ; rejected : int
      }
  | Unexpected of string
      (** Not [{"id": string, "operations": {"accepted": n, "rejected": n}}]
          with exactly those keys and counts of zero or more; the reason. *)

val read_answer : string -> answer
