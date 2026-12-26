(** The current shared claims witnessed by the retained World Memory
    change log. Never project an actor, a proposal or a local memory ID. *)
type t = {
  id : string;
  recorded_at : float;
  title : string;
  body : string;
}

val read : base_path:string -> (t list, string) result
(** Missing storage yields an empty collection. An unreadable inventory
    or change log yields an error so a reader can retry the same page. *)
