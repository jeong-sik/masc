(** Arms of [Update_actions.execute_action], one function per
    {!Masc_tui_keymap.Keymap.action} constructor, named after the constructor
    in lower case. Each function is the right-hand side of its arm as it was:
    it takes [~now] when the arm read it, the model, and the constructor's
    argument when it has one, and returns the next model with the commands to
    run.

    Here: the keys named for an act: answering an ask, refreshing, drafting,
    the primary action of the context, launching, approving, deleting, linking,
    unbinding, voting, dismissing errors, a provider key and account sign-in,
    asking about code, probing a sandbox, and Keeper wake, stop and interrupt.

    A key can mean something else on some surface, so the grouping follows the
    names and is no rule about what a function does. The arms moved:

    [Ask_select_choice], [Refresh], [Draft_wardrobe_request],
    [Context_primary_action], [Find_or_show_facts], [Unbind_connector],
    [Entity_approve_or_assign], [Configure_provider_key], [Account_login],
    [Poll_account_login], [Dismiss_errors], [Board_vote], [Ask_code_name],
    [Ask_code_question], [Ask_code_outline], [Probe_sandbox],
    [Refresh_browser_tabs], [Interrupt_turn], [Delete_selected],
    [Link_task_goal], [Keeper_wake_or_online], [Keeper_stop_armed].

    [execute_action] has a guarded arm for [Refresh] before the arm that calls
    [refresh], so [refresh] is what runs when that guard does not hold.

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core

val ask_select_choice :
  now:Clock.Mono.t -> Model.t -> int -> Model.t * Cmd.t list

val refresh : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val draft_wardrobe_request : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val context_primary_action : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val find_or_show_facts : Model.t -> Model.t * Cmd.t list

val unbind_connector : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val entity_approve_or_assign :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val configure_provider_key : Model.t -> Model.t * Cmd.t list

val account_login : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val poll_account_login : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val dismiss_errors : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val board_vote :
  now:Clock.Mono.t -> Model.t -> [ `Down | `Up ] -> Model.t * Cmd.t list

val ask_code_name : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val ask_code_question :
  Model.t ->
  [ `Definition | `Hover | `References | `Symbol_lookup ] ->
  Model.t * Cmd.t list

val ask_code_outline : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val probe_sandbox : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val refresh_browser_tabs : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val interrupt_turn : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val delete_selected : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val link_task_goal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val keeper_wake_or_online : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val keeper_stop_armed : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
