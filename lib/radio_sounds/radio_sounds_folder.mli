(** The station's music folder. *)

type t = {
  songs : Radio_store.Tracks.song list;
  left_out : (string * string) list;  (** Files and folders below it, and why. *)
}

val scan : Radio_search.Yt_dlp.run -> string -> (t, string) result
(** Every song in the folder and below it, by the names of the files: [Artist -
    Title.mp3], or a title in a folder with the artist's name. A song is the
    same as long as its file keeps its place in the folder. The program is ffprobe,
    which says how long each is. The configured root is resolved once.
    Links encountered inside the folder are skipped. *)
