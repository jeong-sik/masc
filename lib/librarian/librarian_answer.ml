open Keeper_memory_os_types

type new_fact =
  { claim : string
  ; category : category
  ; basis : basis
  ; from_units : string list
  }

type op =
  | Add of new_fact
  | Remember_personal of
      { unit_name : string
      ; item_index : int
      ; claim : string
      ; category : category
      }
  | Drop of
      { ref_ : string
      ; reason : string
      }
  | Merge of
      { refs : string list
      ; into : new_fact
      }
  | Revise of
      { ref_ : string
      ; into : new_fact
      }
  | Seen of
      { ref_ : string
      ; from_units : string list
      }
  | Synthesize of
      { refs : string list
      ; claim : string
      ; category : category
      ; rule_id : string
      ; from_units : string list
      }
  | Molt of
      { refs : string list
      ; reason : string
      }
  | Promote_to_world of
      { refs : string list
      ; replaces : string list
      ; scope : string
      ; claim : string
      ; category : category
      ; facets : string list
      }

type working_state =
  | Keep
  | Set of string

type t =
  { question : Librarian_question_id.t
  ; ops : op list
  ; working_state : working_state
  }

type rejection =
  | Not_json
  | Schema_violation of wire_error
  | Echo_mismatch
  | Empty_or_partial

let rejection_kind = function
  | Not_json -> "not_json"
  | Schema_violation _ -> "schema_violation"
  | Echo_mismatch -> "echo_mismatch"
  | Empty_or_partial -> "empty_or_partial"
;;

let field_question = "question"
let field_question_end = "question_end"
let field_working_state = "working_state"
let field_ops = "ops"
let field_op = "op"
let field_claim = wire_field_claim
let field_category = wire_field_category
let field_basis = wire_field_basis
let field_from = "from"
let field_ref = "ref"
let field_refs = "refs"
let field_replaces = "replaces"
let field_reason = wire_field_reason
let field_rule_id = "rule_id"
let field_scope = "scope"
let field_facets = "facets"
let field_unit = "unit"
let field_item = "item"

type op_kind =
  | Kind_add
  | Kind_remember_personal
  | Kind_drop
  | Kind_merge
  | Kind_revise
  | Kind_seen
  | Kind_synthesize
  | Kind_molt
  | Kind_promote_to_world
[@@deriving enumerate]

type mode = Reading | Single_item | Cleanup

let op_kind = function
  | Add _ -> Kind_add
  | Remember_personal _ -> Kind_remember_personal
  | Drop _ -> Kind_drop
  | Merge _ -> Kind_merge
  | Revise _ -> Kind_revise
  | Seen _ -> Kind_seen
  | Synthesize _ -> Kind_synthesize
  | Molt _ -> Kind_molt
  | Promote_to_world _ -> Kind_promote_to_world
;;

let offered mode = function
  | Kind_add | Kind_remember_personal ->
    (match mode with Reading | Single_item -> true | Cleanup -> false)
  | Kind_seen ->
    (match mode with Reading -> true | Single_item | Cleanup -> false)
  | Kind_drop | Kind_merge | Kind_revise | Kind_synthesize | Kind_promote_to_world ->
    (match mode with Reading | Cleanup -> true | Single_item -> false)
  | Kind_molt ->
    (match mode with Reading | Single_item -> false | Cleanup -> true)
;;

let permits mode op = offered mode (op_kind op)

let op_kind_token = function
  | Kind_add -> "add"
  | Kind_remember_personal -> "remember_personal"
  | Kind_drop -> "drop"
  | Kind_merge -> "merge"
  | Kind_revise -> "revise"
  | Kind_seen -> "seen"
  | Kind_synthesize -> "synthesize"
  | Kind_molt -> "molt"
  | Kind_promote_to_world -> "promote_to_world"
;;

let op_kind_of_token token =
  List.find_opt (fun kind -> String.equal (op_kind_token kind) token) all_of_op_kind
;;

let string_schema = `Assoc [ "type", `String "string" ]
let names_schema = `Assoc [ "type", `String "array"; "items", string_schema ]

let closed_schema properties =
  `Assoc
    [ "type", `String "object"
    ; "additionalProperties", `Bool false
    ; "properties", `Assoc properties
    ; "required", `List (List.map (fun (name, _) -> `String name) properties)
    ]
;;

let field_names properties = List.map fst properties

let new_fact_properties =
  [ field_claim, string_schema
  ; field_category, string_schema
  ; field_basis, observed_basis_schema
  ; field_from, names_schema
  ]
;;

let op_properties = function
  | Kind_add -> new_fact_properties
  | Kind_remember_personal ->
    [ field_unit, string_schema
    ; field_item, `Assoc [ "type", `String "integer"; "minimum", `Int 0 ]
    ; field_claim, string_schema
    ; field_category, string_schema
    ]
  | Kind_drop -> [ field_ref, string_schema; field_reason, string_schema ]
  | Kind_merge -> (field_refs, names_schema) :: new_fact_properties
  | Kind_revise -> (field_ref, string_schema) :: new_fact_properties
  | Kind_seen -> [ field_ref, string_schema; field_from, names_schema ]
  | Kind_synthesize ->
    [ field_refs, names_schema
    ; field_claim, string_schema
    ; field_category, string_schema
    ; field_rule_id, string_schema
    ; field_from, names_schema
    ]
  | Kind_molt -> [ field_refs, names_schema; field_reason, string_schema ]
  | Kind_promote_to_world ->
    [ field_refs, names_schema
    ; field_replaces, names_schema
    ; field_scope, string_schema
    ; field_claim, string_schema
    ; field_category, string_schema
    ; field_facets, names_schema
    ]
;;

let op_schema kind =
  closed_schema
    (( field_op
     , `Assoc [ "type", `String "string"; "enum", `List [ `String (op_kind_token kind) ] ]
     )
     :: op_properties kind)
;;

let answer_properties ~ops ~working_state =
  [ field_question, string_schema
  ; field_question_end, string_schema
  ; field_working_state, `Assoc [ "type", working_state ]
  ; ( field_ops
    , `Assoc
        [ "type", `String "array"; "items", `Assoc [ "anyOf", `List (List.map op_schema ops) ] ]
    )
  ]
;;

let string_or_null = `List [ `String "string"; `String "null" ]
let answer_fields = field_names (answer_properties ~ops:all_of_op_kind ~working_state:string_or_null)

let answer_schema mode =
  let ops = List.filter (offered mode) all_of_op_kind in
  let working_state =
    match mode with
    | Reading | Cleanup -> string_or_null
    | Single_item -> `String "null"
  in
  closed_schema (answer_properties ~ops ~working_state)
;;

let schemas : Librarian_memory_lane.answer_schemas =
  { range = answer_schema Reading
  ; item_alone = answer_schema Single_item
  ; room = answer_schema Cleanup
  }
;;

let new_fact_fields = field_names new_fact_properties

let new_fact_to_fields (fact : new_fact) =
  [ field_claim, `String fact.claim
  ; field_category, `String (category_to_string fact.category)
  ; field_basis, basis_to_json fact.basis
  ; field_from, Json_encode.string_list fact.from_units
  ]
;;

let op_to_json op =
  let tag = field_op, `String (op_kind_token (op_kind op)) in
  match op with
  | Add fact -> `Assoc (tag :: new_fact_to_fields fact)
  | Remember_personal { unit_name; item_index; claim; category } ->
    `Assoc
      [ tag
      ; field_unit, `String unit_name
      ; field_item, `Int item_index
      ; field_claim, `String claim
      ; field_category, `String (category_to_string category)
      ]
  | Drop { ref_; reason } ->
    `Assoc [ tag; field_ref, `String ref_; field_reason, `String reason ]
  | Merge { refs; into } ->
    `Assoc (tag :: (field_refs, Json_encode.string_list refs) :: new_fact_to_fields into)
  | Revise { ref_; into } ->
    `Assoc (tag :: (field_ref, `String ref_) :: new_fact_to_fields into)
  | Seen { ref_; from_units } ->
    `Assoc [ tag; field_ref, `String ref_; field_from, Json_encode.string_list from_units ]
  | Synthesize { refs; claim; category; rule_id; from_units } ->
    `Assoc
      [ tag
      ; field_refs, Json_encode.string_list refs
      ; field_claim, `String claim
      ; field_category, `String (category_to_string category)
      ; field_rule_id, `String rule_id
      ; field_from, Json_encode.string_list from_units
      ]
  | Molt { refs; reason } ->
    `Assoc [ tag; field_refs, Json_encode.string_list refs; field_reason, `String reason ]
  | Promote_to_world { refs; replaces; scope; claim; category; facets } ->
    `Assoc
      [ tag
      ; field_refs, Json_encode.string_list refs
      ; field_replaces, Json_encode.string_list replaces
      ; field_scope, `String scope
      ; field_claim, `String claim
      ; field_category, `String (category_to_string category)
      ; field_facets, Json_encode.string_list facets
      ]
;;

let to_json answer =
  `Assoc
    [ field_question, `String answer.question.front
    ; field_question_end, `String answer.question.back
    ; ( field_working_state
      , match answer.working_state with
        | Keep -> `Null
        | Set text -> `String text )
    ; field_ops, `List (List.map op_to_json answer.ops)
    ]
;;

open Result.Syntax

let nonblank_field field fields =
  let* value = wire_string_field field fields in
  if String.equal (String.trim value) ""
  then wire_fail [ Wire_field field ] Blank_string
  else Ok value
;;

let names_field field fields =
  let* items = wire_list_field field fields in
  let rec collect index names = function
    | [] -> Ok (List.rev names)
    | `String name :: rest ->
      if String.equal (String.trim name) ""
      then wire_at_element field index (wire_here Blank_string)
      else collect (index + 1) (name :: names) rest
    | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) :: _ ->
      wire_at_element field index (wire_here Expected_string)
  in
  collect 0 [] items
;;

let first_repeated names =
  let rec scan seen = function
    | [] -> None
    | name :: rest ->
      if Set_util.StringSet.mem name seen
      then Some name
      else scan (Set_util.StringSet.add name seen) rest
  in
  scan Set_util.StringSet.empty names
;;

let unique_names field fields =
  let* names = names_field field fields in
  match first_repeated names with
  | Some name -> wire_fail [ Wire_field field ] (Duplicate_entry name)
  | None -> Ok names
;;

let unique_nonempty_refs field fields =
  let* refs = unique_names field fields in
  match refs with
  | [] -> wire_fail [ Wire_field field ] Empty_list
  | _ :: _ -> Ok refs
;;

let category_field fields =
  let* category_token = wire_string_field field_category fields in
  match category_of_string category_token with
  | Some category -> Ok category
  | None -> wire_fail [ Wire_field field_category ] (Unknown_token category_token)
;;

(* A fact in the shape an op carries. It keeps the basis its writer gave it: a
   commit line stores the claim of an op that was left out, and a synthesize op
   or a personal proposal leaves one out with a derived or personal basis. *)
let new_fact_of_fields fields =
  let* claim = nonblank_field field_claim fields in
  let* category = category_field fields in
  let* basis_json = wire_json_field field_basis fields in
  let* basis = wire_at (Wire_field field_basis) (basis_of_json basis_json) in
  let* from_units = names_field field_from fields in
  Ok { claim; category; basis; from_units }
;;

(* An answer's add, merge or revise states only what it observed in the
   transcript or on the Board. masc writes a derived basis for a synthesize op,
   and a personal observation comes in through remember_personal. *)
let answered_fact_of_fields fields =
  let* fact = new_fact_of_fields fields in
  let reserved basis =
    wire_fail [ Wire_field field_basis; Wire_field wire_field_kind ] (Basis_not_answerable basis)
  in
  match fact.basis with
  | Observed (Transcript | Board _) -> Ok fact
  | Observed (Personal _) -> reserved Reserved_personal
  | Derived _ -> reserved Reserved_derived
;;

let new_fact_to_json fact = `Assoc (new_fact_to_fields fact)

let new_fact_of_json = function
  | `Assoc fields ->
    let* () = exact_field_names_result new_fact_fields fields in
    new_fact_of_fields fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

let op_of_json = function
  | `Assoc fields ->
    let* token = wire_string_field field_op fields in
    (match op_kind_of_token token with
     | None -> wire_fail [ Wire_field field_op ] (Unknown_token token)
     | Some kind ->
       let* () =
         exact_field_names_result (field_op :: field_names (op_properties kind)) fields
       in
       (match kind with
        | Kind_add ->
          let* fact = answered_fact_of_fields fields in
          Ok (Add fact)
        | Kind_remember_personal ->
          let* unit_name = nonblank_field field_unit fields in
          let* item_index = wire_int_field field_item fields in
          let* () =
            if item_index < 0
            then wire_fail [ Wire_field field_item ] Negative
            else Ok ()
          in
          let* claim = nonblank_field field_claim fields in
          let* category = category_field fields in
          Ok (Remember_personal { unit_name; item_index; claim; category })
        | Kind_drop ->
          let* ref_ = nonblank_field field_ref fields in
          let* reason = nonblank_field field_reason fields in
          Ok (Drop { ref_; reason })
        | Kind_merge ->
          let* refs = unique_nonempty_refs field_refs fields in
          let* into = answered_fact_of_fields fields in
          Ok (Merge { refs; into })
        | Kind_revise ->
          let* ref_ = nonblank_field field_ref fields in
          let* into = answered_fact_of_fields fields in
          Ok (Revise { ref_; into })
        | Kind_seen ->
          let* ref_ = nonblank_field field_ref fields in
          let* from_units = names_field field_from fields in
          (match from_units with
           | [] -> wire_fail [ Wire_field field_from ] Empty_list
           | _ :: _ -> Ok (Seen { ref_; from_units }))
        | Kind_synthesize ->
          let* refs = unique_nonempty_refs field_refs fields in
          let* claim = nonblank_field field_claim fields in
          let* category = category_field fields in
          let* rule_id = nonblank_field field_rule_id fields in
          let* from_units = names_field field_from fields in
          Ok (Synthesize { refs; claim; category; rule_id; from_units })
        | Kind_molt ->
          let* refs = unique_nonempty_refs field_refs fields in
          let* reason = nonblank_field field_reason fields in
          Ok (Molt { refs; reason })
        | Kind_promote_to_world ->
          let* refs = unique_nonempty_refs field_refs fields in
          let* replaces = unique_names field_replaces fields in
          let* scope = nonblank_field field_scope fields in
          let* claim = nonblank_field field_claim fields in
          let* category = category_field fields in
          let* facets = names_field field_facets fields in
          Ok (Promote_to_world { refs; replaces; scope; claim; category; facets })))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    wire_here Expected_object
;;

let ops_of_fields fields =
  let* items = wire_list_field field_ops fields in
  let rec collect index ops = function
    | [] -> Ok (List.rev ops)
    | item :: rest ->
      let* op = wire_at_element field_ops index (op_of_json item) in
      collect (index + 1) (op :: ops) rest
  in
  collect 0 [] items
;;

let working_state_of_fields fields =
  let* json = wire_json_field field_working_state fields in
  match json with
  | `Null -> Ok Keep
  | `String text -> Ok (Set text)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ ->
    wire_fail [ Wire_field field_working_state ] Expected_string
;;

let of_json ~(asked : Librarian_question_id.t) json =
  let schema result = Result.map_error (fun error -> Schema_violation error) result in
  match json with
  | `Assoc fields ->
    let* () = schema (exact_field_names_result answer_fields fields) in
    let* front = schema (wire_string_field field_question fields) in
    let* back = schema (wire_string_field field_question_end fields) in
    if not (String.equal front asked.front && String.equal back asked.back)
    then Error Echo_mismatch
    else
      let* working_state = schema (working_state_of_fields fields) in
      let* ops = schema (ops_of_fields fields) in
      Ok { question = asked; ops; working_state }
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    schema (wire_here Expected_object)
;;

let of_string ~asked text =
  if String.equal (String.trim text) ""
  then Error Empty_or_partial
  else (
    match Yojson.Safe.from_string text with
    | exception Yojson.Json_error (_ : string) -> Error Not_json
    | json -> of_json ~asked json)
;;
