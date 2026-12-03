module Settings = Masc_desktop_store.Settings

let env pairs name = List.assoc_opt name pairs

let credential_problem : Settings.credential_problem -> string = function
  | Blank_workspace -> "Blank_workspace"
  | Relative_workspace folder -> Printf.sprintf "Relative_workspace %S" folder
  | Blank_token -> "Blank_token"

(* What a load came to, as text: the address and the credential, or why
   not. An unreadable file's reason is the reader's words, left out. *)
let loaded ?(getenv = env []) folder =
  match Settings.load ~getenv folder with
  | Ok { server; credential = Workspace workspace } -> Printf.sprintf "%s workspace %s" (Uri.to_string server) workspace
  | Ok { server; credential = Token token } -> Printf.sprintf "%s token %s" (Uri.to_string server) token
  | Error No_server -> "No_server"
  | Error (Bad_server text) -> Printf.sprintf "Bad_server %S" text
  | Error (Bad_credential { server; problem }) ->
    Printf.sprintf "Bad_credential %s %s" (Uri.to_string server) (credential_problem problem)
  | Error (Unreadable _) -> "Unreadable"

let saved folder (settings : Settings.t) =
  match Settings.save folder settings with
  | Ok () -> ()
  | Error message -> Alcotest.fail message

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
  Alcotest.(check string) "nothing yet" "No_server" (loaded folder);
  let server = Uri.of_string "https://masc.example:8935/base/" in
  saved folder { server; credential = Workspace "/home/me/work" };
  Alcotest.(check string) "a workspace" "https://masc.example:8935/base/ workspace /home/me/work" (loaded folder);
  Alcotest.(check string) "MASC_TOKEN over the file" "https://masc.example:8935/base/ token env-token"
    (loaded ~getenv:(env [ ("MASC_TOKEN", " env-token ") ]) folder);
  Alcotest.(check string) "a blank MASC_TOKEN is not one" "https://masc.example:8935/base/ workspace /home/me/work"
    (loaded ~getenv:(env [ ("MASC_TOKEN", "  ") ]) folder);
  saved folder { server; credential = Token "t-1" };
  Alcotest.(check string) "a token" "https://masc.example:8935/base/ token t-1" (loaded folder);
  let app = Filename.concat base "app" in
  Alcotest.(check int) "connection 0600" 0o600 (Scratch_folder.mode (Filename.concat app Settings.connection_file));
  Alcotest.(check int) "folder 0700" 0o700 (Scratch_folder.mode app)

let problems () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  let write contents =
    Out_channel.with_open_bin (Filename.concat app Settings.connection_file) (fun out -> output_string out contents)
  in
  let check name contents expected =
    write contents;
    Alcotest.(check string) name expected (loaded folder)
  in
  let local = "http://127.0.0.1:8935/" in
  Unix.mkdir app 0o700;
  check "not http" {|{"server":"ftp://x/","credential":["token","t-1"]}|} {|Bad_server "ftp://x/"|};
  check "a blank address" {|{"server":" ","credential":["token","t-1"]}|} "No_server";
  check "a blank token, with the saved address" {|{"server":"http://127.0.0.1:8935/","credential":["token"," "]}|}
    ("Bad_credential " ^ local ^ " Blank_token");
  check "a blank workspace" {|{"credential":["workspace",""],"server":"http://127.0.0.1:8935/"}|}
    ("Bad_credential " ^ local ^ " Blank_workspace");
  check "a relative workspace" {|{"server":"http://127.0.0.1:8935/","credential":["workspace"," me/work "]}|}
    ("Bad_credential " ^ local ^ {| Relative_workspace "me/work"|});
  check "whitespace dropped" {|{"server":" http://127.0.0.1:8935/ ","credential":["workspace"," /w "]}|}
    (local ^ " workspace /w");
  check "an empty file" "" "Unreadable";
  check "two credential forms" {|{"server":"http://127.0.0.1:8935/","credential":["workspace","/w"],"token":"t-1"}|} "Unreadable";
  check "duplicate address" {|{"server":"http://127.0.0.1:8935/","server":"http://127.0.0.1:8936/","token":"t-1"}|} "Unreadable";
  check "trailing value" {|{"server":"http://127.0.0.1:8935/","token":"t-1"} null|} "Unreadable";
  check "a key besides the two" {|{"server":"http://127.0.0.1:8935/","credential":["token","t-1"],"agent":"x"}|}
    "Unreadable";
  check "another kind of credential" {|{"server":"http://127.0.0.1:8935/","credential":["password","p"]}|} "Unreadable"

let prior_connection () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  Unix.mkdir app 0o700;
  let path = Filename.concat app Settings.connection_file in
  let address = "http://127.0.0.1:8935/" in
  Out_channel.with_open_bin path (fun out ->
      output_string out {|{"token":"t-1","server":"http://127.0.0.1:8935/"}|});
  Alcotest.(check string) "MASC_TOKEN still overrides"
    (address ^ " token env-token") (loaded ~getenv:(env [ ("MASC_TOKEN", "env-token") ]) folder);
  let settings =
    match Settings.load ~getenv:(env []) folder with
    | Ok settings -> settings
    | Error _ -> Alcotest.fail "could not load the prior connection"
  in
  Alcotest.(check string) "the prior connection still opens" (address ^ " token t-1") (loaded folder);
  saved folder settings;
  let stored = In_channel.with_open_bin path In_channel.input_all |> Yojson.Safe.from_string |> Yojson.Safe.sort in
  match stored with
  | `Assoc [ ("credential", `List [ `String "token"; `String "t-1" ]); ("server", `String server) ] ->
    Alcotest.(check string) "the paired address is preserved" address server
  | _ -> Alcotest.fail "the prior connection was not saved in the current shape"

let same_settings () =
  let settings address credential : Settings.t = { server = Uri.of_string address; credential } in
  let local = "http://127.0.0.1:8935/" in
  Alcotest.(check bool) "same" true (Settings.same (settings local (Token "a")) (settings local (Token "a")));
  Alcotest.(check bool) "another address" false
    (Settings.same (settings local (Token "a")) (settings "http://127.0.0.1:8936/" (Token "a")));
  Alcotest.(check bool) "another token" false (Settings.same (settings local (Token "a")) (settings local (Token "b")));
  Alcotest.(check bool) "a token and a workspace" false
    (Settings.same (settings local (Token "/a")) (settings local (Workspace "/a")))

(* A folder the group or others can enter is not used for the token. *)
let shared_folder () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  Unix.mkdir app 0o700;
  Unix.chmod app 0o750;
  (match Settings.save folder { server = Uri.of_string "http://127.0.0.1:8935/"; credential = Token "t-1" } with
   | Ok () -> Alcotest.fail "saved into a folder others can enter"
   | Error _ -> ());
  Alcotest.(check bool) "no connection written" false (Sys.file_exists (Filename.concat app Settings.connection_file));
  Alcotest.(check int) "the folder is left as it was" 0o750 (Scratch_folder.mode app)

let saved_as_a_pair () =
  Scratch_folder.with_folder @@ fun _ base folder ->
  let app = Filename.concat base "app" in
  let save address credential = Settings.save folder { server = Uri.of_string address; credential } in
  let first = "http://127.0.0.1:8935/" and next = "http://127.0.0.1:8936/" in
  (match save first (Workspace "/w") with Ok () -> () | Error message -> Alcotest.fail message);
  Unix.chmod app 0o750;
  Alcotest.(check bool) "a refused save" true (Result.is_error (save next (Token "t-2")));
  Unix.chmod app 0o700;
  Alcotest.(check string) "a refused save leaves the saved pair" (first ^ " workspace /w") (loaded folder);
  (match save next (Token "t-2") with Ok () -> () | Error message -> Alcotest.fail message);
  Alcotest.(check string) "the new pair takes effect together" (next ^ " token t-2") (loaded folder);
  Alcotest.(check (list string)) "one file, no temporary" [ Settings.connection_file ]
    (List.sort String.compare (Array.to_list (Sys.readdir app)))

let simultaneous_saves () =
  Scratch_folder.with_folder @@ fun _ _ folder ->
  let save address credential () = saved folder { server = Uri.of_string address; credential } in
  let a = "http://127.0.0.1:8935/" and b = "http://127.0.0.1:8936/" in
  Eio.Fiber.both (save a (Token "t-1")) (save b (Workspace "/w"));
  Alcotest.(check bool) "final file contains one whole saved connection" true
    (List.mem (loaded folder) [ a ^ " token t-1"; b ^ " workspace /w" ])

let () =
  Alcotest.run "settings"
    [
      ( "settings",
        [
          Alcotest.test_case "config folder" `Quick config_folder;
          Alcotest.test_case "save and load" `Quick save_and_load;
          Alcotest.test_case "problems" `Quick problems;
          Alcotest.test_case "prior connection opens and saves in the current shape" `Quick prior_connection;
          Alcotest.test_case "same settings" `Quick same_settings;
          Alcotest.test_case "shared folder" `Quick shared_folder;
          Alcotest.test_case "saved as a pair" `Quick saved_as_a_pair;
          Alcotest.test_case "simultaneous saves retain one whole pair" `Quick simultaneous_saves;
        ] );
    ]
