(** History on the public receiver. No file name or private script review
    leaves the worker. *)

val playlist :
  ?notes:Radio_store.Notes.t -> Radio_store.Database.t -> Radio_station.Config.t -> now:float -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t

val notes :
  ?shelf:Radio_store.Notes.t -> Radio_store.Database.t -> (unit -> Radio_station.Config.t) ->
  now:(unit -> float) -> warn:(string -> unit) -> string -> Radio_web_reply.t

val scripts :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t
