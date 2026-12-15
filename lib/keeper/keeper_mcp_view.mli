(** A description of the already recorded text for one attached tool call.
    No result bytes, argument values or remote metadata objects are retained
    in this index. Only shared content has a span. *)
type schema_check = Undeclared | Validated | Unchecked
type kind = Text | Resource | Resource_link | Structured | Media | Omitted
type t

val compose :
  schema_check:schema_check -> contract:Mcp_output_contract.t ->
  (kind * string) list -> string * t
(** Join projected text exactly once and describe the UTF-8 byte boundaries. *)

val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> t option

val for_result : recorded:string -> redacted:string -> t -> t option
(** Never apply the index to another execution's text or to an artifact
    marker. A redacted single-block result retains its kind. When redaction
    shifts internal boundaries, discard the spans. *)

val has_declaration : t -> bool
val mime : string
(** The retention-only copy for an approved replay that has no execution row. *)
