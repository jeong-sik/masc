(** What a language server sends this client, read once into a closed sum,
    and the response this client owes each request among it.

    A JSON-RPC 2.0 request carries [method]; a response never does (JSON-RPC
    2.0 §4, §5). Both ends of an LSP connection send requests and number them
    from their own counters, so the same id can name a client request and a
    server request at once. Reading by [method] first keeps the two apart.

    LSP 3.17 Request Message: "Every processed request must send a response
    back to the sender of the request." *)

(** LSP 3.17 [RequestMessage.id]: [integer | string]. A response echoes it
    with its own type. *)
type request_id =
  | Int_id of int
  | String_id of string

(** A request from the server, read as the answer this client gives it. The
    client's [initialize] declares no [workspace.configuration],
    [window.workDoneProgress] or dynamic-registration capability, so a server
    that follows the spec sends none of these; the answers below are for one
    that sends them anyway. *)
type server_request =
  | Configuration of { items : int }
      (** [workspace/configuration] with this many [ConfigurationItem]s. The
          client holds no settings, and the spec answers a setting the client
          cannot provide with [null] in that item's place. *)
  | Register_capability
      (** [client/registerCapability]: answered [null] and not acted on. The
          spec defines no rejection for an unsupported registration, and a
          server built on vscode-languageserver-node exits when its
          registration promise is rejected (Helix answers [null] for the
          same reason, helix-term/src/application.rs). *)
  | Unregister_capability  (** [client/unregisterCapability]: [null]. *)
  | Create_work_done_progress
      (** [window/workDoneProgress/create]: [null]. The [$/progress]
          notifications that follow reach the caller's [on_notification]. *)
  | Show_message_request
      (** [window/showMessageRequest]: [null], the spec's "none got
          selected"; no person chooses an action here. *)
  | Unknown_method of string
      (** Answered [MethodNotFound] (-32601). This covers every [$/] request,
          which the spec requires to be answered that way. *)
  | Malformed_params of
      { method_ : string
      ; reason : string
      }  (** A known method whose params cannot be read: [InvalidParams] (-32602). *)

type incoming =
  | Response of
      { id : int
      ; outcome : (Yojson.Safe.t, string) result
      }
      (** An answer to a request this client sent. This client numbers its
          requests with integers. [Error] carries the server's error message,
          and an ocamllsp [data.exn] after it, or says the response had
          neither [result] nor [error]. *)
  | Server_request of
      { id : request_id
      ; request : server_request
      }
  | Notification of
      { method_ : string
      ; params : Yojson.Safe.t  (** [`Null] when the message has none. *)
      }

(** [Error] names why the value is none of the three: not an object, a
    [method] that is not a string, a request id that is neither an integer
    nor a string, a response id this client never sends, or neither [id] nor
    [method]. *)
val parse : Yojson.Safe.t -> (incoming, string) result

(** The complete response message for one server request. *)
val response : id:request_id -> server_request -> Yojson.Safe.t
