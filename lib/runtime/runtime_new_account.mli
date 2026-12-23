(** An account runtime.toml does not have yet: the [\[providers.<id>\]] table it
    is written as and what the loader reads from that table. They are made
    together, so a table the loader refuses never becomes an account. *)

type t

(** What the account gets in with. *)
type entry =
  | Unstated
    (** Nothing to write: a client's own login, or a server that asks for
        none. *)
  | Login_home of string  (** A login in an account home of its own. *)
  | Key_variable of string  (** The environment variable its key is in. *)
  | Key_file of string

val of_service :
  Runtime_schema.config ->
  Runtime_model_services.t ->
  label:string option ->
  entry ->
  (t, string) result
(** Its id is the service's name, or the first of [<name>-2], [<name>-3], …
    that no account has. One that differs only in case is that name too. A label
    left out is the service's own, numbered the same way. *)

val of_address :
  Runtime_schema.config -> address:string -> label:string -> entry -> (t, string) result
(** A server of the operator's own. No catalog row speaks for it, so it is a
    service of its own id. *)

val own_server_name : string
(** What the id of such an account begins with: [<name>], [<name>-2], … *)

val address_of_service : Runtime_schema.config -> Runtime_service.t -> (string, string) result
(** Where the first account of the service is reached, or where a new one would
    be while it has none. For a tool that calls the service itself and no order.
    An error for a client run on this computer, and for a service without an
    account that masc does not list. *)

val provider : t -> Runtime_schema.provider

val connected_already : Runtime_schema.config -> t -> Runtime_schema.provider option
(** The account that gets in with the same login, or with the same key at the
    same address: the two would spend one limit and fail together. *)

val table : t -> string
(** Its lines of TOML, with the tables under it. *)
