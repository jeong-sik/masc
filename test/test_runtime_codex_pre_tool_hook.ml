(* The Codex client started with a pre-tool hook: [Native_none] with
   [Runtime_codex_app_server.config.pre_tool_hook].

   A shell script stands in for [codex app-server]. It records the arguments
   it was started with and each request line its steps read, and answers in
   the order the client asks, so the cases read back what the client sent up
   to its last step. Lines after that are read and dropped, so "the client
   sent nothing more" is read from the client's own record of the frames it
   wrote ([on_context_submission]), not from the script. The hook itself is never run here: whether Codex obeys a hook is
   measured against a real Codex, not against this script. The [hooks/list]
   answers have the members codex-cli 0.179.0 gave for a hook passed as a
   session flag; the hash is made up. *)
open Alcotest

module Client = Runtime_codex_app_server
module Home = Runtime_verification_codex_home

let feature doc key = Otoml.find_opt doc Otoml.get_boolean [ "features"; key ]

(* The account's own configuration: what it says about features is not
   carried into a private home. *)
let account_config = {|model = "gpt-fixture"
[features]
hooks = true
view_image = true
|}

let projected purpose =
  match Home.project_config ~purpose account_config with
  | Error detail -> fail detail
  | Ok body -> body
;;

let test_asks_first_home_leaves_hooks_on () =
  let doc = Otoml.Parser.from_string (projected Home.Asks_first) in
  check (option bool) "hooks is not turned off" None (feature doc "hooks");
  check (option bool) "image viewing is off" (Some false) (feature doc "view_image");
  check (option bool) "sleep is off" (Some false) (feature doc "sleep_tool");
  check (option bool) "shell stays off" (Some false) (feature doc "shell_tool");
  check (option bool) "plugins stay off" (Some false) (feature doc "plugins")
;;

let test_verification_home_turns_hooks_off_too () =
  let doc = Otoml.Parser.from_string (projected Home.Verification) in
  check (option bool) "hooks is off" (Some false) (feature doc "hooks");
  check (option bool) "image viewing is off" (Some false) (feature doc "view_image");
  check (option bool) "sleep is off" (Some false) (feature doc "sleep_tool")
;;

(* A directory of this test's own. Everything in it is removed afterwards. *)
let with_directory f =
  let directory = Filename.temp_dir "masc-codex-asks-first-" "" in
  (* A prepared home may hold links to its account home's login. A link is
     removed and never followed: the lock's link can name no file yet. *)
  let rec remove path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path
    | { Unix.st_kind =
          Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
      ; _
      } -> Sys.remove path
  in
  Fun.protect ~finally:(fun () -> remove directory) (fun () -> f directory)
;;

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

(* A private home made the way a caller makes one, from an account home
   under the same directory. *)
let home_of ~directory purpose =
  let source_home = Filename.concat directory "account" in
  Sys.mkdir source_home 0o700;
  write_file (Filename.concat source_home "config.toml") account_config;
  match Home.prepare ~purpose ~source_home ~directory () with
  | Ok home -> home
  | Error detail -> fail detail
;;

let test_home_purpose_is_read_back () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    check bool "prepared to ask first" true (Home.prepared_as Home.Asks_first ~home);
    check bool "not a verification home" false (Home.prepared_as Home.Verification ~home);
    check bool "a home that is not there" false
      (Home.prepared_as Home.Asks_first ~home:(Filename.concat directory "absent")))
;;

(* Where the link at [path] points, when a link stands there. *)
let link_target path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
  | { Unix.st_kind = Unix.S_LNK; _ } -> Some (Unix.readlink path)
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> None
;;

let shared_login_places home =
  List.map
    (fun file ->
       let name = Home.shared_login_file_name file in
       name, link_target (Filename.concat home name))
    Home.shared_login_files
;;

(* A private home holds no copy of the login. Each shared file is a link to
   the account home's file of the same name, the lock's too though no lock
   file is there yet, so what Codex writes for a refreshed login lands in the
   account home. *)
let test_home_links_to_the_account_login () =
  with_directory (fun directory ->
    let source_home = Filename.concat directory "account" in
    Sys.mkdir source_home 0o700;
    write_file (Filename.concat source_home "config.toml") account_config;
    write_file (Home.auth_path ~codex_home:source_home) "a made-up login";
    match Home.prepare ~purpose:Home.Asks_first ~source_home ~directory () with
    | Error detail -> fail detail
    | Ok home ->
      check
        (list (pair string (option string)))
        "each shared file is a link to the account home's"
        (List.map
           (fun file ->
              let name = Home.shared_login_file_name file in
              name, Some (Filename.concat source_home name))
           Home.shared_login_files)
        (shared_login_places home))
;;

let test_home_without_a_login_has_no_link () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Verification in
    check
      (list (pair string (option string)))
      "nothing stands at the shared places"
      (List.map (fun file -> Home.shared_login_file_name file, None) Home.shared_login_files)
      (shared_login_places home);
    List.iter
      (fun file ->
         check bool "no file either" false
           (Sys.file_exists (Filename.concat home (Home.shared_login_file_name file))))
      Home.shared_login_files)
;;

let session_flag_key = "/<session-flags>/config.toml:pre_tool_use:0:0"
let hook_hash = "sha256:f0a1"

let hook : Client.pre_tool_hook =
  { hook_command = {|/opt/masc/bin/masc hook "walk 1"|}; hook_timeout_s = 20 }
;;

let hook_definition_flag =
  {|hooks.PreToolUse=[{hooks=[{type="command",command="/opt/masc/bin/masc hook \"walk 1\"",onFailure="block",timeout=20}]}]|}
;;

let hook_trust_flag =
  {|hooks.state={"/<session-flags>/config.toml:pre_tool_use:0:0"={trusted_hash="sha256:f0a1"}}|}
;;

(* One hook of a listing, with every member codex-cli 0.179.0 gives. *)
let listed_hook_json
      ?(key = session_flag_key)
      ?(event = "preToolUse")
      ?(source = "sessionFlags")
      ?(handler = "command")
      ?(command = Some hook.hook_command)
      ?(async = false)
      ?(matcher = `Null)
      ?(timeout = 20)
      ?(enabled = true)
      ?(hash = hook_hash)
      ?(trust = "trusted")
      ()
  : Yojson.Safe.t
  =
  `Assoc
    [ "key", `String key
    ; "eventName", `String event
    ; "handlerType", `String handler
    ; ( "command"
      , match command with
        | Some command -> `String command
        | None -> `Null )
    ; "async", `Bool async
    ; "matcher", matcher
    ; "timeoutSec", `Int timeout
    ; "statusMessage", `Null
    ; "additionalContextLimit", `Null
    ; "sourcePath", `String "/<session-flags>/config.toml"
    ; "source", `String source
    ; "pluginId", `Null
    ; "environmentId", `Null
    ; "displayOrder", `Int 0
    ; "enabled", `Bool enabled
    ; "isManaged", `Bool false
    ; "currentHash", `String hash
    ; "trustStatus", `String trust
    ]
;;

let listing_json ?(errors = []) ?(warnings = []) hooks : Yojson.Safe.t =
  `Assoc
    [ ( "data"
      , `List
          [ `Assoc
              [ "cwd", `String "/tmp"
              ; "hooks", `List hooks
              ; "warnings", `List (List.map (fun warning -> `String warning) warnings)
              ; ( "errors"
                , `List
                    (List.map
                       (fun (path, message) ->
                          `Assoc [ "path", `String path; "message", `String message ])
                       errors) )
              ]
          ] )
    ]
;;

let listing_of json =
  match Client.hook_listing_of_json json with
  | Ok listing -> listing
  | Error error -> fail (Client.error_to_string error)
;;

let untrusted_listing = listing_json [ listed_hook_json ~trust:"untrusted" () ]
let trusted_listing = listing_json [ listed_hook_json () ]
let no_hook_listing = listing_json []

let second_hook =
  listed_hook_json
    ~key:"/home/config.toml:pre_tool_use:0:0"
    ~source:"user"
    ~timeout:600
    ~hash:"sha256:2"
    ()
;;

let two_hook_listing = listing_json [ listed_hook_json (); second_hook ]

let trusted_hook =
  match Client.trust_pre_tool_hook hook (listing_of untrusted_listing) with
  | Ok trusted -> trusted
  | Error refusal -> failwith (Client.pre_tool_hook_refusal_to_string refusal)
;;

let refusal =
  testable
    (fun formatter refusal ->
       Format.pp_print_string formatter (Client.pre_tool_hook_refusal_to_string refusal))
    ( = )
;;

let test_listing_is_decoded () =
  match (listing_of trusted_listing).hooks with
  | [ listed ] ->
    check string "key" session_flag_key listed.listed_key;
    check string "hash" hook_hash listed.listed_hash;
    check bool "enabled" true listed.listed_enabled;
    check bool "the call waits for it" false listed.listed_async;
    check int "time limit" 20 listed.listed_timeout_s;
    check (option string) "matcher" None listed.listed_matcher;
    check bool "runs before a tool call" true (listed.listed_event = Client.Pre_tool_use);
    check bool "given by a session flag" true (listed.listed_source = Client.Session_flags);
    check bool "the command as given" true
      (listed.listed_handler = Client.Command_handler hook.hook_command);
    check bool "trusted" true (listed.listed_trust = Client.Hook_trusted)
  | hooks -> fail (Printf.sprintf "expected one hook, got %d" (List.length hooks))
;;

let test_unknown_names_are_carried () =
  let listing =
    listing_of
      (listing_json
         ~errors:[ "/home/config.toml", "bad hook" ]
         ~warnings:[ "skipped one" ]
         [ listed_hook_json
             ~event:"postToolUse"
             ~source:"user"
             ~handler:"prompt"
             ~command:None
             ~trust:"quarantined"
             ~matcher:(`String "shell")
             ()
         ])
  in
  check (list string) "errors then warnings"
    [ "/home/config.toml: bad hook"; "skipped one" ]
    listing.hook_problems;
  match listing.hooks with
  | [ listed ] ->
    check bool "event kept by name" true
      (listed.listed_event = Client.Other_hook_event "postToolUse");
    check bool "source kept by name" true
      (listed.listed_source = Client.Other_hook_source "user");
    check bool "handler kept by name" true
      (listed.listed_handler = Client.Other_hook_handler "prompt");
    check bool "trust kept by name" true
      (listed.listed_trust
       = Client.Hook_distrusted (Client.Hook_trust_unrecognized "quarantined"));
    check (option string) "matcher" (Some "shell") listed.listed_matcher
  | hooks -> fail (Printf.sprintf "expected one hook, got %d" (List.length hooks))
;;

let without member = function
  | `Assoc fields -> `Assoc (List.remove_assoc member fields)
  | other -> other
;;

let test_malformed_listing_is_a_protocol_error () =
  let entry hooks = `Assoc [ "cwd", `String "/a"; "hooks", `List hooks; "warnings", `List []; "errors", `List [] ] in
  List.iter
    (fun (name, json) ->
       match Client.hook_listing_of_json json with
       | Error (Client.Protocol_error { stage = "hooks/list"; _ }) -> ()
       | Error error -> fail (name ^ ": " ^ Client.error_to_string error)
       | Ok _ -> fail (name ^ ": decoded"))
    [ "no entry", `Assoc [ "data", `List [] ]
    ; "two entries", `Assoc [ "data", `List [ entry []; entry [] ] ]
    ; "a hook without its hash", listing_json [ without "currentHash" (listed_hook_json ()) ]
    ; ( "a command hook without its command"
      , listing_json [ listed_hook_json ~command:None () ] )
    ; ( "a hook that does not say whether the call waits"
      , listing_json [ without "async" (listed_hook_json ()) ] )
    ; "no warnings member", `Assoc [ "data", `List [ without "warnings" (entry []) ] ]
    ]
;;

let test_trust_is_read_from_a_listing () =
  check string "key" session_flag_key trusted_hook.hook_key;
  check string "hash" hook_hash trusted_hook.trusted_hash;
  let refused name ?(hook = hook) expected json =
    check (result unit refusal) name (Error expected)
      (Result.map ignore (Client.trust_pre_tool_hook hook (listing_of json)))
  in
  refused "a second hook" Client.Several_hooks_listed two_hook_listing;
  refused "a reported warning" (Client.Hook_problems_reported [ "skipped one" ])
    (listing_json ~warnings:[ "skipped one" ] [ listed_hook_json () ]);
  refused "a reported error" (Client.Hook_problems_reported [ "/home/config.toml: bad hook" ])
    (listing_json ~errors:[ "/home/config.toml", "bad hook" ] [ listed_hook_json () ]);
  refused "no hook listed" Client.No_hook_listed no_hook_listing;
  refused "another event" (Client.Hook_on_another_event "postToolUse")
    (listing_json [ listed_hook_json ~event:"postToolUse" () ]);
  refused "another source" (Client.Hook_from_another_source "user")
    (listing_json [ listed_hook_json ~source:"user" () ]);
  refused "another handler" (Client.Hook_with_another_handler "prompt")
    (listing_json [ listed_hook_json ~handler:"prompt" ~command:None () ]);
  refused "another command" Client.Hook_command_differs
    (listing_json [ listed_hook_json ~command:(Some "/bin/true") () ]);
  refused "a call that does not wait" Client.Hook_runs_async
    (listing_json [ listed_hook_json ~async:true () ]);
  refused "disabled" Client.Hook_disabled
    (listing_json [ listed_hook_json ~enabled:false () ]);
  refused "a matcher" Client.Hook_has_matcher
    (listing_json [ listed_hook_json ~matcher:(`String "shell") () ]);
  refused "another time limit" ~hook:{ hook with hook_timeout_s = 600 }
    Client.Hook_time_limit_differs trusted_listing
;;

let test_in_force () =
  let in_force json = Client.pre_tool_hook_in_force trusted_hook (listing_of json) in
  check (result unit refusal) "the trusted hook alone" (Ok ()) (in_force trusted_listing);
  let refused name expected json =
    check (result unit refusal) name (Error expected) (in_force json)
  in
  let distrusted name trust expected =
    refused name (Client.Hook_not_trusted expected) (listing_json [ listed_hook_json ~trust () ])
  in
  distrusted "untrusted" "untrusted" Client.Hook_untrusted;
  distrusted "modified" "modified" Client.Hook_modified;
  distrusted "managed" "managed" Client.Hook_managed;
  distrusted "a trust status this client does not know" "quarantined"
    (Client.Hook_trust_unrecognized "quarantined");
  refused "a second hook" Client.Several_hooks_listed two_hook_listing;
  refused "no hook listed" Client.No_hook_listed no_hook_listing;
  refused "another key" Client.Hook_key_differs
    (listing_json [ listed_hook_json ~key:"/home/config.toml:pre_tool_use:0:0" () ]);
  refused "another hash" Client.Hook_hash_differs
    (listing_json [ listed_hook_json ~hash:"sha256:other" () ])
;;

(* The fake app-server. [Read] takes one request line; [Reply] writes one
   line. After its last step it reads until the client closes the pipe. *)
type step =
  | Read
  | Reply of string

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let lines path =
  if Sys.file_exists path then In_channel.with_open_bin path In_channel.input_lines else []
;;

type fixture =
  { cli_path : string
  ; argv : unit -> string list
  ; requests : unit -> Yojson.Safe.t list
  }

let fixture ~directory steps =
  let cli_path = Filename.concat directory "codex-fixture.sh" in
  let argv_path = Filename.concat directory "argv.txt" in
  let requests_path = Filename.concat directory "requests.txt" in
  let step = function
    | Read ->
      "IFS= read -r request || exit 98\nprintf '%s\\n' \"$request\" >> "
      ^ shell_quote requests_path
      ^ "\n"
    | Reply line -> "printf '%s\\n' " ^ shell_quote line ^ "\n"
  in
  write_file
    cli_path
    ("#!/bin/sh\nprintf '%s\\n' \"$@\" > "
     ^ shell_quote argv_path
     ^ "\n"
     ^ String.concat "" (List.map step steps)
     ^ "while IFS= read -r ignored; do :; done\n");
  Unix.chmod cli_path 0o700;
  { cli_path
  ; argv = (fun () -> lines argv_path)
  ; requests = (fun () -> List.map Yojson.Safe.from_string (lines requests_path))
  }
;;

let init_reply =
  {|{"id":1,"result":{"userAgent":"fixture/0.179.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}|}
;;

let account_reply =
  {|{"id":2,"result":{"account":{"type":"chatgpt","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}|}
;;

let thread_reply = {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture"}}|}

let reply id result =
  Yojson.Safe.to_string (`Assoc [ "id", `Int id; "result", result ])
;;

let item_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":1,"item":{"type":"agentMessage","id":"message-1","text":"MASC_FIXTURE_OK","phase":"final_answer"}}}|}
;;

let turn_completed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[{"type":"agentMessage","id":"message-1","text":"MASC_FIXTURE_OK","phase":"final_answer"}],"status":"completed"}}}|}
;;

let config ~cli_path ~home : Client.config =
  { (Client.default_config ()) with
    cli_path
  ; isolated_home = Some home
  ; native = Runtime_native_tools.Native_none
  ; admission_timeout_s = 10.0
  }
;;

let account () = Masc_test_deps.authorized_account (Masc_test_deps.codex_account ())

let methods requests =
  List.map (fun request -> Yojson.Safe.Util.(member "method" request |> to_string)) requests
;;

let read_hook ?(hook = hook) config =
  Eio_main.run (fun env ->
    Client.read_pre_tool_hook
      ~mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env)
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
      ~account:(account ())
      config
      hook)
;;

let run_turn ?on_context_submission ?on_stream_event ?probe_mcp_server config =
  Eio_main.run (fun env ->
    Client.run_turn
      ?on_context_submission
      ?on_stream_event
      ?probe_mcp_server
      ~thread:Client.Ephemeral
      ~mgr:(Eio.Stdenv.process_mgr env)
      ~clock:(Eio.Stdenv.clock env)
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
      ~account:(account ())
      config
      ~prompt:"fixture"
      ~images:[])
;;

(* Reading the hook starts a client with the hook and no record of its hash,
   asks for nothing but the listing, and returns what Codex listed. *)
let test_hook_is_read_from_codex () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture =
      fixture
        ~directory
        [ Read; Reply init_reply; Read; Read; Reply (reply 2 untrusted_listing) ]
    in
    (match read_hook (config ~cli_path:fixture.cli_path ~home) with
     | Error error -> fail (Client.error_to_string error)
     | Ok trusted ->
       check string "key" session_flag_key trusted.hook_key;
       check string "hash" hook_hash trusted.trusted_hash);
    let argv = fixture.argv () in
    check bool "the hook is given" true (List.mem hook_definition_flag argv);
    check bool "no record of its hash yet" false
      (List.exists (String.starts_with ~prefix:"hooks.state=") argv);
    check bool "the home's switches are repeated" true (List.mem "features.view_image=false" argv);
    check bool "the hooks feature is turned on" true (List.mem "features.hooks=true" argv);
    check bool "and not turned off" false (List.mem "features.hooks=false" argv);
    let requests = fixture.requests () in
    check (list string) "the listing is asked for right after the handshake"
      [ "initialize"; "initialized"; "hooks/list" ]
      (methods requests);
    check (list string) "for the cwd of the turn" [ "/tmp" ]
      Yojson.Safe.Util.(
        List.nth requests 2 |> member "params" |> member "cwds" |> to_list |> List.map to_string))
;;

(* Up to the answer to [hooks/list], which is request 4. *)
let turn_steps listing_reply =
  [ Read; Reply init_reply; Read; Read; Reply account_reply; Read; Reply listing_reply ]
;;

(* A turn checks the listing before it starts a thread, then runs on an
   ephemeral thread under the read profile. *)
let test_turn_starts_when_the_hook_is_in_force () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture =
      fixture
        ~directory
        (turn_steps (reply 4 trusted_listing)
         @ [ Read
           ; Reply thread_reply
           ; Read
           ; Reply (reply 5 (`Assoc [ "turn", `Assoc [ "id", `String "turn-1" ] ]))
           ; Reply item_completed
           ; Reply turn_completed
           ])
    in
    let config =
      { (config ~cli_path:fixture.cli_path ~home) with pre_tool_hook = Some trusted_hook }
    in
    let context_frames = ref [] in
    (match
       run_turn
         ~on_context_submission:(fun frame -> context_frames := frame :: !context_frames)
         config
     with
     | Ok result -> check string "the turn's answer" "MASC_FIXTURE_OK" result.text
     | Error error -> fail (Client.error_to_string error));
    (* The same record that reads empty when the hook is not in force. *)
    check bool "the client reports the thread and the turn it wrote" true
      (List.rev !context_frames = [ Client.Thread_start; Client.Turn_start ]);
    let argv = fixture.argv () in
    check bool "the hooks feature is turned on" true (List.mem "features.hooks=true" argv);
    check bool "the hook is given" true (List.mem hook_definition_flag argv);
    check bool "with the record of its hash" true (List.mem hook_trust_flag argv);
    let requests = fixture.requests () in
    check (list string) "the listing comes before the thread"
      [ "initialize"; "initialized"; "account/read"; "hooks/list"; "thread/start"; "turn/start" ]
      (methods requests);
    let thread_start = Yojson.Safe.Util.(List.nth requests 4 |> member "params") in
    check string "read profile" "masc-keeper-read"
      Yojson.Safe.Util.(member "permissions" thread_start |> to_string);
    check bool "ephemeral thread" true
      Yojson.Safe.Util.(member "ephemeral" thread_start |> to_bool))
;;

let stopped_before_the_thread ~name listing_reply expect =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture = fixture ~directory (turn_steps listing_reply) in
    let config =
      { (config ~cli_path:fixture.cli_path ~home) with pre_tool_hook = Some trusted_hook }
    in
    (* The frames that carry context: thread/start, turn/start and what
       follows them. The client reports each one it wrote. *)
    let context_frames = ref 0 in
    (match run_turn ~on_context_submission:(fun _ -> incr context_frames) config with
     | Ok _ -> fail (name ^ ": the turn ran")
     | Error error -> expect error);
    check int (name ^ ": no thread request was written") 0 !context_frames;
    check (list string) (name ^ ": the listing was the last request read")
      [ "initialize"; "initialized"; "account/read"; "hooks/list" ]
      (methods (fixture.requests ())))
;;

let test_turn_stops_when_the_hook_is_not_in_force () =
  List.iter
    (fun (name, listing, expected) ->
       stopped_before_the_thread ~name (reply 4 listing) (function
         | Client.Pre_tool_hook_not_in_force found -> check refusal name expected found
         | error -> fail (name ^ ": " ^ Client.error_to_string error)))
    [ "untrusted", untrusted_listing, Client.Hook_not_trusted Client.Hook_untrusted
    ; "a second hook", two_hook_listing, Client.Several_hooks_listed
    ; "no hook listed", no_hook_listing, Client.No_hook_listed
    ]
;;

(* An answer this client cannot read, and a Codex that does not know the
   request, stop the turn as well, each as what it is. *)
let test_turn_stops_when_the_listing_cannot_be_had () =
  stopped_before_the_thread
    ~name:"an answer in another shape"
    (reply 4 (`Assoc [ "hooks", `List [] ]))
    (function
      | Client.Protocol_error { stage = "hooks/list"; _ } -> ()
      | error -> fail (Client.error_to_string error));
  stopped_before_the_thread
    ~name:"a request Codex does not know"
    {|{"id":4,"error":{"code":-32601,"message":"Method not found"}}|}
    (function
      | Client.Rpc_error { method_ = "hooks/list"; code = Some (-32601); _ } -> ()
      | error -> fail (Client.error_to_string error))
;;

let test_reading_stops_when_the_hook_is_not_listed_as_given () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture =
      fixture ~directory [ Read; Reply init_reply; Read; Read; Reply (reply 2 two_hook_listing) ]
    in
    match read_hook (config ~cli_path:fixture.cli_path ~home) with
    | Error (Client.Pre_tool_hook_not_in_force found) ->
      check refusal "a second hook" Client.Several_hooks_listed found
    | Error error -> fail (Client.error_to_string error)
    | Ok _ -> fail "a hook listed with another was read")
;;

let refused_as name expected result =
  match result with
  | Error (Client.Invalid_config detail) -> check string name expected detail
  | Error error -> fail (name ^ ": " ^ Client.error_to_string error)
  | Ok _ -> fail (name ^ ": admitted")
;;

(* A hook given to a home that turns hooks off would never be asked, so the
   client does not start. *)
let test_hook_needs_a_home_prepared_to_ask_first () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Verification in
    let fixture = fixture ~directory [] in
    let config = config ~cli_path:fixture.cli_path ~home in
    let expected = "a pre-tool hook needs a private home prepared to ask first" in
    refused_as "reading the hook" expected (read_hook config);
    refused_as "a turn" expected (run_turn { config with pre_tool_hook = Some trusted_hook });
    check (list string) "the client was not started" [] (fixture.argv ()))
;;

let hook_completed ?(thread = "thread-1") ?(event = "preToolUse") status =
  Yojson.Safe.to_string
    (`Assoc
       [ "method", `String "hook/completed"
       ; ( "params"
         , `Assoc
             [ "threadId", `String thread
             ; "turnId", `String "turn-1"
             ; "run", `Assoc [ "eventName", `String event; "status", `String status ]
             ] )
       ])
;;

(* A turn reports how each run of this thread's pre-tool hook ended, and
   nothing for a run of another thread or event or for a frame it cannot
   read. The probe server goes in as an override of its own. *)
let test_hook_runs_and_the_probe_server () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture =
      fixture
        ~directory
        (turn_steps (reply 4 trusted_listing)
         @ [ Read
           ; Reply thread_reply
           ; Read
           ; Reply (reply 5 (`Assoc [ "turn", `Assoc [ "id", `String "turn-1" ] ]))
           ; Reply (hook_completed "blocked")
           ; Reply (hook_completed "completed")
           ; Reply (hook_completed "odd")
           ; Reply (hook_completed ~thread:"thread-2" "blocked")
           ; Reply (hook_completed ~event:"sessionStart" "completed")
           ; Reply {|{"method":"hook/completed","params":{"threadId":"thread-1"}}|}
           ; Reply item_completed
           ; Reply turn_completed
           ])
    in
    let config =
      { (config ~cli_path:fixture.cli_path ~home) with pre_tool_hook = Some trusted_hook }
    in
    let probe : Client.probe_mcp_server =
      { probe_command = {|/opt/probe "x"|}; probe_args = [ "--log"; "/tmp/a b" ] }
    in
    let runs = ref [] in
    (match
       run_turn
         ~on_stream_event:(function
           | Client.Pre_tool_hook_run_finished run_end -> runs := run_end :: !runs
           | _ -> ())
         ~probe_mcp_server:probe
         config
     with
     | Ok _ -> ()
     | Error error -> fail (Client.error_to_string error));
    check bool "each run of this thread's pre-tool hook, in order" true
      (List.rev !runs
       = [ Client.Hook_run_blocked
         ; Client.Hook_run_completed
         ; Client.Hook_run_end_unrecognized "odd"
         ]);
    check bool "the probe server is given under the client's name for it" true
      (List.mem
         {|mcp_servers.masc_probe={command="/opt/probe \"x\"",args=["--log","/tmp/a b"]}|}
         (fixture.argv ()));
    refused_as "a probe server without a hook"
      "a probe MCP server is attached only under a pre-tool hook"
      (run_turn ~probe_mcp_server:probe { config with pre_tool_hook = None }))
;;

let admission ?(thread = Client.Ephemeral) config =
  Eio_main.run (fun env ->
    Client.validate_turn
      ~thread
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
      config
      ~prompt:"fixture"
      ~images:[])
;;

let test_hook_admission () =
  let asks_first =
    { (config ~cli_path:"codex" ~home:"/tmp/masc-asks-first-home") with
      pre_tool_hook = Some trusted_hook
    }
  in
  (match admission asks_first with
   | Ok () -> ()
   | Error error -> fail (Client.error_to_string error));
  refused_as "the account's own home" "a pre-tool hook needs a private home"
    (admission { asks_first with isolated_home = None });
  List.iter
    (fun native ->
       refused_as "a posture with built-in tools"
         "a pre-tool hook belongs to the native none posture"
         (admission { asks_first with native }))
    [ Runtime_native_tools.Native_read; Runtime_native_tools.Native_full ];
  refused_as "a thread that is kept" "a client that asks first runs on an ephemeral thread"
    (admission ~thread:(Client.Persistent Client.Start) asks_first)
;;

let test_hook_definition_is_checked_before_it_is_read () =
  with_directory (fun directory ->
    let home = home_of ~directory Home.Asks_first in
    let fixture = fixture ~directory [] in
    let config = config ~cli_path:fixture.cli_path ~home in
    refused_as "an empty command" "pre-tool hook command must not be empty"
      (read_hook ~hook:{ hook with hook_command = "  " } config);
    refused_as "no time limit" "pre-tool hook timeout must be positive"
      (read_hook ~hook:{ hook with hook_timeout_s = 0 } config);
    check (list string) "the client was not started" [] (fixture.argv ()))
;;

let () =
  run
    "runtime_codex_pre_tool_hook"
    [ ( "home"
      , [ test_case "an asks-first home leaves hooks on" `Quick test_asks_first_home_leaves_hooks_on
        ; test_case "a verification home turns hooks off too" `Quick
            test_verification_home_turns_hooks_off_too
        ; test_case "a home's purpose is read back" `Quick test_home_purpose_is_read_back
        ; test_case "a home links to the account home's login" `Quick
            test_home_links_to_the_account_login
        ; test_case "a home made without a login holds no link" `Quick
            test_home_without_a_login_has_no_link
        ] )
    ; ( "listing"
      , [ test_case "a listing is decoded" `Quick test_listing_is_decoded
        ; test_case "unknown names are carried" `Quick test_unknown_names_are_carried
        ; test_case "a malformed listing is a protocol error" `Quick
            test_malformed_listing_is_a_protocol_error
        ; test_case "trust is read from a listing" `Quick test_trust_is_read_from_a_listing
        ; test_case "the hook in force" `Quick test_in_force
        ] )
    ; ( "client"
      , [ test_case "the hook is read from Codex" `Quick test_hook_is_read_from_codex
        ; test_case "a turn starts when the hook is in force" `Quick
            test_turn_starts_when_the_hook_is_in_force
        ; test_case "a turn stops when the hook is not in force" `Quick
            test_turn_stops_when_the_hook_is_not_in_force
        ; test_case "a turn stops when the listing cannot be had" `Quick
            test_turn_stops_when_the_listing_cannot_be_had
        ; test_case "reading stops when the hook is not listed as given" `Quick
            test_reading_stops_when_the_hook_is_not_listed_as_given
        ; test_case "hook runs are reported and the probe server is given" `Quick
            test_hook_runs_and_the_probe_server
        ; test_case "a hook needs a home prepared to ask first" `Quick
            test_hook_needs_a_home_prepared_to_ask_first
        ; test_case "where a hook is admitted" `Quick test_hook_admission
        ; test_case "a hook's definition is checked before it is read" `Quick
            test_hook_definition_is_checked_before_it_is_read
        ] )
    ]
;;
