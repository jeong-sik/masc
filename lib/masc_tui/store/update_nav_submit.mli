(** Submitting the open inline form.

    [submit_inline_modal] returns the model as it is, with no command, when no
    form is open, when the open form is already submitting, or when its
    [note_prefill_id] is set. Otherwise it first asks
    [Rbac_policy.decide_inline_action] for the form's kind: a refusal closes
    the form and shows the reason as a warning toast. A form with a required
    field blank, or with a value that cannot be sent, stays open and says why.

    What each form sends is in the [Update_submit_*] module of its workspace. *)

open Masc_tui_core

val submit_inline_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val append_harness_judgment : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val publish_direct : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** The separate confirmation key uses the same permission and submission checks. *)
