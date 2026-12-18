(** The sentence of an HTTP refusal body, [{"error": sentence, ...}]: the
    shape [Server_refusal] declares and writes. The server's writers name the
    member through {!field}; every CLI that prints a server's refusal reads it
    with {!of_body}. It sits below the server library so a CLI library that
    does not link the server reads it the same way. *)

val field : string
(** ["error"]. *)

val of_body : string -> string option
(** The sentence, ready to print on a terminal row: control and invisible
    characters are escaped ({!Tui_terminal_text.sanitize_terminal_text}),
    because the sentence can quote an outside server's words. [None] when the
    body is not a JSON object with exactly one {!field} member holding a
    string. A client prints it; it never branches on it. *)
