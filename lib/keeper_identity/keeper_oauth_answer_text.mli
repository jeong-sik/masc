(** The words of an OAuth server, made fit to show a person.

    A server's error text is not masc's: it can hold an HTML page, a terminal
    escape sequence or bytes that are no UTF-8. *)

val max_display_bytes : int

val display : string -> string
(** One line of at most {!max_display_bytes} bytes, with ["..."] after a text
    that was cut. Whitespace runs become one space, control and bidirectional
    characters are dropped, and an invalid byte becomes U+FFFD. *)

val description : (string * Yojson.Safe.t) list -> string option
(** [error_description] (RFC 6749 §5.2, RFC 7591 §3.2.2) as {!display} shows
    it. [None] when it is absent, no string or shows nothing. *)

val refusal : code:string option -> description:string option -> raw_summary:string -> string
(** What a refusal said: the code with the description after it, or the one of
    them that is there, or else [raw_summary]. *)
