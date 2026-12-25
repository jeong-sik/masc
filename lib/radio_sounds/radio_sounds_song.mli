(** A song in the station's music folder. *)

val kind : string -> string option
(** The MIME type of a file with this name, when a browser can play it. *)

(** A file that somebody has looked at. *)
type t = private {
  root : string;
  path : string;
  kind : string;
  seen : Fs_compat.owned_regular_file_snapshot;
}

val look : folder:string -> string -> sha256:string option -> (t, string) result
(** The file at this path, which is in the folder or below it. With [sha256]
    its contents have to be those. Refuses a link on the way from the folder, and
    a file that is empty or larger than 128 MiB. *)

val read : t -> first:int -> past:int -> (string, string) result
(** The bytes from [first] up to [past]. An [Error] when the file is no longer
    the one that was looked at. *)
