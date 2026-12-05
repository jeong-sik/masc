module Editor = Toml_line_editor

type change =
  | Add_source of { source_id : string; fields : (string * Editor.value) list }
  | Replace_source of { source_id : string; fields : (string * Editor.value) list }
  | Remove_source of { source_id : string }

type uneditable =
  | Text_does_not_parse
  | Value_left_open
  | Binding_set_by_a_top_level_key
  | Binding_is_not_a_table
  | Sources_is_an_inline_array_with_entries
  | Sources_is_not_an_array
  | Entry_without_a_one_line_source_id
  | Entries_share_a_source_id
  | Line_editor_refused
  | Edited_text_does_not_parse
  | Edited_text_reads_differently

type refusal =
  | Invalid_request of string
  | No_such_source of string
  | Source_exists of string
  | Uneditable_form of uneditable

type request = { source_text : string; change : change }

let ( let* ) = Result.bind
let sources_path = "binding.sources"
let id_key = "source_id"

(* ── the request ─────────────────────────────────────────────────────── *)

let invalid message = Error (Invalid_request message)

(* The keys of one JSON object: exactly [required], none of them twice. *)
let object_fields ~what ~required json =
  match json with
  | `Assoc fields ->
      let names = List.map fst fields in
      if List.length names <> List.length (List.sort_uniq String.compare names)
      then invalid (what ^ " names a key twice")
      else if List.exists (fun name -> not (List.mem name required)) names
      then invalid (what ^ " has a key this request does not take")
      else if List.exists (fun name -> not (List.mem name names)) required
      then invalid (what ^ " requires " ^ String.concat ", " required)
      else Ok fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      invalid (what ^ " must be a JSON object")

let string_field ~what name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
      invalid (what ^ "." ^ name ^ " must be a string")

let entry_fields json =
  match json with
  | `Assoc fields ->
      let names = List.map fst fields in
      if List.length names <> List.length (List.sort_uniq String.compare names)
      then invalid "change.fields names a key twice"
      else if List.mem id_key names
      then invalid "change.fields must not hold source_id; change.source_id names the entry"
      else
        List.fold_left (fun result (name, value) ->
          let* parsed = result in
          match value with
          | `String text -> Ok ((name, Editor.String text) :: parsed)
          | `Int number -> Ok ((name, Editor.Int number) :: parsed)
          | `Float number when Float.is_finite number -> Ok ((name, Editor.Float number) :: parsed)
          (* The loader refuses a declaration with a number that is not finite. *)
          | `Float _ -> invalid ("change.fields." ^ name ^ " must be a finite number")
          | `Bool flag -> Ok ((name, Editor.Bool flag) :: parsed)
          | `Intlit _ -> invalid ("change.fields." ^ name ^ " is an integer too large to write")
          | `Null | `Assoc _ | `List _ ->
              invalid ("change.fields." ^ name ^ " must be a string, an integer, a float or a boolean"))
          (Ok []) fields
        |> Result.map List.rev
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      invalid "change.fields must be a JSON object"

let change_of_json json =
  let* kind = match json with
    | `Assoc fields -> Ok (List.assoc_opt "kind" fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        invalid "change must be a JSON object" in
  let put make =
    let* fields = object_fields ~what:"change" ~required:["kind"; id_key; "fields"] json in
    let* source_id = string_field ~what:"change" id_key fields in
    let* entry = entry_fields (List.assoc "fields" fields) in
    Ok (make source_id entry) in
  match kind with
  | Some (`String "add_source") -> put (fun source_id fields -> Add_source { source_id; fields })
  | Some (`String "replace_source") -> put (fun source_id fields -> Replace_source { source_id; fields })
  | Some (`String "remove_source") ->
      let* fields = object_fields ~what:"change" ~required:["kind"; id_key] json in
      let* source_id = string_field ~what:"change" id_key fields in
      Ok (Remove_source { source_id })
  | Some (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
      invalid "change.kind must be add_source, replace_source or remove_source"

let request_of_json json =
  let* fields = object_fields ~what:"request" ~required:["source_text"; "change"] json in
  let* source_text = string_field ~what:"request" "source_text" fields in
  let* change = change_of_json (List.assoc "change" fields) in
  Ok { source_text; change }

(* ── the document a text reads as ────────────────────────────────────── *)

(* The loader's parser (Lane_addon_config.parse_declaration). *)
let parse text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> Some document
  | Error _ -> None
  | exception Otoml.Duplicate_key _ -> None

(* What "the same document" means here: the order of a table's keys is not
   compared, an array and an array of tables are one kind, a table and an
   inline table are one kind, and every value compares by its kind and its
   value. *)
type node =
  | Text of string
  | Integer of int
  | Number of float
  | Flag of bool
  | Moment of string * string
  | Sequence of node list
  | Table of (string * node) list

(* A table's fields by key; a TOML table holds a key once. *)
let by_key fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields

let rec node_of = function
  | Otoml.TomlString value -> Text value
  | Otoml.TomlInteger value -> Integer value
  | Otoml.TomlFloat value -> Number value
  | Otoml.TomlBoolean value -> Flag value
  | Otoml.TomlOffsetDateTime value -> Moment ("offset_datetime", value)
  | Otoml.TomlLocalDateTime value -> Moment ("local_datetime", value)
  | Otoml.TomlLocalDate value -> Moment ("local_date", value)
  | Otoml.TomlLocalTime value -> Moment ("local_time", value)
  | Otoml.TomlArray values | Otoml.TomlTableArray values -> Sequence (List.map node_of values)
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
      Table (by_key (List.map (fun (key, value) -> key, node_of value) fields))

(* A number is the same number when its bits are, so 0.0 is not -0.0, which the
   loader's JSON tells apart; a nan in the text is the same as itself. *)
let rec same left right =
  match left, right with
  | Text a, Text b -> String.equal a b
  | Integer a, Integer b -> Int.equal a b
  | Number a, Number b ->
      (Float.is_nan a && Float.is_nan b) || Int64.equal (Int64.bits_of_float a) (Int64.bits_of_float b)
  | Flag a, Flag b -> Bool.equal a b
  | Moment (kind, a), Moment (other, b) -> String.equal kind other && String.equal a b
  | Sequence a, Sequence b -> List.length a = List.length b && List.for_all2 same a b
  | Table a, Table b ->
      List.length a = List.length b
      && List.for_all2 (fun (key, value) (other, held) -> String.equal key other && same value held) a b
  | (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _ | Table _), _ -> false

let node_of_value = function
  | Editor.String value -> Text value
  | Editor.Int value -> Integer value
  | Editor.Float value -> Number value
  | Editor.Bool value -> Flag value

let table_field key = function
  | Table fields -> List.assoc_opt key fields
  | Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _ -> None

let with_table_field key value fields =
  Table (by_key ((key, value) :: List.remove_assoc key fields))

let entry_id entry =
  match table_field id_key entry with
  | Some (Text id) -> Some id
  | Some (Integer _ | Number _ | Flag _ | Moment _ | Sequence _ | Table _) | None -> None

(* ── the form of the text ────────────────────────────────────────────── *)

let structural lines = List.combine lines (Editor.structural_lines lines)

let source_headers lines =
  structural lines
  |> List.filter (fun (line, is_structure) ->
       is_structure && Editor.header_of_line line = Some (Editor.Table_array ["binding"; "sources"]))
  |> List.length

(* A key before the first header whose path starts with the segment
   [binding]: a dotted key or an inline table. The line editor answers [Ok]
   for both and writes a text that does not load. *)
let binding_set_at_top_level lines =
  let rec scan = function
    | [] -> false
    | (line, is_structure) :: rest ->
        if is_structure && Editor.is_table_header line then false
        else if is_structure
             && (match Editor.key_path_of_line line with
                 | Some ("binding" :: _) -> true
                 | Some _ | None -> false)
        then true
        else scan rest in
  scan (structural lines)

type form = {
  document : node;
  binding : (string * node) list option;
  sources : node list;
  empty_inline_sources : bool;
      (** [sources] is assigned as an empty array, which is taken out before an
          entry is appended beside it. *)
}

let uneditable reason = Error (Uneditable_form reason)

let form_of text =
  let lines, _ = Editor.split_lines text in
  let* document = match parse text with
    | Some document -> Ok (node_of document)
    | None -> uneditable Text_does_not_parse in
  (* The parser and the line editor do not read every text alike. Where the
     editor sees a value left open it places no header or key after it, so
     nothing below could be told from that text. *)
  let* () = match Editor.find_unclosed_value lines with
    | None -> Ok ()
    | Some _ -> uneditable Value_left_open in
  let* () = if binding_set_at_top_level lines then uneditable Binding_set_by_a_top_level_key else Ok () in
  let* binding = match table_field "binding" document with
    | None -> Ok None
    | Some (Table fields) -> Ok (Some fields)
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) ->
        uneditable Binding_is_not_a_table in
  let assigned = Option.bind binding (List.assoc_opt "sources") in
  let headers = source_headers lines in
  let* sources = match assigned with
    | None when headers = 0 -> Ok []
    | Some (Sequence entries) when List.length entries = headers -> Ok entries
    | Some (Sequence _) when headers = 0 -> uneditable Sources_is_an_inline_array_with_entries
    (* A [[binding.sources]] header with no body: the parser reads no entry
       from it, and an entry appended beside it could not be taken out again. *)
    | None | Some (Sequence _) -> uneditable Entry_without_a_one_line_source_id
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Table _) ->
        uneditable Sources_is_not_an_array in
  let ids = List.filter_map entry_id sources in
  let* () =
    if List.length ids <> List.length sources
       (* The line editor reads an id only from a one-line string; an entry it
          cannot address is one this does not edit beside. *)
       || Editor.table_array_entry_ids text ~path:sources_path ~id_key <> ids
    then uneditable Entry_without_a_one_line_source_id
    else if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then uneditable Entries_share_a_source_id
    else Ok () in
  Ok { document; binding; sources;
       empty_inline_sources = headers = 0 && Option.is_some assigned }

(* ── the edit ────────────────────────────────────────────────────────── *)

let with_sources form entries =
  match form.document with
  | Table root ->
      let binding = Option.value form.binding ~default:[] in
      with_table_field "binding" (with_table_field "sources" (Sequence entries) binding) root
  | (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) as other -> other

let entry_node source_id fields =
  Table (by_key
    ((id_key, Text source_id) :: List.map (fun (key, value) -> key, node_of_value value) fields))

let line_edit result = Result.map_error (fun _ -> Uneditable_form Line_editor_refused) result

(* The entry's lines: the fields the request gives, and a removal for every
   field the entry holds that the request does not give. *)
let write_entry form text ~source_id ~fields ~held =
  let stale = List.filter_map (fun (key, _) ->
    if String.equal key id_key || List.mem_assoc key fields then None else Some (key, None)) held in
  let* cleared =
    if form.empty_inline_sources
    then line_edit (Editor.edit_table_scalar text ~path:"binding" ~key:"sources" ~value:None)
    else Ok text in
  line_edit (Editor.upsert_table_array_entry cleared ~path:sources_path ~id_key ~id:source_id
    ~fields:(List.map (fun (key, value) -> key, Some value) fields @ stale))

let held_fields = function
  | Table fields -> fields
  | Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _ -> []

let edit text change =
  let* form = form_of text in
  let entry_with id = List.find_opt (fun entry -> entry_id entry = Some id) form.sources in
  let* expected, lines_changed = match change with
    | Add_source { source_id; fields } ->
        (match entry_with source_id with
         | Some _ -> Error (Source_exists source_id)
         | None ->
             Ok (with_sources form (form.sources @ [entry_node source_id fields]),
                 fun () -> write_entry form text ~source_id ~fields ~held:[]))
    | Replace_source { source_id; fields } ->
        (match entry_with source_id with
         | None -> Error (No_such_source source_id)
         | Some held ->
             let replaced = List.map (fun entry ->
               if entry_id entry = Some source_id then entry_node source_id fields else entry) form.sources in
             Ok (with_sources form replaced,
                 fun () -> write_entry form text ~source_id ~fields ~held:(held_fields held)))
    | Remove_source { source_id } ->
        (match entry_with source_id with
         | None -> Error (No_such_source source_id)
         | Some _ ->
             let left = List.filter (fun entry -> entry_id entry <> Some source_id) form.sources in
             Ok (with_sources form left, fun () ->
               let* removed = line_edit (Editor.remove_table_array_entry text ~path:sources_path ~id_key ~id:source_id) in
               match left with
               | _ :: _ -> Ok removed
               (* The loader refuses a binding with no [sources] key. *)
               | [] -> line_edit (Editor.edit_table_multiline_array removed ~path:"binding" ~key:"sources" ~values:[]))) in
  if same expected form.document
  then
    (* Only a replacement with the values the entry already holds leaves the
       document as it was. *)
    Ok text
  else
    let* edited = lines_changed () in
    match parse edited with
    | None -> uneditable Edited_text_does_not_parse
    | Some document ->
        if same (node_of document) expected then Ok edited
        else uneditable Edited_text_reads_differently

(* ── what a refusal says ─────────────────────────────────────────────── *)

let refusal_code = function
  | Invalid_request _ -> "invalid_request"
  | No_such_source _ -> "no_such_source"
  | Source_exists _ -> "source_exists"
  | Uneditable_form _ -> "uneditable_form"

let uneditable_message = function
  | Text_does_not_parse -> "the declaration text does not parse"
  | Value_left_open -> "the line editor reads a value in the declaration text as left open"
  | Binding_set_by_a_top_level_key ->
      "binding is set by a key before the first table header; write it as a [binding] table"
  | Binding_is_not_a_table -> "binding is not a table"
  | Sources_is_an_inline_array_with_entries ->
      "binding.sources is an inline array with entries; write each entry as [[binding.sources]]"
  | Sources_is_not_an_array -> "binding.sources is not an array"
  | Entry_without_a_one_line_source_id ->
      "a binding.sources entry has no source_id written as a one-line string"
  | Entries_share_a_source_id -> "two binding.sources entries share a source_id"
  | Line_editor_refused -> "the declaration text is written in a form the line editor does not change"
  | Edited_text_does_not_parse -> "the change leaves a text that does not parse; nothing was changed"
  | Edited_text_reads_differently ->
      "the change would alter more than the entry it names; nothing was changed"

let refusal_message = function
  | Invalid_request message -> message
  | No_such_source source_id -> Printf.sprintf "binding.sources holds no entry with source_id %S" source_id
  | Source_exists source_id -> Printf.sprintf "binding.sources already holds an entry with source_id %S" source_id
  | Uneditable_form reason -> uneditable_message reason
