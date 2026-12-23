val fork_route : keeper_name:string -> string option
(** The route a fork of this Keeper takes: its assigned one, only if one of its
    candidates is loaded.
    Preserve the lane so that its fallback candidates remain available. *)
