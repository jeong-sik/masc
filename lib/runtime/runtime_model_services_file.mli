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

val install_key : string

val install_keys : string list
(** The keys of a service's [install] table. All of them are stated. *)

(** What a vendor's install script runs in. *)
type shell =
  | Sh
  | Bash

type install =
  { script : string  (** The address of the vendor's install script. *)
  ; shell : shell
  ; guide : string  (** The vendor's page about its client. *)
  }

val install_of_service : Otoml.t -> (install, string) result
(** The [install] table of one service. The error names the key. *)

val install : command:string -> install
(** The {!install_of_service} of the official client whose account starts
    [command]. Raises as {!refuse} does when no service starts it, or when its
    table does not read. *)
