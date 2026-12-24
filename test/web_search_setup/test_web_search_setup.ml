(* Web_search_setup writes the [web_search] section of a live runtime.toml.
   What these tests fix is that a bad edit does not reach the file, because
   nothing reads these keys until the server starts, and that an edit leaves
   everything it was not asked about as it was. *)

(* Every commit validates the whole file, not the section being edited, so a
   web-search write still needs a runtime.toml that loads. Same rows as
   test_voice_setup: a named [providers] entry keeps the capability gate
   satisfied. *)
let runtime_base =
  {|[providers."deepseek"]
display-name = "Fixture HTTP (deepseek)"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers."deepseek".credentials]
type = "inline"
value = "previous-fixture-key"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
|}

(* A file with an operator's note above a measured setting, and a table that is
   not this module's. *)
let with_section =
  runtime_base
  ^ {|
# 2026-10-01: the local instance answers in 1.8 s, so it goes first.
[web_search]
searxng_url = "http://localhost:8888"
provider_order = "searxng"   # measured, do not reorder
timeout_sec = 20

[turn]
# unrelated to search
|}

let with_config contents f =
  let home = Filename.temp_file "web-search-setup" "" in
  Unix.unlink home;
  Unix.mkdir home 0o700;
  let path = Filename.concat home "runtime.toml" in
  Out_channel.with_open_bin path (fun out -> output_string out contents);
  let rec cleanup target =
    match Unix.lstat target with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> cleanup (Filename.concat target name)) (Sys.readdir target);
      Unix.rmdir target
    | _ -> Unix.unlink target
  in
  Fun.protect ~finally:(fun () -> cleanup home) (fun () -> f path)

let read path = In_channel.with_open_bin path In_channel.input_all

let observe path =
  match Web_search_setup.observe ~runtime_config_path:path with
  | Ok observation -> observation
  | Error error -> Alcotest.fail (Web_search_setup.error_message error)

let apply path changes =
  Web_search_setup.apply
    ~runtime_config_path:path
    ~expected_revision:(observe path).Web_search_setup.revision
    changes

let applied path changes =
  match apply path changes with
  | Ok _revision -> ()
  | Error error -> Alcotest.fail (Web_search_setup.error_message error)

let comments contents =
  String.split_on_char '\n' contents
  |> List.filter (fun line ->
    let trimmed = String.trim line in
    String.length trimmed > 0 && Char.equal trimmed.[0] '#')

let contains haystack needle =
  let rec found index =
    index + String.length needle <= String.length haystack
    && (String.equal (String.sub haystack index (String.length needle)) needle
        || found (index + 1))
  in
  found 0

let providers first rest : Web_search_setup.providers = first, rest

(* ---- observe ---- *)

let test_observe_reads_the_section () =
  with_config with_section (fun path ->
    let { Web_search_setup.revision; settings; problems } = observe path in
    Alcotest.(check bool) "a revision is reported" true (String.length revision > 0);
    Alcotest.(check (option string))
      "searxng_url" (Some "http://localhost:8888") settings.Web_search_setup.searxng_url;
    Alcotest.(check (option string))
      "provider_order" (Some "searxng") settings.Web_search_setup.provider_order;
    Alcotest.(check (option int)) "timeout_sec" (Some 20) settings.Web_search_setup.timeout_sec;
    Alcotest.(check (option (float 0.0)))
      "an unset key is absent" None settings.Web_search_setup.cache_ttl_sec;
    Alcotest.(check (list string)) "nothing the loader refuses" [] problems)

let test_a_file_without_the_section_observes_as_unset () =
  with_config runtime_base (fun path ->
    let { Web_search_setup.settings; problems; _ } = observe path in
    Alcotest.(check (option string)) "provider_order" None settings.Web_search_setup.provider_order;
    Alcotest.(check (option int)) "timeout_sec" None settings.Web_search_setup.timeout_sec;
    Alcotest.(check (list string)) "no problems" [] problems)

let test_a_key_of_the_wrong_type_is_reported () =
  let broken = runtime_base ^ "\n[web_search]\ntimeout_sec = \"soon\"\n" in
  with_config broken (fun path ->
    let { Web_search_setup.settings; problems; _ } = observe path in
    Alcotest.(check (option int))
      "a string where an integer belongs reads as absent" None
      settings.Web_search_setup.timeout_sec;
    Alcotest.(check bool)
      "and the file's problem names the key"
      true
      (List.exists (fun problem -> contains problem "web_search.timeout_sec") problems))

(* ---- writes ---- *)

let test_a_new_section_is_appended_and_nothing_else_moves () =
  with_config runtime_base (fun path ->
    applied
      path
      [ Web_search_setup.Set_provider_order (providers Web_search_provider.Brave [])
      ; Web_search_setup.Set_timeout_sec 30
      ];
    let written = read path in
    Alcotest.(check bool)
      "every byte that was there is still there, in place"
      true
      (String.starts_with ~prefix:runtime_base written);
    let { Web_search_setup.settings; _ } = observe path in
    Alcotest.(check (option string))
      "provider_order" (Some "brave") settings.Web_search_setup.provider_order;
    Alcotest.(check (option int)) "timeout_sec" (Some 30) settings.Web_search_setup.timeout_sec)

let test_an_edit_keeps_the_notes_and_the_other_tables () =
  with_config with_section (fun path ->
    applied path [ Web_search_setup.Set_timeout_sec 30 ];
    let written = read path in
    Alcotest.(check (list string))
      "the operator's notes are still there, in order"
      (comments with_section)
      (comments written);
    Alcotest.(check bool)
      "a trailing comment on a line that was not changed is still there"
      true
      (contains written "provider_order = \"searxng\"   # measured, do not reorder");
    Alcotest.(check bool)
      "the searxng_url line is untouched"
      true
      (contains written "searxng_url = \"http://localhost:8888\"");
    Alcotest.(check bool)
      "the table after it is still there"
      true
      (contains written "[turn]\n# unrelated to search");
    let { Web_search_setup.settings; _ } = observe path in
    Alcotest.(check (option int))
      "the one key that was asked for changed" (Some 30)
      settings.Web_search_setup.timeout_sec)

let test_the_same_change_twice_writes_the_same_file () =
  with_config with_section (fun path ->
    let changes =
      [ Web_search_setup.Set_provider_order
          (providers Web_search_provider.Brave [ Web_search_provider.Searxng ])
      ; Web_search_setup.Set_cache_ttl_sec 300.0
      ]
    in
    applied path changes;
    let once = read path in
    applied path changes;
    Alcotest.(check string) "a second run is a no-op on the bytes" once (read path))

(* RFC-0482 §3.2: a command that saves through the running server edits the
   text the server answered by the same rules, and observes that text the way
   it would observe the file. *)
let test_the_text_edit_writes_what_apply_writes () =
  with_config with_section (fun path ->
    let changes = [ Web_search_setup.Set_timeout_sec 30 ] in
    let edited =
      match Web_search_setup.edit_text changes with_section with
      | Ok edited -> edited
      | Error error -> Alcotest.fail (Web_search_setup.error_message error)
    in
    applied path changes;
    Alcotest.(check string) "the text edit is the file apply writes" (read path) edited;
    (match Web_search_setup.observe_text ~runtime_config_path:path edited with
     | Error error -> Alcotest.fail (Web_search_setup.error_message error)
     | Ok { Web_search_setup.settings; revision; _ } ->
       Alcotest.(check (option int)) "observed timeout" (Some 30) settings.Web_search_setup.timeout_sec;
       Alcotest.(check string) "the revision is the file's" (observe path).Web_search_setup.revision revision);
    match
      Web_search_setup.edit_text
        [ Web_search_setup.Set_timeout_sec 30; Web_search_setup.Set_timeout_sec 40 ] with_section
    with
    | Ok _ -> Alcotest.fail "a key given twice was edited"
    | Error (Web_search_setup.Conflicting_changes _) -> ()
    | Error error -> Alcotest.fail ("refused for another reason: " ^ Web_search_setup.error_message error))

let test_a_provider_list_is_written_in_order_without_repeats () =
  with_config runtime_base (fun path ->
    applied
      path
      [ Web_search_setup.Set_provider_order
          (providers
             Web_search_provider.Brave
             Web_search_provider.[ Tavily; Brave; Exa; Tavily ])
      ];
    let { Web_search_setup.settings; _ } = observe path in
    Alcotest.(check (option string))
      "first mention wins, order kept" (Some "brave,tavily,exa")
      settings.Web_search_setup.provider_order)

let test_a_float_is_written_as_a_float () =
  with_config runtime_base (fun path ->
    applied path [ Web_search_setup.Set_cache_ttl_sec 900.0 ];
    Alcotest.(check bool)
      "the value keeps its decimal point, so the loader does not read an integer"
      true
      (contains (read path) "cache_ttl_sec = 900.0");
    let { Web_search_setup.settings; problems; _ } = observe path in
    Alcotest.(check (option (float 0.0)))
      "cache_ttl_sec" (Some 900.0) settings.Web_search_setup.cache_ttl_sec;
    Alcotest.(check (list string)) "loads" [] problems)

let test_unset_removes_the_key_and_only_that_key () =
  with_config with_section (fun path ->
    applied path [ Web_search_setup.Unset Web_search_setup.Provider_order ];
    let written = read path in
    Alcotest.(check bool)
      "the provider_order line is gone" false (contains written "provider_order =");
    Alcotest.(check bool)
      "the searxng_url line stays" true (contains written "searxng_url =");
    let { Web_search_setup.settings; _ } = observe path in
    Alcotest.(check (option string))
      "provider_order reads as unset" None settings.Web_search_setup.provider_order)

(* ---- refusals write nothing ---- *)

let refused_and_untouched ~label contents changes =
  with_config contents (fun path ->
    match apply path changes with
    | Ok _revision -> Alcotest.failf "%s: must not be written" label
    | Error _ -> Alcotest.(check string) (label ^ ": the file is untouched") contents (read path))

let test_a_timeout_outside_the_range_is_not_written () =
  refused_and_untouched ~label:"zero" with_section [ Web_search_setup.Set_timeout_sec 0 ];
  refused_and_untouched ~label:"above the cap" with_section [ Web_search_setup.Set_timeout_sec 61 ]

let test_a_negative_ttl_is_not_written () =
  refused_and_untouched ~label:"negative ttl" with_section
    [ Web_search_setup.Set_cache_ttl_sec (-1.0) ]

let test_the_refusal_names_the_key () =
  with_config with_section (fun path ->
    match apply path [ Web_search_setup.Set_timeout_sec 0 ] with
    | Error (Web_search_setup.Section_invalid message) ->
      Alcotest.(check bool)
        "the sentence names the key" true (contains message "web_search.timeout_sec")
    | Ok _ -> Alcotest.fail "zero seconds must be refused"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

let test_a_searxng_url_the_reader_would_refuse_is_not_written () =
  List.iter
    (fun url ->
       refused_and_untouched ~label:url with_section [ Web_search_setup.Set_searxng_url url ])
    [ ""
    ; "localhost:8888"
    ; "ftp://search.example"
    ; "http://"
    ; "https://user:SECRETPASS6@search.example"
    ; "http://search.example:8888?format=json"
    ; "http://search.example:8888#results"
    ];
  with_config with_section (fun path ->
    match apply path [ Web_search_setup.Set_searxng_url "https://user:SECRETPASS6@search.example" ] with
    | Error (Web_search_setup.Section_invalid message) ->
      Alcotest.(check bool)
        "refusal message redacts password"
        false
        (contains message "SECRETPASS6");
      Alcotest.(check bool)
        "refusal message shows redacted authority"
        true
        (contains message "https://[REDACTED]@search.example")
    | Ok _ -> Alcotest.fail "searxng_url with userinfo must be refused"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

(* Credentials are process environment here; a blank value is absent, which is
   how a variable is "unset" from OCaml. The previous value comes back. *)
let with_env name value f =
  let previous = Sys.getenv_opt name in
  Unix.putenv name value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv name (Option.value previous ~default:""))
    f

(* The SearXNG address as the boot load leaves it: runtime.toml seeds the
   store and the environment is not read. [None] leaves it unset. *)
let with_searxng_address value f =
  let name = Web_search_provider.address_env_name Web_search_provider.Searxng in
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.declare_file_owned [ name ];
  Option.iter (Config_boot_overrides.set name) value;
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f

let searxng_address () = Web_search_provider.configured_address Web_search_provider.Searxng

let test_a_refused_searxng_address_redacts_userinfo () =
  with_searxng_address (Some "user:SECRETPASS6@search.example:8888") (fun () ->
    match searxng_address () with
    | Error msg ->
      Alcotest.(check bool)
        "scheme-less error redacts password"
        false
        (contains msg "SECRETPASS6");
      Alcotest.(check bool)
        "scheme-less error shows redacted authority"
        true
        (contains msg "[REDACTED]@search.example:8888");
      Alcotest.(check bool) "the error names the key" true
        (contains msg "web_search.searxng_url")
    | Ok (_ : string option) -> Alcotest.fail "expected a scheme refusal");
  with_searxng_address (Some "http:user:SECRETPASS6@search.example") (fun () ->
    match searxng_address () with
    | Error msg ->
      Alcotest.(check bool)
        "missing-// http error redacts password"
        false
        (contains msg "SECRETPASS6")
    | Ok (_ : string option) -> Alcotest.fail "expected a missing-// refusal")

(* SearXNG has no address in code: unset, nothing admits it and a call that
   names it fails with the key. Set, it is admitted and the call goes there. *)
let test_only_its_address_admits_searxng () =
  let searxng = Web_search_provider.Searxng in
  List.iter
    (fun (label, value) ->
       with_searxng_address value (fun () ->
         Alcotest.(check bool) (label ^ " does not admit it") false
           (Web_search_provider.admitted searxng);
         match Web_search_provider.address searxng with
         | Ok url -> Alcotest.failf "%s gave the address %s" label url
         | Error msg ->
           Alcotest.(check bool) (label ^ ": the error names the key") true
             (contains msg "web_search.searxng_url")))
    [ "unset", None; "blank", Some "  " ];
  with_searxng_address (Some "http://127.0.0.1:8888/") (fun () ->
    Alcotest.(check bool) "a set address admits it" true
      (Web_search_provider.admitted searxng);
    Alcotest.(check (result string string)) "and is where a call goes"
      (Ok "http://127.0.0.1:8888") (Web_search_provider.address searxng))

let test_a_searxng_url_is_written_as_given () =
  with_config runtime_base (fun path ->
    applied path [ Web_search_setup.Set_searxng_url "https://search.example:8443" ];
    let { Web_search_setup.settings; _ } = observe path in
    Alcotest.(check (option string))
      "searxng_url" (Some "https://search.example:8443") settings.Web_search_setup.searxng_url)

let test_two_changes_to_one_key_are_refused () =
  with_config with_section (fun path ->
    match
      apply
        path
        [ Web_search_setup.Set_provider_order (providers Web_search_provider.Brave [])
        ; Web_search_setup.Unset Web_search_setup.Provider_order
        ]
    with
    | Error (Web_search_setup.Conflicting_changes Web_search_setup.Provider_order) ->
      Alcotest.(check string) "the file is untouched" with_section (read path)
    | Ok _ -> Alcotest.fail "two changes to one key must not be applied"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

let test_a_stale_revision_writes_nothing () =
  with_config with_section (fun path ->
    let stale = (observe path).Web_search_setup.revision in
    let concurrent = with_section ^ "\n# another session was here\n" in
    Out_channel.with_open_bin path (fun out -> output_string out concurrent);
    match
      Web_search_setup.apply
        ~runtime_config_path:path
        ~expected_revision:stale
        [ Web_search_setup.Set_provider_order (providers Web_search_provider.Exa []) ]
    with
    | Error Web_search_setup.Configuration_changed ->
      Alcotest.(check string) "the other writer's text is intact" concurrent (read path)
    | Ok _ -> Alcotest.fail "a stale revision must not be applied"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

(* [web_search] spelled as an inline table: a line editor opens a second
   [web_search] table beside it, which the file refuses to load. That has to
   come back as a refusal, not as a half-written file. *)
let test_an_inline_table_is_refused_not_half_written () =
  (* At the root, before any header: after one it would be a key of that table. *)
  let inline = "web_search = { provider_order = \"brave\" }\n" ^ runtime_base in
  with_config inline (fun path ->
    match apply path [ Web_search_setup.Set_provider_order (providers Web_search_provider.Tavily []) ] with
    | Error Web_search_setup.Table_not_reachable ->
      Alcotest.(check string) "the file is untouched" inline (read path)
    | Ok _ -> Alcotest.fail "an inline table must not be written beside"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

(* Dotted keys at the root define the table, and a [web_search] header opened
   after them is invalid TOML 1.0 that Otoml still reads. Without the check the
   file would commit and then fail a strict reader. *)
let test_dotted_keys_at_the_root_are_refused_not_written_beside () =
  let dotted =
    {|web_search.timeout_sec = 20
[autonomous]
wake_prompt = """
[web_search]
"""
|}
    ^ runtime_base
  in
  with_config dotted (fun path ->
    match apply path [ Web_search_setup.Set_provider_order (providers Web_search_provider.Brave []) ] with
    | Error Web_search_setup.Table_not_reachable ->
      Alcotest.(check string) "the file is untouched" dotted (read path)
    | Ok _ -> Alcotest.fail "a header must not be opened beside dotted keys"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

(* A value left open in [web_search] runs to the end of the file, so every
   table after it reads as part of that value. Setting the open key used to
   write the rest of the file back as that one line: the text that came out
   loaded, read back, and lost every provider. The edit is refused instead,
   and the refusal names the line. *)
let test_a_value_left_open_is_refused_not_cut_off () =
  let unclosed = "[web_search]\nprovider_order = \"searxng\"\ntimeout_sec = [20,\n\n" ^ runtime_base in
  match Web_search_setup.edit_text [ Web_search_setup.Set_timeout_sec 30 ] unclosed with
  | Ok edited ->
    Alcotest.failf "a value left open must be refused, but the edit produced:\n%s" edited
  | Error error ->
    let message = Web_search_setup.error_message error in
    Alcotest.(check bool) ("the refusal names the open line: " ^ message) true
      (contains message "line 3 (timeout_sec)")

(* A file that is not TOML is unreadable, not an edit that failed: the same
   observe backs the no-option status. *)
let test_a_file_that_does_not_parse_is_unreadable () =
  with_config (runtime_base ^ "\n[web_search\n") (fun path ->
    match Web_search_setup.observe ~runtime_config_path:path with
    | Error (Web_search_setup.Configuration_unavailable _) -> ()
    | Ok _ -> Alcotest.fail "a file with an unclosed header must not observe"
    | Error error -> Alcotest.fail (Web_search_setup.error_message error))

(* ---- the table the writer and the search tool share ---- *)

let test_every_key_is_a_row_the_registry_owns () =
  List.iter
    (fun key ->
       match Keeper_runtime_setting_registry.find_by_toml_key (Web_search_setup.toml_key key) with
       | Some _ -> ()
       | None ->
         Alcotest.failf
           "%s is not a runtime setting the registry names" (Web_search_setup.toml_key key))
    Web_search_setup.all_of_key

(* The registry lists these variables again as documentation rows. Nothing
   derives one from the other, so this is what notices a provider added to one. *)
let test_what_admits_each_provider_is_a_registry_row () =
  let rows =
    List.map
      (fun (row : Keeper_runtime_setting_registry.setting) ->
         row.Keeper_runtime_setting_registry.env_name)
      Keeper_runtime_setting_registry.all
  in
  List.iter
    (fun provider ->
       let label = Web_search_provider.label provider in
       match Web_search_provider.admission provider with
       | Web_search_provider.Api_key names ->
         List.iter
           (fun name ->
              Alcotest.(check bool)
                (Printf.sprintf "%s (%s) is a registry row" name label)
                true
                (List.mem name rows))
           names
       | Web_search_provider.Address_set ->
         let key = Web_search_provider.address_key provider in
         Alcotest.(check bool)
           (Printf.sprintf "%s (%s) is a registry row" key label)
           true
           (Option.is_some (Keeper_runtime_setting_registry.find_by_toml_key key)))
    Web_search_provider.all

(* SearXNG is the one provider without a key: its address admits it, and a
   process that sends nothing with the host's keys still asks it. *)
let test_only_searxng_takes_no_key () =
  List.iter
    (fun provider ->
       Alcotest.(check bool)
         (Web_search_provider.label provider)
         (provider = Web_search_provider.Searxng)
         (match Web_search_provider.admission provider with
          | Web_search_provider.Address_set -> true
          | Web_search_provider.Api_key _ -> false))
    Web_search_provider.all

let test_labels_round_trip () =
  List.iter
    (fun provider ->
       Alcotest.(check bool)
         (Web_search_provider.label provider ^ " reads back as itself")
         true
         (Web_search_provider.of_label (Web_search_provider.label provider) = Some provider))
    Web_search_provider.all

let test_aliases_and_the_names_that_are_no_provider () =
  Alcotest.(check bool)
    "searx is searxng" true
    (Web_search_provider.of_label " SearX " = Some Web_search_provider.Searxng);
  Alcotest.(check bool)
    "brave-llm-context is brave_llm_context" true
    (Web_search_provider.of_label "brave-llm-context" = Some Web_search_provider.Brave_llm_context);
  List.iter
    (fun raw ->
       Alcotest.(check bool) (Printf.sprintf "%S names no provider" raw) true
         (Web_search_provider.of_label raw = None))
    [ "auto"; ""; "duckduckgo"; "brav" ]

let test_an_order_is_read_whole_or_refused () =
  let labels raw =
    Web_search_provider.parse_order raw
    |> Result.map (List.map Web_search_provider.label)
    |> Result.map_error (fun (_ : string) -> ())
  in
  let check_order = Alcotest.(check (result (list string) unit)) in
  check_order "an alias, blanks and a repeat" (Ok [ "searxng"; "zai" ])
    (labels " searx, ,zai,SEARXNG ");
  check_order "no name leaves the default order" (Ok []) (labels " , ");
  check_order "one unknown name refuses the whole order" (Error ()) (labels "brave,tavly")

(* A misspelt provider and the two keys the order replaced stop the file from
   loading, so none of them is ignored while a search uses another order. *)
let test_the_loader_refuses_what_the_order_does_not_hold () =
  List.iter
    (fun (key, line) ->
       with_config (Printf.sprintf "%s\n[web_search]\n%s\n" runtime_base line) (fun path ->
         Alcotest.(check bool)
           (line ^ " is reported") true
           (List.exists
              (fun problem -> contains problem ("web_search." ^ key))
              (observe path).Web_search_setup.problems)))
    [ "provider_order", "provider_order = \"brave,tavly\""
    ; "provider", "provider = \"brave\""
    ; "fallbacks", "fallbacks = \"exa\""
    ]

let test_the_default_order_leaves_out_the_grounded_provider () =
  Alcotest.(check (list string))
    "the chain a call starts from, before credentials filter it"
    [ "searxng"; "brave"; "tavily"; "exa"; "ollama" ]
    (List.map Web_search_provider.label Web_search_provider.default_order)

let test_a_blank_credential_is_absent_and_a_set_one_is_read_trimmed () =
  with_env "TAVILY_API_KEY" "   " (fun () ->
    Alcotest.(check bool)
      "blanks do not admit the provider" false
      (Web_search_provider.admitted Web_search_provider.Tavily);
    Unix.putenv "TAVILY_API_KEY" "  tvly-fixture  ";
    Alcotest.(check (option string))
      "the value is what a fetcher sends" (Some "tvly-fixture")
      (Web_search_provider.credential Web_search_provider.Tavily))

let () =
  Alcotest.run
    "web_search_setup"
    [ ( "observe"
      , [ Alcotest.test_case "reads the section" `Quick test_observe_reads_the_section
        ; Alcotest.test_case "a file without the section is unset" `Quick
            test_a_file_without_the_section_observes_as_unset
        ; Alcotest.test_case "a key of the wrong type is reported" `Quick
            test_a_key_of_the_wrong_type_is_reported
        ; Alcotest.test_case "a file that does not parse is unreadable" `Quick
            test_a_file_that_does_not_parse_is_unreadable
        ] )
    ; ( "writes"
      , [ Alcotest.test_case "a new section is appended and nothing else moves" `Quick
            test_a_new_section_is_appended_and_nothing_else_moves
        ; Alcotest.test_case "an edit keeps the notes and the other tables" `Quick
            test_an_edit_keeps_the_notes_and_the_other_tables
        ; Alcotest.test_case "the same change twice writes the same file" `Quick
            test_the_same_change_twice_writes_the_same_file
        ; Alcotest.test_case "the text edit writes what apply writes" `Quick
            test_the_text_edit_writes_what_apply_writes
        ; Alcotest.test_case "a provider list keeps order and drops repeats" `Quick
            test_a_provider_list_is_written_in_order_without_repeats
        ; Alcotest.test_case "a float is written as a float" `Quick
            test_a_float_is_written_as_a_float
        ; Alcotest.test_case "unset removes the key and only that key" `Quick
            test_unset_removes_the_key_and_only_that_key
        ; Alcotest.test_case "a searxng url is written as given" `Quick
            test_a_searxng_url_is_written_as_given
        ] )
    ; ( "refusals write nothing"
      , [ Alcotest.test_case "a timeout outside the range" `Quick
            test_a_timeout_outside_the_range_is_not_written
        ; Alcotest.test_case "a negative ttl" `Quick test_a_negative_ttl_is_not_written
        ; Alcotest.test_case "the refusal names the key" `Quick test_the_refusal_names_the_key
        ; Alcotest.test_case "a searxng url the reader would refuse" `Quick
            test_a_searxng_url_the_reader_would_refuse_is_not_written
        ; Alcotest.test_case "a refused searxng address redacts userinfo" `Quick
            test_a_refused_searxng_address_redacts_userinfo
        ; Alcotest.test_case "two changes to one key" `Quick
            test_two_changes_to_one_key_are_refused
        ; Alcotest.test_case "a stale revision" `Quick test_a_stale_revision_writes_nothing
        ; Alcotest.test_case "an inline table" `Quick
            test_an_inline_table_is_refused_not_half_written
        ; Alcotest.test_case "dotted keys at the root" `Quick
            test_dotted_keys_at_the_root_are_refused_not_written_beside
        ; Alcotest.test_case "a value left open" `Quick
            test_a_value_left_open_is_refused_not_cut_off
        ] )
    ; ( "the shared provider table"
      , [ Alcotest.test_case "every key is a registry row" `Quick
            test_every_key_is_a_row_the_registry_owns
        ; Alcotest.test_case "what admits each provider is a registry row" `Quick
            test_what_admits_each_provider_is_a_registry_row
        ; Alcotest.test_case "only searxng takes no key" `Quick
            test_only_searxng_takes_no_key
        ; Alcotest.test_case "only its address admits searxng" `Quick
            test_only_its_address_admits_searxng
        ; Alcotest.test_case "labels round trip" `Quick test_labels_round_trip
        ; Alcotest.test_case "aliases and names that are no provider" `Quick
            test_aliases_and_the_names_that_are_no_provider
        ; Alcotest.test_case "an order is read whole or refused" `Quick
            test_an_order_is_read_whole_or_refused
        ; Alcotest.test_case "the loader refuses what the order does not hold" `Quick
            test_the_loader_refuses_what_the_order_does_not_hold
        ; Alcotest.test_case "the default order leaves out the grounded provider" `Quick
            test_the_default_order_leaves_out_the_grounded_provider
        ; Alcotest.test_case "a blank credential is absent, a set one is trimmed" `Quick
            test_a_blank_credential_is_absent_and_a_set_one_is_read_trimmed
        ] )
    ]
