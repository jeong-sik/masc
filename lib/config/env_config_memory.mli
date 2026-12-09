(** Shared env parsing helpers for memory-related keeper knobs.

    Blank env values are treated as unset. A present but unrecognized value
    raises [Env_config_core.Config_error]: silently substituting the
    default would run the knob at a value the operator never chose. *)

val parse_bool_token : string -> bool option
(** [None] when the token is in neither accepted vocabulary. *)

val get_bool_logged : string -> default:bool -> bool
(** Resolve [name] through env/TOML. Unset and blank take [default]; a
    present token outside the accepted vocabularies raises
    [Env_config_core.Config_error]. *)
