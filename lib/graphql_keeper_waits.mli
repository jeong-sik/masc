(** What a Keeper waits for: its waiting rows, async requests, and Board attention. *)

type async_worker_ownership = Keeper_msg_async.worker_ownership =
  | Runtime_owned
  | Disk_only_ownership_unknown
[@@deriving enumerate]

type async_inventory_failure =
  | Aif_invalid_base_path
  | Aif_invalid_caller
  | Aif_invalid_request_id
  | Aif_caller_mismatch
  | Aif_directory_rejected
  | Aif_directory_read_failed
[@@deriving enumerate]

val async_inventory_failure_of :
  Keeper_msg_async.active_inventory_store_error -> async_inventory_failure * string option

type async_request_row = {
  ar_entry : Keeper_msg_async.opened Keeper_msg_async.record;
  ar_ownership : async_worker_ownership;
  ar_now : float;
}

type async_requests_ready = {
  arr_requests : async_request_row list;
  arr_record_errors : int;
}

val async_requests_observation_typ :
  (Graphql_request_context.ctx, [ `AsyncRequestsObservation ]) Gql_field_error.Schema.abstract_typ

val async_observation_as_ready :
  async_requests_ready ->
  (Graphql_request_context.ctx, [ `AsyncRequestsObservation ]) Gql_field_error.Schema.abstract_value

val async_observation_as_unavailable :
  async_inventory_failure * string option ->
  (Graphql_request_context.ctx, [ `AsyncRequestsObservation ]) Gql_field_error.Schema.abstract_value

val keeper_board_attention_typ :
  (Graphql_request_context.ctx, Keeper_board_attention_status.t option) Gql_field_error.Schema.typ

val read_readable_keeper :
  ?submit:(name:string -> (unit -> 'a) -> 'a) -> name:string ->
  Graphql_request_context.live_ctx -> string -> (unit -> 'a) -> ('a, Gql_field_error.t) result

val keeper_waiting_inventory_typ :
  (Graphql_request_context.ctx, Server_keeper_waiting_inventory.keeper_summary option) Gql_field_error.Schema.typ
