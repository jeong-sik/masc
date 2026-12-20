(** Dispatch and registration read the same policy fields. A missing
    declaration grants no capability. *)

type kind = Tool_catalog.execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent

val to_string : kind -> string
val of_string : string -> kind option
val all_kinds : kind list

(** Ordered Set of capability kinds. *)
module Set : Stdlib.Set.S with type elt = kind

(** [has kind tool_name] returns [true] only when [Tool_catalog.metadata]
    explicitly grants [kind] for [tool_name]. Read-only metadata never implies
    idempotency. *)
val has : kind -> string -> bool

val allows : Tool_catalog.metadata -> kind -> bool
(** Check a previously selected declaration. *)

(** [granted tool_name] returns every capability kind currently granted
    to [tool_name] by catalog metadata. *)
val granted : string -> Set.t

(** [check ~required ~granted] returns [Ok ()] when [granted ⊇ required],
    [Error missing] (the difference set) otherwise. *)
val check : required:Set.t -> granted:Set.t -> (unit, Set.t) Stdlib.Result.t
