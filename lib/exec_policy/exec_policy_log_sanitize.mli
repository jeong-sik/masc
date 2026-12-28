val sanitize_command_for_log_of_ir :
  fallback_cmd:string -> Masc_exec.Shell_ir.t -> string
val sanitize_parts : string list -> string
(** Redact one command already split into words: a word after a flag that
    {!Command_secret_mask.is_secret_flag} knows and any [key=value] word holding
    a secret become [[REDACTED]]. Matching those names is case-insensitive.
    The curl login options are case-sensitive and keep the user visible.

    A word hidden this way can say that more is a secret, as in the words
    [--with-token], [Bearer], [x]: [x] is hidden too. When such a word holds the name of a
    header, the rest of the command is hidden, with any command joined to it, also behind
    a header that holds a value ([--with-token], [Cookie: a=x], [y]): nothing says where
    the value of the header ends. The colon can be in a later word. Behind [-H] the name
    of the header stays in view, and so do the words after it.

    A private key whose [BEGIN] line is split over words is hidden up to its [END] line,
    or to the end of the command when it has none. *)
val truncate_for_log : ?max_len:int -> string -> string
