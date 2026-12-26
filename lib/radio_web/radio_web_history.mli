(** History on the public receiver. No file name or private script review
    leaves the worker. *)

val playlist :
  Radio_store.Database.t -> Radio_station.Config.t -> now:float -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t

val scripts :
  Radio_store.Database.t -> Radio_station.Config.t -> warn:(string -> unit) ->
  Radio_web_server.asked -> Radio_web_reply.t
