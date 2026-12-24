(** Relay connection types and cursors over the request context. *)

val page_info_typ :
  (Graphql_request_context.ctx, Graphql_relay_fields.Relay.page_info option) Graphql_relay_fields.Schema.typ

val make_timed_id_key_codec :
  prefix:string -> (float * string) Graphql_relay_connection.key_codec

val make_connection_typ :
  prefix:string -> ?total_count_doc:string ->
  (Graphql_request_context.ctx, 'a option) Gql_field_error.Schema.typ ->
  (Graphql_request_context.ctx, 'a Graphql_relay_connection.connection option) Gql_field_error.Schema.typ

val in_cursor_order :
  codec:'k Graphql_relay_connection.key_codec -> key_of:('a -> 'k) -> 'a list -> 'a list

val keyset_connection_field :
  doc:string -> name:string -> codec:'c Graphql_relay_connection.key_codec ->
  key_of:('a -> 'c) -> map_node:('a -> 'b) ->
  conn_typ:(Graphql_request_context.ctx, 'b Graphql_relay_connection.connection option) Gql_field_error.Schema.typ ->
  items:('src -> 'a list) -> (Graphql_request_context.ctx, 'src) Gql_field_error.Schema.field

val task_history_connection_typ :
  (Graphql_request_context.ctx, Graphql_task_history.connection option) Gql_field_error.Schema.typ
