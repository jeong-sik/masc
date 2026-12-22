(** Which models one account can call, as its own server lists them:
    [POST /api/v1/runtime/models/listed]. *)

type model = {
  model : string;
  window : int option;
  takes_tools : bool option;
}
(** [None] is what the server does not say. *)

val path : string
val body : account:string -> Yojson.Safe.t
val decode : Yojson.Safe.t -> (model list, string) result
