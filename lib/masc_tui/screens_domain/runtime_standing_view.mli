(** How the TUI words the standing the server gives a runtime or an account
    (RFC quotas-says-who-works-what-is-usable-and-when-limits-free D4). The
    words match the dashboard's [standing-view.ts].

    The server decides every state; this module names it and decides none. *)

open Masc_tui_core
open Masc_tui_protocol

val state_label : lang:Say.lang -> Wire_runtime_standing.state -> string

val cause_label :
  lang:Say.lang ->
  Wire_runtime_standing.state ->
  Wire_runtime_standing.cause ->
  string
(** The provider stated no reason for refusing every request, so a refusal on
    a blocked account is never relabeled as a credential or a payment. *)

val reason_label : lang:Say.lang -> Wire_runtime_standing.t -> string
(** The state and, when the server names one, its cause. *)

val short_label :
  lang:Say.lang -> now_unix:float -> Wire_runtime_standing.t -> string
(** The state and the cause of a block or a deferral; a deferral with an end
    time adds how long until it ends. An account block names its cause
    alone: the Quotas tab already lists it under the accounts held back. *)

val runtime_label :
  lang:Say.lang -> now_unix:float -> Wire_runtime_standing.t -> string
(** What a Runtime screen row says of a held-back runtime: [short_label],
    except that an account block names the state too, since no group around
    the row says so. *)

val detail_label :
  lang:Say.lang ->
  now_unix:float ->
  clock:(float -> string option) ->
  account_fact_noted_at:float option ->
  Wire_runtime_standing.t ->
  string
(** The state and what it says after it, as the dashboard's
    [standingSentence] words it: the cause, when a blocked account last said
    it, and when a held-back account is looked at again or stops being
    deferred, with who set that time. [clock] writes an instant as the local
    clock, [None] when it cannot. *)

val tone : Wire_runtime_standing.t -> Theme.status_token * Glyph.t
(** A block waits on a fix; a deferral ends on its own. *)

val no_runtime_label : lang:Say.lang -> string
(** An account no runtime uses: the server sends it no standing (D4). *)
