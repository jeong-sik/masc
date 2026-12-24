(** The kinds of text a station's settings hold. Each reader gives the text as
    the station keeps it, or says why it cannot. *)

val handle : string -> (string, string) result
(** A Keeper's name: a letter or digit, then up to 62 letters, digits, [_],
    [.] or [-], without two dots in a row. *)

val slug : string -> (string, string) result
(** Lowercase letters and digits in groups joined by single hyphens, at most
    64 characters. *)

val plain : most:int -> string -> (string, string) result
(** One line without control, format, private-use or unassigned characters. At most [most]
    characters are counted before the blanks around it are taken off. The
    result is in Unicode's composed form (NFC). *)

val spoken : most:int -> string -> (string, string) result
(** {!plain} text a presenter can say: breaks become blanks first, and
    addresses, home folders, nine digits in a row, 44 characters of a key,
    and the marks [**], [<], [>], [\[] and [\]] are refused. *)

val https_url : string -> (string, string) result
(** An [https] address with a host and without a user name. A blank or
    control character inside is refused. *)

val sha256 : string -> (string, string) result
(** 64 lowercase hexadecimal digits. *)

val video_id : string -> (string, string) result
(** The 11 characters of a YouTube video. *)

val catalog_id : string -> (string, string) result
(** A track as the catalog names it: a YouTube video, or [spotify:track:],
    [apple:], [local:], [vault:] or [sc:] with the id of that kind. *)

val is_local_file : string -> bool
(** Whether a {!catalog_id} names a file of the station. *)

val supertonic_voice : string -> (string, string) result
(** The name of a Supertonic preset, which is a file name without [.json]. *)

val port : string -> string -> (string, string) result
(** [port prefix handle]: the name of the output that carries one kind of
    signal to one Keeper. Patchbay takes at most 63 lowercase characters
    without a dot, so any other name is folded and gets ten digits of its
    SHA-256. *)
