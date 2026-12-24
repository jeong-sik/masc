(** [config/model-services.toml] as the binary carries it, before
    {!Runtime_model_services} reads its rows. It calls no other [Runtime_*]
    module, so a module that {!Runtime_model_services} itself depends on can
    ask which key variables the services name. *)

val services_key : string
val variable_key : string

val refuse : string -> 'a
(** Raises [Env_config_core.Config_error], which says the file in this binary
    cannot be read and why. *)

val read : unit -> Otoml.t
(** Raises as {!refuse} does when the file is missing or is not TOML. *)

val key_variables : unit -> string list
(** The [key-variable] of every service that has one, in file order. A name two
    services share appears twice. Raises as {!refuse} does when the file cannot
    be read or names none: an empty list here would let a key through. *)
