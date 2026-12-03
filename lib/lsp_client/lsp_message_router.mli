(** LSP Message Router — route JSON-RPC messages between WebSocket clients
    and LSP server processes.

    Internal helpers ([build_request], [build_notification], [resolve_pending],
    [stop_reading], [answer_server_request]) are intentionally not
    exposed. {!Lsp_jsonrpc} reads each message the server sends. *)

(** Why the response reader stopped. *)
type reader_stop = Lsp_process_manager.reader_stop =
  | Output_ended
      (** The server's stdout reached end of file: the server exited, or
          closed it. *)
  | Reader_failed of string
      (** Anything else: output it could not read, a released session,
          cancellation. The text is the exception's. *)

(** [Output_ended] reads ["End_of_file"], as the exception prints. *)
val reader_stop_to_string : reader_stop -> string

(** Why a request got no answer value. *)
type request_failure =
  | Answered_error of string
      (** The server answered without a result: a JSON-RPC error, or a reply
          with neither a result nor a well-formed error. The text is the one
          {!Lsp_jsonrpc} reads from that answer. *)
  | Disconnected of
      { lang_id : string
      ; stop : reader_stop
      }
      (** The response reader stopped before the answer came: the server's
          stdout ended, held output that could not be read, or the reader
          was cancelled. *)

(** The text a client is shown. [Disconnected] reads
    ["LSP process <lang_id> disconnected: <reader_stop_to_string stop>"]. *)
val request_failure_to_string : request_failure -> string

type pending_request = {
  process : Lsp_process_manager.lsp_process;
  client_id : int;
  method_ : string;
  promise : (Yojson.Safe.t, request_failure) result Eio.Promise.t;
  resolver : (Yojson.Safe.t, request_failure) result Eio.Promise.u;
}

type t

val create : unit -> t

val send_request : t ->
  Lsp_process_manager.lsp_process ->
  method_:string ->
  params:Yojson.Safe.t ->
  client_id:int ->
  (Yojson.Safe.t, request_failure) result Eio.Promise.t

(** Like {!send_request}, also returning a cancel-safe cleanup thunk that
    removes the pending table entry when the caller abandons the wait on
    timeout or cancellation.

    A process whose reader has stopped gets nothing written: the promise is
    already [Error (Disconnected _)] with the reader's stop. *)
val send_request_cancellable : t ->
  Lsp_process_manager.lsp_process ->
  method_:string ->
  params:Yojson.Safe.t ->
  client_id:int ->
  (Yojson.Safe.t, request_failure) result Eio.Promise.t * (unit -> unit)

val send_notification : t ->
  Lsp_process_manager.lsp_process ->
  method_:string ->
  params:Yojson.Safe.t ->
  unit

(** Read the process's stdout until it ends. A response resolves the pending
    request this process owns under its id. A request from the server is
    answered on its own fiber under [sw] ({!Lsp_jsonrpc.response}), so no
    caller sees it. A notification goes to [on_notification]. When stdout
    ends, every request this process owns is rejected and [on_exit] runs. *)
val start_response_reader :
  sw:Eio.Switch.t ->
  t ->
  Lsp_process_manager.lsp_process ->
  on_exit:(stop:reader_stop -> unit) option ->
  on_notification:(client_id:int -> method_:string -> Yojson.Safe.t -> unit) ->
  unit
