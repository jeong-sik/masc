(** Compile-time exhaustive {!Keymap.action} and {!Slash.parsed} reducers. *)

open Masc_tui_core
open Masc_tui_keymap

val execute_action :
  now:Clock.Mono.t -> Model.t -> Keymap.action -> Model.t * Cmd.t list

val execute_slash :
  now:Clock.Mono.t -> Model.t -> Slash.parsed -> Model.t * Cmd.t list

val open_setup_account_key_modal :
  Model.t -> ?integration_default:string -> ?expected_scope_id:string ->
  unit -> Model.t * Cmd.t list
(** The admin Setup API key form ([/api/v1/setup/credential]), its provider
    field filled with [integration_default]. Opened from the account overlay,
    it returns there. *)

val send_personal_memory_retraction :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Send the open confirmation: its exact [memory_id] with the typed reason,
    under a new [plan_id]. A blank reason sends nothing. *)

val toggle_shop_receipts : Model.t -> Model.t * Cmd.t list

val apply_staged_tui_pref_if_needed :
  now:Clock.Mono.t ->
  key:string ->
  Model.t ->
  Config_store.t ->
  (Model.t * Cmd.t list) option

val save_settings_config :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val dry_run_settings_config :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val step_settings_pane_lr :
  now:Clock.Mono.t -> Model.t -> Keymap.move_dir -> Model.t * Cmd.t list

val missing_composer_choice : now:Clock.Mono.t -> Model.t -> Model.t

val flow_pager_keeper : Model.t -> string option

val active_wardrobe_target :
  Model.t -> Masc_tui_protocol.Wire_wardrobe.target option
(** The wardrobe the Keepers work tab shows, if any. *)

val open_wardrobe_gift_windows : Model.t -> Model.t * Cmd.t list
