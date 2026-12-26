(** Keeper identity-field builders for operator control snapshots. *)

val keeper_runtime_identity_fields :
  Keeper_meta_contract.keeper_meta -> (string * Yojson.Safe.t) list
(** The Keeper's route under each name the snapshot has for it, [null] while
    it has none. *)

val keeper_current_task_field :
  Keeper_meta_contract.keeper_meta -> string * Yojson.Safe.t
(** [("current_task_id", id)] from the keeper's meta, [null] when it holds no
    task. *)
