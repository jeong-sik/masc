(** Submitting the open inline form.

    [submit_inline_modal] returns the model as it is, with no command, when no
    form is open, when the open form is already submitting, or when its
    [note_prefill_id] is set. Otherwise it first asks
    [Rbac_policy.decide_inline_action] for the form's kind: a refusal closes
    the form and shows the reason as a warning toast.

    The module opens {!Update_nav} and sits above it. The helpers that only
    this function reads are here too and are not exported.

    Warning 44 is on in the implementation: if {!Update_nav} comes to export a
    value with the name of one this code already uses from elsewhere, the build
    stops instead of the name changing its meaning. *)

open Masc_tui_core

val submit_inline_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
