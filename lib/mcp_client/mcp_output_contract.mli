(** Result declaration from the catalog entry used for this request.
    It does not authorize fetching a UI resource. *)
type t = private {
  schema : Yojson.Safe.t option;
  app_resource : string option;
}

(** Why a tool is not in the model catalog. *)
type refusal =
  | App_only  (** The service lists it for its own app, not for a model. *)
  | Unreadable of string  (** What is wrong with its declaration. *)

val empty : t
val of_tool : Yojson.Safe.t -> (t, refusal) result
(** Only the declared output schema and an inert [ui://] reference survive. *)

val fields : t -> (string * Yojson.Safe.t) list
(** Use the same wire fields in the local catalog. Older entries with
    neither field decode to [empty]. *)
