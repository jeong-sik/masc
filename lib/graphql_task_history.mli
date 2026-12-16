(** [Task.history]: one Task's change history as a Relay connection
    (relay.dev/graphql/connections.htm), read by {!Task.History_page}.

    - Each edge's cursor continues the read after its event, and
      [pageInfo.endCursor] is the last edge's cursor.
    - The read looks one event past the page, and [pageInfo.hasNextPage]
      says whether it found one. When that event cannot be read, the page is
      read again at its own size, and a full page says [hasNextPage] true.
      The next page reads on from its last event. It holds the problem if
      the failure is still there; if the failure has passed, it is read as
      usual and may be empty.
    - When the read fails before it has [first] events, the page holds the
      [problem], no edges and no next page, even when some of its events
      were read. A page of [first] = 0 holds the problem when the event
      after its position cannot be read.
    - The problem is not a field error. Relay copies a later page's
      connection fields onto the connection it merges that page into, so a
      client that fails to load a later page keeps the edges it holds and
      reads why it stopped.
    - A request this field cannot run is a {!refusal}; the caller turns it
      into a field error. *)

type problem =
  | Source_changed
      (** The cursor does not fit the stores as they are now: a dated file it
          counts on was rewritten, truncated or removed by retention, or the
          cursor is of another Task or workspace. A store that changes during
          the read ends here too. Reading again from the first page reads the
          stores as they are then. *)
  | Invalid_event of { file : string; offset : int }
      (** [file] holds a row that is not a valid event. [offset] is the row's
          first byte, or its last byte when the row does not end in a
          newline. The read checks every row on its way, so the row may be
          another Task's. *)
  | Invalid_layout of { entry : string }
      (** [entry] in a dated store is not a dated directory or file. *)
  | Source_unavailable  (** A store could not be read. *)

type connection =
  { edges : Task.History_page.event Graphql_relay_connection.edge list
  ; page_info : Graphql_relay_connection.page_info
  ; problem : problem option
  }

type refusal =
  | Negative_first
  | Not_a_history_cursor  (** [after] is not a cursor a history read wrote. *)
  | Not_a_history_task  (** The Task id is blank or has surrounding spaces. *)

val refusal_message : refusal -> string

val read :
  config:Workspace.config ->
  task_id:string ->
  first:int ->
  after:string option ->
  (connection, refusal) result

val connection_typ :
  page_info_typ:
    ('ctx, Graphql_relay_connection.page_info option) Gql_field_error.Schema.typ ->
  ('ctx, connection option) Gql_field_error.Schema.typ
(** Makes [TaskHistoryConnection] and the types under it. The GraphQL library
    keeps one type per name, so a schema calls this once. *)
