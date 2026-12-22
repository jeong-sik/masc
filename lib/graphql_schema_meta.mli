(** Introspection-driven GraphQL schema index, canonical SDL printer, and
    GraphQL October 2021 (§5 document validation & §6.1.2 variable coercion).

    Built purely from a schema's own [__schema] introspection response so the
    printed SDL, upfront document validation, and runtime variable coercion
    cannot drift from the executable resolvers. *)

val max_query_depth : int
(** Maximum allowed field nesting depth ([16]). Inline fragments and
    fragment spreads are transparent and do not count toward it. *)

val max_selection_visits : int
(** Maximum field selection visits per document validation pass ([2048]).
    Inline fragments and fragment spreads are transparent and do not count;
    DAG fragment-spread expansion is bounded because every expanded leaf is
    a counted field. *)

val max_merge_visits : int
(** Maximum visits of the field merge check (§5.3.2) per operation (four times
    {!max_selection_visits}). The check does not collect a selection set it
    already collected, and does not walk below a pair of fields it already
    compared. Each pair of fields that share a response key is still charged
    one visit every time it is asked for, leaf or not, so a document that
    repeats one response key [n] times pays [n] * ([n] - 1) / 2 visits for it,
    and one that repeats it in many distinct fragments meets this limit. *)

type t
(** Immutable indexed schema metadata (including built-in scalars and
    introspection meta-types [__Schema], [__Type], [__Field], [__InputValue],
    [__EnumValue], [__Directive], [__DirectiveLocation], [__TypeKind]). *)

val introspection_query : string
(** Canonical [__schema] introspection query compatible with [graphql 0.14.0]
    (capturing root operation types, fields, arguments, default values,
    interfaces, possible types, enum values, input fields, and 7 levels of
    [ofType] wrapping). *)

val of_introspection_response : Yojson.Basic.t -> t
(** Index a [__schema] introspection JSON response.
    @raise Invalid_argument if the response violates GraphQL introspection
    structure (e.g. a [NON_NULL] or [LIST] wrapper missing [ofType]). *)

val coordinate_schema : t -> Graphql_hive_coordinates.schema
(** The same types as {!Graphql_hive_coordinates.collect} reads them, for the
    Hive usage report (RFC the-registry-knows-who-reads-each-field §3.4).
    Build it once per schema. *)

val sdl : t -> string
(** Render canonical GraphQL SDL for all user-defined types (excluding [__*]
    introspection meta-types and built-in scalars [Boolean], [Float], [ID],
    [Int], [String]). *)

val validate_document :
  t ->
  ?allow_mutations:bool ->
  ?operation_name:string ->
  Graphql_parser.document ->
  (Graphql_parser.operation, string) result
(** Validate a parsed GraphQL document against GraphQL October 2021 §5 rules
    and return the selected executable operation:
    - §5.1.1.1 unique operation names
    - §5.1.2.1 lone anonymous operation
    - §5.2.1 root operation type lookup and GET mutation gate
    - §5.3.1 field selections, leaf vs. composite selection sets, and full
      introspection meta-type ([__schema], [__type], [__typename]) validation
      within {!max_query_depth} and {!max_selection_visits}
    - §5.3.2 field selection merging ([FieldsInSetCanMerge] & [SameResponseShape])
    - §5.4.1–§5.4.2.1 known, unique, and required non-null arguments
    - §5.5.1.1–§5.5.1.4 & §5.5.2.2 fragment uniqueness, composite type
      conditions, acyclicity, and reachability (fragments must be used)
    - §5.6 strict AST literal typing (including 32-bit signed [Int], finite
      [Float], bare enum tokens only, and input-object field checks)
    - §5.7.1–§5.7.3 known, location-valid, and unique directives
    - §5.8.1–§5.8.5 variable uniqueness, input-type check, default value
      validation, definedness across transitive fragments, usage check, and
      [IsVariableUsageAllowed] type compatibility. *)

val validate_variables :
  t ->
  Graphql_parser.operation ->
  (string * Yojson.Safe.t) list ->
  ((string * Graphql_parser.const_value) list, string) result
(** Coerce and validate runtime JSON variables for [operation] according to
    GraphQL October 2021 §6.1.2 ([CoerceVariableValues]). Ignores undeclared
    extra keys, rejects duplicate keys, applies non-null variable defaults only
    when a variable is omitted (never when explicitly [null]), validates
    signed 32-bit [Int] bounds, finite [Float]s, enum strings (returning
    [`Enum _]), lists (including single-element coercion), and input objects
    recursively. *)
