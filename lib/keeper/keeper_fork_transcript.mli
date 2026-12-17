(** A channel reply joins the Keeper's transcript without creating a
    second model turn or granting an extra external send. *)
val deliver :
  base_path:string -> Keeper_fork_store.row -> receipt:string -> (string, string) result
