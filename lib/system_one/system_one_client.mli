(** System One decisions via a named model order or decision servers.

    One request is posted to a list of {!destination}s in the order given,
    each with its own model id and bearer key, until one of them answers.
    Accepts the shared state/questions and typed answers protocol, including
    OpenRouter Decisions responses with additional provider and billing fields.
    Uses {!Masc_http_client.post_sync} for outbound keep-alive pooling.

    A destination's key goes to that destination's endpoint and nowhere else.
    Whoever can name a destination can therefore send a secret to a URL of
    their choosing; that is the same trust runtime.toml already carries for
    [\[providers.<id>\]] endpoints and their credentials. *)

type destination =
  { endpoint : string  (** the URL the request is posted to *)
  ; model : string  (** the model id as this server names it *)
  ; api_key : string  (** the bearer key this server takes *)
  }

type route =
  | Servers of (destination * destination list)
  | Order of System_one_order.t

type destinations =
  { route : route
  ; is_current : unit -> bool
  }

type destination_id = System_one_order.target =
  { destination_uri : string
  ; model : string
  }
(** A destination without its key, for records and projections.
    [destination_uri] is the observation URL: userinfo, query and fragment
    removed; the outbound URL is unchanged. [model] is the id the destination
    was asked for, which is part of the request body it received. *)

val identify : destination -> destination_id
val identify_all : destinations -> destination_id * destination_id list
(** Ordered targets captured for a decision. Client slots have a logical
    [masc:runtime/] identifier. HTTP targets have a sanitized URL. *)

val destination_id_to_yojson : destination_id -> Yojson.Safe.t

type refusal =
  | Not_dispatched of System_one_order.non_dispatch
  | Order_refusal of System_one_order.slot_refusal
  | Transport_failure of string
  | Http_response_failure of
      { status : int
      ; destination_uri : string
      ; body : string
      ; detail : string
      }
(** What one destination did instead of answering: a transport diagnostic,
    or the response it actually returned. [body] removes that destination's
    API key and credential-bearing endpoint before observation, preserving
    every other received byte. JSON observations use a string for UTF-8
    bodies and the [encoding]/[content]/[total_bytes] base64 representation
    otherwise. Diagnostics are valid UTF-8. Response content is private
    evidence, not guaranteed free of secrets that the remote server chose to
    echo. *)

type attempt =
  { destination_uri : string
  ; model : string
  ; refusal : refusal
  }
(** A selected destination, the requested model and what prevented an answer. *)

type failure =
  { first_attempt : attempt
  ; later_attempts : attempt list
  }
(** A route that produced no decision, in visit order. Held slots and
    failures before dispatch remain distinguishable from model refusals. *)

type evaluated =
  { response : System_one_types.eval_response
  ; destination : destination_id
  ; request_body_sha256 : string
  ; passed_over : attempt list
  }
(** A decoded answer, its destination, the SHA-256 of the HTTP request
    body or official client prompt, and earlier visits. A decision server
    reports its own [response.model]. An order names the admitted model. *)

val endpoint_for_observation : string -> string
val refusal_to_string : refusal -> string
val refusal_to_yojson : refusal -> Yojson.Safe.t
val attempt_to_yojson : attempt -> Yojson.Safe.t

val attempts : failure -> attempt list
(** In the order asked. *)

val withdrawn_before_dispatch : failure -> bool
(** The policy changed before the first question could be sent. A real
    refusal followed by withdrawal of a reserve remains a failed review. *)

val failure_to_string : failure -> string
(** One attempt renders as its refusal; several render as the list of them. *)

val failure_summary : failure -> string
(** {!failure_to_string} without what the server sent back, for a reader who
    needs a short line. {!failure_to_yojson} keeps the whole answer. *)

val failure_to_yojson : failure -> Yojson.Safe.t

type refusal_class =
  | Runtime_unavailable
  | Runtime_busy
  | Payment_required  (** HTTP 402: the account has no credit left. *)
  | Credential_refused  (** HTTP 401 or 403: the key is not accepted. *)
  | Rate_limited  (** HTTP 429 *)
  | Server_error  (** HTTP 5xx *)
  | Request_refused  (** any other HTTP 4xx *)
  | Response_unusable
      (** a response outside 4xx and 5xx the client could not use, such as a
          200 whose body does not decode *)
  | Transport  (** no response arrived *)

val refusal_class_to_string : refusal_class -> string

type visit
(** Destination and outcome only. A slot that was never called stays
    distinct from a refusal. No response body or free-form diagnostic. *)

val visit : attempt -> visit
val visit_to_yojson : visit -> Yojson.Safe.t

type destination_outcome =
  | Answered of { at : float }
  | Refusing of
      { since : float  (** the first refusal since the last answer *)
      ; last_at : float
      ; last : refusal_class  (** the newest refusal's kind *)
      ; last_answer_at : float option
      }
(** The latest outcome one destination gave {!evaluate} in this process. *)

val destination_outcomes : unit -> (destination_id * destination_outcome) list
(** Every destination {!evaluate} asked since the process started, with its
    latest outcome (RFC-0484 §3.2). Process memory only: empty after a
    restart until the next ask. A projection for health. No call is refused
    on it. *)

type failure_kind = Capacity_refused | Other_refusal
val failure_kind : failure -> failure_kind
(** A model order must report a typed size refusal at every slot. For
    decision servers, every attempted destination must return HTTP 400 with the
    exact System One detail.error_type=max_tokens_exceeded protocol code.
    Transport, malformed, mixed and other refusals are not capacity evidence. *)

val evaluate :
  ?withdrawal:System_one_order.withdrawal ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  destinations:destinations ->
  state:Yojson.Safe.t ->
  questions:(string * System_one_types.question) list ->
  unit ->
  (evaluated, failure) result
(** Check [withdrawal] and [is_current] at dispatch, also after a wait or a refused slot.
    A withdrawn job ends an order wait and cannot be refreshed as a policy change.
    A superseded route cannot send the request on to a reserve.
    For an order, use the registered models with the exact-output walk.
    For direct servers, ask each one using its own model and credentials
    until one answers. Each server request has its own deadline on [clock],
    given by {!Masc_http_client.default_request_timeout_sec}. On exhaustion,
    {!failure} records all refusals. Cancellation propagates immediately. *)

module For_testing : sig
  val transport_failure : endpoint:string -> api_key:string -> string -> refusal
end
