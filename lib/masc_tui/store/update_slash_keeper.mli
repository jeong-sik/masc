(** Arms of [Update_actions.execute_slash], one function per
    {!Masc_tui_keymap.Slash.parsed} constructor, named after the constructor in
    lower case. Each function is the right-hand side of its arm as it was: it
    takes [~now] when the arm read it, the model, and what the constructor
    carries (one argument by position, the fields of an inline record by
    label), and returns the next model with the commands to run.

    Here: the commands for Keeper control, gates, tool execution, Skill
    packages, prompt overrides and runtime parameters, and prompt presets.

    The grouping follows the command names and is no rule about what a function
    does. The arms moved:

    [Ctl], [Gate], [Exec], [Skill], [Prompt], [Preset].

    [execute_slash] reaches these arms only after
    [Rbac_policy.decide_slash_parsed] allowed the command. No function here
    repeats that check, so a caller other than [execute_slash] would skip it.
    Checks made inside the helpers a function calls are untouched.

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core
open Masc_tui_keymap

val ctl :
  now:Clock.Mono.t -> Model.t -> action:Slash.keeper_ctl_action ->
  target:string option -> Model.t * Cmd.t list

val gate :
  now:Clock.Mono.t -> Model.t -> Slash.gate_action -> Model.t * Cmd.t list

val exec :
  now:Clock.Mono.t -> Model.t -> tool_name:string -> args_json:string option ->
  Model.t * Cmd.t list

val skill :
  now:Clock.Mono.t -> Model.t -> Slash.skill_action -> Model.t * Cmd.t list

val prompt :
  now:Clock.Mono.t -> Model.t -> Slash.prompt_action -> Model.t * Cmd.t list

val preset :
  now:Clock.Mono.t -> Model.t -> Slash.preset_action -> Model.t * Cmd.t list
