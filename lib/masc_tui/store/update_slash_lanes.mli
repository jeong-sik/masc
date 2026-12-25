(** Arms of [Update_slash.execute], one function per
    {!Masc_tui_keymap.Slash.parsed} constructor, named after the constructor in
    lower case. Each function is the right-hand side of its arm as it was: it
    takes [~now] when the arm read it, the model, and what the constructor
    carries (one argument by position, the fields of an inline record by
    label), and returns the next model with the commands to run.

    Here: the commands for Lane Add-ons and the browser lane.

    The grouping follows the command names and is no rule about what a function
    does. The arms moved:

    [Addon], [Browser].

    [Update_slash.execute] reaches these arms only after
    [Rbac_policy.decide_slash_parsed] allowed the command. No function here
    repeats that check, so a caller other than [Update_slash.execute] would skip it.
    Checks made inside the helpers a function calls are untouched.

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core
open Masc_tui_keymap

val addon :
  now:Clock.Mono.t -> Model.t -> Slash.addon_action -> Model.t * Cmd.t list

val browser :
  now:Clock.Mono.t -> Model.t -> Slash.browser_action -> Model.t * Cmd.t list
