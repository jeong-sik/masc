(** The current shared claims witnessed by the retained World Memory
    change log. Never project an actor, a proposal or a local memory ID. *)
type t = {
  id : string;
  recorded_at : float;
  title : string;
  body : string;
}

val read : base_path:string -> (t list, string) result
(** Each contributing Keeper must be readable by the operator. Missing
    storage yields an empty collection. Unreadable authorization, inventory
    or change history yields an error so a reader can retry the same page. *)
