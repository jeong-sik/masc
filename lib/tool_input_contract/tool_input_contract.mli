(** Tool_input_validation — Pre-dispatch validation of one tool argument object.

    Property [type], [enum], [const] and [required], including nested objects
    and array items, are checked by
    [Agent_core.Tool_input_validation.validate] against the tool's full input
    schema, the same check Agent-Core runs before any tool handler. MASC adds the
    checks Agent-Core does not make: undeclared fields under
    [additionalProperties: false], [oneOf] branch selection, declared
    range/length bounds, and arguments that did not arrive. Underscore-prefixed
    protocol markers are stripped before a host tool's arguments are
    validated. *)

type numeric_keyword = Tool_input_bounds.numeric_keyword =
  | Minimum
  | Maximum
  | Exclusive_minimum
  | Exclusive_maximum

type count_keyword = Tool_input_bounds.count_keyword =
  | Min_length
  | Max_length
  | Min_items
  | Max_items

(** A declared range or length bound. *)
type bound_keyword = Tool_input_bounds.bound_keyword =
  | Numeric_bound of numeric_keyword
  | Count_bound of count_keyword

val bounds_comparable : schema:Yojson.Safe.t -> Yojson.Safe.t -> bool
(** Can this host compare the bounds in a foreign schema to the supplied
    canonical JSON value? This says nothing about whether the bounds hold.
    Local argument acceptance remains the responsibility of [check_arguments]. *)

val bound_keyword_json_name : bound_keyword -> string
(** The JSON Schema keyword for the declared bound. *)

(** The rule an argument object broke. Constructors for schema defects
    ([Schema_*]) are masc's fault, not the caller's.

    [Field_errors] paths are JSON Pointers ([/query]); range paths are dotted
    property paths ([query], [items[0]]). *)
type violation =
  | Schema_declares_required_without_properties
  | Schema_unusable of { detail : string }
      (** Agent-Core refused the input schema itself. *)
  | Schema_bound_malformed of
      { path : string
      ; keyword : bound_keyword
      }
  | Arguments_for_fieldless_schema
  | Retired_transition_alias of { fields : string list }
  | Arguments_did_not_arrive
      (** An empty object for a schema that cannot accept one. *)
  | Unsupported_fields of { fields : string list }
  | No_one_of_branch_matches
  | Several_one_of_branches_match
  | Field_errors of Agent_core.Tool_input_validation.field_error list
      (** Property [type], [enum], [const] or [required], at any depth. *)
  | Argument_out_of_range of
      { path : string
      ; keyword : bound_keyword
      ; declared : Yojson.Safe.t
      }
  | Validation_raised of { exception_text : string }

(** [message] is the rendering shown to the caller; branch on [violation]. *)
type rejection =
  { tool_name : string
  ; schema : Yojson.Safe.t
  ; violation : violation
  ; message : string
  }

(** Render a rejection at the pre-execution boundary. [start_time]
    begins the validation whose cost this result reports. *)
val rejection_result : start_time:Tool_timing.started -> rejection -> Tool_result.result

val schema_unusable_message : name:string -> string -> string
(** Render an unusable schema at either a tool or nested property boundary. *)

type schema_shape =
  { properties : string list
  ; required : string list
  ; one_of_required : string list list
  ; errors : string list
  }

val required_names : Yojson.Safe.t -> string list
(** Top-level [required] array as a string list (empty when missing). *)

val schema_properties : Yojson.Safe.t -> (string * Yojson.Safe.t) list
(** Top-level [properties] table as an assoc list (empty when missing). *)

val schema_shape : Yojson.Safe.t -> schema_shape
(** Validated JSON-schema shape projection used by dispatch diagnostics and
    descriptor discovery. Unexpected [properties], [required], or [oneOf]
    shapes are reported in [errors] instead of silently flattening to [[]]. *)

val schema_shape_json : Yojson.Safe.t -> Yojson.Safe.t
(** JSON form of {!schema_shape}. Omits [one_of_required] and [schema_errors]
    when empty. *)

val constraint_declaration_paths : Yojson.Safe.t -> string list
(** Every declared range/length constraint that pre-dispatch validation can
    reach, as ["<field path>:<keyword>"] — [minimum], [maximum],
    [exclusiveMinimum], [exclusiveMaximum], [minLength], [maxLength],
    [minItems], [maxItems].

    Enforcement descends through [properties] and object-form [items] only.
    A declaration placed anywhere else (a [oneOf] branch, a tuple-form
    [items]) would never be enforced, so tests compare this list against a
    raw scan of the whole schema. *)

type accepted = Accepted_empty_schema | Accepted_valid | Accepted_normalized | Accepted_external_subset
val accepted_reason : accepted -> string
val violation_reason : violation -> string
type argument_contract = Host_tool | Declared_schema | External_export
(** Host tools own protocol markers and fieldless-call restrictions: a host
    call drops underscore-prefixed keys, and [masc_transition] refuses its
    retired [to] and [note] aliases. The handlers of host tools read an integer
    as [`Int], so a declared integer leaves the check in that form: [5.0]
    becomes [5], and a whole number an OCaml [int] cannot hold is out of range.
    A declared schema (a Lane package's action, binding or output) keeps every
    other host check and none of those three rules: an underscore-prefixed
    member it declares is its own, a tool name it shares with a host tool
    brings no host alias, and its package reads its own numbers. External
    exports own every declared argument name and their open-object schema. *)
val check_arguments : contract:argument_contract ->
  schema:Yojson.Safe.t -> name:string -> args:Yojson.Safe.t ->
  ((Yojson.Safe.t * accepted), rejection) result
(** Pure schema contract. The caller owns telemetry and effects.
    External exports preserve their input and use conservative shared checks:
    property/item required/type/enum/const, top-level closed properties without
    patternProperties, and
    declared property/item bounds. General schema applicators/references and
    other keywords remain worker-owned; [Accepted_external_subset] explicitly
    does not certify full JSON Schema conformance. *)
