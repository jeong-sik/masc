(** The provider-input archive identity recorded on one delivered reply. *)
type id

val mint_id : unit -> id
val equal_id : id -> id -> bool
val id_to_json : id -> Yojson.Safe.t
val id_of_json : Yojson.Safe.t -> (id, string) result

type availability =
  | Captured of id
  | Unobserved
  | Storage_failed

type t =
  { turn_ref : Ids.Turn_ref.t
  ; availability : availability
  }

val availability_to_json : availability -> Yojson.Safe.t
val availability_of_json : Yojson.Safe.t -> (availability, string) result
