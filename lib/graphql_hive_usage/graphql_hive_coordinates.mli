(** The schema coordinates an operation reaches, as Hive's usage report
    lists them (RFC the-registry-knows-who-reads-each-field §3.4).

    The result is the set [collectSchemaCoordinates] of [@graphql-hive/core]
    0.24.0 returns when its usage collector calls it with [processVariables]
    off and the request's raw variables
    ([esm/client/collect-schema-coordinates.js:3-239],
    [esm/client/usage.js:388-406]):

    - [Type.field] for every selected field, [__typename] included. A field
      whose type is an enum adds every value of that enum, [Enum.VALUE].
    - [Type.field.argument] for every argument, and [Type.field.argument!]
      when its value is not [null] and not an unset variable.
    - For an input value written in the document: [Input.field] for each
      object field (with [!] as for arguments) and [Enum.VALUE] for each enum
      literal. A scalar, [null] or variable in an input position adds the
      whole named type: a scalar adds [Scalar]; an enum adds every value; an
      input object adds every field, and the types under them in turn.
    - Every variable definition adds the whole type of the variable. Its
      default value counts as a value written in the document.
    - Directive arguments add nothing.

    Every definition in the document counts, not only the executed
    operation. *)

type type_ref =
  | Named of string
  | List of type_ref
  | Non_null of type_ref

type input_value = {
  input_name : string;
  input_type : type_ref;
}

type field = {
  field_name : string;
  arguments : input_value list;
  field_type : type_ref;
}

type named_type =
  | Scalar
  | Enum of string list
  | Input_object of input_value list
  | Object of field list
  | Interface of field list
  | Union

type schema

val schema :
  query:string option ->
  mutation:string option ->
  subscription:string option ->
  (string * named_type) list ->
  schema
(** Root operation type names and the named types. A later binding of a name
    replaces an earlier one. *)

type variables

val variables : (string * Yojson.Safe.t) list -> variables
(** The request's raw variables, before coercion. A variable is set when its
    value is not [null]; [false], [0] and [""] set it. When a name repeats,
    the last binding counts, as with [JSON.parse].

    Only names the request binds are set. Here masc differs from the
    reference, which reads [variables[name]]
    ([esm/client/collect-schema-coordinates.js:32]) and so also finds
    [Object.prototype] members: there an unbound [$constructor], [$toString]
    or [$__proto__] counts as set. *)

val set_names : variables -> string list
(** The names of the set variables, sorted. *)

type error =
  | No_parent_type of string
      (** A field is selected where the enclosing type is not an object,
          interface or union, or the operation's root type is missing. *)
  | Unknown_field of { parent : string; field : string }
  | Unknown_argument of { parent : string; field : string; argument : string }
  | Unknown_type of string  (** The schema has no type of this name. *)
  | Not_an_input_type of string
      (** A variable, or an input position, names a type that is not a
          scalar, enum or input object. *)
  | Not_an_input_object of { position : type_ref; field : string }
      (** An object literal sits where the type has no such input field: an
          enum, a non-null custom scalar, or an input object without the
          field. A nullable custom scalar takes object literals whole. *)

val error_to_string : error -> string

val collect : schema -> variables -> Graphql_parser.document -> (string list, error) result
(** The coordinates, sorted, each once. [Error] comes at the places where
    Hive's collector throws. Each needs an unknown name, a field under a leaf
    type, or an object literal where no input object is. A document masc
    validated against the same schema reaches none of them while that schema
    has no custom scalar, and masc's has none: validation lets an object
    literal stand for a custom scalar, and a non-null one answers
    [Not_an_input_object].

    Introspection types come from [schema] like any other. masc's server
    (graphql 0.14) reports none, so [Graphql_schema_meta.coordinate_schema]
    gives its built-in ones, where [__DirectiveLocation] has the 8 executable
    locations. A graphql-js server has 19, so a field of that type yields
    fewer [__DirectiveLocation.*] coordinates here than Hive's collector
    would. The published SDL holds no [__*] type, so no schema check reads
    these coordinates. *)
