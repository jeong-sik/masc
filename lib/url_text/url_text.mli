(** Reading the text of a URL that someone else wrote. *)

val read : string -> Uri.t option
(** What [Uri.of_string] reads in the text, or [None] when it cannot read it.

    [Uri.of_string] raises on a host that starts with more digits than an
    [int] holds, and its interface does not say so. A link comes from a reply,
    a chat message, a web page or another server's answer, and one that cannot
    be read must not end the work it was found in. *)
