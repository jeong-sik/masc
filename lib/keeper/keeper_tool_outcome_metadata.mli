(** The keeper's reading of a tool's {!Tool_outcome_declaration}: the
    declaration a handler put in its result metadata, carried to the hooks as
    the agent-core tool output's [_meta], mapped onto {!Keeper_tool_outcome.t}.
    The hooks keep the output content opaque; the declaration travels beside
    it, typed, and a tool that declared nothing is read as [None] rather than
    guessed from its bytes. *)

val declared : Yojson.Safe.t option -> Keeper_tool_outcome.t option

val execution_evidence_metadata : (string * Yojson.Safe.t) list -> Yojson.Safe.t
(** Pack the producer's execution facts and diagnostics outside model text. *)

val execution_evidence_of_metadata : Yojson.Safe.t option -> Yojson.Safe.t option
(** Read the producer's execution object, including Gate-wrapped results.
    Missing or ambiguous evidence gives [None]. *)
