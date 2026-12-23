(** The narration that the table asks the host for, and what the model wrote.

    A request is a function of the table, so the worker lists the same body
    after a restart. A scene that the rules cannot play is refused with a
    reason, never repaired. *)

val tokens : string list
(** What the prompt leaves to the ruleset. *)

val request : Trpg_prompt.t -> fits:(Yojson.Safe.t -> bool) -> Trpg_state.t -> Yojson.Safe.t option
(** The request for the narration that the table waits for: a scene, or the
    epilogue once the end is decided. The oldest rounds are left out until it
    fits, and what fits not even so is returned as it is. [None] when the
    table waits for none. *)

type written =
  | Scene of { narration : string; situation : string; choices : Trpg_event.choice list }
  | Epilogue of { narration : string; epilogue : string }

val written : Trpg_state.t -> Yojson.Safe.t -> (written, string) result
(** What the model wrote, or why it cannot be what the table asked for. *)
