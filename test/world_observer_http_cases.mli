type scenario = Admission | Selection | Memory | Progress

(** Exercise the mounted World route and inspect a loopback provider's calls.
    Each scenario uses its own workspace, account and provider.
    [configure] publishes the test model order against the given URL. *)
val run
  :  scenario
  -> base_path:string
  -> serve:((string -> string -> int * string) -> string)
  -> configure:(string -> unit)
  -> ask:(string -> int * Yojson.Safe.t)
  -> stream:(on_frame:(string option -> Yojson.Safe.t -> unit) -> string -> unit)
  -> unit
