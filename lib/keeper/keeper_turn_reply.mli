(** What the finished run of a turn said.

    Two readers ask for these words and get different answers. The person who
    asked gets {!t.text} as it is. The next turn reads only {!replayed}: words
    said where the operation goes on, or after a tool already delivered the
    answer, stay out of the conversation. Emptying the text answered both at
    once and hid real replies from the person (masc #32727, #32660). *)

type t = private
  { text : string
      (** With its own whitespace. Empty when it was blank, and at a stop where
          the operation goes on. *)
  ; outcome : Keeper_turn_outcome.t
  ; effect_receipt : Keeper_tool_execution.terminal_effect_receipt option
      (** What a terminal tool delivered. *)
  }

val of_run :
  text:string ->
  stop_reason:Runtime_agent.stop_reason ->
  Keeper_tools_agent_core.terminal_effect_state ->
  (t, Agent_core.Error.t) result
(** A terminal tool that failed is the turn's error: it may have acted, so no
    stop reason turns it into a success. *)

val withheld : t -> bool
(** The next turn does not read these words. Who started the turn is no reason
    for it: a turn nobody asked for keeps its conclusion. Leaving that out made
    a Keeper say again what it had said ten turns before. *)

val replayed : t -> string option
(** The words the next turn reads as the assistant's last message. *)

val count_withheld : keeper_name:string -> t -> unit
(** Counts a withheld reply under its reason. *)
