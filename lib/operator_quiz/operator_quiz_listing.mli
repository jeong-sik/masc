(** What the quiz waits for from the host, in the order it lists them:
    the writing session's request (its next read, or its author request),
    then the grade requests of answered questions, then every open ask. An
    ask waits on the operator with no end, so nothing waits behind one. A
    kept request is listed with the body kept under its digest, so a
    restarted worker lists the same bytes. Each lookup uses the worker's
    current record grants. An empty list means the worker is unbound. *)

module Event = Operator_quiz_event
module Session = Operator_quiz_session

type t =
  | Read of { session : Session.t; request : Addon_records.Request.t }
  | Author of { session : Session.t; request_id : string; body : Yojson.Safe.t;
                payload : Operator_quiz_bodies.author_payload }
      (** A retained body with a known phase and exactly the input for it. *)
  | Grade of { requested : Event.Grade_requested.t; body : Yojson.Safe.t }
  | Ask of { session : Session.t; ask_id : string; body : Yojson.Safe.t }

val request_id : t -> string

val to_json : t -> Yojson.Safe.t
(** The request object the host reads. *)

val find :
  scopes:Operator_quiz_parts.Study.scopes ->
  Operator_quiz_store.t -> Session.t list -> request_id:string ->
  (t option, [> Addon_records.Errors.t ]) result
(** Resolve only the named request. A broken body on that request is an
    error, never a successful acknowledgement of a missing request. *)

val listed : scopes:Operator_quiz_parts.Study.scopes ->
  Operator_quiz_store.t -> Session.t list -> (t list, [> Addon_records.Errors.t ]) result
(** The available requests in host priority order. If a body cannot be
    verified and none are available, return the first such error. *)

val listing : scopes:Operator_quiz_parts.Study.scopes ->
  Operator_quiz_store.t -> (Yojson.Safe.t list, [> Addon_records.Errors.t ]) result
(** {!listed} over the log's sessions, as the host reads it. *)
