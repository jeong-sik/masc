(** What the last programme left the next presenter, as it actually aired. *)

type t = private { host : string option; details : Radio_store_fields.fields }

val read :
  Radio_store_database.t -> Iana_zone.t -> Radio_station.Config.channel -> int -> (t option, string) result
(** The same report with the actual presenter still typed. A reading
    can leave a report and have no presenter. *)

val before :
  Radio_store_database.t -> Iana_zone.t -> Radio_station.Config.channel -> int ->
  (Yojson.Safe.t, string) result
(** The previous presenter's words and last song, or a reading's last
    book and song. JSON null when neither was heard. *)
