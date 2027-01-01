(* Editing a value leaves comments, blanks and unrelated keys unchanged. *)

let round_path = "contest.rounds.trio"

let fixture =
  {|# top-of-file note
[contest]
judge = "organizer"

# panel roster doc line 1
# panel roster doc line 2
[contest.rounds.trio]
panel = [
  "provider.a",
  "provider.b",
]
# judge doc comment
judge = "old-judge"
entry_limit = 4096
|}

(* Every case outside the refusal groups edits a file that parses, at a key
   that holds a value or nothing, so an [Error] from an editor fails that case. *)
let edited = function
  | Ok text -> text
  | Error refusal -> Alcotest.fail (Toml_line_editor.refusal_message refusal)

module Editor = struct
  let edit_table_scalar content ~path ~key ~value =
    edited (Toml_line_editor.edit_table_scalar content ~path ~key ~value)

  let edit_table_int content ~path ~key ~value =
    edited (Toml_line_editor.edit_table_int content ~path ~key ~value)

  let edit_table_bool content ~path ~key ~value =
    edited (Toml_line_editor.edit_table_bool content ~path ~key ~value)

  let edit_table_float content ~path ~key ~value =
    edited (Toml_line_editor.edit_table_float content ~path ~key ~value)

  let edit_table_multiline_array content ~path ~key ~values =
    edited (Toml_line_editor.edit_table_multiline_array content ~path ~key ~values)

  let remove_table_array_entry content ~path ~id_key ~id =
    edited (Toml_line_editor.remove_table_array_entry content ~path ~id_key ~id)
end

let comment_lines content =
  fst (Toml_line_editor.split_lines content)
  |> List.filter (fun line ->
         let t = String.trim line in
         String.length t > 0 && Char.equal t.[0] '#')

let has_line content target =
  List.exists (String.equal target) (fst (Toml_line_editor.split_lines content))

let check_comments_unchanged before after =
  Alcotest.(check (list string))
    "every comment line survives byte-for-byte, in order"
    (comment_lines before) (comment_lines after)

let test_scalar_edit_preserves_comments () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"judge" ~value:(Some "new-judge")
  in
  check_comments_unchanged fixture out;
  Alcotest.(check bool) "judge value replaced" true
    (has_line out {|judge = "new-judge"|});
  Alcotest.(check bool) "old judge value gone" false
    (has_line out {|judge = "old-judge"|});
  Alcotest.(check bool) "unrelated scalar untouched" true
    (has_line out "entry_limit = 4096");
  Alcotest.(check bool) "multi-line array untouched" true
    (has_line out {|  "provider.a",|})

let test_scalar_remove () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"judge" ~value:None
  in
  check_comments_unchanged fixture out;
  Alcotest.(check bool) "judge key removed" false
    (has_line out {|judge = "old-judge"|});
  Alcotest.(check bool) "sibling scalar retained" true
    (has_line out "entry_limit = 4096")

(* The quoted spelling setup writes for a provider id names the same table,
   and the float keeps its decimal point so a float reader takes it back. *)
let test_float_edit_on_a_quoted_table () =
  let content =
    "[\"providers\".\"setup_x\"]\n\"endpoint\" = \"http://h/v1\"\n\n[runtime.media]\n"
  in
  let out =
    Editor.edit_table_float content ~path:"providers.setup_x"
      ~key:"exact-body-timeout-s" ~value:1200.0
  in
  Alcotest.(check bool) "float written in the provider table" true
    (has_line out "exact-body-timeout-s = 1200.0");
  Alcotest.(check bool) "no second provider table appended" false
    (has_line out "[providers.setup_x]")

(* A comment above a header describes that header. A key the table does not
   hold yet goes below the table's last value, so the blank line and the next
   table's comment keep their place above [\[board\]]. *)
let test_a_new_key_goes_below_the_last_value () =
  let source = "[first]\nkept = true\n\n# board settings\n[board]\nmode = 1\n" in
  let out =
    Editor.edit_table_scalar source ~path:"first"
      ~key:"added" ~value:(Some "all")
  in
  let lines = fst (Toml_line_editor.split_lines out) in
  let index target =
    match Toml_line_editor.find_index (String.equal target) lines with
    | Some index -> index
    | None -> Alcotest.failf "line not found: %s" target
  in
  Alcotest.(check int) "the new key sits right below the last value"
    (index "kept = true" + 1) (index {|added = "all"|});
  Alcotest.(check int) "the comment stays right above its header"
    (index "[board]" - 1) (index "# board settings");
  Alcotest.(check string) "the blank line stays between the two tables" ""
    (List.nth lines (index "# board settings" - 1))

(* The last line of a multi-line string can start with [#]. It is part of the
   value, so the key goes after it, not inside the string. *)
let test_a_new_key_goes_after_a_multiline_string () =
  let source = "[t]\nprompt = \"\"\"\ntext\n# heading\"\"\"\n\n# next doc\n[next]\n" in
  let out = Editor.edit_table_scalar source ~path:"t" ~key:"k" ~value:(Some "v") in
  match Otoml.Parser.from_string_result out with
  | Error message -> Alcotest.failf "the result does not load: %s" message
  | Ok document ->
    Alcotest.(check (option string)) "the string keeps its last line" (Some "text\n# heading")
      (Otoml.find_opt document Otoml.get_string [ "t"; "prompt" ]);
    Alcotest.(check (option string)) "the key is in the table" (Some "v")
      (Otoml.find_opt document Otoml.get_string [ "t"; "k" ])

let test_multiline_array_edit_preserves_comments () =
  let out =
    Editor.edit_table_multiline_array fixture ~path:round_path
      ~key:"panel" ~values:[ "provider.x"; "provider.y"; "provider.z" ]
  in
  check_comments_unchanged fixture out;
  List.iter
    (fun model ->
      Alcotest.(check bool) (Printf.sprintf "new panel model %s present" model) true
        (has_line out (Printf.sprintf {|  "%s",|} model)))
    [ "provider.x"; "provider.y"; "provider.z" ];
  Alcotest.(check bool) "old panel model dropped" false
    (has_line out {|  "provider.a",|});
  Alcotest.(check bool) "array framing kept" true (has_line out "panel = [");
  Alcotest.(check bool) "sibling scalar untouched" true
    (has_line out {|judge = "old-judge"|})

(* A comment inside a multi-line array may mention a table name in brackets
   (the live runtime.toml lane blocks do). The bracket in that comment is not
   the array close: the whole old block must go, or the leftover elements and
   the real close make the file unparseable. *)
let test_multiline_array_close_ignores_bracket_in_comment () =
  let commented =
    {|[runtime.exact_output_lanes.verifier_exact]
slots = [
  "provider.a",
  # the same id lives in [runtime.lanes] too
  "provider.b",
]
next_key = 1
|}
  in
  let out =
    Editor.edit_table_multiline_array commented
      ~path:"runtime.exact_output_lanes.verifier_exact" ~key:"slots"
      ~values:[ "provider.z" ]
  in
  Alcotest.(check bool) "old element after the comment is gone" false
    (has_line out {|  "provider.b",|});
  Alcotest.(check bool) "the comment inside the block is dropped with the block" false
    (has_line out "  # the same id lives in [runtime.lanes] too");
  Alcotest.(check int) "exactly one close bracket remains" 1
    (List.length
       (List.filter (String.equal "]") (fst (Toml_line_editor.split_lines out))));
  Alcotest.(check bool) "the key after the block survives" true
    (has_line out "next_key = 1")

(* A parent and a round can both name a judge. *)
let test_scalar_edit_is_table_scoped () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"judge" ~value:(Some "new-judge")
  in
  let doc = Otoml.Parser.from_string out in
  Alcotest.(check (option string)) "the parent keeps its judge" (Some "organizer")
    (Otoml.find_opt doc Otoml.get_string [ "contest"; "judge" ]);
  Alcotest.(check (option string)) "the round gets the requested judge" (Some "new-judge")
    (Otoml.find_opt doc Otoml.get_string [ "contest"; "rounds"; "trio"; "judge" ])

let test_non_bool_edits_preserve_trailing_comments () =
  let source =
    {|[heartbeat]
interval_sec = 30 # 측정값
ratio = 0.5  # tuned

[keeper]
network_mode = "none"  # 메모
url = "https://example.test/path#frag"  # endpoint
plain_hash = "https://example.test/no-comment#frag"
panel = [
  "a",
]  # tail note
|}
  in
  let out1 =
    Editor.edit_table_int source ~path:"heartbeat" ~key:"interval_sec" ~value:45
  in
  Alcotest.(check bool) "int edit keeps trailing comment" true
    (has_line out1 "interval_sec = 45 # 측정값");
  let out2 =
    Editor.edit_table_float out1 ~path:"heartbeat" ~key:"ratio" ~value:0.75
  in
  Alcotest.(check bool) "float edit keeps trailing comment" true
    (has_line out2 "ratio = 0.75  # tuned");
  let out3 =
    Editor.edit_table_scalar out2 ~path:"keeper" ~key:"network_mode"
      ~value:(Some "inherit")
  in
  Alcotest.(check bool) "string edit keeps trailing comment" true
    (has_line out3 {|network_mode = "inherit"  # 메모|});
  let out4 =
    Editor.edit_table_scalar out3 ~path:"keeper" ~key:"url"
      ~value:(Some "https://example.test/next")
  in
  Alcotest.(check bool) "hash inside string is ignored and comment stays" true
    (has_line out4 {|url = "https://example.test/next"  # endpoint|});
  let out5 =
    Editor.edit_table_scalar out4 ~path:"keeper" ~key:"plain_hash"
      ~value:(Some "https://example.test/updated")
  in
  Alcotest.(check bool) "hash inside string without comment stays comment-free" true
    (has_line out5 {|plain_hash = "https://example.test/updated"|});
  let out6 =
    Editor.edit_table_multiline_array out5 ~path:"keeper" ~key:"panel"
      ~values:[ "b" ]
  in
  Alcotest.(check bool) "multiline array edit keeps closing trailing comment" true
    (has_line out6 "]  # tail note")

(* ── table headers ─────────────────────────────────────────────────────── *)

let header =
  Alcotest.testable
    (fun fmt -> function
      | Toml_line_editor.Table path -> Format.fprintf fmt "[%s]" (String.concat "." path)
      | Toml_line_editor.Table_array path ->
        Format.fprintf fmt "[[%s]]" (String.concat "." path))
    (fun a b ->
      match a, b with
      | Toml_line_editor.Table x, Toml_line_editor.Table y
      | Toml_line_editor.Table_array x, Toml_line_editor.Table_array y ->
        List.equal String.equal x y
      | Toml_line_editor.Table _, Toml_line_editor.Table_array _
      | Toml_line_editor.Table_array _, Toml_line_editor.Table _ -> false)

(* The header is what the grammar reads, so every spelling TOML allows for
   one table is that table: the editor and the loader must not disagree on
   which line opens it. *)
let test_header_spellings_read_as_one_path () =
  let expected = Some (Toml_line_editor.Table [ "egress"; "keepers"; "alder" ]) in
  List.iter
    (fun line ->
      Alcotest.(check (option header)) line expected (Toml_line_editor.header_of_line line))
    [ "[egress.keepers.alder]"
    ; {|[egress.keepers."alder"]|}
    ; "[ egress . keepers . alder ]"
    ; "[egress.keepers.'alder']"
    ; "[egress.keepers.alder] # written by hand"
    ; "  [egress.keepers.alder]  "
    ]

(* A quoted segment is one key; the loader reads it the same way. *)
let test_a_quoted_dotted_key_is_one_segment () =
  Alcotest.(check (option header))
    "edgar.a.poe is one key"
    (Some (Toml_line_editor.Table [ "egress"; "keepers"; "edgar.a.poe" ]))
    (Toml_line_editor.header_of_line {|[egress.keepers."edgar.a.poe"]|})

let test_an_array_of_tables_is_told_apart () =
  Alcotest.(check (option header))
    "[[a.b]] is an array-of-tables header"
    (Some (Toml_line_editor.Table_array [ "a"; "b" ]))
    (Toml_line_editor.header_of_line "[[a.b]]");
  Alcotest.(check bool) "and still ends a section" true
    (Toml_line_editor.is_table_header "[[a.b]]");
  Alcotest.(check bool) "but is not the standard table [a.b]" false
    (Toml_line_editor.is_table ~path:"a.b" "[[a.b]]")

(* Lines that are not headers: assignments (dotted ones build a nested table
   in the same shape a header does, but the leaf is a value), inline tables,
   blanks, comments, a continuation line of a multi-line array, and a header
   with trailing content the grammar refuses. *)
let test_non_header_lines_are_none () =
  List.iter
    (fun line ->
      Alcotest.(check (option header)) (Printf.sprintf "%S" line) None
        (Toml_line_editor.header_of_line line))
    [ {|allow = ["x"]|}
    ; "a.b = 1"
    ; "a.b = {}"
    ; "a = { b = 1 }"
    ; ""
    ; "# [not.a.header] in a comment"
    ; {|  "provider.a",|}
    ; "[a.b] c = 1"
    ; "[a.b"
    ]

let test_is_table_reads_both_sides_by_path () =
  Alcotest.(check bool) "spaced and commented header opens the path" true
    (Toml_line_editor.is_table ~path:round_path
       {|[ contest . rounds . "trio" ]  # operator note|});
  Alcotest.(check bool) "a quoted path names the same table as a bare one" true
    (Toml_line_editor.is_table ~path:{|runtime.lanes."fast"|} "[runtime.lanes.fast]");
  Alcotest.(check bool) "a longer path is another table" false
    (Toml_line_editor.is_table ~path:round_path "[contest.rounds.trio.extra]");
  Alcotest.(check bool) "a name that extends the last segment is another table" false
    (Toml_line_editor.is_table ~path:round_path "[contest.rounds.trio2]")

(* The edit lands on the table however the operator spelled its header, and
   does not append a second one. *)
let test_an_edit_finds_a_hand_spelled_header () =
  let hand_spelled =
    {|[contest]
enabled = true

[ contest . rounds . 'trio' ] # kept by hand
judge = "old-judge"

[contest.rounds.duo]
judge = "duo-judge"
|}
  in
  let out =
    Editor.edit_table_scalar hand_spelled ~path:round_path
      ~key:"judge" ~value:(Some "new-judge")
  in
  check_comments_unchanged hand_spelled out;
  Alcotest.(check int) "one header for trio" 1
    (List.length
       (List.filter
          (Toml_line_editor.is_table ~path:round_path)
          (fst (Toml_line_editor.split_lines out))));
  Alcotest.(check bool) "the hand-spelled header line is kept as written" true
    (has_line out "[ contest . rounds . 'trio' ] # kept by hand");
  Alcotest.(check bool) "judge replaced under it" true (has_line out {|judge = "new-judge"|});
  Alcotest.(check bool) "old value gone" false (has_line out {|judge = "old-judge"|});
  Alcotest.(check bool) "the next table is untouched" true
    (has_line out {|judge = "duo-judge"|})

(* ── array-of-tables entries ───────────────────────────────────────────── *)

(* Endpoint lists are array-of-tables, and adding or removing one entry is the
   whole job of a voice setup wizard. This fixture mirrors what a live
   runtime.toml carries: an operator's measured notes above the first entry
   header, two entries, and a section after them. *)
let endpoints_fixture =
  {|[voice.stt]
default_model = "scribe_v2"

# 2026-09-03: local whisper goes first. Measured 0.85 s on a real utterance.
# model=scribe_v2 is ignored by whisper, and leaving api_key_env out is what
# keeps the Authorization header absent, which is why this answers 200.

[[voice.stt.endpoints]]
id = "whisper-local"
kind = "openai_compat"
base_url = "http://127.0.0.1:2022/v1"
enabled = true
timeout_seconds = 60.0

[[voice.stt.endpoints]]
id = "elevenlabs-stt"
kind = "elevenlabs_direct"
api_key_env = "ELEVENLABS_API_KEY"
enabled = true
timeout_seconds = 35.0


[voice.session]
endpoints = []
|}

let lines_of content = fst (Toml_line_editor.split_lines content)

let count_line content target =
  List.length (List.filter (String.equal target) (lines_of content))

let index_of content target =
  match Toml_line_editor.find_index (String.equal target) (lines_of content) with
  | Some index -> index
  | None -> Alcotest.failf "line not found: %s" target

let upsert content ~path ~id_key ~id ~fields =
  match Toml_line_editor.upsert_table_array_entry content ~path ~id_key ~id ~fields with
  | Ok updated -> updated
  | Error error ->
    Alcotest.failf "upsert refused: %s" (Toml_line_editor.entry_error_message error)
let endpoints = "voice.stt.endpoints"

let test_entry_ids_read_in_file_order () =
  Alcotest.(check (list string))
    "both endpoints, in the order the file lists them"
    [ "whisper-local"; "elevenlabs-stt" ]
    (Toml_line_editor.table_array_entry_ids endpoints_fixture ~path:endpoints ~id_key:"id")

let test_upsert_edits_only_the_addressed_entry () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "base_url", Some (Toml_line_editor.String "http://127.0.0.1:9000/v1") ]
  in
  check_comments_unchanged endpoints_fixture out;
  Alcotest.(check bool) "the addressed entry took the new value" true
    (has_line out {|base_url = "http://127.0.0.1:9000/v1"|});
  Alcotest.(check bool) "the old value is gone" false
    (has_line out {|base_url = "http://127.0.0.1:2022/v1"|});
  Alcotest.(check bool) "the sibling entry is untouched" true
    (has_line out {|api_key_env = "ELEVENLABS_API_KEY"|});
  Alcotest.(check bool) "and keeps its own timeout" true
    (has_line out "timeout_seconds = 35.0")

(* v0.83.58 RC 48725094659: the second voice-local-setup run added a second
   entry for the same id under otoml 2.0.0, because a reader that does not
   see an array-of-tables header cannot find the entry and appends. Setting
   the same entry again finds it and changes nothing. *)
let test_setting_the_same_entry_again_changes_nothing () =
  let fields =
    [ "kind", Some (Toml_line_editor.String "macos_say")
    ; "enabled", Some (Toml_line_editor.Bool true)
    ]
  in
  let once =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local" ~fields
  in
  let twice = upsert once ~path:endpoints ~id_key:"id" ~id:"whisper-local" ~fields in
  Alcotest.(check string) "the second upsert returns the file unchanged" once twice;
  Alcotest.(check (list string)) "and the entry is still one"
    [ "whisper-local"; "elevenlabs-stt" ]
    (Toml_line_editor.table_array_entry_ids twice ~path:endpoints ~id_key:"id")

(* A float that renders as [35] loads as an integer, and a field declared float
   is then refused by type -- which is exactly the shape of the bug that kept
   voice silent for six days. *)
let test_a_float_field_keeps_its_point () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "timeout_seconds", Some (Toml_line_editor.Float 35.0) ]
  in
  Alcotest.(check bool) "35.0 does not render as a bare 35" true
    (has_line out "timeout_seconds = 35.0")

let test_a_bool_field_is_not_quoted () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "enabled", Some (Toml_line_editor.Bool false) ]
  in
  Alcotest.(check bool) "enabled reads as a bool" true (has_line out "enabled = false");
  Alcotest.(check bool) "not as a string" false (has_line out {|enabled = "false"|})

let test_a_field_the_entry_lacks_is_appended_to_it_alone () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "model", Some (Toml_line_editor.String "large-v3-turbo") ]
  in
  Alcotest.(check int) "the new field is written exactly once" 1
    (count_line out {|model = "large-v3-turbo"|});
  Alcotest.(check bool) "it lands inside the addressed entry, before the next header" true
    (index_of out {|model = "large-v3-turbo"|}
     < index_of out {|id = "elevenlabs-stt"|})

let test_a_new_entry_lands_after_the_last_one () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"mlx-audio"
      ~fields:
        [ "kind", Some (Toml_line_editor.String "openai_compat")
        ; "base_url", Some (Toml_line_editor.String "http://127.0.0.1:8000/v1")
        ; "enabled", Some (Toml_line_editor.Bool true)
        ; "timeout_seconds", Some (Toml_line_editor.Float 60.0)
        ]
  in
  check_comments_unchanged endpoints_fixture out;
  Alcotest.(check bool) "it sits after the last existing endpoint" true
    (index_of out {|id = "elevenlabs-stt"|} < index_of out {|id = "mlx-audio"|});
  Alcotest.(check bool) "and before the section that follows them" true
    (index_of out {|id = "mlx-audio"|} < index_of out "[voice.session]");
  Alcotest.(check int) "one header is added, not two" 3
    (List.length (lines_of out |> List.filter (Toml_line_editor.is_table_array ~path:endpoints)));
  Alcotest.(check (list string)) "all three are addressable afterwards"
    [ "whisper-local"; "elevenlabs-stt"; "mlx-audio" ]
    (Toml_line_editor.table_array_entry_ids out ~path:endpoints ~id_key:"id")

let test_upsert_with_no_entries_yet_appends_one () =
  let source = {|[voice.tts]
default_model = "eleven_multilingual_v2"
|} in
  let out =
    upsert source ~path:"voice.tts.endpoints" ~id_key:"id" ~id:"elevenlabs-direct"
      ~fields:[ "kind", Some (Toml_line_editor.String "elevenlabs_direct") ]
  in
  Alcotest.(check (list string)) "the entry is addressable" [ "elevenlabs-direct" ]
    (Toml_line_editor.table_array_entry_ids out ~path:"voice.tts.endpoints" ~id_key:"id");
  Alcotest.(check bool) "the existing table survives" true
    (has_line out {|default_model = "eleven_multilingual_v2"|})

(* [id] is the entry's identity. A second spelling of it in the field list could
   disagree with the entry the call just addressed. *)
let test_an_id_inside_fields_is_ignored () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:
        [ "id", Some (Toml_line_editor.String "renamed"); "enabled", Some (Toml_line_editor.Bool false) ]
  in
  Alcotest.(check bool) "the id stays as addressed" true
    (has_line out {|id = "whisper-local"|});
  Alcotest.(check bool) "the rename never lands" false (has_line out {|id = "renamed"|});
  Alcotest.(check bool) "the other field still applies" true (has_line out "enabled = false")

let test_remove_drops_the_entry_and_its_fields () =
  let out =
    Editor.remove_table_array_entry endpoints_fixture ~path:endpoints
      ~id_key:"id" ~id:"whisper-local"
  in
  Alcotest.(check (list string)) "only the sibling remains" [ "elevenlabs-stt" ]
    (Toml_line_editor.table_array_entry_ids out ~path:endpoints ~id_key:"id");
  Alcotest.(check bool) "its fields went with it" false
    (has_line out {|base_url = "http://127.0.0.1:2022/v1"|});
  Alcotest.(check bool) "the section after the entries survives" true
    (has_line out "[voice.session]")

(* The notes above a header were written by an operator about the endpoint, and
   nothing in the text says where that block begins. Swallowing them would
   delete the measured reason the setting exists. *)
let test_remove_keeps_the_notes_written_above_the_header () =
  let out =
    Editor.remove_table_array_entry endpoints_fixture ~path:endpoints
      ~id_key:"id" ~id:"whisper-local"
  in
  check_comments_unchanged endpoints_fixture out

let test_removing_an_absent_id_changes_nothing () =
  let out =
    Editor.remove_table_array_entry endpoints_fixture ~path:endpoints
      ~id_key:"id" ~id:"never-configured"
  in
  Alcotest.(check (list string)) "both entries stay" [ "whisper-local"; "elevenlabs-stt" ]
    (Toml_line_editor.table_array_entry_ids out ~path:endpoints ~id_key:"id");
  check_comments_unchanged endpoints_fixture out

let lanes_fixture =
  {|[runtime]
default = "a.one"

# polisher.
[runtime.lanes."a.one"]
candidates = [
  "a.one",
  "b.two",
]

# kept: this documents the lane below it.
[runtime.lanes.coding]
candidates = ["b.two"]
|}

(* Removing a lane takes its header and its candidates. The note above its
   header stays, as it does for an array-of-tables entry, and so does the note
   documenting the next lane. *)
let removed content ~path =
  match Toml_line_editor.remove_table content ~path with
  | Toml_line_editor.Table_removed out -> out
  | Toml_line_editor.Table_absent -> Alcotest.failf "no table %s was found" path
  | Toml_line_editor.Table_removal_refused refusal ->
    Alcotest.fail (Toml_line_editor.refusal_message refusal)

let test_remove_table_drops_one_lane () =
  let out = removed lanes_fixture ~path:{|runtime.lanes."a.one"|} in
  Alcotest.(check bool) "the header is gone" false (has_line out {|[runtime.lanes."a.one"]|});
  Alcotest.(check bool) "its candidates went with it" false (has_line out {|  "a.one",|});
  Alcotest.(check bool) "the next lane stays" true (has_line out "[runtime.lanes.coding]");
  Alcotest.(check bool) "the next lane's note stays" true
    (has_line out "# kept: this documents the lane below it.");
  Alcotest.(check bool) "the note above the removed header stays" true
    (has_line out "# polisher.")

(* A rename touches the header line and nothing else: the body stays where it
   is, and so do the comments around it. A file that already declares the new
   name is refused rather than left declaring it twice, which fails the load. *)
let test_rename_table_moves_only_the_header () =
  match
    Toml_line_editor.rename_table lanes_fixture
      ~path:{|runtime.lanes."a.one"|} ~to_path:"pairing"
  with
  | Toml_line_editor.Table_rename_absent -> Alcotest.fail "the header was not found"
  | Toml_line_editor.Table_rename_refused refusal ->
    Alcotest.fail (Toml_line_editor.refusal_message refusal)
  | Toml_line_editor.Table_rename_conflict -> Alcotest.fail "the new name is free"
  | Toml_line_editor.Table_renamed out ->
    Alcotest.(check bool) "the old header is gone" false
      (has_line out {|[runtime.lanes."a.one"]|});
    Alcotest.(check bool) "the new header is there" true (has_line out "[pairing]");
    Alcotest.(check bool) "the candidates stayed" true (has_line out {|  "a.one",|});
    Alcotest.(check bool) "the note above the header stayed" true
      (has_line out "# polisher.");
    Alcotest.(check bool) "the next lane is untouched" true
      (has_line out "[runtime.lanes.coding]")

let test_a_renamed_table_keeps_the_comment_behind_its_name () =
  match
    Toml_line_editor.rename_table "[lanes.main] # until Monday\nkey = 1\n"
      ~path:"lanes.main" ~to_path:"lanes.daily"
  with
  | Toml_line_editor.Table_renamed out ->
    Alcotest.(check string) "only the path changed"
      "[lanes.daily] # until Monday\nkey = 1\n" out
  | Toml_line_editor.Table_rename_absent | Toml_line_editor.Table_rename_conflict
  | Toml_line_editor.Table_rename_refused _ ->
    Alcotest.fail "the table was not renamed"

let test_comments_are_counted_by_the_grammar () =
  let source =
    {|# one
[a."b # c"] # two
key = "# in a string" # three
rows = [
  # four
  { name = '#' }, # five
]
text = """
# in a string
"""
|}
  in
  Alcotest.(check int) "a # inside a string or a name is not one" 5
    (Toml_line_editor.comment_count source)

let test_rename_table_refuses_a_name_the_file_declares () =
  match
    Toml_line_editor.rename_table lanes_fixture
      ~path:{|runtime.lanes."a.one"|} ~to_path:"runtime.lanes.coding"
  with
  | Toml_line_editor.Table_rename_conflict -> ()
  | Toml_line_editor.Table_renamed _ ->
    Alcotest.fail "renaming onto a declared table went through"
  | Toml_line_editor.Table_rename_absent -> Alcotest.fail "the header was not found"
  | Toml_line_editor.Table_rename_refused refusal ->
    Alcotest.fail (Toml_line_editor.refusal_message refusal)

let test_rename_table_of_an_absent_path_is_absent () =
  match
    Toml_line_editor.rename_table lanes_fixture ~path:"runtime.lanes.absent"
      ~to_path:"runtime.lanes.present"
  with
  | Toml_line_editor.Table_rename_absent -> ()
  | Toml_line_editor.Table_renamed _ | Toml_line_editor.Table_rename_conflict
  | Toml_line_editor.Table_rename_refused _ ->
    Alcotest.fail "an absent table was renamed"

let test_rename_table_ignores_target_header_inside_multiline_string () =
  let source =
    {|[autonomous]
wake_prompt = """
[runtime.lanes.pairing]
"""

|} ^ lanes_fixture
  in
  match
    Toml_line_editor.rename_table source
      ~path:{|runtime.lanes."a.one"|} ~to_path:"runtime.lanes.pairing"
  with
  | Toml_line_editor.Table_rename_absent -> Alcotest.fail "the header was not found"
  | Toml_line_editor.Table_rename_refused refusal ->
    Alcotest.fail (Toml_line_editor.refusal_message refusal)
  | Toml_line_editor.Table_rename_conflict ->
    Alcotest.fail "a non-structural line inside a multiline string was treated as a conflict"
  | Toml_line_editor.Table_renamed out ->
    Alcotest.(check bool) "the old header is gone" false
      (has_line out {|[runtime.lanes."a.one"]|})

let test_rename_table_absent_source_precedes_existing_target () =
  match
    Toml_line_editor.rename_table lanes_fixture ~path:"runtime.lanes.absent"
      ~to_path:"runtime.lanes.coding"
  with
  | Toml_line_editor.Table_rename_absent -> ()
  | Toml_line_editor.Table_renamed _ | Toml_line_editor.Table_rename_conflict
  | Toml_line_editor.Table_rename_refused _ ->
    Alcotest.fail "an absent source path should report Table_rename_absent"

let test_rename_table_allows_canonicalizing_same_path () =
  let source = "[ \"runtime\" . lanes . coding ]\ncandidates = [\"b.two\"]\n" in
  match
    Toml_line_editor.rename_table source
      ~path:"runtime.lanes.coding" ~to_path:"runtime.lanes.coding"
  with
  | Toml_line_editor.Table_renamed out ->
    Alcotest.(check bool) "canonical header written" true
      (has_line out "[runtime.lanes.coding]")
  | Toml_line_editor.Table_rename_absent | Toml_line_editor.Table_rename_conflict
  | Toml_line_editor.Table_rename_refused _ ->
    Alcotest.fail "canonicalizing a single table to its own path should succeed"

let test_rename_table_refuses_table_array_and_inline_key_conflicts () =
  let with_array =
    "[runtime.lanes.old]\ncandidates = [\"a.one\"]\n\n[[runtime.lanes.taken]]\nid = \"x\"\n"
  in
  (match
     Toml_line_editor.rename_table with_array
       ~path:"runtime.lanes.old" ~to_path:"runtime.lanes.taken"
   with
   | Toml_line_editor.Table_rename_conflict -> ()
   | Toml_line_editor.Table_renamed _ | Toml_line_editor.Table_rename_absent
   | Toml_line_editor.Table_rename_refused _ ->
     Alcotest.fail "renaming onto a table array must report Table_rename_conflict");
  let with_inline =
    "[runtime.lanes]\ntaken = { candidates = [\"b.two\"] }\n\n[runtime.lanes.old]\ncandidates = [\"a.one\"]\n"
  in
  match
    Toml_line_editor.rename_table with_inline
      ~path:"runtime.lanes.old" ~to_path:"runtime.lanes.taken"
  with
  | Toml_line_editor.Table_rename_conflict -> ()
  | Toml_line_editor.Table_renamed _ | Toml_line_editor.Table_rename_absent
  | Toml_line_editor.Table_rename_refused _ ->
    Alcotest.fail "renaming onto an inline parent key must report Table_rename_conflict"

(* A file that declares one table twice does not load, so it is refused as a
   file the grammar does not read, before any header is renamed. *)
let test_rename_table_refuses_duplicate_source_tables () =
  let duplicate =
    "[runtime.lanes.dup]\ncandidates = [\"a.one\"]\n\n[runtime.lanes.dup]\ncandidates = [\"b.two\"]\n"
  in
  match
    Toml_line_editor.rename_table duplicate
      ~path:"runtime.lanes.dup" ~to_path:"runtime.lanes.fresh"
  with
  | Toml_line_editor.Table_rename_refused (Toml_line_editor.Unparsable _) -> ()
  | Toml_line_editor.Table_rename_refused
      (Toml_line_editor.Unclosed _ | Toml_line_editor.Key_held_as_table _)
  | Toml_line_editor.Table_renamed _ | Toml_line_editor.Table_rename_absent
  | Toml_line_editor.Table_rename_conflict ->
    Alcotest.fail "renaming duplicate source tables must refuse the file as unparsable"

let is_absent content ~path =
  match Toml_line_editor.remove_table content ~path with
  | Toml_line_editor.Table_absent -> true
  | Toml_line_editor.Table_removed _ | Toml_line_editor.Table_removal_refused _ -> false

let test_remove_table_of_an_absent_path_is_absent () =
  Alcotest.(check bool) "absent" true (is_absent lanes_fixture ~path:"runtime.lanes.absent")

(* A lane written inline has no header of its own. With no final newline the
   rejoined text differs from the input, which is how comparing the two used
   to report a removal that never happened. *)
let test_an_inline_table_without_a_final_newline_is_absent () =
  let inline = {|[runtime.lanes]
coding = { candidates = ["b.two"] }|} in
  Alcotest.(check bool) "absent" true (is_absent inline ~path:"runtime.lanes.coding")

let test_a_table_without_a_final_newline_is_removed () =
  let source = {|[runtime.lanes.coding]
candidates = ["b.two"]|} in
  Alcotest.(check bool) "the header is gone" false
    (has_line (removed source ~path:"runtime.lanes.coding") "[runtime.lanes.coding]")

(* [a.b] and [[a.b]] carry the same path and mean different things to a loader,
   so an editor that confused them would write a field into the wrong shape. *)
let test_a_table_and_a_table_array_of_one_path_stay_apart () =
  Alcotest.(check bool) "[[a.b]] is not the standard table [a.b]" false
    (Toml_line_editor.is_table ~path:endpoints "[[voice.stt.endpoints]]");
  Alcotest.(check bool) "[[a.b]] is the table array" true
    (Toml_line_editor.is_table_array ~path:endpoints "[[voice.stt.endpoints]]");
  Alcotest.(check bool) "[a.b] is not the table array" false
    (Toml_line_editor.is_table_array ~path:endpoints "[voice.stt.endpoints]")

let test_an_entry_without_the_id_key_is_skipped () =
  let source = {|[[voice.stt.endpoints]]
kind = "openai_compat"

[[voice.stt.endpoints]]
id = "named"
|} in
  Alcotest.(check (list string)) "only the entry that names itself is listed" [ "named" ]
    (Toml_line_editor.table_array_entry_ids source ~path:endpoints ~id_key:"id")

let test_a_value_line_renders_each_type () =
  let render key value = Toml_line_editor.value_line ~key ~value in
  Alcotest.(check string) "string" {|id = "a"|} (render "id" (Toml_line_editor.String "a"));
  Alcotest.(check string) "int" "port = 8000" (render "port" (Toml_line_editor.Int 8000));
  Alcotest.(check string) "bool" "enabled = true" (render "enabled" (Toml_line_editor.Bool true));
  Alcotest.(check string) "a whole float keeps a point" "t = 35.0"
    (render "t" (Toml_line_editor.Float 35.0));
  Alcotest.(check string) "a fractional float is not padded out" "t = 0.5"
    (render "t" (Toml_line_editor.Float 0.5));
  Alcotest.(check string) "a whole float of three digits has no exponent" "t = 120.0"
    (render "t" (Toml_line_editor.Float 120.0));
  Alcotest.(check string) "nor does a larger one" "t = 3600.0"
    (render "t" (Toml_line_editor.Float 3600.0));
  Alcotest.(check string) "a fraction keeps its shortest form" "t = 90.5"
    (render "t" (Toml_line_editor.Float 90.5));
  Alcotest.(check string) "an empty string array" "paths = []"
    (render "paths" (Toml_line_editor.String_list []));
  Alcotest.(check string) "a string array on one line, each element escaped" {|paths = ["lib/", "a\"b"]|}
    (render "paths" (Toml_line_editor.String_list [ "lib/"; {|a"b|} ]));
  Alcotest.(check string) "edit_table_value writes a one-line empty array"
    "[binding]\nsources = []\n"
    (edited (Toml_line_editor.edit_table_value "[binding]\n" ~path:"binding" ~key:"sources"
       ~value:(Some (Toml_line_editor.String_list []))))

let test_a_header_comment_is_read_by_the_grammar () =
  let comment = Toml_line_editor.header_trailing_comment in
  Alcotest.(check (option string)) "spaces and comment" (Some "  # the note")
    (comment "[contest.rounds.trio]  # the note");
  Alcotest.(check (option string)) "a table array" (Some " #n")
    (comment "[[contest.rounds.trio.judges]] #n");
  Alcotest.(check (option string)) "a # inside a quoted key is part of the key"
    (Some " # real") (comment {|[a."b#c"] # real|});
  Alcotest.(check (option string)) "no comment" None (comment "[a.b]");
  Alcotest.(check (option string)) "not a header" None (comment "key = 1 # note")

(* Found by running the editor against a live 2000-line runtime.toml while every
   fixture case above was passing: adding an entry put its separating blank line
   above it, and removing an entry takes the blanks below it, so each add/remove
   round trip left one blank line behind and a wizard that added and dropped an
   endpoint a few times grew the file. *)
let test_add_then_remove_restores_the_file () =
  let added =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"mlx-audio"
      ~fields:
        [ "kind", Some (Toml_line_editor.String "openai_compat")
        ; "base_url", Some (Toml_line_editor.String "http://127.0.0.1:8000/v1")
        ]
  in
  let back =
    Editor.remove_table_array_entry added ~path:endpoints ~id_key:"id"
      ~id:"mlx-audio"
  in
  Alcotest.(check string) "the file comes back byte-for-byte" endpoints_fixture back

let count_key content key =
  lines_of content
  |> List.filter (fun line ->
       match Toml_line_editor.key_of_line line with
       | Some found -> String.equal found key
       | None -> false)
  |> List.length

(* Switching an endpoint from a hosted provider to a local one has to drop
   api_key_env. Left behind it sends an Authorization header the local server
   never asked for, and the endpoint answers 401 instead of serving. *)
let test_a_none_field_is_dropped_from_the_entry () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"elevenlabs-stt"
      ~fields:
        [ "api_key_env", None
        ; "base_url", Some (Toml_line_editor.String "http://127.0.0.1:8000/v1")
        ]
  in
  Alcotest.(check bool) "the dropped key is gone" false
    (has_line out {|api_key_env = "ELEVENLABS_API_KEY"|});
  Alcotest.(check bool) "the field set in the same call landed" true
    (has_line out {|base_url = "http://127.0.0.1:8000/v1"|});
  Alcotest.(check bool) "the sibling entry keeps its own base_url" true
    (has_line out {|base_url = "http://127.0.0.1:2022/v1"|});
  check_comments_unchanged endpoints_fixture out

let test_a_new_entry_skips_its_none_fields () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"local-tts"
      ~fields:
        [ "kind", Some (Toml_line_editor.String "openai_compat"); "api_key_env", None ]
  in
  Alcotest.(check bool) "the field that has a value is written" true
    (has_line out {|kind = "openai_compat"|});
  Alcotest.(check int) "only the pre-existing api_key_env line is in the file" 1
    (count_key out "api_key_env")

let test_dropping_a_field_the_entry_lacks_changes_nothing () =
  let out =
    upsert endpoints_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "default_voice", None ]
  in
  Alcotest.(check string) "the file is untouched" endpoints_fixture out

(* ── what a line editor must not get wrong ─────────────────────────────── *)

(* Every case below was measured against this module by an adversarial review
   while the suite above was green. The verdict is the loader's, not a line
   count: a line editor that produces text TOML refuses has failed, and one that
   produces text TOML accepts but that means something else has failed worse. *)

let check_loads what content =
  match Otoml.Parser.from_string_result content with
  | Ok _ -> ()
  | Error message -> Alcotest.failf "%s: the result does not load: %s" what message

let ids content = Toml_line_editor.table_array_entry_ids content ~path:endpoints ~id_key:"id"

let sub_table_fixture =
  {|[[voice.stt.endpoints]]
id = "whisper-local"
kind = "openai_compat"

[voice.stt.endpoints.headers]
X-Trace = "on"

[[voice.stt.endpoints]]
id = "elevenlabs-stt"
|}

(* A table named under an entry's path belongs to that entry. Left behind, it
   becomes the first thing after the removal and the loader gives up on the
   whole file. *)
let test_removing_an_entry_takes_its_sub_table () =
  let out =
    Editor.remove_table_array_entry sub_table_fixture ~path:endpoints ~id_key:"id"
      ~id:"whisper-local"
  in
  check_loads "removing an entry that owns a sub-table" out;
  Alcotest.(check bool) "the sub-table went with the entry that owned it" false
    (has_line out "[voice.stt.endpoints.headers]");
  Alcotest.(check (list string)) "the sibling entry survives" [ "elevenlabs-stt" ] (ids out)

(* This one loads cleanly either way, which is what makes it dangerous: slotted
   above the sub-table, the new entry owns headers that were written for its
   predecessor, and nothing reports it. *)
let test_a_new_entry_does_not_adopt_the_previous_sub_table () =
  let out =
    upsert sub_table_fixture ~path:endpoints ~id_key:"id" ~id:"added"
      ~fields:[ "kind", Some (Toml_line_editor.String "openai_compat") ]
  in
  check_loads "appending beside an entry that owns a sub-table" out;
  Alcotest.(check bool) "the sub-table stays under the entry it belongs to" true
    (index_of out "[voice.stt.endpoints.headers]" < index_of out {|id = "elevenlabs-stt"|});
  Alcotest.(check bool) "and the new entry lands after every existing one" true
    (index_of out {|id = "elevenlabs-stt"|} < index_of out {|id = "added"|})

let multiline_fixture =
  {|[[voice.stt.endpoints]]
id = "whisper-local"
notes = """
tuned against
[voice.stt.fallback]
enabled = true
"""
enabled = true
|}

(* An assignment inside a multi-line string is text, not a field. Writing there
   produces a file that parses, so nothing reports it, and the loader keeps
   reading the real field: the setting reads as saved and does not take. *)
let test_an_assignment_inside_a_multiline_string_is_not_a_field () =
  let out =
    upsert multiline_fixture ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "enabled", Some (Toml_line_editor.Bool false) ]
  in
  check_loads "editing a field beside a multi-line string" out;
  Alcotest.(check int) "the line inside the string is left alone" 1
    (count_line out "enabled = true");
  Alcotest.(check int) "the real field is rewritten, once" 1 (count_line out "enabled = false")

let test_removing_beside_a_multiline_string_leaves_it_closed () =
  let trailing = "\n[[voice.stt.endpoints]]\nid = \"other\"\n" in
  let out =
    Editor.remove_table_array_entry (multiline_fixture ^ trailing) ~path:endpoints
      ~id_key:"id" ~id:"other"
  in
  check_loads "removing an entry that follows a multi-line string" out;
  Alcotest.(check (list string)) "the entry carrying the string survives"
    [ "whisper-local" ] (ids out)

(* A value that runs past its own line has to be replaced whole. Overwriting
   only the opening line leaves the rest of the old array as loose text. *)
let test_replacing_a_multiline_array_field_closes_it () =
  let source =
    {|[[voice.stt.endpoints]]
id = "whisper-local"
models = [
  "one",
  "two",
]
enabled = true
|}
  in
  let out =
    upsert source ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "models", Some (Toml_line_editor.String "solo") ]
  in
  check_loads "replacing a multi-line array with a scalar" out;
  Alcotest.(check bool) "the old elements are gone" false (has_line out {|  "one",|});
  Alcotest.(check bool) "the field that followed the array survives" true
    (has_line out "enabled = true")

let test_dropping_a_multiline_array_field_closes_it () =
  let source =
    {|[[voice.stt.endpoints]]
id = "whisper-local"
models = [
  "one",
]
enabled = true
|}
  in
  let out =
    upsert source ~path:endpoints ~id_key:"id" ~id:"whisper-local" ~fields:[ "models", None ]
  in
  check_loads "dropping a multi-line array field" out;
  Alcotest.(check bool) "no element is left behind" false (has_line out {|  "one",|})

(* An empty endpoint list is spelled as a key today, and an array-of-tables
   beside a key of the same path is a file the loader refuses outright. A line
   editor cannot merge the two shapes, so it says so rather than writing it. *)
let test_an_inline_key_at_the_path_is_refused () =
  match
    Toml_line_editor.upsert_table_array_entry "[voice.session]\nendpoints = []\n"
      ~path:"voice.session.endpoints" ~id_key:"id" ~id:"loopback"
      ~fields:[ "kind", Some (Toml_line_editor.String "voice_mcp") ]
  with
  | Error (Toml_line_editor.Inline_key_at_path path) ->
    Alcotest.(check string) "the refusal names the path" "voice.session.endpoints" path
  | Error other ->
    Alcotest.failf "wrong refusal: %s" (Toml_line_editor.entry_error_message other)
  | Ok produced -> Alcotest.failf "must be refused, but produced:\n%s" produced

(* Programmes have no id of their own: the third is the third below its channel. *)
let test_an_entry_is_edited_by_its_place () =
  let source =
    {|[[channels]]
id = "one"
[[channels.shows]]
title = "a"
[[channels]]
id = "two"
[[channels.shows]]
title = "b"
# the next one
[[channels.shows]]
title = "c" # as on the page
panel = [ # keep this
  "x#part", # ]
] # last

[station]
title = "d"
|}
  in
  let edit ~path fields =
    match Toml_line_editor.edit_entry_at source ~path fields with
    | Ok edited -> edited
    | Error refusal -> Alcotest.failf "refused: %s" (Toml_line_editor.refusal_message refusal)
  in
  Alcotest.(check (option string)) "only the lines of that entry change"
    (Some
       {|[[channels]]
id = "one"
[[channels.shows]]
title = "a"
[[channels]]
id = "two"
[[channels.shows]]
title = "b"
# the next one
[[channels.shows]]
title = "e" # as on the page
# keep this
# ]
panel = ["y"] # last
host = "z"

[station]
title = "d"
|})
    (edit ~path:[ "channels", 1; "shows", 1 ]
       [ "title", Some (Toml_line_editor.String "e")
       ; "panel", Some (Toml_line_editor.String_list [ "y" ])
       ; "host", Some (Toml_line_editor.String "z")
       ]);
  List.iter
    (fun path ->
      Alcotest.(check (option string)) "no header opens this entry" None
        (edit ~path [ "title", Some (Toml_line_editor.String "e") ]))
    [ [ "channels", 0; "shows", 1 ]; [ "channels", 2; "shows", 0 ]; [ "shows", 0 ]; [ "station", 0 ] ];
  let done_or_refused = function
    | Ok edited -> edited
    | Error refusal -> Alcotest.failf "refused: %s" (Toml_line_editor.refusal_message refusal)
  in
  let add ~path content =
    done_or_refused
      (Toml_line_editor.add_entry_at content ~path ~key:"shows" [ "title", Toml_line_editor.String "f" ])
  in
  let remove ~path content = done_or_refused (Toml_line_editor.remove_entry_at content ~path) in
  Alcotest.(check (option string)) "what is added and removed again leaves nothing behind" (Some source)
    (Option.bind (add source ~path:[ "channels", 0 ]) (remove ~path:[ "channels", 0; "shows", 1 ]));
  Alcotest.(check (option string)) "a removed entry leaves the comment about the next one"
    (Some
       {|[[channels]]
id = "one"
[[channels.shows]]
title = "a"
[[channels]]
id = "two"
# the next one
[[channels.shows]]
title = "c" # as on the page
panel = [ # keep this
  "x#part", # ]
] # last

[station]
title = "d"
|})
    (remove source ~path:[ "channels", 1; "shows", 0 ]);
  Alcotest.(check (option string)) "the first entry of an array goes to the end of its table"
    (Some "[[channels]]\nid = \"one\"\n\n[[channels.shows]]\ntitle = \"f\"\n\n# two\n[[channels]]\nid = \"two\"\n")
    (add "[[channels]]\nid = \"one\"\n\n# two\n[[channels]]\nid = \"two\"\n" ~path:[ "channels", 0 ]);
  Alcotest.(check (option string)) "an array written as a value gets no header" None
    (add "[[channels]]\nshows = []\n" ~path:[ "channels", 0 ])

let test_a_standard_table_at_the_path_is_refused () =
  match
    Toml_line_editor.upsert_table_array_entry "[voice.tts.endpoints]\nid = \"only-one\"\n"
      ~path:"voice.tts.endpoints" ~id_key:"id" ~id:"another" ~fields:[]
  with
  | Error (Toml_line_editor.Standard_table_at_path _) -> ()
  | Error other ->
    Alcotest.failf "wrong refusal: %s" (Toml_line_editor.entry_error_message other)
  | Ok produced -> Alcotest.failf "must be refused, but produced:\n%s" produced

(* On a CRLF file every line carries a trailing carriage return, and a header
   test that does not account for it answers no to every header. The editor then
   sees no entries at all and appends a duplicate of one already there. *)
let test_a_crlf_file_still_finds_its_entries () =
  let eol = Printf.sprintf "%c\n" (Char.chr 13) in
  let source =
    String.concat eol [ "[[voice.stt.endpoints]]"; {|id = "whisper-local"|}; "port = 1"; "" ]
  in
  Alcotest.(check (list string)) "the entry is found" [ "whisper-local" ] (ids source);
  let out =
    upsert source ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "port", Some (Toml_line_editor.Int 2) ]
  in
  Alcotest.(check (list string)) "it was updated, not duplicated" [ "whisper-local" ] (ids out)

(* TOML refuses a raw control character inside a basic string, so a value that
   carries one has to be escaped or it kills the line it lands on. The check is
   a round trip rather than a spelling: what matters is that the loader reads
   back the value that was written. *)
let test_a_control_character_is_escaped () =
  let value = Printf.sprintf "a%cb" (Char.chr 7) in
  let line = Toml_line_editor.value_line ~key:"n" ~value:(Toml_line_editor.String value) in
  check_loads "a control character in a value" line;
  Alcotest.(check bool) "no raw control byte is emitted" false
    (String.exists (fun character -> Char.code character < 0x20) line);
  match Otoml.Parser.from_string_result line with
  | Error message -> Alcotest.fail message
  | Ok toml ->
    (match Otoml.find_opt toml Otoml.get_string [ "n" ] with
     | Some read -> Alcotest.(check string) "the value reads back as written" value read
     | None -> Alcotest.fail "the key did not survive the round trip")

(* A comment directly above a header describes that header. An entry appended
   below it inherits a description written for something else, and removing that
   entry would carry the description away. *)
let test_a_new_entry_lands_above_a_comment_documenting_the_next_table () =
  let note = "# documents the section below, not the entry above it" in
  let source =
    String.concat "\n"
      [ "[[voice.stt.endpoints]]"; {|id = "whisper-local"|}; ""; note; "[voice.session]"
      ; "endpoints = []"; "" ]
  in
  let out = upsert source ~path:endpoints ~id_key:"id" ~id:"added" ~fields:[] in
  check_loads "appending before a comment that documents the next table" out;
  Alcotest.(check bool) "the new entry sits above the comment" true
    (index_of out {|id = "added"|} < index_of out note);
  let back =
    Editor.remove_table_array_entry out ~path:endpoints ~id_key:"id" ~id:"added"
  in
  Alcotest.(check string) "and removing it restores the file" source back

(* Two entries claiming one id is already a broken configuration, and this
   editor cannot choose between them. Applying to every match keeps the call
   meaning what it says -- the entry named by this id -- rather than picking one
   silently and leaving the other to be found later. *)
let test_a_duplicated_id_addresses_every_match () =
  let source =
    String.concat "\n"
      [ "[[voice.stt.endpoints]]"; {|id = "whisper-local"|}; "port = 1"; ""
      ; "[[voice.stt.endpoints]]"; {|id = "whisper-local"|}; "port = 2"; "" ]
  in
  let out =
    upsert source ~path:endpoints ~id_key:"id" ~id:"whisper-local"
      ~fields:[ "port", Some (Toml_line_editor.Int 9) ]
  in
  check_loads "editing a duplicated id" out;
  Alcotest.(check int) "every entry carrying the id took the field" 2 (count_line out "port = 9");
  let removed =
    Editor.remove_table_array_entry source ~path:endpoints ~id_key:"id"
      ~id:"whisper-local"
  in
  Alcotest.(check (list string)) "and every one of them is removed" [] (ids removed)


(* A key with a dot in it is not one key with dots: TOML reads it as a path
   into nested tables. Written bare, [edgar.a.poe = "Yuna"] under
   [voice.tts.agent_voices] makes tables named edgar, a and poe, so the mapping
   written is not the mapping meant -- and a reader that asks for the agent
   named "edgar.a.poe" does not find it.

   [key_of_line] has always understood a quoted key. Only the writing side
   never produced one, which is why such a key could not round-trip. *)
let test_a_key_that_is_not_bare_is_quoted () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"edgar.a.poe" ~value:(Some "Yuna")
  in
  Alcotest.(check bool) "the key is written quoted" true
    (has_line out {|"edgar.a.poe" = "Yuna"|});
  Alcotest.(check bool) "and not as a path into tables" false
    (has_line out {|edgar.a.poe = "Yuna"|})

(* And it comes back as the one key it was. Written bare, the second edit
   appended a duplicate instead of replacing the first. *)
let test_a_quoted_key_is_found_again () =
  let once =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"edgar.a.poe" ~value:(Some "Yuna")
  in
  let twice =
    Editor.edit_table_scalar once ~path:round_path
      ~key:"edgar.a.poe" ~value:(Some "Jamie")
  in
  Alcotest.(check bool) "the second edit replaced the first" true
    (has_line twice {|"edgar.a.poe" = "Jamie"|});
  Alcotest.(check bool) "and left no duplicate behind" false
    (has_line twice {|"edgar.a.poe" = "Yuna"|})

(* A bare key stays bare. Quoting every key would rewrite files an operator
   reads, for nothing. *)
let test_a_bare_key_is_left_alone () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"judge" ~value:(Some "new-judge")
  in
  Alcotest.(check bool) "no quotes were added" true
    (has_line out {|judge = "new-judge"|})

(* A quote inside the key is escaped like any other string content, so the
   line it lands on still parses. *)
let test_a_key_with_a_quote_is_escaped () =
  let out =
    Editor.edit_table_scalar fixture ~path:round_path
      ~key:"say \"hi\"" ~value:(Some "Yuna")
  in
  Alcotest.(check bool) "the inner quotes are escaped" true
    (has_line out {|"say \"hi\"" = "Yuna"|})

(* The reader has to find the key the writer wrote, or the second edit appends
   a duplicate and the file stops loading. *)
let check_set_twice_keeps_one_line ~key =
  let source = "[voice.tts.agent_voices]\n" in
  let set text value =
    Editor.edit_table_scalar text ~path:"voice.tts.agent_voices" ~key
      ~value:(Some value)
  in
  let twice = set (set source "first") "second" in
  check_loads "setting a quoted key twice" twice;
  Alcotest.(check (list string)) "the header and one key line"
    [ "[voice.tts.agent_voices]"; Toml_line_editor.scalar_line ~key ~value:"second" ]
    (lines_of twice);
  match Otoml.Parser.from_string_result twice with
  | Error message -> Alcotest.fail message
  | Ok document ->
    Alcotest.(check (option string)) "the second value is the one read back" (Some "second")
      (Otoml.find_opt document Otoml.get_string [ "voice"; "tts"; "agent_voices"; key ])

let test_an_equals_sign_in_a_quoted_key_is_not_the_separator () =
  check_set_twice_keeps_one_line ~key:"a=b";
  let cleared =
    Editor.edit_table_scalar "[t]\n\"a=b\" = \"v\"\nother = 1\n" ~path:"t"
      ~key:"a=b" ~value:None
  in
  Alcotest.(check string) "removing it finds the line" "[t]\nother = 1\n" cleared

(* The writer escapes a control character as [\u0001]; the reader has to decode
   that escape to the same key. *)
let test_a_unicode_escape_in_a_key_reads_back_as_written () =
  check_set_twice_keeps_one_line ~key:(Printf.sprintf "x%cy" (Char.chr 1));
  Alcotest.(check (option (list string))) "the escape decodes"
    (Some [ "A" ])
    (Toml_line_editor.key_path_of_line {|"\u0041" = 1|})

(* [\u] takes exactly four hex digits, as the loader reads it, even when hex
   letters follow. Otoml alone reads eight here and names another key, which
   is why the loader splits the escape first; a reader that followed Otoml
   would miss the line and append a second one. *)
let test_a_unicode_escape_before_hex_letters_reads_back_as_written () =
  let key = Printf.sprintf "%ccafe" (Char.chr 1) in
  let source = "[voice.tts.agent_voices]\n" in
  let set text value =
    Editor.edit_table_scalar text ~path:"voice.tts.agent_voices" ~key
      ~value:(Some value)
  in
  Alcotest.(check (list string)) "the header and one key line"
    [ "[voice.tts.agent_voices]"; {|"\u0001cafe" = "second"|} ]
    (lines_of (set (set source "first") "second"))

(* ["foo".bar] is the path foo, bar, so foo is already a table. Rewriting that
   line would replace the table with a string and drop bar without a word;
   adding [foo = "z"] beside it makes the loader refuse the file as a second
   definition of foo. The edit is refused instead and names the table. *)
let test_setting_a_key_a_dotted_path_holds_is_refused () =
  let source = "[t]\n\"foo\".bar = 1\nother = 2\n" in
  check_loads "the source" source;
  match Toml_line_editor.edit_table_scalar source ~path:"t" ~key:"foo" ~value:(Some "z") with
  | Error (Toml_line_editor.Key_held_as_table key) ->
    Alcotest.(check string) "the refusal names the table" "t.foo" key
  | Error ((Toml_line_editor.Unclosed _ | Toml_line_editor.Unparsable _) as other) ->
    Alcotest.failf "wrong refusal: %s" (Toml_line_editor.refusal_message other)
  | Ok produced -> Alcotest.failf "a key held as a table was set:\n%s" produced

(* A multi-line basic string may end in one or two quotes before its closing
   delimiter: four quotes after x close the string, and the string holds x and
   one quote. The array goes on to a second element and its closing bracket on
   the same line; missing that bracket leaves the rest of the table inside the
   array, and the edit appends a second [k]. *)
let test_an_array_closes_after_a_string_ending_in_a_quote () =
  let source = "[t]\narr = [\"\"\"\nx\"\"\"\", \"y\"]\nk = \"old\"\n" in
  check_loads "the source" source;
  let out = Editor.edit_table_scalar source ~path:"t" ~key:"k" ~value:(Some "new") in
  Alcotest.(check string) "only k changes" "[t]\narr = [\"\"\"\nx\"\"\"\", \"y\"]\nk = \"new\"\n" out;
  check_loads "the edit" out

(* The scanner is a lexer; Otoml is the judge. On a file the
   loader reads, every structural line starts a block that parses alone, and
   no block parses without its last line, so the scanner neither cuts a value
   short nor runs past its end. *)
let grammar_agreement_cases =
  [ "string closed after a quote", "[t]\narr = [\"\"\"\nx\"\"\"\", \"y\"]\nk = \"old\"\n"
  ; "string closed after two quotes", "[t]\ns = \"\"\"\nx\"\"\"\"\"\nk = 1\n"
  ; "literal closed after a quote", "[t]\ns = \'\'\'\nx\'\'\'\'\nk = 1\n"
  ; "quotes inside a string", "[t]\ns = \"\"\"\na \"\" b \\\"\"\" c\n\"\"\"\nk = 1\n"
  ; "brackets inside strings", "[t]\na = [\n  \"]\",\n  \'[\',\n]\nk = 1\n"
  ; "comment inside an array", "[t]\na = [ # ]\n  1,\n]\nk = 1\n"
  ; "nested arrays", "[t]\na = [\n  [1, 2],\n  [\n    3,\n  ],\n]\nk = 1\n"
  ; "header text inside a string", "[t]\ns = \'\'\'\n[u]\nk = 2\n\'\'\'\nk = 1\n"
  ; "CRLF", "[t]\r\na = [\r\n  1,\r\n]\r\nk = 1\r\n"
  ]

let test_the_scanner_agrees_with_the_grammar () =
  List.iter
    (fun (name, source) ->
       check_loads name source;
       let lines = lines_of source in
       let flags = Toml_line_editor.structural_lines lines in
       let parses block =
         Result.is_ok (Otoml.Parser.from_string_result (String.trim (String.concat "\n" block)))
       in
       let rec blocks acc current = function
         | [] -> List.rev (List.rev current :: acc)
         | (line, true) :: rest when current <> [] -> blocks (List.rev current :: acc) [ line ] rest
         | (line, (true | false)) :: rest -> blocks acc (line :: current) rest
       in
       List.iter
         (fun block ->
            Alcotest.(check bool) (name ^ ": a block parses alone") true (parses block);
            match List.rev block with
            | _ :: (_ :: _ as shorter) ->
              Alcotest.(check bool) (name ^ ": and not without its last line") false
                (parses (List.rev shorter))
            | [ _ ] | [] -> ())
         (blocks [] [] (List.combine lines flags)))
    grammar_agreement_cases

let test_bool_edits_preserve_inline_comments () =
  List.iter (fun (key, spelling) ->
    List.iter (fun suffix ->
      let line = spelling ^ " = true" ^ suffix in
      let expected = Toml_line_editor.render_key key ^ " = false" ^ suffix in
      let source = "[machines.msx]\n" ^ line ^ "\n[machines.dos]\nenabled = true\n" in
      let out = Editor.edit_table_bool source ~path:"machines.msx" ~key ~value:false in
      Alcotest.(check string) "table bool keeps its exact comment suffix"
        ("[machines.msx]\n" ^ expected ^ "\n[machines.dos]\nenabled = true\n") out;
      check_loads "comment-preserving table bool" out)
      [" # operator note"; "\t # # chained marker"; "#adjacent"; " # CRLF note\r"; "\r"])
    ["enabled", "enabled"; "enabled#note", "\"enabled#note\"";
     "enabled#note", "'enabled#note'"]

let test_inline_assignment_keeps_the_other_members_source () =
  let sibling = {|lanes = { fast = { candidates = [
  "p.m", # primary slot
  "p.n",
] } } } # runtime settings
|} in
  List.iter (fun declarations ->
    let source = "runtime = { " ^ declarations ^ ", " ^ sibling in
    let changed =
      match Toml_line_editor.edit_nested_scalar source ~path:[ "runtime"; "assignments" ]
        ~key:"alpha" ~value:None with
      | Ok text -> text
      | Error error -> Alcotest.fail (Toml_line_editor.nested_edit_error_message error)
    in
    Alcotest.(check bool) "the other member and its comments are retained byte for byte"
      true (String.ends_with ~suffix:sibling changed);
    let parsed = Otoml.Parser.from_string changed in
    Alcotest.(check (option string)) "the assignment is removed" None
      (Otoml.find_opt parsed Otoml.get_string [ "runtime"; "assignments"; "alpha" ]))
    [ {|assignments = { alpha = "p.m" }|}
    ; {|default = "p.n", assignments.alpha = "p.m"|} ]

let test_bool_comment_edit_ignores_multiline_content () =
  List.iter (fun quote ->
    let prefix = "[machines.msx]\nnotes = " ^ quote ^ "\n[machines.msx]\nenabled = true # string data\n" ^ quote ^ "\n" in
    let source = prefix ^ "enabled = true\t# real operator note\n" in
    let out = Editor.edit_table_bool source ~path:"machines.msx" ~key:"enabled" ~value:false in
    Alcotest.(check string) "only the structural boolean changes"
      (prefix ^ "enabled = false\t# real operator note\n") out;
    check_loads "comment edit beside a multiline string" out)
    ["\"\"\""; "'''"]

let test_a_table_array_member_does_not_own_a_root_edit () =
  let before = {|[[other]]
runtime = { assignments.alpha = "other.value" }

[runtime]
|} in
  let source = before ^ {|assignments.alpha = "p.m"|} in
  let edited =
    match Toml_line_editor.edit_nested_scalar source ~path:[ "runtime"; "assignments" ]
      ~key:"alpha" ~value:(Some (String "p.n")) with
    | Ok text -> text
    | Error error -> Alcotest.fail (Toml_line_editor.nested_edit_error_message error)
  in
  Alcotest.(check string) "only the document's assignment changes"
    (before ^ {|assignments.alpha = "p.n"|}) edited

let test_bool_entry_edit_preserves_inline_comment () =
  let source = "[[voice.stt.endpoints]]\nid = \"local\"\nenabled = true # operator note\n" in
  let out = upsert source ~path:endpoints ~id_key:"id" ~id:"local"
      ~fields:["enabled", Some (Toml_line_editor.Bool false)] in
  Alcotest.(check string) "typed entry bool retains its comment"
    "[[voice.stt.endpoints]]\nid = \"local\"\nenabled = false # operator note\n" out;
  check_loads "comment-preserving typed entry bool" out

let test_nested_bool_preserves_binding_layouts () =
  List.iter (fun (name, declaration, path, expected_price) ->
    let source = declaration ^ "\n[unrelated]\nnotes = \"keep this\"\n" in
    let changed = match Toml_line_editor.edit_nested_scalar source ~path
        ~key:"wizard-default" ~value:(Some (Bool true)) with
      | Ok changed -> changed | Error _ -> Alcotest.fail (name ^ ": edit refused") in
    let parsed = Otoml.Parser.from_string changed in
    if name = "dotted binding" then
      Alcotest.(check bool) "dotted declaration must not acquire a conflicting table header" false
        (has_line changed "[account.old]");
    Alcotest.(check bool) (name ^ ": default is a typed boolean") true
      (Otoml.find parsed Otoml.get_boolean (path @ ["wizard-default"]));
    Alcotest.(check string) (name ^ ": unrelated statement retained") "keep this"
      (Otoml.find parsed Otoml.get_string ["unrelated"; "notes"]);
    Option.iter (fun price -> Alcotest.(check (float 0.)) (name ^ ": float remains exact") price
      (Otoml.find parsed Otoml.get_float (path @ ["price-input"]))) expected_price;
    check_comments_unchanged source changed;
    let repeated = match Toml_line_editor.edit_nested_scalar changed ~path
        ~key:"wizard-default" ~value:(Some (Bool true)) with
      | Ok text -> text | Error _ -> Alcotest.fail "repeat refused" in
    Alcotest.(check string) (name ^ ": repeat is idempotent") changed repeated)
    ["implicit binding in inline parent", "account = {}", ["account"; "old"], None;
     "implicit binding in nested inline parent", "root = { account = {} }", ["root"; "account"; "old"], None;
     "inline binding", "[account]\n# operator note\nold = { max-context = 8192, price-input = 0.075 }", ["account"; "old"], Some 0.075;
     "inline explicit false", "[account]\nold = { wizard-default = false, price-input = 0.004 } # keep trailing", ["account"; "old"], Some 0.004;
     "nested inline quoted IDs", "'account.one' = { 'model.v1' = { price-input = 0.123456789012345 } }", ["account.one"; "model.v1"], Some 0.123456789012345;
     "dotted binding", "[account]\nold.price-input = 0.075", ["account"; "old"], Some 0.075;
     "dotted existing false", "[account]\nold.price-input = 0.075\nold.wizard-default = false", ["account"; "old"], Some 0.075;
     "implicit model-set binding", "[providers.account]\nmodel-set = \"shared\"", ["account"; "old"], None]

(* #46981 -- declarations TOML 1.0 forbids and Otoml merges. Each text below
   parses with Otoml, which is why the loader kept working while a strict
   reader refused the file. *)
module Redefinition = Toml_table_redefinition

let redefinitions text =
  (match Otoml.Parser.from_string_result text with
   | Ok _ -> ()
   | Error detail -> Alcotest.failf "the case is about a text Otoml reads, got: %s" detail);
  match Redefinition.violations text with
  | Ok found -> List.map (fun (found : Redefinition.located) -> found.line, found.violation) found
  | Error unreadable -> Alcotest.fail (Redefinition.unreadable_to_string unreadable)
;;

let inline_extended ~inline_table by = Redefinition.Inline_table_extended { inline_table; by }

let check_redefinitions label expected text =
  Alcotest.(check bool) label true (redefinitions text = expected)
;;

(* otoml 2.x refuses to extend an inline table with an array-of-tables header
   where otoml 1.x merged the two (#46981). Where the parser is itself the
   strict reader the case holds without a report; the redefinition reader
   judges each line on its own and cannot see a whole-document refusal. *)
let check_redefinitions_unless_refused label expected text =
  match Otoml.Parser.from_string_result text with
  | Error _ -> ()
  | Ok _ -> check_redefinitions label expected text

let test_a_header_under_an_inline_table_is_reported () =
  check_redefinitions_unless_refused "the header the assignment writer appended"
    [ 2, inline_extended ~inline_table:[ "runtime" ] (Redefinition.Header [ "runtime"; "assignments" ]) ]
    "runtime = { default = \"a.b\" }\n[runtime.assignments]\n\"k\" = \"a.b\"\n";
  check_redefinitions_unless_refused "an array of tables under it is the same"
    [ 2, inline_extended ~inline_table:[ "runtime" ] (Redefinition.Header [ "runtime"; "lanes" ]) ]
    "runtime = { default = \"a.b\" }\n[[runtime.lanes]]\nid = \"x\"\n";
  check_redefinitions_unless_refused "an inline table inside a section is addressed from its header"
    [ 4, inline_extended ~inline_table:[ "egress"; "keepers" ]
           (Redefinition.Header [ "egress"; "keepers"; "alder" ]) ]
    "[egress]\nkeepers = { beta = { allow = [] } }\n\n[egress.keepers.alder]\nallow = []\n";
  check_redefinitions_unless_refused "a dotted key reaching into it"
    [ 2, inline_extended ~inline_table:[ "runtime" ] (Redefinition.Dotted_key [ "runtime" ]) ]
    "runtime = { default = \"a.b\" }\nruntime.fallback = \"c.d\"\n"
;;

let test_a_header_over_dotted_keys_is_reported () =
  check_redefinitions "the table the dots define"
    [ 3, Redefinition.Dotted_table_reopened [ "runtime" ] ]
    "runtime.default = \"a.b\"\n\n[runtime]\nfallback = \"c.d\"\n";
  check_redefinitions "a dotted key inside a section"
    [ 4, Redefinition.Dotted_table_reopened [ "runtime"; "assignments" ] ]
    "[runtime]\nassignments.k = \"a.b\"\n\n[runtime.assignments]\nj = \"a.b\"\n"
;;

let test_declarations_toml_allows_are_not_reported () =
  check_redefinitions "a sub-table of a table dotted keys define" []
    "runtime.default = \"a.b\"\n\n[runtime.assignments]\nk = \"a.b\"\n";
  check_redefinitions "an inline table nobody adds to" []
    "runtime = { default = \"a.b\", assignments = { k = \"a.b\" } }\n\n[egress.keepers.k]\nallow = []\n";
  check_redefinitions "a header spelled inside a multi-line string is data" []
    "runtime = { default = \"a.b\" }\n[autonomous]\nwake_prompt = \"\"\"\n[runtime.assignments]\nk = \"a.b\"\n\"\"\"\n";
  check_redefinitions "each entry of an array of tables is its own scope" []
    "[[providers]]\nid = \"a\"\nlimits = { rpm = 1 }\ncaps.tools = true\n\n[[providers]]\nid = \"b\"\n\n[providers.limits]\nrpm = 2\n\n[providers.caps]\ntools = false\n";
  check_redefinitions "a CRLF file reads the same" []
    "[runtime]\r\ndefault = \"a.b\"\r\nmedia_failover = [\r\n  \"a.b\",\r\n]\r\n"
;;

let test_the_same_declaration_is_recognised_after_its_line_moves () =
  let located text =
    match Redefinition.violations text with
    | Ok [ found ] -> found
    | Ok _ | Error _ -> Alcotest.fail "expected one declaration"
  in
  let before = located "runtime = { default = \"a.b\" }\n[runtime.assignments]\nk = \"a.b\"\n" in
  let moved =
    located "# a note\n\nruntime = { default = \"a.b\" }\n[runtime.assignments]\nk = \"c.d\"\n"
  in
  let other = located "runtime = { default = \"a.b\" }\n[runtime.lanes.x]\ncandidates = []\n" in
  Alcotest.(check bool) "the same header two lines down" true
    (Redefinition.same_violation before moved);
  Alcotest.(check bool) "another header under the same inline table" false
    (Redefinition.same_violation before other);
  Alcotest.(check (pair int int)) "the report names both lines" (4, 3)
    (moved.line, moved.first_defined_at)
;;

(* ── values left open ── *)

(* A value still open when the file ends: every later key and header reads as
   part of it. A guess at where it ends would set [k] by writing the rest of the
   file back as one line, and the file that comes out loads, so no check of the
   result would see what was lost. Every editor refuses such a file instead and
   names the line the value opens on. *)
let check_unclosed what ~line ~key = function
  | Toml_line_editor.Unclosed unclosed ->
    Alcotest.(check (pair int (option string))) what (line, key)
      (unclosed.line, unclosed.key)
  | (Toml_line_editor.Unparsable _ | Toml_line_editor.Key_held_as_table _) as other ->
    Alcotest.failf "%s: wrong refusal: %s" what (Toml_line_editor.refusal_message other)

(* Every editor, given [source], refuses it; [check] judges each refusal and
   [check_nested] the one {!Toml_line_editor.edit_nested_scalar} gives. *)
let every_editor_refuses source ~check ~check_nested =
  let refused what = function
    | Ok produced ->
      Alcotest.failf "%s: the file must be refused, but the edit produced:\n%s" what produced
    | Error refusal -> check what refusal
  in
  refused "setting the open key"
    (Toml_line_editor.edit_table_scalar source ~path:"t" ~key:"k" ~value:(Some "new"));
  refused "removing the open key"
    (Toml_line_editor.edit_table_scalar source ~path:"t" ~key:"k" ~value:None);
  refused "setting the key after it"
    (Toml_line_editor.edit_table_scalar source ~path:"t" ~key:"other" ~value:(Some "2"));
  refused "setting a key in the next table"
    (Toml_line_editor.edit_table_int source ~path:"u" ~key:"x" ~value:3);
  refused "a bool" (Toml_line_editor.edit_table_bool source ~path:"t" ~key:"k" ~value:true);
  refused "a float" (Toml_line_editor.edit_table_float source ~path:"t" ~key:"k" ~value:1.5);
  refused "a multi-line array"
    (Toml_line_editor.edit_table_multiline_array source ~path:"t" ~key:"k" ~values:[ "a" ]);
  refused "removing an entry"
    (Toml_line_editor.remove_table_array_entry source ~path:"t" ~id_key:"id" ~id:"a");
  (match
     Toml_line_editor.upsert_table_array_entry source ~path:"e" ~id_key:"id" ~id:"a" ~fields:[]
   with
   | Error (Toml_line_editor.Entry_refused refusal) -> check "adding an entry" refusal
   | Error ((Toml_line_editor.Inline_key_at_path _ | Toml_line_editor.Standard_table_at_path _)
            as other) ->
     Alcotest.failf "adding an entry: wrong refusal: %s"
       (Toml_line_editor.entry_error_message other)
   | Ok produced -> Alcotest.failf "adding an entry: produced:\n%s" produced);
  (match Toml_line_editor.remove_table source ~path:"t" with
   | Toml_line_editor.Table_removal_refused refusal -> check "removing the table" refusal
   | Toml_line_editor.Table_removed produced ->
     Alcotest.failf "removing the table: produced:\n%s" produced
   | Toml_line_editor.Table_absent -> Alcotest.fail "removing the table: absent");
  (match Toml_line_editor.rename_table source ~path:"t" ~to_path:"v" with
   | Toml_line_editor.Table_rename_refused refusal -> check "renaming the table" refusal
   | Toml_line_editor.Table_renamed produced ->
     Alcotest.failf "renaming the table: produced:\n%s" produced
   | Toml_line_editor.Table_rename_absent | Toml_line_editor.Table_rename_conflict ->
     Alcotest.fail "renaming the table: refused for another reason");
  match Toml_line_editor.edit_nested_scalar source ~path:[ "t"; "deep" ] ~key:"on" ~value:(Some (Bool true)) with
  | Error nested -> check_nested nested
  | Ok produced -> Alcotest.failf "a nested bool: produced:\n%s" produced

let check_every_editor_refuses source ~line ~key =
  every_editor_refuses source
    ~check:(fun what refusal -> check_unclosed what ~line ~key refusal)
    ~check_nested:(function
      | Toml_line_editor.Unclosed_nested_value unclosed ->
        Alcotest.(check (pair int (option string))) "nested scalar edit" (line, key)
          (unclosed.line, unclosed.key)
      | Toml_line_editor.Invalid_document | Toml_line_editor.Unreachable_table ->
        Alcotest.fail "nested scalar edit refused for another reason")

let test_an_array_left_open_refuses_every_edit () =
  check_every_editor_refuses "[t]\nk = [1, 2\nother = 1\n\n[u]\nx = 2\n" ~line:2 ~key:(Some "k")

let test_a_multi_line_string_left_open_refuses_every_edit () =
  check_every_editor_refuses
    "[t]\nk = \"\"\"\nhello\nother = 1\n\n[u]\nx = 2\n" ~line:2 ~key:(Some "k");
  check_every_editor_refuses
    "# note\n[t]\nk = '''\nhello\n[u]\nx = 2\n" ~line:3 ~key:(Some "k")

(* The last value may close on the last line, with or without a newline after
   it: that is a file whose values all close, and it is edited. *)
let test_a_value_that_closes_on_the_last_line_is_edited () =
  let source = "[t]\nother = 1\nk = [\n  1,\n]" in
  Alcotest.(check string) "the key before it is set"
    "[t]\nother = 2\nk = [\n  1,\n]\n"
    (Editor.edit_table_int source ~path:"t" ~key:"other" ~value:2);
  Alcotest.(check string) "the closed value is replaced whole"
    "[t]\nother = 1\nk = \"z\"\n"
    (Editor.edit_table_scalar source ~path:"t" ~key:"k" ~value:(Some "z"))

let test_the_redefinition_reader_reports_a_value_left_open () =
  match Redefinition.violations "[t]\nk = [1,\n[u]\nx = 2\n" with
  | Error unreadable ->
    Alcotest.(check int) "the line the value opens on" 2 unreadable.unreadable_line
  | Ok _ -> Alcotest.fail "a value left open must not read as declarations"

(* ── files the grammar does not read ── *)

(* The scanner counts brackets; the grammar reads them. In the first file the
   stray bracket on the last line closes, by count, the array [k] opens, so
   setting [k] used to replace all three lines with one: [other] and [m] were
   gone and the file that came out loaded. Removing [t] from the second took
   [u] with it the same way. A file the grammar does not read is refused by
   every editor, whichever key the edit names, and nothing in it is repaired:
   setting the key of a one-line string left open is not a way to fix it. *)
let check_unparsable what = function
  | Toml_line_editor.Unparsable _ -> ()
  | (Toml_line_editor.Unclosed _ | Toml_line_editor.Key_held_as_table _) as other ->
    Alcotest.failf "%s: wrong refusal: %s" what (Toml_line_editor.refusal_message other)

let check_every_editor_refuses_unparsable source =
  Alcotest.(check bool) "the source does not load" true
    (Result.is_error (Otoml.Parser.from_string_result source));
  every_editor_refuses source ~check:check_unparsable ~check_nested:(function
    | Toml_line_editor.Invalid_document -> ()
    | Toml_line_editor.Unclosed_nested_value _ | Toml_line_editor.Unreachable_table ->
      Alcotest.fail "nested scalar edit refused for another reason")

let test_a_stray_bracket_does_not_close_a_value_for_any_editor () =
  check_every_editor_refuses_unparsable "[t]\nk = [1, 2\nother = 1\nm = [3]]\n";
  check_every_editor_refuses_unparsable "[t]\nk = [1, 2\n[u]\nx = [2]]\n"

let test_a_line_the_loader_refuses_is_not_repaired_by_an_edit () =
  check_every_editor_refuses_unparsable "[t]\nk = \"old\nother = 1\n\n[u]\nx = 2\n";
  check_every_editor_refuses_unparsable "[t]\nk = tru\n\n[u]\nx = 2\n"

(* ── keys held as tables ── *)

(* A dotted key that starts with [foo], or a header under [foo], already makes
   [foo] a table. Setting [foo] used to add [foo = ...] beside it, a second
   definition the loader refuses; removing it reported success and left the
   table. Both are refused, and the refusal names the table. *)
let check_held what ~expected = function
  | Ok produced -> Alcotest.failf "%s: a key held as a table was edited:\n%s" what produced
  | Error (Toml_line_editor.Key_held_as_table key) -> Alcotest.(check string) what expected key
  | Error ((Toml_line_editor.Unclosed _ | Toml_line_editor.Unparsable _) as other) ->
    Alcotest.failf "%s: wrong refusal: %s" what (Toml_line_editor.refusal_message other)

let check_every_setter_refuses_the_key source ~path ~key ~expected =
  check_loads "the source" source;
  let held what result = check_held what ~expected result in
  held "a string" (Toml_line_editor.edit_table_scalar source ~path ~key ~value:(Some "new"));
  held "a removal" (Toml_line_editor.edit_table_scalar source ~path ~key ~value:None);
  held "an int" (Toml_line_editor.edit_table_int source ~path ~key ~value:3);
  held "a bool" (Toml_line_editor.edit_table_bool source ~path ~key ~value:true);
  held "a float" (Toml_line_editor.edit_table_float source ~path ~key ~value:1.5);
  held "a multi-line array"
    (Toml_line_editor.edit_table_multiline_array source ~path ~key ~values:[ "a" ])

let test_a_dotted_key_holds_its_first_segment_as_a_table () =
  List.iter
    (fun body ->
       check_every_setter_refuses_the_key ("[voice.stt]\n" ^ body ^ "\nother = 2\n")
         ~path:"voice.stt" ~key:"foo" ~expected:"voice.stt.foo")
    [ "foo.bar = 1"; "\"foo\".bar = 1"; "'foo'.bar = 1"; "foo . bar . baz = 1" ]

let test_a_header_under_the_key_holds_it_as_a_table () =
  List.iter
    (fun source ->
       check_every_setter_refuses_the_key source ~path:"voice.stt" ~key:"foo"
         ~expected:"voice.stt.foo")
    [ "[voice.stt]\nx = 1\n\n[voice.stt.foo]\nbar = 1\n"
    ; "[voice.stt]\nx = 1\n\n[[voice.stt.foo]]\nbar = 1\n"
    ; "[voice.stt.foo.deep]\nbar = 1\n\n[voice.stt]\nx = 1\n"
      (* No [voice.stt] header: a new one would carry the second definition. *)
    ; "[voice.stt.foo]\nbar = 1\n"
    ]

let test_an_entry_field_held_as_a_table_is_refused () =
  List.iter
    (fun source ->
       check_loads "the source" source;
       match
         Toml_line_editor.upsert_table_array_entry source ~path:"e" ~id_key:"id" ~id:"a"
           ~fields:[ "headers", Some (Toml_line_editor.String "y") ]
       with
       | Error (Toml_line_editor.Entry_refused refusal) ->
         check_held "an entry field" ~expected:"e.headers" (Error refusal)
       | Error ((Toml_line_editor.Inline_key_at_path _
                | Toml_line_editor.Standard_table_at_path _) as other) ->
         Alcotest.failf "wrong refusal: %s" (Toml_line_editor.entry_error_message other)
       | Ok produced -> Alcotest.failf "an entry field held as a table was set:\n%s" produced)
    [ "[[e]]\nid = \"a\"\nheaders.x = \"1\"\n"
    ; "[[e]]\nid = \"a\"\n\n[e.headers]\nx = \"1\"\n"
    ]

(* What is set reads back as set. The keys below only look like the table's
   neighbours: a quoted key holding a dot, a key that merely starts with the
   same letters, a table beside the key, and an inline table on the key's own
   line, which is one value the line can replace. Each edit loads, and the
   loader reads the value that was set beside the values that were there. *)
let test_keys_beside_a_table_are_still_set () =
  let read text path =
    match Otoml.Parser.from_string_result text with
    | Ok document -> Otoml.find_opt document Fun.id path
    | Error message -> Alcotest.failf "the edit does not load: %s\n%s" message text
  in
  List.iter
    (fun (name, body, kept) ->
       let source = "[voice.stt]\n" ^ body ^ "\n" in
       check_loads name source;
       let out =
         Editor.edit_table_scalar source ~path:"voice.stt" ~key:"foo" ~value:(Some "new")
       in
       Alcotest.(check bool) (name ^ ": foo reads back as set") true
         (read out [ "voice"; "stt"; "foo" ] = Some (Otoml.TomlString "new"));
       Alcotest.(check bool) (name ^ ": the neighbour is kept") true
         (read out kept = read source kept))
    [ "a quoted dotted key", "\"foo.bar\" = 1", [ "voice"; "stt"; "foo.bar" ]
    ; "a longer key", "foobar.x = 1", [ "voice"; "stt"; "foobar"; "x" ]
    ; "a sibling table", "x = 1\n[voice.stt.foobar]\ny = 2", [ "voice"; "stt"; "foobar"; "y" ]
    ; "an inline table", "foo = { bar = 1 }\nx = 3", [ "voice"; "stt"; "x" ]
    ];
  (* An entry's own sub-table is not another entry's: entry b has none, so
     it takes the field while entry a keeps its table. *)
  let source = "[[e]]\nid = \"a\"\n\n[e.headers]\nx = \"1\"\n\n[[e]]\nid = \"b\"\n" in
  match
    Toml_line_editor.upsert_table_array_entry source ~path:"e" ~id_key:"id" ~id:"b"
      ~fields:[ "headers", Some (Toml_line_editor.String "y") ]
  with
  | Error error -> Alcotest.fail (Toml_line_editor.entry_error_message error)
  | Ok out ->
    (match Otoml.Parser.from_string_result out with
     | Ok document ->
       (match Otoml.find_opt document Fun.id [ "e" ] with
        | Some (Otoml.TomlTableArray [ first; second ]) ->
          Alcotest.(check bool) "entry a keeps its table" true
            (Otoml.find_opt first Fun.id [ "headers"; "x" ] = Some (Otoml.TomlString "1"));
          Alcotest.(check bool) "entry b holds the value" true
            (Otoml.find_opt second Fun.id [ "headers" ] = Some (Otoml.TomlString "y"))
        | Some _ | None -> Alcotest.failf "two entries were expected:\n%s" out)
     | Error message -> Alcotest.failf "the edit does not load: %s\n%s" message out)

(* ── key escapes the loader reads ── *)

(* [\b] and [\f] are TOML escapes the loader decodes. Read as a plain [b], the
   key an operator wrote by hand names another key, and setting it appends a
   second line the loader then refuses as a duplicate. *)
let test_a_backspace_escape_in_a_key_reads_as_the_loader_reads_it () =
  Alcotest.(check (option (list string))) "\\b decodes" (Some [ "a\bc" ])
    (Toml_line_editor.key_path_of_line {|"a\bc" = 1|});
  Alcotest.(check (option (list string))) "\\f decodes" (Some [ "a\012c" ])
    (Toml_line_editor.key_path_of_line {|"a\fc" = 1|});
  let out =
    Editor.edit_table_scalar "[t]\n\"a\\bc\" = \"old\"\n" ~path:"t" ~key:"a\bc"
      ~value:(Some "new")
  in
  Alcotest.(check (list string)) "the line is replaced, not repeated"
    [ "[t]"; {|"a\u0008c" = "new"|} ] (lines_of out);
  check_loads "the edit" out

(* An escape TOML does not have, or a [\u] that names no scalar value, makes the
   loader refuse the line. The editor does not read it as some other key. *)
let test_an_escape_the_loader_refuses_reads_as_no_key () =
  List.iter
    (fun line ->
       Alcotest.(check (option (list string))) line None
         (Toml_line_editor.key_path_of_line line))
    [ {|"a\qb" = 1|}; {|"a\uD800" = 1|}; {|"a\uZZZZ" = 1|}; {|"a\U00110000" = 1|} ]

(* ── \u escapes the keeper loader reads ── *)

(* TOML gives [\u] four hex digits; Otoml alone reads eight when eight
   follow, so it refuses ["caf\u00e9abcd"]. The keeper loader splits the
   trailing hex off first and reads the key caf, U+00E9, abcd. A table header
   or an entry id spelled that way has to name that key in the editor too:
   otherwise the editor misses the table the loader reads and appends a
   second one, or misses the entry. Both readings are compared with
   [cafe_abcd], the key TOML spells. *)
let cafe_abcd = "caf\xc3\xa9abcd"

(* The loader's flat key for [k] in that table: a key that is not bare is
   quoted, its UTF-8 kept as it is. *)
let cafe_abcd_k = "\"" ^ cafe_abcd ^ "\".k"

let keeper_loaded text =
  match Keeper_toml_loader.parse_toml text with
  | Ok document -> document
  | Error detail -> Alcotest.failf "the keeper loader refuses the text: %s" detail

let test_a_unicode_escape_in_a_header_reads_as_the_loader_reads_it () =
  let header = {|["caf\u00e9abcd"]|} in
  Alcotest.(check (option (list string))) "the editor reads the table TOML spells"
    (Some [ cafe_abcd ])
    (match Toml_line_editor.header_of_line header with
     | Some (Toml_line_editor.Table path) -> Some path
     | Some (Toml_line_editor.Table_array _) | None -> None);
  let source = header ^ "\nk = \"old\"\n" in
  Alcotest.(check (option string)) "the loader reads the same table"
    (Some "old")
    (Keeper_toml_loader.toml_string_opt (keeper_loaded source) cafe_abcd_k);
  let out =
    Editor.edit_table_scalar source ~path:{|"caf\u00e9abcd"|} ~key:"k"
      ~value:(Some "new")
  in
  Alcotest.(check (list string)) "the edit lands in that table"
    [ header; {|k = "new"|} ] (lines_of out);
  Alcotest.(check (option string)) "the loader reads the edit"
    (Some "new")
    (Keeper_toml_loader.toml_string_opt (keeper_loaded out) cafe_abcd_k)

let test_a_unicode_escape_in_an_entry_id_reads_as_the_loader_reads_it () =
  let source = {|[[agents]]
id = "caf\u00e9abcd"
|} in
  Alcotest.(check (list string)) "the editor reads the id TOML spells"
    [ cafe_abcd ]
    (Toml_line_editor.table_array_entry_ids source ~path:"agents" ~id_key:"id");
  Alcotest.(check bool) "the loader reads the same id" true
    (match List.assoc_opt "agents" (keeper_loaded source) with
     | Some (Keeper_toml_loader.Toml_table_array
               [ Keeper_toml_loader.Toml_table [ ("id", Keeper_toml_loader.Toml_string id) ] ]) ->
       String.equal id cafe_abcd
     | Some _ | None -> false)

(* The same escape in a value or a key. The editor finds where the value ends,
   so the comment after it stays; it finds the key, so setting it replaces that
   line instead of adding a second one the loader refuses; and it reads the file
   whole, as the redefinition check and the nested bool edit do, where the
   loader reads it. *)
let test_a_unicode_escape_in_a_value_or_a_key_reads_as_the_loader_reads_it () =
  let commented = {|[t]
k = "caf\u00e9abcd" # note
|} in
  Alcotest.(check (list string)) "the comment after the value stays"
    [ "[t]"; {|k = "new" # note|} ]
    (lines_of (Editor.edit_table_scalar commented ~path:"t" ~key:"k" ~value:(Some "new")));
  let keyed = {|[t]
"caf\u00e9abcd" = true
|} in
  Alcotest.(check (list string)) "the key is replaced, not repeated"
    [ "[t]"; "\"" ^ cafe_abcd ^ "\" = false" ]
    (lines_of (Editor.edit_table_bool keyed ~path:"t" ~key:cafe_abcd ~value:false));
  let value = {|[t]
k = "caf\u00e9abcd"
|} in
  ignore (keeper_loaded value : Keeper_toml_loader.toml_doc);
  Alcotest.(check bool) "the redefinition check reads the file" true
    (match Toml_table_redefinition.violations value with
     | Ok [] -> true
     | Ok (_ :: _) | Error _ -> false);
  Alcotest.(check (option bool)) "the nested bool edit reads the file" (Some true)
    (match Toml_line_editor.edit_nested_scalar value ~path:[ "t" ] ~key:"b" ~value:(Some (Bool true)) with
     | Ok out -> Keeper_toml_loader.toml_bool_opt (keeper_loaded out) "t.b"
     | Error (Toml_line_editor.Invalid_document | Toml_line_editor.Unclosed_nested_value _
             | Toml_line_editor.Unreachable_table) -> None)

let () =
  Alcotest.run "toml_line_editor"
    [ ( "comment-preserving edits"
      , [ Alcotest.test_case "nested bool preserves inline dotted and absent bindings" `Quick
            test_nested_bool_preserves_binding_layouts
        ; Alcotest.test_case "an inline scalar edit preserves sibling comments" `Quick
            test_inline_assignment_keeps_the_other_members_source
        ; Alcotest.test_case "an array member cannot shadow a root edit" `Quick
            test_a_table_array_member_does_not_own_a_root_edit
        ; Alcotest.test_case "scalar edit preserves comments" `Quick
            test_scalar_edit_preserves_comments
        ; Alcotest.test_case "scalar remove" `Quick test_scalar_remove
        ; Alcotest.test_case "float edit on a quoted table" `Quick
            test_float_edit_on_a_quoted_table
        ; Alcotest.test_case "a new key goes below the last value" `Quick
            test_a_new_key_goes_below_the_last_value
        ; Alcotest.test_case "a new key goes after a multi-line string" `Quick
            test_a_new_key_goes_after_a_multiline_string
        ; Alcotest.test_case "multi-line array edit preserves comments" `Quick
            test_multiline_array_edit_preserves_comments
        ; Alcotest.test_case "scalar edit is table-scoped" `Quick
            test_scalar_edit_is_table_scoped
        ; Alcotest.test_case "a bracket inside a comment does not close the array" `Quick
            test_multiline_array_close_ignores_bracket_in_comment
        ; Alcotest.test_case "non-bool edits preserve trailing comments" `Quick
            test_non_bool_edits_preserve_trailing_comments
        ] )
    ; ( "table headers"
      , [ Alcotest.test_case "header spellings read as one path" `Quick
            test_header_spellings_read_as_one_path
        ; Alcotest.test_case "a quoted dotted key is one segment" `Quick
            test_a_quoted_dotted_key_is_one_segment
        ; Alcotest.test_case "an array of tables is told apart" `Quick
            test_an_array_of_tables_is_told_apart
        ; Alcotest.test_case "non-header lines are none" `Quick
            test_non_header_lines_are_none
        ; Alcotest.test_case "is_table reads both sides by path" `Quick
            test_is_table_reads_both_sides_by_path
        ; Alcotest.test_case "an edit finds a hand-spelled header" `Quick
            test_an_edit_finds_a_hand_spelled_header
        ] )
    ; ( "array-of-tables entries"
      , [ Alcotest.test_case "entry ids read in file order" `Quick
            test_entry_ids_read_in_file_order
        ; Alcotest.test_case "upsert edits only the addressed entry" `Quick
            test_upsert_edits_only_the_addressed_entry
        ; Alcotest.test_case "setting the same entry again changes nothing" `Quick
            test_setting_the_same_entry_again_changes_nothing
        ; Alcotest.test_case "a float field keeps its point" `Quick
            test_a_float_field_keeps_its_point
        ; Alcotest.test_case "a bool field is not quoted" `Quick
            test_a_bool_field_is_not_quoted
        ; Alcotest.test_case "bool edits preserve inline comments" `Quick
            test_bool_edits_preserve_inline_comments
        ; Alcotest.test_case "bool comment editing ignores multiline content" `Quick
            test_bool_comment_edit_ignores_multiline_content
        ; Alcotest.test_case "typed entry bool preserves inline comment" `Quick
            test_bool_entry_edit_preserves_inline_comment
        ; Alcotest.test_case "a missing field is appended to that entry alone" `Quick
            test_a_field_the_entry_lacks_is_appended_to_it_alone
        ; Alcotest.test_case "a new entry lands after the last one" `Quick
            test_a_new_entry_lands_after_the_last_one
        ; Alcotest.test_case "upsert with no entries yet appends one" `Quick
            test_upsert_with_no_entries_yet_appends_one
        ; Alcotest.test_case "an id inside fields is ignored" `Quick
            test_an_id_inside_fields_is_ignored
        ; Alcotest.test_case "remove drops the entry and its fields" `Quick
            test_remove_drops_the_entry_and_its_fields
        ; Alcotest.test_case "remove keeps the notes above the header" `Quick
            test_remove_keeps_the_notes_written_above_the_header
        ; Alcotest.test_case "removing an absent id changes nothing" `Quick
            test_removing_an_absent_id_changes_nothing
        ; Alcotest.test_case "a table and a table array of one path stay apart" `Quick
            test_a_table_and_a_table_array_of_one_path_stay_apart
        ; Alcotest.test_case "an entry without the id key is skipped" `Quick
            test_an_entry_without_the_id_key_is_skipped
        ; Alcotest.test_case "a value line renders each type" `Quick
            test_a_value_line_renders_each_type
        ; Alcotest.test_case "a header comment is read by the grammar" `Quick
            test_a_header_comment_is_read_by_the_grammar
        ; Alcotest.test_case "add then remove restores the file" `Quick
            test_add_then_remove_restores_the_file
        ; Alcotest.test_case "a None field is dropped from the entry" `Quick
            test_a_none_field_is_dropped_from_the_entry
        ; Alcotest.test_case "a new entry skips its None fields" `Quick
            test_a_new_entry_skips_its_none_fields
        ; Alcotest.test_case "dropping an absent field changes nothing" `Quick
            test_dropping_a_field_the_entry_lacks_changes_nothing
        ] )
    ; ( "what a line editor must not get wrong"
      , [ Alcotest.test_case "removing an entry takes its sub-table" `Quick
            test_removing_an_entry_takes_its_sub_table
        ; Alcotest.test_case "a new entry does not adopt the previous sub-table" `Quick
            test_a_new_entry_does_not_adopt_the_previous_sub_table
        ; Alcotest.test_case "an assignment inside a multi-line string is not a field" `Quick
            test_an_assignment_inside_a_multiline_string_is_not_a_field
        ; Alcotest.test_case "removing beside a multi-line string leaves it closed" `Quick
            test_removing_beside_a_multiline_string_leaves_it_closed
        ; Alcotest.test_case "replacing a multi-line array field closes it" `Quick
            test_replacing_a_multiline_array_field_closes_it
        ; Alcotest.test_case "dropping a multi-line array field closes it" `Quick
            test_dropping_a_multiline_array_field_closes_it
        ; Alcotest.test_case "an inline key at the path is refused" `Quick
            test_an_inline_key_at_the_path_is_refused
        ; Alcotest.test_case "an entry is edited by its place" `Quick
            test_an_entry_is_edited_by_its_place
        ; Alcotest.test_case "a standard table at the path is refused" `Quick
            test_a_standard_table_at_the_path_is_refused
        ; Alcotest.test_case "a CRLF file still finds its entries" `Quick
            test_a_crlf_file_still_finds_its_entries
        ; Alcotest.test_case "a control character is escaped" `Quick
            test_a_control_character_is_escaped
        ; Alcotest.test_case "a new entry lands above a comment for the next table" `Quick
            test_a_new_entry_lands_above_a_comment_documenting_the_next_table
        ; Alcotest.test_case "a duplicated id addresses every match" `Quick
            test_a_duplicated_id_addresses_every_match
        ; Alcotest.test_case "remove_table drops one lane" `Quick
            test_remove_table_drops_one_lane
        ; Alcotest.test_case "remove_table of an absent path is absent" `Quick
            test_remove_table_of_an_absent_path_is_absent
        ; Alcotest.test_case "an inline table without a final newline is absent" `Quick
            test_an_inline_table_without_a_final_newline_is_absent
        ; Alcotest.test_case "a table without a final newline is removed" `Quick
            test_a_table_without_a_final_newline_is_removed
        ; Alcotest.test_case "rename_table moves only the header" `Quick
            test_rename_table_moves_only_the_header
        ; Alcotest.test_case "rename_table refuses a name the file declares" `Quick
            test_rename_table_refuses_a_name_the_file_declares
        ; Alcotest.test_case "rename_table of an absent path is absent" `Quick
            test_rename_table_of_an_absent_path_is_absent
        ; Alcotest.test_case "rename_table ignores target header inside multiline string"
            `Quick test_rename_table_ignores_target_header_inside_multiline_string
        ; Alcotest.test_case "rename_table absent source precedes existing target"
            `Quick test_rename_table_absent_source_precedes_existing_target
        ; Alcotest.test_case "a renamed table keeps the comment behind its name"
            `Quick test_a_renamed_table_keeps_the_comment_behind_its_name
        ; Alcotest.test_case "comments are counted by the grammar"
            `Quick test_comments_are_counted_by_the_grammar
        ; Alcotest.test_case "rename_table allows canonicalizing same path"
            `Quick test_rename_table_allows_canonicalizing_same_path
        ; Alcotest.test_case "rename_table refuses table array and inline key conflicts"
            `Quick test_rename_table_refuses_table_array_and_inline_key_conflicts
        ; Alcotest.test_case "rename_table refuses duplicate source tables"
            `Quick test_rename_table_refuses_duplicate_source_tables
        ] )
    ; ( "tables defined twice for a strict reader"
      , [ Alcotest.test_case "a header under an inline table is reported" `Quick
            test_a_header_under_an_inline_table_is_reported
        ; Alcotest.test_case "a header over dotted keys is reported" `Quick
            test_a_header_over_dotted_keys_is_reported
        ; Alcotest.test_case "declarations TOML allows are not reported" `Quick
            test_declarations_toml_allows_are_not_reported
        ; Alcotest.test_case "the same declaration is recognised after its line moves" `Quick
            test_the_same_declaration_is_recognised_after_its_line_moves
        ] )
    ; ( "keys the writer has to quote"
      , [ Alcotest.test_case "a key that is not bare is quoted" `Quick
            test_a_key_that_is_not_bare_is_quoted
        ; Alcotest.test_case "a quoted key is found again" `Quick
            test_a_quoted_key_is_found_again
        ; Alcotest.test_case "a bare key is left alone" `Quick
            test_a_bare_key_is_left_alone
        ; Alcotest.test_case "a key with a quote is escaped" `Quick
            test_a_key_with_a_quote_is_escaped
        ] )
    ; ( "keys the writer wrote and values that span lines"
      , [ Alcotest.test_case "an equals sign in a quoted key is not the separator" `Quick
            test_an_equals_sign_in_a_quoted_key_is_not_the_separator
        ; Alcotest.test_case "a unicode escape in a key reads back as written" `Quick
            test_a_unicode_escape_in_a_key_reads_back_as_written
        ; Alcotest.test_case "a unicode escape before hex letters reads back as written" `Quick
            test_a_unicode_escape_before_hex_letters_reads_back_as_written
        ; Alcotest.test_case "setting a key a dotted path holds is refused" `Quick
            test_setting_a_key_a_dotted_path_holds_is_refused
        ; Alcotest.test_case "an array closes after a string ending in a quote" `Quick
            test_an_array_closes_after_a_string_ending_in_a_quote
        ; Alcotest.test_case "the scanner agrees with the grammar" `Quick
            test_the_scanner_agrees_with_the_grammar
        ] )
    ; ( "values left open"
      , [ Alcotest.test_case "an array left open refuses every edit" `Quick
            test_an_array_left_open_refuses_every_edit
        ; Alcotest.test_case "a multi-line string left open refuses every edit" `Quick
            test_a_multi_line_string_left_open_refuses_every_edit
        ; Alcotest.test_case "a value that closes on the last line is edited" `Quick
            test_a_value_that_closes_on_the_last_line_is_edited
        ; Alcotest.test_case "the redefinition reader reports a value left open" `Quick
            test_the_redefinition_reader_reports_a_value_left_open
        ] )
    ; ( "files the grammar does not read"
      , [ Alcotest.test_case "a stray bracket does not close a value for any editor" `Quick
            test_a_stray_bracket_does_not_close_a_value_for_any_editor
        ; Alcotest.test_case "a line the loader refuses is not repaired by an edit" `Quick
            test_a_line_the_loader_refuses_is_not_repaired_by_an_edit
        ] )
    ; ( "keys held as tables"
      , [ Alcotest.test_case "a dotted key holds its first segment as a table" `Quick
            test_a_dotted_key_holds_its_first_segment_as_a_table
        ; Alcotest.test_case "a header under the key holds it as a table" `Quick
            test_a_header_under_the_key_holds_it_as_a_table
        ; Alcotest.test_case "an entry field held as a table is refused" `Quick
            test_an_entry_field_held_as_a_table_is_refused
        ; Alcotest.test_case "keys beside a table are still set" `Quick
            test_keys_beside_a_table_are_still_set
        ] )
    ; ( "key escapes the loader reads"
      , [ Alcotest.test_case "a backspace escape in a key reads as the loader reads it" `Quick
            test_a_backspace_escape_in_a_key_reads_as_the_loader_reads_it
        ; Alcotest.test_case "an escape the loader refuses reads as no key" `Quick
            test_an_escape_the_loader_refuses_reads_as_no_key
        ] )
    ; ( "unicode escapes the keeper loader reads"
      , [ Alcotest.test_case "a unicode escape in a header reads as the loader reads it" `Quick
            test_a_unicode_escape_in_a_header_reads_as_the_loader_reads_it
        ; Alcotest.test_case "a unicode escape in an entry id reads as the loader reads it" `Quick
            test_a_unicode_escape_in_an_entry_id_reads_as_the_loader_reads_it
        ; Alcotest.test_case "a unicode escape in a value or a key reads as the loader reads it" `Quick
            test_a_unicode_escape_in_a_value_or_a_key_reads_as_the_loader_reads_it
        ] )
    ]
