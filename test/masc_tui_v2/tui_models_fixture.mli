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
