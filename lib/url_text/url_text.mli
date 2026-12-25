(** Reading the text of a URL that someone else wrote. *)

val read : string -> Uri.t option
(** What [Uri.of_string] reads in the text, or [None] when it cannot read it.

    [Uri.of_string] raises on a host that starts with more digits than an
    [int] holds, and its interface does not say so. A link comes from a reply,
    a chat message, a web page or another server's answer, and one that cannot
    be read must not end the work it was found in. *)

val read_as_written : string -> Uri.t option
(** {!read}, when the server it finds is the one the text names: a host, and no
    port or one from 1 to 65535. An address a request is sent to is read this
    way.

    [Uri.of_string] stops a host after an IPv4 address and leaves the rest to
    the path, so it reads [https://192.0.2.7.example.org:8443/x] as the host
    [192.0.2.7] on port 443. It also stops at a character a host cannot hold,
    and drops a port no [int] holds. What follows would go to a server nobody
    wrote. A user name in the text is left to the caller, in
    [Uri.userinfo]. *)

val resolve : base:Uri.t -> string -> Uri.t option
(** The address a text names in an answer that came from [base], such as a
    redirect or a link of a page: a place on the same server, or another
    server, read as {!read_as_written} reads it. *)

val readable_server : string
(** What {!read_as_written} asks of a host and a port, for the message that
    refuses another text. *)
