(** GitHub response and transport shared by the repository reader and
    explicitly selected public pull observations. *)
type response =
  { status : int
  ; body : string
  ; rate_limit_remaining : int option
  ; rate_limit_reset : float option
  ; retry_after_s : int option
  }

val rate_limited : response -> bool
(** HTTP 429, or 403 with a depleted quota or Retry-After. *)

val get : url:string -> token:string -> (response, string) result
val post : url:string -> token:string -> body:Yojson.Safe.t -> (response, string) result

type public_get = url:string -> response option
val public_pulls : ?get:public_get -> unit -> slug:string -> number:int -> response option
(** Scoped to one intake. The caller supplies a repository name and
    a positive PR number. The host is fixed, the request is anonymous and
    bounded, and the response cannot choose another destination. *)
