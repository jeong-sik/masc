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

val request_status :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  (string * Yojson.Safe.t) list -> Radio_web_reply.t
(** One result per proof in the body. No credentials in addresses or replies. *)

val scripts :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t
