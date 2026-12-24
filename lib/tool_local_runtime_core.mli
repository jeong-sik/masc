
(** Tool_local_runtime_core — one string parse helper, [parse_int_opt].

    {!Tool_local_runtime_http} does [include Tool_local_runtime_core], so
    this module's surface is re-exported through it. *)

(** {1 Parse helpers} *)

val parse_int_opt : string -> int option
(** [parse_int_opt s] is {!int_of_string_opt} composed with
    {!String.trim} — convenience for cmdline / JSON-string-int
    coercion. *)
