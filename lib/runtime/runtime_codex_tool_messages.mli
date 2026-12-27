(** What the app-server and this host say to each other about the tools of a
    turn, as values. {!Runtime_codex_tool_calls} acts on them. *)

(** {1 A call and its answer} *)

type request =
  { id : Yojson.Safe.t  (** The server's own id, sent back as it came. *)
  ; call_id : string
  ; tool : Runtime_codex_turn.dynamic_tool
  ; arguments : Yojson.Safe.t
  }

val read_request :
  Runtime_codex_notification.turn ->
  tools:Runtime_codex_turn.dynamic_tool list ->
  id:Yojson.Safe.t ->
  Yojson.Safe.t ->
  (request, Runtime_codex_error.error) result
(** Reads the parameters of [item/tool/call]. An [Error] is a malformed call,
    one of another turn, or one that names a tool not in [tools]. *)

type answer =
  { success : bool
  ; content_items : Yojson.Safe.t list
  ; on_response_sent : (unit -> unit) option
  }

val answer_of_result : Runtime_codex_turn.dynamic_tool_result -> answer
(** The result as the server takes it. A result it cannot take becomes a failed
    answer that says why. Checking one waits for a pool job. *)

val response_json : request -> answer -> Yojson.Safe.t

(** {1 The end of the turn} *)

type ending =
  | Goes_on
  | Ends of { http_status : int option }
      (** The status of the provider's failure, when the turn failed with one. *)

val ending_of_completed :
  Runtime_codex_notification.turn ->
  Yojson.Safe.t ->
  (ending, Runtime_codex_error.error) result
(** What [turn/completed] says of this turn. That another turn completed does
    not end this one. *)

val ending_of_error :
  Runtime_codex_notification.turn ->
  Yojson.Safe.t ->
  (ending, Runtime_codex_error.error) result
(** What an [error] notification says. The server goes on by itself after one it
    will retry. *)

(** {1 The server's receipt of an answer} *)

type receipt =
  { tool_name : string
  ; arguments : Yojson.Safe.t
  ; content : Yojson.Safe.t
  }

val same_receipt : receipt -> receipt -> bool
(** Whether both name the same tool, arguments and content. The order of an
    object's fields does not matter. *)

val closed_call :
  Runtime_codex_notification.turn -> Yojson.Safe.t -> (string * receipt option) option
(** The id of the tool call that an [item/completed] of this turn closes, and
    what the server says it took for the answer. The receipt is [None] when the
    item did not succeed. *)
