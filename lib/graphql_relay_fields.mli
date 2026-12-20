(** Edge schema shared by connections with different metadata. *)
val edge :
  prefix:string ->
  ('ctx, 'a option) Gql_field_error.Schema.typ ->
  ('ctx, 'a Graphql_relay_connection.edge option) Gql_field_error.Schema.typ
