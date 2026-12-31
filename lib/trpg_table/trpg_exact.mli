(** A request for an answer in one of the shapes that the package declares.

    Who answers is not known here: a model that the operator set for the
    output, or whoever its cable leads to. The request holds everything that
    the answer needs. *)

val request : request_id:string -> output:string -> system:string -> schema:Yojson.Safe.t -> Yojson.Safe.t -> Yojson.Safe.t
(** [schema]: the output's own, narrowed to what this request can be answered
    with. The last argument is what is told, as one JSON object. *)

val longest : fits:(Yojson.Safe.t -> bool) -> (int -> Yojson.Safe.t) -> int -> Yojson.Safe.t
(** The request with as much of the past as fits, up to this much. What fits
    not even without any is returned as it is. *)

val within : string list -> (string * Yojson.Safe.t) list -> Yojson.Safe.t -> Yojson.Safe.t
(** The schema with these keywords at this path, in place of the same ones. *)
