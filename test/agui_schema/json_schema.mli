(** A JSON Schema 2020-12 validator for the keywords the pinned AG-UI 1.0
    schema uses (apps/fixtures/agui-1.0, RFC-agui-1-0-conformance D1).

    {!compile} refuses every keyword outside that set instead of ignoring it.
    A schema update that needs a new keyword therefore fails to compile; it
    cannot pass frames the validator never checked.

    Supported: [$schema] (2020-12 only), [$id] and [$defs] at the root,
    [$ref] to ["#/$defs/<name>"], [type], [const], [enum], [minimum],
    [maximum], [minItems], [pattern] (the subset {!Ecma_pattern} accepts),
    [required], [properties], [additionalProperties],
    [unevaluatedProperties], [items], [allOf], [oneOf] and [not], plus the
    annotation-only keywords. A [$ref] cycle that never moves into the
    instance (through [allOf], [oneOf], [not] or [$ref] alone) is refused,
    because validating it would never end.

    Annotations follow the specification: a subschema reached through
    [$ref], [allOf] or [oneOf] adds the member names it evaluated only when
    it validates. A member that a failing [allOf] branch declared is
    therefore unevaluated, and [unevaluatedProperties] reports it too. *)

type json_type = Null | Boolean | Object | Array | Number | String | Integer

type compile_error = { at : string; problem : problem }
(** [at] is the schema location as an RFC 6901 pointer. *)

and problem =
  | Not_a_schema
  | Missing_dialect
  | Unsupported_keyword of string
  | Unsupported_dialect of string
  | Bad_keyword_value of string
  | Unsupported_ref of string
  | Unknown_def of string
  | Ref_cycle of string list  (** The [$defs] names around the cycle. *)
  | Bad_pattern of { source : string; reason : string }

val compile_error_to_string : compile_error -> string

type t

val compile : Json_value.t -> (t, compile_error) result

type def
(** A definition under the root's [$defs]. *)

val find_def : t -> string -> def option

type violation = { at : string; kind : kind }
(** [at] is the instance location as an RFC 6901 pointer. *)

and kind =
  | Type_mismatch of json_type list
  | Const_mismatch
  | Enum_mismatch
  | Below_minimum of Json_value.number
  | Above_maximum of Json_value.number
  | Too_few_items of int
  | Pattern_mismatch of string
  | Missing_required of string
  | Additional_properties of string list
      (** Members outside [properties] that the [additionalProperties]
          subschema rejected, in instance order. *)
  | Unevaluated_properties of string list
      (** Unevaluated members the [unevaluatedProperties] subschema
          rejected, in instance order. *)
  | One_of_mismatch of int  (** How many [oneOf] branches validated. *)
  | Not_matched
  | False_schema

val validate : t -> Json_value.t -> violation list
(** Every violation against the root schema, [allOf] and [$ref] branches
    included. A failing [oneOf] reports one {!One_of_mismatch}, not the
    errors of each branch. *)

val validate_def : def -> Json_value.t -> violation list
(** As {!validate}, against the definition, with its [$ref]s resolved in
    the schema {!find_def} found it in. *)

val type_name : json_type -> string

val kind_keyword : kind -> string
(** The JSON Schema keyword that produced the violation. *)
