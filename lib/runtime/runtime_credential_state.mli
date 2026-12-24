(** Whether a runtime can authenticate to its provider, as the Settings
    surface and the quota standing read it. The state comes from the runtime's
    declared credential and the process environment; it never carries the
    secret. *)

type t =
  | Configured
  | Not_required
  | Client_managed
  | Person_scoped
  | Missing
  | Unconfigured
[@@deriving enumerate]

val of_runtime : Runtime_instance.t -> t

val to_wire : t -> string
(** [configured], [not_required], [client_managed], [person_scoped],
    [missing] or [unconfigured]. *)

val best : t list -> t
(** The state of an account that several runtimes share: the first of
    [Configured], [Person_scoped], [Client_managed], [Not_required],
    [Missing] that any of them has, and [Unconfigured] for an empty list. *)

val key_missing : t -> bool
(** No key, or no credential declared at all (RFC quotas D4, order 1). *)

val is_operator_ready : t -> bool
(** Whether an operator lane can call a runtime with this credential state
    without a person's per-turn credential: {!Configured}, {!Not_required}, or
    {!Client_managed}. *)

val home_unread : Runtime_instance.t -> bool
(** MASC cannot use the [config.toml] in the client home of the runtime. *)

val look_for_programs : unit -> Runtime_instance.t -> bool
(** Whether the program a call of the runtime starts is on this computer, as
    {!Runtime_official_cli_install.locate} finds it. A runtime called over HTTP
    starts none. Make one for each view: it looks for each program once, and does
    not see one that is installed or removed after that. *)

val for_standing :
  finds_program:(Runtime_instance.t -> bool) ->
  t ->
  Runtime_instance.t list ->
  Runtime_standing.declared_credential
(** The state as the standing of the account of these runtimes takes it. An
    account whose home cannot be used is [Client_managed] here and has
    [No_login] there. One none of whose runtimes finds its program has
    [No_program], whatever its key or its login is. *)

val why_not_callable : Runtime_instance.t -> string option
(** Why a request to the runtime could only be refused, in words that name no
    path: its account gives no key, or its home cannot be used. The key of a
    person's account is read for each call, so it is never the reason here. *)
