(** LSP Message Router — route JSON-RPC messages between WebSocket clients
    and LSP server processes.

    Internal helpers ([build_request], [build_notification], [resolve_pending],
    [reject_for_process], [answer_server_request]) are intentionally not
    exposed. {!Lsp_jsonrpc} reads each message the server sends. *)

type pending_request = {
  process : Lsp_process_manager.lsp_process;
  client_id : int;
  method_ : string;
  promise : (Yojson.Safe.t, string) result Eio.Promise.t;
  resolver : (Yojson.Safe.t, string) result Eio.Promise.u;
}

type t

val create : unit -> t

val send_request : t ->
  Lsp_process_manager.lsp_process ->
  method_:string ->
  params:Yojson.Safe.t ->
  client_id:int ->
  (Yojson.Safe.t, string) result Eio.Promise.t

(** Like {!send_request}, also returning a cancel-safe cleanup thunk that
    removes the pending table entry when the caller abandons the wait on
    timeout or cancellation. *)
val send_request_cancellable : t ->
  Lsp_process_manager.lsp_process ->
  method_:string ->
  params:Yojson.Safe.t ->
  client_id:int ->
  (Yojson.Safe.t, string) result Eio.Promise.t * (unit -> unit)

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
  on_exit:(reason:string -> unit) option ->
  on_notification:(client_id:int -> method_:string -> Yojson.Safe.t -> unit) ->
  unit
