(* RFC-0482 §3.1: the server takes a change to the [tui] table only in a
   shape it can write, and writes it the way the terminal reads it back. *)

open Alcotest

module P = Masc.Tui_preference
module Toml = Keeper_toml_loader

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
  [ P.Theme_chosen (Some "ayu-dark")
  ; P.Theme_chosen None
  ; P.Language_chosen P.Lang_en
  ; P.Board_sort_chosen Masc.Board_dispatch.Discussed
  ]

let test_every_change_reads_back_as_written () =
  List.iter
    (fun written ->
       check (result change string) (P.change_kind written) (Ok written)
         (P.change_of_yojson (P.change_to_yojson written)))
    every_change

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
  refused "an extra field" {|{"change":"language","language":"ko","theme":"x"}|};
  refused "a repeated field" {|{"change":"language","language":"ko","language":"en"}|};
  refused "a blank theme" {|{"change":"theme","theme":"  "}|};
  refused "a theme with blanks around it" {|{"change":"theme","theme":" ayu-dark"}|};
  refused "an unknown language" {|{"change":"language","language":"fr"}|};
  refused "an unknown sort" {|{"change":"board_sort","sort":"oldest"}|};
  refused "a null language" {|{"change":"language","language":null}|}

let doc_of text =
  match Toml.parse_toml text with
  | Ok doc -> doc
  | Error detail -> failf "edited runtime.toml does not parse: %s" detail

let settings text =
  match P.settings_of_text text with
  | Ok settings -> settings
  | Error detail -> failf "edited runtime.toml does not parse: %s" detail

let test_each_change_writes_its_key () =
  let original = "# reader's note\n[runtime]\ndefault = \"main\"\n" in
  let edited = edit (P.Theme_chosen (Some "ayu-dark")) original in
  check (option string) "theme" (Some "ayu-dark") (settings edited).theme;
  check bool "the comment stays" true
    (List.mem "# reader's note" (String.split_on_char '\n' edited));
  check (option string) "other tables stay" (Some "main")
    (Toml.toml_string_opt (doc_of edited) "runtime.default");
  check (option string) "no theme goes back to none" None
    (settings (edit (P.Theme_chosen None) edited)).theme;
  check (option string) "language" (Some "en")
    (settings (edit (P.Language_chosen P.Lang_en) original)).language;
  check (option string) "board sort" (Some "discussed")
    (settings (edit (P.Board_sort_chosen Masc.Board_dispatch.Discussed) original)).board_sort

(* The server skips a commit whose text did not move; a reader repeats these
   picks. *)
let test_a_repeated_pick_leaves_the_text_as_it_is () =
  List.iter
    (fun change ->
       let first = edit change "[runtime]\ndefault = \"main\"\n" in
       check string (P.change_kind change) first (edit change first))
    [ P.Theme_chosen (Some "ayu-dark"); P.Language_chosen P.Lang_en ]

let full_runtime_toml =
  "[providers.secretive]\nprotocol = \"openai-compatible-http\"\nendpoint = \"https://example.invalid\"\n\n\
   [tui]\ntheme = \"monokai\"\nlanguage = \"en\"\nboard_sort = \"discussed\"\nreduce_motion = true\n\
   hints_visible = false\ncoalesce_queued_input = true\nmidi_soundfont = \"/sf2/a.sf2\"\n\
   audio_input_device = \"  mic  \"\npele_timeout_s = 22.5\n\n\
   [voice.stt]\ndefault_model = \"scribe_v1\"\nsend_on_stop = true\n\n\
   [[voice.stt.endpoints]]\nid = \"eleven\"\nkind = \"elevenlabs_direct\"\n"

let test_settings_are_read_by_name () =
  let full = settings full_runtime_toml in
  check (option string) "theme" (Some "monokai") full.theme;
  check (option string) "language as stored" (Some "en") full.language;
  check (option string) "board sort" (Some "discussed") full.board_sort;
  check (option bool) "reduce motion" (Some true) full.reduce_motion;
  check (option bool) "hints" (Some false) full.hints_visible;
  check (option bool) "coalesced input" (Some true) full.coalesce_queued_input;
  check (option bool) "send on stop through the voice section" (Some true) full.send_on_stop;
  check (option string) "SoundFont" (Some "/sf2/a.sf2") full.midi_soundfont;
  check (option string) "a stored device is trimmed" (Some "mic") full.audio_input_device;
  check (option (float 0.0)) "a fractional Pele deadline is read in seconds"
    (Some 22.5) full.pele_timeout_s;
  check (option string) "a blank device is no pick" None
    (settings "[tui]\naudio_input_device = \"  \"\n").audio_input_device;
  check bool "a file that does not parse is an error" true
    (Result.is_error (P.settings_of_text "[providers.secretive\nkey = 1\n"))

let test_pele_timeout_toml_values () =
  List.iter
    (fun (text, expected) ->
       check (option (float 0.0)) text expected
         (settings ("[tui]\npele_timeout_s = " ^ text ^ "\n")).pele_timeout_s)
    [ "0", Some 0.0
    ; "45", Some 45.0
    ; "-1", None
    ; "inf", None
    ; "nan", None
    ; "\"45\"", None
    ]

let write_file path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let replace_file path content =
  let tmp = path ^ ".next" in
  write_file tmp content;
  Sys.rename tmp path

(* Only the cache decides when the file is old enough to keep. Wait on the
   version of this fixture, never on repeated attempts to read the settings. *)
let await_cacheable_version path =
  let module Version = File_version_cache.Strict in
  let version =
    match Version.stat_regular path with
    | Some version -> version
    | None -> fail "the runtime.toml fixture must be a readable regular file"
  in
  let rec wait () =
    if not (Version.settled ~now:(Unix.gettimeofday ()) version) then (
      Unix.sleepf 0.001;
      wait ())
  in
  wait ()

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
      check (option string) "a fresh write is immediately readable" (Some "monokai")
        (P.read_settings ~path).theme;
      await_cacheable_version path;
      let first = P.read_settings ~path in
      let second = P.read_settings ~path in
      check (option string) "settled theme" (Some "monokai") first.theme;
      check bool "the same settled file reuses cached settings" true (first == second);
      replace_file path "[tui]\ntheme = \"ayu-dark\"\n";
      let updated = P.read_settings ~path in
      check (option string) "atomic replace invalidates immediately" (Some "ayu-dark") updated.theme;
      replace_file path "[providers.secretive\nkey = 1\n";
      let broken = P.read_settings ~path in
      check (option string) "a file that does not parse stores no theme" None broken.theme;
      replace_file path full_runtime_toml;
      check (option string) "a repaired file is visible on the next read" (Some "monokai")
        (P.read_settings ~path).theme;
      Sys.remove path;
      let absent = P.read_settings ~path in
      check (option string) "deleted file has no theme" None absent.theme)

let () =
  run "tui_preference"
    [ ( "wire"
      , [ test_case "every change reads back as written" `Quick
            test_every_change_reads_back_as_written
        ; test_case "a change outside the shape is refused" `Quick
            test_a_change_outside_the_shape_is_refused
        ] )
    ; ( "settings"
      , [ test_case "settings are read by name" `Quick test_settings_are_read_by_name
        ; test_case "only finite nonnegative Pele timeouts are accepted" `Quick
            test_pele_timeout_toml_values
        ; test_case "read_settings caches valid files and invalidates on replace, error, and removal"
            `Quick test_read_settings_caches_valid_file_and_invalidates
        ] )
    ; ( "edit"
      , [ test_case "each change writes its key" `Quick test_each_change_writes_its_key
        ; test_case "a repeated pick leaves the text as it is" `Quick
            test_a_repeated_pick_leaves_the_text_as_it_is
        ] )
    ]
