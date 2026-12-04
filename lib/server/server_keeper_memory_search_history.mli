(** Turn addresses explicitly recorded by successful [keeper_memory_search]
    calls. The private query and tool payload stay in the decision log. *)
type t

val read : config:Workspace.config -> keeper:string -> t
(** Reads the tail of this Keeper's active decision log once. Rotation,
    delivery to an unrecorded turn, and other retrieval tools limit coverage. *)

val turns_json : t -> memory_id:string -> Yojson.Safe.t
(** One row per observed turn, latest search first. [count] counts search
    records returning this ordinary ID, including repeated searches in one turn. *)

val coverage_json : t -> Yojson.Safe.t
(** Source, scope and completeness of the read. An unavailable or partial
    history cannot establish a zero retrieval count. *)
