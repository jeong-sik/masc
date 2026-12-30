(** Model changes, with the commands they send, that the key and slash
    reducers of [Update_actions] apply and that do not open a form. One
    reducer branch reads some of them, several branches read others, and
    the [Update_key] modules read seven directly.

    By topic: opening a file peek in Code; opening the Models screen; saving,
    dry-running and stepping settings; stepping artifact revisions and search
    matches; approving or stopping a goal; board votes, pins and recovery;
    dismissing Keeper chat errors; composer focus for a slash command;
    wardrobe gift windows and shop receipts; personal memory and its
    retraction; Keeper interrupt, boot, pause, resume, shutdown and wake;
    unbinding an OAuth provider or a connector target
    ([unbind_on_second_press] and [restore_preset_on_second_press] send their
    POST on the second press); tools mode
    and turn details; and the toasts that refuse an action. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val open_file_peek_in_code : Model.t -> Nav.file_peek -> Model.t * Cmd.t list

val open_models : Model.t -> Model.t * Cmd.t list
(** The Models screen. From a Keeper's chat or details it opens on that
    Keeper: why it is answered by the model it has, and where to move it. *)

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

val dry_run_keeper_config :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val step_artifact_revision :
  now:Clock.Mono.t -> delta:int -> Model.t -> Model.t * Cmd.t list

val step_settings_pane_lr :
  now:Clock.Mono.t -> Model.t -> Keymap.move_dir -> Model.t * Cmd.t list

val goal_action_on_approve :
  now:Clock.Mono.t -> Model.t -> Wire_goals.goal -> Model.t * Cmd.t list

val block_selected_goal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val goal_action_on_stop :
  now:Clock.Mono.t -> Model.t -> Wire_goals.goal -> Model.t * Cmd.t list

val upvote_board_target : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val toggle_board_pin : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val dismiss_keeper_chat_errors :
  now:Clock.Mono.t -> keeper:string -> Model.t -> Model.t * Cmd.t list

val take_back_message : keeper:string -> Model.t -> Model.t option
(** {!Drafts.take_back} for the Keeper the message box then writes to. The error
    of the message's stream goes too. *)

val step_artifact_search :
  now:Clock.Mono.t -> delta:int -> Model.t -> Model.t * Cmd.t list

val focus_composer_for_slash : Model.t -> Model.t * Cmd.t list

val start_command :
  now:Clock.Mono.t -> Slash.spec -> Model.t -> Model.t * Cmd.t list
(** Puts the name of a command that needs more than its name into the composer
    and focuses it. A message being written there stays, with a warning. *)

val open_wardrobe_gift_windows : Model.t -> Model.t * Cmd.t list

val toggle_shop_receipts : Model.t -> Model.t * Cmd.t list

val set_personal_memory : Model.t -> Personal_memory_store.t -> Model.t

val back_out_of_personal_memory : Model.t -> Model.t

val begin_personal_memory_confirmation :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val send_personal_memory_retraction :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
(** Send the open confirmation: its exact [memory_id] with the typed reason,
    under a new [plan_id]. A blank reason sends nothing. *)

val request_keeper_interrupt :
  ?from_escape:bool ->
  now:Clock.Mono.t ->
  keeper:string ->
  target:Cmd.keeper_turn_interrupt_target ->
  Model.t ->
  Model.t * Cmd.t list

val dispatch_keeper_boot :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_ctl_up :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_wakeup :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_pause :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_resume :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_shutdown :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val restore_preset :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list
(** Sends nothing while the server has not answered the last one. *)

val restore_preset_on_second_press :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val unbind_on_second_press :
  now:Clock.Mono.t ->
  target:Model.unbind_target ->
  ask:Say.t ->
  sent:Say.t ->
  req:Cmd.post_request ->
  Model.t ->
  Model.t * Cmd.t list

val dispatch_keeper_smart_wake :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val dispatch_keeper_up :
  now:Clock.Mono.t -> name:string -> Model.t -> Model.t * Cmd.t list

val missing_lifecycle_keeper_usage :
  now:Clock.Mono.t -> cmd:string -> Model.t -> Model.t * Cmd.t list

val apply_slash_tools :
  now:Clock.Mono.t -> Slash.tools_mode option -> Model.t -> Model.t * Cmd.t list

val apply_toggle_turn_details :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val missing_composer_choice : now:Clock.Mono.t -> Model.t -> Model.t
