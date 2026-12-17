(** Boot-resolved HTTP authorization policy.

    Environment reads belong to the server composition root. Request handlers
    receive this closed, parsed policy through {!Server_auth.configure} and do
    not re-read or re-parse ambient process state. *)

type raw =
  { loopback_dev_mutation_origins : string
        (** Comma-separated origins; blank names none. *)
  }

type resolve_error =
  | Malformed_origin of
      { name : string
      ; raw : string
      }

type t

val read_env : unit -> raw
(** Read the HTTP authorization input once: the origins from
    {!Env_config_runtime.Transport.dev_mutation_origins}, which falls back to
    runtime.toml and then to the shipped config/runtime.toml. *)

val resolve : raw -> (t, resolve_error) result
(** Parse the complete policy. A malformed origin is an error. *)

val fail_closed : t
(** Policy used before the composition root installs configuration: no
    development origin is allowlisted. *)

val loopback_dev_mutation_origins : t -> Server_request_authority.serialized_origin list
val equal : t -> t -> bool
val resolve_error_to_string : resolve_error -> string
