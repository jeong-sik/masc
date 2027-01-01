type scenario = Admission | Selection | Memory | Sources | Progress | Waiting | Expiry of (unit -> unit)

(** Exercise the mounted World route and inspect a loopback provider's calls.
    Each scenario uses its own workspace, account and provider.
    [configure] publishes the test model order against the given URL. *)
val run
  :  scenario
  -> fx:Masc_test_rbac_fixture.t
  -> base_path:string
  -> serve:((string -> string -> int * string) -> string)
  -> configure:(string -> unit)
  -> ask:(string -> int * Yojson.Safe.t)
  -> stream:(disconnect:(unit -> bool) -> on_frame:(string option -> Yojson.Safe.t -> unit) -> string -> unit)
  -> unit
