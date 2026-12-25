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

val redact :
  recorded:string -> t option -> string * t option
(** Apply the same redaction to each typed JSON value and to the combined
    result. Recompute byte ranges only from the resulting shared text. *)

val text_nesting : string -> int option
(** JSON bracket depth, or [None] for a slash outside strings. *)

val failure_warning : string
val warn : string -> string
val failure_mask : content:string -> t -> t
(** Keep the assistant's error intact, binding an observation-only mask to
    the exact error bytes including the host warning. *)

val stored : marker:string -> t -> t
(** Bind to a host-generated artifact marker and discard all old ranges. *)

val summary : recorded:string -> t option -> t
(** An empty public layout of the recorded text keeps a recorded response
    distinct from a legacy projection even if no display spans fit the page. *)
val mask_only : t -> bool
val has_shared_output : t -> bool
val observed_text : recorded:string -> t option -> string
(** Apply an invocation mask if supplied, leaving unrelated inputs unchanged. *)

val structured_prefix : string
val resource_reference_prefix : string -> string
(** The start of the line that describes a resource block, naming where the
    block came from. An attached service's answer is [MCP]'s. *)

val reference_prefix : string
(** {!resource_reference_prefix} for [MCP]: what the view reads the resource
    line of an attached service's answer by. *)
val has_declaration : t -> bool
val mime : string
(** The retention-only copy for an approved replay that has no execution row. *)
