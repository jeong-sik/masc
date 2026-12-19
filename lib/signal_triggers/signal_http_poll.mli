(** What one poll of an [http_poll] watch found, and the signals two polls
    in a row make ([HttpPollState], the body hashing of
    [probe_http_endpoint] and [diff_http_state] in [watchers.py]). The
    request, its URL checks, redirects and timeout stay with the caller;
    ['failure] is the caller's account of a poll that got no response. *)

type body
(** The SHA-256 and length of a whole response body. *)

type reading
(** A body being read, its chunks hashed as they come. *)

val reading : reading
val feed : reading -> string -> reading
val body : reading -> body

type 'failure t = private
  | Fetched of { status : int; body : body; etag : string option; content_type : string option }
      (** A response read to its end. *)
  | Refused of { status : int; etag : string option; content_type : string option }
      (** A response with an error status, its body unread. *)
  | Failed of 'failure  (** No response. *)

val fetched : status:int -> etag:string option -> content_type:string option -> body -> 'failure t
val refused : status:int -> etag:string option -> content_type:string option -> 'failure t
val failed : 'failure -> 'failure t

val ok : 'failure t -> bool
(** A fetched response with a status from 200 to 399. *)

type 'failure event =
  | Status_changed of { previous : 'failure t; now : 'failure t }
  | Content_changed of { status : int; previous : body; body : body; etag : string option; content_type : string option }
      (** The second response's status, body and headers. *)

val diff : previous:'failure t -> 'failure t -> 'failure event option
(** A change of status, of having one, or of {!ok}; else, between two
    fetched responses the second of which is {!ok}, a change of body. *)

val signal : url:string -> describe:('failure -> string) -> 'failure event -> Signal_kind.t * (string * Yojson.Safe.t) list
(** The [http_poll] signal, without [trigger_kind] and [observed_at]:
    [transport] ([http_poll]), [event], [url], then for [status_changed]
    [previous_status], [status], [ok] and [error] ([HTTP] and the status
    for a refused response, [describe] of a failure, [null] for a fetched
    one), and for [content_changed] [status], [previous_sha256],
    [body_sha256], [body_bytes], [etag] and [content_type]. *)
