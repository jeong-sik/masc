(** Sounds without words that the station makes itself, with ffmpeg. *)

type t = { sound : string;  (** An MP3 file. *) seconds : float }

(** {1 Before an answer}

    The three notes of the station come between a question and its answer. *)

val chime : Eio_unix.Stdenv.base -> ffmpeg:string -> (t, string) result

val chime_id : question:string -> (string, string) result
(** The piece in which the chime is played after this question. A question has
    only one. *)

val chime_file : question:string -> (Radio_sounds.Voice.t, string) result

(** {1 Before a handover}

    Music for the last seconds of a presenter, when no notice fits any more. *)

val handover : Eio_unix.Stdenv.base -> ffmpeg:string -> (string, string) result
(** An MP3 file of twelve seconds. {!Radio_sounds.Mp3.beginning} cuts it. *)

val keep_handover : folder:string -> string -> (Radio_sounds.Voice.t, string) result
(** Saves such a beginning under a name that says what is in it. Afterwards
    {!is_handover} is true. *)

val is_handover : folder:string -> Radio_sounds.Voice.t -> bool
(** Whether it is there and still has the contents that its name says. This reads
    the whole file. *)
