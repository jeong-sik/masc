(** The private connection to a registered model on this machine. *)

val protocol : Yojson.Safe.t

type problem
val code : problem -> string
(** A fixed diagnostic with no station text, paths or model output. *)

val running :
  directory:string -> model:string -> Radio_station.Config.voice_engine -> bool
(** Observe the private socket, lock and registration without asking for speech. *)

val render :
  Eio_unix.Stdenv.base -> directory:string -> route:Radio_station.Config.route ->
  language:string -> words:string -> (string, problem) result
(** One mono PCM16 WAV. The station has selected a local route from the
    current configuration. The request and reply share its deadline. *)

val run : Eio_unix.Stdenv.base -> directory:string -> int
(** Read a single command on stdin. Check registration against station.toml
    before connecting. Write a WAV on success or a fixed diagnostic on stderr. *)
