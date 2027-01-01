(* One binding.sources or binding.records entry put into or taken out of a
   declaration text (docs/guides/lane-declaration-editor.md). Every text the
   edit answers is read back with the loader's parser and judged here by a
   reading of its own, not by the module's. *)
open Alcotest
module Edit = Lane_addon_binding_edit
module Editor = Toml_line_editor

(* ── an independent reading of a text ────────────────────────────────── *)

let rec json_of = function
  | Otoml.TomlString value -> `String value
  | Otoml.TomlInteger value -> `Int value
  | Otoml.TomlFloat value -> `Float value
  | Otoml.TomlBoolean value -> `Bool value
  | Otoml.TomlOffsetDateTime value | Otoml.TomlLocalDateTime value
  | Otoml.TomlLocalDate value | Otoml.TomlLocalTime value -> `String ("moment " ^ value)
  | Otoml.TomlArray values | Otoml.TomlTableArray values -> `List (List.map json_of values)
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields ->
      `Assoc (List.sort compare (List.map (fun (key, value) -> key, json_of value) fields))

let read text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> json_of document
  | Error message -> failf "the text does not parse: %s\n%s" message text

let show json = Yojson.Safe.to_string json
let member key = function `Assoc fields -> List.assoc_opt key fields | _ -> None
let sources text =
  match Option.bind (member "binding" (read text)) (member "sources") with
  | Some (`List entries) -> entries
  | Some other -> failf "binding.sources is %s" (show other)
  | None -> failf "the text has no binding.sources:\n%s" text
(* The document with binding.<key> taken out: what an edit must leave alone. *)
let outside_binding key text =
  match read text with
  | `Assoc root ->
      `Assoc (List.map (fun (name, value) -> match name, value with
        | "binding", `Assoc binding -> name, `Assoc (List.remove_assoc key binding)
        | _ -> name, value) root)
  | other -> other
let outside_sources = outside_binding "sources"
let outside_records = outside_binding "records"
let lines text = fst (Editor.split_lines text)

let entry id fields = `Assoc (List.sort compare (("source_id", `String id) :: fields))
let lane_output_fields =
  [ "kind", Editor.String "lane_output"; "installation_id", Editor.String "producer";
    "output_id", Editor.String "hello"; "selection", Editor.String "latest_completed" ]
let lane_output_entry id =
  entry id [ "kind", `String "lane_output"; "installation_id", `String "producer";
             "output_id", `String "hello"; "selection", `String "latest_completed" ]
let add id = Edit.Add_source { source_id = id; fields = lane_output_fields }
let replace id = Edit.Replace_source { source_id = id; fields = lane_output_fields }
let remove id = Edit.Remove_source { source_id = id }

let edited label text change =
  match Edit.edit text change with
  | Ok result -> result
  | Error refusal -> failf "%s: refused: %s" label (Edit.refusal_message refusal)

let check_json label expected actual = check string label (show expected) (show actual)
let check_sources label expected text = check_json label (`List expected) (`List (sources text))
let records text =
  match Option.bind (member "binding" (read text)) (member "records") with
  | Some (`List entries) -> entries
  | Some other -> failf "binding.records is %s" (show other)
  | None -> failf "the text has no binding.records:\n%s" text
let check_records label expected text = check_json label (`List expected) (`List (records text))

(* Every line of [original] except [dropped] stands in [result] in the same order. *)
let check_lines_kept label ?(dropped = []) original result =
  let rec kept original result = match original, result with
    | [], _ -> true
    | line :: rest, _ when List.mem line dropped -> kept rest result
    | _ :: _, [] -> false
    | line :: rest, other :: after ->
        if String.equal line other then kept rest after else kept original after in
  check bool (label ^ ": the other lines stand as they were") true (kept (lines original) (lines result))

let head = "id = \"consumer\"\nrun_id = \"world\"\nmanifest_path = \"package/lane.toml\"\n"
let toml_entry id body = "[[binding.sources]]\nsource_id = \"" ^ id ^ "\"\n" ^ body
let toml_record id body = "[[binding.records]]\nsource_id = \"" ^ id ^ "\"\n" ^ body

let board_fields =
  [ "kind", Editor.String "board"; "visibilities", Editor.String_list [ "public"; "internal" ] ]
let board_entry id =
  entry id [ "kind", `String "board"; "visibilities", `List [ `String "public"; `String "internal" ] ]
let add_record id = Edit.Add_record { source_id = id; fields = board_fields }
let replace_record id = Edit.Replace_record { source_id = id; fields = board_fields }
let remove_record id = Edit.Remove_record { source_id = id }

(* ── texts that are edited ───────────────────────────────────────────── *)

let sources_before text =
  match Option.bind (member "binding" (read text)) (member "sources") with
  | Some (`List entries) -> entries
  | Some _ | None -> []
(* A text with no binding.sources at all gains the empty key the loader asks for. *)
let document_with_a_sources_key text =
  match read text with
  | `Assoc root ->
      let binding = match List.assoc_opt "binding" root with Some (`Assoc fields) -> fields | _ -> [] in
      let binding = if List.mem_assoc "sources" binding then binding
        else List.sort compare (("sources", `List []) :: binding) in
      `Assoc (List.sort compare (("binding", `Assoc binding) :: List.remove_assoc "binding" root))
  | other -> other

let add_then_remove label text =
  let added = edited (label ^ ": add") text (add "probe") in
  check_sources (label ^ ": the entry is the last one") (sources_before text @ [lane_output_entry "probe"]) added;
  check_json (label ^ ": nothing outside binding.sources changed") (outside_sources text) (outside_sources added);
  let removed = edited (label ^ ": remove") added (remove "probe") in
  check_json (label ^ ": added and removed, the text reads as it did") (document_with_a_sources_key text) (read removed);
  added, removed

let test_an_empty_inline_array_becomes_entries () =
  let text = head ^ "\n[binding]\n# why this binding exists\nsources = []  # none yet\nlanguage = \"ko\"\n" in
  let added, removed = add_then_remove "sources = []" text in
  check_lines_kept "sources = []" ~dropped:["sources = []  # none yet"] text added;
  check bool "the comment above the key stays" true (List.mem "# why this binding exists" (lines added));
  check bool "the removed text is not the original bytes: the empty array moved" false (String.equal removed text);
  check bool "the emptied sources key is written on one line" true (List.mem "sources = []" (lines removed));
  let plain = head ^ "\n[binding]\nsources = []\n" in
  let _, plain_removed = add_then_remove "plain sources = []" plain in
  check string "plain [binding]\\nsources = []\\n round-trips byte for byte" plain plain_removed;
  let multiline = head ^ "\n[binding]\nsources = [\n]\nlanguage = \"ko\"\n" in
  let _, multi_removed = add_then_remove "a multi-line empty array" multiline in
  check bool "a multi-line empty array collapses to one line after round-trip" true
    (List.mem "sources = []" (lines multi_removed))

let test_entries_are_added_beside_entries () =
  let text = head ^ "\n[binding]\nlanguage = \"ko\"\n\n# the first input\n"
    ^ toml_entry "first" "kind = \"msx_capture\"\n"
    ^ "\n[[binding.records]]\nsource_id = \"board\"\nkind = \"board\"\nvisibilities = [\"public\"]\n\n[tool_hooks]\nx = 1\n" in
  let added, removed = add_then_remove "entries with records and a table after" text in
  check_lines_kept "entries with records and a table after" text added;
  check string "added and removed, the bytes are the original" text removed

let test_a_text_without_a_binding_header () =
  let bare = head in
  let added = edited "no binding at all" bare (add "probe") in
  check_sources "no binding at all: the entry is there" [lane_output_entry "probe"] added;
  let entries_only = head ^ "\n" ^ toml_entry "only" "kind = \"msx_capture\"\n" in
  let removed = edited "entries without a header: remove the last" entries_only (remove "only") in
  check_sources "the loader still finds an empty sources key" [] removed;
  check bool "a [binding] header was written for it" true (List.mem "[binding]" (lines removed));
  check bool "and sources = [] is on one line" true (List.mem "sources = []" (lines removed));
  let beside_records = head ^ "\n" ^ toml_entry "only" "kind = \"msx_capture\"\n"
    ^ "\n" ^ toml_record "board" "kind = \"board\"\nvisibilities = [\"public\"]\n" in
  let removed_beside = edited "entries beside records without a header" beside_records (remove "only") in
  check_sources "sources is emptied under a new [binding] header" [] removed_beside;
  check bool "a [binding] header is added rather than a top-level dotted key" true
    (List.mem "[binding]" (lines removed_beside) && List.mem "sources = []" (lines removed_beside));
  check_sources "a subsequent add still succeeds" [ lane_output_entry "again" ]
    (edited "add again after emptying beside records" removed_beside (add "again"))

let test_replace_is_the_whole_entry () =
  let text = head ^ "\n[binding]\n\n# about the input\n"
    ^ toml_entry "input" "kind = \"snapshot_file\"\npath = \"x.json\"  # where\n" in
  let replaced = edited "another kind" text (replace "input") in
  check_sources "the entry holds the request's fields and nothing else" [lane_output_entry "input"] replaced;
  check bool "the comment above the entry stays" true (List.mem "# about the input" (lines replaced));
  let moved = edited "another producer" replaced
    (Edit.Replace_source { source_id = "input"; fields =
       [ "kind", Editor.String "lane_output"; "installation_id", Editor.String "other";
         "selection", Editor.String "latest_completed" ] }) in
  check_sources "the wire is moved and the output it no longer names is gone"
    [ entry "input" [ "kind", `String "lane_output"; "installation_id", `String "other";
                      "selection", `String "latest_completed" ] ] moved;
  check string "the values the entry already holds leave the bytes alone" replaced
    (edited "the same values" replaced (replace "input"));
  check string "and so do the same values in another order" replaced
    (edited "the same values reordered" replaced
       (Edit.Replace_source { source_id = "input"; fields = List.rev lane_output_fields }));
  (* A text the line editor did not write: it would spell these values another
     way, so only a text that is not rewritten comes back byte for byte. *)
  let by_hand = head ^ "\n[binding]\n\n[[binding.sources]]\nsource_id = 'input'\nkind = 'lane_output'" in
  check string "a text written by hand is answered as it was given" by_hand
    (edited "the same values, spelled by hand" by_hand
       (Edit.Replace_source { source_id = "input"; fields = [ "kind", Editor.String "lane_output" ] }))

let test_values_keep_their_kind () =
  let text = head ^ "\n[binding]\nsources = []\n" in
  let added = edited "typed fields" text
    (Edit.Add_source { source_id = "typed"; fields =
       [ "kind", Editor.String "x"; "count", Editor.Int 3; "ratio", Editor.Float 30.0; "on", Editor.Bool true ] }) in
  check_sources "an integer, a float and a boolean are written as such"
    [ entry "typed" [ "kind", `String "x"; "count", `Int 3; "ratio", `Float 30.0; "on", `Bool true ] ] added;
  let elsewhere = head ^ "ratio = nan\nsince = 2026-12-06\n\n[binding]\nsources = []\n" in
  ignore (edited "a nan and a date elsewhere do not stop the edit" elsewhere (add "probe"));
  (* The loader's JSON tells 0.0 from -0.0, so a replacement with the other is a change. *)
  let zero = head ^ "\n[binding]\n\n" ^ toml_entry "z" "ratio = 0.0\n" in
  let negative = edited "minus zero" zero
    (Edit.Replace_source { source_id = "z"; fields = [ "ratio", Editor.Float (-0.0) ] }) in
  check_sources "minus zero is written, not taken for the zero the entry held"
    [ entry "z" [ "ratio", `Float (-0.0) ] ] negative

let test_line_endings () =
  let no_newline = head ^ "\n[binding]\nsources = []" in
  let added = edited "no trailing newline" no_newline (add "probe") in
  check bool "the result ends with a newline" true (String.ends_with ~suffix:"\n" added);
  let crlf = String.concat "\r\n" (String.split_on_char '\n' (head ^ "\n[binding]\nsources = []\n")) in
  check_sources "a CRLF text is edited and still read" [lane_output_entry "probe"] (edited "CRLF" crlf (add "probe"))

let test_string_arrays_are_written_on_one_line () =
  let text = head ^ "\n[binding]\nsources = []\n" in
  let added = edited "string arrays" text
    (Edit.Add_source { source_id = "typed"; fields =
       [ "kind", Editor.String "x"; "paths", Editor.String_list [ "lib/"; "a \"b\"" ];
         "none", Editor.String_list [] ] }) in
  check_sources "an array of strings is written as one"
    [ entry "typed" [ "kind", `String "x"; "paths", `List [ `String "lib/"; `String "a \"b\"" ];
                      "none", `List [] ] ] added;
  check bool "on one line" true (List.mem {|paths = ["lib/", "a \"b\""]|} (lines added));
  check bool "and an empty one as []" true (List.mem "none = []" (lines added))

(* ── binding.records ───────────────────────────────────────────────────── *)

let with_records = head ^ "\n[binding]\nlanguage = \"ko\"\n\n" ^ toml_entry "first" "kind = \"msx_capture\"\n"
  ^ "\n" ^ toml_record "board" "kind = \"board\"\nvisibilities = [\"public\"]\n"
  ^ "\n[tool_hooks]\nx = 1\n"
let public_board = entry "board" [ "kind", `String "board"; "visibilities", `List [ `String "public" ] ]

let test_records_are_added_and_removed () =
  let added = edited "add a record" with_records (add_record "quiz") in
  check_records "the grant is the last one" [ public_board; board_entry "quiz" ] added;
  check_json "nothing outside binding.records changed" (outside_records with_records) (outside_records added);
  check_lines_kept "add a record" with_records added;
  check string "added and removed, the bytes are the original" with_records
    (edited "remove the added record" added (remove_record "quiz"));
  let emptied = edited "remove the last record" with_records (remove_record "board") in
  check_records "an emptied records is written as an empty array" [] emptied;
  check_json "binding.sources is as it was" (`List (sources with_records)) (`List (sources emptied));
  check bool "the grant's header is gone" false (List.mem "[[binding.records]]" (lines emptied));
  check bool "the emptied records key is written on one line" true (List.mem "records = []" (lines emptied));
  let plain_records = head ^ "\n[binding]\nsources = []\nrecords = []\n" in
  let added_plain = edited "plain records = []: add" plain_records (add_record "board") in
  let removed_plain = edited "plain records = []: remove" added_plain (remove_record "board") in
  check string "plain records = [] round-trips byte for byte" plain_records removed_plain;
  let inline = head ^ "\n[binding]\nsources = []\nrecords = []  # none yet\n" in
  let filled = edited "records = []" inline (add_record "board") in
  check_records "the empty array becomes entries" [ board_entry "board" ] filled;
  check bool "sources = [] stays" true (List.mem "sources = []" (lines filled));
  let bare = edited "no records key at all" head (add_record "board") in
  check_records "the grant is there" [ board_entry "board" ] bare

let test_a_record_replacement_is_the_whole_grant () =
  let wiki = edited "a board grant becomes a wiki grant" with_records
    (Edit.Replace_record { source_id = "board"; fields = [ "kind", Editor.String "wiki" ] }) in
  check_records "visibilities is gone with the kind it served" [ entry "board" [ "kind", `String "wiki" ] ] wiki;
  check_json "binding.sources is as it was" (`List (sources with_records)) (`List (sources wiki));
  let repository = head ^ "\n[binding]\nsources = []\n\n" ^ toml_record "repo"
    "kind = \"repository\"\nrepository_id = \"masc\"\npaths = [\n  \"lib/\",\n  \"docs/\",\n]  # granted\nnote = \"old\"\n" in
  let narrowed = Edit.Replace_record { source_id = "repo"; fields =
    [ "kind", Editor.String "repository"; "repository_id", Editor.String "masc";
      "paths", Editor.String_list [ "lib/" ] ] } in
  let replaced = edited "a multi-line array narrowed" repository narrowed in
  check_records "the grant holds the request's fields and nothing else"
    [ entry "repo" [ "kind", `String "repository"; "repository_id", `String "masc";
                     "paths", `List [ `String "lib/" ] ] ] replaced;
  check bool "the array is one line, the comment after its bracket kept" true
    (List.mem {|paths = ["lib/"]  # granted|} (lines replaced));
  check bool "no line of the old array is left" false (List.mem {|  "docs/",|} (lines replaced));
  check string "the values the grant already holds leave the bytes alone" replaced
    (edited "the same values" replaced narrowed)

(* ── texts that are refused ──────────────────────────────────────────── *)

let check_refusal label expected text change =
  match Edit.edit text change with
  | Error refusal when refusal = expected -> ()
  | Error refusal -> failf "%s: refused for another reason: %s" label (Edit.refusal_message refusal)
  | Ok result -> failf "%s: edited, but should be refused:\n%s" label result
let check_form label reason text change = check_refusal label (Edit.Uneditable_form reason) text change

let test_the_four_conditions () =
  check_form "an open value" Edit.Text_does_not_parse (head ^ "[binding]\nsources = [\n") (add "a");
  check_form "a byte order mark" Edit.Text_does_not_parse ("\xEF\xBB\xBF" ^ head ^ "[binding]\nsources = []\n") (add "a");
  (* The loader's parser reads a basic string continued over a line break with
     a backslash; the line editor counts the bracket on its second line as an
     array left open. *)
  check_form "a value the line editor reads as open" Edit.Value_left_open
    (head ^ "note = \"first \\\n[ second\"\n\n[binding]\nsources = []\n") (add "a");
  check_form "a dotted key" Edit.Binding_set_by_a_top_level_key (head ^ "binding.sources = []\n") (add "a");
  check_form "an inline table" Edit.Binding_set_by_a_top_level_key (head ^ "binding = { sources = [] }\n") (add "a");
  check_form "an inline table beside entries" Edit.Binding_set_by_a_top_level_key
    (head ^ "binding = { language = \"ko\" }\n\n" ^ toml_entry "a" "kind = \"msx_capture\"\n") (remove "a");
  check_form "binding is an array of tables" Edit.Binding_is_not_a_table (head ^ "[[binding]]\nlanguage = \"ko\"\n") (add "a");
  let inline_entries = head ^ "[binding]\nsources = [{ source_id = \"a\", kind = \"msx_capture\" }]\n" in
  check_form "an inline array with entries: add" Edit.Sources_is_an_inline_array_with_entries inline_entries (add "b");
  check_form "an inline array with entries: remove what it holds" Edit.Sources_is_an_inline_array_with_entries
    inline_entries (remove "a");
  check_form "a standard table at the path" Edit.Sources_is_not_an_array (head ^ "[binding.sources]\nx = 1\n") (add "a");
  check_form "an entry without an id" Edit.Entry_without_a_one_line_source_id
    (head ^ "[[binding.sources]]\nkind = \"msx_capture\"\n") (add "a");
  check_form "an id that is not written on one line" Edit.Entry_without_a_one_line_source_id
    (head ^ "[[binding.sources]]\nsource_id = \"\"\"\na\"\"\"\n") (add "b");
  (* The parser reads no entry from a header with no body. An entry appended
     beside it would be one this could not take out again. *)
  check_form "a header with no body" Edit.Entry_without_a_one_line_source_id
    (head ^ "[binding]\n[[binding.sources]]\n") (add "a");
  check_form "two entries with one id" Edit.Entries_share_a_source_id
    (head ^ toml_entry "a" "kind = \"msx_capture\"\n" ^ toml_entry "a" "kind = \"dos_capture\"\n") (replace "a")

let source_entries text =
  match Otoml.Parser.from_string_result text with
  | Ok document -> (match Option.bind (member "binding" (json_of document)) (member "sources") with
      | Some (`List entries) -> entries
      | Some _ | None -> [])
  | Error _ -> []

(* Stopped by one of the two reasons found only after the lines were changed.
   Which of the two depends on what the line editor happened to write. *)
let check_stopped_after_the_edit label text change =
  match Edit.edit text change with
  | Ok result -> failf "%s: edited, but should be refused:\n%s" label result
  | Error refusal ->
      check bool (label ^ ": " ^ Edit.refusal_message refusal) true
        (refusal = Edit.Uneditable_form Edit.Edited_text_does_not_parse
         || refusal = Edit.Uneditable_form Edit.Edited_text_reads_differently)

let detached = head ^ "\n[binding]\n\n" ^ toml_entry "a" "kind = \"msx_capture\"\n"
  ^ "\n[tool_hooks]\nx = 1\n\n[binding.sources.extra]\nk = 1\n"

(* These texts pass the four conditions. Here the line editor writes a text
   that parses but no longer says what was asked; only the comparison after
   the edit stops it. Take that comparison out of [Edit.edit] and these edits
   are answered [Ok]. *)
let test_the_comparison_after_the_edit () =
  (match Editor.upsert_table_array_entry detached ~path:"binding.sources" ~id_key:"source_id" ~id:"new"
           ~fields:(List.map (fun (key, value) -> key, Some value) lane_output_fields) with
   | Ok alone ->
       check bool "the line editor alone answers a text that parses, with the sub-table moved to the new entry" true
         (List.exists (fun entry -> member "source_id" entry = Some (`String "new") && member "extra" entry <> None)
            (source_entries alone))
   | Error _ -> fail "the line editor refused the detached sub-table; this fixture no longer shows the hazard");
  check_form "a sub-table that stands after another table: add" Edit.Edited_text_reads_differently detached (add "new");
  (* Not a sub-table: the line editor writes a control character as an escape,
     and the loader's parser reads that escape together with the hex digits
     after it. *)
  check_stopped_after_the_edit "a control character followed by four hex digits"
    (head ^ "\n[binding]\nsources = []\n")
    (Edit.Add_source { source_id = "c"; fields = [ "kind", Editor.String "\001abcd" ] })

(* A key the request sets or drops is a table in the text: a header under it,
   or a dotted key that starts with it. The line editor cannot write or drop
   that key on one line, so it refuses before anything is changed. Before it
   did, it wrote [sources = []] or [extra = "x"] beside the table, a text the
   parser refuses, or dropped nothing and left the comparison to stop it. *)
let test_a_key_held_as_a_table_is_refused_by_the_line_editor () =
  (* Taking out the last entry leaves [binding.sources.extra] standing, so
     binding.sources is a table there, and [sources = []] cannot be written. *)
  check_form "remove beside a detached sub-table" Edit.Line_editor_refused detached (remove "a");
  let nested = head ^ "\n[binding]\n\n" ^ toml_entry "a" "kind = \"msx_capture\"\n\n[binding.sources.extra]\nk = 1\n" in
  check_form "an entry with a sub-table: replace" Edit.Line_editor_refused nested (replace "a");
  check_form "a field named as the entry's sub-table" Edit.Line_editor_refused nested
    (Edit.Replace_source { source_id = "a"; fields = [ "kind", Editor.String "msx_capture"; "extra", Editor.String "x" ] });
  let with_items = head ^ "\n[binding]\n\n" ^ toml_entry "a" "kind = \"msx_capture\"\n\n[[binding.sources.items]]\nk = 1\n" in
  check_form "an entry with a nested array of tables: replace" Edit.Line_editor_refused with_items (replace "a");
  let dotted = head ^ "\n[binding]\n\n" ^ toml_entry "a" "kind = \"msx_capture\"\nmeta.x = 1\n" in
  check_form "an entry with a dotted key: replace" Edit.Line_editor_refused dotted (replace "a")

let test_the_id_is_judged_after_the_form () =
  let text = head ^ "\n[binding]\n\n" ^ toml_entry "held" "kind = \"msx_capture\"\n" in
  check_refusal "add an id the text holds" (Edit.Source_exists "held") text (add "held");
  check_refusal "replace an id the text does not hold" (Edit.No_such_source "absent") text (replace "absent");
  check_refusal "remove an id the text does not hold" (Edit.No_such_source "absent") text (remove "absent");
  let inline_entries = head ^ "[binding]\nsources = [{ source_id = \"held\", kind = \"msx_capture\" }]\n" in
  check_form "a text that is not edited answers its form, whatever the id" Edit.Sources_is_an_inline_array_with_entries
    inline_entries (add "held");
  let open_value = text ^ "\n[notes]\ntext = \"first \\\n[ second\"\n" in
  check_form "so does one the line editor reads as open: an id it holds" Edit.Value_left_open open_value (add "held");
  check_form "and an id it does not hold" Edit.Value_left_open open_value (remove "absent");
  check (list string) "each refusal has its code"
    [ "invalid_request"; "no_such_source"; "source_exists"; "no_such_record"; "record_exists";
      "no_such_webhook"; "webhook_exists"; "uneditable_form" ]
    (List.map Edit.refusal_code
       [ Edit.Invalid_request "x"; Edit.No_such_source "x"; Edit.Source_exists "x";
         Edit.No_such_record "x"; Edit.Record_exists "x"; Edit.No_such_webhook "x";
         Edit.Webhook_exists "x"; Edit.Uneditable_form Edit.Text_does_not_parse ])

let test_records_are_refused_by_their_own_form () =
  check_form "records as an inline array with entries" Edit.Records_is_an_inline_array_with_entries
    (head ^ "[binding]\nsources = []\nrecords = [{ source_id = \"a\", kind = \"wiki\" }]\n") (add_record "b");
  check_form "a standard table at binding.records" Edit.Records_is_not_an_array
    (head ^ "[binding.records]\nx = 1\n") (add_record "a");
  check_form "a grant without an id" Edit.Record_entry_without_a_one_line_source_id
    (head ^ "[[binding.records]]\nkind = \"wiki\"\n") (add_record "a");
  check_form "two grants with one id" Edit.Record_entries_share_a_source_id
    (head ^ toml_record "a" "kind = \"wiki\"\n" ^ toml_record "a" "kind = \"wiki\"\n") (replace_record "a");
  check_refusal "add a grant id the text holds" (Edit.Record_exists "board") with_records (add_record "board");
  check_refusal "replace a grant id the text does not hold" (Edit.No_such_record "absent") with_records
    (replace_record "absent");
  check_refusal "remove a grant id the text does not hold" (Edit.No_such_record "absent") with_records
    (remove_record "absent");
  check_refusal "a source's id names no grant" (Edit.No_such_record "first") with_records (remove_record "first");
  check_refusal "and a grant's id names no source" (Edit.No_such_source "board") with_records (remove "board");
  (* Only the array a change names is judged: a source is added beside grants
     written inline. *)
  let inline_records = head ^ "[binding]\nsources = []\nrecords = [{ source_id = \"a\", kind = \"wiki\" }]\n" in
  check_sources "a source beside inline grants" [ lane_output_entry "probe" ]
    (edited "a source beside inline grants" inline_records (add "probe"))

(* ── root-table keys ─────────────────────────────────────────────────── *)

let test_binding_setting () =
  let key = "repository_file_versions" in
  let setting value = Edit.Set_binding_string { key; value } in
  let source = head ^ "[binding]\nlanguage = 'ko'\nsources = []\n"
    ^ "[[binding.records]]\nsource_id = 'docs'\nkind = 'repository'\npaths = ['docs/']\n" in
  let check_setting text value =
    let updated = edited "set binding string" text (setting value) in
    check bool "only this setting changed" true
      (outside_binding key updated = outside_binding key text);
    check bool "one string in binding" true
      (Option.bind (member "binding" (read updated)) (member key) = Some (`String value));
    updated in
  let chosen = check_setting source "last_read" in
  let restored = check_setting chosen "all" in
  ignore (check_setting restored "one \"value\"\n[another table]");
  let conflict = head ^ "[binding]\nrepository_file_versions = ['all']\n" in
  check bool "does not replace another type" true
    (Edit.edit conflict (setting "all") = Error (Edit.Uneditable_form Edit.Binding_setting_is_not_a_string));
  List.iter (fun key ->
      check bool "only a package setting can be edited" true
        (Result.is_error (Edit.edit source (Edit.Set_binding_string { key; value = "x" }))))
    [""; "sources"; "records"; "other.key"; "records[0]"; "timezone\n[another]"]

let test_set_enabled () =
  let commented = "# header comment\n" ^ head ^ "\n[binding]\nenabled = true\nsources = []\n" in
  check string "absent enabled set to true leaves bytes alone" commented
    (edited "absent + true" commented (Edit.Set_enabled { enabled = true }));
  let disabled = edited "absent + false" commented (Edit.Set_enabled { enabled = false }) in
  check bool "enabled = false is inserted at root" true (member "enabled" (read disabled) = Some (`Bool false));
  check bool "leading comment stays" true (List.mem "# header comment" (lines disabled));
  check bool "nested binding.enabled is untouched" true
    (Option.bind (member "binding" (read disabled)) (member "enabled") = Some (`Bool true));
  let with_flag = head ^ "enabled = true  # temporarily on\n\n[binding]\nsources = []\n" in
  check string "present true set to true leaves bytes alone" with_flag
    (edited "true -> true" with_flag (Edit.Set_enabled { enabled = true }));
  let flipped_off = edited "true -> false" with_flag (Edit.Set_enabled { enabled = false }) in
  check bool "replaces in place keeping trailing comment" true
    (List.mem "enabled = false  # temporarily on" (lines flipped_off));
  let flipped_on = edited "false -> true" flipped_off (Edit.Set_enabled { enabled = true }) in
  check string "flipping back restores the original bytes" with_flag flipped_on;
  (* Root edits do not require [binding] arrays to be in editable form. *)
  let inline_sources = head ^ "binding.sources = [{ source_id = \"a\", kind = \"msx_capture\" }]\n" in
  let disabled_inline = edited "beside top-level inline binding" inline_sources
    (Edit.Set_enabled { enabled = false }) in
  check bool "succeeds beside uneditable binding" true
    (member "enabled" (read disabled_inline) = Some (`Bool false));
  check_form "string enabled is refused" Edit.Enabled_is_not_a_boolean
    (head ^ "enabled = \"false\"\n") (Edit.Set_enabled { enabled = false });
  check_form "integer enabled is refused" Edit.Enabled_is_not_a_boolean
    (head ^ "enabled = 1\n") (Edit.Set_enabled { enabled = true });
  check_form "table enabled is refused" Edit.Enabled_is_not_a_boolean
    (head ^ "\n[enabled]\nx = 1\n") (Edit.Set_enabled { enabled = false });
  check_form "unparsable text is refused" Edit.Text_does_not_parse
    "id = [\n" (Edit.Set_enabled { enabled = true });
  check_form "a byte order mark is refused" Edit.Text_does_not_parse
    ("\xEF\xBB\xBF" ^ head) (Edit.Set_enabled { enabled = false });
  check_form "an open value is refused" Edit.Value_left_open
    (head ^ "note = \"first \\\n[ second\"\n") (Edit.Set_enabled { enabled = true })

let test_set_run_id () =
  let text = "id = \"consumer\"\nrun_id = \"world\"  # bundle\nmanifest_path = \"package/lane.toml\"\n\n[binding]\nsources = []\n" in
  check string "same run_id leaves bytes alone" text
    (edited "same run_id" text (Edit.Set_run_id { run_id = "world" }));
  let single_quoted = "id = \"consumer\"\nrun_id = 'world'\n" in
  check string "same run_id written with single quotes leaves bytes alone" single_quoted
    (edited "same single-quoted run_id" single_quoted (Edit.Set_run_id { run_id = "world" }));
  let moved = edited "move run_id" text (Edit.Set_run_id { run_id = "next" }) in
  check bool "updates in place keeping trailing comment" true
    (List.mem "run_id = \"next\"  # bundle" (lines moved));
  let escaped_value = {|a "b" \c|} in
  let escaped = edited "escape run_id" text (Edit.Set_run_id { run_id = escaped_value }) in
  check bool "escapes quotes and backslashes cleanly" true
    (member "run_id" (read escaped) = Some (`String escaped_value));
  check bool "keeps trailing comment with escapes" true
    (List.mem {|run_id = "a \"b\" \\c"  # bundle|} (lines escaped));
  let uneditable_binding = "id = \"consumer\"\nrun_id = \"world\"\n\n[[binding.sources]]\nkind = \"msx_capture\"\n" in
  let moved_inline = edited "beside entry without source_id" uneditable_binding
    (Edit.Set_run_id { run_id = "other" }) in
  check bool "succeeds beside uneditable binding.sources" true
    (member "run_id" (read moved_inline) = Some (`String "other"));
  check_refusal "direct blank run_id is invalid_request"
    (Edit.Invalid_request "change.run_id must not be blank") text (Edit.Set_run_id { run_id = "   " });
  check_form "missing run_id is refused" Edit.Run_id_is_not_a_string
    "id = \"consumer\"\n" (Edit.Set_run_id { run_id = "next" });
  check_form "non-string run_id is refused" Edit.Run_id_is_not_a_string
    "id = \"consumer\"\nrun_id = 42\n" (Edit.Set_run_id { run_id = "next" });
  check_form "table run_id is refused" Edit.Run_id_is_not_a_string
    "id = \"consumer\"\n\n[run_id]\nx = 1\n" (Edit.Set_run_id { run_id = "next" });
  check_form "unparsable text is refused" Edit.Text_does_not_parse
    "id = [\n" (Edit.Set_run_id { run_id = "next" });
  check_form "an open value is refused" Edit.Value_left_open
    (head ^ "note = \"first \\\n[ second\"\n") (Edit.Set_run_id { run_id = "next" })

let test_edited_order_keys_keep_distinct_events () =
  let original = head ^ {|
[[webhooks]]
id = "shop"
protocol = "hmac_sha256_v1"
identity = { kind = "installation" }
direction = "inbound"
output_id = "order"
secret_name = "inbound_key"
event_key = ["/order ", "/order\n/tenant", "/status\r\n/label"]
deliver_when = { "/status\r\n/label" = "paid\r\nold" }
|} in
  let fields = `Assoc [
    "direction", `String "inbound"; "output_id", `String "order";
    "protocol", `String "hmac_sha256_v1"; "secret_name", `String "inbound_key";
    "identity", `Assoc ["kind", `String "installation"];
    "turn_context", `List [`String "/order "; `String "/status\r\n/label"];
    "event_key", `List [`String "/order "; `String "/order\n/tenant";
                        `String "/status\r\n/label"; `String "/amount"];
    "deliver_when", `Assoc ["/status\r\n/label", `String "paid\r\nnew";
                            "/amount", `Assoc ["gte", `Int 50_000]]] in
  let request = `Assoc [
    "source_text", `String original;
    "change", `Assoc ["kind", `String "replace_webhook"; "webhook_id", `String "shop"; "fields", fields]] in
  let saved = match Edit.request_of_json request with
    | Ok { source_text; change } -> edited "add an amount and edit the label" source_text change
    | Error refusal -> fail (Edit.refusal_message refusal) in
  let connection =
    match Lane_webhook_config.parse (Yojson.Safe.Util.member "webhooks" (read saved)) with
    | Ok [connection] -> connection
    | Ok _ -> fail "expected one edited connection"
    | Error message -> fail message in
  let key = match connection.event_key with
    | Some key -> key
    | None -> fail "editing the condition removed the order identity" in
  let order id label amount = `Assoc [
    "order ", `Int id; "order", `String "shared"; "order\n", `Assoc ["tenant", `Int 7];
    "status\r\n", `Assoc ["label", `String label]; "amount", `Int amount] in
  let passes = Lane_webhook_condition.holds connection.deliver_when in
  let paid id = order id "paid\r\nnew" 50_000 in
  let fields = match connection.turn_context with
    | None -> fail "the edit lost the event fields"
    | Some context ->
        match Lane_webhook_turn_context.project context ~event:None ~payload:(paid 42) with
        | Local facts -> Yojson.Safe.Util.member "fields" facts
        | Observe_pull _ -> fail "local fields cannot authorize a public lookup" in
  check bool "the saved field picks the exact order"
    true (Yojson.Safe.Util.member "/order " fields = `Int 42);
  check bool "the saved field retains the selected allowed value"
    true (Yojson.Safe.Util.member "/status\r\n/label" fields = `String "paid\r\nnew");
  check bool "threshold and original line endings" true (passes (paid 42));
  check bool "a different line ending does not match" false (passes (order 42 "paid\nnew" 50_000));
  check bool "a lower amount does not match" false (passes (order 42 "paid\r\nnew" 49_999));
  let event id = match Lane_webhook_event_key.name key (paid id) with
    | Some name -> name
    | None -> fail "the saved paths did not select every part of the order" in
  check bool "the final space identifies two different orders" false (String.equal (event 42) (event 43))

let test_webhooks_are_added_replaced_and_removed () =
  let webhook_entry id fields =
    `Assoc (List.sort compare (("id", `String id) :: fields))
  in
  let webhooks text =
    match member "webhooks" (read text) with
    | Some (`List entries) -> entries
    | Some other -> failf "webhooks is %s" (show other)
    | None -> []
  in
  let inbound_fields =
    [ "identity", Editor.Inline_table [ "kind", Editor.String "installation" ];
      "direction", Editor.String "inbound";
      "output_id", Editor.String "received";
      "protocol", Editor.String "standard_v1";
      "secret_name", Editor.String "inbound_key";
      "timestamp_tolerance_seconds", Editor.Int 300;
      "deliver_when", Editor.Inline_table [ "/review/state", Editor.String "changes_requested" ] ]
  in
  let inbound_json =
    webhook_entry "incoming"
      [ "identity", `Assoc [ "kind", `String "installation" ];
        "direction", `String "inbound";
        "output_id", `String "received";
        "protocol", `String "standard_v1";
        "secret_name", `String "inbound_key";
        "timestamp_tolerance_seconds", `Int 300;
        "deliver_when", `Assoc [ "/review/state", `String "changes_requested" ] ]
  in
  let base = head ^ "\n[binding]\nsources = []\n" in
  let added = edited "add webhook" base
      (Edit.Add_webhook { webhook_id = "incoming"; fields = inbound_fields }) in
  check_json "added webhook entry" (`List [ inbound_json ]) (`List (webhooks added));
  check_lines_kept "unrelated lines stay" base added;
  let condition = `Assoc [
    "/amount", `Assoc ["gte", `Int 50_000]; "/draft", `Bool false;
    "/source", `List [`String "portal"; `String "desk, north"; `String "a\"b"];
    "/status", `String "paid"] in
  let request = `Assoc [
    "source_text", `String added;
    "change", `Assoc [
      "kind", `String "replace_webhook"; "webhook_id", `String "incoming";
      "fields", `Assoc [
        "identity", `Assoc ["kind", `String "installation"];
        "direction", `String "inbound"; "output_id", `String "renamed";
        "protocol", `String "standard_v1"; "secret_name", `String "inbound_key";
        "timestamp_tolerance_seconds", `Int 300; "deliver_when", condition ]]] in
  let changed = match Edit.request_of_json request with
    | Ok {source_text; change} -> edited "replace a webhook with typed conditions" source_text change
    | Error refusal -> fail (Edit.refusal_code refusal) in
  (match webhooks changed with
   | [entry] ->
       check bool "the saved conditions preserve types and each complete alternative" true
         (Option.equal Yojson.Safe.equal (member "deliver_when" entry) (Some condition));
       check bool "the other edit also reached the declaration" true
         (member "output_id" entry = Some (`String "renamed"))
   | _ -> fail "expected exactly one edited connection");
  let replaced_fields =
    [ "identity", Editor.Inline_table [ "kind", Editor.String "keeper"; "keeper", Editor.String "maker" ];
      "direction", Editor.String "inbound";
      "output_id", Editor.String "received";
      "protocol", Editor.String "hmac_sha256_v1";
      "secret_name", Editor.String "maker_key";
      "event_key", Editor.String_list [ "/orderId"; "/status" ] ]
  in
  let replaced = edited "replace webhook drops stale tolerance" added
      (Edit.Replace_webhook { webhook_id = "incoming"; fields = replaced_fields }) in
  let expected_replaced =
    webhook_entry "incoming"
      [ "identity", `Assoc [ "keeper", `String "maker"; "kind", `String "keeper" ];
        "direction", `String "inbound";
        "output_id", `String "received";
        "protocol", `String "hmac_sha256_v1";
        "secret_name", `String "maker_key";
        "event_key", `List [ `String "/orderId"; `String "/status" ] ]
  in
  check_json "replaced webhook entry" (`List [ expected_replaced ]) (`List (webhooks replaced));
  let removed = edited "remove last webhook" replaced (Edit.Remove_webhook { webhook_id = "incoming" }) in
  check string "add then remove last webhook round-trips byte for byte" base removed;
  let inline_empty = head ^ "webhooks = []\n\n[binding]\nsources = []\n" in
  let from_empty = edited "add over webhooks = []" inline_empty
      (Edit.Add_webhook { webhook_id = "incoming"; fields = inbound_fields }) in
  check_json "empty inline array becomes [[webhooks]]" (`List [ inbound_json ]) (`List (webhooks from_empty));
  check_refusal "duplicate webhook id" (Edit.Webhook_exists "incoming") added
      (Edit.Add_webhook { webhook_id = "incoming"; fields = inbound_fields });
  check_refusal "missing webhook id" (Edit.No_such_webhook "missing") base
      (Edit.Remove_webhook { webhook_id = "missing" });
  check_form "inline webhook array with entries is refused" Edit.Webhooks_is_an_inline_array_with_entries
      (head ^ "webhooks = [{ id = \"a\" }]\n") (Edit.Add_webhook { webhook_id = "b"; fields = inbound_fields });
  check_form "non-array webhooks is refused" Edit.Webhooks_is_not_an_array
      (head ^ "webhooks = \"no\"\n") (Edit.Add_webhook { webhook_id = "b"; fields = inbound_fields })

let test_set_operator_authority () =
  let absent = head ^ "\n[binding]\nsources = []\n" in
  check string "absent operator_authority = false leaves text unchanged" absent
      (edited "absent false" absent (Edit.Set_operator_authority { operator_authority = false }));
  let enabled = edited "absent true inserts line" absent (Edit.Set_operator_authority { operator_authority = true }) in
  check bool "operator_authority set to true" true (member "operator_authority" (read enabled) = Some (`Bool true));
  let with_comment = head ^ "operator_authority = true  # host signed\n\n[binding]\nsources = []\n" in
  let disabled = edited "toggle keeps comment" with_comment (Edit.Set_operator_authority { operator_authority = false }) in
  check bool "trailing comment preserved" true (List.mem "operator_authority = false  # host signed" (lines disabled));
  check_form "non-boolean operator_authority is refused" Edit.Operator_authority_is_not_a_boolean
      (head ^ "operator_authority = \"yes\"\n") (Edit.Set_operator_authority { operator_authority = true })

(* ── the request ─────────────────────────────────────────────────────── *)

let test_request () =
  let parse text = Edit.request_of_json (Yojson.Safe.from_string text) in
  check bool "a binding setting is read" true
    (parse {|{"source_text":"t","change":{"kind":"set_binding_string","key":"repository_file_versions","value":"last_read"}}|}
     = Ok { Edit.source_text = "t"; change =
              Edit.Set_binding_string { key = "repository_file_versions"; value = "last_read" } });
  check bool "an addition is read with its fields in order and in their kinds" true
    (parse {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"kind":"lane_output","n":3,"r":1.5,"on":true}}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Add_source { source_id = "a"; fields =
         [ "kind", Editor.String "lane_output"; "n", Editor.Int 3; "r", Editor.Float 1.5; "on", Editor.Bool true ] } });
  check bool "a replacement is read" true
    (parse {|{"source_text":"t","change":{"kind":"replace_source","source_id":"a","fields":{}}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Replace_source { source_id = "a"; fields = [] } });
  check bool "a removal is read" true
    (parse {|{"source_text":"t","change":{"kind":"remove_source","source_id":"a"}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Remove_source { source_id = "a" } });
  check bool "a grant is read with its arrays of strings" true
    (parse {|{"source_text":"t","change":{"kind":"add_record","source_id":"b","fields":{"kind":"board","visibilities":["public","internal"],"paths":[]}}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Add_record { source_id = "b"; fields =
         [ "kind", Editor.String "board"; "visibilities", Editor.String_list [ "public"; "internal" ];
           "paths", Editor.String_list [] ] } });
  check bool "a grant replacement is read" true
    (parse {|{"source_text":"t","change":{"kind":"replace_record","source_id":"b","fields":{}}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Replace_record { source_id = "b"; fields = [] } });
  check bool "a grant removal is read" true
    (parse {|{"source_text":"t","change":{"kind":"remove_record","source_id":"b"}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Remove_record { source_id = "b" } });
  check bool "set_enabled false is read" true
    (parse {|{"source_text":"t","change":{"kind":"set_enabled","enabled":false}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Set_enabled { enabled = false } });
  check bool "set_enabled true is read" true
    (parse {|{"source_text":"t","change":{"kind":"set_enabled","enabled":true}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Set_enabled { enabled = true } });
  check bool "set_run_id is read" true
    (parse {|{"source_text":"t","change":{"kind":"set_run_id","run_id":"next-world"}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Set_run_id { run_id = "next-world" } });
  check bool "set_operator_authority is read" true
    (parse {|{"source_text":"t","change":{"kind":"set_operator_authority","operator_authority":true}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Set_operator_authority { operator_authority = true } });
  check bool "add_webhook reads inline table identity" true
    (parse {|{"source_text":"t","change":{"kind":"add_webhook","webhook_id":"in1","fields":{"identity":{"kind":"keeper","keeper":"maker"},"direction":"inbound","output_id":"received","protocol":"masc_v1","secret_name":"k"}}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Add_webhook { webhook_id = "in1"; fields =
         [ "identity", Editor.Inline_table [ "kind", Editor.String "keeper"; "keeper", Editor.String "maker" ];
           "direction", Editor.String "inbound"; "output_id", Editor.String "received";
           "protocol", Editor.String "masc_v1"; "secret_name", Editor.String "k" ] } });
  check bool "remove_webhook is read" true
    (parse {|{"source_text":"t","change":{"kind":"remove_webhook","webhook_id":"in1"}}|}
     = Ok { Edit.source_text = "t"; change = Edit.Remove_webhook { webhook_id = "in1" } });
  List.iter (fun (label, text) ->
    match parse text with
    | Ok _ -> failf "%s: accepted" label
    | Error refusal -> check string label "invalid_request" (Edit.refusal_code refusal))
    [ "an unknown kind", {|{"source_text":"t","change":{"kind":"put_source","source_id":"a","fields":{}}}|};
      "an unknown key in the request", {|{"source_text":"t","file_name":"x.toml","change":{"kind":"remove_source","source_id":"a"}}|};
      "an unknown key in the change", {|{"source_text":"t","change":{"kind":"remove_source","source_id":"a","fields":{}}}|};
      "a key given twice in the change", {|{"source_text":"t","change":{"kind":"remove_source","source_id":"a","source_id":"b"}}|};
      "a key given twice in the fields", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"kind":"x","kind":"y"}}}|};
      "source_id inside the fields", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"source_id":"b"}}}|};
      "an array with a number in it", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"visibilities":[1]}}}|};
      "an array mixing strings and booleans", {|{"source_text":"t","change":{"kind":"add_record","source_id":"a","fields":{"visibilities":["public",true]}}}|};
      "fields on a grant removal", {|{"source_text":"t","change":{"kind":"remove_record","source_id":"a","fields":{}}}|};
      "a null field", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"output_id":null}}}|};
      "an inline table on binding.sources is still rejected", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"identity":{"kind":"installation"}}}}|};
      "a webhook inline table with non-string value", {|{"source_text":"t","change":{"kind":"add_webhook","webhook_id":"a","fields":{"identity":{"kind":1}}}}|};
      "a quoted threshold", {|{"source_text":"t","change":{"kind":"add_webhook","webhook_id":"a","fields":{"deliver_when":{"/amount":{"gte":"50000"}}}}}|};
      "a comparison outside the delivery condition", {|{"source_text":"t","change":{"kind":"add_webhook","webhook_id":"a","fields":{"identity":{"kind":{"gte":1}}}}}|};
      "id inside webhook fields", {|{"source_text":"t","change":{"kind":"add_webhook","webhook_id":"a","fields":{"id":"b"}}}|};
      "blank webhook_id", {|{"source_text":"t","change":{"kind":"remove_webhook","webhook_id":"  "}}|};
      "set_operator_authority non-bool", {|{"source_text":"t","change":{"kind":"set_operator_authority","operator_authority":"true"}}|};
      "a number that is not finite", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"r":1e999}}}|};
      "an integer too large to write", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a","fields":{"n":123456789012345678901234567890}}}|};
      "no fields on an addition", {|{"source_text":"t","change":{"kind":"add_source","source_id":"a"}}|};
      "a source_id that is not a string", {|{"source_text":"t","change":{"kind":"remove_source","source_id":3}}|};
      "set_enabled with a string", {|{"source_text":"t","change":{"kind":"set_enabled","enabled":"false"}}|};
      "set_enabled missing enabled", {|{"source_text":"t","change":{"kind":"set_enabled"}}|};
      "set_enabled with extra key", {|{"source_text":"t","change":{"kind":"set_enabled","enabled":true,"source_id":"a"}}|};
      "set_run_id with empty string", {|{"source_text":"t","change":{"kind":"set_run_id","run_id":""}}|};
      "set_run_id with blank string", {|{"source_text":"t","change":{"kind":"set_run_id","run_id":" \t\n "}}|};
      "binding setting with a path", {|{"source_text":"t","change":{"kind":"set_binding_string","key":"x.y","value":"v"}}|};
      "binding setting names grants", {|{"source_text":"t","change":{"kind":"set_binding_string","key":"records","value":"v"}}|};
      "binding setting is not text", {|{"source_text":"t","change":{"kind":"set_binding_string","key":"x","value":true}}|};
      "set_run_id with non-string", {|{"source_text":"t","change":{"kind":"set_run_id","run_id":123}}|};
      "set_run_id missing run_id", {|{"source_text":"t","change":{"kind":"set_run_id"}}|};
      "set_run_id with extra key", {|{"source_text":"t","change":{"kind":"set_run_id","run_id":"next","fields":{}}}|};
      "a source_text that is not a string", {|{"source_text":3,"change":{"kind":"remove_source","source_id":"a"}}|};
      "a change that is not an object", {|{"source_text":"t","change":"remove_source"}|};
      "a request that is not an object", {|["t"]|} ]

let () = run "lane_addon_binding_edit" [ "edit", [
  test_case "an empty inline array becomes entries and back" `Quick test_an_empty_inline_array_becomes_entries;
  test_case "entries are added beside entries, records and tables" `Quick test_entries_are_added_beside_entries;
  test_case "a text without a binding header" `Quick test_a_text_without_a_binding_header;
  test_case "a replacement is the whole entry" `Quick test_replace_is_the_whole_entry;
  test_case "values keep their kind" `Quick test_values_keep_their_kind;
  test_case "string arrays are written on one line" `Quick test_string_arrays_are_written_on_one_line;
  test_case "records are added and removed" `Quick test_records_are_added_and_removed;
  test_case "a record replacement is the whole grant" `Quick test_a_record_replacement_is_the_whole_grant;
  test_case "records are refused by their own form" `Quick test_records_are_refused_by_their_own_form;
  test_case "set_enabled edits root enabled" `Quick test_set_enabled;
  test_case "a binding setting keeps the grant and its neighbours" `Quick test_binding_setting;
  test_case "set_run_id edits root run_id" `Quick test_set_run_id;
  test_case "webhooks are added, replaced and removed" `Quick test_webhooks_are_added_replaced_and_removed;
  test_case "edited delivery rules keep distinct order keys" `Quick test_edited_order_keys_keep_distinct_events;
  test_case "set_operator_authority edits root operator_authority" `Quick test_set_operator_authority;
  test_case "line endings" `Quick test_line_endings;
  test_case "the four conditions refuse a text" `Quick test_the_four_conditions;
  test_case "the comparison after the edit refuses what the line editor gets wrong" `Quick
    test_the_comparison_after_the_edit;
  test_case "a key held as a table is refused by the line editor" `Quick
    test_a_key_held_as_a_table_is_refused_by_the_line_editor;
  test_case "the id is judged after the form" `Quick test_the_id_is_judged_after_the_form;
  test_case "the request" `Quick test_request;
]]
