(** How the answer to one REST read is read
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.5): which statuses are an answer, which cannot answer later
    and which may, whether a body is text or bytes, and how much of a
    failure reaches the model.

    This decides and cuts. It redacts nothing: the caller redacts a body
    before it shows any of it. What it lets through of a response header is
    digits alone. *)

(* The most a failure's body gives the model, and the most digits a
   Retry-After may have and still be shown. *)
val failure_body_limit_bytes : int
val retry_after_limit_bytes : int

type refusal =
  | Redirect
      (** 3xx: the declared address is wrong, and no redirect is followed. *)
  | Unauthorized
      (** 401: the Keeper's key was refused. *)
  | Forbidden
      (** 403: the key's scope is short for this read, or the key was
          refused. *)
  | Client_error
      (** any other 4xx *)
  | Rate_limited
      (** 429 *)
  | Server_error
      (** 5xx *)
  | Other_status
      (** outside 2xx to 5xx *)

type verdict = Answer | Refused of refusal

val verdict_of_status : int -> verdict
(** Every 2xx is an answer. A 3xx, a 4xx and a 5xx are the refusal of their
    class, with 401, 403 and 429 each their own. *)

type body =
  | Text of string
      (** text/* with HTML, JSON, XML, a body with no content type, and an
          empty body, which is empty text. *)
  | Bytes of { content_type : string; bytes : string }
      (** Any other body. [content_type] is what {!media_type} makes of the
          service's content type: its type and subtype alone, or
          [application/octet-stream]. *)

val media_type : string -> string
(** The type and the subtype of a content type, in the service's own case and
    without its parameters, when both are tokens of RFC 9110. Anything else,
    including a value with no type or no subtype, is
    [application/octet-stream]. The parameters are dropped unread: a service
    may write anything in them, so only this much of a content type is shown
    or stored. The caller redacts it, and a key is found there only in the
    case it is written in. *)

type way_failure =
  | Body_over_limit of { limit : int }
      (** The answer was over the limit and its body was not kept. *)
  | Timed_out of { after_seconds : float }
  | Unreachable of string
      (** The service could not be connected to, or the exchange failed.
          The text is the client's own. *)
  | Not_sent of string
      (** The client refused the request before sending it. *)
  | No_pool
      (** This process has no HTTP client pool. *)
  | Compressed
      (** The service sent its body compressed, so the body arrived as it was
          sent and nothing of it was kept. Such a read cannot answer later. *)
  | Not_json
      (** The read keeps declared fields of a JSON answer alone, and the body
          is not JSON. What it holds cannot be told, so nothing of it was
          kept. Such a read cannot answer later. *)

type failure =
  | Status of { status : int; refusal : refusal; retry_after : string option; body : string }
      (** The service answered with a status that is not an answer. A 429
          carries [retry_after] only when the whole value of the header is
          delay-seconds, one to {!retry_after_limit_bytes} ASCII digits and
          nothing else, as RFC 9110 defines it. Any other value, an HTTP-date
          included, is not shown. No other status reads a header. The body is
          as it came, and empty when the service compressed it: a status is
          told whatever its body is, a compressed body is not. *)
  | Way of way_failure
      (** No answer came back. *)

type outcome = Answered of body | Failed of failure

val compressed : (string * string) list -> bool
(** Whether the service sent its body compressed: a content coding other
    than [identity] in any Content-Encoding header. The client decodes a body
    only when the request asked for compression, and this read does not
    ask. {!outcome_of} refuses such an answer with [Compressed] and tells a
    status without its compressed body. *)

val outcome_of :
  fields:string list option ->
  (Masc_http_client.response, Masc_http_client.failure) result ->
  outcome
(** [fields] is the read's {!Keeper_rest_surface.read.fields}. When it names
    any, every object of the JSON answer keeps the members of those names and
    loses the others, whatever they hold, at every depth. A field the service
    adds later is so left out until the declaration names it. An answer that
    is not JSON is refused with [Not_json], and an empty one stays empty. The
    body of a refusal is the service's own words and is not read this way. *)

val failure_body : string -> string
(** The first {!failure_body_limit_bytes} bytes of a body, cut at a UTF-8
    character boundary. Cut a body after it is redacted, never before: a
    token the cut would split must not reach the model as a fragment. *)

val failure_text : failure -> shown:string option -> string * bool
(** What the model is told of a failure, and whether the same read may
    answer later: 429, a 5xx, a timeout and a connection failure may; 401,
    403, any other 4xx, any 3xx, a body over the limit, a compressed body and
    one that is not JSON where fields are declared cannot. [shown]
    is the start of the service's own body as the caller redacted and cut
    it; [None] when there is nothing to show. The text names the status,
    the limit when a body was over it, and the Retry-After when it is
    delay-seconds. *)
