(** The private connection to a registered model on this machine. *)

val protocol : Yojson.Safe.t
val maximum_request : int

val running :
  directory:string -> model:string -> Radio_station.Config.voice_engine -> bool
(** Observe the private socket, lock and registration without asking for speech. *)

val render :
  Eio_unix.Stdenv.base -> directory:string -> route:Radio_station.Config.route ->
  language:string -> words:string -> (string, string) result
(** One mono PCM16 WAV. The station has selected a local route from the
    current configuration. The request and reply share its deadline. *)

val command :
  Eio_unix.Stdenv.base -> directory:string -> string -> (string, string) result
(** Read one private request. Check the model, version and named voice
    against station.toml before sending anything. *)
