(** How long an MP3 file plays, by its frames. *)

val seconds : live:bool -> string -> (float, string) result
(** An [Error] when the file is not whole MPEG audio of layer 3: a frame is cut
    off or unknown, or the file itself says that it has another length. A tag
    before and after the frames may be there. With [live] every frame has to be
    what the station asks of a voice service, 44.1 kHz at 128 kbit/s. *)

val beginning : string -> seconds:float -> (string * float, string) result
(** Its first frames, as many as it takes to last so long, and how long they are.
    At least two, because players cannot tell how long a single frame is. Only
    for a file that begins with a frame and is what the station asks of a voice
    service. *)
