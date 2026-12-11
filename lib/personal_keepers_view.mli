(** The Keepers a person made, as typed values: the answer of
    [GET /api/v1/auth/keepers] without its JSON. [Query.personalKeepers] reads
    it. *)

type keeper =
  { keeper_id : string
  ; engine_name : string
  ; runtime_id : string option
        (** The Runtime of the latest assignment; [None] until the first. *)
  ; readers : Authz_keeper_event.readers
        (** Who besides the owner reads its private records. *)
  }

(** The Keepers the person owns, in the order of their ids, from the
    authorization state of the request. *)
val load : Authz_state.t -> Authz_types.User_id.t -> keeper list

(** [load] over a list of owned Keepers that has been read already. *)
val of_owned : (Authz_types.Keeper_id.t * Authz_keeper_state.keeper) list -> keeper list
