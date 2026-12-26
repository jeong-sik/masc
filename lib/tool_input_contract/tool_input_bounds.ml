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

type domain = Host_argument | Consumer_shape

type numeric_value =
  | Numeric_int of Z.t
  | Numeric_float of float

let integer_literal domain literal =
  match int_of_string_opt literal, domain with
  | Some n, _ -> Some (Z.of_int n)
  | None, Host_argument -> None
  | None, Consumer_shape ->
    (try Some (Z.of_string_base 10 literal) with Invalid_argument _ -> None)
;;

let numeric_of_json domain : Yojson.Safe.t -> numeric_value option = function
  | `Int value -> Some (Numeric_int (Z.of_int value))
  | `Float value when Float.is_finite value -> Some (Numeric_float value)
  | `Intlit literal -> Option.map (fun n -> Numeric_int n) (integer_literal domain literal)
  | `Float _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ -> None
;;

(* Compare against the exact integral part of the finite float. Only when
   it equals the integer can the fractional part decide the result. *)
let compare_int_float integer floating =
  let comparison = Z.compare integer (Z.of_float floating) in
  if comparison <> 0 then comparison
  else Float.compare (Float.trunc floating) floating
;;

let numeric_compare left right =
  match left, right with
  | Numeric_int left, Numeric_int right -> Z.compare left right
  | Numeric_int left, Numeric_float right -> compare_int_float left right
  | Numeric_float left, Numeric_int right -> -(compare_int_float right left)
  | Numeric_float left, Numeric_float right -> Float.compare left right
;;

let numeric_to_string = function
  | Numeric_int value -> Z.to_string value
  | Numeric_float value -> Printf.sprintf "%g" value
;;

let count_bound_of_json domain value =
  match numeric_of_json domain value with
  | Some (Numeric_int n) when Z.sign n >= 0 -> Some n
  | Some (Numeric_float f) when Float.is_integer f && f >= 0. ->
    let count = Z.of_float f in
    (match domain with
     | Host_argument when not (Z.fits_int count) -> None
     | Host_argument | Consumer_shape -> Some count)
  | None | Some (Numeric_int _ | Numeric_float _) -> None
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
let numeric_constraint_failure domain ~path ~keyword ~declared value =
  match numeric_of_json domain declared with
  | None -> Some (Malformed_bound (malformed_bound ~path ~keyword:(Numeric_bound keyword) ~declared))
  | Some bound ->
    let out_of_range message =
      Out_of_range { path; keyword = Numeric_bound keyword; declared; message }
    in
    (match numeric_of_json domain value with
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

let count_constraint_failure domain ~path ~keyword ~declared value =
  let measured =
    match keyword, value with
    | (Min_length | Max_length), `String text -> Some (String_util.utf8_length text)
    | (Min_items | Max_items), `List items -> Some (List.length items)
    | (Min_length | Max_length | Min_items | Max_items), _ -> None
  in
  match measured with
  | None -> None
  | Some actual ->
    (match count_bound_of_json domain declared with
     | None -> Some (Malformed_bound (malformed_bound ~path ~keyword:(Count_bound keyword) ~declared))
     | Some bound ->
       let violated =
         match keyword with
         | Min_length | Min_items -> Z.compare (Z.of_int actual) bound < 0
         | Max_length | Max_items -> Z.compare (Z.of_int actual) bound > 0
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
                   "%s has %d character(s), below minLength %s"
                   path
                   actual
                   (Z.to_string bound)
               | Max_length ->
                 Printf.sprintf
                   "%s has %d character(s), above maxLength %s"
                   path
                   actual
                   (Z.to_string bound)
               | Min_items ->
                 Printf.sprintf
                   "%s has %d item(s), below minItems %s"
                   path
                   actual
                   (Z.to_string bound)
               | Max_items ->
                 Printf.sprintf
                   "%s has %d item(s), above maxItems %s"
                   path
                   actual
                   (Z.to_string bound))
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
  | Numeric_bound _ -> Option.is_some (numeric_of_json Host_argument declared)
  | Count_bound _ -> Option.is_some (count_bound_of_json Host_argument declared)
;;

let malformed_declaration ~path fields =
  first_declared fields (fun keyword declared ->
    if readable keyword declared then None
    else Some (malformed_bound ~path ~keyword ~declared))
;;

let node_failure domain ~path fields value =
  first_declared fields (fun keyword declared ->
    match keyword with
    | Numeric_bound keyword -> numeric_constraint_failure domain ~path ~keyword ~declared value
    | Count_bound keyword -> count_constraint_failure domain ~path ~keyword ~declared value)
;;

let consumer_node_failure = node_failure Consumer_shape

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
    (match node_failure Host_argument ~path fields value with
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
          | Numeric_bound _, (`Intlit _ | `Float _) -> Option.is_some (numeric_of_json Host_argument value)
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

(* What an OCaml [int] holds, as the bounds of a schema node. *)
let native_range = [ "minimum", `Int Int.min_int; "maximum", `Int Int.max_int ]

let declares_integer fields =
  match List.assoc_opt "type" fields with
  | Some (`String name) -> String.equal name "integer"
  | Some (`List names) ->
    List.mem (`String "integer") names && not (List.mem (`String "number") names)
  | Some _ | None -> false
;;

let native_integer ~path (value : Yojson.Safe.t) : (Yojson.Safe.t, constraint_failure) result =
  match node_failure Host_argument ~path native_range value with
  | Some failure -> Error failure
  | None ->
    (match value with
     | `Float whole when Float.is_integer whole -> Ok (`Int (int_of_float whole))
     | `Intlit literal -> Ok (`Int (int_of_string literal))
     | `Float _ | `Int _ | `Null | `Bool _ | `String _ | `Assoc _ | `List _ -> Ok value)
;;

(* JSON writes one whole number as 5, 5.0 or 5e0, and agent core takes each of
   them for an integer field. The handlers behind the check read [`Int], and
   most take any other form for a field that was left out. The number gets its
   one form here, where the declared type is known, so no handler has to know
   the others. *)
let rec with_native_integers ~path schema (value : Yojson.Safe.t) :
    (Yojson.Safe.t, constraint_failure) result =
  let open Result.Syntax in
  match schema with
  | `Assoc fields ->
    (match value, List.assoc_opt "properties" fields, List.assoc_opt "items" fields with
     | `Assoc supplied, Some (`Assoc schemas), _ ->
       let+ supplied =
         Masc_result_list.map
           (fun (key, value) ->
              match List.assoc_opt key schemas with
              | None -> Ok (key, value)
              | Some child ->
                let+ value =
                  with_native_integers ~path:(child_property_path path key) child value
                in
                key, value)
           supplied
       in
       `Assoc supplied
     | `List values, _, Some child ->
       let+ values =
         Masc_result_list.mapi
           (fun index value ->
              with_native_integers ~path:(Printf.sprintf "%s[%d]" path index) child value)
           values
       in
       `List values
     | _ when declares_integer fields -> native_integer ~path value
     | _ -> Ok value)
  | _ -> Ok value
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
