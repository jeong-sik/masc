(** Small env parsing helpers shared by llm_provider modules.

    These helpers intentionally read at call time. They are used for debug/test
    toggles where a process-level env mutation should affect later calls. *)

(** Parse a boolean-ish env value.

    Accepted true values are ["1"], ["true"], ["yes"], and ["on"]. Accepted
    false values are ["0"], ["false"], ["no"], ["off"], and the empty string.
    Matching is case-insensitive after trimming. Unknown values return
    [default], which is [false] unless supplied. *)
val bool_of_string : ?default:bool -> string -> bool

(** Read [name] with [Sys.getenv_opt] and parse it with [bool_of_string]. *)
val bool_env : ?default:bool -> string -> bool
