(** [Task.history]: one Task's changes, newest first, as a Relay connection
    (relay.dev/graphql/connections.htm). They are {!Task.History}'s, the ones
    [masc_task_history] answers with. *)

type connection

val read :
  config:Workspace.config ->
  task_id:string ->
  first:int ->
  after:string option ->
  (connection, string) result
(** The error is for the caller: a page or a cursor this field does not take,
    or a ledger that does not read, whose cause is logged. *)

val connection_typ :
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  ('ctx, connection option) Gql_field_error.Schema.typ
(** Makes [TaskHistoryConnection] and the types under it. The GraphQL library
    keeps one type per name, so a schema calls this once. *)
