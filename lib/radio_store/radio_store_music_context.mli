(** Private material for a presenter comparing recordings. *)

val read :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string ->
  today:(Radio_store_database.t -> Radio_store_clock.context -> (Yojson.Safe.t, string) result) ->
  (Radio_store_fields.fields option, string) result
(** Pass the authenticated participant, the station's current schedule
    check and its broadcast-day reader. All reads, including [today],
    use the caller's one snapshot. Only the effective presenter gets
    this material. A song set aside during review is identified by its
    original revision and disappears at the next music start. *)
