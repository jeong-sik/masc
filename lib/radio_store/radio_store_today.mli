(** Notes from one channel's broadcast day. Never substitute the
    editable catalogue or the narrator's proposed copy. *)

val read :
  Radio_store_database.t -> Radio_store_clock.context ->
  feeds:Radio_store_story.feeds -> weather:string -> traffic:string -> (Yojson.Safe.t, string) result
(** Inside the channel's read transaction. [weather] and [traffic]
    are the publishers' URLs. Without a known list of feeds, no
    bulletin can be attributed to a publisher. *)
