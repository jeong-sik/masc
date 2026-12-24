(** Wire codecs of how full a Keeper's context was at each recorded turn. *)

(** {1 Keeper Turn Records ([Query.keeperTurnRecords])} *)

type turn_usage_scope =
  | Usage_per_request
  | Usage_turn_total
  | Usage_conversation_cumulative
  | Usage_scope_unavailable

type turn_input_provenance =
  | Input_measured_request
  | Input_context_estimate
  | Input_agent_held_context

type turn_record_row = {
  absolute_turn : int;
  input_tokens : int option;
  usage_scope : turn_usage_scope;
  input_provenance : turn_input_provenance option;
  context_window : int option;
  provider_context_window : int option;
}

type keeper_turn_records = {
  keeper : string;
  skipped_rows : int;
  rows : turn_record_row list;  (** Oldest first, as the server sends them. *)
}

val keeper_turn_records_path : keeper:string -> limit:int -> string
(** [GET /graphql] with the generated query. The Keeper name is trimmed and
    [limit] is clamped to the server's [1..500]. *)

val decode_keeper_turn_records :
  Yojson.Safe.t -> (keeper_turn_records, string) result

val turn_record_context_fill : turn_record_row -> float option
(** The record's measured context fill (input / window), under the rule the
    server applies to a keeper's newest record: per-request usage, input
    provenance [measured_request] or [agent_held_context], the provider window else the configured
    one, and input not above that window. [None] for every other record. *)
