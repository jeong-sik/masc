(** Relay schema common to ordinary, recursive and streaming connections. *)
module Schema = Gql_field_error.Schema
module Relay = Graphql_relay_connection

val page_info : unit -> ('ctx, Relay.page_info option) Schema.typ

val edge_fields :
  ('ctx, 'a option) Schema.typ -> ('ctx, 'a Relay.edge) Schema.field list

val edge :
  prefix:string ->
  ('ctx, 'a option) Schema.typ ->
  ('ctx, 'a Relay.edge option) Schema.typ

val page_fields :
  edge_typ:('ctx, 'a Relay.edge option) Schema.typ ->
  page_info_typ:('ctx, Relay.page_info option) Schema.typ ->
  edges:('row -> 'a Relay.edge list) ->
  page_info:('row -> Relay.page_info) ->
  ('ctx, 'row) Schema.field list
(** The mandatory pair. Other metadata belongs to each connection. *)

val counted_fields :
  ?total_count_doc:string ->
  edge_typ:('ctx, 'a Relay.edge option) Schema.typ ->
  page_info_typ:('ctx, Relay.page_info option) Schema.typ ->
  unit ->
  ('ctx, 'a Relay.connection) Schema.field list
