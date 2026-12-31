open Alcotest
open Masc
open Test_keeper_turn_up_args_fixture

let test_resolve_mention_targets_uses_fallback_when_absent () =
  check
    (list string)
    "fallback targets"
    [ "existing" ]
    (Keeper_turn_up_args.resolve_mention_targets
       ~mention_targets_opt:None
       ~fallback_targets:[ "existing" ]
       ~name:"keeper-a")

let test_resolve_mention_targets_preserves_explicit_clear () =
  check
    (list string)
    "explicit clear"
    []
    (Keeper_turn_up_args.resolve_mention_targets
       ~mention_targets_opt:(Some [])
       ~fallback_targets:[ "existing" ]
       ~name:"keeper-a")

let test_resolve_mention_targets_normalizes_explicit_values () =
  check
    (list string)
    "deduped explicit targets"
    [ "alpha"; "beta" ]
    (Keeper_turn_up_args.resolve_mention_targets
       ~mention_targets_opt:(Some [ " alpha "; ""; "beta"; "alpha" ])
       ~fallback_targets:[ "existing" ]
       ~name:"keeper-a")

let test_resolve_board_interests_uses_fallback_when_absent () =
  check
    (list string)
    "fallback interests"
    [ "MASC runtime" ]
    (Keeper_turn_up_args.resolve_board_interests
       ~board_interests_opt:None
       ~fallback_interests:[ " MASC runtime "; "MASC runtime" ])

let test_resolve_board_interests_preserves_explicit_clear () =
  check
    (list string)
    "explicit clear"
    []
    (Keeper_turn_up_args.resolve_board_interests
       ~board_interests_opt:(Some [])
       ~fallback_interests:[ "MASC runtime" ])

let test_resolve_board_interests_normalizes_explicit_values () =
  check
    (list string)
    "canonical interests"
    [ "Board"; "Memory" ]
    (Keeper_turn_up_args.resolve_board_interests
       ~board_interests_opt:(Some [ " Memory "; ""; "Board"; "Memory" ])
       ~fallback_interests:[ "ignored" ])

let override_json value = `Assoc [ "max_context_override", value ]

let test_parse_max_context_override () =
  let open Keeper_manifest_patch in
  let edit = testable
      (fun fmt -> function
        | Keep -> Format.pp_print_string fmt "Keep"
        | Clear -> Format.pp_print_string fmt "Clear"
        | Store n -> Format.fprintf fmt "Store %d" n)
      ( = ) in
  let check_ok label expected value =
    match Keeper_turn_up_args.parse_max_context_override (override_json value) with
    | Ok actual -> check edit label expected actual
    | Error error -> failf "%s: %s" label error
  in
  let check_error label value =
    match Keeper_turn_up_args.parse_max_context_override (override_json value) with
    | Error _ -> ()
    | Ok _ -> failf "%s unexpectedly accepted" label
  in
  (match Keeper_turn_up_args.parse_max_context_override (`Assoc []) with
   | Ok actual -> check edit "omission retains the current override" Keep actual
   | Error detail -> fail detail);
  check_ok "positive exact" (Store 128_001) (`Int 128_001);
  check_ok "zero clears" Clear (`Int 0);
  check_ok "null clears" Clear `Null;
  check_error "negative" (`Int (-1));
  check_error "fraction" (`Float 3.9);
  check_error "overflow" (`Intlit "999999999999999999999999")

let test_runtime_json_rejects_toml_owned_max_context_override () =
  let parse value =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "override-fixture"; "max_context_override", value ])
  in
  List.iter
    (fun value ->
      match parse value with
      | Error _ -> ()
      | Ok _ -> fail "TOML-owned max_context_override leaked into runtime JSON")
    [ `Int 128_001
    ; `Null
    ; `Int 0
    ; `Int (-1)
    ; `Float 3.9
    ; `Intlit "999999999999999999999999"
    ]

let test_tools_patch_round_trips_and_rejects_invalid_values () =
  with_persisting_context @@ fun ctx ->
  let name = "tools-persist-fixture" in
  let base_meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name
           ; "instructions", `String "fixture instructions"
           ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parse json = parse_stating_a_profile ctx json in
  let parse_or_fail json =
    match parse json with
    | Ok parsed -> parsed
    | Error result ->
      failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let persist parsed (meta : Keeper_meta_contract.keeper_meta) =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:(current_revision_exn ctx.config meta.name)
        ~config:ctx.config
        ~parsed
        ~meta
        ()
    with
    | Ok { value = (_ : Keeper_turn_up_config_persistence.outcome); _ } -> ()
    | Error error ->
      failf "persist: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let read_back () =
    match
      Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
        ~base_path:ctx.config.base_path
        name
    with
    | Ok defaults -> defaults
    | Error error ->
      failf "read back: %s"
        (Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  List.iter
    (fun posture ->
       let parsed =
         parse_or_fail
           (`Assoc
              [ "name", `String name
              ; "instructions", `String "fixture instructions"
              ; ( "tools"
                , `Assoc
                    [ "native", `String posture ] )
              ])
       in
       let meta = base_meta in
       persist parsed meta;
       let defaults = read_back () in
       check (option string)
         (Printf.sprintf "native %s round-trip" posture)
         (Some posture)
         (Option.map Runtime_native_tools.to_string
            defaults.native_tool_posture))
    [ "none"; "read"; "full" ];
  let clear =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "tools", `Assoc [ "native", `Null ]
         ])
  in
  persist clear base_meta;
  let cleared = read_back () in
  check (option string) "native null clears" None
    (Option.map Runtime_native_tools.to_string cleared.native_tool_posture);
  List.iter
    (fun (label, tools) ->
       match parse (`Assoc [ "name", `String name; "tools", tools ]) with
       | Error _ -> ()
       | Ok _ -> failf "%s was accepted" label)
    [ "invalid native", `Assoc [ "native", `String "yolo" ]
    ; "unknown group", `Assoc [ "groups", `List [ `String "filesystem" ] ]
    ; "unknown tools field", `Assoc [ "posture", `String "read" ]
    ];
  (* tools.masc_enabled tri-state persistence and validation *)
  let disable =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "instructions", `String "fixture instructions"
         ; "tools", `Assoc [ "masc_enabled", `Bool false ]
         ])
  in
  check bool "an explicit false is stored" true
    (disable.patch.masc_tools_enabled = Keeper_manifest_patch.Store false);
  persist disable base_meta;
  let disabled_defaults = read_back () in
  check (option bool) "masc_enabled false round-trip" (Some false) disabled_defaults.masc_tools_enabled;
  let enable =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "tools", `Assoc [ "masc_enabled", `Bool true ]
         ])
  in
  persist enable base_meta;
  let enabled_defaults = read_back () in
  check (option bool) "masc_enabled true round-trip" (Some true) enabled_defaults.masc_tools_enabled;
  let clear_masc =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "tools", `Assoc [ "masc_enabled", `Null ]
         ])
  in
  persist clear_masc base_meta;
  let cleared_masc = read_back () in
  check (option bool) "masc_enabled null clears" None cleared_masc.masc_tools_enabled;
  (match parse (`Assoc [ "name", `String name; "tools", `Assoc [ "masc_enabled", `String "no" ] ]) with
   | Error _ -> ()
   | Ok _ -> failf "non-bool masc_enabled was accepted")
;;

let test_skills_names_patch_round_trips_three_states () =
  with_persisting_context @@ fun ctx ->
  let name = "skills-persist-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
           [ "name", `String name
           ; "instructions", `String "fixture instructions"
           ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parse_or_fail json =
    match parse_stating_a_profile ctx json with
    | Ok parsed -> parsed
    | Error result -> failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let persist parsed =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:(current_revision_exn ctx.config meta.name)
        ~config:ctx.config
        ~parsed
        ~meta
        ()
    with
    | Ok { value = (_ : Keeper_turn_up_config_persistence.outcome); _ } -> ()
    | Error error ->
      failf "persist: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let read_back () =
    match
      Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
        ~base_path:ctx.config.base_path
        name
    with
    | Ok defaults -> defaults.skill_names
    | Error error ->
      failf "read back: %s" (Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  persist
    (parse_or_fail
       (`Assoc
          [ "name", `String name
          ; "instructions", `String "fixture instructions"
          ; ( "skills"
            , `Assoc
                [ "names", `List [ `String "guide"; `String "Guide"; `String "guide" ] ] )
          ]));
  check (option (list string)) "exact names round-trip" (Some [ "guide"; "Guide" ]) (read_back ());
  persist
    (parse_or_fail
       (`Assoc [ "name", `String name; "skills", `Assoc [ "names", `List [] ] ]));
  check (option (list string)) "explicit empty round-trips" (Some []) (read_back ());
  persist
    (parse_or_fail
       (`Assoc [ "name", `String name; "skills", `Assoc [] ]));
  check (option (list string)) "empty skills patch clears to absent" None (read_back ())
;;

let write_keeper_toml (ctx : _ Keeper_types_profile.context) name content =
  let dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:ctx.config.base_path
  in
  Fs_compat.mkdir_p dir;
  let path = Filename.concat dir (name ^ ".toml") in
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content);
  path
;;

(* #39373: a keeper TOML the current build refuses (here: a pre-hard-cut
   sandbox_image) must stay repairable through the API. A patch carrying a
   valid replacement proceeds on the merged file instead of being refused
   with the current file's defect. The patch states no profile: the merged
   defaults still carry the file's unpatched fields. *)
let test_parse_repairs_a_broken_toml_image () =
  with_test_context @@ fun ctx ->
  let name = "repair-me" in
  let _path =
    write_keeper_toml ctx name
      {|[keeper]
name = "repair-me"
instructions = "fixture instructions"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
|}
  in
  match
    Keeper_turn_up_args.parse
      ~docker_preflight:no_daemon_in_this_suite
      ctx
      (`Assoc [ "name", `String name; "sandbox_image", `String "ocaml" ])
  with
  | Error result ->
    failf "repairing patch was refused: %s" (Keeper_types_profile.tool_result_body result)
  | Ok parsed ->
    check bool "merged image is the patch" true
      (parsed.profile_defaults.sandbox_image = Some "ocaml");
    check bool "merged profile comes from the file" true
      (parsed.profile_defaults.sandbox_profile = Some Keeper_types_profile_sandbox.Docker);
    check bool "patch stated no profile" true (parsed.patch.sandbox_profile = None)
;;

(* The same broken file with a patch that repairs nothing is still refused,
   naming the file's defect -- recovery changes nothing when the end state
   is still broken. *)
let test_parse_still_refuses_an_unrepaired_toml () =
  with_test_context @@ fun ctx ->
  let name = "unrepaired" in
  let _path =
    write_keeper_toml ctx name
      {|[keeper]
name = "unrepaired"
instructions = "fixture instructions"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
|}
  in
  match
    Keeper_turn_up_args.parse
      ~docker_preflight:no_daemon_in_this_suite
      ctx
      (`Assoc [ "name", `String name ])
  with
  | Ok _ -> fail "an unrepaired broken TOML must still be refused"
  | Error result ->
    check bool "refusal names the file defect" true
      (contains "sandbox_image" (Keeper_types_profile.tool_result_body result))
;;

(* A patch that repairs one of two broken fields is refused naming the
   remaining defect -- never the stale defect it already repairs -- so
   iterative repair converges instead of repeating the same refusal. *)
let test_parse_names_the_remaining_defect () =
  with_test_context @@ fun ctx ->
  let name = "two-defects" in
  let _path =
    write_keeper_toml ctx name
      {|[keeper]
name = "two-defects"
instructions = "fixture instructions"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
network_mode = "bogus"
|}
  in
  match
    Keeper_turn_up_args.parse
      ~docker_preflight:no_daemon_in_this_suite
      ctx
      (`Assoc [ "name", `String name; "sandbox_image", `String "ocaml" ])
  with
  | Ok _ -> fail "a still-broken merged file must be refused"
  | Error result ->
    let body = Keeper_types_profile.tool_result_body result in
    check bool "refusal names the remaining defect" true (contains "network_mode" body);
    check bool "refusal no longer names the repaired image" true
      (not (contains "masc-keeper-sandbox:local" body))
;;

(* Unit level: the merged assessment returns repaired defaults while its
   snapshot still hashes the bytes on disk, and an empty edit list behaves
   exactly like the strict load. *)
let test_or_merged_assesses_the_patch () =
  with_test_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let name = "or-merged" in
  let current =
    {|[keeper]
name = "or-merged"
instructions = "fixture instructions"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
|}
  in
  let _path = write_keeper_toml ctx name current in
  let edits =
    [ "sandbox_image"
    , Keeper_toml_loader.Set (Keeper_toml_loader.Toml_string "ocaml")
    ]
  in
  (match
     Keeper_types_profile.load_declarative_materialization_defaults_or_merged
       ~base_path
       ~name
       ~toml_edits:edits
   with
   | Error error ->
     failf "merged assessment failed: %s"
       (Keeper_types_profile.keeper_toml_load_error_to_string error)
   | Ok { profile_defaults; manifest_snapshot } ->
     check bool "merged image repaired" true
       (profile_defaults.sandbox_image = Some "ocaml");
     check bool "merged profile intact" true
       (profile_defaults.sandbox_profile = Some Keeper_types_profile_sandbox.Docker);
     (match manifest_snapshot with
      | Keeper_types_profile.Declarative_manifest_missing ->
        fail "merged snapshot must record the manifest on disk"
      | Keeper_types_profile.Declarative_manifest_present { sha256; _ } ->
        check string "snapshot hashes the disk bytes"
          (Agent_core_sha256.hex current)
          sha256));
  match
    Keeper_types_profile.load_declarative_materialization_defaults_or_merged
      ~base_path
      ~name
      ~toml_edits:[]
  with
  | Ok _ -> fail "an empty edit list must not repair a broken file"
  | Error _ -> ()
;;

let test_repair_checks_the_final_edits_on_the_same_bytes () =
  with_test_context @@ fun ctx ->
  let base_path = ctx.config.Workspace.base_path in
  let name = "final-repair" in
  let current =
    {|[keeper]
name = "final-repair"
instructions = "original"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
|}
  in
  let path = write_keeper_toml ctx name current in
  let module Patch = Keeper_manifest_patch in
  let requested = { Patch.empty with sandbox_image = Patch.Store "ocaml" } in
  let defaults =
    { Patch.empty with
      masc_tools_enabled = Patch.Store false
    ; native_tool_posture = Patch.Store Runtime_native_tools.Native_none
    }
  in
  let require = function
    | Ok value -> value
    | Error error -> fail (Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  let assessment =
    require (Keeper_types_profile.assess_declarative_materialization ~base_path ~name
               ~toml_edits:(Patch.edits requested))
  in
  let initial = assessment.provisional in
  check (option bool) "no implicit default before policy" None initial.profile_defaults.masc_tools_enabled;
  (* The preview is not a new base. The final edits still need the repair. *)
  check bool "a final proposal missing the repair is refused" true
    (Result.is_error (assessment.finish_repair (Patch.edits defaults)));
  let concurrent = "[keeper]\nname = 'final-repair'\ninstructions = 'another writer'\n" in
  ignore (write_keeper_toml ctx name concurrent);
  let final = { defaults with sandbox_image = requested.sandbox_image } in
  let assessed = require (assessment.finish_repair (Patch.edits final)) in
  check (option bool) "restrictive MASC default assessed" (Some false)
    assessed.profile_defaults.masc_tools_enabled;
  check bool "restrictive native default assessed" true
    (assessed.profile_defaults.native_tool_posture = Some Runtime_native_tools.Native_none);
  check (option string) "original instructions retained" (Some "original")
    assessed.profile_defaults.instructions;
  check bool "the original revision is the commit precondition" true
    (initial.manifest_snapshot = assessed.manifest_snapshot);
  check string "assessment leaves the other writer alone" concurrent
    (In_channel.with_open_bin path In_channel.input_all)
;;

(* End to end: the commit writes the assessed merge -- the repaired bytes on
   disk pass the same strict load, so assessment and write cannot disagree. *)
let test_commit_writes_the_assessed_merge () =
  with_persisting_context @@ fun ctx ->
  let name = "commit-merge" in
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path
      ~base_path:ctx.config.base_path
  in
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Fs_compat.save_file runtime_path
    (Masc_test_deps.with_a_model
       (Fs_compat.load_file (Masc_test_deps.source_path "config/runtime.toml")));
  let path =
    write_keeper_toml ctx name
      {|[keeper]
name = "commit-merge"
instructions = "fixture instructions"
sandbox_profile = "docker"
sandbox_image = "masc-keeper-sandbox:local"
|}
  in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String name; "instructions", `String "fixture instructions" ])
    with
    | Ok meta -> meta
    | Error error -> failf "meta fixture: %s" error
  in
  let parsed =
    match
      Keeper_turn_up_args.parse
        ~docker_preflight:no_daemon_in_this_suite
        ctx
        (`Assoc [ "name", `String name; "sandbox_image", `String "ocaml" ])
    with
    | Ok parsed -> parsed
    | Error result ->
      failf "repairing patch was refused: %s" (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.persist
       ~expected_revision:(current_revision_exn ctx.config name)
       ~config:ctx.config
       ~parsed
       ~meta
       ()
   with
   | Ok _ -> ()
   | Error error ->
     failf "commit: %s" (Keeper_turn_up_config_persistence.error_to_string error));
  let written = Fs_compat.load_file path in
  (match Keeper_types_profile.materialization_defaults_of_content ~path written with
   | Error error ->
     failf "written file fails strict load: %s"
       (Keeper_types_profile.keeper_toml_load_error_to_string error)
   | Ok defaults ->
     check bool "written image repaired" true
       (defaults.sandbox_image = Some "ocaml");
     check bool "written profile intact" true
       (defaults.sandbox_profile = Some Keeper_types_profile_sandbox.Docker))
;;

(* [masc_keeper_up] writes the whole file again and has no argument for this switch. *)
let test_keeper_up_keeps_the_mac_apps_switch () =
  with_persisting_context @@ fun ctx ->
  let name = "mac-apps-switch" in
  ignore
    (write_keeper_toml ctx name
       {|[keeper]
instructions = "Look after the desk."
sandbox_profile = "docker"
sandbox_image = "base"
[keeper.tools]
mac_apps = true
|});
  let instructions = "Look after the door." in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Ok meta -> { meta with instructions }
    | Error error -> failf "meta fixture: %s" error
  in
  let parsed =
    match
      parse_stating_a_profile ctx
        (`Assoc [ "name", `String name; "instructions", `String instructions ])
    with
    | Ok parsed -> parsed
    | Error result -> failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  (match
     Keeper_turn_up_config_persistence.persist
       ~expected_revision:(current_revision_exn ctx.config name)
       ~config:ctx.config
       ~parsed
       ~meta
       ()
   with
   | Ok _ -> ()
   | Error error ->
     failf "persist: %s" (Keeper_turn_up_config_persistence.error_to_string error));
  match
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path:ctx.config.base_path
      name
  with
  | Ok defaults ->
    check (option string) "the file was written" (Some instructions) defaults.instructions;
    check (option bool) "with its switch" (Some true) defaults.mac_apps
  | Error error ->
    failf "read back: %s" (Keeper_types_profile.keeper_toml_load_error_to_string error)
;;

(* [instructions] is free text, so [parse] checks only its shape. A non-string
   used to read as absent and leave the TOML's instructions in place; it is
   refused now. The empty string still reads as absent. *)
let test_parse_refuses_non_string_instructions () =
  with_test_context @@ fun ctx ->
  let parse value =
    parse_stating_a_profile ctx
      (`Assoc [ "name", `String "instructions-shape"; "instructions", value ])
  in
  List.iter
    (fun value ->
       match parse value with
       | Ok _ -> fail "a non-string instructions must not be read as absent"
       | Error result ->
         check bool "the refusal says instructions must be a string" true
           (contains "instructions must be a string"
              (Keeper_types_profile.tool_result_body result)))
    [ `Null; `Int 1; `List [] ];
  match parse (`String "") with
  | Ok parsed ->
    check (option string) "the empty string reads as absent" None parsed.patch.instructions
  | Error result -> fail (Keeper_types_profile.tool_result_body result)
;;

(* task-895: parse used to read its fields and silently drop the rest — a
   caller sending merge_existing / keep_warm / stash_untracked watched the
   field vanish with no error. The gate must reject every key the parse body
   does not consume, and the known set must stay derived from that body,
   not from a stale schema list. *)
let test_parse_rejects_unknown_keys () =
  with_test_context @@ fun ctx ->
  List.iter
    (fun (label, field) ->
       match
         parse_stating_a_profile ctx
           (`Assoc [ "name", `String "unknown-args-fixture"; field ])
       with
       | Error result ->
         check bool (label ^ " rejected as unknown") true
           (contains "[turn_up_arg_unknown] unknown keeper_up argument(s):"
              (Keeper_types_profile.tool_result_body result))
       | Ok _ -> failf "%s was silently accepted" label)
    [ "merge_existing", ("merge_existing", `Bool true)
    ; "keep_warm", ("keep_warm", `Bool false)
    ; "stash_untracked", ("stash_untracked", `String "yes")
    ; "handler-only creation control", ("create_only", `Bool true)
    ];
  check (list string) "known set is exactly the parse-consumed keys"
    (List.sort String.compare
       [ "name"; "runtime_id"; "activation_mode"; "group"; "mention_targets"
       ; "board_interests"
       ; "max_context_override"; "sandbox_profile"; "sandbox_image"
       ; "microvm_backend"; "remote_endpoint"; "network_mode"; "egress_allow"; "tools"; "skills"
       ; "instructions"
       ])
    (List.sort String.compare Keeper_turn_up_args.known_turn_up_args);
  (match
     parse_stating_a_profile ctx
       (`Assoc
          [ "name", `String "unknown-args-fixture"
          ; "zzz_late", `Bool true
          ; "aaa_early", `Bool true
          ])
   with
   | Error result ->
     let body = Keeper_types_profile.tool_result_body result in
     check bool "every unknown key is named" true
       (contains "aaa_early" body && contains "zzz_late" body)
   | Ok _ -> fail "multiple unknown keys were silently accepted");
  (match
     parse_stating_a_profile ctx
       (`Assoc
          [ "name", `String "unknown-args-fixture"
          (* The tool schema defaults this to "docker"; [parse] is called
             directly here, so the fixture states what the schema would. *)
          ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
          ; "instructions", `String "still fine"
          ])
   with
   | Ok _ -> ()
   | Error result ->
     failf "known key rejected: %s"
       (Keeper_types_profile.tool_result_body result))

let test_sandbox_image_persistence () =
  with_persisting_context @@ fun ctx ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let name = "image-persistence" in
  let meta = match Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String name]) with
    | Ok meta -> { meta with sandbox_profile = Keeper_types_profile_sandbox.Docker }
    | Error error -> fail error in
  let apply fields =
    let parsed = match parse_stating_a_profile ctx
        (`Assoc (("name", `String name) :: ("sandbox_profile", `String "docker") :: fields)) with
      | Ok parsed -> parsed
      | Error result -> fail (Keeper_types_profile.tool_result_body result) in
    let instructions = match parsed.instructions_opt with
      | Some instructions -> instructions
      | None -> fail "image fixture did not resolve Keeper instructions" in
    let meta = { meta with instructions;
      sandbox_image = parsed.profile_defaults.sandbox_image } in
    (match Keeper_turn_up_config_persistence.persist
       ~expected_revision:(current_revision_exn ctx.config name)
       ~config:ctx.config ~parsed ~meta () with
     | Ok _ -> () | Error e -> fail (Keeper_turn_up_config_persistence.error_to_string e));
    match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path:ctx.config.base_path name with
    | Ok defaults -> defaults.sandbox_image
    | Error e -> fail (Keeper_types_profile.keeper_toml_load_error_to_string e) in
  check (option string) "image set on disk" (Some "base")
    (apply ["instructions", `String "image fixture instructions";
            "sandbox_image", `String "base"]);
  check (option string) "omission retains image" (Some "base")
    (apply ["instructions", `String "new instructions"]);
  check (option string) "image replacement materializes" (Some "ocaml")
    (apply ["sandbox_image", `String "ocaml"]);
  (* A docker Keeper cannot drop its image (#37523): the explicit clear is
     refused before anything is written, and the stored image stays. *)
  (match parse_stating_a_profile ctx
      (`Assoc [ "name", `String name; "sandbox_profile", `String "docker"
              ; "sandbox_image", `Null ]) with
   | Error result ->
     check bool "the refusal names the missing image" true
       (contains "sandbox_image is required"
          (Keeper_types_profile.tool_result_body result))
   | Ok _ -> fail "clearing a docker Keeper's image was accepted");
  (match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
     ~base_path:ctx.config.base_path name with
   | Ok defaults ->
     check (option string) "refused clear keeps the stored image"
       (Some "ocaml") defaults.sandbox_image
   | Error e -> fail (Keeper_types_profile.keeper_toml_load_error_to_string e));
  List.iter (fun image ->
    match parse_stating_a_profile ctx (`Assoc ["name", `String name; "sandbox_image", image]) with
    | Error _ -> () | Ok _ -> fail "invalid image accepted") [`String " "; `Int 1; `Bool true]
;;

let suites =
  [ ( "mention_targets"
    , [ test_case "sandbox image set omit replace and clear" `Quick test_sandbox_image_persistence
      ; test_case
            "absent mention_targets uses fallback"
            `Quick
            test_resolve_mention_targets_uses_fallback_when_absent
      ; test_case
            "explicit empty mention_targets clears"
            `Quick
            test_resolve_mention_targets_preserves_explicit_clear
      ; test_case
            "explicit mention_targets normalize and dedupe"
            `Quick
            test_resolve_mention_targets_normalizes_explicit_values
      ; test_case
            "absent board_interests uses fallback"
            `Quick
            test_resolve_board_interests_uses_fallback_when_absent
      ; test_case
            "explicit empty board_interests clears"
            `Quick
            test_resolve_board_interests_preserves_explicit_clear
      ; test_case
            "board_interests are canonical"
            `Quick
            test_resolve_board_interests_normalizes_explicit_values
      ] )
  ; ( "broken_toml_recovery"
    , [ test_case
            "a patch repairing a refused TOML proceeds on the merged file"
            `Quick
            test_parse_repairs_a_broken_toml_image
      ; test_case
            "an unrepaired TOML is still refused"
            `Quick
            test_parse_still_refuses_an_unrepaired_toml
      ; test_case
            "a partial repair names the remaining defect"
            `Quick
            test_parse_names_the_remaining_defect
      ; test_case
            "merged assessment snapshots the disk bytes"
            `Quick
            test_or_merged_assesses_the_patch
      ; test_case
            "final policy edits are checked against the original bytes"
            `Quick
            test_repair_checks_the_final_edits_on_the_same_bytes
      ; test_case
            "commit writes the assessed merge"
            `Quick
            test_commit_writes_the_assessed_merge
      ] )
  ; ( "unknown_keys"
    , [ test_case
            "unknown arguments are rejected, not silently dropped"
            `Quick
            test_parse_rejects_unknown_keys
      ; test_case "non-string instructions are refused" `Quick
            test_parse_refuses_non_string_instructions
      ] )
  ; ( "max_context_override"
    , [ test_case "request values are exact or rejected" `Quick test_parse_max_context_override
      ; test_case "runtime JSON rejects TOML-owned field" `Quick
            test_runtime_json_rejects_toml_owned_max_context_override
      ] )
  ; ( "tools"
    , [ test_case
            "groups/native round-trip, clear, and invalid rejection"
            `Quick
            test_tools_patch_round_trips_and_rejects_invalid_values
      ; test_case "the Mac apps switch stays in the file" `Quick
            test_keeper_up_keeps_the_mac_apps_switch
      ] )
  ; ( "skills"
    , [ test_case
            "names round-trip absent, empty, and exact values"
            `Quick
            test_skills_names_patch_round_trips_three_states
      ] )
  ]
