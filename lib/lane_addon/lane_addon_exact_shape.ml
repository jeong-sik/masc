type issue =
  | Missing_required_key of string
  | Incompatible_required_shape of string
  | Overlapping_one_of of string

let to_string = function
  | Missing_required_key at -> "missing required key " ^ at
  | Incompatible_required_shape at -> "incompatible required shape at " ^ at
  | Overlapping_one_of at -> "multiple oneOf alternatives match at " ^ at
;;

(* The provider may enforce more of the caller's dialect than the host
   understands. Counting a branch that only passed our partial check as a
   definite match would incorrectly reject a valid exclusive alternative. *)
type verdict = Matches | Partial | Refused of issue

let incompatible at = Refused (Incompatible_required_shape at)

let ( let* ) verdict next =
  match verdict with
  | Refused _ -> verdict
  | Matches -> next ()
  | Partial ->
    match next () with
    | Refused _ as refusal -> refusal
    | Matches | Partial -> Partial
;;

type dialect = Draft4 | Draft6_or_7 | Draft2019 | Draft2020 | Foreign

(* Select the semantics from a declared meta-schema ID. Missing IDs inherit
   the enclosing dialect. No lookup or resolution of foreign references. *)
let dialect_of parent fields =
  match List.assoc_opt "$schema" fields with
  | None -> parent
  | Some (`String uri) ->
    let id =
      if String.ends_with ~suffix:"#" uri then String.sub uri 0 (String.length uri - 1)
      else uri
    in
    (match id with
     | "http://json-schema.org/draft-04/schema" | "https://json-schema.org/draft-04/schema" -> Draft4
     | "http://json-schema.org/draft-06/schema" | "https://json-schema.org/draft-06/schema"
     | "http://json-schema.org/draft-07/schema" | "https://json-schema.org/draft-07/schema" -> Draft6_or_7
     | "https://json-schema.org/draft/2019-09/schema" -> Draft2019
     | "https://json-schema.org/draft/2020-12/schema" -> Draft2020
     | _ -> Foreign)
  | Some _ -> Foreign
;;

let reference_only dialect fields =
  match dialect with
  | Draft4 | Draft6_or_7 | Foreign -> List.mem_assoc "$ref" fields
  | Draft2019 | Draft2020 -> false
;;

(* In draft 4 the boolean modifies its companion bound. Convert the
   declaration before invoking the shared numeric comparison. *)
let draft4_fields fields =
  let convert fields name flag =
    match List.assoc_opt flag fields with
    | Some (`Bool true) ->
      (match List.assoc_opt name fields with
       | Some limit -> (flag, limit) :: List.remove_assoc name (List.remove_assoc flag fields)
       | None -> fields)
    | Some (`Bool false) -> List.remove_assoc flag fields
    | Some _ | None -> fields
  in
  let fields = convert (List.remove_assoc "const" fields) "minimum" "exclusiveMinimum" in
  convert fields "maximum" "exclusiveMaximum"
;;

let known_keyword = function
  | "type" | "enum" | "const" | "properties" | "required" | "additionalProperties"
  | "items" | "prefixItems" | "additionalItems" | "oneOf" | "anyOf" | "allOf"
  | "$schema" | "$defs" | "$id" | "$comment" | "title" | "description"
  | "default" | "examples" | "readOnly" | "writeOnly" | "deprecated" -> true
  | name -> List.mem name Tool_input_bounds.keyword_names
;;

let property ~at schema fields value =
  let module Core = Agent_core.Tool_input_validation in
  let* () =
    match Core.check_property ~schema value with
    | Core.Matches -> Matches
    | Core.Mismatch -> incompatible at
    | Core.Unknown_type -> Partial
  in
  match Tool_input_bounds.consumer_node_failure ~path:at fields value with
  | Some _ -> incompatible at
  | None -> Matches
;;

let all check values =
  let rec loop result = function
    | [] -> result
    | item :: rest ->
      match check item with
      | Refused _ as refusal -> refusal
      | Matches -> loop result rest
      | Partial -> loop Partial rest
  in
  loop Matches values
;;

let any ~at check = function
  | [] -> incompatible at
  | first :: rest ->
    let rec loop fallback remaining =
      match fallback, remaining with
      | Matches, _ -> Matches
      | _, [] -> fallback
      | (Partial | Refused _), branch :: more ->
        match check branch with
        | Matches -> Matches
        | Partial -> loop Partial more
        | Refused _ -> loop fallback more
    in
    loop (check first) rest
;;

let one ~at check branches =
  let rec loop matched uncertain first = function
    | [] ->
      if uncertain then Partial
      else if matched then Matches
      else Refused (Option.value first ~default:(Incompatible_required_shape at))
    | branch :: rest ->
      match check branch with
      | Matches when matched -> Refused (Overlapping_one_of at)
      | Matches -> loop true uncertain first rest
      | Partial -> loop matched true first rest
      | Refused reason ->
        let first = if Option.is_none first then Some reason else first in
        loop matched uncertain first rest
  in
  loop false false None branches
;;

let rec check ~dialect ~at schema output =
  match schema, output with
  | _, `Float value when not (Float.is_finite value) -> incompatible at
  | `Bool true, _ -> Matches
  | `Bool false, _ -> incompatible at
  | `Assoc fields, _ ->
    let dialect = dialect_of dialect fields in
    if reference_only dialect fields then Partial
    else (
      let schema, fields =
        match dialect with
        | Draft4 ->
          let fields = draft4_fields fields in
          `Assoc fields, fields
        | Draft6_or_7 | Draft2019 | Draft2020 | Foreign -> schema, fields
      in
      let* () = property ~at schema fields output in
      let* () = structure ~dialect ~at fields output in
      let alternatives keyword combine =
        match List.assoc_opt keyword fields with
        | None -> Matches
        | Some (`List (_ :: _ as branches)) ->
          combine (fun branch -> check ~dialect ~at branch output) branches
        | Some _ -> incompatible at
      in
      let* () = alternatives "allOf" all in
      let* () = alternatives "anyOf" (any ~at) in
      let* () = alternatives "oneOf" (one ~at) in
      if dialect = Foreign || not (List.for_all (fun (name, _) -> known_keyword name) fields)
      then Partial else Matches)
  | (`Null | `Float _ | `Int _ | `Intlit _ | `String _ | `List _), _ -> Partial

(* Structural keywords apply to instances of their own JSON kind.
   Only an explicit type declaration can rule out other kinds. *)
and structure ~dialect ~at fields = function
  | `Assoc members -> object_fields ~dialect ~at fields members
  | `List items -> array_items ~dialect ~at fields items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> Matches

(* Positional declarations cover only the elements present. The tail
   begins after the positional schemas in either tuple vocabulary. *)
and array_items ~dialect ~at fields items =
  let rec walk tail_schema index result prefix values =
    match values with
    | [] -> result
    | item :: rest ->
      match prefix, tail_schema with
      | [], None -> result
      | [], Some ((`Assoc _ | `Bool _) as schema) ->
        visit tail_schema index result [] schema item rest
      | [], Some _ -> Partial
      | schema :: more, _ -> visit tail_schema index result more schema item rest
  and visit tail_schema index result prefix schema item rest =
    match check ~dialect ~at:(Printf.sprintf "%s[%d]" at index) schema item with
    | Refused _ as refusal -> refusal
    | Matches -> walk tail_schema (index + 1) result prefix rest
    | Partial -> walk tail_schema (index + 1) Partial prefix rest
  in
  let declared = List.assoc_opt "items" fields in
  match dialect, declared with
  | (Draft4 | Draft6_or_7 | Draft2019), Some (`List prefix) ->
    walk (List.assoc_opt "additionalItems" fields) 0 Matches prefix items
  | (Draft4 | Draft6_or_7 | Draft2019), _ -> walk declared 0 Matches [] items
  | Draft2020, _ ->
    (match List.assoc_opt "prefixItems" fields with
     | None -> walk declared 0 Matches [] items
     | Some (`List prefix) -> walk declared 0 Matches prefix items
     | Some _ -> Partial)
  | Foreign, _ when List.mem_assoc "prefixItems" fields -> Partial
  | Foreign, _ -> walk declared 0 Partial [] items

and object_fields ~dialect ~at fields members =
  let* () =
    match List.assoc_opt "required" fields with
    | None -> Matches
    | Some (`List names) ->
      all (function
        | `String name ->
          if List.mem_assoc name members then Matches
          else Refused (Missing_required_key (at ^ "." ^ name))
        | _ -> incompatible at) names
    | Some _ -> incompatible at
  in
  let properties = match List.assoc_opt "properties" fields with
    | Some (`Assoc properties) -> properties
    | Some _ | None -> []
  in
  let* () =
    match List.assoc_opt "additionalProperties" fields with
    | None | Some (`Bool true) -> Matches
    | Some _ when List.mem_assoc "patternProperties" fields -> Partial
    | Some extra ->
      all (fun (key, value) ->
        if List.mem_assoc key properties then Matches
        else check ~dialect ~at:(at ^ "." ^ key) extra value) members
  in
  all (fun (key, child) ->
    match List.assoc_opt key members with
    | None -> Matches
    | Some value -> check ~dialect ~at:(at ^ "." ^ key) child value) properties
;;

let issue ~at schema output =
  match check ~dialect:Draft2020 ~at schema output with
  | Refused issue -> Some issue
  | Matches | Partial -> None
;;
