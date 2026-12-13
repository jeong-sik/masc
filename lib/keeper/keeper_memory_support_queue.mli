(** Forward chaining shared by the live store and history validation. *)
val close
  :  seeds:Set_util.StringSet.t
  -> rules:(string * string list) list
  -> on_derived:(string -> unit)
  -> Set_util.StringSet.t
(** Start with [seeds]. Each rule has a conclusion and a nonempty list
    of distinct prerequisites from a decoded derivation. Call [on_derived]
    once for each newly supported conclusion, in activation order. *)
