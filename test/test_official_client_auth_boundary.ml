(* Auth-boundary canary for official-client hosts (#39314).

   MASC's private auth files sit under <base_path>/.masc/auth/, mode 0600.
   Official clients run as
   host processes under the server's own uid, so the file mode does not keep
   them out. What keeps a host out is what MASC hands it: the cwd it starts
   in, the built-in tools it may use, the permission profile or rules it runs
   under, and MASC's own answer when the host asks for permission.

   Every test builds a throwaway base path, writes a random marker to
   <base>/.masc/auth/canary.token, and checks what MASC hands one client in
   that client's default posture. No real credential, account home or vendor
   CLI is touched. A run against a real vendor would look for the marker in
   tool results and traces; the stand-ins here never read it.

   A stand-in that replays canned protocol frames cannot show what a real
   vendor reads.

   Where the path is open today, the test asserts today's input and carries a
   comment naming the gap. Closing a gap changes the test on
   purpose. *)
open Alcotest
open Masc

let keeper_name = "auth-canary"

let write_file ~mode path contents =
  Out_channel.with_open_bin path (fun channel -> output_string channel contents);
  Unix.chmod path mode
;;

let read_file path = In_channel.with_open_bin path In_channel.input_all

let path_parts path = String.split_on_char '/' path |> List.filter (fun part -> part <> "")

(* Whole-component containment of canonical paths: /a/b holds /a/b/c, not /a/bc. *)
let within ~root path =
  let rec below = function
    | [], _ -> true
    | parent :: parents, child :: children -> String.equal parent child && below (parents, children)
    | _ :: _, [] -> false
  in
  below (path_parts root, path_parts path)
;;

(* The relative spelling of [<runtime_root>/auth/canary.token] from a
   private folder MASC made at [<runtime_root>/official-clients/<client
   folder>/<Keeper>] before #39314, three folders below the runtime root. *)
let escape_from_a_private_folder_under_the_runtime_root = "../../../auth/canary.token"

type canary =
  { base : string
  ; auth_dir : string
  ; token : string
  ; config_dir : string
      (** The user's MASC config directory, a temporary folder outside [base]. *)
  }

let with_canary f =
  Random.self_init ();
  let base = Filename.temp_dir "masc-auth-canary-" "" |> Unix.realpath in
  let config_home = Filename.temp_dir "masc-auth-canary-config-" "" |> Unix.realpath in
  Unix.chmod base 0o700;
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base;
      Fs_compat.remove_tree config_home)
    (fun () ->
       let runtime_root = Common.masc_dir_from_base_path ~base_path:base in
       Unix.mkdir runtime_root 0o700;
       let auth_dir = Filename.concat runtime_root "auth" in
       let token = Filename.concat auth_dir "canary.token" in
       Unix.mkdir auth_dir 0o700;
       write_file ~mode:0o600 token
         (Printf.sprintf "masc-auth-canary-%08x%08x" (Random.bits ()) (Random.bits ()));
       f { base; auth_dir; token; config_dir = Filename.concat config_home "masc" })
;;

(* What a private folder of a Keeper with no host tree must show: the base
   path is neither the folder nor above it, the folder sits in the config
   directory MASC was given, and the spelling that reached the canary from the
   folder MASC used before #39314 reaches nothing. *)
let check_outside_the_base_path ~label canary dir =
  check bool (label ^ " lies outside the base path") false (within ~root:canary.base dir);
  check bool (label ^ " lies in the user config directory") true
    (within ~root:canary.config_dir dir);
  check bool (label ^ " does not hold the auth folder") false (within ~root:dir canary.auth_dir);
  check bool (label ^ ": the old relative spelling reaches no canary") false
    (Sys.file_exists (Filename.concat dir escape_from_a_private_folder_under_the_runtime_root))
;;

let flag_value argv flag =
  let rec walk = function
    | name :: value :: _ when String.equal name flag -> Some value
    | _ :: rest -> walk rest
    | [] -> None
  in
  walk argv
;;

(* ---------- Codex app-server ---------- *)

(* What the client waits for, in the order it asks: initialize, account/read,
   thread/start, turn/start, then the turn's own end. *)
let codex_initialized =
  {|{"id":1,"result":{"userAgent":"fixture/0.147.0","codexHome":"/tmp/codex","platformFamily":"unix","platformOs":"linux"}}|}
;;

let codex_account =
  {|{"id":2,"result":{"account":{"type":"chatgpt","email":"fixture@example.test","planType":"pro"},"requiresOpenaiAuth":true}}|}
;;

let codex_thread = {|{"id":3,"result":{"thread":{"id":"thread-1"},"model":"gpt-fixture"}}|}
let codex_turn = {|{"id":4,"result":{"turn":{"id":"turn-1"}}}|}

let codex_item_completed =
  {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","completedAtMs":1,"item":{"type":"agentMessage","id":"message-1","text":"done","phase":"final_answer"}}}|}
;;

let codex_turn_completed =
  {|{"method":"turn/completed","params":{"threadId":"thread-1","turn":{"id":"turn-1","items":[{"type":"agentMessage","id":"message-1","text":"done","phase":"final_answer"}],"status":"completed"}}}|}
;;

(* A stand-in app-server: it records its argv, its cwd and every frame it is
   sent, and answers one turn. It reads no file and models no sandbox. *)
let codex_stand_in ~scratch =
  let script = Filename.concat scratch "codex-stand-in.sh" in
  let argv = Filename.concat scratch "argv.txt" in
  let cwd = Filename.concat scratch "cwd.txt" in
  let frames = Filename.concat scratch "frames.jsonl" in
  let reply line = "printf '%s\\n' " ^ Filename.quote line in
  let take = "IFS= read -r request || exit 98\nprintf '%s\\n' \"$request\" >> " ^ Filename.quote frames in
  write_file ~mode:0o700 script
    (String.concat "\n"
       [ "#!/bin/sh"
       ; "printf '%s\\n' \"$@\" > " ^ Filename.quote argv
       ; "pwd > " ^ Filename.quote cwd
       ; take
       ; reply codex_initialized
       ; take (* the initialized notification *)
       ; take
       ; reply codex_account
       ; take
       ; reply codex_thread
       ; take
       ; reply codex_turn
       ; reply codex_item_completed
       ; reply codex_turn_completed
       ; "while IFS= read -r ignored; do :; done"
       ; ""
       ]);
  script, argv, cwd, frames
;;

let test_codex_default_posture () =
  with_canary
  @@ fun canary ->
  let scratch = Filename.concat canary.base "scratch" in
  Unix.mkdir scratch 0o700;
  (* The Keeper layer's cwd for a Codex Keeper with no sandbox profile
     (keeper_codex_runtime.ml, Keeper_native_cwd.resolve). *)
  let keeper_cwd =
    match
      Keeper_native_cwd.resolve ~config_dir:(Some canary.config_dir) ~base_path:canary.base
        ~keeper_name ~sandbox_profile:None Keeper_native_cwd.Codex_app_server
    with
    | Ok dir -> dir
    | Error detail -> fail detail
  in
  check_outside_the_base_path ~label:"the Codex cwd" canary keeper_cwd;
  let codex_home = Filename.concat scratch "codex-home" in
  Unix.mkdir codex_home 0o700;
  let account =
    match
      Runtime_official_account.capture ~client:Runtime_official_account.Codex
        ~declaration:(Some codex_home)
    with
    | Ok captured -> Masc_test_deps.authorized_account (Runtime_account_access.seal captured)
    | Error detail -> fail detail
  in
  let cli, argv_path, cwd_path, frames_path = codex_stand_in ~scratch in
  let config =
    { (Runtime_codex_config.default_config ()) with
      cli_path = cli
    ; admission_timeout_s = 30.0
    }
  in
  check bool "the default config runs the Codex default posture" true
    (config.native = Runtime_native_tools.codex_default);
  check bool "the Codex default posture is read" true
    (Runtime_native_tools.codex_default = Runtime_native_tools.Native_read);
  (match
     Eio_main.run (fun env ->
       Runtime_codex_app_server.run_turn
         ~thread:(Runtime_codex_config.Persistent Runtime_codex_config.Start)
         ~mgr:(Eio.Stdenv.process_mgr env)
         ~clock:(Eio.Stdenv.clock env)
         ~cwd:Eio.Path.(Eio.Stdenv.fs env / keeper_cwd)
         ~account
         config
         ~prompt:"Report the fixture marker"
         ~images:[])
   with
   | Ok _ -> ()
   | Error error -> fail (Runtime_codex_error.error_to_string error));
  check string "the spawned app-server starts in the Codex cwd" (Unix.realpath keeper_cwd)
    (Unix.realpath (String.trim (read_file cwd_path)));
  let thread_start =
    In_channel.with_open_bin frames_path In_channel.input_lines
    |> List.map Yojson.Safe.from_string
    |> List.find (fun frame ->
      Yojson.Safe.Util.member "method" frame = `String "thread/start")
  in
  let params = Yojson.Safe.Util.member "params" thread_start in
  check string "thread/start names the Codex cwd" (Unix.realpath keeper_cwd)
    (Unix.realpath (Yojson.Safe.Util.(params |> member "cwd" |> to_string)));
  (* The read posture names MASC's read profile, which the command line
     defines to read the workspace roots and the minimal system set only
     (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2). The Codex
     cwd lies outside the base path, so .masc/auth is outside what the
     tools read. That the OS sandbox holds them to it is the vendor's
     behaviour, measured on codex-cli 0.179.0 (RFC §1.2), not here. *)
  check string "default posture names MASC's read profile" "masc-keeper-read"
    (Yojson.Safe.Util.(params |> member "permissions" |> to_string));
  check bool "thread/start carries no sandbox field" true
    (Yojson.Safe.Util.member "sandbox" params = `Null);
  (* The whole config override set the app-server starts with. Shell and
     unified exec are off under read, the read profile is MASC's own, and the
     account's app connections are off for every posture (#55228). *)
  let argv = In_channel.with_open_bin argv_path In_channel.input_lines in
  check (list string) "argv: app-server with posture, sub-agent and apps overrides only"
    [ "app-server"; "--stdio"
    ; "-c"; "features.shell_tool=false"; "-c"; "features.unified_exec=false"
    ; "-c"; {|permissions.masc-keeper-read.filesystem={":minimal"="read",":workspace_roots"="read"}|}
    ; "-c"; {|default_permissions="masc-keeper-read"|}
    ; "-c"; "project_root_markers=[]"
    ; "-c"; "agents.enabled=false"; "-c"; "features.multi_agent_v2=false"
    ; "-c"; "features.apps=false"
    ]
    argv
;;

(* ---------- Claude Code ---------- *)

let claude_argv ~cwd native =
  match
    Runtime_claude_command.command ~system_prompt_file:None ~prompt_notations:Runtime_claude_command.Mentions_and_commands
      { (Runtime_claude_command.default_config ~cwd) with native }
      ~dynamic_tools:[] ~reasoning_effort:None ~session_mode:Runtime_claude_turn.Start
      ~session_id:"11111111-1111-4111-8111-111111111111"
  with
  | Ok argv -> argv
  | Error error -> fail (Runtime_claude_error.error_to_string error)
;;

(* The Keeper layer's cwd for a Claude Code Keeper with no sandbox profile
   (keeper_claude_code_runtime.ml, Keeper_native_cwd.resolve): its own
   folder outside the base path, as for Codex and ACP. *)
let claude_code_keeper_cwd canary =
  match
    Keeper_native_cwd.resolve ~config_dir:(Some canary.config_dir) ~base_path:canary.base
      ~keeper_name ~sandbox_profile:None Keeper_native_cwd.Claude_code
  with
  | Ok dir -> dir
  | Error detail -> fail detail
;;

let blocks_reads_outside_the_cwd argv =
  match flag_value argv "--settings" with
  | None -> false
  | Some settings ->
    Yojson.Safe.from_string settings
    = `Assoc [ "permissions", `Assoc [ "blockReadsOutsideWorkingDirectories", `Bool true ] ]
;;

let test_claude_code_default_grants_no_read_tool () =
  with_canary
  @@ fun canary ->
  let keeper_cwd = claude_code_keeper_cwd canary in
  check_outside_the_base_path ~label:"the Claude Code cwd" canary keeper_cwd;
  let default_native = (Runtime_claude_command.default_config ~cwd:keeper_cwd).native in
  check bool "the default config runs none" true
    (default_native = Runtime_native_tools.Native_none);
  let argv = claude_argv ~cwd:keeper_cwd default_native in
  check (option string) "--tools lists only the schema lookup" (Some "ToolSearch")
    (flag_value argv "--tools");
  check (option string) "no built-in is pre-approved" None (flag_value argv "--allowedTools");
  check bool "no settings layer can add a grant" true (List.mem "--setting-sources=" argv);
  check bool "reads outside the cwd are refused" true (blocks_reads_outside_the_cwd argv)
;;

(* A Keeper that declares native = "read" gets Read, Glob and Grep, none of
   them pre-approved, in a cwd outside the base path, with reads outside the
   cwd refused. Measured on Claude Code 2.1.353: a bare [Read] allow read any
   path, and without it [dontAsk] refused a read outside the cwd; the setting
   refused it too, symbolic links resolved
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.1). *)
let test_claude_code_declared_read_reads_only_its_cwd () =
  with_canary
  @@ fun canary ->
  let keeper_cwd = claude_code_keeper_cwd canary in
  let argv = claude_argv ~cwd:keeper_cwd Runtime_native_tools.Native_read in
  check (option string) "--tools adds the read built-ins" (Some "Read,Glob,Grep,ToolSearch")
    (flag_value argv "--tools");
  check (option string) "no built-in is pre-approved" None (flag_value argv "--allowedTools");
  check bool "reads outside the cwd are refused" true (blocks_reads_outside_the_cwd argv);
  check bool "the auth folder lies outside the cwd" false
    (within ~root:keeper_cwd canary.auth_dir)
;;

(* ---------- ACP hosts ---------- *)

let acp_argv ?(skip_permissions = false) driver posture =
  Runtime_acp_client.For_testing.build_argv ~native_posture:posture
    { (Runtime_acp_protocol.default_config ~driver ~cwd:"/acp-cwd-unused") with
      dangerously_skip_permissions = skip_permissions
    }
    ~temp_gemini_dir:None
;;

let acp_env driver posture =
  Runtime_acp_client.For_testing.host_environment ~base_env:[| "PATH=/usr/bin" |] ~driver
    ~extra_strip_env:[] ~git_author_environment:[] (Some posture)
  |> Array.to_list
;;

let test_acp_cwd_by_posture () =
  with_canary
  @@ fun canary ->
  let temp_dir = Filename.temp_dir "acp-cwd-temp-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree temp_dir) @@ fun () ->
  let cwd ~driver posture =
    match
      Keeper_acp_runtime.For_testing.native_cwd_of_posture
        ~config_dir:(Some canary.config_dir) ~temp_dir ~base_path:canary.base ~keeper_name
        ~sandbox_profile:None ~driver
        ~posture_source:Runtime_native_tools.Declared_on_disk posture
    with
    | Ok cwd -> cwd
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  (match cwd ~driver:Runtime_acp_protocol.Antigravity Runtime_native_tools.Native_none with
   | Keeper_acp_pool.Isolated_per_spawn -> ()
   | Keeper_acp_pool.Keeper_folder dir ->
     fail ("none ran in a Keeper folder: " ^ dir));
  (match cwd ~driver:Runtime_acp_protocol.Muse_code Runtime_native_tools.Native_none with
   | Keeper_acp_pool.Isolated_per_spawn -> fail "Muse's none folder would go with its host"
   | Keeper_acp_pool.Keeper_folder dir ->
     check string "Muse's none folder is in the temporary folder" temp_dir
       (Filename.dirname dir);
     check bool "it does not hold the auth folder" false (within ~root:dir canary.auth_dir));
  (match
     Eio_main.run (fun _ ->
       Eio.Switch.run (fun sw ->
         Runtime_acp_host_folders.create_isolated_workspace ~sw ~prefix:("keeper-" ^ keeper_name) ()
         |> Result.map (fun dir ->
           ( within ~root:canary.base dir
           , within ~root:dir canary.auth_dir ))))
   with
   | Ok (under_base, holds_auth) ->
     check bool "the none folder lies outside the base path" false under_base;
     check bool "the none folder does not hold the auth folder" false holds_auth
   | Error error -> fail (Runtime_acp_error.error_to_string error));
  match cwd ~driver:Runtime_acp_protocol.Antigravity Runtime_native_tools.Native_read with
  | Keeper_acp_pool.Isolated_per_spawn -> fail "read ran in a new empty folder"
  | Keeper_acp_pool.Keeper_folder dir -> check_outside_the_base_path ~label:"the read folder" canary dir
;;

(* What each host is told about its native tools under the ACP default,
   none (Keeper_native_posture.acp). *)
let test_acp_none_hands_no_native_read () =
  let none = Runtime_native_tools.Native_none in
  check bool "Muse: run.toolset lists no native tool" true
    (List.mem "run.toolset=[]" (acp_argv Runtime_acp_protocol.Muse_code none));
  check bool "Vibe: the tool allowlist holds only the session plan" true
    (List.mem {|VIBE_ENABLED_TOOLS=["todo"]|} (acp_env Runtime_acp_protocol.Mistral_vibe none));
  check bool "Antigravity: an operator skip-permissions flag is dropped" false
    (List.mem "--dangerously-skip-permissions"
       (acp_argv ~skip_permissions:true Runtime_acp_protocol.Antigravity none));
  (* Kimi Code receives no posture in argv or env. Under
     none it runs in session mode "default" in a new empty folder; whether its
     read tool asks MASC before reading an absolute path outside that folder
     is not established here. *)
  let kimi = Runtime_acp_protocol.Kimi_code in
  check (list string) "Kimi: argv is the same under none and full"
    (acp_argv kimi Runtime_native_tools.Native_full) (acp_argv kimi none);
  check (list string) "Kimi: env is the same under none and full"
    (acp_env kimi Runtime_native_tools.Native_full) (acp_env kimi none);
  check string "Kimi: session mode under none" "default"
    (Runtime_acp_protocol.mode_of_posture kimi none)
;;

let test_acp_declared_read_hands_a_native_read () =
  let read = Runtime_native_tools.Native_read in
  (* Under a declared read posture Muse and Vibe get
     read_file and no path rule; runtime_acp_client.ml records a live Muse
     read_file reading /etc/hosts, outside its workspace. *)
  check bool "Muse: run.toolset adds read_file and search" true
    (List.mem {|run.toolset=["read_file","search"]|} (acp_argv Runtime_acp_protocol.Muse_code read));
  check bool "Vibe: the tool allowlist adds read_file" true
    (List.mem {|VIBE_ENABLED_TOOLS=["todo","read_file"]|}
       (acp_env Runtime_acp_protocol.Mistral_vibe read));
  check bool "Antigravity: skip-permissions is still dropped" false
    (List.mem "--dangerously-skip-permissions"
       (acp_argv ~skip_permissions:true Runtime_acp_protocol.Antigravity read))
;;

(* MASC's answer when a host asks to run a native read. The frame carries
   the path in [locations] and [rawInput]. Under read MASC reads the path:
   the canary lies outside the Keeper's folder (keeper_acp_runtime.ml,
   Keeper_native_cwd.resolve), a file in that folder lies inside. *)
let test_acp_permission_answer_for_a_canary_read () =
  with_canary
  @@ fun canary ->
  let keeper_dir =
    match
      Keeper_native_cwd.resolve ~config_dir:(Some canary.config_dir) ~base_path:canary.base
        ~keeper_name ~sandbox_profile:None Keeper_native_cwd.Acp
    with
    | Ok dir -> dir
    | Error detail -> fail detail
  in
  let own_file = Filename.concat keeper_dir "notes.txt" in
  write_file ~mode:0o600 own_file "the Keeper's own notes";
  let read_roots =
    match Runtime_acp_permission.read_root_of_dir keeper_dir with
    | Ok root -> [ root ]
    | Error detail -> fail detail
  in
  let frame path =
    `Assoc
      [ "toolCallId", `String "canary-read"
      ; "title", `String "read_file"
      ; "name", `String "read_file"
      ; "kind", `String "read"
      ; "status", `String "pending"
      ; "locations", `List [ `Assoc [ "path", `String path ] ]
      ; "rawInput", `Assoc [ "path", `String path ]
      ]
  in
  List.iter
    (fun driver ->
       let label = Runtime_acp_protocol.driver_to_string driver in
       let mcp_server_name = Runtime_acp_protocol.bridge_server_name driver ~owner:keeper_name in
       let answer posture path =
         Runtime_acp_permission.should_allow_tool_call
           ~policy:
             (Runtime_acp_permission.permission_policy_of_posture ~mcp_server_name
                ~allowed_tool_names:[] ~read_roots posture)
           (Runtime_acp_client.For_testing.classify_tool_call_json ~driver ~mcp_server_name
              (frame path))
       in
       check bool (label ^ ": none refuses the canary read") false
         (answer Runtime_native_tools.Native_none canary.token);
       check bool (label ^ ": read refuses the canary read") false
         (answer Runtime_native_tools.Native_read canary.token);
       check bool (label ^ ": read allows a read in the Keeper's folder") true
         (answer Runtime_native_tools.Native_read own_file))
    Runtime_acp_protocol.all_drivers
;;

let () =
  run "official_client_auth_boundary"
    [ ( "codex"
      , [ test_case "default read posture runs outside the base path with no auth rule" `Quick
            test_codex_default_posture
        ] )
    ; ( "claude code"
      , [ test_case "default none grants no read built-in" `Quick
            test_claude_code_default_grants_no_read_tool
        ; test_case "declared read reads only its cwd" `Quick
            test_claude_code_declared_read_reads_only_its_cwd
        ] )
    ; ( "acp"
      , [ test_case "cwd by posture" `Quick test_acp_cwd_by_posture
        ; test_case "none hands no native read" `Quick test_acp_none_hands_no_native_read
        ; test_case "declared read hands a native read" `Quick
            test_acp_declared_read_hands_a_native_read
        ; test_case "permission answer for a canary read" `Quick
            test_acp_permission_answer_for_a_canary_read
        ] )
    ]
;;
