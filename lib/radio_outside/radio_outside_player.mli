(** Spotify's own player on this computer, for a listener who sits at it. The
    program [soloist] plays one song and ends with it. *)

type t

val create : Eio_unix.Stdenv.base -> sw:Eio.Switch.t -> folder:string -> name:string -> (t, string) result
(** [folder] was paired with somebody's account. It holds the program, its folder
    [data] and, when it has run before, [cache]. Refused when others can look into
    the folder or change one of these. [name] is what Spotify calls this player.
    The directory entries are checked again before each launch. The player
    belongs to [sw]. Closing it kills a song that is still playing. *)

type playing = {
  attempt : string;  (** Another one for each start. *)
  goes_on : bool;  (** The song was playing already. *)
}

val play : t -> key:string -> Radio_station.Track.t -> again:bool -> (playing, string) result
(** Plays this song and nothing else. One that already plays for the same [key]
    goes on, unless it has to start [again]. A replacement waits for the
    previous process to exit. A failed start preserves its exit identity. *)

val stop : t -> unit
(** Stop the child and forget the attempt after its exit is confirmed. *)

val ended : t -> string option
(** The attempt that is over, because its song is or because the program failed.
    It is told until another song starts or the player is stopped. Never waits:
    while one of these happens the answer is [None]. *)
