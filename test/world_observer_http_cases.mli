(** Exercise the mounted World route and inspect a loopback provider's calls.
    [configure] publishes the test model order against the given URL. *)
val run
  :  base_path:string
  -> serve:((string -> string -> int * string) -> string)
  -> configure:(string -> unit)
  -> ask:(string -> int * Yojson.Safe.t)
  -> unit
