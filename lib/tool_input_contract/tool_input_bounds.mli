(** JSON Schema bounds shared by host tools and Lane Add-ons. Host argument
    contracts retain the native integer limit. Consumer-only shape checks
    also compare larger JSON integers exactly, including retained answers. *)

type numeric_keyword =
  | Minimum
  | Maximum
  | Exclusive_minimum
  | Exclusive_maximum

type count_keyword =
  | Min_length
  | Max_length
  | Min_items
  | Max_items

type bound_keyword =
  | Numeric_bound of numeric_keyword
  | Count_bound of count_keyword

type malformed =
  { path : string
  ; keyword : bound_keyword
  ; message : string
  }

(** Distinguish a caller's value from an unreadable schema declaration. *)
type constraint_failure =
  | Out_of_range of
      { path : string
      ; keyword : bound_keyword
      ; declared : Yojson.Safe.t
      ; message : string
      }
  | Malformed_bound of malformed

val bound_keyword_json_name : bound_keyword -> string
val keyword_names : string list

val malformed_declaration :
  path:string -> (string * Yojson.Safe.t) list -> malformed option
(** First unreadable bound declared at this node, even on an absent field. *)

val consumer_node_failure :
  path:string -> (string * Yojson.Safe.t) list -> Yojson.Safe.t ->
  constraint_failure option
(** Check consumer bounds at this node only. Callers own structural
    recursion and alternatives. Host inputs use {!schema_constraint_failure}. *)

val schema_constraint_failure :
  Yojson.Safe.t -> Yojson.Safe.t -> constraint_failure option
(** Walk host [properties] and [items]. Declaration errors precede value
    errors, including in optional fields and arrays with no elements. *)

val with_native_integers :
  path:string -> Yojson.Safe.t -> Yojson.Safe.t ->
  (Yojson.Safe.t, constraint_failure) result
(** The value with every whole number written as [`Int] where the schema's
    [properties] and [items] declare an integer. [number] fields, undeclared
    fields and the order of members stay as they are. A whole number that an
    OCaml [int] cannot hold is out of range. *)

val bounds_comparable : schema:Yojson.Safe.t -> Yojson.Safe.t -> bool
(** Whether a foreign value and bounds fit the host comparison domain. *)

val constraint_declaration_paths : Yojson.Safe.t -> string list
(** Bound paths for the host schema inventory. *)
