(** A line of a presenter, read aloud by the first voice that can.
    {!Radio_voices_laws.next} says whose turn it is, and is asked again before
    each of them. *)

type voices = {
  folder : string;  (** For the recordings. *)
  numbers : unit -> ((string * string) list, string) result;
      (** The voice service's number of each voice, by its name: usually {!numbers} of a file. *)
  eleven : Radio_voices_eleven.t;
  masc : Radio_voices_machine.masc option;
  preset : Radio_voices_machine.preset option;
  say : string option;
  ffmpeg : string option;
}

type t
(** Remembers which voices rest. *)

val create : Eio_unix.Stdenv.base -> voices -> t
val voices : t -> voices

val numbers : string -> ((string * string) list, string) result
(** From the station's [voices.json]. A file that is not there names nobody. *)

(** Who may read. *)
type plan =
  | Recorded  (** Whatever nobody waits for, such as the weather. *)
  | Live of Radio_voices_laws.choice  (** What the station chose for its presenters. *)
  | Own of Radio_station.Config.route list  (** Only these, in this order. *)

val plan :
  Radio_station.Config.speech option -> live:Radio_voices_laws.choice option -> Radio_voices_master.timing -> plan
(** For a presenter with these settings. A short sound under somebody else's words
    can have voices of its own. *)

val route_of : Radio_voices_laws.choice -> Radio_station.Config.route
(** Its speech model, with the speaker's own voice. *)

type line = {
  speaker : string;
  words : string;
  about : string;  (** What the words are for. It is a part of the recording's name. *)
  language : string;
  timing : Radio_voices_master.timing;  (** [Recorded] lines are always [Normal]. *)
}

type limits = {
  service : Radio_voices_eleven.patience;
  preset : float;  (** Seconds for a preset voice. *)
  ffmpeg : float;
}

val limits : Radio_station.Config.t -> limits

type outcome =
  | Read of { file : Radio_sounds.Voice.t; seconds : float }
  | Withdrawn
  | Unvoiced  (** Nobody could, although the line was still wanted. *)

type failure = {
  by : Radio_voices_laws.reader option;  (** [None] when no voice could read such words. *)
  why : string;
  rest : int option;  (** Seconds for which nobody asks this voice again for this speaker. *)
}

val read_checked :
  t -> limits -> plan -> line -> wanted:(unit -> (bool, 'error) result) ->
  (outcome * failure list, 'error) result
(** Recheck permission before each voice. A failed lookup stops the
    chain with that error. Only [Ok false] means the line was withdrawn. *)

val read : t -> limits -> plan -> line -> wanted:(unit -> bool) -> outcome * failure list
(** Also says who had no voice for it. The same line is only read once: its
    recording is used again as long as it is in the folder.

    [wanted] is asked before each voice. The plan is not read again in between,
    so [wanted] must also say no once the settings that the plan came from have
    changed or cannot be read. *)
