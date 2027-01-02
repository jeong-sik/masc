(** What a presenter says, one MP3 file each in the station's own folder. *)

type t = private string
(** The name of such a file. *)

val of_string : string -> t option

val most_bytes : int
(** No such file is larger: 16 MiB. *)

val look : ?single_link:bool -> folder:string -> t -> (Fs_compat.owned_regular_file_snapshot option, string) result
(** What the file is now, without its contents. As long as this equals what {!read}
    gave, the file is the one that was read. A second name changes the snapshot.
    [single_link] defaults to false. Set it to true to reject a second hard link
    as {!read} does. [None] when there is no such file. *)

val read : folder:string -> t -> most:int -> (Fs_compat.owned_regular_file_contents option, string) result
(** Both functions reject a file the station does not own, a folder that others
    can write, a symbolic link, and an empty or too large file. Reading always
    requires exactly one hard link. *)

val save : folder:string -> t -> string -> (unit, string) result
(** Makes the folder when it is not there. Whoever reads the file meanwhile gets
    all of the old contents or all of these. *)

val master : folder:string -> sha256:string -> (string, string) result
(** The station's approved bytes under their digest in this folder. *)

val install : folder:string -> t -> string -> (Fs_compat.owned_regular_file_snapshot, string) result
(** Reuse an identical playback copy or save it atomically and read it
    back. The returned snapshot belongs to the bytes that were compared. *)
