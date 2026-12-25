val sanitize_command_for_log_of_ir :
  fallback_cmd:string -> Masc_exec.Shell_ir.t -> string
val sanitize_parts : string list -> string
(** Redact one command already split into words: a word after a flag that
    {!Command_secret_mask.is_secret_flag} knows and any [key=value] word holding
    a secret become [[REDACTED]]. Matching is case-insensitive.

    A word hidden this way can say that more is a secret, as in the words
    [--with-token], [Bearer], [x]: [x] is hidden too. After a header name that is
    a word of its own ([--with-token], [Cookie:], [a=x]), or a header whose value
    goes on in the next word ([--with-token], [Authorization: Bearer], [x], or
    [Cookie: a=x;], [b=y]; {!Secret_patterns.ends_in_an_unfinished_header}), the rest
    of the command is hidden, with any command joined to it: nothing says where the
    value of the header ends.

    The value of a flag can also be the first word of a secret that is split over
    words. A private key whose [BEGIN] line is split is hidden up to its [END] line, or
    to the end of the command when it has none. A header whose colon is not in the word
    of its name, or whose value goes on in the next word ([Cookie: a=x], [; b=y]), hides
    the rest of the command. *)
val truncate_for_log : ?max_len:int -> string -> string
