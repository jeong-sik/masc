(** A JSON answer that no cache may keep. *)

val json :
  Httpun.Request.t -> Http_reqd.t -> ?status:Httpun.Status.t -> Yojson.Safe.t -> unit
(** For a route that adds no CORS headers of its own. *)

val json_with_cors :
  ?status:Httpun.Status.t -> Httpun.Request.t -> Http_reqd.t -> Yojson.Safe.t -> unit
(** With the CORS headers the request's origin is admitted to. *)
