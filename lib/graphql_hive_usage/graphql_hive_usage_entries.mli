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
  max_entries:int ->
  max_query_bytes:int ->
  on_problem:(problem -> unit) ->
  Graphql_hive_coordinates.schema ->
  t
(** At most [max_entries] keys; the oldest key goes first. A query longer
    than [max_query_bytes] is counted every time it succeeds; its failure is
    kept under the SHA-1 of its key, at most [max_entries] of them.
    [on_problem] hears each problem when it is computed, not when a kept
    one is found again. *)

val entry :
  t ->
  query:string ->
  operation_name:string option ->
  variables:Graphql_hive_coordinates.variables ->
  Graphql_parser.document ->
  (Graphql_hive_usage_report.entry, problem) result
(** [document] is [query] parsed. *)

val cached : t -> int
(** How many keys are kept. *)
