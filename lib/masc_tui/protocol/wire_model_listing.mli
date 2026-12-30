(** Which models one account can call, as its own server lists them:
    [POST /api/v1/runtime/models/listed]. *)

open Wire_models

type model = {
  model : string;
  window : int option;
  takes_tools : bool option;
  takes_images : bool option;  (** Whether it reads them. *)
  efforts : effort list option;  (** As in {!Wire_models.offer}. *)
  thinking_switch : bool;
}
(** [None] is what the server does not say. *)

type answer =
  | Models of model list
  | Declined of Wire_models_answer.refusal list
      (** The server of the account did not say. *)

val path : string
val body : account:string -> Yojson.Safe.t
val decode : status:int -> Yojson.Safe.t -> (answer, string) result

val decode_declined : status:int -> Yojson.Safe.t -> (answer, string) result
(** As {!Wire_models_answer.decode_declined}. *)
