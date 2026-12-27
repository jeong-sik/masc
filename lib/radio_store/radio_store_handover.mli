(** What the last programme left the next presenter, as it actually aired. *)

val before :
  Radio_store_database.t -> Iana_zone.t -> Radio_station.Config.channel -> int ->
  (Yojson.Safe.t, string) result
(** The previous presenter's words and last song, or a reading's last
    book and song. JSON null when neither was heard. *)
