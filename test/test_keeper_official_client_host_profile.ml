open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Effort = Llm_provider.Reasoning_effort
module Host = Keeper_official_client_host

module Posture = Keeper_native_posture.For_testing

let effort_string = Option.map Effort.to_string

let expect_effort label expected result =
  match result with
  | Ok actual -> check (option string) label (effort_string expected) (effort_string actual)
  | Error _ -> fail (label ^ ": unexpected configuration error")
;;

let test_absent_controls_are_omitted () =
  Host.resolve_reasoning_effort
    ~enable_thinking:None
    ~reasoning_effort:None
  |> expect_effort "absent" None
;;

let test_explicit_efforts_are_preserved () =
  Host.resolve_reasoning_effort
    ~enable_thinking:None
    ~reasoning_effort:(Some Effort.Medium)
  |> expect_effort "medium" (Some Effort.Medium);
  Host.resolve_reasoning_effort
    ~enable_thinking:None
    ~reasoning_effort:(Some Effort.Low)
  |> expect_effort "low" (Some Effort.Low);
  Host.resolve_reasoning_effort
    ~enable_thinking:None
    ~reasoning_effort:(Some Effort.None_)
  |> expect_effort "explicit none" (Some Effort.None_)
;;

let test_generic_toggle_is_rejected () =
  (match
     Host.resolve_reasoning_effort
       ~enable_thinking:(Some false)
       ~reasoning_effort:None
   with
   | Error _ -> ()
   | Ok _ -> fail "disabled generic toggle was admitted");
  match
    Host.resolve_reasoning_effort
      ~enable_thinking:(Some true)
      ~reasoning_effort:(Some Effort.Medium)
  with
  | Error _ -> ()
  | Ok _ -> fail "enabled generic toggle was admitted"
;;

(* masc#28885: the reject round-trip of a dead turn. The host records
   every typed pre_tool_use Block, and the persistence helper appends
   those round-trips to the replay checkpoint in the same shape a
   surviving turn already persists. *)

(* Native posture admission: built-in calls never reach the approval gate, so
   the rule below is the only thing standing between a TOML line and unasked
   native effects. *)
let expect_admit label expected result =
  match (result : (unit, string) result) with
  | Ok () -> check bool label expected true
  | Error _ -> check bool label expected false
;;

let test_native_full_requires_yolo () =
  expect_admit "full under Auto is refused" false
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_full
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:true
       ~client_label:"Claude Code");
  (match
     Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_full
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:true
       ~client_label:"Claude Code"
   with
   | Ok () -> fail "expected refusal"
   | Error detail ->
     check bool "refusal names the yolo requirement" true
       (String_util.contains_substring detail "yolo"));
  expect_admit "full under Yolo is admitted" true
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_full
       ~approval_mode:Keeper_tool_approval_mode.Yolo
       ~none_supported:true
       ~client_label:"Claude Code")
;;

let test_native_none_needs_client_support () =
  expect_admit "none is refused where built-ins cannot be disabled" false
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_none
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:false
       ~client_label:"Codex");
  expect_admit "Antigravity none is refused" false
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_none
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:false
       ~client_label:"Antigravity");
  expect_admit "none is admitted where the client supports it" true
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_none
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:true
       ~client_label:"Claude Code")
;;

let test_native_read_is_effect_free_and_admitted () =
  expect_admit "read is admitted under Auto" true
    (Posture.admit_native_posture
       ~posture:Runtime_native_tools.Native_read
       ~approval_mode:Keeper_tool_approval_mode.Auto
       ~none_supported:false
       ~client_label:"Codex")
;;

let codex : Runtime_execution.codex_app_server =
  { cli_path = "codex"; account_home = Masc_test_deps.codex_account ()
  ; model = None; speed = None; timeout_s = 1. }
;;

let claude : Runtime_execution.claude_code =
  { cli_path = "claude"; account_home = Masc_test_deps.claude_account ()
  ; model = None; timeout_s = 1. }
;;

let write_posture ~base_path ~keeper_name posture =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  let native = Runtime_native_tools.to_string posture in
  Out_channel.with_open_text path (fun out ->
    Printf.fprintf out "[keeper]\ninstructions = %S\n[keeper.tools]\nnative = %S\n"
      keeper_name native)
;;

let with_declared_keepers names body =
  let base_path = Filename.temp_file "official-client-posture-" "" in
  Sys.remove base_path;
  Unix.mkdir base_path 0o700;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       List.iter
         (Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None)
         names;
       body ~base_path)
;;

(* A program-defined posture is a value, not a declaration: the base path
   does not exist and the host must not look there. *)
let test_required_native_none_never_degrades () =
  let resolve client =
    Keeper_native_posture.resolve
      ~posture_source:(Runtime_native_tools.Program_defined Runtime_native_tools.Native_none)
      ~base_path:"/nonexistent-required-native-posture-base"
      ~keeper_name:"required-native-posture" client
  in
  (match resolve (Keeper_native_posture.claude_code claude) with
   | Ok { Keeper_native_posture.posture = Native_none; sandbox_profile = None; mcp_servers = [] } -> ()
   | Ok _ -> fail "required none must override the normal runtime default"
   | Error error -> fail (Agent_core.Error.to_string error));
  (* Codex keeps a program's none too. Only a profile's none runs at read
     there ([test_native_surface_and_run_agree]). *)
  match resolve (Keeper_native_posture.codex codex) with
  | Ok { Keeper_native_posture.posture = Native_none; sandbox_profile = None; mcp_servers = [] } -> ()
  | Ok _ -> fail "a required none must never degrade to native reads"
  | Error error -> fail (Agent_core.Error.to_string error)
;;

let test_native_surface_and_run_agree () =
  let keeper_name = "native-posture" in
  with_declared_keepers [keeper_name] @@ fun ~base_path ->
  let run =
    Keeper_native_posture.resolve ~base_path ~posture_source:Runtime_native_tools.Declared_on_disk
  in
  let codex_client = Keeper_native_posture.codex codex in
  let claude_client = Keeper_native_posture.claude_code claude in
  (match run ~keeper_name:"undeclared" claude_client with
   | Error (Agent_core.Error.Config
       (Agent_core.Error.InvalidConfig { field = "keeper.tools.native"; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "a client default cannot declare a missing Keeper");
  let check_client declared client execution expected =
    let check_posture source = function
      | Error error -> fail (Agent_core.Error.to_string error)
      | Ok posture -> check bool source true (posture = Some expected)
    in
    run ~keeper_name client
    |> Result.map (fun resolved -> Some resolved.Keeper_native_posture.posture)
    |> check_posture "turn";
    Keeper_native_posture.surface ~runtime_id:"profile.fixture" ~keeper_name ~declared execution
    |> check_posture "tool surface"
  in
  let open Runtime_native_tools in
  List.iter (fun (declared, expected_claude) ->
    Option.iter (write_posture ~base_path ~keeper_name) declared;
    check_client declared claude_client (Runtime_execution.Claude_code claude) expected_claude;
    check_client declared codex_client (Runtime_execution.Codex_app_server codex) Native_read)
    [ None, Native_none; Some Native_none, Native_none
    ; Some Native_read, Native_read; Some Native_full, Native_read ];
  (* The on-disk declaration has since changed. Other fields of the surface
     still describe the snapshot in which no posture was declared. *)
  check bool "snapshot stays coherent" true
    (Keeper_native_posture.surface ~runtime_id:"profile.fixture" ~keeper_name ~declared:None
       (Runtime_execution.Claude_code claude) = Ok (Some Native_none))
;;

let test_native_none_fallback_helpers () =
  let write_profile ~base_path ~name ?native () =
    let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
    Fs_compat.mkdir_p (Filename.dirname path);
    let native_section =
      match native with
      | None -> ""
      | Some value -> Printf.sprintf "\n[keeper.tools]\nnative = %S\n" value
    in
    Out_channel.with_open_bin path (fun output ->
      output_string
        output
        (Printf.sprintf
           "[keeper]\ninstructions = %S\n%s"
           (name ^ " fixture instructions")
           native_section))
  in
  with_declared_keepers [ "fallback-unset" ] @@ fun ~base_path ->
  write_profile ~base_path ~name:"fallback-none" ~native:"none" ();
  write_profile ~base_path ~name:"fallback-read" ~native:"read" ();
  let accounts_dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) "accounts" in
  Runtime_account_access.For_testing.with_published
    (Runtime_account_access.Host_tool { base_path })
    (fun () ->
       let check_floor keeper_name =
         Keeper_native_posture.check_candidate ~keeper_name ~base_path ~required:None
           ~request:Runtime_account_access.Operator_call ~runtime_id:"codex.fixture"
           (Runtime_execution.Codex_app_server codex)
       in
       check bool "workspace without personal homes allows native reads" true
         (Result.is_ok (check_floor "fallback-unset"));
       Fs_compat.mkdir_p accounts_dir;
       check bool "an empty .masc/accounts still allows native reads" true
         (Result.is_ok (check_floor "fallback-unset"));
       Fs_compat.save_file (Filename.concat accounts_dir "login") "";
       let check_policy keeper_name ~may_skip =
         match check_floor keeper_name with
         | Ok () -> failf "%s was admitted despite the workspace restriction" keeper_name
         | Error (Agent_core.Error.Config (InvalidConfig { field = "keeper.tools.native"; _ })) ->
           check bool "explicit access and missing profiles stop the walk" false may_skip
         | Error other ->
           match Keeper_required_tools.of_core_error other with
           | Some { reason = Native_tools_cannot_be_disabled; _ } ->
             check bool "only a compatible declaration can skip this client" true may_skip
           | Some _ | None -> fail (Agent_core.Error.to_string other)
       in
       List.iter (check_policy ~may_skip:true) ["fallback-unset"; "fallback-none"];
       List.iter (check_policy ~may_skip:false) ["fallback-read"; "fallback-undeclared"])
;;

(* A patch that has a person or a judge decide the Keeper's calls. *)
let policies =
  [ ( "a rule"
    , fun ~enabled keeper ->
        Printf.sprintf
          {|[patch]
name = "review"
operator_authority = true
enabled = %b
[[outside_text]]
keeper = %S
writers = ["guest"]
ask = ["posts_elsewhere"]
|}
          enabled keeper )
  ; "a judge", fun ~enabled keeper -> Tool_cable_fixture.patch ~enabled ~keeper ()
  ]
;;

let test_patch_survives_a_native_posture_change () =
  let keeper_name = "patch-on-launch" in
  with_declared_keepers [keeper_name] @@ fun ~base_path ->
  let modes = Keeper_tool_approval_mode.shared () in
  let set mode =
    match Keeper_tool_approval_mode.set modes ~base_path ~keeper_name ~actor:"fixture" mode with
    | Ok _ -> () | Error detail -> fail detail
  in
  let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set previous) @@ fun () ->
  set Keeper_tool_approval_mode.Yolo;
  let check_launch label expected =
    match Keeper_native_posture.resolve ~base_path ~keeper_name
            ~posture_source:Runtime_native_tools.Declared_on_disk
            (Keeper_native_posture.claude_code claude) with
    | Ok value -> check bool label true (value.posture = expected)
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let path = Patchbay_toml.patch_file_path ~config_root ~id:"review" in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_posture ~base_path ~keeper_name Runtime_native_tools.Native_full;
  check_launch "no policy" Native_full;
  List.iter (fun (kind, policy) ->
    let patch keeper =
      Out_channel.with_open_text path (fun out -> output_string out (policy ~enabled:true keeper))
    in
    let check_launch label = check_launch (kind ^ ": " ^ label) in
    patch "somebody-else";
    check_launch "an unrelated policy" Native_full;
    patch keeper_name;
    check_launch "the client still obeys a policy after switching to full" Native_read;
    Sys.remove path;
    check_launch "the operator released the policy" Native_full)
    policies
;;

let test_approval_holds_declared_servers () =
  let keeper_name = "approval-and-mcp" in
  with_declared_keepers [keeper_name] @@ fun ~base_path ->
  let modes = Keeper_tool_approval_mode.shared () in
  let set mode =
    match Keeper_tool_approval_mode.set modes ~base_path ~keeper_name ~actor:"fixture" mode with
    | Ok _ -> () | Error detail -> fail detail
  in
  let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set previous) @@ fun () ->
  set Keeper_tool_approval_mode.Yolo;
  let declaration = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let path = Patchbay_toml.patch_file_path ~config_root ~id:"review" in
  Fs_compat.mkdir_p (Filename.dirname path);
  let resolve client =
    match Keeper_native_posture.resolve ~base_path ~keeper_name
            ~posture_source:Runtime_native_tools.Declared_on_disk client with
    | Ok value -> value
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let client = Keeper_native_posture.claude_code claude in
  check bool "Claude Code has a direct MCP path" true
    (Keeper_native_posture.supports_direct_mcp (Runtime_execution.Claude_code claude));
  check bool "Codex does not launch profile servers" false
    (Keeper_native_posture.supports_direct_mcp (Runtime_execution.Codex_app_server codex));
  List.iter (fun (kind, policy) -> List.iter (fun native ->
    let patch ~enabled keeper =
      Out_channel.with_open_text path (fun out -> output_string out (policy ~enabled keeper))
    in
    Out_channel.with_open_text declaration (fun out ->
      Printf.fprintf out {|[keeper]
instructions = "fixture"
[keeper.tools]
native = %S
[keeper.tools.mcp_servers]
docs = "https://example.org/mcp"
|} (Runtime_native_tools.to_string native));
    let expect label posture servers =
      let label = kind ^ ": " ^ label in
      let launch = resolve client in
      check bool label true (launch.posture = posture);
      check int label servers (List.length launch.mcp_servers)
    in
    let reviewed = match native with
      | Runtime_native_tools.Native_full -> Runtime_native_tools.Native_read
      | Native_read | Native_none -> native
    in
    expect "no patch" native 1;
    patch ~enabled:false keeper_name;
    expect "disabled" native 1;
    patch ~enabled:true "another";
    expect "other Keeper" native 1;
    patch ~enabled:true keeper_name;
    expect "direct MCP calls cannot be reviewed by the host" reviewed 0;
    Out_channel.with_open_text path (fun out -> output_string out "[[outside_text]\n");
    expect "unreadable rules cannot open the direct connection" reviewed 0;
    Sys.remove path;
    expect "connection returns when the policy is removed" native 1)
    [Runtime_native_tools.Native_none; Native_read; Native_full])
    policies
;;

let test_turn_uses_one_native_profile () =
  let keeper_name = "native-settings" in
  with_declared_keepers [keeper_name] @@ fun ~base_path ->
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name in
  Out_channel.with_open_text path (fun out ->
    output_string out {|[keeper]
instructions = "fixture"
sandbox_profile = "docker"
[keeper.tools]
native = "read"
[keeper.tools.mcp_servers]
docs = "https://example.org/mcp"
|});
  let resolve posture_source =
    match Keeper_native_posture.resolve ~base_path ~keeper_name ~posture_source
            (Keeper_native_posture.claude_code claude) with
    | Error error -> fail (Agent_core.Error.to_string error)
    | Ok value -> value
  in
  let first = resolve Runtime_native_tools.Declared_on_disk in
  let program = resolve (Runtime_native_tools.Program_defined Native_none) in
  write_posture ~base_path ~keeper_name Runtime_native_tools.Native_none;
  let next = resolve Runtime_native_tools.Declared_on_disk in
  check bool "earlier read remains paired with its sandbox and servers" true
    (first.posture = Native_read
     && Option.map Keeper_types_profile.sandbox_profile_to_string first.sandbox_profile
        = Some "docker"
     && List.map Runtime_external_mcp_server.name first.mcp_servers = ["docs"]);
  List.iter (fun (value : Keeper_native_posture.t) ->
    check bool "no inherited client configuration" true
      (value.posture = Native_none && value.sandbox_profile = None && value.mcp_servers = []))
    [program; next]
;;

(* #30408 review: the two refusal branches have different lifetimes, so
   their reporting cadence must differ. [full] under a non-yolo approval
   mode is turn state — publish every affected turn. [none] on a client
   without a disable switch is a static profile-vs-assignment
   contradiction — publish once per process per (keeper, client) pair,
   then go quiet until a resolution honors the declaration. *)
let test_static_contradiction_reports_once_until_rearmed () =
  with_declared_keepers
    [ "rfc0390-full-auto-per-turn"; "rfc0390-none-codex-static" ]
  @@ fun ~base_path ->
  (* The Event_bus needs a running Eio scheduler; the heartbeat
     integration tests wrap bus setup in Eio_main.run the same way. *)
  Eio_main.run @@ fun _env ->
  (* One persistent subscription for the whole case: events published
     between drains queue in its buffer instead of being lost with no
     subscriber attached. *)
  let bus = Agent_core.Event_bus.create () in
  Event_bus_slots.set_masc bus;
  let subscription =
    Masc.Runtime_event_bus.subscribe
      ~capacity:32
      ~overflow:Agent_core.Event_bus.Drop_oldest
      ~purpose:"rfc0390-static-contradiction-test"
      bus
  in
  let drained_native_posture_events () =
    (* Publish routes through a fiber-owned queue; yield once so the
       pending deliveries reach the subscriber before the drain. *)
    Eio.Fiber.yield ();
    List.filter_map
      (fun (event : Agent_core.Event_bus.event) ->
        match event.Agent_core.Event_bus.payload with
        | Agent_core.Event_bus.Custom
            ("masc.keeper.native_posture_degraded", payload) -> Some payload
        | _ -> None)
      (Masc.Runtime_event_bus.drain subscription)
  in
  (* Counting the events proves they were sent; this reads what they say. The
     claim the degradation makes is that an operator can see which posture was
     asked for and which one runs, so those two fields are what a regression
     would quietly empty while the count stayed right. *)
  let posture_pair payload =
    let field name =
      match payload with
      | `Assoc fields ->
        (match List.assoc_opt name fields with
         | Some (`String value) -> value
         | Some _ | None -> failf "native posture event has no string %S" name)
      | _ -> failf "native posture event payload is not an object"
    in
    field "declared", field "effective"
  in
  let run ~keeper_name client =
    match Keeper_native_posture.resolve ~base_path ~keeper_name
            ~posture_source:Runtime_native_tools.Declared_on_disk client with
    | Ok _ -> ()
    | Error detail -> fail (Agent_core.Error.to_string detail)
  in
  let full = "rfc0390-full-auto-per-turn" in
  let none = "rfc0390-none-codex-static" in
  let run_claude () = run ~keeper_name:full (Keeper_native_posture.claude_code claude) in
  let run_codex () = run ~keeper_name:none (Keeper_native_posture.codex codex) in
  write_posture ~base_path ~keeper_name:full Runtime_native_tools.Native_full;
  write_posture ~base_path ~keeper_name:none Runtime_native_tools.Native_none;
  let project keeper_name declared execution =
    match Keeper_native_posture.surface ~runtime_id:"profile.fixture" ~keeper_name ~declared:(Some declared) execution with
    | Ok (Some Native_read) -> ()
    | Ok _ -> fail "expected a native read surface"
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  project full Native_full (Runtime_execution.Claude_code claude);
  project none Native_none (Runtime_execution.Codex_app_server codex);
  check int "surface reads emit no turn events" 0 (List.length (drained_native_posture_events ()));
  run_claude ();
  run_claude ();
  let full_events = drained_native_posture_events () in
  check int "full under Auto publishes per turn" 2 (List.length full_events);
  List.iter
    (fun payload ->
      let declared, effective = posture_pair payload in
      check string "the event names the posture that was declared" "full" declared;
      check string "the event names the posture that runs" "read" effective)
    full_events;
  (* [none] on Codex: static contradiction, four turns -> one event. *)
  for _ = 1 to 4 do run_codex () done;
  check int "static none contradiction publishes once" 1
    (List.length (drained_native_posture_events ()));
  project none Native_read (Runtime_execution.Codex_app_server codex);
  run_codex ();
  check int "a read cannot re-arm a contradiction" 0 (List.length (drained_native_posture_events ()));
  write_posture ~base_path ~keeper_name:none Runtime_native_tools.Native_read;
  run_codex ();
  check int "honoring resolution publishes nothing" 0
    (List.length (drained_native_posture_events ()));
  write_posture ~base_path ~keeper_name:none Runtime_native_tools.Native_none;
  run_codex ();
  run_codex ();
  check int "re-armed static contradiction publishes once again" 1
    (List.length (drained_native_posture_events ()));
  Masc.Runtime_event_bus.unsubscribe bus subscription
;;

let test_extra_outside_context_is_rejected_fail_closed () =
  let hooks =
    { Agent_core.Hooks.empty with
      before_turn_params =
        Some
          (function
            | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
              Agent_core.Hooks.AdjustParams
                { current_params with
                  extra_outside_context = Some "## Active goals\n- unprojected outside text"
                }
            | _ -> Agent_core.Hooks.Continue)
    }
  in
  let result =
    Host.prepare_turn ~composed_context:None
      ~runtime_label:"Fixture"
      ~keeper_name:"outside-context-fixture"
      ~turn_count:1
      ~system_prompt:"SYS"
      ~tools:[]
      ~initial_messages:[ msg Agent_core.Types.User "history" ]
      ~model_input_projection:None
      ~hooks:(Some hooks)
      ~configured_reasoning_effort:None
  in
  match result with
  | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field = "extra_outside_context"; _ })) ->
    ()
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok _ -> fail "official-client prepare_turn silently accepted extra_outside_context"
;;

let test_unsupported_choice_refuses_before_projection () =
  let projected = ref false in
  let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (function
    | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
      Agent_core.Hooks.AdjustParams {current_params with tool_choice=Some Agent_core.Types.Any}
    | _ -> Agent_core.Hooks.Continue)} in
  let result = Host.prepare_turn ~composed_context:None ~runtime_label:"Fixture" ~keeper_name:"choice-fixture"
    ~turn_count:1 ~system_prompt:"SYS" ~tools:[] ~initial_messages:[]
    ~model_input_projection:(Some (fun ~tools:_ messages -> projected:=true;Ok messages))
    ~hooks:(Some hooks) ~configured_reasoning_effort:None in
  (match result with
   | Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig {field="tool_choice";_})) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "forced choice was admitted");
  check bool "refused tool choice cannot enter a materializing projection" false !projected
;;

let suites =
  [ ( "prepared tool authority"
    , [ test_case "unsupported choice refuses before projection" `Quick
            test_unsupported_choice_refuses_before_projection
      ; test_case "extra_outside_context is rejected fail-closed" `Quick
            test_extra_outside_context_is_rejected_fail_closed
      ] )
  ; ( "native posture admission"
    , [ test_case
            "full requires yolo"
            `Quick
            test_native_full_requires_yolo
      ; test_case
            "none needs client support"
            `Quick
            test_native_none_needs_client_support
      ; test_case
            "read is admitted under Auto"
            `Quick
            test_native_read_is_effect_free_and_admitted
      ; test_case
            "required none never degrades"
            `Quick
            test_required_native_none_never_degrades
      ; test_case
            "native posture follows the profile and execution owner"
            `Quick
            test_native_surface_and_run_agree
      ; test_case "a patch still holds after a profile change" `Quick
            test_patch_survives_a_native_posture_change
      ; test_case "direct MCP follows the active Keeper review policy" `Quick
            test_approval_holds_declared_servers
      ; test_case "one declaration for native posture, sandbox and MCP" `Quick
            test_turn_uses_one_native_profile
      ; test_case
            "static contradiction reports once until re-armed"
            `Quick
            test_static_contradiction_reports_once_until_rearmed
      ; test_case
            "native=none fallback helpers reflect accounts and profile"
            `Quick
            test_native_none_fallback_helpers
      ] )
  ; ( "reasoning effort"
    , [ test_case
            "absent controls are omitted"
            `Quick
            test_absent_controls_are_omitted
      ; test_case
            "explicit efforts are preserved"
            `Quick
            test_explicit_efforts_are_preserved
      ; test_case
            "generic toggle is rejected"
            `Quick
            test_generic_toggle_is_rejected
      ] )
  ]
