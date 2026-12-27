(** The public most-played chart of the station's Apple Music storefront. *)

val apple :
  Radio_station.Config.t -> get:(string -> (Yojson.Safe.t, string) result) -> (Yojson.Safe.t, string) result
(** The only outgoing input is the station's storefront in the URL.
    Keep the source visible when the service fails. Do not drop a bad
    row and renumber the rest. *)
