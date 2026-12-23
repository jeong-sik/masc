(* RFC-0482 §3.1: the server takes a change to the [tui] table only in a
   shape it can write, and writes it the way the terminal reads it back. *)

open Alcotest

module P = Masc.Tui_preference
module Toml = Keeper_toml_loader

let keeper name =
  match Keeper_id.Keeper_name.of_string name with
  | Ok name -> name
  | Error detail -> failf "keeper name fixture: %s" detail

(* The fixtures close every value, so a refusal fails the case. *)
let edit change text =
  match P.edit change text with
  | Ok edited -> edited
  | Error _ -> fail "the preference edit refused a text whose values close"

let change = testable (fun ppf change -> Yojson.Safe.pp ppf (P.change_to_yojson change)) ( = )

let parse text =
  match Yojson.Safe.from_string text with
  | json -> P.change_of_yojson json
  | exception Yojson.Json_error detail -> failf "fixture is not JSON: %s" detail

let every_change =
  [ P.Chat_visited (keeper "analyst")
  ; P.Theme_chosen (Some "ayu-dark")
  ; P.Theme_chosen None
  ; P.Language_chosen P.Lang_en
  ; P.Board_sort_chosen Masc.Board_dispatch.Discussed
  ; P.Candle_chosen P.Dotted
  ; P.Help_hint_retired
  ]

let test_every_change_reads_back_as_written () =
  List.iter
    (fun written ->
       check (result change string) (P.change_kind written) (Ok written)
         (P.change_of_yojson (P.change_to_yojson written)))
    every_change

(* A settings read that lands after the reader picked something leaves that
   setting as picked; this is the setting each pick counts as. *)
let test_each_change_names_the_setting_it_moves () =
  List.iter
    (fun (change, key) ->
       check bool (P.change_kind change) true (P.key_of_change change = key))
    [ P.Chat_visited (keeper "analyst"), P.Key.Last_chat_keeper
    ; P.Theme_chosen (Some "ayu-dark"), P.Key.Theme
    ; P.Theme_chosen None, P.Key.Theme
    ; P.Language_chosen P.Lang_en, P.Key.Language
    ; P.Board_sort_chosen Masc.Board_dispatch.Discussed, P.Key.Board_sort
    ; P.Candle_chosen P.Dotted, P.Key.Candle
    ; P.Help_hint_retired, P.Key.Help_hint_shown
    ]

let test_a_change_outside_the_shape_is_refused () =
  let refused label text =
    match parse text with
    | Ok parsed -> failf "%s was taken as %s" label (Yojson.Safe.to_string (P.change_to_yojson parsed))
    | Error _ -> ()
  in
  refused "a non-object" {|["theme"]|};
  refused "no kind" {|{"theme":"ayu-dark"}|};
  refused "an unknown kind" {|{"change":"font","font":"mono"}|};
  refused "a kind that is not a string" {|{"change":1}|};
  refused "a missing value" {|{"change":"theme"}|};
  refused "a field of another kind" {|{"change":"theme","device":"mic"}|};
  refused "an extra field" {|{"change":"candle","candle":"dotted","theme":"x"}|};
  refused "a repeated field" {|{"change":"candle","candle":"dotted","candle":"painted"}|};
  refused "a value on a kind without one" {|{"change":"help_hint_retired","value":true}|};
  refused "a blank theme" {|{"change":"theme","theme":"  "}|};
  refused "a theme with blanks around it" {|{"change":"theme","theme":" ayu-dark"}|};
  refused "an unknown language" {|{"change":"language","language":"fr"}|};
  refused "an unknown sort" {|{"change":"board_sort","sort":"oldest"}|};
  refused "an unknown candle" {|{"change":"candle","candle":"neon"}|};
  refused "a keeper name with a slash" {|{"change":"chat_visited","keeper":"a/b"}|};
  refused "a null language" {|{"change":"language","language":null}|}

let doc_of text =
  match Toml.parse_toml text with
  | Ok doc -> doc
  | Error detail -> failf "edited runtime.toml does not parse: %s" detail

let stored key text = Toml.toml_string_opt (doc_of text) (P.Key.doc_path key)

let test_each_change_writes_its_key () =
  let original = "# reader's note\n[runtime]\ndefault = \"main\"\n" in
  let edited = edit (P.Theme_chosen (Some "ayu-dark")) original in
  check (option string) "theme" (Some "ayu-dark") (stored P.Key.Theme edited);
  check bool "the comment stays" true
    (List.mem "# reader's note" (String.split_on_char '\n' edited));
  check (option string) "other tables stay" (Some "main")
    (Toml.toml_string_opt (doc_of edited) "runtime.default");
  check (option string) "no theme goes back to none" None
    (stored P.Key.Theme (edit (P.Theme_chosen None) edited));
  check (option string) "language" (Some "en")
    (stored P.Key.Language (edit (P.Language_chosen P.Lang_en) original));
  check (option string) "board sort" (Some "discussed")
    (stored P.Key.Board_sort (edit (P.Board_sort_chosen Masc.Board_dispatch.Discussed) original));
  check (option string) "candle" (Some "dotted")
    (stored P.Key.Candle (edit (P.Candle_chosen P.Dotted) original));
  check (option bool) "the help hint is a bare boolean" (Some true)
    (Toml.toml_bool_opt (doc_of (edit P.Help_hint_retired original))
       (P.Key.doc_path P.Key.Help_hint_shown))

(* The server skips a commit whose text did not move; these are the picks a
   reader repeats. *)
let test_a_repeated_pick_leaves_the_text_as_it_is () =
  let once change text = edit change text in
  List.iter
    (fun change ->
       let first = once change "[runtime]\ndefault = \"main\"\n" in
       check string (P.change_kind change) first (once change first))
    [ P.Chat_visited (keeper "analyst")
    ; P.Theme_chosen (Some "ayu-dark")
    ; P.Help_hint_retired
    ]

let test_a_chat_visit_moves_the_opening_target_only_on_last () =
  let visit text = edit (P.Chat_visited (keeper "analyst")) text in
  let on_last = visit "[tui]\nopening = \"last\"\nopening_keeper = \"scout\"\n" in
  check (option string) "last chat" (Some "analyst") (stored P.Key.Last_chat_keeper on_last);
  check (option string) "opening target follows on last" (Some "analyst")
    (stored P.Key.Opening_keeper on_last);
  let on_keeper = visit "[tui]\nopening = \"keeper\"\nopening_keeper = \"scout\"\n" in
  check (option string) "last chat" (Some "analyst") (stored P.Key.Last_chat_keeper on_keeper);
  check (option string) "a fixed opening keeps its target" (Some "scout")
    (stored P.Key.Opening_keeper on_keeper);
  check (option string) "an overview opening gets no target" None
    (stored P.Key.Opening_keeper (visit ""))

let full_runtime_toml =
  "[providers.secretive]\nprotocol = \"openai-compatible-http\"\nendpoint = \"https://example.invalid\"\n\n\
   [tui]\nopening = \"last\"\nlast_chat_keeper = \"analyst\"\ntheme = \"monokai\"\nlanguage = \"en\"\n\
   board_sort = \"discussed\"\ncandle = \"dotted\"\nreduce_motion = true\nlift_colours = false\n\
   table_frame = true\nhints_visible = false\nhelp_hint_shown = true\ncoalesce_queued_input = true\n\
   user_input_priority_next = true\nmidi_soundfont = \"/sf2/a.sf2\"\naudio_input_device = \"  mic  \"\npele_timeout_s = 22.5\n\n\
   [voice.stt]\ndefault_model = \"scribe_v1\"\nsend_on_stop = true\n\n\
   [[voice.stt.endpoints]]\nid = \"eleven\"\nkind = \"elevenlabs_direct\"\n"

let test_settings_read_as_the_terminal_read_them () =
  let absent = P.settings_of_reading (Ok None) in
  check bool "an absent file opens on the overview" true (absent.opening = Ok P.Overview);
  check bool "an absent file has no last chat" true (absent.last_chat_keeper = Ok None);
  check (option string) "an absent file has no theme" None absent.theme;
  check (option (float 0.0)) "an absent timeout has no override" None absent.pele_timeout_s;
  let unreadable = P.settings_of_reading (Error "denied") in
  check bool "an unreadable file opens on the overview" true (unreadable.opening = Ok P.Overview);
  check bool "an unreadable file does not pass for no history" true
    (unreadable.last_chat_keeper
     = Error "Conversation history unavailable: runtime.toml could not be read");
  let broken = P.settings_of_reading (Ok (Some "[providers.secretive\nkey = 1\n")) in
  check bool "a file that does not parse says so and names nothing in it" true
    (broken.last_chat_keeper = Error "Conversation history unavailable: runtime.toml does not parse");
  let full = P.settings_of_reading (Ok (Some full_runtime_toml)) in
  check bool "opening" true (full.opening = Ok (P.Last (Some (keeper "analyst"))));
  check (option string) "theme" (Some "monokai") full.theme;
  check (option string) "language as stored" (Some "en") full.language;
  check (option string) "board sort" (Some "discussed") full.board_sort;
  check (option string) "candle" (Some "dotted") full.candle;
  check (option bool) "reduce motion" (Some true) full.reduce_motion;
  check (option bool) "lift colours" (Some false) full.lift_colours;
  check (option bool) "hints" (Some false) full.hints_visible;
  check (option bool) "send on stop through the voice section" (Some true) full.send_on_stop;
  check (option string) "a stored device is trimmed" (Some "mic") full.audio_input_device;
  check (option (float 0.0)) "a fractional Pele deadline is read in seconds"
    (Some 22.5) full.pele_timeout_s;
  check (option string) "a blank device is no pick" None
    (P.settings_of_reading (Ok (Some "[tui]\naudio_input_device = \"  \"\n"))).audio_input_device

let test_pele_timeout_toml_values () =
  List.iter
    (fun (text, expected) ->
       let settings = P.settings_of_reading (Ok (Some ("[tui]\npele_timeout_s = " ^ text ^ "\n"))) in
       check (option (float 0.0)) text expected settings.pele_timeout_s)
    [ "0", Some 0.0
    ; "45", Some 45.0
    ; "-1", None
    ; "inf", None
    ; "nan", None
    ; "\"45\"", None
    ]

let contains ~sub text =
  let n = String.length sub in
  let rec scan i = i + n <= String.length text && (String.equal (String.sub text i n) sub || scan (i + 1)) in
  scan 0

let test_settings_travel_without_the_rest_of_the_file () =
  List.iter
    (fun (label, reading) ->
       let settings = P.settings_of_reading reading in
       let json = P.settings_to_yojson settings in
       check bool (label ^ " reads back as sent") true (P.settings_of_yojson json = Ok settings);
       let text = Yojson.Safe.to_string json in
       check bool (label ^ " carries no provider") false
         (List.exists (fun sub -> contains ~sub text) [ "providers"; "secretive"; "example.invalid" ]))
    [ "absent", Ok None
    ; "unreadable", Error "/private/path/runtime.toml: permission denied"
    ; "unparsable", Ok (Some "[providers.secretive\nendpoint = \"https://example.invalid\"\n")
    ; "full", Ok (Some full_runtime_toml)
    ];
  check bool "the path of an unreadable file is not sent" false
    (contains ~sub:"/private/path"
       (Yojson.Safe.to_string
          (P.settings_to_yojson (P.settings_of_reading (Error "/private/path/runtime.toml: denied")))));
  let sent = P.settings_to_yojson (P.settings_of_reading (Ok (Some full_runtime_toml))) in
  let refused label json =
    match P.settings_of_yojson json with
    | Ok _ -> failf "%s was taken" label
    | Error _ -> ()
  in
  (match sent with
   | `Assoc fields ->
     refused "an extra field" (`Assoc (("font", `String "mono") :: fields));
     refused "a missing field" (`Assoc (List.remove_assoc "theme" fields));
     refused "another schema"
       (`Assoc (("schema", `String "other/v1") :: List.remove_assoc "schema" fields));
     refused "a theme that is not a string"
       (`Assoc (("theme", `Int 1) :: List.remove_assoc "theme" fields));
     refused "a negative Pele timeout"
       (`Assoc (("pele_timeout_s", `Int (-1)) :: List.remove_assoc "pele_timeout_s" fields));
     refused "a non-finite Pele timeout"
       (`Assoc (("pele_timeout_s", `Float Float.infinity) :: List.remove_assoc "pele_timeout_s" fields));
     let reordered =
       `Assoc
         (("opening", `Assoc [ "keeper", `String "analyst"; "mode", `String "last" ])
          :: List.remove_assoc "opening" fields)
     in
     check bool "an opening with its fields in another order reads the same" true
       (Result.map (fun (settings : P.settings) -> settings.opening) (P.settings_of_yojson reordered)
        = Ok (Ok (P.Last (Some (keeper "analyst")))))
   | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
     fail "the settings are not an object")

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let replace_file path content =
  let tmp = path ^ ".next" in
  write_file tmp content;
  Sys.rename tmp path

let test_read_settings_caches_valid_file_and_invalidates () =
  let dir = Filename.temp_dir "tui_pref_cache" "" in
  let path = Filename.concat dir "runtime.toml" in
  Fun.protect
    ~finally:(fun () ->
      (try Sys.remove path with Sys_error _ -> ());
      (try Sys.remove (path ^ ".next") with Sys_error _ -> ());
      try Sys.rmdir dir with Sys_error _ -> ())
    (fun () ->
      write_file path full_runtime_toml;
      let first = P.read_settings ~path in
      let second = P.read_settings ~path in
      check bool "unchanged runtime.toml reuses cached settings" true (first == second);
      check (option string) "initial theme" (Some "monokai") first.theme;
      replace_file path "[tui]\ntheme = \"ayu-dark\"\n";
      let updated = P.read_settings ~path in
      check (option string) "atomic replace invalidates immediately" (Some "ayu-dark") updated.theme;
      replace_file path "[providers.secretive\nkey = 1\n";
      let broken1 = P.read_settings ~path in
      let broken2 = P.read_settings ~path in
      check bool "parse failure reports last_chat_keeper error" true
        (Result.is_error broken1.last_chat_keeper);
      check bool "parse failure is never cached" true (broken1 != broken2);
      Sys.remove path;
      let absent = P.read_settings ~path in
      check bool "deleted file returns overview default" true (absent.opening = Ok P.Overview);
      check bool "deleted file returns Ok None last_chat_keeper" true
        (absent.last_chat_keeper = Ok None);
      check (option string) "deleted file has no theme" None absent.theme)

let () =
  run "tui_preference"
    [ ( "wire"
      , [ test_case "every change reads back as written" `Quick
            test_every_change_reads_back_as_written
        ; test_case "a change outside the shape is refused" `Quick
            test_a_change_outside_the_shape_is_refused
        ; test_case "each change names the setting it moves" `Quick
            test_each_change_names_the_setting_it_moves
        ] )
    ; ( "settings"
      , [ test_case "settings read as the terminal read them" `Quick
            test_settings_read_as_the_terminal_read_them
        ; test_case "only finite nonnegative Pele timeouts are accepted" `Quick
            test_pele_timeout_toml_values
        ; test_case "settings travel without the rest of the file" `Quick
            test_settings_travel_without_the_rest_of_the_file
        ; test_case "read_settings caches valid files and invalidates on replace, error, and removal"
            `Quick test_read_settings_caches_valid_file_and_invalidates
        ] )
    ; ( "edit"
      , [ test_case "each change writes its key" `Quick test_each_change_writes_its_key
        ; test_case "a repeated pick leaves the text as it is" `Quick
            test_a_repeated_pick_leaves_the_text_as_it_is
        ; test_case "a chat visit moves the opening target only on last" `Quick
            test_a_chat_visit_moves_the_opening_target_only_on_last
        ] )
    ]
