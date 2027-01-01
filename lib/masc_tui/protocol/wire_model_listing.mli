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
  | Settings_changed
      (** Read settings again before choosing which account to ask. *)
  | Declined of Wire_models_answer.refusal list
      (** The server of the account did not say. *)

val path : string
type request = Runtime_model_listing_result.identity

val prepare : revision:string -> account:string -> request
(** A fresh identity for each attempt, even in a reopened picker. *)

val body : request -> Yojson.Safe.t
val decode : request -> status:int -> Yojson.Safe.t -> (answer, string) result
(** Only a complete list for this account and the selected settings. *)

val decode_declined : status:int -> Yojson.Safe.t -> (answer, string) result
(** As {!Wire_models_answer.decode_declined}. *)
