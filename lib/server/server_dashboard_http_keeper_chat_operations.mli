(** HTTP adapter for Keeper chat operation reads and queued-only mutations. *)

type get_route =
  | Operation_list of { keeper_name : string }
  | Direct_requests of { keeper_name : string }
      (** [GET /api/v1/keepers/:receiver/chat/direct-requests?peer=:sender&cursor=].
          Requires private read access to both Keepers. Returns admitted request
          IDs, creation times and current states, without request or reply
          content. An absent [cursor] starts at the newest request. Accepted
          indexing responses have their own schema and no page data. The
          caller and both grants are checked again before publishing. *)
  | Operation_exact of
      { keeper_name : string
      ; raw_operation_id : string
      }
  | Chat_events of { keeper_name : string }
      (** [GET /api/v1/keepers/:name/chat/events?operation_id=&since_seq=&since_offset=&limit=]:
          one operation's journal as written, paged over seq and byte
          offset, reasoning included. *)
  | Turn_events of { keeper_name : string; raw_turn_ref : string }
      (** [GET /api/v1/keepers/:name/turns/:turn_ref/events], same cursors,
          keyed by the durable autonomous turn reference. *)

(** [retry-preparation] requires the exact GET response's preparation_wait
    expected_revision and execution_digest; it does not pause the Keeper. *)
type mutation =
  | Edit
  | Move_to_end
  | Cancel
  | Retry_preparation

type mutation_route =
  { keeper_name : string
  ; raw_operation_id : string
  ; mutation : mutation
  }

val get_permission : get_route -> Masc_domain.permission
(** The capability a read needs where the router has no Keeper to judge; a
    path that names a Keeper is judged by [Private_read] in the router
    instead. Operation reads are [CanReadState]. [Chat_events] and
    [Turn_events] are [CanAdmin]: the journal carries reasoning in full. *)

(** What a missing journal means for an operation the store may hold. *)
type missing_journal =
  | Nothing_journaled_yet  (** Queued or Running: an empty page is the truth. *)
  | No_journal_for_settled_operation
      (** Terminal row, no file. The server cannot tell the retention sweep
          from a fail-open append that never created the file or an
          operation older than journaling, so the message claims no cause.
          Served as 410 with the [journal_pruned] code — the client's contract
          for "nothing to reload" — never as an empty page. *)
  | Unknown_operation  (** No row: 404. *)

val classify_missing_journal : Keeper_owner.Chat_operation.state option -> missing_journal

val chat_events_page :
  operation_id:string ->
  since_seq:Keeper_chat_event_log.replay_position ->
  redact_text:(string -> string) ->
  Keeper_chat_event_log.page ->
  Yojson.Safe.t
(** Body of the v2 events response: [{schema; operation_id; events; has_more;
    next_since_seq; next_since_offset}] for a page
    {!Keeper_chat_event_log.page_of_rows} served. [events] are the page's
    journal lines in journal order (which is seq order: one publisher fiber
    writes them). Each typed event first passes through
    {!Keeper_chat_events.public_content} with [redact_text], then is encoded
    by {!Keeper_chat_event_log.journaled_event_to_json}. Protocol keys, enum
    values, correlation identities, sequence and timestamp remain unchanged;
    content leaves receive the same second layer as live SSE projection.
    [next_since_seq] is the position to feed back, in its response spelling
    ({!Keeper_chat_event_log.replay_position_to_yojson}): the seq of the last
    event returned, or [since_seq] itself when the page is empty — [null]
    when that was the whole journal. [next_since_offset] is the page's
    [next_offset]: the byte offset just past the last event returned, or the
    request's own offset when the page is empty. A client feeds both back
    together.

    On the request side [since_seq] is absent for the whole journal and a
    non-negative integer otherwise
    ({!Keeper_chat_event_log.replay_position_of_wire}); [since_offset] is
    absent to read from the first row and a non-negative integer otherwise
    ({!Keeper_chat_event_log.page_start_of_wire}); [limit] is admitted in
    [1..Keeper_chat_event_log.page_max_limit]. A negative or non-integer
    field is 400 [invalid_input]. An offset past the complete rows is 400
    [since_offset_past_rows], one that does not start a row is 400
    [since_offset_inside_row], and a pair whose halves did not come from one
    page — the row before the offset already past [since_seq], the row at it
    not past [since_seq], or an offset sent with no [since_seq] — is 400
    [cursor_mismatch] ({!Keeper_chat_event_log.cursor_refusal_to_wire}). Only the rows the page needs are
    decoded; a corrupt one among them is 503 [journal_corrupt], and a foreign
    persisted epoch is 409 [journal_unsupported_version]. Exposed so the
    wire contract is tested without an HTTP listener. *)

type turn_state = Turn_running | Turn_ended
(** Whether the turn was running when its page read began. *)

val turn_events_page :
  turn_ref:Ids.Turn_ref.t ->
  turn_state:turn_state ->
  since_seq:Keeper_chat_event_log.replay_position ->
  redact_text:(string -> string) ->
  Keeper_chat_event_log.page -> Yojson.Safe.t
(** [masc.keeper_turn_events.v1], with [turn_ref] instead of [operation_id]
    and [turn_state] ("running" or "ended"). An [ended] page holds every row
    the turn wrote past the cursor. With [follow=true], a read of a running
    turn with nothing past the cursor waits up to 8 s for a row or the
    turn's end, then answers an empty [running] page. *)

val get_route : string -> get_route option
val mutation_route : string -> mutation_route option

val handle_get
  :  direct_request_index:Server_keeper_direct_request_index.t
  -> credential_request:Httpun.Request.t
  -> Mcp_server.server_state
  -> Httpun.Request.t
  -> Http_reqd.t
  -> get_route
  -> unit

val handle_mutation
  :  Mcp_server.server_state
  -> Httpun.Request.t
  -> Http_reqd.t
  -> mutation_route
  -> string
  -> unit

module For_testing : sig
  val direct_requests_page_of_request
    :  receiver:string
    -> can_read:(string -> bool)
    -> can_publish:(receiver:string -> peer:string -> bool)
    -> read:(sender:Keeper_identity.Keeper_id.t
             -> before:Keeper_direct_request_history.cursor option
             -> limit:int
             -> (Server_keeper_direct_request_index.observation, Keeper_chat_operation_store.error) result)
    -> Httpun.Request.t
    -> (Httpun.Status.t * Yojson.Safe.t, Httpun.Status.t * string) result
  (** The permission, query and response logic used by the HTTP handler.
      [read] is called only after both Keepers pass the admission check.
      [can_publish] is called after the read, including for an accepted
      indexing response, and before responding with any per-pair result. *)

  val public_operation_json :
    redaction:Keeper_secret_redaction.t -> Keeper_owner.Chat_operation.t -> Yojson.Safe.t
  (** The HTTP operation projection, including source redaction provenance. *)

  val absent_operation_response :
    keeper_name:string -> Keeper_owner.Chat_operation.Operation_id.t -> Httpun.Status.t * Yojson.Safe.t
  val invalid_input_response : string -> Httpun.Status.t * Yojson.Safe.t
  val command_error_response :
    Keeper_owner_registry.command_error -> Httpun.Status.t * Yojson.Safe.t
  val page_failure_response :
    Keeper_chat_event_log.page_failure -> Httpun.Status.t * Yojson.Safe.t
  (** Actual response projection used by HTTP handlers: fixed public values and
      a server-generated incident ID; typed causes remain operator diagnostics. *)

  val events_page_of_request
    :  path:string
    -> Httpun.Request.t
    -> string
    -> (Yojson.Safe.t, Httpun.Status.t * string) result
  (** The two steps the [Chat_events] route is: read the query
      ([operation_id], [since_seq], [since_offset], [limit]) and serve that
      page from the journal's complete rows, without redaction. The failure
      is the response status and its [error] code. The handler composes the
      same two functions over the rows it read, so a cursor this answers on
    cannot be dropped between the query and the page. *)

  val no_journal_for_settled_operation_message : operation_id:string -> string
  (** The 410 message for {!No_journal_for_settled_operation}: names the
      operation and its ended state, claims no cause. *)

  val parse_mutation_body
    :  mutation
    -> string
    -> (Yojson.Safe.t option, string) result
end
