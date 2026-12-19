(** Keeper chat history for the dashboard: the tail window and the exact pages. *)

val keeper_chat_history_json :
  Workspace.config -> string ->
  (Yojson.Safe.t, Server_keeper_chat_history_read.error) result
(** Body for [GET /chat/history]: the chat-store tail window plus every
    autonomous turn retention still holds. Every row carries a stable [id]:
    a chat-store row carries its message id, and an autonomous row one built
    from its turn id. *)

(** Which rows a page carries. [Broadcasts_hidden] leaves out fleet broadcasts
    that name no Keeper ({!Keeper_chat_store.is_unaddressed_broadcast}). *)
type broadcasts =
  | Broadcasts_shown
  | Broadcasts_hidden

val keeper_chat_history_page_json :
  broadcasts:broadcasts -> ?max_total:int -> Workspace.config -> string ->
  cursor:Keeper_chat_history_page.cursor option ->
  (Yojson.Safe.t, Keeper_chat_history_page.error) result
(** Exact direct-conversation pages in append order. The v2 envelope's
    [next_cursor] is an opaque descriptor/offset/anchor identity, or null when
    exhausted. Row timestamps remain display observations and never control
    paging. Autonomous rows remain on the transcript route. A stale file or
    malformed row refuses the entire page rather than advancing its cursor.

    With [Broadcasts_hidden] the page reads older rows until it holds
    [max_total] other rows, the file runs out, or it has read 400 rows. It
    carries [omitted_broadcasts], the number of rows it left out, and its
    [next_cursor] stands before the oldest row it read. When a read of older
    rows fails after the page holds a row, the page ends before that read and
    the next request from its cursor answers the error. *)

val keeper_chat_initial_reply_json :
  Workspace.config -> string ->
  (Yojson.Safe.t, Server_keeper_chat_history_read.error) result
(** A zero-or-one-row partial transcript containing only the newest committed
    record's exact autonomous final reply. No tool blocks, physical page cursor
    or assertion that the complete history is empty accompany this response. *)

val handle_initial_reply_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/chat/history/initial-reply] with the
    same owner checks, validation and error statuses as [handle_get]. *)

val handle_page_get :
  Mcp_server.server_state -> Httpun.Request.t -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/chat/history/page] with one page of
    [keeper_chat_history_page_json]. [broadcasts=hidden] asks for
    [Broadcasts_hidden]; absent or [shown] is [Broadcasts_shown]. A missing or
    invalid keeper name, cursor, limit or [broadcasts] value answers 400, a
    stale cursor 409, and a malformed or oversize row or an I/O error 500. *)

val handle_get :
  Mcp_server.server_state -> Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answer [GET /api/v1/keepers/<name>/chat/history] with the cached
    [keeper_chat_history_json] body, built on the CPU executor. A missing or
    invalid keeper name answers 400, an unknown keeper 404 and an unreadable
    history 503. *)
