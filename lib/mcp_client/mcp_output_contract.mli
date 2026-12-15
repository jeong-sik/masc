(** Result declaration from the catalog entry used for this request.
    It does not authorize fetching a UI resource. *)
type t = private {
  schema : Yojson.Safe.t option;
  app_resource : string option;
}

val empty : t
val of_tool : Yojson.Safe.t -> t option
(** [None] excludes an ambiguous or app-only tool from the model catalog.
    Only the declared output schema and an inert [ui://] reference survive. *)

val fields : t -> (string * Yojson.Safe.t) list
(** Use the same wire fields in the local catalog. Older entries with
    neither field decode to [empty]. *)
