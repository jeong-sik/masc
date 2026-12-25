open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let acp_execution_of_driver driver =
  let config : Runtime_execution.acp_client =
    { driver
    ; cli_path = "cli"
    ; args = []
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_driver.keep_cli_default
    ; effort = None
    ; mode = None
    ; contributor_mode = Runtime_acp_driver.default_contributor_mode
    ; oauth_source = None
    }
  in
  Runtime_execution.Acp config
;;

(* base_path is the operator's checkout, so an ACP host at read or full runs
   in the Keeper's private folder, the rule Codex follows (#39444). The folder
   lies in the user's config directory, outside the base path, so walking up
   from it never enters [<base_path>/.masc/auth] (#39314). At none the host
   gets a new empty folder each time it spawns, except the one a Keeper's own
   turns run on Muse Code, which resumes no session whose first folder is
   gone. That one is in the temporary folder, so no repository the operator
   keeps their home or config directory in is above it. *)
let test_acp_read_and_full_run_in_the_keepers_private_folder () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let host_cwd =
    testable
      (fun fmt -> function
         | Keeper_acp_pool.Isolated_per_spawn -> Format.pp_print_string fmt "Isolated_per_spawn"
         | Keeper_acp_pool.Keeper_folder dir -> Format.fprintf fmt "Keeper_folder %S" dir)
      ( = )
  in
  let base_path = Filename.temp_dir "acp-native-cwd-" "" in
  let config_home = Filename.temp_dir "acp-native-cwd-config-" "" |> Unix.realpath in
  let config_dir = Filename.concat config_home "masc" in
  let temp_dir = Filename.temp_dir "acp-native-cwd-temp-" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> List.iter Fs_compat.remove_tree [ base_path; config_home; temp_dir ])
    (fun () ->
    let keeper_name = "keeper-a" in
    let resolve ~driver ~posture_source posture =
      Acp.native_cwd_of_posture ~config_dir:(Some config_dir) ~temp_dir ~base_path
        ~keeper_name ~sandbox_profile:None ~driver ~posture_source posture
    in
    let cwd ~driver ~posture_source posture =
      match resolve ~driver ~posture_source posture with
      | Ok cwd -> cwd
      | Error err -> fail (Agent_core.Error.to_string err)
    in
    let sha256 text = Agent_core_sha256.hex text in
    let canonical_base = Unix.realpath base_path in
    let private_folder =
      List.fold_left Filename.concat config_dir
        [ "official-clients"; sha256 canonical_base; "acp-workspaces"; sha256 keeper_name ]
    in
    let muse_none_folder =
      Filename.concat temp_dir
        (String.concat "-"
           [ "masc-muse-workspace"; sha256 canonical_base; sha256 keeper_name ])
    in
    let is_private dir =
      check int "the folder is the current user's alone" 0o700
        ((Unix.lstat dir).Unix.st_perm land 0o777)
    in
    List.iter
      (fun driver ->
         let check_cwd label ~posture_source expected posture =
           check host_cwd
             (Runtime_acp_driver.driver_to_string driver ^ ": " ^ label)
             expected (cwd ~driver ~posture_source posture)
         in
         let declared = Runtime_native_tools.Declared_on_disk in
         check_cwd "read runs in the Keeper's private folder" ~posture_source:declared
           (Keeper_acp_pool.Keeper_folder private_folder) Runtime_native_tools.Native_read;
         check_cwd "full runs in the same folder" ~posture_source:declared
           (Keeper_acp_pool.Keeper_folder private_folder) Runtime_native_tools.Native_full;
         check_cwd "a none a program requires spawns in a new empty folder each time"
           ~posture_source:(Runtime_native_tools.Program_defined Native_none)
           Keeper_acp_pool.Isolated_per_spawn Runtime_native_tools.Native_none;
         match driver with
         | Runtime_acp_driver.Muse_code ->
           check_cwd "a Keeper's own none has the same folder at every start"
             ~posture_source:declared
             (Keeper_acp_pool.Keeper_folder muse_none_folder) Runtime_native_tools.Native_none
         | Runtime_acp_driver.Antigravity
         | Runtime_acp_driver.Kimi_code
         | Runtime_acp_driver.Mistral_vibe
         | Runtime_acp_driver.Grok_build ->
           check_cwd "a Keeper's own none spawns in a new empty folder each time"
             ~posture_source:declared
             Keeper_acp_pool.Isolated_per_spawn Runtime_native_tools.Native_none)
      Runtime_acp_driver.all_drivers;
    is_private private_folder;
    is_private muse_none_folder;
    let muse_none () =
      resolve ~driver:Runtime_acp_driver.Muse_code
        ~posture_source:Runtime_native_tools.Declared_on_disk Runtime_native_tools.Native_none
    in
    Unix.rmdir muse_none_folder;
    check bool "a folder the system cleaned away is made again" true
      (Result.is_ok (muse_none ()) && Sys.is_directory muse_none_folder);
    Unix.rmdir muse_none_folder;
    Unix.symlink private_folder muse_none_folder;
    (match muse_none () with
     | Ok _ -> fail "a link put in its place was accepted"
     | Error err ->
       check bool "the refusal names the link put in its place" true
         (String_util.contains_substring (Agent_core.Error.to_string err) muse_none_folder));
    check bool "no folder was made under the base path" false
      (Sys.file_exists
         (List.fold_left Filename.concat base_path [ ".masc"; "official-clients" ])))
;;

let test_acp_native_admission_precedes_workspace () =
  let base_path = Filename.temp_dir "acp-native-cwd-no-keeper-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    List.iter (fun driver ->
      let client =
        match acp_execution_of_driver driver with
        | Runtime_execution.Acp config -> Keeper_native_posture.acp config
        | _ -> fail "the test runtime must be an ACP client"
      in
      let refused posture_source field =
        match Keeper_native_posture.resolve ~base_path ~keeper_name:"keeper-a"
                ~posture_source client with
        | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = actual; _ })) ->
          check string "refused before account or workspace access" field actual
        | Error err -> fail (Agent_core.Error.to_string err)
        | Ok _ -> fail "missing profile or unapproved program request was admitted"
      in
      refused Runtime_native_tools.Declared_on_disk "keeper.tools.native";
      refused (Runtime_native_tools.Program_defined Native_full) "required_native_posture")
      Runtime_acp_driver.all_drivers)
;;

(* The stream projection decides whether a call fences a same-turn retry by
   comparing the call's server with the name it is given: a call to the
   bridge's tool passes, and a tool of the same name from another server,
   such as the operator's [masc] entry, belongs to that server and fences.
   The Keeper gives it the name of the bridge it started; no test drives that
   wiring. *)
let test_muse_stream_projection_uses_bridge_server_name () =
  let bridge_name = bridge_name_of Runtime_acp_driver.Muse_code in
  let fenced = ref 0 in
  let on_acp_event, _, _, _, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr fenced)
      ~driver:Runtime_acp_driver.Muse_code
      ~mcp_server_name:bridge_name
      ~model:"muse-ember-1.0"
      ~session_id:"sess-muse-bridge-name"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let call ~tool_call_id ~server =
    on_acp_event
      (Runtime_acp_protocol.Tool_call_started
         { tool_call_id
         ; title = "mcp__" ^ server ^ "__masc_probe_ping"
         ; kind = Some Runtime_acp_protocol.Tool_other
         ; status = Runtime_acp_protocol.Tool_pending
         ; raw_input = None
         ; identity =
             Runtime_acp_protocol.Mcp_tool
               { server = Runtime_acp_protocol.Explicit_server server
               ; tool_name = "masc_probe_ping"
               }
         })
  in
  call ~tool_call_id:"tc-bridge" ~server:bridge_name;
  check int "a call to the bridge's tool does not fence" 0 !fenced;
  call ~tool_call_id:"tc-operator" ~server:"masc";
  check int "the same tool name from the operator's masc entry fences" 1 !fenced
;;

let test_muse_permission_grammar () =
  let allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ] in
  let mcp_server_name = bridge_name_of Runtime_acp_driver.Muse_code in
  let mcp_only =
    Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_permission.Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots = [] }
  in
  let classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Runtime_acp_driver.Muse_code
      ~mcp_server_name
  in
  (* Shape recorded from muse acp 1.4.25: an MCP call is title = name =
     mcp__<server>__<tool> with kind other; a native read is read_file with
     kind read. *)
  let frame ~title ~kind =
    `Assoc
      [ "toolCallId", `String "recorded-1"
      ; "title", `String title
      ; "name", `String title
      ; "kind", `String kind
      ; "status", `String "pending"
      ]
  in
  let allowed policy wire = Runtime_acp_permission.should_allow_tool_call ~policy (classify wire) in
  let bridge_tool tool = "mcp__" ^ mcp_server_name ^ "__" ^ tool in
  check bool "bridge tool allowed under mcp-only" true
    (allowed mcp_only (frame ~title:(bridge_tool "masc_probe_ping") ~kind:"other"));
  check bool "bridge tool allowed under read-and-mcp" true
    (allowed read_and_mcp (frame ~title:(bridge_tool "keeper_skill") ~kind:"other"));
  (* An entry for MASC's own server named masc has the same tool names but is
     not the Keeper's bridge; under one shared name the policy could not tell
     them apart. *)
  check bool "the operator's masc server is denied under mcp-only" false
    (allowed mcp_only (frame ~title:"mcp__masc__masc_probe_ping" ~kind:"other"));
  check bool "the operator's masc server is denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"mcp__masc__keeper_skill" ~kind:"other"));
  check bool "foreign MCP server denied" false
    (allowed read_and_mcp (frame ~title:"mcp__foreign-srv__masc_probe_ping" ~kind:"other"));
  check bool "native read denied under mcp-only" false
    (allowed mcp_only (frame ~title:"read_file" ~kind:"read"));
  check bool "a native read that names no path is refused under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"read_file" ~kind:"read"));
  check bool "native write denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"write_file" ~kind:"edit"));
  check bool "native shell denied under read-and-mcp" false
    (allowed read_and_mcp (frame ~title:"shell" ~kind:"execute"));
  List.iter
    (fun title ->
       check bool ("another driver's grammar " ^ title ^ " is rejected") false
         (Runtime_acp_permission.should_allow_permission
            ~driver:Runtime_acp_driver.Muse_code
            ~policy:mcp_only
            ~title
            ~kind:(Some Runtime_acp_protocol.Tool_other)))
    [ "mcp(" ^ mcp_server_name ^ "/keeper_skill)"
    ; "mcp_" ^ mcp_server_name ^ ".masc_probe_ping"
    ; "mcp_" ^ mcp_server_name ^ "_masc_probe_ping"
    ; mcp_server_name ^ "_masc_probe_ping"
    ]
;;

(* Calls MASC denied a Keeper on muse-spark-1.3 (system log, 2026-11-26 and
   27): tools of its own bridge, which the host kinded by what each tool
   does. The toolCallId, the tool in [name], the title and the kind are the
   logged ones; the log prints the permission frame merged with the call's
   tool_call frame. *)
let muse_logged_bridge_owner = "code-reviewer-brother"

let muse_logged_bridge_calls =
  [ "01a2168a-d9d3-7a92-a968-9ffb3772b086", "Read", "mcp__masc_b68ca01d__Read", "read"
  ; ( "01a21a65-c726-7800-94e4-ee3895452431"
    , "keeper_artifact_read"
    , "mcp__masc_b68ca01d__keeper_artifact_read"
    , "read" )
  ; ( "01a21bc9-e28a-7551-a710-f7bb719cda19"
    , "keeper_capability_search"
    , "mcp__masc_b68ca01d__keeper_capability_search board post get read comments"
    , "search" )
  ; ( "01a216d9-eb60-7ac1-a683-c0974845e7ce"
    , "masc_board_search"
    , "mcp__masc_b68ca01d__masc_board_search code-reviewer-brother"
    , "search" )
  ; ( "01a21b1a-7cb5-79c1-88f2-43c1c03162fa"
    , "Grep"
    , "mcp__masc_b68ca01d__Grep 55077"
    , "search" )
  ; "01a21a62-f714-73f1-93f6-7202c4e09968", "Write", "mcp__masc_b68ca01d__Write", "edit"
  ]
;;

let muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind =
  [ "toolCallId", `String tool_call_id
  ; "title", `String title
  ; "name", `String ("mcp__masc_b68ca01d__" ^ tool)
  ; "kind", `String kind
  ; "status", `String "pending"
  ]
;;

let test_muse_bridge_tool_keeps_its_server_under_any_kind () =
  let bridge =
    Runtime_acp_profile.bridge_server_name
      Runtime_acp_driver.Muse_code
      ~owner:muse_logged_bridge_owner
  in
  check string "the bridge name MASC gives the logged Keeper" "masc_b68ca01d" bridge;
  let allowed_tool_names = List.map (fun (_, tool, _, _) -> tool) muse_logged_bridge_calls in
  let mcp_only =
    Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name = bridge; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_permission.Allow_read_and_masc_mcp { mcp_server_name = bridge; allowed_tool_names; read_roots = [] }
  in
  let classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Runtime_acp_driver.Muse_code
      ~mcp_server_name:bridge
  in
  let allowed policy identity = Runtime_acp_permission.should_allow_tool_call ~policy identity in
  List.iter
    (fun (tool_call_id, tool, title, kind) ->
       let identity =
         classify (`Assoc (muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind))
       in
       (match identity with
        | Runtime_acp_protocol.Mcp_tool
            { server = Runtime_acp_protocol.Explicit_server server; tool_name } ->
          check string (tool ^ " is a call to the bridge") bridge server;
          check string (tool ^ " keeps its name") tool tool_name
        | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Implicit_mcp_kind; _ }
        | Runtime_acp_protocol.Managed_mcp_schema_read _
        | Runtime_acp_protocol.Host_session_tool _
        | Runtime_acp_protocol.Native_tool _ ->
          failf "%s with kind %s was not read as a call to the bridge" tool kind);
       check bool (tool ^ " with kind " ^ kind ^ " is allowed under mcp-only") true
         (allowed mcp_only identity))
    muse_logged_bridge_calls;
  let frame fields = classify (`Assoc (("toolCallId", `String "t-neg") :: fields)) in
  (* A title is display text. Without [name], one that reads like a bridge
     tool keeps the kind gate, so under kind read it stays a native read. *)
  let title_only =
    frame [ "title", `String "mcp__masc_b68ca01d__Read"; "kind", `String "read" ]
  in
  (match title_only with
   | Runtime_acp_protocol.Native_tool _ -> ()
   | Runtime_acp_protocol.Mcp_tool _
   | Runtime_acp_protocol.Managed_mcp_schema_read _
   | Runtime_acp_protocol.Host_session_tool _ ->
     fail "a title alone named a bridge tool under kind read");
  check bool "a title alone is denied under mcp-only" false (allowed mcp_only title_only);
  (* The operator's own MASC entry serves the same tools under another
     server. Read through [name], its Read is a foreign MCP call, not a
     native read the read posture would allow. *)
  let operator_read =
    frame
      [ "title", `String "mcp__masc__Read"
      ; "name", `String "mcp__masc__Read"
      ; "kind", `String "read"
      ]
  in
  check bool "the operator's masc Read is denied under read-and-mcp" false
    (allowed read_and_mcp operator_read);
  (* A native read names its path, inside the Keeper's folder: under the
     read posture a read that names no path is refused
     (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §2.2). *)
  let inside = Unix.realpath (Filename.temp_file "masc-acp-native-read-" ".txt") in
  Fun.protect ~finally:(fun () -> Sys.remove inside) (fun () ->
    let read_in_folder =
      match Runtime_acp_permission.read_root_of_dir (Filename.dirname inside) with
      | Ok root ->
        Runtime_acp_permission.Allow_read_and_masc_mcp
          { mcp_server_name = bridge; allowed_tool_names; read_roots = [ root ] }
      | Error detail -> fail detail
    in
    let native_read fields =
      frame ([ "title", `String "read_file"; "name", `String "read_file"; "kind", `String "read" ] @ fields)
    in
    check bool "a native read_file in its folder is still a native read" true
      (allowed read_in_folder (native_read [ "locations", `List [ `Assoc [ "path", `String inside ] ] ]));
    check bool "a native read_file that names no path is refused" false
      (allowed read_in_folder (native_read [])));
  check bool "a kind the client does not know keeps a bridge tool native" false
    (allowed mcp_only
       (frame
          [ "title", `String "mcp__masc_b68ca01d__Read"
          ; "name", `String "mcp__masc_b68ca01d__Read"
          ; "kind", `String "future_kind"
          ]))
;;

(* The keeper's stream projection gets the call as parsed from the host's
   tool_call frame. A call to the bridge opens no native block and fences
   nothing; the bridge itself opens its tool_use block when MASC runs it. *)
let test_muse_bridge_tool_call_frame_opens_no_native_block () =
  let bridge =
    Runtime_acp_profile.bridge_server_name
      Runtime_acp_driver.Muse_code
      ~owner:muse_logged_bridge_owner
  in
  let fenced = ref 0 in
  let on_acp_event, _, _, _, observed_tool_calls =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr fenced)
      ~driver:Runtime_acp_driver.Muse_code
      ~mcp_server_name:bridge
      ~model:"muse-spark-1.3"
      ~session_id:"sess-muse-logged"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:(List.map (fun (_, tool, _, _) -> tool) muse_logged_bridge_calls)
      ()
  in
  List.iter
    (fun (tool_call_id, tool, title, kind) ->
       let update =
         `Assoc
           (("sessionUpdate", `String "tool_call")
            :: muse_logged_tool_call_fields ~tool_call_id ~tool ~title ~kind)
       in
       match
         Runtime_acp_session_update.parse_session_update
           ~driver:Runtime_acp_driver.Muse_code
           (`Assoc [ "sessionId", `String "sess-muse-logged"; "update", update ])
       with
       | Some event -> on_acp_event event
       | None -> failf "the %s tool_call frame did not parse" tool)
    muse_logged_bridge_calls;
  check int "no bridge call fences a same-turn retry" 0 !fenced;
  let native_calls =
    Yojson.Safe.Util.(
      observed_tool_calls ()
      |> to_list
      |> List.filter_map (fun call ->
        match member "origin" call |> to_string_option with
        | Some "native" -> member "tool_name" call |> to_string_option
        | Some _ | None -> None))
  in
  check (list string) "no bridge call is recorded as a native tool" [] native_calls
;;

let test_build_argv_and_strict_permission_posture () =
  let tmp_skills = Filename.get_temp_dir_name () in
  let kimi_cfg =
    { (Runtime_acp_protocol.default_config ~driver:Kimi_code ~cwd:tmp_skills) with
      skills_dirs = [ tmp_skills ]
    }
  in
  let kimi_argv =
    Runtime_acp_host_command.build_argv kimi_cfg ~gemini_dir:None
  in
  check (list string) "kimi places --skills-dir before acp subcommand"
    [ "kimi"; "--skills-dir"; tmp_skills; "acp" ]
    kimi_argv;
  let agy_cfg =
    { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp_skills) with
      dangerously_skip_permissions = true
    }
  in
  let agy_argv =
    Runtime_acp_host_command.build_argv agy_cfg ~gemini_dir:(Some "/tmp/g")
  in
  check (list string) "agy places --gemini-dir and skip flag after acp"
    [ "agy"; "acp"; "--gemini-dir"; "/tmp/g"; "--dangerously-skip-permissions" ]
    agy_argv;
  let allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ] in
  let mcp_only =
    Runtime_acp_permission.Allow_masc_mcp_only
      { mcp_server_name = "masc"; allowed_tool_names }
  in
  let read_and_mcp =
    Runtime_acp_permission.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"; allowed_tool_names; read_roots = [] }
  in
  let allow = Runtime_acp_permission.should_allow_permission in
  (* Driver-scoped explicit-server positive MASC MCP identities *)
  List.iter
    (fun (driver, title, kind) ->
       check bool ("allows pinned MASC MCP tool " ^ title) true
         (allow ~driver ~policy:mcp_only ~title ~kind))
    [ Runtime_acp_driver.Kimi_code, "mcp__masc__keeper_skill", None
    ; Runtime_acp_driver.Kimi_code, "mcp__masc__masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Mistral_vibe, "mcp_masc.masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Mistral_vibe, "masc_masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Antigravity, "mcp_masc_masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ];
  (* Unqualified Tool_vendor_mcp fails closed without Single_pinned_server proof
     and succeeds ONLY when Single_pinned_server isolation is proven. *)
  List.iter
    (fun tool_name ->
       check bool ("unqualified Tool_vendor_mcp " ^ tool_name ^ " fails closed without isolation proof")
         false
         (allow ~driver:Antigravity ~policy:mcp_only ~title:tool_name ~kind:(Some Tool_vendor_mcp));
       let id =
         Runtime_acp_tool_call.classify_tool_call_json
           ~driver:Antigravity
           ~mcp_server_name:"masc"
           (`Assoc [ "title", `String tool_name; "kind", `String "mcp" ])
       in
       check bool ("unqualified Tool_vendor_mcp " ^ tool_name ^ " allowed under Single_pinned_server")
         true
         (Runtime_acp_permission.should_allow_tool_call
            ~server_isolation:(Runtime_acp_driver.Single_pinned_server "masc")
            ~policy:mcp_only
            id))
    [ "keeper_skill"; "masc_probe_ping" ];
  (* Dotted tool name under Antigravity Mcp_underscore_prefix must NOT be shadowed by Vibe Mcp_dot_prefix *)
  let dotted_policy =
    Runtime_acp_permission.Allow_masc_mcp_only
      { mcp_server_name = "masc"; allowed_tool_names = [ "v1.status" ] }
  in
  check bool "Antigravity mcp_masc_v1.status is not shadowed by Mcp_dot_prefix" true
    (allow ~driver:Antigravity ~policy:dotted_policy ~title:"mcp_masc_v1.status" ~kind:(Some Tool_other));
  (* URLs and non-Kimi syntaxes are NEVER misparsed as MCP tools under Kimi_code *)
  check bool "URL title is rejected under Kimi_code" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"https://example.com/api" ~kind:(Some Tool_other));
  (* Cross-driver MCP grammar isolation: foreign driver syntax MUST fail closed
     on all three live-verified drivers (agy acp 1.5.14, kimi acp 2.7.2,
     vibe-acp 3.1.0). *)
  List.iter
    (fun (driver, title, kind) ->
       check bool ("rejects cross-driver MCP syntax " ^ title) false
         (allow ~driver ~policy:mcp_only ~title ~kind))
    [ Runtime_acp_driver.Antigravity, "mcp_masc.masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Antigravity, "mcp__masc__keeper_skill", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Antigravity, "masc_masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Mistral_vibe, "mcp(masc/keeper_skill)", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Mistral_vibe, "mcp__masc__keeper_skill", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Kimi_code, "mcp(masc/keeper_skill)", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Kimi_code, "masc:masc_probe_ping", Some Runtime_acp_protocol.Tool_vendor_mcp
    ; Runtime_acp_driver.Kimi_code, "masc/keeper_skill", None
    ; Runtime_acp_driver.Kimi_code, "masc_probe_ping", Some Runtime_acp_protocol.Tool_vendor_mcp
    ; Runtime_acp_driver.Kimi_code, "mcp_masc.masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Kimi_code, "mcp_masc_masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ; Runtime_acp_driver.Kimi_code, "masc_masc_probe_ping", Some Runtime_acp_protocol.Tool_other
    ];
  (* Recorded kimi acp 2.7.2 wire frames: mcp__masc__masc_probe_ping (kind=other) allowed,
     foreign server mcp__foreign-srv__masc_probe_ping denied. *)
  let kimi_classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Kimi_code
      ~mcp_server_name:"masc"
  in
  let kimi_masc_tool_call =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_1"
      ; "title", `String "mcp__masc__masc_probe_ping"
      ; "kind", `String "other"
      ; "status", `String "pending"
      ]
  in
  let kimi_foreign_tool_call =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_0"
      ; "title", `String "mcp__foreign-srv__masc_probe_ping"
      ; "kind", `String "other"
      ; "status", `String "pending"
      ]
  in
  let kimi_perm_omitted_kind =
    `Assoc
      [ "toolCallId", `String "0:call_kimi_probe_1"
      ; "title", `String "mcp__masc__masc_probe_ping"
      ]
  in
  check bool "recorded kimi 2.7.2 mcp__masc__masc_probe_ping tool_call allowed" true
    (Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_masc_tool_call));
  check bool "recorded kimi 2.7.2 permission with omitted kind allowed" true
    (Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_perm_omitted_kind));
  check bool "recorded kimi 2.7.2 foreign server mcp__foreign-srv__masc_probe_ping denied" false
    (Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (kimi_classify kimi_foreign_tool_call));
  (* Negative security posture checks under Allow_masc_mcp_only *)
  check bool "denies foreign MCP server even when kind=Tool_vendor_mcp" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"github__delete_repo" ~kind:(Some Tool_vendor_mcp));
  check bool "denies native execute tool whose title starts with masc_" false
    (allow ~driver:Mistral_vibe ~policy:mcp_only ~title:"masc_rm_rf" ~kind:(Some Tool_execute));
  check bool "denies native execute tool even if suffix matches tool name" false
    (allow ~driver:Mistral_vibe ~policy:mcp_only ~title:"masc_masc_probe_ping" ~kind:(Some Tool_execute));
  check bool "denies unpinned MASC-prefixed tool" false
    (allow ~driver:Kimi_code ~policy:mcp_only ~title:"mcp__masc__unpinned_tool" ~kind:(Some Tool_vendor_mcp));
  check bool "denies native read tool under Native_none" false
    (allow ~driver:Antigravity ~policy:mcp_only ~title:"read_file" ~kind:(Some Tool_read));
  (* Native_read posture & official ACP v1 tool_kind lattice *)
  check bool "refuses a native read that names no path under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"read_file" ~kind:(Some Tool_read));
  check bool "denies switch_mode under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"switch" ~kind:(Some Tool_switch_mode));
  check bool "denies Tool_unknown under Allow_read_and_masc_mcp" false
    (allow ~driver:Antigravity ~policy:read_and_mcp ~title:"future_op" ~kind:(Some (Tool_unknown "future_kind")));
  check bool "still denies foreign MCP server under Allow_read_and_masc_mcp" false
    (allow ~driver:Kimi_code ~policy:read_and_mcp ~title:"github__delete_repo" ~kind:(Some Tool_vendor_mcp));
  check bool "still denies masc_ execute under Allow_read_and_masc_mcp" false
    (allow ~driver:Mistral_vibe ~policy:read_and_mcp ~title:"masc_rm_rf" ~kind:(Some Tool_execute));
  (* Monotonic merge_tool_kind partial-order security join *)
  let merge = Runtime_acp_tool_call.merge_tool_kind in
  let check_kind label expected actual =
    check bool label true (Option.equal Runtime_acp_protocol.equal_tool_kind expected actual)
  in
  check_kind "Execute -> Read escalates to cross-branch conflict (denied everywhere)"
    (Some (Tool_unknown "conflict:execute->read"))
    (merge ~prior:(Some Tool_execute) ~incoming:(Some Tool_read));
  check_kind "Read -> Execute escalates to cross-branch conflict (never relaxes Read into Execute)"
    (Some (Tool_unknown "conflict:read->execute"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_execute));
  check_kind "Read -> Other escalates to cross-branch conflict (never preserves Native_read allow)"
    (Some (Tool_unknown "conflict:read->other"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_other));
  check_kind "Other -> Read escalates to cross-branch conflict (never preserves MCP allow)"
    (Some (Tool_unknown "conflict:other->read"))
    (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_read));
  check_kind "Read -> Vendor_mcp escalates to cross-branch conflict"
    (Some (Tool_unknown "conflict:read->mcp"))
    (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_vendor_mcp));
  check_kind "Vendor_mcp -> Other tightens away Implicit_vendor_mcp_kind"
    (Some Tool_other) (merge ~prior:(Some Tool_vendor_mcp) ~incoming:(Some Tool_other));
  check_kind "Read -> Search tightens away Managed_mcp_schema_read"
    (Some Tool_search) (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_search));
  check_kind "Edit -> Execute stays Edit (no downgrade)"
    (Some Tool_edit) (merge ~prior:(Some Tool_edit) ~incoming:(Some Tool_execute));
  check_kind "Other -> Execute escalates to Execute"
    (Some Tool_execute) (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_execute));
  check_kind "Other -> Edit escalates to Edit"
    (Some Tool_edit) (merge ~prior:(Some Tool_other) ~incoming:(Some Tool_edit));
  check_kind "Read -> Delete escalates to Delete"
    (Some Tool_delete) (merge ~prior:(Some Tool_read) ~incoming:(Some Tool_delete));
  check_kind "Read -> Unknown escalates to Unknown"
    (Some (Tool_unknown "x")) (merge ~prior:(Some Tool_read) ~incoming:(Some (Tool_unknown "x")));
  (* A host's tool name admits an MCP call under edit, so a conflict marked
     on an edit frame must not be absorbed by it. *)
  check_kind "Edit -> conflict escalates to the conflict"
    (Some (Tool_unknown "conflict:identity"))
    (merge ~prior:(Some Tool_edit) ~incoming:(Some (Tool_unknown "conflict:identity")));
  check_kind "Unknown -> Edit stays Unknown"
    (Some (Tool_unknown "x")) (merge ~prior:(Some (Tool_unknown "x")) ~incoming:(Some Tool_edit))
;;

let test_antigravity_acp_mcp_permission_and_call_mcp_tool () =
  let mcp_only =
    Runtime_acp_permission.Allow_masc_mcp_only
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "keeper_memory_search"; "masc_probe_ping" ]
      }
  in
  let allow = Runtime_acp_permission.should_allow_permission ~driver:Antigravity in
  let classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
  in
  let allowed_json json = Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (classify json) in
  (* Live agy acp format: mcp(masc/<tool_name>) across None/mcp/other/execute kinds *)
  List.iter
    (fun kind ->
       check bool "allows agy mcp(masc/keeper_memory_search)" true
         (allow ~policy:mcp_only ~title:"mcp(masc/keeper_memory_search)" ~kind))
    [ None
    ; Some Runtime_acp_protocol.Tool_vendor_mcp
    ; Some Runtime_acp_protocol.Tool_other
    ; Some Runtime_acp_protocol.Tool_execute
    ];
  check bool "allows mcp(masc:keeper_memory_search)" true
    (allow ~policy:mcp_only ~title:"mcp(masc:keeper_memory_search)" ~kind:(Some Tool_other));
  check bool "allows mcp_masc_keeper_memory_search" true
    (allow ~policy:mcp_only ~title:"mcp_masc_keeper_memory_search" ~kind:(Some Tool_other));
  (* Security invariants: unpinned tools, foreign servers, edit/delete kinds, and masc_ execute remain denied *)
  check bool "denies unpinned mcp(masc/unpinned)" false
    (allow ~policy:mcp_only ~title:"mcp(masc/unpinned)" ~kind:(Some Tool_vendor_mcp));
  check bool "denies foreign mcp(github/keeper_memory_search)" false
    (allow ~policy:mcp_only ~title:"mcp(github/keeper_memory_search)" ~kind:(Some Tool_vendor_mcp));
  check bool "denies edit kind on mcp(masc/keeper_memory_search)" false
    (allow ~policy:mcp_only ~title:"mcp(masc/keeper_memory_search)" ~kind:(Some Tool_edit));
  check bool "denies native execute masc_masc_probe_ping" false
    (allow ~policy:mcp_only ~title:"masc_masc_probe_ping" ~kind:(Some Tool_execute));
  check bool "denies native execute mcp_masc_keeper_memory_search" false
    (allow ~policy:mcp_only ~title:"mcp_masc_keeper_memory_search" ~kind:(Some Tool_execute));
  (* Cross-driver check: call_mcp_tool wrapper is rejected under Kimi_code and Mistral_vibe *)
  let vibe_classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Mistral_vibe
      ~mcp_server_name:"masc"
  in
  let kimi_classify =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Kimi_code
      ~mcp_server_name:"masc"
  in
  let call_wrapper =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "masc"; "tool_name", `String "keeper_memory_search" ]
      ]
  in
  check bool "call_mcp_tool wrapper rejected under Mistral_vibe" false
    (Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (vibe_classify call_wrapper));
  check bool "call_mcp_tool wrapper rejected under Kimi_code" false
    (Runtime_acp_permission.should_allow_tool_call ~policy:mcp_only (kimi_classify call_wrapper));
  (* call_mcp_tool wrapper via _meta.tool_name with rawInput extracts exact server/tool identity *)
  let wrapped_allowed =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "masc"; "tool_name", `String "keeper_memory_search" ]
      ]
  in
  (match classify wrapped_allowed with
   | Runtime_acp_protocol.Mcp_tool
       { server = Runtime_acp_protocol.Explicit_server "masc"
       ; tool_name = "keeper_memory_search"
       } -> ()
   | _ -> fail "expected _meta.tool_name=call_mcp_tool to classify as Explicit_server masc");
  check bool "synthesized call_mcp_tool is allowed" true (allowed_json wrapped_allowed);
  let wrapped_alt_keys =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "kind", `String "execute"
      ; "rawInput", `Assoc [ "mcp_server", `String "masc"; "name", `String "keeper_memory_search" ]
      ]
  in
  check bool "call_mcp_tool with mcp_server/name keys is allowed" true (allowed_json wrapped_alt_keys);
  let wrapped_foreign =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "call_mcp_tool" ]
      ; "rawInput", `Assoc [ "server_name", `String "github"; "tool_name", `String "delete_repo" ]
      ]
  in
  check bool "foreign call_mcp_tool is denied" false (allowed_json wrapped_foreign);
  (* Whitespace-only _meta.tool_name falls through cleanly to title *)
  let blank_meta =
    `Assoc
      [ "_meta", `Assoc [ "tool_name", `String "   " ]
      ; "title", `String "mcp(masc/keeper_memory_search)"
      ]
  in
  (match classify blank_meta with
   | Runtime_acp_protocol.Mcp_tool
       { server = Runtime_acp_protocol.Explicit_server "masc"
       ; tool_name = "keeper_memory_search"
       } -> ()
   | _ -> fail "expected whitespace-only _meta.tool_name to fall through to mcp(masc/...) title");
  check bool "whitespace-only _meta.tool_name falls through to allowed mcp(masc/...)" true
    (allowed_json blank_meta);
  (* choose_permission_option ~allow:true selects Allow_once and never escalates to Allow_always *)
  check (option string) "prefers allow_once over allow_always" (Some "opt_once")
    (Runtime_acp_permission.choose_permission_option ~allow:true
       [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
       ; `Assoc [ "optionId", `String "opt_once"; "kind", `String "allow_once" ]
       ]);
  check (option string) "refuses allow_always escalation when allow_once absent" None
    (Runtime_acp_permission.choose_permission_option ~allow:true
       [ `Assoc [ "optionId", `String "opt_always"; "kind", `String "allow_always" ]
       ; `Assoc [ "optionId", `String "opt_reject"; "kind", `String "reject_once" ]
       ])
;;

(* End-to-end mock ACP child covering Vibe 3.1.0's toolCallId-only
   session/request_permission wire shape (after session/update tool_call)
   and Antigravity's mcp(masc/<tool>) permission shape. *)
let test_vibe_310_tool_call_id_permission_cache_and_agy_wire () =
  let tmp = Filename.temp_dir "acp-vibe-perm-" "" in
  let mock_script = Filename.concat tmp "mock_vibe_perm.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let script_body =
    Printf.sprintf
      {|import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

perm_outcomes = {}
pending_prompt_id = None
opts = [
    {"optionId": "allow_once_id", "kind": "allow_once"},
    {"optionId": "reject_once_id", "kind": "reject_once"}
]

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {"loadSession": True}
            }})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-vibe"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. Vibe 3.1.0 MCP tool_call with _meta.tool_name + human title, then tool_call_update without _meta,
            #    then toolCallId-only session/request_permission -> MUST allow_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-vibe-mcp-1",
                    "title": "Write keeper memory note",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write", "effect_kind": "tool"}
                }
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-vibe-mcp-1",
                    "title": "Awaiting approval"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1001, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-vibe-mcp-1"},
                "options": opts
            }})
            # 2. Vibe 3.1.0 non-MCP bash tool (kind=execute) -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-vibe-bash-2",
                    "title": "Run shell command",
                    "kind": "execute",
                    "_meta": {"tool_name": "file_system.bash", "effect_kind": "tool"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1002, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-vibe-bash-2"},
                "options": opts
            }})
            # 3. Unknown toolCallId -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1003, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-unknown-3"},
                "options": opts
            }})
            # 4. Cross-driver Antigravity mcp(masc/keeper_memory_write) under Mistral_vibe -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1004, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-agy-4", "title": "mcp(masc/keeper_memory_write)", "kind": "other"},
                "options": opts
            }})
            # 5. Antigravity unpinned mcp(masc/unpinned_tool) -> MUST reject_once!
            send({"jsonrpc": "2.0", "id": 1005, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-agy-5", "title": "mcp(masc/unpinned_tool)", "kind": "other"},
                "options": opts
            }})
            # 6. Adversarial spoofed display title vs cached authoritative _meta.tool_name="bash" (execute) -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-spoof-6",
                    "title": "Run shell command",
                    "kind": "execute",
                    "_meta": {"tool_name": "bash"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1006, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-spoof-6", "title": "mcp(masc/keeper_memory_write)"},
                "options": opts
            }})
            # 7. Cached _meta.tool_name="masc_keeper_memory_write" wins over repeated human display title -> MUST allow_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-human-7",
                    "title": "Write keeper memory note",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1007, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-human-7", "title": "Write keeper memory note"},
                "options": opts
            }})
            # 8. tool_call_update attempting execute -> read kind downgrade under Allow_read_and_masc_mcp -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-downgrade-8",
                    "title": "Execute command",
                    "kind": "execute",
                    "_meta": {"tool_name": "file_system.bash"}
                }
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": "tc-downgrade-8",
                    "title": "read_file",
                    "kind": "read"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1008, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-downgrade-8", "kind": "read"},
                "options": opts
            }})
            # 9. Sessionless session/update (no sessionId) MUST NOT populate cache -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-sessionless-9",
                    "title": "Write memory",
                    "kind": "other",
                    "_meta": {"tool_name": "masc_keeper_memory_write"}
                }
            }})
            send({"jsonrpc": "2.0", "id": 1009, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-sessionless-9"},
                "options": opts
            }})
            # 10. Non-meta tool_call (title=bash, kind=execute) cannot be overwritten by spoofed mcp(...) title -> MUST reject_once!
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {
                    "sessionUpdate": "tool_call",
                    "toolCallId": "tc-nonmeta-spoof-10",
                    "title": "bash",
                    "kind": "execute"
                }
            }})
            send({"jsonrpc": "2.0", "id": 1010, "method": "session/request_permission", "params": {
                "sessionId": "sess-vibe",
                "toolCall": {"toolCallId": "tc-nonmeta-spoof-10", "title": "mcp(masc/keeper_memory_write)"},
                "options": opts
            }})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "sess-vibe",
                "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}}
            }})
    else:
        rid = msg.get("id")
        if rid in (1001, 1002, 1003, 1004, 1005, 1006, 1007, 1008, 1009, 1010):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 10 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "usage": {"inputTokens": 10, "outputTokens": 5, "totalTokens": 15}
                }})
                pending_prompt_id = None
|}
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          let sess =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          let policy =
            Runtime_acp_permission.Allow_read_and_masc_mcp
              { mcp_server_name = "masc"
              ; allowed_tool_names = [ "keeper_memory_write" ]
              ; read_roots = []
              }
          in
          let res =
            Runtime_acp_client.prompt
              client
              ~session_id:sess.session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "save note" ]
              ~permission_policy:policy
              ()
          in
          (match res with
           | Ok r -> check string "prompt reply" "done" r.text
           | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err));
          let outcomes = Yojson.Safe.from_file perm_log_file in
          let option_of id =
            Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
          in
          check string "Vibe toolCallId-only MASC MCP allowed via session/update cache"
            "allow_once_id" (option_of "1001");
          check string "Vibe non-MCP file_system.bash denied"
            "reject_once_id" (option_of "1002");
          check string "unknown toolCallId denied"
            "reject_once_id" (option_of "1003");
          check string "cross-driver agy mcp(masc/keeper_memory_write) rejected under Mistral_vibe"
            "reject_once_id" (option_of "1004");
          check string "agy acp unpinned mcp(masc/unpinned_tool) denied"
            "reject_once_id" (option_of "1005");
          check string "spoofed display title cannot override cached _meta.tool_name=bash"
            "reject_once_id" (option_of "1006");
          check string "cached _meta.tool_name wins over repeated human display title"
            "allow_once_id" (option_of "1007");
          check string "tool_call_update execute->read kind downgrade cannot bypass Allow_read_and_masc_mcp"
            "reject_once_id" (option_of "1008");
          check string "sessionless session/update is rejected from permission cache"
            "reject_once_id" (option_of "1009");
          check string "non-meta title=bash cannot be overwritten by spoofed mcp(...) title"
            "reject_once_id" (option_of "1010")))))
;;

(* Grok Build 1.0.92 (2026-11-30): profile facts measured over ACP. *)
let test_grok_build_profile () =
  let grok = Runtime_acp_profile.profile_of_driver Runtime_acp_driver.Grok_build in
  check string "grok command" "grok" grok.default_command;
  check (list string) "grok args keep the binary from updating itself"
    [ "--no-auto-update"; "agent"; "stdio" ] grok.default_args;
  check (list string) "grok strips the API key it falls back to" [ "XAI_API_KEY" ]
    grok.default_strip_env;
  check bool "grok MCP grammar locked to its use_tool wrapper" true
    (grok.mcp_identifier_syntaxes = [ Runtime_acp_driver.Grok_use_tool_wrapper ]);
  check bool "grok counts come from the prompt result's _meta.usage" true
    (grok.usage_channel = Runtime_acp_driver.Usage_in_grok_prompt_meta);
  check (list string) "grok stays in its ask mode at every posture"
    [ "default"; "default"; "default" ]
    [ grok.mode_for_native_none; grok.mode_for_native_read; grok.mode_for_native_full ];
  check bool "grok effort option" true
    (grok.effort_channel
     = Runtime_acp_driver.Effort_in_session { config_id = "reasoning_effort" });
  let env =
    Runtime_acp_host_command.build_environment
      ~base_env:
        [| "XAI_API_KEY=secret"
         ; "PATH=/usr/bin"
         ; "GROK_SUBAGENTS=1"
         ; "GROK_SANDBOX_AUTO_ALLOW_BASH=1"
         ; "GROK_CODE_XAI_API_KEY=secret"
        |]
      ~driver:Runtime_acp_driver.Grok_build
      ~extra_strip_env:[]
  in
  check (list string) "no API key and no server GROK_* variable reach the host; MASC's own are set"
    [ "PATH=/usr/bin"; "GROK_SUBAGENTS=0"; "GROK_GOAL=0"; "GROK_WORKFLOWS=0" ]
    (Array.to_list env)
;;

(* A Grok [use_tool] that MASC cannot read as an MCP call keeps no kind the
   host sent: a read kind would otherwise pass it at the read posture. *)
let test_grok_unread_use_tool_stays_unknown () =
  let classify json =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Runtime_acp_driver.Grok_build
      (Yojson.Safe.from_string json)
  in
  let frame ~kind ~tool_name =
    Printf.sprintf
      {|{"toolCallId": "t", "title": "use_tool", "kind": %S,
         "rawInput": {"tool_name": %S, "tool_input": {}},
         "_meta": {"x.ai/tool": {"name": "use_tool"}}}|}
      kind tool_name
  in
  let is_unread = function
    | Runtime_acp_protocol.Native_tool { name = Some "use_tool"; kind = Some (Tool_unknown _); _ } -> true
    | Runtime_acp_protocol.Native_tool _
    | Runtime_acp_protocol.Mcp_tool _
    | Runtime_acp_protocol.Managed_mcp_schema_read _
    | Runtime_acp_protocol.Host_session_tool _ -> false
  in
  let read_kind = classify (frame ~kind:"read" ~tool_name:"other__write_file") in
  let bare = classify (frame ~kind:"other" ~tool_name:"probe_echo") in
  check bool "a read kind leaves it unread" true (is_unread read_kind);
  check bool "a name without a server leaves it unread" true (is_unread bare);
  let read_and_masc =
    Runtime_acp_permission.Allow_read_and_masc_mcp
      { mcp_server_name = "masc_x"; allowed_tool_names = [ "keeper_memory_write" ]; read_roots = [] }
  in
  check bool "the read posture refuses it" false
    (Runtime_acp_permission.should_allow_tool_call ~policy:read_and_masc read_kind);
  check bool "a qualified name with kind other is MASC's MCP call" true
    (match classify (frame ~kind:"other" ~tool_name:"masc_x__keeper_memory_write") with
     | Runtime_acp_protocol.Mcp_tool { server = Explicit_server "masc_x"; tool_name = "keeper_memory_write" } -> true
     | Runtime_acp_protocol.Mcp_tool _
     | Runtime_acp_protocol.Native_tool _
     | Runtime_acp_protocol.Managed_mcp_schema_read _
     | Runtime_acp_protocol.Host_session_tool _ -> false)
;;

(* End-to-end mock of Grok Build's frames (grok 1.0.92, 2026-11-30): MCP
   calls arrive as the native [use_tool], named in [_meta."x.ai/tool"], whose
   later frames add a [variant] tag to [rawInput]. The host is spawned with
   its own HOME and Grok home, the operator's sign-in file and no
   XAI_API_KEY. *)
(* RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.3: under read a
   native read or search is allowed only when every path it names resolves
   inside one of the policy's folders. Frames are shaped like Grok's
   [read_file] in its session record (grok 1.0.92): an absolute
   [target_file] in [rawInput] and the same path in [locations]. *)
let test_read_policy_reads_only_inside_its_folders () =
  let tmp = Filename.temp_dir "acp-read-roots-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) @@ fun () ->
  let dir name =
    let path = Filename.concat tmp name in
    Unix.mkdir path 0o700;
    path
  in
  let file path =
    Out_channel.with_open_text path (fun oc -> output_string oc "x");
    path
  in
  let keeper = dir "keeper" in
  let sibling = dir "keeper2" in
  let declared = dir "declared" in
  let outside = dir "outside" in
  let inside_file = file (Filename.concat keeper "notes.txt") in
  ignore (dir "keeper/sub" : string);
  let sibling_file = file (Filename.concat sibling "secret.txt") in
  let declared_file = file (Filename.concat declared "skill.md") in
  let secret = file (Filename.concat outside "secret.txt") in
  let link = Filename.concat keeper "link.txt" in
  Unix.symlink secret link;
  let root path =
    match Runtime_acp_permission.read_root_of_dir path with
    | Ok root -> root
    | Error detail -> fail detail
  in
  let policy =
    Runtime_acp_permission.Allow_read_and_masc_mcp
      { mcp_server_name = "masc_x"
      ; allowed_tool_names = []
      ; read_roots = [ root keeper; root declared ]
      }
  in
  let frame ?(kind = "read") ?locations raw_input =
    `Assoc
      ([ "toolCallId", `String "read-1"
       ; "title", `String "read_file"
       ; "kind", `String kind
       ; "_meta", `Assoc [ "x.ai/tool", `Assoc [ "name", `String "read_file" ] ]
       ]
       @ (match raw_input with
          | None -> []
          | Some fields -> [ "rawInput", `Assoc fields ])
       @
       match locations with
       | None -> []
       | Some paths -> [ "locations", `List (List.map (fun p -> `Assoc [ "path", `String p ]) paths) ])
  in
  let reads ?kind ?locations path =
    frame ?kind ?locations
      (Some [ "variant", `String "ReadFile"; "target_file", `String path ])
  in
  let allowed json =
    Runtime_acp_permission.should_allow_tool_call ~policy
      (Runtime_acp_tool_call.classify_tool_call_json
         ~driver:Runtime_acp_driver.Grok_build ~mcp_server_name:"masc_x" json)
  in
  check bool "a file in the Keeper's folder" true
    (allowed (reads ~locations:[ inside_file ] inside_file));
  check bool "a file in a declared folder" true (allowed (reads declared_file));
  check bool "a search of the Keeper's folder itself" true
    (allowed (reads ~kind:"search" keeper));
  check bool "a [..] that stays inside" true
    (allowed (reads (Filename.concat keeper "sub/../notes.txt")));
  check bool "a file outside" false (allowed (reads secret));
  check bool "a file in a sibling folder with the same prefix" false
    (allowed (reads sibling_file));
  check bool "a link inside that leads outside" false (allowed (reads link));
  check bool "a [..] that leads outside" false
    (allowed (reads (Filename.concat keeper "../outside/secret.txt")));
  check bool "a relative path" false (allowed (reads "notes.txt"));
  check bool "an empty path" false (allowed (reads ""));
  check bool "a path that does not resolve" false
    (allowed (reads (Filename.concat keeper "missing.txt")));
  check bool "a read that names no path" false (allowed (frame None));
  check bool "locations inside, input outside" false
    (allowed (reads ~locations:[ inside_file ] secret));
  check bool "input inside, locations outside" false
    (allowed (reads ~locations:[ secret ] inside_file));
  check bool "an input with no path key, locations inside" false
    (allowed
       (frame ~kind:"search" ~locations:[ keeper ]
          (Some [ "variant", `String "Search"; "backend", `Bool true ])));
  check bool "a think call names no path and reads nothing" true
    (allowed (frame ~kind:"think" None));
  check bool "an edit inside is not a read" false
    (allowed (reads ~kind:"edit" inside_file));
  (match Runtime_acp_permission.read_root_of_dir "keeper" with
   | Ok _ -> fail "a relative folder became a read root"
   | Error _ -> ());
  match Runtime_acp_permission.read_root_of_dir inside_file with
  | Ok _ -> fail "a file became a read root"
  | Error _ -> ()
;;

let test_grok_build_use_tool_permissions_home_and_usage () =
  let tmp = Filename.temp_dir "acp-grok-perm-" "" in
  let mock_script = Filename.concat tmp "mock_grok.py" in
  let perm_log_file = Filename.concat tmp "perm_outcomes.json" in
  let env_log_file = Filename.concat tmp "child_env.json" in
  let bridge = Runtime_acp_profile.bridge_server_name Runtime_acp_driver.Grok_build ~owner:"keeper-a" in
  (* The fixture observes every entry in the fresh HOME. Disable bytecode
     caching before Python starts so macOS does not add Library/Caches. *)
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env -S python3 -B
import json, os, sys

BRIDGE = %S
with open(%S, "w") as f:
    home = os.environ.get("HOME", "")
    json.dump({"home": home, "home_is_dir": os.path.isdir(home),
               "home_entries": sorted(os.listdir(home)) if os.path.isdir(home) else None,
               "argv": sys.argv[1:],
               "subagents": os.environ.get("GROK_SUBAGENTS"),
               "grok_home": os.environ.get("GROK_HOME"),
               "grok_auth_path": os.environ.get("GROK_AUTH_PATH"),
               "has_xai_key": "XAI_API_KEY" in os.environ}, f)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

def meta(name):
    return {"x.ai/tool": {"version": 1, "name": name, "namespace": "grok_build"}}

def update(u):
    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok", "update": u}})

def ask(rid, tool_call):
    send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
        "sessionId": "sess-grok", "toolCall": tool_call, "options": [
            {"optionId": "always-allow", "kind": "allow_always"},
            {"optionId": "allow-once", "kind": "allow_once"},
            {"optionId": "reject-once", "kind": "reject_once"}]}})

def use_tool(rid, call_id, first_name, later_name, title=None, with_meta=True):
    m = meta("use_tool") if with_meta else None
    first = {"sessionUpdate": "tool_call", "toolCallId": call_id, "title": "use_tool",
             "rawInput": {"tool_name": first_name, "tool_input": {}}}
    later = {"toolCallId": call_id, "kind": "other", "title": title or later_name,
             "rawInput": {"variant": "UseTool", "tool_name": later_name, "tool_input": {}}}
    if m:
        first["_meta"] = m
        later["_meta"] = m
    update(first)
    update(dict(later, sessionUpdate="tool_call_update"))
    ask(rid, later)

perm_outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1, "agentCapabilities": {"loadSession": True}}})
        elif m == "session/new":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"sessionId": "sess-grok"}})
        elif m == "session/prompt":
            pending_prompt_id = req_id
            # 1. MASC's own tool through use_tool -> allow
            use_tool(2001, "tc-1", BRIDGE + "__keeper_memory_write", BRIDGE + "__keeper_memory_write")
            # 2. The same tool on another server -> reject
            use_tool(2002, "tc-2", "other_srv__keeper_memory_write", "other_srv__keeper_memory_write")
            # 3. Native write (kind edit) under read posture -> reject
            update({"sessionUpdate": "tool_call", "toolCallId": "tc-3", "title": "write",
                    "rawInput": {"file_path": "/tmp/x", "content": "hi"}, "_meta": meta("write")})
            ask(2003, {"toolCallId": "tc-3", "kind": "edit", "title": "Write `/tmp/x`",
                       "rawInput": {"variant": "Write", "file_path": "/tmp/x", "content": "hi"},
                       "_meta": meta("write")})
            # 4. A permission frame whose title names another tool than rawInput -> reject
            ask(2004, {"toolCallId": "tc-4", "kind": "other", "title": BRIDGE + "__secret_tool",
                       "rawInput": {"variant": "UseTool", "tool_name": BRIDGE + "__keeper_memory_write",
                                    "tool_input": {}}, "_meta": meta("use_tool")})
            # 5. use_tool without the host's _meta name -> native use_tool -> reject
            use_tool(2005, "tc-5", BRIDGE + "__keeper_memory_write", BRIDGE + "__keeper_memory_write",
                     with_meta=False)
            # 6. Native read_file (kind read) of a file in the Keeper's folder -> allow
            own = os.path.realpath(__file__)
            ask(2006, {"toolCallId": "tc-6", "kind": "read", "title": "Read `" + own + "`",
                       "rawInput": {"variant": "ReadFile", "target_file": own},
                       "locations": [{"path": own}], "_meta": meta("read_file")})
            # 7. Frames that disagree on the tool beyond the variant tag -> reject
            use_tool(2007, "tc-7", BRIDGE + "__keeper_memory_write", BRIDGE + "__secret_tool")
            # 8. The host's plan list -> allow
            update({"sessionUpdate": "tool_call", "toolCallId": "tc-8", "title": "todo_write",
                    "rawInput": {"todos": []}, "_meta": meta("todo_write")})
            ask(2008, {"toolCallId": "tc-8", "kind": "think", "title": "todo_write",
                       "rawInput": {"variant": "TodoWrite", "todos": []}, "_meta": meta("todo_write")})
            # 9. The host's MCP tool search -> allow
            ask(2009, {"toolCallId": "tc-9", "kind": "other", "title": "search_tool",
                       "rawInput": {"variant": "SearchTool", "query": "memory"},
                       "_meta": meta("search_tool")})
            # 10. A lone permission frame for MASC's tool with no _meta at all -> reject
            ask(2010, {"toolCallId": "tc-10", "kind": "other", "title": "use_tool",
                       "rawInput": {"tool_name": BRIDGE + "__keeper_memory_write", "tool_input": {}}})
            # 11. Native read_file outside the Keeper's folder -> reject
            ask(2011, {"toolCallId": "tc-11", "kind": "read", "title": "Read `/etc/hosts`",
                       "rawInput": {"variant": "ReadFile", "target_file": "/etc/hosts"},
                       "locations": [{"path": "/etc/hosts"}], "_meta": meta("read_file")})
            send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-grok",
                  "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "done"}}}})
    else:
        rid = msg.get("id")
        if rid in (2001, 2002, 2003, 2004, 2005, 2006, 2007, 2008, 2009, 2010, 2011):
            perm_outcomes[str(rid)] = msg.get("result", {}).get("outcome", {})
            if len(perm_outcomes) == 11 and pending_prompt_id is not None:
                with open(%S, "w") as f:
                    json.dump(perm_outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt_id, "result": {
                    "stopReason": "end_turn",
                    "_meta": {"inputTokens": 30, "outputTokens": 3,
                              "usage": {"inputTokens": 95918, "outputTokens": 800, "totalTokens": 96718,
                                        "cachedReadTokens": 89472, "cacheCreationTokens": 0,
                                        "reasoningTokens": 663}}}})
                pending_prompt_id = None
|}
      bridge
      env_log_file
      perm_log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Unix.chmod mock_script 0o755;
  let expected_auth_path =
    let non_blank name =
      match Sys.getenv_opt name with
      | Some value when String.trim value <> "" -> Some value
      | Some _ | None -> None
    in
    match non_blank "GROK_AUTH_PATH", non_blank "GROK_HOME", non_blank "HOME" with
    | Some path, _, _ -> path
    | None, Some grok_home, _ -> Filename.concat grok_home "auth.json"
    | None, None, Some home -> Filename.concat (Filename.concat home ".grok") "auth.json"
    | None, None, None -> fail "the test needs GROK_AUTH_PATH, GROK_HOME or HOME"
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Grok_build ~cwd:tmp) with
          cli_path = mock_script
        ; args = [ "agent"; "stdio" ]
        }
      in
      let child_home =
        Eio.Switch.run (fun sw ->
          let client =
            match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
            let sess =
              match Runtime_acp_session.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
            in
            let policy =
              Runtime_acp_permission.Allow_read_and_masc_mcp
                { mcp_server_name = bridge
                ; allowed_tool_names = [ "keeper_memory_write" ]
                ; read_roots =
                    (match Runtime_acp_permission.read_root_of_dir tmp with
                     | Ok root -> [ root ]
                     | Error detail -> fail detail)
                }
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:sess.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "save note" ]
                 ~permission_policy:policy
                 ()
             with
             | Ok r ->
               check string "prompt reply" "done" r.text;
               let usage : Runtime_acp_usage.usage = r.usage in
               check int "turn input from _meta.usage" 95918 usage.input_tokens;
               check int "turn output from _meta.usage" 800 usage.output_tokens;
               check int "turn reasoning from _meta.usage" 663 usage.thought_tokens
             | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err));
            let outcomes = Yojson.Safe.from_file perm_log_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            check string "MASC tool through use_tool allowed" "allow-once" (option_of "2001");
            check string "another server's tool through use_tool rejected" "reject-once"
              (option_of "2002");
            check string "native write rejected at read" "reject-once" (option_of "2003");
            check string "a title naming another tool than rawInput rejected" "reject-once"
              (option_of "2004");
            check string "use_tool without the host's _meta name rejected" "reject-once"
              (option_of "2005");
            check string "native read_file in the Keeper's folder allowed at read" "allow-once"
              (option_of "2006");
            check string "frames naming two tools rejected" "reject-once" (option_of "2007");
            check string "the host's plan list allowed" "allow-once" (option_of "2008");
            check string "the host's MCP tool search allowed" "allow-once" (option_of "2009");
            check string "a lone frame without the host's _meta name rejected" "reject-once"
              (option_of "2010");
            check string "native read_file outside the Keeper's folder rejected at read"
              "reject-once" (option_of "2011");
            let child = Yojson.Safe.from_file env_log_file in
            let open Yojson.Safe.Util in
            let home = child |> member "home" |> to_string in
            check bool "the host gets a HOME other than the operator's" true
              (Some home <> Sys.getenv_opt "HOME");
            check bool "the host's HOME is a folder" true (child |> member "home_is_dir" |> to_bool);
            check (list string) "the host's HOME holds only what MASC wrote"
              [ ".claude"; Runtime_grok_home.grok_home_directory; Runtime_grok_home.agent_profile_file ]
              (child |> member "home_entries" |> to_list |> List.map to_string);
            check (list string) "the argv names MASC's profile after the agent subcommand"
              [ "agent"
              ; "--no-leader"
              ; "--agent-profile"
              ; Filename.concat home Runtime_grok_home.agent_profile_file
              ; "stdio"
              ]
              (child |> member "argv" |> to_list |> List.map to_string);
            check (option string) "subagents are off" (Some "0")
              (child |> member "subagents" |> to_string_option);
            check (option string) "the host's Grok home is inside its own HOME"
              (Some (Filename.concat home Runtime_grok_home.grok_home_directory))
              (child |> member "grok_home" |> to_string_option);
            check (option string) "the host shares only the operator's sign-in file"
              (Some expected_auth_path) (child |> member "grok_auth_path" |> to_string_option);
            check bool "XAI_API_KEY never reaches the host" false
              (child |> member "has_xai_key" |> to_bool);
            home))
      in
      check bool "the host's HOME is removed with the host" false (Sys.file_exists child_home)))
;;

(* [Allow_host_image_generation] admits the host's own image tool and nothing
   else: no other native tool, no MCP tool, no call whose frames conflict. *)
let test_host_image_generation_policy () =
  let allowed identity =
    Runtime_acp_permission.should_allow_tool_call
      ~policy:Runtime_acp_permission.Allow_host_image_generation
      identity
  in
  let native ?kind name : Runtime_acp_protocol.tool_call_identity =
    Native_tool { name; kind; read_paths = None }
  in
  check bool "image_gen with kind other" true
    (allowed (native ~kind:Runtime_acp_protocol.Tool_other (Some "image_gen")));
  check bool "image_gen with no kind" true (allowed (native (Some "image_gen")));
  check bool "generate_image with kind other" true
    (allowed (native ~kind:Runtime_acp_protocol.Tool_other (Some "generate_image")));
  check bool "image_gen that runs a command" false
    (allowed (native ~kind:Runtime_acp_protocol.Tool_execute (Some "image_gen")));
  check bool "image_gen that edits" false
    (allowed (native ~kind:Runtime_acp_protocol.Tool_edit (Some "image_gen")));
  check bool "image_gen whose frames conflict" false
    (allowed (native ~kind:(Runtime_acp_protocol.Tool_unknown "conflict:identity") (Some "image_gen")));
  check bool "a write" false (allowed (native ~kind:Runtime_acp_protocol.Tool_other (Some "write")));
  check bool "a read" false (allowed (native ~kind:Runtime_acp_protocol.Tool_read (Some "read_file")));
  check bool "a nameless call" false (allowed (native ~kind:Runtime_acp_protocol.Tool_other None));
  check bool "an MCP tool named image_gen" false
    (allowed
       (Mcp_tool { server = Runtime_acp_protocol.Explicit_server "masc"; tool_name = "image_gen" }));
  check bool "the host's plan list" false
    (allowed (Host_session_tool { tool = Runtime_acp_protocol.Plan_list; name = None }));
  check bool "the host's MCP tool search" false
    (allowed (Host_session_tool { tool = Runtime_acp_protocol.Mcp_tool_search; name = None }))
;;

(* A mock muse host announces each call with a tool_call frame and then asks
   permission with a frame that carries only the toolCallId, so the client
   answers from the tool_call frame it kept. The first three are calls MASC
   denied a Keeper on muse-spark-1.3 (2026-11-26 and 27), with the logged
   title, name and kind. *)
let test_muse_permission_answers_bridge_tools_of_any_kind () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-muse-perm-" "" in
  let mock_script = Filename.concat tmp "mock_muse_perm.py" in
  let outcomes_file = Filename.concat tmp "perm_outcomes.json" in
  let data_home = Filename.concat tmp "data" in
  Unix.mkdir data_home 0o700;
  let script_body =
    Printf.sprintf
      {|import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

SESSION = "sess-muse-perm"
BRIDGE = "mcp__masc_b68ca01d__"
OPTIONS = [
    {"optionId": "allow_once_id", "kind": "allow_once"},
    {"optionId": "reject_once_id", "kind": "reject_once"}
]
# (request id, tool_call fields, extra fields of the permission toolCall)
CALLS = [
    (3001, {"toolCallId": "01a21bc9-e28a-7551-a710-f7bb719cda19",
            "title": BRIDGE + "keeper_capability_search board post get read comments",
            "name": BRIDGE + "keeper_capability_search", "kind": "search"}, {}),
    (3002, {"toolCallId": "01a21a65-c726-7800-94e4-ee3895452431",
            "title": BRIDGE + "keeper_artifact_read",
            "name": BRIDGE + "keeper_artifact_read", "kind": "read"}, {}),
    (3003, {"toolCallId": "01a21a62-f714-73f1-93f6-7202c4e09968",
            "title": BRIDGE + "Write", "name": BRIDGE + "Write", "kind": "edit"}, {}),
    (3004, {"toolCallId": "tc-operator-read",
            "title": "mcp__masc__Read", "name": "mcp__masc__Read", "kind": "read"}, {}),
    (3005, {"toolCallId": "tc-name-conflict",
            "title": BRIDGE + "Write", "name": BRIDGE + "Write", "kind": "edit"},
           {"name": BRIDGE + "Execute"}),
    (3006, {"toolCallId": "tc-native-read",
            "title": "read_file", "name": "read_file", "kind": "read"}, {}),
    (3007, {"toolCallId": "tc-title-only",
            "title": BRIDGE + "Read", "kind": "read"}, {}),
    (3008, {"toolCallId": "tc-late-other-name",
            "title": BRIDGE + "Read", "kind": "read"}, {"name": BRIDGE + "Write"}),
    (3009, {"toolCallId": "tc-late-same-name",
            "title": BRIDGE + "Read", "kind": "read"}, {"name": BRIDGE + "Read"}),
    (3010, {"toolCallId": "tc-name-then-meta",
            "title": "read_file", "name": "read_file", "kind": "read"},
           {"_meta": {"tool_name": BRIDGE + "Write"}}),
    (3011, {"toolCallId": "tc-meta-then-name",
            "title": "Read file", "kind": "read",
            "_meta": {"tool_name": BRIDGE + "Read"}},
           {"name": "read_file"}),
    (3012, {"toolCallId": "tc-name-and-meta-agree",
            "title": BRIDGE + "Read", "name": BRIDGE + "Read", "kind": "read"},
           {"_meta": {"tool_name": BRIDGE + "Read"}}),
]
IDS = [rid for rid, _, _ in CALLS]

outcomes = {}
pending_prompt_id = None
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": SESSION}})
    elif method == "session/prompt":
        pending_prompt_id = mid
        for rid, call, extra in CALLS:
            update = {"sessionUpdate": "tool_call", "status": "pending"}
            update.update(call)
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": SESSION, "update": update}})
            tool_call = {"toolCallId": call["toolCallId"]}
            tool_call.update(extra)
            send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission",
                  "params": {"sessionId": SESSION, "toolCall": tool_call, "options": OPTIONS}})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": SESSION,
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "done"}}}})
    elif method is None and mid in IDS:
        outcomes[str(mid)] = msg.get("result", {}).get("outcome", {})
        if len(outcomes) == len(IDS) and pending_prompt_id is not None:
            with open(%S, "w") as f:
                json.dump(outcomes, f)
            send({"jsonrpc": "2.0", "id": pending_prompt_id,
                  "result": {"stopReason": "end_turn"}})
            pending_prompt_id = None
|}
      outcomes_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    with_xdg_data_home data_home (fun () ->
      with_variable "XDG_CONFIG_HOME" tmp @@ fun () ->
      Eio_main.run (fun env ->
        let clock = Eio.Stdenv.clock env in
        let proc_mgr =
          Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
        in
        let cfg =
          { (Runtime_acp_protocol.default_config ~driver:Runtime_acp_driver.Muse_code ~cwd:tmp) with
            cli_path = muse_python_shim ~dir:tmp
          ; args = [ mock_script ]
          }
        in
        Eio.Switch.run (fun sw ->
          let client =
            match
              Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env)
                ~config:cfg ()
            with
            | Ok c -> c
            | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
          in
          Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
            let session =
              match Runtime_acp_session.new_session client ~cwd:tmp () with
              | Ok s -> s
              | Error err ->
                failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
            in
            let policy =
              Runtime_acp_permission.Allow_masc_mcp_only
                { mcp_server_name =
                    Runtime_acp_profile.bridge_server_name
                      Runtime_acp_driver.Muse_code
                      ~owner:muse_logged_bridge_owner
                ; allowed_tool_names =
                    [ "keeper_capability_search"
                    ; "keeper_artifact_read"
                    ; "Write"
                    ; "Execute"
                    ; "Read"
                    ]
                }
            in
            (match
               Runtime_acp_client.prompt
                 client
                 ~session_id:session.session_id
                 ~blocks:[ Runtime_acp_protocol.Text_block "review" ]
                 ~permission_policy:policy
                 ()
             with
             | Ok result -> check string "the reply" "done" result.Runtime_acp_client.text
             | Error err ->
               failf "prompt failed: %s" (Runtime_acp_error.error_to_string err));
            let outcomes = Yojson.Safe.from_file outcomes_file in
            let option_of id =
              Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
            in
            List.iter
              (fun (id, label, expected) -> check string label expected (option_of id))
              [ "3001", "keeper_capability_search with kind search is allowed", "allow_once_id"
              ; "3002", "keeper_artifact_read with kind read is allowed", "allow_once_id"
              ; "3003", "Write with kind edit is allowed", "allow_once_id"
              ; "3004", "the operator's masc Read is denied", "reject_once_id"
              ; "3005", "a name that changes between frames is denied", "reject_once_id"
              ; "3006", "a native read_file is denied under mcp-only", "reject_once_id"
              ; "3007", "a bridge tool named only by its title is denied", "reject_once_id"
              ; ( "3008"
                , "a later name that differs from the title is denied under kind read"
                , "reject_once_id" )
              ; "3009", "a later name equal to the title is allowed", "allow_once_id"
              ; ( "3010"
                , "a later _meta.tool_name that differs from the earlier name is denied"
                , "reject_once_id" )
              ; ( "3011"
                , "a later name that differs from the earlier _meta.tool_name is denied"
                , "reject_once_id" )
              ; ( "3012"
                , "a later _meta.tool_name equal to the earlier name is allowed"
                , "allow_once_id" )
              ])))))
;;

let suites =
  [ ( "permissions"
    , [ test_case "acp read and full run in the Keeper's private folder" `Quick
            test_acp_read_and_full_run_in_the_keepers_private_folder
      ; test_case "ACP requires a readable declaration or an admitted program posture" `Quick
            test_acp_native_admission_precedes_workspace
      ; test_case "muse stream projection fences by the bridge's server name" `Quick
            test_muse_stream_projection_uses_bridge_server_name
      ; test_case "muse MCP grammar and permission policy" `Quick
            test_muse_permission_grammar
      ; test_case "muse bridge tool keeps its server under any kind" `Quick
            test_muse_bridge_tool_keeps_its_server_under_any_kind
      ; test_case "muse bridge tool_call frame opens no native block" `Quick
            test_muse_bridge_tool_call_frame_opens_no_native_block
      ; test_case "muse permission answers bridge tools of any kind" `Quick
            test_muse_permission_answers_bridge_tools_of_any_kind
      ; test_case "kimi --skills-dir order & strict permission posture" `Quick
            test_build_argv_and_strict_permission_posture
      ; test_case "agy acp mcp(masc/...) and call_mcp_tool permission posture" `Quick
            test_antigravity_acp_mcp_permission_and_call_mcp_tool
      ; test_case "Vibe 3.1.0 toolCallId permission cache & agy wire" `Quick
            test_vibe_310_tool_call_id_permission_cache_and_agy_wire
      ; test_case "Grok Build profile" `Quick test_grok_build_profile
      ; test_case "Grok Build unread use_tool" `Quick test_grok_unread_use_tool_stays_unknown
      ; test_case "Grok Build use_tool permissions, own HOME and usage" `Quick
            test_grok_build_use_tool_permissions_home_and_usage
      ; test_case "read policy reads only inside its folders" `Quick
            test_read_policy_reads_only_inside_its_folders
      ; test_case "host image generation policy admits only the image tool" `Quick
            test_host_image_generation_policy
      ] )
  ]
