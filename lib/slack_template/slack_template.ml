let ( let* ) = Result.bind

type slot_kind =
  | Text of { max_chars : int }
  | Integer of { min : int; max : int }
  | Rows

type slot = { name : string; kind : slot_kind; optional : bool }

type t =
  { id : string
  ; category : string
  ; summary : string
  ; slots : slot list
  ; skeleton : Yojson.Safe.t list
  ; example : (string * Yojson.Safe.t) list
  }

type refusal =
  | Invalid_id of string
  | Not_toml of string
  | Missing_field of string
  | Wrong_field_type of { field : string; expected : string }
  | Skeleton_not_json of string
  | Skeleton_not_block_array
  | Slot_not_a_table of string
  | Unknown_slot_kind of { slot : string; kind : string }
  | Bad_slot_field of { slot : string; field : string }
  | Slot_not_declared of string
  | Slot_unused of string
  | Optional_block_has_required_slot of { optional : string; required : string }
  | Example_value_unsupported of string
  | Example_refused of fill_error

and fill_error =
  | Missing_value of string
  | Unknown_value of string
  | Wrong_value_type of { slot : string; expected : string }
  | Text_empty of string
  | Text_too_long of { slot : string; max_chars : int; actual : int }
  | Integer_out_of_range of { slot : string; min : int; max : int; actual : int }
  | Rows_refused of { slot : string; reason : rows_error }

and rows_error =
  | Too_few_rows of int
  | Too_many_rows of int
  | Row_not_array of int
  | No_columns
  | Too_many_columns of int
  | Ragged_row of { row : int; expected : int; actual : int }
  | Header_not_text of { col : int }
  | Empty_cell of { row : int; col : int }
  | Cell_not_text_or_number of { row : int; col : int }
  | Too_many_chars of int

(* The limits Slack documents for a data_table block, read 2026-12-17:
   https://docs.slack.dev/reference/block-kit/blocks/data-table-block
   The rows count includes the header row. *)
let data_table_min_rows = 2
let data_table_max_rows = 201
let data_table_max_columns = 20
let data_table_max_chars = 20_000
let max_id_length = 40

(* --- small helpers --- *)

let mapi_result f items =
  let rec go index = function
    | [] -> Ok []
    | item :: rest ->
      let* head = f index item in
      let* tail = go (index + 1) rest in
      Ok (head :: tail)
  in
  go 0 items
;;

let map_result f items = mapi_result (fun _ item -> f item) items

let all_some f items =
  List.fold_right
    (fun item acc ->
       match acc, f item with
       | Some rest, Some value -> Some (value :: rest)
       | None, _ | _, None -> None)
    items
    (Some [])
;;

(* Characters, not bytes: a UTF-8 continuation byte starts with the bits 10. *)
let utf8_length text =
  String.fold_left
    (fun count byte -> if Char.code byte land 0xC0 <> 0x80 then count + 1 else count)
    0
    text
;;

(* --- slot nodes in a skeleton --- *)

let slot_node_name (json : Yojson.Safe.t) =
  match json with
  | `Assoc [ ("$slot", `String name) ] -> Some name
  | _ -> None
;;

let rec slot_names_in (json : Yojson.Safe.t) =
  match slot_node_name json with
  | Some name -> [ name ]
  | None ->
    (match json with
     | `Assoc fields -> List.concat_map (fun (_, value) -> slot_names_in value) fields
     | `List items -> List.concat_map slot_names_in items
     | _ -> [])
;;

(* One walk. A slot node becomes the checked value as a whole node, and the
   value is not walked again. *)
let rec substitute filled (json : Yojson.Safe.t) : (Yojson.Safe.t, fill_error) result =
  match slot_node_name json with
  | Some name ->
    (match List.assoc_opt name filled with
     | Some value -> Ok value
     | None -> Error (Missing_value name))
  | None ->
    (match json with
     | `Assoc fields ->
       let* fields =
         map_result
           (fun (key, value) ->
              let* value = substitute filled value in
              Ok (key, value))
           fields
       in
       Ok (`Assoc fields)
     | `List items ->
       let* items = map_result (substitute filled) items in
       Ok (`List items)
     | other -> Ok other)
;;

(* --- filling --- *)

let cell_of_value ~row ~col (value : Yojson.Safe.t) =
  match row, value with
  | 0, `String "" -> Error (Empty_cell { row; col })
  | 0, `String text -> Ok (`Assoc [ "type", `String "raw_text"; "text", `String text ], utf8_length text)
  | 0, _ -> Error (Header_not_text { col })
  | _, `String "" -> Error (Empty_cell { row; col })
  | _, `String text -> Ok (`Assoc [ "type", `String "raw_text"; "text", `String text ], utf8_length text)
  (* Slack's raw_number schema has [value] and a non-empty [text]. The example
     in its docs shows no number cell, so both are sent: [value] for sorting,
     [text] for display. *)
  | _, `Int number ->
    let text = string_of_int number in
    Ok
      ( `Assoc [ "type", `String "raw_number"; "value", `Int number; "text", `String text ]
      , String.length text )
  | _, `Float number when Float.is_finite number ->
    (* 15 significant digits: [%g] keeps 6 and shows 1234567.5 as
       1.23457e+06, while 17 shows the binary noise of 0.1. *)
    let text = Printf.sprintf "%.15g" number in
    Ok
      ( `Assoc [ "type", `String "raw_number"; "value", `Float number; "text", `String text ]
      , String.length text )
  | _, _ -> Error (Cell_not_text_or_number { row; col })
;;

let row_cells row (value : Yojson.Safe.t) =
  match value with
  | `List cells -> mapi_result (fun col cell -> cell_of_value ~row ~col cell) cells
  | _ -> Error (Row_not_array row)
;;

let rows_value (rows : Yojson.Safe.t list) : (Yojson.Safe.t, rows_error) result =
  let row_count = List.length rows in
  if row_count < data_table_min_rows
  then Error (Too_few_rows row_count)
  else if row_count > data_table_max_rows
  then Error (Too_many_rows row_count)
  else
    let* cell_rows = mapi_result row_cells rows in
    let width =
      match cell_rows with
      | first :: _ -> List.length first
      | [] -> 0
    in
    if width = 0
    then Error No_columns
    else if width > data_table_max_columns
    then Error (Too_many_columns width)
    else
      let* (_ : unit list) =
        mapi_result
          (fun row cells ->
             let actual = List.length cells in
             if actual = width then Ok () else Error (Ragged_row { row; expected = width; actual }))
          cell_rows
      in
      let chars =
        List.fold_left
          (fun total cells -> List.fold_left (fun total (_, count) -> total + count) total cells)
          0
          cell_rows
      in
      if chars > data_table_max_chars
      then Error (Too_many_chars chars)
      else Ok (`List (List.map (fun cells -> `List (List.map fst cells)) cell_rows))
;;

let fill_value slot (value : Yojson.Safe.t) : (Yojson.Safe.t, fill_error) result =
  let wrong expected = Error (Wrong_value_type { slot = slot.name; expected }) in
  match slot.kind, value with
  | Text { max_chars }, `String text ->
    if String.equal text ""
    then Error (Text_empty slot.name)
    else (
      let actual = utf8_length text in
      if actual > max_chars
      then Error (Text_too_long { slot = slot.name; max_chars; actual })
      else Ok value)
  | Text _, _ -> wrong "string"
  | Integer { min; max }, `Int actual ->
    if actual < min || actual > max
    then Error (Integer_out_of_range { slot = slot.name; min; max; actual })
    else Ok value
  | Integer _, _ -> wrong "integer"
  | Rows, `List rows ->
    (match rows_value rows with
     | Ok checked -> Ok checked
     | Error reason -> Error (Rows_refused { slot = slot.name; reason }))
  | Rows, _ -> wrong "array of rows"
;;

(* [None] when the slot was left out, which is allowed only if it is optional.
   A JSON null counts as left out. *)
let fill_slot slot values =
  match List.assoc_opt slot.name values with
  | Some `Null | None ->
    if slot.optional then Ok None else Error (Missing_value slot.name)
  | Some value ->
    let* checked = fill_value slot value in
    Ok (Some (slot.name, checked))
;;

let fill template values =
  let declared = List.map (fun slot -> slot.name) template.slots in
  match List.find_opt (fun (name, _) -> not (List.mem name declared)) values with
  | Some (name, _) -> Error (Unknown_value name)
  | None ->
    let* checked = map_result (fun slot -> fill_slot slot values) template.slots in
    let filled = List.filter_map Fun.id checked in
    let complete block =
      List.for_all (fun name -> List.mem_assoc name filled) (slot_names_in block)
    in
    map_result (substitute filled) (List.filter complete template.skeleton)
;;

(* --- reading a template --- *)

let valid_id id =
  let length = String.length id in
  length >= 1
  && length <= max_id_length
  && String.for_all
       (function
         | 'a' .. 'z' | '0' .. '9' | '_' -> true
         | _ -> false)
       id
;;

let table_fields value =
  match value with
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Some fields
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> None
;;

let required_string doc field =
  match Otoml.find_opt doc (fun value -> value) [ field ] with
  | None -> Error (Missing_field field)
  | Some (Otoml.TomlString text) -> Ok text
  | Some
      ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) ->
    Error (Wrong_field_type { field; expected = "string" })
;;

let optional_table doc field =
  match Otoml.find_opt doc (fun value -> value) [ field ] with
  | None -> Ok []
  | Some value ->
    (match table_fields value with
     | Some fields -> Ok fields
     | None -> Error (Wrong_field_type { field; expected = "table" }))
;;

let int_field fields name =
  match List.assoc_opt name fields with
  | Some (Otoml.TomlInteger number) -> Some number
  | Some
      ( Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
      | Otoml.TomlTable _ | Otoml.TomlInlineTable _ )
  | None -> None
;;

let parse_slot (name, value) =
  match table_fields value with
  | None -> Error (Slot_not_a_table name)
  | Some fields ->
    let bad field = Error (Bad_slot_field { slot = name; field }) in
    let* optional =
      match List.assoc_opt "optional" fields with
      | None -> Ok false
      | Some (Otoml.TomlBoolean flag) -> Ok flag
      | Some
          ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
          | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ) -> bad "optional"
    in
    let* kind =
      match List.assoc_opt "type" fields with
      | Some (Otoml.TomlString "text") ->
        (match int_field fields "max_chars" with
         | Some max_chars when max_chars >= 1 -> Ok (Text { max_chars })
         | Some _ | None -> bad "max_chars")
      | Some (Otoml.TomlString "integer") ->
        (match int_field fields "min", int_field fields "max" with
         | Some low, Some high when low <= high -> Ok (Integer { min = low; max = high })
         | Some _, Some _ | Some _, None | None, Some _ | None, None -> bad "min and max")
      | Some (Otoml.TomlString "rows") -> Ok Rows
      | Some (Otoml.TomlString kind) -> Error (Unknown_slot_kind { slot = name; kind })
      | Some
          ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
          | Otoml.TomlTable _ | Otoml.TomlInlineTable _ )
      | None -> bad "type"
    in
    Ok { name; kind; optional }
;;

let parse_skeleton text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error message -> Error (Skeleton_not_json message)
  | `List ((_ :: _) as blocks)
    when List.for_all
           (fun (block : Yojson.Safe.t) ->
              match block with
              | `Assoc _ -> true
              | _ -> false)
           blocks -> Ok blocks
  | _ -> Error Skeleton_not_block_array
;;

let json_of_toml value =
  let rec go value : Yojson.Safe.t option =
    match value with
    | Otoml.TomlString text -> Some (`String text)
    | Otoml.TomlInteger number -> Some (`Int number)
    | Otoml.TomlFloat number -> Some (`Float number)
    | Otoml.TomlBoolean flag -> Some (`Bool flag)
    | Otoml.TomlArray items -> Option.map (fun items -> `List items) (all_some go items)
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlTableArray _ | Otoml.TomlTable _
    | Otoml.TomlInlineTable _ -> None
  in
  go value
;;

let is_optional slots name =
  List.exists (fun slot -> String.equal slot.name name && slot.optional) slots
;;

let check_skeleton skeleton slots =
  let declared = List.map (fun slot -> slot.name) slots in
  let used = List.concat_map slot_names_in skeleton in
  let* () =
    match List.find_opt (fun name -> not (List.mem name declared)) used with
    | Some name -> Error (Slot_not_declared name)
    | None -> Ok ()
  in
  let* () =
    match List.find_opt (fun name -> not (List.mem name used)) declared with
    | Some name -> Error (Slot_unused name)
    | None -> Ok ()
  in
  let mixed block =
    let names = slot_names_in block in
    match
      ( List.find_opt (is_optional slots) names
      , List.find_opt (fun name -> not (is_optional slots name)) names )
    with
    | Some optional, Some required -> Some (optional, required)
    | Some _, None | None, Some _ | None, None -> None
  in
  match List.find_map mixed skeleton with
  | Some (optional, required) ->
    Error (Optional_block_has_required_slot { optional; required })
  | None -> Ok ()
;;

let by_name (left, _) (right, _) = String.compare left right

let parse ~id text =
  let* () = if valid_id id then Ok () else Error (Invalid_id id) in
  let* doc =
    match Otoml.Parser.from_string_result text with
    | Ok doc -> Ok doc
    | Error message -> Error (Not_toml message)
  in
  let* category = required_string doc "category" in
  let* summary = required_string doc "summary" in
  let* blocks_text = required_string doc "blocks" in
  let* skeleton = parse_skeleton blocks_text in
  let* slot_fields = optional_table doc "slots" in
  let* slots = map_result parse_slot (List.sort by_name slot_fields) in
  let* () = check_skeleton skeleton slots in
  let* example_fields = optional_table doc "example" in
  let* example =
    map_result
      (fun (name, value) ->
         match json_of_toml value with
         | Some json -> Ok (name, json)
         | None -> Error (Example_value_unsupported name))
      (List.sort by_name example_fields)
  in
  let template = { id; category; summary; slots; skeleton; example } in
  match fill template example with
  | Ok _ -> Ok template
  | Error error -> Error (Example_refused error)
;;

let id template = template.id
let category template = template.category
let summary template = template.summary
let slots template = template.slots
let example template = template.example

(* --- messages --- *)

let rows_error_to_string = function
  | Too_few_rows count ->
    Printf.sprintf "%d row(s); a table needs a header row and at least one more" count
  | Too_many_rows count ->
    Printf.sprintf "%d rows; Slack allows %d including the header" count data_table_max_rows
  | Row_not_array row -> Printf.sprintf "row %d is not an array" row
  | No_columns -> "the header row has no cells"
  | Too_many_columns count ->
    Printf.sprintf "%d columns; Slack allows %d" count data_table_max_columns
  | Ragged_row { row; expected; actual } ->
    Printf.sprintf "row %d has %d cells; the header has %d" row actual expected
  | Header_not_text { col } -> Printf.sprintf "header cell %d is not a string" col
  | Empty_cell { row; col } ->
    Printf.sprintf "row %d, column %d is empty; Slack refuses an empty cell" row col
  | Cell_not_text_or_number { row; col } ->
    Printf.sprintf "row %d, column %d is not a string or a finite number" row col
  | Too_many_chars count ->
    Printf.sprintf "%d characters across all cells; Slack allows %d" count data_table_max_chars
;;

let fill_error_to_string = function
  | Missing_value slot -> Printf.sprintf "slot %s needs a value" slot
  | Unknown_value slot -> Printf.sprintf "the template has no slot %s" slot
  | Wrong_value_type { slot; expected } ->
    Printf.sprintf "slot %s takes %s" slot expected
  | Text_empty slot -> Printf.sprintf "slot %s is empty" slot
  | Text_too_long { slot; max_chars; actual } ->
    Printf.sprintf "slot %s is %d characters; the limit is %d" slot actual max_chars
  | Integer_out_of_range { slot; min; max; actual } ->
    Printf.sprintf "slot %s is %d; it must be from %d to %d" slot actual min max
  | Rows_refused { slot; reason } ->
    Printf.sprintf "slot %s: %s" slot (rows_error_to_string reason)
;;

let refusal_to_string = function
  | Invalid_id id ->
    Printf.sprintf "id %S must be 1 to %d characters of a-z, 0-9 and _" id max_id_length
  | Not_toml message -> Printf.sprintf "not TOML: %s" message
  | Missing_field field -> Printf.sprintf "field %s is missing" field
  | Wrong_field_type { field; expected } ->
    Printf.sprintf "field %s must be %s" field expected
  | Skeleton_not_json message -> Printf.sprintf "blocks is not JSON: %s" message
  | Skeleton_not_block_array -> "blocks must be a non-empty JSON array of objects"
  | Slot_not_a_table slot -> Printf.sprintf "slot %s must be a table" slot
  | Unknown_slot_kind { slot; kind } ->
    Printf.sprintf "slot %s has unknown type %S" slot kind
  | Bad_slot_field { slot; field } ->
    Printf.sprintf "slot %s: field %s is missing, has the wrong type or is out of range" slot field
  | Slot_not_declared slot -> Printf.sprintf "blocks uses slot %s, which [slots] does not declare" slot
  | Slot_unused slot -> Printf.sprintf "slot %s is declared but blocks never uses it" slot
  | Optional_block_has_required_slot { optional; required } ->
    Printf.sprintf
      "a block holds optional slot %s and required slot %s; leaving %s out would drop %s"
      optional
      required
      optional
      required
  | Example_value_unsupported slot ->
    Printf.sprintf "[example] value %s is not a string, number, boolean or array" slot
  | Example_refused error ->
    Printf.sprintf "[example] does not fill the template: %s" (fill_error_to_string error)
;;
