(** Private read-only connection from the receiver to the station archive.
    The receiver supplies its current clock and channel permissions. Neither
    database paths nor voice filenames are fields of a listener response. *)

val protocol : Yojson.Safe.t
val answer : ?notes:string -> state:string -> string -> Yojson.Safe.t
(** Parse before opening a file. Each query owns a fresh read-only handle,
    including after a failed open or a station file replacement. The host
    may supply the station's notes directory. Artwork and picture queries
    return empty results without a configured or initialized shelf.
    The receiver supplies the current station name and display names for
    script pages. Malformed private calls are invalid. A listener's bad
    filter or cursor gets [bad_query] before opening the station. Optional
    artwork can be unavailable independently of the playlist. *)
