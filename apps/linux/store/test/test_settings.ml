module Settings = Masc_desktop_store.Settings

let env pairs name = List.assoc_opt name pairs

let problem =
  Alcotest.testable
    (fun ppf -> function
      | Settings.No_server -> Format.pp_print_string ppf "No_server"
      | Bad_server text -> Format.fprintf ppf "Bad_server %S" text
      | No_token server -> Format.fprintf ppf "No_token %s" (Uri.to_string server)
      | Unreadable message -> Format.fprintf ppf "Unreadable %S" message)
    (fun a b ->
      match (a, b) with
      | Settings.No_token a, Settings.No_token b -> Uri.equal a b
      | (No_server | Bad_server _ | No_token _ | Unreadable _), _ -> a = b)

let loaded ?(getenv = env []) folder =
  Result.map (fun (t : Settings.t) -> (Uri.to_string t.server, t.token)) (Settings.load ~getenv folder)

let config_folder () =
  let folder pairs = Settings.config_folder ~getenv:(env pairs) in
  Alcotest.(check (result string string)) "XDG" (Ok "/x/masc-desktop") (folder [ ("XDG_CONFIG_HOME", "/x"); ("HOME", "/h") ]);
  Alcotest.(check (result string string)) "a relative XDG is ignored" (Ok "/h/.config/masc-desktop")
    (folder [ ("XDG_CONFIG_HOME", "x"); ("HOME", "/h") ]);
  Alcotest.(check bool) "neither" true (Result.is_error (folder []));
  Alcotest.(check (result string string)) "records under XDG state" (Ok "/s/masc-desktop/operations")
    (Settings.state_folder ~getenv:(env [ ("XDG_STATE_HOME", "/s"); ("HOME", "/h") ]));
  Alcotest.(check (result string string)) "records under HOME" (Ok "/h/.local/state/masc-desktop/operations")
    (Settings.state_folder ~getenv:(env [ ("HOME", "/h") ]))

let save_and_load () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  Alcotest.(check (result (pair string string) problem)) "nothing yet" (Error No_server) (loaded folder);
  let server = Uri.of_string "https://masc.example:8935/base/" in
  (match Settings.save folder { server; token = "t-1" } with Ok () -> () | Error message -> Alcotest.fail message);
  Alcotest.(check (result (pair string string) problem)) "both" (Ok ("https://masc.example:8935/base/", "t-1")) (loaded folder);
  Alcotest.(check (result (pair string string) problem)) "MASC_TOKEN over the file"
    (Ok ("https://masc.example:8935/base/", "env-token"))
    (loaded ~getenv:(env [ ("MASC_TOKEN", " env-token ") ]) folder);
  Alcotest.(check (result (pair string string) problem)) "a blank MASC_TOKEN is not one"
    (Ok ("https://masc.example:8935/base/", "t-1"))
    (loaded ~getenv:(env [ ("MASC_TOKEN", "  ") ]) folder);
  let app = Filename.concat base "app" in
  Alcotest.(check int) "token 0600" 0o600 (Scratch_folder.mode (Filename.concat app Settings.token_file));
  Alcotest.(check int) "folder 0700" 0o700 (Scratch_folder.mode app)

let problems () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let write name contents =
    Out_channel.with_open_bin (Filename.concat (Filename.concat base "app") name) (fun out -> output_string out contents)
  in
  Unix.mkdir (Filename.concat base "app") 0o700;
  write Settings.server_file "ftp://x/\n";
  Alcotest.(check (result (pair string string) problem)) "not http" (Error (Bad_server "ftp://x/")) (loaded folder);
  write Settings.server_file "http://127.0.0.1:8935/\n";
  let saved = Uri.of_string "http://127.0.0.1:8935/" in
  Alcotest.(check (result (pair string string) problem)) "no token, with the saved address" (Error (No_token saved))
    (loaded folder);
  write Settings.token_file "\n";
  Alcotest.(check (result (pair string string) problem)) "a blank token" (Error (No_token saved)) (loaded folder)

(* A folder the group or others can enter is not used for the token. *)
let shared_folder () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  Unix.mkdir app 0o700;
  Unix.chmod app 0o750;
  (match Settings.save folder { server = Uri.of_string "http://127.0.0.1:8935/"; token = "t-1" } with
   | Ok () -> Alcotest.fail "saved into a folder others can enter"
   | Error _ -> ());
  Alcotest.(check bool) "no token written" false (Sys.file_exists (Filename.concat app Settings.token_file));
  Alcotest.(check int) "the folder is left as it was" 0o750 (Scratch_folder.mode app)

let () =
  Alcotest.run "settings"
    [
      ( "settings",
        [
          Alcotest.test_case "config folder" `Quick config_folder;
          Alcotest.test_case "save and load" `Quick save_and_load;
          Alcotest.test_case "problems" `Quick problems;
          Alcotest.test_case "shared folder" `Quick shared_folder;
        ] );
    ]
