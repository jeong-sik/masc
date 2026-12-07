module Editor = Toml_line_editor

type change =
  | Add_source of { source_id : string; fields : (string * Editor.value) list }
  | Replace_source of { source_id : string; fields : (string * Editor.value) list }
  | Remove_source of { source_id : string }
  | Add_record of { source_id : string; fields : (string * Editor.value) list }
  | Replace_record of { source_id : string; fields : (string * Editor.value) list }
  | Remove_record of { source_id : string }
  | Set_enabled of { enabled : bool }
  | Set_run_id of { run_id : string }

type uneditable =
  | Text_does_not_parse
  | Value_left_open
  | Binding_set_by_a_top_level_key
  | Binding_is_not_a_table
  | Sources_is_an_inline_array_with_entries
  | Sources_is_not_an_array
  | Entry_without_a_one_line_source_id
  | Entries_share_a_source_id
  | Records_is_an_inline_array_with_entries
  | Records_is_not_an_array
  | Record_entry_without_a_one_line_source_id
  | Record_entries_share_a_source_id
  | Enabled_is_not_a_boolean
  | Run_id_is_not_a_string
  | Line_editor_refused
  | Edited_text_does_not_parse
  | Edited_text_reads_differently

type refusal =
  | Invalid_request of string
  | No_such_source of string
  | Source_exists of string
  | No_such_record of string
  | Record_exists of string
  | Uneditable_form of uneditable

type request = { source_text : string; change : change }

let ( let* ) = Result.bind
let id_key = "source_id"

(* The two arrays of tables under [binding] this edits. An entry of either is
   named by its [source_id] (Lane_addon_sources, Lane_addon_records). *)
type collection = Sources | Records

let collection_key = function
  | Sources -> "sources"
  | Records -> "records"

let collection_path collection = "binding." ^ collection_key collection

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

let bool_field ~what name fields =
  match List.assoc_opt name fields with
  | Some (`Bool value) -> Ok value
  | Some (`Null | `String _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
      invalid (what ^ "." ^ name ^ " must be a boolean")

let string_list ~name items =
  let strings = List.filter_map (function
    | `String text -> Some text
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None) items in
  if List.length strings = List.length items then Ok (Editor.String_list strings)
  else invalid ("change.fields." ^ name ^ " must be an array of strings")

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
          | `List items ->
              let* strings = string_list ~name items in
              Ok ((name, strings) :: parsed)
          | `Intlit _ -> invalid ("change.fields." ^ name ^ " is an integer too large to write")
          | `Null | `Assoc _ ->
              invalid ("change.fields." ^ name
                       ^ " must be a string, an integer, a float, a boolean or an array of strings"))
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
  let take make =
    let* fields = object_fields ~what:"change" ~required:["kind"; id_key] json in
    let* source_id = string_field ~what:"change" id_key fields in
    Ok (make source_id) in
  match kind with
  | Some (`String "add_source") -> put (fun source_id fields -> Add_source { source_id; fields })
  | Some (`String "replace_source") -> put (fun source_id fields -> Replace_source { source_id; fields })
  | Some (`String "remove_source") -> take (fun source_id -> Remove_source { source_id })
  | Some (`String "add_record") -> put (fun source_id fields -> Add_record { source_id; fields })
  | Some (`String "replace_record") -> put (fun source_id fields -> Replace_record { source_id; fields })
  | Some (`String "remove_record") -> take (fun source_id -> Remove_record { source_id })
  | Some (`String "set_enabled") ->
      let* fields = object_fields ~what:"change" ~required:["kind"; "enabled"] json in
      let* enabled = bool_field ~what:"change" "enabled" fields in
      Ok (Set_enabled { enabled })
  | Some (`String "set_run_id") ->
      let* fields = object_fields ~what:"change" ~required:["kind"; "run_id"] json in
      let* run_id = string_field ~what:"change" "run_id" fields in
      if String.equal (String.trim run_id) ""
      then invalid "change.run_id must not be blank"
      else Ok (Set_run_id { run_id })
  | Some (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
      invalid "change.kind must be add_source, replace_source, remove_source, add_record, \
               replace_record, remove_record, set_enabled or set_run_id"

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
  | Editor.String_list values -> Sequence (List.map (fun value -> Text value) values)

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

let entry_headers collection lines =
  let header = Some (Editor.Table_array ["binding"; collection_key collection]) in
  structural lines
  |> List.filter (fun (line, is_structure) -> is_structure && Editor.header_of_line line = header)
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
  entries : node list;
      (** The entries of the collection the change names. *)
  empty_inline : bool;
      (** That collection is assigned as an empty array, which is taken out
          before an entry is appended beside it. *)
}

let uneditable reason = Error (Uneditable_form reason)

let inline_array_with_entries = function
  | Sources -> Sources_is_an_inline_array_with_entries
  | Records -> Records_is_an_inline_array_with_entries

let not_an_array = function
  | Sources -> Sources_is_not_an_array
  | Records -> Records_is_not_an_array

let entry_without_an_id = function
  | Sources -> Entry_without_a_one_line_source_id
  | Records -> Record_entry_without_a_one_line_source_id

let entries_share_an_id = function
  | Sources -> Entries_share_a_source_id
  | Records -> Record_entries_share_a_source_id

let base_document text =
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
  Ok (lines, document)

(* Only the collection the change names is judged here. A change to one
   leaves the other's lines alone, and the comparison after the edit stops a
   text the line editor would alter beside it. *)
let form_of collection text =
  let* lines, document = base_document text in
  let* () = if binding_set_at_top_level lines then uneditable Binding_set_by_a_top_level_key else Ok () in
  let* binding = match table_field "binding" document with
    | None -> Ok None
    | Some (Table fields) -> Ok (Some fields)
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) ->
        uneditable Binding_is_not_a_table in
  let assigned = Option.bind binding (List.assoc_opt (collection_key collection)) in
  let headers = entry_headers collection lines in
  let* entries = match assigned with
    | None when headers = 0 -> Ok []
    | Some (Sequence entries) when List.length entries = headers -> Ok entries
    | Some (Sequence _) when headers = 0 -> uneditable (inline_array_with_entries collection)
    (* A header with no body: the parser reads no entry from it, and an entry
       appended beside it could not be taken out again. *)
    | None | Some (Sequence _) -> uneditable (entry_without_an_id collection)
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Table _) ->
        uneditable (not_an_array collection) in
  let ids = List.filter_map entry_id entries in
  let* () =
    if List.length ids <> List.length entries
       (* The line editor reads an id only from a one-line string; an entry it
          cannot address is one this does not edit beside. *)
       || Editor.table_array_entry_ids text ~path:(collection_path collection) ~id_key <> ids
    then uneditable (entry_without_an_id collection)
    else if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then uneditable (entries_share_an_id collection)
    else Ok () in
  Ok { document; binding; entries;
       empty_inline = headers = 0 && Option.is_some assigned }

(* ── the edit ────────────────────────────────────────────────────────── *)

let with_entries collection form entries =
  match form.document with
  | Table root ->
      let binding = Option.value form.binding ~default:[] in
      with_table_field "binding"
        (with_table_field (collection_key collection) (Sequence entries) binding) root
  | (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) as other -> other

let entry_node source_id fields =
  Table (by_key
    ((id_key, Text source_id) :: List.map (fun (key, value) -> key, node_of_value value) fields))

let line_edit result = Result.map_error (fun _ -> Uneditable_form Line_editor_refused) result

(* The entry's lines: the fields the request gives, and a removal for every
   field the entry holds that the request does not give. *)
let write_entry collection form text ~source_id ~fields ~held =
  let stale = List.filter_map (fun (key, _) ->
    if String.equal key id_key || List.mem_assoc key fields then None else Some (key, None)) held in
  let* cleared =
    if form.empty_inline
    then line_edit (Editor.edit_table_scalar text ~path:"binding" ~key:(collection_key collection) ~value:None)
    else Ok text in
  line_edit (Editor.upsert_table_array_entry cleared ~path:(collection_path collection) ~id_key ~id:source_id
    ~fields:(List.map (fun (key, value) -> key, Some value) fields @ stale))

let held_fields = function
  | Table fields -> fields
  | Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _ -> []

type action =
  | Add of (string * Editor.value) list
  | Replace of (string * Editor.value) list
  | Remove

let with_root_field key value = function
  | Table root -> with_table_field key value root
  | (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) as other -> other

let apply_and_verify text document expected lines_changed =
  if same expected document
  then Ok text
  else
    let* edited = lines_changed () in
    match parse edited with
    | None -> uneditable Edited_text_does_not_parse
    | Some parsed ->
        if same (node_of parsed) expected then Ok edited
        else uneditable Edited_text_reads_differently

let no_such collection source_id =
  match collection with
  | Sources -> No_such_source source_id
  | Records -> No_such_record source_id

let already_held collection source_id =
  match collection with
  | Sources -> Source_exists source_id
  | Records -> Record_exists source_id

let edit_collection text collection source_id action =
  let* form = form_of collection text in
  let held = List.find_opt (fun entry -> entry_id entry = Some source_id) form.entries in
  let* expected, lines_changed = match action, held with
    | Add _, Some _ -> Error (already_held collection source_id)
    | (Replace _ | Remove), None -> Error (no_such collection source_id)
    | Add fields, None ->
        Ok (with_entries collection form (form.entries @ [entry_node source_id fields]),
            fun () -> write_entry collection form text ~source_id ~fields ~held:[])
    | Replace fields, Some entry ->
        let replaced = List.map (fun other ->
          if entry_id other = Some source_id then entry_node source_id fields else other) form.entries in
        Ok (with_entries collection form replaced,
            fun () -> write_entry collection form text ~source_id ~fields ~held:(held_fields entry))
    | Remove, Some _ ->
        let left = List.filter (fun entry -> entry_id entry <> Some source_id) form.entries in
        Ok (with_entries collection form left, fun () ->
          let* removed = line_edit (Editor.remove_table_array_entry text
            ~path:(collection_path collection) ~id_key ~id:source_id) in
          match left with
          | _ :: _ -> Ok removed
          (* The loader refuses a binding with no [sources] key. An emptied
             [records] is written the same way, as a one-line empty array,
             which the loader reads as no grant for operator-owned files. *)
          | [] ->
              let* empty = line_edit (Editor.edit_table_value removed ~path:"binding"
                ~key:(collection_key collection) ~value:(Some (Editor.String_list []))) in
              (* Adding the first entry at EOF inserts one separator blank line
                 before [[binding.<key>]]; dropping it leaves that blank line
                 at EOF. Strip that single added blank line when the input did
                 not end with one so [binding]\nsources = []\n round-trips byte
                 for byte. *)
              if (not (String.ends_with ~suffix:"\n\n" text))
                 && String.ends_with ~suffix:"\n\n" empty
              then Ok (String.sub empty 0 (String.length empty - 1))
              else Ok empty) in
  apply_and_verify text form.document expected lines_changed

let edit_enabled text ~enabled =
  let* _, document = base_document text in
  match table_field "enabled" document with
  | None when enabled ->
      (* Absent [enabled] defaults to [true] in Lane_addon_config. *)
      Ok text
  | None ->
      apply_and_verify text document (with_root_field "enabled" (Flag false) document)
        (fun () -> line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"enabled"
          ~value:(Some (Editor.Bool false))))
  | Some (Flag current) when Bool.equal current enabled -> Ok text
  | Some (Flag _) ->
      apply_and_verify text document (with_root_field "enabled" (Flag enabled) document)
        (fun () -> line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"enabled"
          ~value:(Some (Editor.Bool enabled))))
  | Some (Text _ | Integer _ | Number _ | Moment _ | Sequence _ | Table _) ->
      uneditable Enabled_is_not_a_boolean

let edit_run_id text ~run_id =
  let* _, document = base_document text in
  if String.equal (String.trim run_id) ""
  then invalid "change.run_id must not be blank"
  else
    match table_field "run_id" document with
    | Some (Text current) when String.equal current run_id -> Ok text
    | Some (Text _) ->
        apply_and_verify text document (with_root_field "run_id" (Text run_id) document)
          (fun () -> line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"run_id"
            ~value:(Some (Editor.String run_id))))
    | None
    | Some (Integer _ | Number _ | Flag _ | Moment _ | Sequence _ | Table _) ->
        uneditable Run_id_is_not_a_string

let edit text = function
  | Add_source { source_id; fields } -> edit_collection text Sources source_id (Add fields)
  | Replace_source { source_id; fields } -> edit_collection text Sources source_id (Replace fields)
  | Remove_source { source_id } -> edit_collection text Sources source_id Remove
  | Add_record { source_id; fields } -> edit_collection text Records source_id (Add fields)
  | Replace_record { source_id; fields } -> edit_collection text Records source_id (Replace fields)
  | Remove_record { source_id } -> edit_collection text Records source_id Remove
  | Set_enabled { enabled } -> edit_enabled text ~enabled
  | Set_run_id { run_id } -> edit_run_id text ~run_id

(* ── what a refusal says ─────────────────────────────────────────────── *)

let refusal_code = function
  | Invalid_request _ -> "invalid_request"
  | No_such_source _ -> "no_such_source"
  | Source_exists _ -> "source_exists"
  | No_such_record _ -> "no_such_record"
  | Record_exists _ -> "record_exists"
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
  | Records_is_an_inline_array_with_entries ->
      "binding.records is an inline array with entries; write each entry as [[binding.records]]"
  | Records_is_not_an_array -> "binding.records is not an array"
  | Record_entry_without_a_one_line_source_id ->
      "a binding.records entry has no source_id written as a one-line string"
  | Record_entries_share_a_source_id -> "two binding.records entries share a source_id"
  | Enabled_is_not_a_boolean -> "enabled is not a boolean"
  | Run_id_is_not_a_string -> "run_id is missing or not a string"
  | Line_editor_refused -> "the declaration text is written in a form the line editor does not change"
  | Edited_text_does_not_parse -> "the change leaves a text that does not parse; nothing was changed"
  | Edited_text_reads_differently ->
      "the change would alter more than the entry it names; nothing was changed"

let refusal_message = function
  | Invalid_request message -> message
  | No_such_source source_id -> Printf.sprintf "binding.sources holds no entry with source_id %S" source_id
  | Source_exists source_id -> Printf.sprintf "binding.sources already holds an entry with source_id %S" source_id
  | No_such_record source_id -> Printf.sprintf "binding.records holds no entry with source_id %S" source_id
  | Record_exists source_id -> Printf.sprintf "binding.records already holds an entry with source_id %S" source_id
  | Uneditable_form reason -> uneditable_message reason
