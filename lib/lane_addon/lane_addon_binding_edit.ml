module Editor = Toml_line_editor

type change =
  | Add_source of { source_id : string; fields : (string * Editor.value) list }
  | Replace_source of { source_id : string; fields : (string * Editor.value) list }
  | Remove_source of { source_id : string }
  | Add_record of { source_id : string; fields : (string * Editor.value) list }
  | Replace_record of { source_id : string; fields : (string * Editor.value) list }
  | Remove_record of { source_id : string }
  | Set_binding_string of { key : string; value : string }
  | Set_enabled of { enabled : bool }
  | Set_run_id of { run_id : string }
  | Add_webhook of { webhook_id : string; fields : (string * Editor.value) list }
  | Replace_webhook of { webhook_id : string; fields : (string * Editor.value) list }
  | Remove_webhook of { webhook_id : string }
  | Set_operator_authority of { operator_authority : bool }

type uneditable =
  | Text_does_not_parse
  | Value_left_open
  | Binding_set_by_a_top_level_key
  | Binding_is_not_a_table
  | Binding_setting_is_not_a_string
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
  | Webhooks_is_an_inline_array_with_entries
  | Webhooks_is_not_an_array
  | Webhook_entry_without_a_one_line_id
  | Webhook_entries_share_an_id
  | Operator_authority_is_not_a_boolean
  | Line_editor_refused
  | Edited_text_does_not_parse
  | Edited_text_reads_differently

type refusal =
  | Invalid_request of string
  | No_such_source of string
  | Source_exists of string
  | No_such_record of string
  | Record_exists of string
  | No_such_webhook of string
  | Webhook_exists of string
  | Uneditable_form of uneditable

type request = { source_text : string; change : change }

open Result.Syntax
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

let webhook_id_key = "id"

let delivery_condition value =
  let* condition =
    Lane_webhook_condition.parse value |> Result.map_error (fun reason -> Invalid_request reason)
  in
  Ok (Editor.Inline_table
        (Lane_webhook_condition.fields ~exact:(fun text -> Editor.String text)
           ~one_of:(fun values -> Editor.String_list values)
           ~boolean:(fun value -> Editor.Bool value)
           ~integer:(fun op n -> Editor.Inline_table [op, Editor.Int n]) condition))

let inline_table ~name pairs =
  let names = List.map fst pairs in
  if List.length names <> List.length (List.sort_uniq String.compare names)
  then invalid ("change.fields." ^ name ^ " names a key twice")
  else
    let strings =
      List.filter_map
        (function
          | k, `String v -> Some (k, Editor.String v)
          | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) -> None)
        pairs
    in
    if List.length strings = List.length pairs
    then Ok (Editor.Inline_table strings)
    else invalid ("change.fields." ^ name ^ " must be an object of strings")

let entry_fields ~forbidden_key ~owner_field ~allow_inline_tables json =
  match json with
  | `Assoc fields ->
      let names = List.map fst fields in
      if List.length names <> List.length (List.sort_uniq String.compare names)
      then invalid "change.fields names a key twice"
      else if List.mem forbidden_key names
      then invalid ("change.fields must not hold " ^ forbidden_key ^ "; change." ^ owner_field ^ " names the entry")
      else
        List.fold_left (fun result (name, value) ->
          let* parsed = result in
          if allow_inline_tables && String.equal name "deliver_when" then
            let* table = delivery_condition value in
            Ok ((name, table) :: parsed)
          else match value with
          | `String text -> Ok ((name, Editor.String text) :: parsed)
          | `Int number -> Ok ((name, Editor.Int number) :: parsed)
          | `Float number when Float.is_finite number -> Ok ((name, Editor.Float number) :: parsed)
          (* The loader refuses a declaration with a number that is not finite. *)
          | `Float _ -> invalid ("change.fields." ^ name ^ " must be a finite number")
          | `Bool flag -> Ok ((name, Editor.Bool flag) :: parsed)
          | `List items ->
              let* strings = string_list ~name items in
              Ok ((name, strings) :: parsed)
          | `Assoc pairs when allow_inline_tables ->
              let* table = inline_table ~name pairs in
              Ok ((name, table) :: parsed)
          | `Intlit _ -> invalid ("change.fields." ^ name ^ " is an integer too large to write")
          | `Null | `Assoc _ ->
              invalid ("change.fields." ^ name
                       ^ " must be a string, an integer, a float, a boolean or an array of strings"))
          (Ok []) fields
        |> Result.map List.rev
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      invalid "change.fields must be a JSON object"

let binding_setting_key key =
  match key with
  | "" | "sources" | "records" -> invalid "change.key must name a binding setting"
  | _ when String.equal (Editor.render_key key) key -> Ok ()
  | _ -> invalid "change.key must be a single bare key"

let change_of_json json =
  let* kind = match json with
    | `Assoc fields -> Ok (List.assoc_opt "kind" fields)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        invalid "change must be a JSON object" in
  let change_fields names =
    Json_decode_fields.object_fields ~context:"change" ~required:("kind" :: names) json
    |> Result.map_error (fun message -> Invalid_request message) in
  let put make =
    let* fields = change_fields [id_key; "fields"] in
    let* source_id = string_field ~what:"change" id_key fields in
    let* entry = entry_fields ~forbidden_key:id_key ~owner_field:id_key ~allow_inline_tables:false (List.assoc "fields" fields) in
    Ok (make source_id entry) in
  let take make =
    let* fields = change_fields [id_key] in
    let* source_id = string_field ~what:"change" id_key fields in
    Ok (make source_id) in
  let put_webhook make =
    let* fields = change_fields ["webhook_id"; "fields"] in
    let* webhook_id = string_field ~what:"change" "webhook_id" fields in
    if String.equal (String.trim webhook_id) ""
    then invalid "change.webhook_id must not be blank"
    else
      let* entry =
        entry_fields ~forbidden_key:webhook_id_key ~owner_field:"webhook_id" ~allow_inline_tables:true
          (List.assoc "fields" fields) in
      Ok (make webhook_id entry) in
  let take_webhook make =
    let* fields = change_fields ["webhook_id"] in
    let* webhook_id = string_field ~what:"change" "webhook_id" fields in
    if String.equal (String.trim webhook_id) ""
    then invalid "change.webhook_id must not be blank"
    else Ok (make webhook_id) in
  match kind with
  | Some (`String "add_source") -> put (fun source_id fields -> Add_source { source_id; fields })
  | Some (`String "replace_source") -> put (fun source_id fields -> Replace_source { source_id; fields })
  | Some (`String "remove_source") -> take (fun source_id -> Remove_source { source_id })
  | Some (`String "add_record") -> put (fun source_id fields -> Add_record { source_id; fields })
  | Some (`String "replace_record") -> put (fun source_id fields -> Replace_record { source_id; fields })
  | Some (`String "remove_record") -> take (fun source_id -> Remove_record { source_id })
  | Some (`String "set_binding_string") ->
      let* fields = change_fields ["key"; "value"] in
      let* key = string_field ~what:"change" "key" fields in
      let* () = binding_setting_key key in
      let* value = string_field ~what:"change" "value" fields in
      Ok (Set_binding_string { key; value })
  | Some (`String "add_webhook") -> put_webhook (fun webhook_id fields -> Add_webhook { webhook_id; fields })
  | Some (`String "replace_webhook") -> put_webhook (fun webhook_id fields -> Replace_webhook { webhook_id; fields })
  | Some (`String "remove_webhook") -> take_webhook (fun webhook_id -> Remove_webhook { webhook_id })
  | Some (`String "set_enabled") ->
      let* fields = change_fields ["enabled"] in
      let* enabled = bool_field ~what:"change" "enabled" fields in
      Ok (Set_enabled { enabled })
  | Some (`String "set_run_id") ->
      let* fields = change_fields ["run_id"] in
      let* run_id = string_field ~what:"change" "run_id" fields in
      if String.equal (String.trim run_id) ""
      then invalid "change.run_id must not be blank"
      else Ok (Set_run_id { run_id })
  | Some (`String "set_operator_authority") ->
      let* fields = change_fields ["operator_authority"] in
      let* operator_authority = bool_field ~what:"change" "operator_authority" fields in
      Ok (Set_operator_authority { operator_authority })
  | Some (`String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None ->
      invalid "change.kind must be add_source, replace_source, remove_source, add_record, \
               replace_record, remove_record, add_webhook, replace_webhook, remove_webhook, \
               set_binding_string, set_enabled, set_run_id or set_operator_authority"

let request_of_json json =
  let* fields =
    Json_decode_fields.object_fields ~context:"request" ~required:["source_text"; "change"] json
    |> Result.map_error (fun message -> Invalid_request message) in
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

let rec node_of_value = function
  | Editor.String value -> Text value
  | Editor.Int value -> Integer value
  | Editor.Float value -> Number value
  | Editor.Bool value -> Flag value
  | Editor.String_list values -> Sequence (List.map (fun value -> Text value) values)
  | Editor.Inline_table pairs -> Table (by_key (List.map (fun (k, v) -> k, node_of_value v) pairs))

let table_field key = function
  | Table fields -> List.assoc_opt key fields
  | Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _ -> None

let with_table_field key value fields =
  Table (by_key ((key, value) :: List.remove_assoc key fields))

let entry_id_for ~key entry =
  match table_field key entry with
  | Some (Text id) -> Some id
  | Some (Integer _ | Number _ | Flag _ | Moment _ | Sequence _ | Table _) | None -> None

let entry_id entry = entry_id_for ~key:id_key entry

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

let edit_binding_string text ~key ~value =
  let* () = binding_setting_key key in
  let* _, document = base_document text in
  let* binding = match table_field "binding" document with
    | None -> Ok []
    | Some (Table fields) -> Ok fields
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) ->
        uneditable Binding_is_not_a_table in
  match List.assoc_opt key binding with
  | None | Some (Text _) ->
      let updated = with_table_field key (Text value) binding in
      apply_and_verify text document (with_root_field "binding" updated document)
        (fun () -> line_edit (Editor.edit_nested_scalar text ~path:["binding"] ~key
          ~value:(Some (Editor.String value))))
  | Some (Integer _ | Number _ | Flag _ | Moment _ | Sequence _ | Table _) ->
      uneditable Binding_setting_is_not_a_string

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

let webhook_headers lines =
  let header = Some (Editor.Table_array ["webhooks"]) in
  structural lines
  |> List.filter (fun (line, is_structure) -> is_structure && Editor.header_of_line line = header)
  |> List.length

type webhook_form = {
  wh_document : node;
  wh_entries : node list;
  wh_empty_inline : bool;
}

let form_of_webhooks text =
  let* lines, document = base_document text in
  let assigned = table_field "webhooks" document in
  let headers = webhook_headers lines in
  let* entries = match assigned with
    | None when headers = 0 -> Ok []
    | Some (Sequence entries) when List.length entries = headers -> Ok entries
    | Some (Sequence _) when headers = 0 -> uneditable Webhooks_is_an_inline_array_with_entries
    | None | Some (Sequence _) -> uneditable Webhook_entry_without_a_one_line_id
    | Some (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Table _) ->
        uneditable Webhooks_is_not_an_array in
  let ids = List.filter_map (entry_id_for ~key:webhook_id_key) entries in
  let* () =
    if List.length ids <> List.length entries
       || Editor.table_array_entry_ids text ~path:"webhooks" ~id_key:webhook_id_key <> ids
    then uneditable Webhook_entry_without_a_one_line_id
    else if List.length (List.sort_uniq String.compare ids) <> List.length ids
    then uneditable Webhook_entries_share_an_id
    else Ok () in
  Ok { wh_document = document; wh_entries = entries; wh_empty_inline = headers = 0 && Option.is_some assigned }

let webhook_entry_node webhook_id fields =
  Table (by_key
    ((webhook_id_key, Text webhook_id) :: List.map (fun (key, value) -> key, node_of_value value) fields))

let with_webhook_entries document entries =
  match document, entries with
  | Table root, [] -> Table (by_key (List.remove_assoc "webhooks" root))
  | Table root, _ :: _ -> with_table_field "webhooks" (Sequence entries) root
  | (Text _ | Integer _ | Number _ | Flag _ | Moment _ | Sequence _) as other, _ -> other

let write_webhook_entry form text ~webhook_id ~fields ~held =
  let stale = List.filter_map (fun (key, _) ->
    if String.equal key webhook_id_key || List.mem_assoc key fields then None else Some (key, None)) held in
  let* cleared =
    if form.wh_empty_inline
    then line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"webhooks" ~value:None)
    else Ok text in
  line_edit (Editor.upsert_table_array_entry cleared ~path:"webhooks" ~id_key:webhook_id_key ~id:webhook_id
    ~fields:(List.map (fun (key, value) -> key, Some value) fields @ stale))

let edit_webhooks text webhook_id action =
  if String.equal (String.trim webhook_id) ""
  then invalid "change.webhook_id must not be blank"
  else
    let* form = form_of_webhooks text in
    let held = List.find_opt (fun entry -> entry_id_for ~key:webhook_id_key entry = Some webhook_id) form.wh_entries in
    let* expected, lines_changed = match action, held with
      | Add _, Some _ -> Error (Webhook_exists webhook_id)
      | (Replace _ | Remove), None -> Error (No_such_webhook webhook_id)
      | Add fields, None ->
          Ok (with_webhook_entries form.wh_document (form.wh_entries @ [webhook_entry_node webhook_id fields]),
              fun () -> write_webhook_entry form text ~webhook_id ~fields ~held:[])
      | Replace fields, Some entry ->
          let replaced = List.map (fun other ->
            if entry_id_for ~key:webhook_id_key other = Some webhook_id
            then webhook_entry_node webhook_id fields
            else other) form.wh_entries in
          Ok (with_webhook_entries form.wh_document replaced,
              fun () -> write_webhook_entry form text ~webhook_id ~fields ~held:(held_fields entry))
      | Remove, Some _ ->
          let left = List.filter (fun entry -> entry_id_for ~key:webhook_id_key entry <> Some webhook_id) form.wh_entries in
          Ok (with_webhook_entries form.wh_document left, fun () ->
            let* removed = line_edit (Editor.remove_table_array_entry text
              ~path:"webhooks" ~id_key:webhook_id_key ~id:webhook_id) in
            if left = [] && (not (String.ends_with ~suffix:"\n\n" text))
               && String.ends_with ~suffix:"\n\n" removed
            then Ok (String.sub removed 0 (String.length removed - 1))
            else Ok removed) in
    apply_and_verify text form.wh_document expected lines_changed

let edit_operator_authority text ~operator_authority =
  let* _, document = base_document text in
  match table_field "operator_authority" document with
  | None when not operator_authority ->
      (* Absent [operator_authority] defaults to [Unmarked] in Lane_addon_config. *)
      Ok text
  | None ->
      apply_and_verify text document (with_root_field "operator_authority" (Flag true) document)
        (fun () -> line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"operator_authority"
          ~value:(Some (Editor.Bool true))))
  | Some (Flag current) when Bool.equal current operator_authority -> Ok text
  | Some (Flag _) ->
      apply_and_verify text document (with_root_field "operator_authority" (Flag operator_authority) document)
        (fun () -> line_edit (Editor.edit_nested_scalar text ~path:[] ~key:"operator_authority"
          ~value:(Some (Editor.Bool operator_authority))))
  | Some (Text _ | Integer _ | Number _ | Moment _ | Sequence _ | Table _) ->
      uneditable Operator_authority_is_not_a_boolean

let edit text = function
  | Add_source { source_id; fields } -> edit_collection text Sources source_id (Add fields)
  | Replace_source { source_id; fields } -> edit_collection text Sources source_id (Replace fields)
  | Remove_source { source_id } -> edit_collection text Sources source_id Remove
  | Add_record { source_id; fields } -> edit_collection text Records source_id (Add fields)
  | Replace_record { source_id; fields } -> edit_collection text Records source_id (Replace fields)
  | Remove_record { source_id } -> edit_collection text Records source_id Remove
  | Add_webhook { webhook_id; fields } -> edit_webhooks text webhook_id (Add fields)
  | Replace_webhook { webhook_id; fields } -> edit_webhooks text webhook_id (Replace fields)
  | Remove_webhook { webhook_id } -> edit_webhooks text webhook_id Remove
  | Set_enabled { enabled } -> edit_enabled text ~enabled
  | Set_binding_string { key; value } -> edit_binding_string text ~key ~value
  | Set_run_id { run_id } -> edit_run_id text ~run_id
  | Set_operator_authority { operator_authority } -> edit_operator_authority text ~operator_authority

(* ── what a refusal says ─────────────────────────────────────────────── *)

let refusal_code = function
  | Invalid_request _ -> "invalid_request"
  | No_such_source _ -> "no_such_source"
  | Source_exists _ -> "source_exists"
  | No_such_record _ -> "no_such_record"
  | Record_exists _ -> "record_exists"
  | No_such_webhook _ -> "no_such_webhook"
  | Webhook_exists _ -> "webhook_exists"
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
  | Binding_setting_is_not_a_string -> "the binding setting is not a string"
  | Webhooks_is_an_inline_array_with_entries ->
      "webhooks is an inline array with entries; write each entry as [[webhooks]]"
  | Webhooks_is_not_an_array -> "webhooks is not an array"
  | Webhook_entry_without_a_one_line_id ->
      "a webhooks entry has no id written as a one-line string"
  | Webhook_entries_share_an_id -> "two webhooks entries share an id"
  | Operator_authority_is_not_a_boolean -> "operator_authority is not a boolean"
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
  | No_such_webhook webhook_id -> Printf.sprintf "webhooks holds no entry with id %S" webhook_id
  | Webhook_exists webhook_id -> Printf.sprintf "webhooks already holds an entry with id %S" webhook_id
  | Uneditable_form reason -> uneditable_message reason
