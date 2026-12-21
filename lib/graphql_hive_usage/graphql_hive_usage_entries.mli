(** The map entries requests produced, kept by request shape (RFC
    the-registry-knows-who-reads-each-field §3.4, "좌표"). [!] coordinates
    depend on which variables are set, so the key is the document text, the
    operation name and the set variable names. A repeated key costs one
    lookup. Safe to call from several domains. *)

type problem =
  | Collect_failed of Graphql_hive_coordinates.error
      (** The collector does not follow a document the server validated. *)
  | No_coordinates  (** See {!Graphql_hive_usage_report.entry}. *)

val problem_to_string : problem -> string

type t

val create :
  max_entries:int -> max_query_bytes:int -> Graphql_hive_coordinates.schema -> t
(** At most [max_entries] keys; the oldest key goes first. A query longer
    than [max_query_bytes] is counted every time and not kept. *)

val entry :
  t ->
  query:string ->
  operation_name:string option ->
  variables:(string * Yojson.Safe.t) list ->
  Graphql_parser.document ->
  (Graphql_hive_usage_report.entry, problem) result
(** [document] is [query] parsed; [variables] are the request's, before
    coercion. *)

val cached : t -> int
(** How many keys are kept. *)
