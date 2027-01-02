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

(** Both receivers check the listener's cursor and filter before opening
    the archive. The page and its public credits come from one snapshot.
    Optional artwork is consulted only after releasing that snapshot. *)
type song_selection
type script_selection

val song_selection : (string -> string option) -> (song_selection, string) result
val script_selection : (string -> string option) -> (script_selection, string) result

val song_list :
  ?artwork:(Radio_store.Cards.airing list -> ((string * string) list, string) result) ->
  Radio_store.Database.t -> channel:string -> now:float -> warn:(string -> unit) ->
  song_selection -> (Yojson.Safe.t, string) result

val script_list :
  Radio_store.Database.t -> channel:string -> station:string -> credit:(string -> string) ->
  script_selection -> (Yojson.Safe.t, string) result

val request_status :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  (string * Yojson.Safe.t) list -> Radio_web_reply.t
(** One result per proof in the body. No credentials in addresses or replies. *)

val scripts :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t
