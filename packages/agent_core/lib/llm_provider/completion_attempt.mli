(** What the streaming and the non-streaming completion do alike around one
    HTTP request: which bytes are sent, with which credential, and in what
    order the request is tried again. Reading the answer is each path's own. *)

(** {1 The request} *)

val final_request
  :  stream:bool
  -> admitted_body:Prepared_completion_request.admitted_body option
  -> config:Provider_config.t
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> (Complete_common.serialized_http_request, Http_error.http_error) result
(** The admitted body as it was measured, or [config] checked and serialized
    here when there is none. A body admitted for the other path is refused. *)

val not_sent
  :  admitted_body:Prepared_completion_request.admitted_body option
  -> 'a
  -> 'a Completion_outcome.t
(** The outcome of a call that ends before {!final_request} gave it a request.
    An admitted body was serialized all the same, and the outcome says so. *)

val wire_observation
  :  stream:bool
  -> capture_id:string option
  -> request_wire_observer:Request_wire_observer.try_observe option
  -> config:Provider_config.t
  -> messages:Types.message list
  -> Complete_common.serialized_http_request
  -> unit
  -> unit
(** Reports these bytes to the observer the first time it is called and does
    nothing after that. *)

(** {1 The credential} *)

type credential
(** The auth headers of one call. They are read again when the provider refuses
    them, and every later attempt of the call sends the new ones. *)

val credential : Provider_config.t -> (credential, Http_error.http_error) result

val request_headers : credential -> body:string -> (string * string) list
(** The headers [config] declares for [body], then the auth headers. *)

(** {1 The order of attempts} *)

type t
(** One request, and what may be sent after it is refused. *)

val first
  :  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?connection_cache:Http_connection.cache
  -> stream:bool
  -> remaining:(unit -> (float option, [ `Spent ]) result)
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> credential
  -> Complete_common.serialized_http_request
  -> (t, Http_error.http_error) result
(** The attempt a call opens with: the request itself or, when [config] opts
    into explicit Gemini caching, the one that names the cached prefix.
    [remaining] is re-evaluated before prefix creation and before checking
    the prefix after a refusal.
    [Error] when creating it met a 401 and the credential cannot be read
    again. *)

val request : t -> Complete_common.serialized_http_request

val is_first : t -> bool

val may_send_again : t -> status:int -> bool
(** Whether an answer with this status may be followed by another attempt, so
    that it is not yet the status of the call. *)

val is_last : t -> bool
(** No status leads to another attempt. *)

type next =
  | Decided  (** The refusal is the answer of the call. *)
  | Send_again of t
    (** The same request under the credential just read again, or the plain
        request when the provider identifies the cache resource or field,
        including on a direct lookup of that resource. *)
  | Credential_unreadable of Http_error.http_error

val after_refusal : t -> credential -> Http_error.http_error -> next
(** The one place that says whether a refused call goes on. It takes the
    refusal as it was received: a body redacted for the log may no longer name
    what was refused. A call renews its credential once at most. *)
