(** Made-up model settings for tests and screen prints. *)

open Masc_tui_protocol

val now : float
(** The moment they were read at, in Unix seconds: 13:10 in Seoul. *)

val settings : Wire_models.t
(** A workspace in use. Every Codex account rests until later today, one Muse
    Code account has to sign in again, the last call to the model server of the
    workshop failed, one Claude Code account answers only where it is named,
    and nobody uses the last two orders. Two of the jobs that are on follow the
    default order. *)

val undecided : Wire_models.t
(** [settings] with two Kimi Code accounts nobody has put in order. *)

val blank : Wire_models.t
(** Nothing is connected and no order is made. *)

(** {1 Connecting an account} *)

val connections : Wire_model_connections.t
(** What there is to connect. On this computer are a Codex login no account is
    on, the login of an account that is connected, the key of a service no order
    calls, and a model server. Grok Build is not installed. *)

val with_account : service:string -> string -> Wire_models.t -> Wire_models.t
(** The settings once this account of the service is connected, as revision
    [r2]: each step that calls whichever account of the service answers calls it
    too. *)
