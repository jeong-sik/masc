(** The forms the key and slash reducers of [Update_actions] open for the
    operator to fill in or confirm: goal, task, wiki, memory act, fusion,
    runtime lane, board comment, Keeper lifecycle, add-on attach and ask,
    harness overrule, connector, runtime assignment and setup forms.

    A function returns the model with the form open and the reads it sends.
    When the form cannot open it returns the model with a toast, or unchanged.
    [open_addon_ask_modal] opens the ask-answer overlay, not an inline form,
    and sends its read only when there is no open ask. The only commands built
    here are [Cmd.Http_get].

    Functions that go through [Update_nav.open_inline_modal] ask [Rbac_policy]
    before the form opens. The others build the form themselves and do not ask.
    [Update_nav_submit.submit_inline_modal] asks for every inline form when it
    is submitted. *)

open Masc_tui_core
open Masc_tui_protocol

val open_goal_confirmation_proof_modal :
  Model.t -> goal_id:string -> criterion_revision:string -> Model.t * Cmd.t list

val open_memory_act_modal :
  Model.t -> keeper_default:string -> Model.t * Cmd.t list

val open_wiki_edit_modal :
  now:Clock.Mono.t -> Model.t -> slug:string -> Model.t * Cmd.t list

val open_fusion_launch_modal : Model.t -> Model.t * Cmd.t list

val open_runtime_lane_create_modal : Model.t -> Model.t * Cmd.t list

val open_runtime_lane_edit_modal :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_runtime.failover_lane ->
  Model.t * Cmd.t list

val open_named_lane_delete_modal : Model.t -> string -> Model.t * Cmd.t list

val open_runtime_lane_delete_modal :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_runtime.failover_lane ->
  Model.t * Cmd.t list

val open_task_transition_modal :
  now:Clock.Mono.t -> Model.t -> Wire_work.task -> Model.t * Cmd.t list

val open_task_link_goal_modal :
  now:Clock.Mono.t -> Model.t -> Wire_work.task -> Model.t * Cmd.t list

val open_goal_upsert_modal :
  Model.t -> ?goal:Wire_work.goal -> unit -> Model.t * Cmd.t list

val open_board_comment_for_selected : Model.t -> Model.t * Cmd.t list

val open_keeper_lifecycle_modal :
  Model.t -> keeper:string -> default_action:string -> Model.t * Cmd.t list

val open_addon_attach_modal :
  ?manifest_path:string -> ?run_id:string -> Model.t -> Model.t * Cmd.t list

val open_addon_ask_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_harness_overrule_for_selected :
  verdict:Wire_work.harness_verdict_decision ->
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_connector_form_populated : Model.t -> Model.t * Cmd.t list

val open_runtime_assign_modal :
  Model.t ->
  ?keeper_default:string ->
  ?runtime_default:string ->
  unit ->
  Model.t * Cmd.t list

val open_setup_account_key_modal :
  Model.t -> ?integration_default:string -> ?expected_scope_id:string ->
  unit -> Model.t * Cmd.t list
(** The admin Setup API key form ([/api/v1/setup/credential]), its provider
    field filled with [integration_default]. Opened from the account overlay,
    it returns there. *)

val open_setup_login_modal :
  Model.t -> ?integration_default:string -> unit -> Model.t * Cmd.t list
