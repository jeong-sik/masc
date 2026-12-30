(** Failure handling for the branches of [Update_http.apply_http_reply].

    A branch that gets an error instead of a payload writes the failure into
    the slot its panel renders, records an incident, or does both. This module
    does not depend on [Update_http], so a module that [Update_http] calls can
    use it too. *)
open Masc_tui_core

type read_settlement = { settle_failed_read : 'a. 'a Observed.t -> 'a Observed.t }
(** Settles a slot with the failure of the read that just failed, through
    {!Observed.settle}: a slot that holds a value keeps it, stale. The field
    is polymorphic so one settlement serves slots of different types. *)

val settle_failed :
  now:Clock.Mono.t ->
  reason:string ->
  retryable:bool ->
  'a Observed.t ->
  'a Observed.t
(** Settle the slot with a failure built from [reason] and [retryable] at
    [now]. The failure replaces the slot's value instead of keeping it stale
    (see {!Observed.without_value}). *)

val err_reply :
  now:Clock.Mono.t ->
  source:Health.incident_source ->
  ko:string ->
  en:string ->
  fail:(Model.t -> Model.t) ->
  Msg.http_error ->
  Model.t ->
  Model.t * Cmd.t list
(** Apply [fail] to the model for [Transport], [Http_error] and [Decode_error]
    errors, and leave it unchanged for [Workspace_mismatch]. Then pass the
    error to {!Update_incident.record_http_incident} with a context built from
    [ko] and [en]. *)

val read_err_reply :
  now:Clock.Mono.t ->
  source:Health.incident_source ->
  ko:string ->
  en:string ->
  fail:(read_settlement -> Model.t -> Model.t) ->
  Msg.http_error ->
  Model.t ->
  Model.t * Cmd.t list
(** Like {!err_reply}, for reads. Build the read failure from the error with
    {!Msg.read_failure}, hand [fail] a {!read_settlement} that settles any slot
    with it, and record the incident as {!err_reply} does. *)

val stale_err_reply :
  now:Clock.Mono.t ->
  source:Health.incident_source ->
  ko:string ->
  en:string ->
  Msg.http_error ->
  Model.t ->
  Model.t * Cmd.t list
(** Handle a read error whose target is no longer active: forward
    {!Msg.Workspace_mismatch} to {!Update_incident.record_http_incident}
    without mutating the slot, and drop all other errors cleanly. *)

val rejected_read :
  now:Clock.Mono.t ->
  source:Health.incident_source ->
  summary:Say.t ->
  retryable:bool ->
  fail:(Observed.failure -> Model.t -> Model.t) ->
  string ->
  Model.t ->
  Model.t * Cmd.t list
(** Record a domain rejection and settle the affected slot with the same
    scrubbed reason. Preserve the server's typed outcome through transport. *)
