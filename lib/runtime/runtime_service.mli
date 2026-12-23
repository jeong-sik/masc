(** Who answers, apart from which account pays for it.

    A step of an order names a service, and every account of that service can
    answer it. An official client is a service of its own: Claude Code on a
    subscription and Claude over the API are two services, so a subscription
    at its limit never turns into an API charge the operator did not write. *)

type t =
  | Claude_code
  | Codex
  | Acp of Runtime_acp_protocol.driver
  | Http of string
      (** The AGENT_CORE catalog provider an HTTP account speaks as, or the
          account's own id for a server the catalog does not know. *)

val name : t -> string
(** The name runtime.toml writes. *)

val of_name : string -> t
(** The service a name means. A name no official client has is an HTTP
    service; whether any account speaks as it is for the caller to say. *)

val label : t -> string option
(** What an official client calls itself. [None] for an HTTP service, whose
    name the provider catalog reads. *)

val clients : t list
(** The official clients, whose names no HTTP service may take. *)

val equal : t -> t -> bool
val pp : Format.formatter -> t -> unit
val show : t -> string
