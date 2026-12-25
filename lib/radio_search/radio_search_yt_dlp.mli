(** Asking YouTube through yt-dlp. *)

type run = string list -> seconds:float -> (string, string) result
(** Runs yt-dlp with these arguments, and gives what it wrote. [Error] when it
    failed or was not done after so many seconds. *)

val search : run -> most:int -> string -> (Radio_search_answers.t list, string) result
(** Up to 4 to 12 videos, twice as many as the [most] that are needed, because
    some of them turn out to be no songs. *)

val describe : run -> Radio_station.Track.place -> (Yojson.Safe.t, string) result
(** What yt-dlp says of one video. *)
