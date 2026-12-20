(** How the answer to one REST read is read
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.5): which statuses are an answer, which cannot answer later
    and which may, whether a body is text or bytes, and how much of a
    failure reaches the model.

    This decides and cuts. It redacts nothing: the caller redacts a body
    and a Retry-After before it shows any of them. *)

(* The most a failure's body gives the model, and the most of a Retry-After
   it carries. *)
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
(** The type and the subtype of a content type, lowercased and without its
    parameters, when both are tokens of RFC 9110. Anything else, including a
    value with no type or no subtype, is [application/octet-stream]. The
    parameters are dropped unread: a service may write anything in them, so
    only this much of a content type is shown or stored. *)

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

type failure =
  | Status of { status : int; refusal : refusal; retry_after : string option; body : string }
      (** The service answered with a status that is not an answer. A 429
          carries [retry_after] when the response has one, as the response
          wrote it: the caller redacts it and cuts it with
          {!cut_retry_after}. No other status reads a header. The body is as
          it came. *)
  | Way of way_failure
      (** No answer came back. *)

type outcome = Answered of body | Failed of failure

val outcome_of : (Masc_http_client.response, Masc_http_client.failure) result -> outcome

val failure_body : string -> string
(** The first {!failure_body_limit_bytes} bytes of a body, cut at a UTF-8
    character boundary. Cut a body after it is redacted, never before: a
    token the cut would split must not reach the model as a fragment. *)

val cut_retry_after : string -> string
(** The first {!retry_after_limit_bytes} bytes of a Retry-After, cut at a
    UTF-8 character boundary. It is cut after it is redacted, for the reason
    {!failure_body} is. *)

val way_failed : failure -> bool
(** Whether no answer came back because the way to the service failed: a
    timeout, or a connection that could not be made or an exchange that
    broke. A caller records such a failure as a dependency that did not
    answer, and every other failure as a runtime failure. *)

val failure_text : failure -> shown:string option -> string * bool
(** What the model is told of a failure, and whether the same read may
    answer later: 429, a 5xx, a timeout and a connection failure may; 401,
    403, any other 4xx, any 3xx and a body over the limit cannot. [shown]
    is the start of the service's own body as the caller redacted and cut
    it; [None] when there is nothing to show. The text names the status,
    the limit when a body was over it, and the Retry-After as the caller cut
    it. *)
