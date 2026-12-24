(** The request for the picture of a scene. Every picture is read by the
    package's [schemas/draw.json], so the request carries no schema. *)

val tokens : string list
val filled : Trpg_prompt.t -> string
(** The prompt with the grid and the limits of {!Trpg_picture}. *)

val request : string -> Trpg_state.t -> Trpg_state.drawing Trpg_scene_laws.asked -> Yojson.Safe.t option
(** The request with this filled prompt. [None] when the table told nothing in
    that round. *)
