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

val max_response_bytes : Provider_config.t -> int
(** The image limit when the model can answer with an image, the text limit
    otherwise. *)

val content_inline_reasoning
  :  Provider_config.t
  -> Capabilities.content_inline_reasoning
(** Whether the model also puts reasoning in its content channel. Read through
    the provider-qualified lookup: a capability declared only on a provider row
    is invisible to a bare model-id lookup. *)

(** {1 The credential} *)

type credential
(** The auth headers of one call. They are read again when the provider refuses
    them, and every later attempt of the call sends the new ones. *)

val credential : Provider_config.t -> (credential, Http_error.http_error) result

val request_headers : credential -> body:string -> (string * string) list
(** The headers [config] declares for [body], then the auth headers. *)

(** {1 The order of attempts} *)

type t = private
  { cached_prefix : bool
    (** The request names an explicit Gemini [cachedContents] resource, which
        the provider may have dropped. *)
  ; may_renew : bool
    (** A 401 may be answered by reading the credential again. *)
  ; first : bool
  }

val may_send_again : t -> status:int -> bool
(** Whether an answer with this status may be followed by another attempt, so
    that it is not yet the status of the call. *)

val is_last : t -> bool
(** No status leads to another attempt. *)

val after_unauthorized
  :  t
  -> credential
  -> status:int
  -> (t, Http_error.http_error) result option
(** [Some (Ok next)] when the refusal was a 401 and the credential has been
    read again for the [next] attempt; [Some (Error _)] when it could not be
    read; [None] when this refusal is not one a new credential answers. *)

val in_order
  :  net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?connection_cache:Http_connection.cache
  -> stream:bool
  -> remaining:(unit -> (float option, [ `Spent ]) result)
  -> error_of:('answer -> Http_error.http_error option)
  -> refused:(Http_error.http_error -> 'answer)
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> credential
  -> Complete_common.serialized_http_request
  -> (t -> Complete_common.serialized_http_request -> 'answer)
  -> 'answer Completion_outcome.t
(** [in_order ... request send] sends [request]. When [config] opts into
    explicit Gemini caching it first sends the request that names the cached
    prefix, and sends [request] itself only if the provider no longer knows
    that name. [remaining] is what the call's budgets have left for creating
    the cached prefix. The outcome names the request that was answered. *)

val shorter : float option -> float option -> float option
(** The smaller of two budgets, where [None] sets no bound. *)
