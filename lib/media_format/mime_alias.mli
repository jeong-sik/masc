(** The other names clients declare for the media types an attachment keeps. *)

val canonical : string -> string
(** The name the attachment store keeps for this one, after the caller has
    trimmed, lowercased and dropped parameters. A name with no alias, known or
    not, comes back as it is. *)

val audio_extension : string -> string option
(** The file ending for speech declared as this media type, written as the
    client sent it: case, parameters ([audio/ogg; codecs=opus]) and the names
    above make no difference. A speech service may tell the format from the
    file name alone. [None] for every other type. *)
