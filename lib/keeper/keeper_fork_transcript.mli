(** A channel reply joins the Keeper's transcript without creating a
    second model turn or granting an extra external send. *)
val deliver :
  base_path:string -> Keeper_fork_store.row -> receipt:string -> (string, string) result

module For_testing : sig
  val deliver :
    before_replay:(unit -> unit) -> base_path:string -> Keeper_fork_store.row ->
    receipt:string -> (string, string) result
  (** Replace the original file between discovery of existing slots and
      the final write transaction. *)
end
