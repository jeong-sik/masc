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

let numeric_keyword_json_name = function
  | Minimum -> "minimum"
  | Maximum -> "maximum"
  | Exclusive_minimum -> "exclusiveMinimum"
  | Exclusive_maximum -> "exclusiveMaximum"
;;

let count_keyword_json_name = function
  | Min_length -> "minLength"
  | Max_length -> "maxLength"
  | Min_items -> "minItems"
  | Max_items -> "maxItems"
;;

let numeric_keywords = [ Minimum; Maximum; Exclusive_minimum; Exclusive_maximum ]
let count_keywords = [ Min_length; Max_length; Min_items; Max_items ]

let bound_keyword_json_name = function
  | Numeric_bound keyword -> numeric_keyword_json_name keyword
  | Count_bound keyword -> count_keyword_json_name keyword
;;

let keywords =
  List.map (fun key -> Numeric_bound key) numeric_keywords
  @ List.map (fun key -> Count_bound key) count_keywords

let keyword_names = List.map bound_keyword_json_name keywords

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

type numeric_value =
  | Numeric_int of int
  | Numeric_float of float

let numeric_of_json : Yojson.Safe.t -> numeric_value option = function
  | `Int value -> Some (Numeric_int value)
  | `Float value when Float.is_finite value -> Some (Numeric_float value)
  | `Intlit literal ->
    (match int_of_string_opt literal with
     | Some value -> Some (Numeric_int value)
     | None -> None)
  | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ -> None
;;

let integer_magnitude_limit = Float.ldexp 1.0 (Sys.int_size - 1)

(* Compare one native integer with one finite float without first rounding
   the integer to IEEE-754. [float_of_int] loses units above 2^53, which can
   otherwise make [maximum=9007199254740992.0] accept the integer one above
   it. OCaml ints occupy [Sys.int_size - 1] value bits; the positive limit is
   not itself representable as an int, while the negative limit is [min_int]. *)
let compare_int_float integer floating =
  if floating >= integer_magnitude_limit
  then -1
  else if floating < -.integer_magnitude_limit
  then 1
  else
    let integral_part = int_of_float floating in
    let comparison = Int.compare integer integral_part in
    if comparison <> 0
    then comparison
    else Float.compare (Float.of_int integer) floating
;;

let numeric_compare left right =
  match left, right with
  | Numeric_int left, Numeric_int right -> Int.compare left right
  | Numeric_int left, Numeric_float right -> compare_int_float left right
  | Numeric_float left, Numeric_int right -> -(compare_int_float right left)
  | Numeric_float left, Numeric_float right -> Float.compare left right
;;

let numeric_to_string = function
  | Numeric_int value -> string_of_int value
  | Numeric_float value -> Printf.sprintf "%g" value
;;

let count_bound_of_json : Yojson.Safe.t -> int option = function
  | `Int value when value >= 0 -> Some value
  | `Float value
    when Float.is_integer value
         && value >= 0.0
         && value < integer_magnitude_limit -> Some (int_of_float value)
  | `Intlit literal ->
    (match int_of_string_opt literal with
     | Some value when value >= 0 -> Some value
     | Some _ | None -> None)
  | `Int _
  | `Float _
  | `Null
  | `Bool _
  | `String _
  | `Assoc _
  | `List _
  -> None
;;

let schema_value_to_diagnostic_string = function
  | `Float value when not (Float.is_finite value) ->
    (match classify_float value with
     | FP_nan -> "NaN"
     | FP_infinite when value > 0.0 -> "Infinity"
     | FP_infinite -> "-Infinity"
     | FP_normal | FP_subnormal | FP_zero -> Printf.sprintf "%g" value)
  | value -> Yojson.Safe.to_string value
;;

let malformed_bound ~path ~keyword ~declared =
  { path
  ; keyword
  ; message =
      Printf.sprintf
        "schema declares an unreadable %s for %s: %s"
        (bound_keyword_json_name keyword)
        path
        (schema_value_to_diagnostic_string declared)
  }
;;

(* Callers enforce JSON kinds. A numeric bound only applies to numbers. *)
let numeric_constraint_failure ~path ~keyword ~declared value =
  match numeric_of_json declared with
  | None -> Some (Malformed_bound (malformed_bound ~path ~keyword:(Numeric_bound keyword) ~declared))
  | Some bound ->
    let out_of_range message =
      Out_of_range { path; keyword = Numeric_bound keyword; declared; message }
    in
    (match numeric_of_json value with
     | None ->
       (match value with
        | `Float value when not (Float.is_finite value) ->
          Some (out_of_range (Printf.sprintf "%s must be a finite number" path))
        | `Intlit literal ->
          Some
            (out_of_range
               (Printf.sprintf
                  "%s integer literal %s is outside the native exact-comparison range"
                  path
                  literal))
        | `Int _ | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ ->
          None)
     | Some actual ->
       let comparison = numeric_compare actual bound in
       let violated =
         match keyword with
         | Minimum -> comparison < 0
         | Exclusive_minimum -> comparison <= 0
         | Maximum -> comparison > 0
         | Exclusive_maximum -> comparison >= 0
       in
       if not violated
       then None
       else (
         let actual_text = numeric_to_string actual in
         let bound_text = numeric_to_string bound in
         Some
           (out_of_range
              (match keyword with
               | Minimum ->
                 Printf.sprintf
                   "%s %s is below minimum %s"
                   path
                   actual_text
                   bound_text
               | Exclusive_minimum ->
                 Printf.sprintf
                   "%s %s is not greater than exclusiveMinimum %s"
                   path
                   actual_text
                   bound_text
               | Maximum ->
                 Printf.sprintf
                   "%s %s exceeds maximum %s"
                   path
                   actual_text
                   bound_text
               | Exclusive_maximum ->
                 Printf.sprintf
                   "%s %s is not less than exclusiveMaximum %s"
                   path
                   actual_text
                   bound_text))))
;;

let count_constraint_failure ~path ~keyword ~declared value =
  let measured =
    match keyword, value with
    | (Min_length | Max_length), `String text -> Some (String_util.utf8_length text)
    | (Min_items | Max_items), `List items -> Some (List.length items)
    | (Min_length | Max_length | Min_items | Max_items), _ -> None
  in
  match measured with
  | None -> None
  | Some actual ->
    (match count_bound_of_json declared with
     | None -> Some (Malformed_bound (malformed_bound ~path ~keyword:(Count_bound keyword) ~declared))
     | Some bound ->
       let violated =
         match keyword with
         | Min_length | Min_items -> actual < bound
         | Max_length | Max_items -> actual > bound
       in
       if not violated
       then None
       else
         Some
           (Out_of_range
              { path
              ; keyword = Count_bound keyword
              ; declared
              ; message =
              (match keyword with
               | Min_length ->
                 Printf.sprintf
                   "%s has %d character(s), below minLength %d"
                   path
                   actual
                   bound
               | Max_length ->
                 Printf.sprintf
                   "%s has %d character(s), above maxLength %d"
                   path
                   actual
                   bound
               | Min_items ->
                 Printf.sprintf
                   "%s has %d item(s), below minItems %d"
                   path
                   actual
                   bound
               | Max_items ->
                 Printf.sprintf
                   "%s has %d item(s), above maxItems %d"
                   path
                   actual
                   bound)
              }))
;;

let child_property_path parent name =
  if String.equal parent "" then name else parent ^ "." ^ name
;;

let first_declared fields check =
  let rec loop = function
    | [] -> None
    | keyword :: rest ->
      match List.assoc_opt (bound_keyword_json_name keyword) fields with
      | None -> loop rest
      | Some declared ->
        match check keyword declared with
        | Some _ as issue -> issue
        | None -> loop rest
  in
  loop keywords
;;

let readable keyword declared =
  match keyword with
  | Numeric_bound _ -> Option.is_some (numeric_of_json declared)
  | Count_bound _ -> Option.is_some (count_bound_of_json declared)
;;

let malformed_declaration ~path fields =
  first_declared fields (fun keyword declared ->
    if readable keyword declared then None
    else Some (malformed_bound ~path ~keyword ~declared))
;;

let node_failure ~path fields value =
  first_declared fields (fun keyword declared ->
    match keyword with
    | Numeric_bound keyword -> numeric_constraint_failure ~path ~keyword ~declared value
    | Count_bound keyword -> count_constraint_failure ~path ~keyword ~declared value)
;;

(* Check declarations independently of supplied values. Preserve traversal
   order and stop as soon as the diagnostic to return is known. *)
let rec first_malformed ~path = function
  | `Assoc fields ->
    (match malformed_declaration ~path fields with
     | Some _ as bad -> bad
     | None ->
       let property =
         match List.assoc_opt "properties" fields with
         | Some (`Assoc schemas) ->
           List.find_map (fun (key, schema) ->
             first_malformed ~path:(child_property_path path key) schema) schemas
         | Some _ | None -> None
       in
       match property with
       | Some _ -> property
       | None ->
         match List.assoc_opt "items" fields with
         | Some (`Assoc _ as schema) -> first_malformed ~path:(path ^ "[]") schema
         | Some _ | None -> None)
  | _ -> None
;;

let rec first_value_failure ~path schema value =
  match schema with
  | `Assoc fields ->
    (match node_failure ~path fields value with
     | Some _ as failure -> failure
     | None ->
       match value with
       | `Assoc supplied ->
         (match List.assoc_opt "properties" fields with
          | Some (`Assoc schemas) ->
            List.find_map (fun (key, child) ->
              match List.assoc_opt key supplied with
              | None -> None
              | Some value -> first_value_failure ~path:(child_property_path path key) child value)
              schemas
          | Some _ | None -> None)
       | `List values ->
         (match List.assoc_opt "items" fields with
          | Some (`Assoc _ as child) ->
            let rec loop i = function
              | [] -> None
              | item :: items ->
                match first_value_failure ~path:(Printf.sprintf "%s[%d]" path i) child item with
                | None -> loop (i + 1) items
                | Some _ as failure -> failure
            in
            loop 0 values
          | Some _ | None -> None)
       | _ -> None)
  | _ -> None
;;

let bounds_comparable ~schema value =
  let rec supports schema value =
    match schema with
    | `Assoc fields ->
      let allowed name check =
        match List.assoc_opt name fields with
        | None -> true
        | Some declared -> check declared in
      List.for_all (fun keyword ->
        allowed (bound_keyword_json_name keyword) (fun declared ->
          readable keyword declared &&
          match keyword, value with
          | Numeric_bound _, (`Intlit _ | `Float _) -> Option.is_some (numeric_of_json value)
          | Numeric_bound _, _ | Count_bound _, _ -> true)) keywords
      && allowed "oneOf" (function
           | `List branches -> List.for_all (fun branch -> supports branch value) branches
           | _ -> false)
      && allowed "properties" (function
           | `Assoc props -> List.for_all (fun (k,child) ->
               supports child (Option.value (Json_util.assoc_member_opt k value) ~default:`Null)) props
           | _ -> false)
      && allowed "items" (fun items -> match value with
           | `List (_ :: _ as values) -> List.for_all (supports items) values
           | _ -> supports items `Null)
    | _ -> true
  in
  supports schema value
;;

(** First declared-constraint failure for [args], or [None]. A malformed
    bound is reported ahead of an out-of-range argument: masc's own schema
    defect must not be blamed on the caller. *)
let schema_constraint_failure schema args =
  match first_malformed ~path:"" schema with
  | Some malformed -> Some (Malformed_bound malformed)
  | None -> first_value_failure ~path:"" schema args
;;

(** Every constraint declaration [first_value_failure] can reach, as
    ["<field path>:<keyword>"]. Compared in tests against a raw scan of the
    whole schema so a declaration placed where the walker does not descend
    (a [oneOf] branch, a tuple-form [items]) is caught instead of silently
    unenforced. *)
let rec constraint_declaration_paths_at ~path schema =
  match schema with
  | `Assoc schema_fields ->
    let declared_here =
      List.filter_map
        (fun keyword_name ->
           if List.mem_assoc keyword_name schema_fields
           then Some (Printf.sprintf "%s:%s" path keyword_name)
           else None)
        keyword_names
    in
    let nested_properties =
      match List.assoc_opt "properties" schema_fields with
      | Some (`Assoc property_schemas) ->
        List.concat_map
          (fun (property_name, property_schema) ->
             constraint_declaration_paths_at
               ~path:(child_property_path path property_name)
               property_schema)
          property_schemas
      | _ -> []
    in
    let nested_items =
      match List.assoc_opt "items" schema_fields with
      | Some (`Assoc _ as item_schema) ->
        constraint_declaration_paths_at ~path:(path ^ "[]") item_schema
      | _ -> []
    in
    declared_here @ nested_properties @ nested_items
  | _ -> []
;;

let constraint_declaration_paths schema =
  constraint_declaration_paths_at ~path:"" schema
;;
