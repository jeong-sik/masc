(** The other names clients declare for the media types an attachment keeps. *)

val canonical : string -> string
(** The name the attachment store keeps for this one, after the caller has
    trimmed, lowercased and dropped parameters. A name with no alias, known or
    not, comes back as it is. *)
