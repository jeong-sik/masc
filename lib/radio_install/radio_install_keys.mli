(** Make missing keys from the operating system's random source. Publish
    each complete key exclusively through the held output directory and
    validate it with the sender. Never replace an existing key. *)

val provision :
  random:(int -> string) -> scratch:string -> workspace:string -> installation:string ->
  bindings:string list -> (unit, string) result
