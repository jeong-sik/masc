(** The recordings the station made for itself: the opening of a programme, the
    signal of a channel, and what lies under a quiet floor. The operator lists
    the approved ones in [programme-music.toml] and keeps each in the folder
    [programme-music] beside it, under its SHA-256. *)

type programme = { hour : int; title : string }
(** A programme of the timetable, by the hour it starts at. *)

type timing =
  | Opening of { programme : programme; voice_from : float }  (** From here on a voice fits. *)
  | Signal of { beat : float }
  | Background  (** It can stop anywhere. *)

type cue = {
  channel : string;
  title : string;
  file : Radio_sounds_voice.t;
  sha256 : string;
  seconds : float;
  timing : timing;
  checked : Fs_compat.owned_regular_file_snapshot;  (** The file as it was when it had the approved contents. *)
}

type t

val create : manifest:string -> folder:string -> t
(** The absolute path of the list, which need not be there, and the folder that
    the station's sounds are served from. Nothing is read yet. *)

val refresh : t -> (unit, string) result
(** Reads the list if it is another file now, or if it was refused before, and
    puts a copy of every recording into the folder. One mistake refuses the whole
    list, and then the station has none of its recordings. *)

val cues : t -> cue list
val find : t -> Radio_sounds_voice.t -> cue option

val announcing : t -> channel:string -> programme option -> cue option
(** The opening of this programme, or the channel's signal when there is no
    programme. This and {!background} give a recording only while the list and
    the recording are the files that {!refresh} checked. *)

val background : t -> channel:string -> last:Radio_sounds_voice.t option -> cue option
(** What to put under a quiet floor. Of several, the one after the [last] that
    was heard on the channel. *)

val leaves : t -> Radio_sounds_voice.t option -> started:float -> stops:float -> now:float -> float
(** When a voice that is ready [now] can take over from this file, which plays
    until [stops]: at the end, unless it is one of these recordings. *)

val on_air : cue -> Yojson.Safe.t
(** What a receiver is told of the one that plays. *)

val status : t -> channel:string -> programme option -> Yojson.Safe.t
