open Alcotest

module L = Keeper_toml_loader

let doc =
  [ "keeper.name", L.Toml_string "alpha"
  ; "keeper.turns", L.Toml_int 7
  ; "keeper.temperature", L.Toml_float 0.2
  ; "keeper.enabled", L.Toml_bool true
  ; "keeper.models", L.Toml_string_array [ "fast"; "slow" ]
  ]
;;

let test_accessors () =
  check (option string) "string" (Some "alpha") (L.toml_string_opt doc "keeper.name");
  check (option int) "int" (Some 7) (L.toml_int_opt doc "keeper.turns");
  check bool "float from int"
    true
    (match L.toml_float_opt doc "keeper.turns" with
     | Some value -> Float.equal value 7.0
     | None -> false);
  check bool "bool"
    true
    (match L.toml_bool_opt doc "keeper.enabled" with
     | Some true -> true
     | _ -> false);
  check (list string) "array" [ "fast"; "slow" ]
    (L.toml_string_list doc "keeper.models")
;;

let test_update_field_in_content_preserves_table () =
  let content = "[keeper]\nname = \"old\"\n\n[other]\nname = \"keep\"\n" in
  match L.update_field_in_content ~table:"keeper" ~key:"name" ~value:"new" content with
  | Error msg -> fail msg
  | Ok updated ->
    check bool "updates target table" true
      (String.contains updated 'n'
       && String.starts_with ~prefix:"[keeper]\nname = \"new\"" updated);
    check bool "keeps other table" true
      (String.contains updated '['
       && String.ends_with ~suffix:"[other]\nname = \"keep\"\n" updated)
;;

let test_instruction_edit_preserves_string_bytes () =
  let samples =
    [ "first\nsecond"; "first\r\nsecond\r"; "control\000abcd and \027abcdef"
    ; "quotes \"\"\" and slash \\u0000abcd\n마지막 줄\n" ] in
  List.iter
    (fun instructions ->
      let content = "[keeper]\nname = \"probe\"\ninstructions = \"old\"\n" in
      let updated =
        match L.edit_keeper_fields_in_content content
          [ "instructions", L.Set (L.Toml_string instructions)
          ; "mention_targets", L.Set (L.Toml_string_array [ instructions ]) ] with
        | Ok updated -> updated
        | Error error -> fail error in
      let parsed = match L.parse_toml updated with
        | Ok parsed -> parsed
        | Error error -> fail error in
      check (option string) "saved instructions are read back exactly"
        (Some instructions) (L.toml_string_opt parsed "keeper.instructions");
      check (list string) "saved string arrays are read back exactly"
        [ instructions ] (L.toml_string_list parsed "keeper.mention_targets"))
    samples
;;

let test_unicode_escape_respects_toml_string_modes () =
  let content = {|[keeper]
instructions = """one\u0000abcd
two"""
literal = '\u0000abcd'
escaped = "\\u0000abcd"
multiline_literal = '''\u0000abcd'''
literal_line = '''first\
second'''
initial_newline = """\nfirst"""
initial_crlf = """\r\nfirst"""
quoted = """"quoted""""
# \u0000abcd is a comment, not a string
after = "\u0041bcde"
|} ^ "literal_quote = " ^ String.make 7 '\'' ^ "\n"
   ^ "literal_two_quotes = " ^ String.make 8 '\'' ^ "\n"
   ^ "basic_quote = " ^ String.make 7 '"' ^ "\n"
   ^ "basic_two_quotes = " ^ String.make 8 '"' ^ "\n" in
  let parsed = match L.parse_toml content with
    | Ok parsed -> parsed
    | Error error -> fail error in
  List.iter
    (fun (key, expected) ->
      check (option string) key (Some expected) (L.toml_string_opt parsed key))
    [ "keeper.instructions", "one\000abcd\ntwo"
    ; "keeper.literal", "\\u0000abcd"
    ; "keeper.escaped", "\\u0000abcd"
    ; "keeper.multiline_literal", "\\u0000abcd"
    ; "keeper.literal_line", "first\\\nsecond"
    ; "keeper.initial_newline", "\nfirst"
    ; "keeper.initial_crlf", "\r\nfirst"
    ; "keeper.quoted", "\"quoted\""
    ; "keeper.after", "Abcde"
    ; "keeper.literal_quote", "'"
    ; "keeper.literal_two_quotes", "''"
    ; "keeper.basic_quote", "\""
    ; "keeper.basic_two_quotes", "\"\"" ]
;;

let test_escaped_keys_keep_multiline_contents_out_of_the_editor () =
  let fixtures =
    [ {|[keeper.sub]
"\u0041BCDE_X" = """
[keeper]
instructions = "decoy"
"""
[keeper]
instructions = "real"
|}
    ; {|[keeper."\u0061bcde"]
value = """
[keeper]
instructions = "decoy"
"""
[keeper]
instructions = "real"
|} ] in
  List.iter
    (fun content ->
      let parse text = match L.parse_toml text with
        | Ok doc -> doc | Error error -> fail error in
      let before = parse content in
      let updated = match L.update_field_in_content
          ~table:"keeper" ~key:"instructions" ~value:"NEW" content with
        | Ok updated -> updated | Error error -> fail error in
      let after = parse updated in
      check (option string) "the real instructions are changed" (Some "NEW")
        (L.toml_string_opt after "keeper.instructions");
      List.iter
        (fun (key, value) ->
          if key <> "keeper.instructions" then
            check bool "unrelated fields remain unchanged" true
              (List.assoc_opt key after = Some value))
        before)
    fixtures
;;

let test_error_line_after_initial_escape () =
  let source = "instructions = \"\"\"\\nkeep\"\"\"\nnetwork_mode = INVALID\n" in
  match L.parse_toml source with
  | Ok _ -> fail "invalid TOML was accepted"
  | Error detail ->
      check bool "error reports the original second line" true
        (String.starts_with ~prefix:"Syntax error on line 2," detail)
;;

let test_editor_newline_validation_does_not_change_manifest_reader () =
  let source = "[keeper]\ninstructions = \"first\\\n  second\"\n" in
  check bool "editor refuses a malformed single-line string" true
    (Result.is_error (L.normalize_editor_source source));
  check bool "the writer enforces the same refusal" true
    (Result.is_error (L.edit_keeper_fields_in_content source [ "instructions", L.Remove ]));
  match L.parse_toml source with
  | Error error -> fail error
  | Ok doc ->
      check (option string) "manifest reader keeps its existing behavior"
        (Some "first  second") (L.toml_string_opt doc "keeper.instructions")
;;

let with_temp_toml content f =
  let path = Filename.temp_file "keeper-toml-loader" ".toml" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
      Out_channel.with_open_bin path (fun channel -> output_string channel content);
      f path)
;;

let test_nested_table_edits_follow_semantic_path () =
  with_temp_toml
    "[keeper]\nname = \"probe\"\nmention_targets = [\"fs\"]\n\n[keeper.skills]\nnames = [\"old\"]\n\n[keeper.tools]\nnative = \"read\"\n"
    (fun path ->
      let edit fields =
        match L.edit_keeper_toml_fields_strict_staged ~path fields with
        | Ok () -> ()
        | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
      in
      edit
        [ "skills.names", L.Set (L.Toml_string_array [ "ocaml-coding" ])
        ; "mention_targets", L.Set (L.Toml_string_array [ "core"; "fs" ])
        ];
      let parse label =
        let content = In_channel.with_open_bin path In_channel.input_all in
        match L.parse_toml content with
        | Ok doc -> doc
        | Error error -> failf "%s: %s" label error
      in
      let updated = parse "updated nested tables" in
      check (list string) "nested Skill updated" [ "ocaml-coding" ]
        (L.toml_string_list updated "keeper.skills.names");
      check (list string) "sibling array updated" [ "core"; "fs" ]
        (L.toml_string_list updated "keeper.mention_targets");
      check (option string) "unrelated nested tool field preserved" (Some "read")
        (L.toml_string_opt updated "keeper.tools.native");
      edit [ "skills.names", L.Remove ];
      let removed = parse "removed nested key" in
      check bool "nested Skill key removed" true
        (List.assoc_opt "keeper.skills.names" removed = None);
      check (list string) "sibling array survives removal" [ "core"; "fs" ]
        (L.toml_string_list removed "keeper.mention_targets"))
;;

let test_dotted_assignments_follow_semantic_path () =
  with_temp_toml
    "[keeper]\nskills.names = [\"old\"]\nmention_targets = [\"fs\"]\ntools.native = \"read\"\n"
    (fun path ->
      (match
         L.edit_keeper_toml_fields_strict_staged
           ~path
           [ "skills.names", L.Set (L.Toml_string_array [])
           ; "mention_targets", L.Set (L.Toml_string_array [ "core" ])
           ]
       with
       | Ok () -> ()
       | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error));
      let content = In_channel.with_open_bin path In_channel.input_all in
      match L.parse_toml content with
      | Error error -> fail error
      | Ok doc ->
        check (list string) "dotted Skill updated" []
          (L.toml_string_list doc "keeper.skills.names");
        check (list string) "dotted sibling array updated" [ "core" ]
          (L.toml_string_list doc "keeper.mention_targets");
        check (option string) "dotted native posture preserved" (Some "read")
          (L.toml_string_opt doc "keeper.tools.native"))
;;

let test_update_field_preserves_trailing_comments () =
  let source =
    {|[keeper]
network_mode = "none"  # 메모
turns = 7 # turn limit
always_allow = false # safety
url = "https://example.test/a#frag" # endpoint
plain_hash = "https://example.test/b#frag"
mention_targets = [
  "a",
]  # targets
|}
  in
  let has_line content line =
    List.mem line (String.split_on_char '\n' content)
  in
  let require label = function
    | Ok v -> v
    | Error msg -> failf "%s: %s" label msg
  in
  let s1 =
    L.update_field_in_content ~table:"keeper" ~key:"network_mode" ~value:"inherit" source
    |> require "network_mode"
  in
  check bool "string preserves trailing comment" true
    (has_line s1 {|network_mode = "inherit"  # 메모|});
  let s2 =
    L.edit_keeper_fields_in_content s1
      [ "turns", L.Set (L.Toml_int 12)
      ; "always_allow", L.Set (L.Toml_bool true)
      ]
    |> require "turns and always_allow"
  in
  check bool "int preserves trailing comment" true
    (has_line s2 "turns = 12 # turn limit");
  check bool "bool preserves trailing comment" true
    (has_line s2 "always_allow = true # safety");
  let s3 =
    L.update_field_in_content ~table:"keeper" ~key:"url" ~value:"https://example.test/next" s2
    |> require "url"
  in
  check bool "hash inside string ignored while trailing comment kept" true
    (has_line s3 {|url = "https://example.test/next" # endpoint|});
  let s4 =
    L.update_field_in_content ~table:"keeper" ~key:"plain_hash" ~value:"https://example.test/clean" s3
    |> require "plain_hash"
  in
  check bool "hash inside string without comment stays comment-free" true
    (has_line s4 {|plain_hash = "https://example.test/clean"|});
  let s5 =
    L.edit_keeper_fields_in_content s4
      [ "mention_targets", L.Set (L.Toml_string_array [ "b" ]) ]
    |> require "mention_targets"
  in
  check bool "multiline value preserves closing trailing comment" true
    (has_line s5 {|mention_targets = ["b"]  # targets|})
;;

let test_inline_keeper_fields () =
  let source =
    {|[keeper]
name = "test"
tools = { native = "read", masc_enabled = true, "a.b" = "#, = { unchanged }" } # preserve
skills = { names = ["old"] }
|}
  in
  let edit source fields =
    match L.edit_keeper_fields_in_content source fields with
    | Ok text -> text
    | Error detail -> fail detail
  in
  let parse source = match L.parse_toml source with Ok doc -> doc | Error detail -> fail detail in
  let original = parse source in
  let edits =
    [ "tools.masc_enabled", L.Set (L.Toml_bool false)
    ; "skills.names", L.Set (L.Toml_string_array [ "new"; "a,b" ])
    ; "group", L.Set (L.Toml_string "team")
    ]
  in
  let changed = edit source edits in
  let doc = parse changed in
  check (option bool) "inline false" (Some false) (L.toml_bool_opt doc "keeper.tools.masc_enabled");
  check (option string) "new sibling outside inline table" (Some "team")
    (L.toml_string_opt doc "keeper.group");
  check (list string) "inline array" [ "new"; "a,b" ] (L.toml_string_list doc "keeper.skills.names");
  check (option string) "unchanged inline sibling" (Some "read") (L.toml_string_opt doc "keeper.tools.native");
  check bool "the original trailing comment remains" true
    (List.exists (String.ends_with ~suffix:"# preserve") (String.split_on_char '\n' changed));
  check string "no-op edits keep the original bytes" changed (edit changed edits);
  let cleared = edit changed [ "tools.masc_enabled", L.Remove; "skills.names", L.Remove ] in
  let updated = parse cleared in
  check bool "cleared inline flag disappeared" false (List.mem_assoc "keeper.tools.masc_enabled" updated);
  check bool "last inline member disappeared" false (List.mem_assoc "keeper.skills.names" updated);
  let again = edit cleared [ "tools.masc_enabled", L.Set (L.Toml_bool true)
                           ; "skills.names", L.Set (L.Toml_string_array ["old"]); "group", L.Remove ] in
  check bool "restoring values reconstructs the exact semantic document" true
    (List.sort compare (parse again) = List.sort compare original)
;;

let test_inline_root_and_quoted_paths () =
  let source = {|keeper = { name = "probe", tools = { native = "none" }, "tools.native" = "literal" }|} in
  match L.edit_keeper_fields_in_content source
          [ "tools.native", L.Set (L.Toml_string "read")
          ; "tools.masc_enabled", L.Set (L.Toml_bool false) ] with
  | Error detail -> fail detail
  | Ok result ->
    match L.parse_toml result with
    | Error detail -> fail detail
    | Ok doc ->
      check (option string) "the nested field changed" (Some "read")
        (L.toml_string_opt doc "keeper.tools.native");
      check (option string) "a literal dotted key remains distinct" (Some "literal")
        (L.toml_string_opt doc {|keeper."tools.native"|});
      check (option bool) "new inline key" (Some false)
        (L.toml_bool_opt doc "keeper.tools.masc_enabled")
;;

let test_failed_batch_preserves_file () =
  List.iter (fun original ->
    with_temp_toml original (fun path ->
      let result = L.edit_keeper_toml_fields_strict_staged ~path
          [ "group", L.Set (L.Toml_string "new")
          ; "tools.native", L.Set (L.Toml_string "read") ] in
      check bool "invalid or blocked path refused" true (Result.is_error result);
      check string "no partial write" original (In_channel.with_open_bin path In_channel.input_all)))
    [ "[keeper]\ngroup = \"old\"\ntools = false\n"
    ; "[keeper]\ngroup = \"old\"\ntools = [\n"
    ; "[other]\nname = \"not the requested table\"\n" ]
;;

let test_ordered_edits () =
  let source = "[keeper]\nname = 'k'\ntools.native = 'read'\n# outside\n[other]\nkeep = 1" in
  let change fields =
    match L.edit_keeper_fields_in_content source fields with
    | Error detail -> fail detail
    | Ok result -> result
  in
  let edited =
    change
      [ "tools.native", L.Remove
      ; "tools.masc_enabled", L.Set (L.Toml_bool true)
      ; "tools.native", L.Set (L.Toml_string "none")
      ; "tools.masc_enabled", L.Set (L.Toml_bool false)
      ; "name", L.Remove
      ; "name", L.Remove
      ]
  in
  let doc = match L.parse_toml edited with Ok doc -> doc | Error error -> fail error in
  check (option string) "removed then set" (Some "none") (L.toml_string_opt doc "keeper.tools.native");
  check (option bool) "last value wins" (Some false) (L.toml_bool_opt doc "keeper.tools.masc_enabled");
  check (option string) "double removal" None (L.toml_string_opt doc "keeper.name");
  (* The first edit removes the last key of [keeper.tools], so the next one adds
     the table again, as a section at the end of the file. *)
  check bool "outside bytes untouched" true
    (String.starts_with ~prefix:"[keeper]\n# outside\n[other]\nkeep = 1\n" edited);
  check string "empty edit checks the original without rewriting" source (change [])
;;

let test_removed_dotted_parent () =
  let edit source fields =
    match L.edit_keeper_fields_in_content source fields with
    | Error detail -> fail detail
    | Ok content -> content
  in
  let set = "a", L.Set (L.Toml_string "new") in
  let clear = "a", L.Remove in
  let first = [ "a.x", L.Remove; "a.y", L.Remove ] in
  List.iter (fun source ->
    let after = edit source first in
    List.iter (fun last ->
      check string "a batch agrees with editing the intermediate document"
        (edit after [ last ]) (edit source (first @ [ last ]))) [ set; clear ])
    [ "[keeper]\na.x=1\na.y=2\n"; "keeper={a.x=1,a.y=2}\n" ];
  check bool "a declared parent still owns the table" true
    (Result.is_error (L.edit_keeper_fields_in_content "[keeper.a]\nx=1\ny=2\n" (first @ [ set ])));
  let replace_child = "a.b", L.Set (L.Toml_int 2) in
  check bool "cannot overwrite a table held by inline dotted fields" true
    (Result.is_error (L.edit_keeper_fields_in_content "[keeper]\na={b.c=1}\n" [ replace_child; clear ]));
  check bool "an explicit inline member is an assignment" true
    (Result.is_ok (L.edit_keeper_fields_in_content "[keeper]\na={b={c=1}}\n" [ replace_child; clear ]))
;;

let test_intermediate_date_must_be_valid () =
  let source = "[keeper]\na=0  # preserve\n# one\n# example \"\"\"\n" in
  List.iter (fun value ->
    with_temp_toml source (fun path ->
      let result = L.edit_keeper_toml_fields_strict_staged ~path
          [ "a", L.Set value; "a", L.Set (L.Toml_string "new") ] in
      check bool "invalid date refused before another edit" true (Result.is_error result);
      check string "all comments remain" source (In_channel.with_open_bin path In_channel.input_all)))
    [ L.Toml_local_date "\"\"\""; L.Toml_local_time "N/A"
    ; L.Toml_inline_table [ "when", L.Toml_local_datetime "false" ]
    ; L.Toml_array [ L.Toml_offset_datetime "2026-01-01" ] ]
;;

let test_invalid_key_never_removes_a_prefix () =
  let source = "[keeper]\nname = 'keep'\n" in
  List.iter (fun field ->
    check bool ("reject " ^ field) true
      (Result.is_error (L.edit_keeper_fields_in_content source [ field, L.Remove ])))
    [ "name] #"; {|"name"] #|}; "'name' trailing"; "name\n"; "name."; "name. .key" ];
  check bool "even an empty batch requires a valid document" true
    (Result.is_error (L.edit_keeper_fields_in_content "[keeper]\nx = [\n" []));
  let quoted = {|"name] #"|} in
  match L.edit_keeper_fields_in_content source [ quoted, L.Set (L.Toml_string "new") ] with
  | Error detail -> fail detail
  | Ok result ->
    let parsed = Otoml.Parser.from_string result in
    check string "original survived" "keep" (Otoml.find parsed Otoml.get_string ["keeper"; "name"]);
    check string "quoted punctuation" "new" (Otoml.find parsed Otoml.get_string ["keeper"; "name] #"])
;;

let test_create_and_update_keep_exact_values () =
  with_temp_toml "" (fun path ->
    Sys.remove path;
    let require = function
      | Ok () -> ()
      | Error error -> fail (Fs_compat.atomic_replace_failure_to_string error)
    in
    let fields x =
      [ "price", L.Toml_float x
      ; "tools.prices", L.Toml_array [ L.Toml_float x; L.Toml_float 1e-8 ]
      ; "details", L.Toml_inline_table [ "value.dot", L.Toml_float x ]
      ; "date", L.Toml_local_date "2026-01-02"
      ; "time", L.Toml_local_time "06:32:01.999"
      ; "local", L.Toml_local_datetime "2026-01-02T06:32:01"
      ; "offset", L.Toml_offset_datetime "2026-01-02T06:32:01+09:00"
      ]
    in
    let check_saved expected =
      let doc = Otoml.Parser.from_string (In_channel.with_open_bin path In_channel.input_all) in
      let exact label x actual =
        if Float.is_nan x then check bool label true (Float.is_nan actual)
        else check int64 label (Int64.bits_of_float x) (Int64.bits_of_float actual)
      in
      exact "scalar" expected (Otoml.find doc Otoml.get_float ["keeper"; "price"]);
      exact "inline" expected (Otoml.find doc Otoml.get_float ["keeper"; "details"; "value.dot"]);
      match Otoml.find doc Fun.id ["keeper"; "tools"; "prices"] with
      | Otoml.TomlArray [ Otoml.TomlFloat x; Otoml.TomlFloat y ] ->
        exact "array" expected x;
        exact "small exponent" 1e-8 y
      | _ -> fail "saved array changed shape"
    in
    let price = 1.23456789123456 in
    require (L.create_keeper_toml_file_strict_staged ~path (fields price));
    check_saved price;
    List.iter (fun x ->
      require (L.edit_keeper_toml_fields_strict_staged ~path
        (List.map (fun (key, value) -> key, L.Set value) (fields x)));
      check_saved x)
      [0.; -0.; min_float; max_float; infinity; neg_infinity; nan])
;;

let test_create_refuses_invalid_fields () =
  with_temp_toml "" (fun path ->
    Sys.remove path;
    List.iter (fun fields ->
      check bool "invalid creation is refused" true
        (Result.is_error (L.create_keeper_toml_file_strict_staged ~path fields));
      check bool "no file staged" false (Sys.file_exists path))
      [ [ "date", L.Toml_local_date "false" ]
      ; [ "name] #", L.Toml_string "invalid" ]
      ; [ "illegal", L.Toml_array [ L.Toml_table [] ] ]
      ; [ "tools", L.Toml_bool false; "tools.native", L.Toml_string "none" ] ])
;;

let () =
  run
    "Keeper_toml_loader"
    [ ( "accessors", [ test_case "toml accessors" `Quick test_accessors ] )
    ; ( "writer"
      , [ test_case
            "update field in target table"
            `Quick
            test_update_field_in_content_preserves_table
        ; test_case "a removed dotted parent can be replaced" `Quick test_removed_dotted_parent
        ; test_case "an overwritten invalid date cannot consume comments" `Quick test_intermediate_date_must_be_valid
        ; test_case "edits are applied in order" `Quick test_ordered_edits
        ; test_case "invalid keys cannot remove a prefix" `Quick test_invalid_key_never_removes_a_prefix
        ; test_case "create and update keep exact values" `Quick test_create_and_update_keep_exact_values
        ; test_case "invalid creation leaves no file" `Quick test_create_refuses_invalid_fields
        ; test_case "inline fields preserve siblings" `Quick test_inline_keeper_fields
        ; test_case "inline root and quoted paths" `Quick test_inline_root_and_quoted_paths
        ; test_case "failed batch leaves file untouched" `Quick test_failed_batch_preserves_file
        ; test_case
            "nested table edits follow semantic paths"
            `Quick
            test_nested_table_edits_follow_semantic_path
        ; test_case
            "dotted assignments follow semantic paths"
            `Quick
            test_dotted_assignments_follow_semantic_path
        ; test_case
            "updates preserve trailing comments across value types"
            `Quick
            test_update_field_preserves_trailing_comments
        ; test_case
            "instructions survive saving"
            `Quick
            test_instruction_edit_preserves_string_bytes
        ; test_case
            "Unicode escapes respect TOML string modes"
            `Quick
            test_unicode_escape_respects_toml_string_modes
        ; test_case
            "escaped keys do not expose multiline contents as settings"
            `Quick
            test_escaped_keys_keep_multiline_contents_out_of_the_editor
        ; test_case
            "parse errors retain source line numbers"
            `Quick
            test_error_line_after_initial_escape
        ; test_case
            "editor validation does not change manifest parsing"
            `Quick
            test_editor_newline_validation_does_not_change_manifest_reader
        ] )
    ]
;;
