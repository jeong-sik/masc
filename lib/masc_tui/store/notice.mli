(** A key or a command that is answered with a toast and does nothing else. *)

open Masc_tui_core

val info : now:Clock.Mono.t -> Say.t -> Model.t -> Model.t * Cmd.t list
val warn : now:Clock.Mono.t -> Say.t -> Model.t -> Model.t * Cmd.t list

val denied :
  now:Clock.Mono.t -> Rbac.deny_reason -> Model.t -> Model.t * Cmd.t list
(** Why the person may not do what they asked for. *)

val if_allowed :
  now:Clock.Mono.t ->
  Rbac.route_access ->
  Model.t ->
  (Model.t -> Model.t * Cmd.t list) ->
  Model.t * Cmd.t list
(** The action when the person may do it, and {!denied} when they may not. *)
