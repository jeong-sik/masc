(** History on the public receiver. No file name or private script review
    leaves the worker. *)

val names :
  Radio_store.History.credit option -> fallback:string option -> Yojson.Safe.t * Yojson.Safe.t
(** The names as broadcast, with the segment title for an uncredited song. *)

val playlist :
  ?notes:Radio_store.Notes.t -> Radio_store.Database.t -> Radio_station.Config.t -> now:float -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t

val notes :
  ?shelf:Radio_store.Notes.t -> Radio_store.Database.t -> (unit -> Radio_station.Config.t) ->
  now:(unit -> float) -> warn:(string -> unit) -> string -> Radio_web_reply.t

val song_page :
  Radio_store.Database.t -> now:float -> enabled:(string -> bool) -> string ->
  (Yojson.Safe.t option, string) result
(** [None] when the segment has no public song page. The station host gets
    the channel and current video and ISRC alongside [page]. Only [page]
    is for the listener. Read it again after looking up the cover and artist
    so the current identity and published introduction govern the response. *)

val videos : Radio_store.Cards.airing list -> Yojson.Safe.t
(** A map for distinct segments whose credits are already known. *)

val identifiers :
  Radio_store.Database.t -> string list -> (Yojson.Safe.t, string) result
(** Map already public segment IDs to their matching video IDs, omitting
    broadcasts without one. The caller selects the channel and time window. *)

val request_status :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  (string * Yojson.Safe.t) list -> Radio_web_reply.t
(** One result per proof in the body. No credentials in addresses or replies. *)

val scripts :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t
