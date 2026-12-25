(** Arms of [Update_slash.execute], one function per
    {!Masc_tui_keymap.Slash.parsed} constructor, named after the constructor in
    lower case. Each function is the right-hand side of its arm as it was: it
    takes [~now] when the arm read it, the model, and what the constructor
    carries (one argument by position, the fields of an inline record by
    label), and returns the next model with the commands to run.

    Here: the commands for a Discord reply, draft attachments, playing a chat
    attachment or a local media file, paging a chat document preview, clearing
    the draft or filter, theme, language and a score block.

    The grouping follows the command names and is no rule about what a function
    does. The arms moved:

    [Discord_reply], [Attach], [Detach], [Paste_image], [Play], [Page],
    [Clear], [Theme], [Lang], [Score].

    [Update_slash.execute] reaches these arms only after
    [Rbac_policy.decide_slash_parsed] allowed the command. No function here
    repeats that check, so a caller other than [Update_slash.execute] would skip it.
    Checks made inside the helpers a function calls are untouched.

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core

val discord_reply : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val attach : now:Clock.Mono.t -> Model.t -> string -> Model.t * Cmd.t list

val detach :
  now:Clock.Mono.t -> Model.t -> [ `All | `Index of int | `Last ] ->
  Model.t * Cmd.t list

val paste_image : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val play : now:Clock.Mono.t -> Model.t -> string option -> Model.t * Cmd.t list

val page :
  now:Clock.Mono.t -> Model.t -> page:int -> target:string option ->
  Model.t * Cmd.t list

val clear : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val theme :
  now:Clock.Mono.t -> Model.t -> Theme.preset option -> Model.t * Cmd.t list

val lang :
  now:Clock.Mono.t -> Model.t -> Say.lang option -> Model.t * Cmd.t list

val score : now:Clock.Mono.t -> Model.t -> int -> Model.t * Cmd.t list
