(** Compare the most recent ordinary journal rewrite to the change
    recorded in the resulting image. A touch can update a payload
    without changing the set of IDs. *)
val agrees
  :  Keeper_memory_os_current_types.t
  -> string Memory_balance_laws.Stock.movement
  -> bool
