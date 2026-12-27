(** The forms the key and slash reducers of [Update_actions] open for the
    operator to fill in or confirm: goal, task, wiki, memory act,
    board comment, Keeper lifecycle, add-on attach and ask, harness overrule,
    connector and setup forms.

    A function returns the model with the form open and the reads it sends.
    When the form cannot open it returns the model with a toast, or unchanged.
    [open_addon_ask_modal] opens the ask-answer overlay, not an inline form,
    and sends its read only when there is no open ask. The only commands built
    here are [Cmd.Http_get].

    Functions that go through [Nav_forms.open_inline_modal] ask [Rbac_policy]
    before the form opens. The others build the form themselves and do not ask.
    [Update_nav_submit.submit_inline_modal] asks for every inline form when it
    is submitted. *)

open Masc_tui_core
open Masc_tui_protocol

val open_goal_confirm_modal :
  Model.t -> Wire_goals.goal -> Model.t * Cmd.t list
(** Opens the dialog that shows a Goal's proof and confirms the Goal with it,
    and sends the read of that proof. *)

val open_memory_act_modal :
  Model.t -> keeper_default:string -> Model.t * Cmd.t list

val open_wiki_edit_modal :
  now:Clock.Mono.t -> Model.t -> slug:string -> Model.t * Cmd.t list

val open_task_transition_modal :
  now:Clock.Mono.t -> Model.t -> Wire_tasks.task -> Model.t * Cmd.t list

val open_task_link_goal_modal :
  now:Clock.Mono.t -> Model.t -> Wire_tasks.task -> Model.t * Cmd.t list

val open_goal_upsert_modal :
  Model.t -> ?goal:Wire_goals.goal -> unit -> Model.t * Cmd.t list

val open_board_author :
  now:Clock.Mono.t -> operation:[ `Edit | `Closure ] -> Model.t -> Model.t * Cmd.t list

val open_board_comment_for_selected :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_keeper_lifecycle_modal :
  Model.t -> keeper:string -> default_action:string -> Model.t * Cmd.t list

val open_addon_detach_modal : Model.t -> instance_id:string -> Model.t * Cmd.t list
val open_selected_addon_removal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_addon_attach_modal :
  [ `Manual | `Path of string * string
  | `Package of Wire_lane_addon_packages.addon_package_preview * Wire_lane_addon_packages.carried_package option ] ->
  Model.t -> Model.t * Cmd.t list

val open_addon_ask_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_harness_overrule_for_selected :
  verdict:Wire_verification.harness_verdict_decision ->
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_connector_form_populated : Model.t -> Model.t * Cmd.t list
