(** The kinds of text a station's settings hold. Each reader gives the text as
    the station keeps it, or says why it cannot. *)

val handle : string -> (string, string) result
(** A Keeper's name: a letter or digit, then up to 62 letters, digits, [_],
    [.] or [-], without two dots in a row. *)

val slug : string -> (string, string) result
(** Lowercase letters and digits in groups joined by single hyphens, at most
    64 characters. *)

val one_line : ?tabs:bool -> string -> string
(** Collapses runs of spaces and line breaks, optionally including tabs. *)

val plain : most:int -> string -> (string, string) result
(** One line without control, format, private-use or unassigned characters. At most [most]
    characters are counted before the blanks around it are taken off. The
    result is in Unicode's composed form (NFC) and also fits [most]. *)

val spoken : most:int -> string -> (string, string) result
(** {!plain} text a presenter can say: breaks become blanks first, and
    addresses, home folders, nine digits in a row, 44 characters of a key,
    and the marks [**], [<], [>], [\[] and [\]] are refused. *)

val https_url : string -> (string, string) result
(** An [https] address of at most 2,048 characters with a host and without a
    user name. A blank or control character inside is refused. *)

val sha256 : string -> (string, string) result
(** 64 lowercase hexadecimal digits. *)

val video_id : string -> (string, string) result
(** The 11 characters of a YouTube video. *)

val supertonic_voice : string -> (string, string) result
(** The name of a Supertonic preset, which is a file name without [.json]. *)

val port : string -> string -> (string, string) result
(** [port prefix handle]: the name of the output that carries one kind of
    signal to one Keeper. Patchbay takes at most 63 lowercase characters
    without a dot, so any other name is folded and gets ten digits of its
    SHA-256. *)

(** {1 Characters} *)

val scalars : string -> Uchar.t list
(** Of a UTF-8 text. *)

val beginning : most:int -> string -> string
(** The first characters of a UTF-8 text, at most so many. *)

val folded : string -> string
(** A UTF-8 text without the difference between capital and small letters, as
    Python's [str.casefold()] writes it. *)

val letter_or_number : Uchar.t -> bool
(** Of any script. *)

(** {1 Characters of ids} *)

val letter_or_digit : char -> bool
val key_character : char -> bool
(** A letter, a digit, [_] or [-]. *)

val hexadecimal : char -> bool
(** A digit or [a] to [f]. *)

val exactly : int -> (char -> bool) -> string -> bool
(** So many characters, each of this kind. *)

val after : string -> string -> string option
(** What follows a prefix, when the text starts with it. *)

val https_address : string -> (string, string) result
(** An HTTPS URL with a host. A numeric port must be in the range 1 to 65535. *)
