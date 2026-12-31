open Alcotest
open Masc
open Test_keeper_turn_up_args_fixture

let test_new_workspace_only () =
  with_test_context @@ fun ctx ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let dir = Filename.concat ctx.config.base_path ".masc/config" in
  Fs_compat.mkdir_p (Filename.concat dir "keepers");
  let write file text =
    Out_channel.with_open_bin (Filename.concat dir file) (fun out -> output_string out text)
  in
  write "runtime.toml" {|
[exec.ssh.endpoints.pool]
host = "127.0.0.1"
user = "worker"
remote_root = "/masc-work"
workspace_pool = "firecracker"
default_for_new_keepers = true
[exec.ssh.endpoints.lab]
host = "lab.example"
user = "lab"
remote_root = "/srv/lab"
|};
  let parse ~create_only name fields =
    Keeper_turn_up_args.parse ~create_only ctx
      (`Assoc (("name", `String name) :: ("instructions", `String "Work locally.") :: fields))
  in
  let patch = function
    | Ok (p : Keeper_turn_up_args.parsed_args) -> p.patch
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let fresh = patch (parse ~create_only:true "fresh" []) in
  check bool "installed pool is persisted" true
    (fresh.sandbox_profile = Some Remote_ssh
     && fresh.remote_endpoint = Store "pool" && fresh.network_mode = Some Network_inherit);
  check bool "upsert still requires a profile" true
    (Result.is_error (parse ~create_only:false "other" []));
  let explicit = patch (parse ~create_only:true "explicit"
    [ "sandbox_profile", `String "remote_ssh"; "remote_endpoint", `String "lab" ]) in
  check bool "explicit selection wins" true (explicit.remote_endpoint = Store "lab");
  check bool "partial options cannot borrow the default" true
    (Result.is_error (parse ~create_only:true "partial" [ "network_mode", `String "none" ]));
  write "keepers/existing.toml" {|
[keeper]
sandbox_profile = "remote_ssh"
remote_endpoint = "lab"
network_mode = "inherit"
instructions = "Existing role."
|};
  let old = patch (parse ~create_only:true "existing" []) in
  check bool "no replacement ahead of existing-name admission" true
    (old.remote_endpoint = Keep && old.sandbox_profile = None)
;;

let test_remote_endpoint_validation () =
  with_test_context @@ fun ctx ->
  let preflight_key = "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" in
  let previous_preflight = Sys.getenv_opt preflight_key in
  Unix.putenv preflight_key "false";
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv preflight_key (Option.value previous_preflight ~default:""))
  @@ fun () ->
  (* The resolver reads .masc/config/runtime.toml — the path the
     live layout uses — not the .masc root this fixture used to write to. *)
  let masc_dir = Filename.concat ctx.config.base_path ".masc" in
  let config_dir = Filename.concat masc_dir "config" in
  Fs_compat.mkdir_p config_dir;
  let runtime_path = Filename.concat config_dir "runtime.toml" in
  let oc = open_out_bin runtime_path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () ->
    output_string oc
      {|[exec.ssh.endpoints.fixture]
host = "fixture.invalid"
user = "masc"
remote_root = "/srv/masc/playground"
|});
  let parse fields =
    parse_stating_a_profile ctx (`Assoc (("name", `String "remote-new") :: fields))
  in
  (match parse [ "sandbox_profile", `String "remote_ssh" ] with
   | Ok _ -> fail "remote_ssh without endpoint was accepted"
   | Error result ->
     check bool "missing endpoint named" true
       (String.starts_with
          ~prefix:"remote_ssh_endpoint_missing:"
          (Keeper_types_profile.tool_result_body result)));
  (match
     parse
       [ "sandbox_profile", `String "remote_ssh"
       ; "remote_endpoint", `String "ghost"
       ]
   with
   | Ok _ -> fail "unknown endpoint was accepted"
   | Error result ->
     check bool "unknown endpoint named" true
       (String.starts_with
          ~prefix:"remote_ssh_endpoint_unknown:"
          (Keeper_types_profile.tool_result_body result)));
  (match
     parse
       [ "sandbox_profile", `String "remote_ssh"
       ; "remote_endpoint", `String "fixture"
       ]
   with
   | Error result ->
     failf "known endpoint rejected: %s"
       (Keeper_types_profile.tool_result_body result)
   | Ok parsed ->
     check bool "endpoint carried" true
       (parsed.patch.remote_endpoint = Keeper_manifest_patch.Store "fixture"));
  (match
     parse
       [ "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
       ; "remote_endpoint", `String "fixture"
       ]
   with
   | Ok _ -> fail "docker endpoint was accepted"
   | Error result ->
     check bool "endpoint/profile mismatch named" true
       (String.starts_with
          ~prefix:"remote_endpoint_requires_remote_ssh:"
          (Keeper_types_profile.tool_result_body result)))

let test_remote_endpoint_persistence_round_trip () =
  with_persisting_context @@ fun ctx ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let masc_dir = Filename.concat ctx.config.base_path ".masc" in
  if not (Sys.file_exists masc_dir) then Unix.mkdir masc_dir 0o700;
  (* The resolver reads .masc/config/runtime.toml. *)
  let config_dir = Filename.concat masc_dir "config" in
  if not (Sys.file_exists config_dir) then Unix.mkdir config_dir 0o700;
  let runtime_oc = open_out_bin (Filename.concat config_dir "runtime.toml") in
  Fun.protect ~finally:(fun () -> close_out runtime_oc) (fun () ->
    output_string runtime_oc
      {|[exec.ssh.endpoints.fixture]
host = "fixture.invalid"
user = "masc"
remote_root = "/srv/masc/playground"
|});
  let name = "remote-persist-fixture" in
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
  let parse_or_fail json =
    match parse_stating_a_profile ctx json with
    | Ok parsed -> parsed
    | Error result -> failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let persist parsed meta =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:(current_revision_exn ctx.config name)
        ~config:ctx.config ~parsed ~meta ()
    with
    | Ok _ -> ()
    | Error error ->
      failf "persist: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let read_back () =
    match
      Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
        ~base_path:ctx.config.base_path name
    with
    | Ok defaults -> defaults.Keeper_types_profile.remote_endpoint
    | Error error ->
      failf "read back: %s"
        (Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  let create =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "instructions", `String "fixture instructions"
         ; "sandbox_profile", `String "remote_ssh"
         ; "remote_endpoint", `String "fixture"
         ])
  in
  (* Creating the manifest adds the Keeper's memory health row. *)
  let told = ref [] in
  let unsubscribe =
    Keeper_memory_health_input.subscribe
      (fun { Keeper_memory_health_input.keepers_dir; keeper_id; _ } ->
         told := (keepers_dir, keeper_id) :: !told)
  in
  Fun.protect ~finally:unsubscribe (fun () ->
    persist create
      { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh });
  check (list (pair string string)) "the committed manifest tells the memory health row"
    [ ( Unix.realpath
          (Config_dir_resolver.keepers_dir_for_base_path ~base_path:ctx.config.base_path)
      , name )
    ]
    (List.rev !told);
  check (option string) "remote endpoint persisted" (Some "fixture") (read_back ());
  let clear =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
         ; "remote_endpoint", `Null
         ])
  in
  persist clear
    { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Docker };
  check (option string) "remote endpoint null removes key" None (read_back ())
;;

let test_microvm_backend_persistence_round_trip () =
  with_persisting_context @@ fun ctx ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  (* The fixture starts with Docker's promoted builds. Add the microVM
     stores to that same catalog: the test writer replaces the file on each
     call, which would erase the first backend before [parse] sees it. *)
  let module Catalog = Keeper_sandbox_image_catalog in
  let config_root =
    (Config_dir_resolver.resolve_for_base_path ~base_path:ctx.config.base_path)
      .config_root.path
  in
  let shipped =
    match Embedded_config.read Catalog.shipped_file_name with
    | Some text -> text
    | None -> fail "shipped sandbox image catalog missing"
  in
  let catalog, expected =
    match Catalog.load_for_change ~config_root ~shipped with
    | Ok value -> value
    | Error error -> fail (Catalog.load_error_to_string error)
  in
  let catalog =
    List.fold_left
      (fun catalog backend ->
         match
           Catalog.promote catalog ~name:"base" ~reference:"masc-sandbox-base:test"
             ~store:(Catalog.Microvm backend)
         with
         | Ok catalog -> catalog
         | Error error -> fail (Catalog.change_error_to_string error))
      catalog
      [ Keeper_microvm_backend.Nerdctl_kata; Keeper_microvm_backend.Firecracker
      ; Keeper_microvm_backend.Apple_container ]
  in
  (match Catalog.save ~config_root ~expected catalog with
   | Ok () -> ()
   | Error error -> fail (Catalog.save_error_to_string error));
  let masc_dir = Filename.concat ctx.config.base_path ".masc" in
  if not (Sys.file_exists masc_dir) then Unix.mkdir masc_dir 0o700;
  (* The resolver reads .masc/config/runtime.toml. *)
  let config_dir = Filename.concat masc_dir "config" in
  if not (Sys.file_exists config_dir) then Unix.mkdir config_dir 0o700;
  let name = "microvm-persist-fixture" in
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
  let parse_or_fail json =
    match parse_stating_a_profile ctx json with
    | Ok parsed -> parsed
    | Error result -> failf "parse: %s" (Keeper_types_profile.tool_result_body result)
  in
  let persist parsed meta =
    match
      Keeper_turn_up_config_persistence.persist
        ~expected_revision:(current_revision_exn ctx.config name)
        ~config:ctx.config ~parsed ~meta ()
    with
    | Ok _ -> ()
    | Error error ->
      failf "persist: %s"
        (Keeper_turn_up_config_persistence.error_to_string error)
  in
  let read_back () =
    match
      Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
        ~base_path:ctx.config.base_path name
    with
    | Ok defaults -> Option.map Keeper_microvm_backend.to_string defaults.Keeper_types_profile.microvm_backend
    | Error error ->
      failf "read back: %s"
        (Keeper_types_profile.keeper_toml_load_error_to_string error)
  in
  let create =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "instructions", `String "fixture instructions"
         ; "sandbox_profile", `String "microvm" ; "sandbox_image", `String "base"
         ; "microvm_backend", `String "nerdctl_kata"
         ])
  in
  persist create
    { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm; microvm_backend = create.profile_defaults.microvm_backend };
  check (option string) "backend persisted" (Some "nerdctl_kata") (read_back ());
  let omitted = parse_or_fail (`Assoc
      [ "name", `String name; "sandbox_profile", `String "microvm" ; "sandbox_image", `String "base"
      ; "instructions", `String "updated instructions" ]) in
  persist omitted
    { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm;
                     microvm_backend = omitted.profile_defaults.microvm_backend };
  check (option string) "omitted backend survives update" (Some "nerdctl_kata") (read_back ());
  let switch_backend backend =
    let changed = parse_or_fail (`Assoc
        [ "name", `String name; "sandbox_profile", `String "microvm" ; "sandbox_image", `String "base"
        ; "microvm_backend", `String backend ]) in
    persist changed
      { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm;
                       microvm_backend = changed.profile_defaults.microvm_backend };
    check (option string) "explicit backend update persists" (Some backend) (read_back ())
  in
  switch_backend "firecracker";
  switch_backend "apple_container";
  let clear =
    parse_or_fail
      (`Assoc
         [ "name", `String name
         ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
         ; "microvm_backend", `Null
         ])
  in
  persist clear
    { base_meta with sandbox_profile = Keeper_types_profile_sandbox.Docker;
                     microvm_backend = clear.profile_defaults.microvm_backend };
  check (option string) "backend clear permits Docker transition" None (read_back ())
;;

let test_microvm_backend_rejects_invalid_declarations () =
  with_test_context @@ fun ctx ->
  List.iter
    (fun (profile, backend) ->
      match parse_stating_a_profile ctx (`Assoc
          [ "name", `String "backend-validation"
          ; "sandbox_profile", `String profile
          ; "microvm_backend", backend ]) with
      | Error _ -> ()
      | Ok _ -> fail "invalid backend/profile declaration was admitted")
    [ "docker", `String "nerdctl_kata"
    ; "microvm", `String "unknown"
    ; "microvm", `Bool true ]
;;

(* masc#25767: masc_keeper_up described itself as "Create or update a durable keeper"
   while creation required a sandbox_profile readable only from a keeper TOML the tool
   does not write. The argument was parsed and honoured on update but ignored by the
   create gate, so a keeper that did not already exist on disk could not be created —
   the reason the APC run's librarian role was never registered. *)
let test_requested_sandbox_profile_wins_over_the_toml_fallback () =
  let module A = Keeper_turn_up_args in
  check
    bool
    "an explicit request creates without a TOML default"
    true
    (A.resolve_sandbox_profile
       ~requested:Keeper_types_profile_toml.Docker
       ~fallback:None
       ()
     = Some Keeper_types_profile_toml.Docker);
  check
    bool
    "an explicit request overrides the TOML default"
    true
    (A.resolve_sandbox_profile
       ~requested:Keeper_types_profile_toml.Micro_vm
       ~fallback:(Some Keeper_types_profile_toml.Docker)
       ()
     = Some Keeper_types_profile_toml.Micro_vm);
  check
    bool
    "no request keeps the TOML default"
    true
    (A.resolve_sandbox_profile
       ~fallback:(Some Keeper_types_profile_toml.Docker)
       ()
     = Some Keeper_types_profile_toml.Docker);
  (* Nothing stated is not a profile: the caller reports the missing field. *)
  check
    bool
    "neither stated resolves to no profile at all"
    true
    (A.resolve_sandbox_profile ~fallback:None () = None)
;;

(* Use the actual editor input for both a new and an existing Keeper. *)
let test_edit_only_changes_the_role_when_supplied () =
  with_persisting_context @@ fun ctx ->
  let module Store = Keeper_turn_up_config_persistence in
  let name = "edited-keeper" in
  let stem = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string Keeper_turn_up_args.creation_stem) in
  let set field value fields = (field, `String value) :: List.remove_assoc field fields in
  let parse fields =
    Keeper_turn_up_args.parse ~docker_preflight:no_daemon_in_this_suite ctx (`Assoc fields)
  in
  let named = set "name" name stem in
  let placed = set "sandbox_profile" "docker" named in
  let connected = set "network_mode" "none" named in
  check bool "a form without a sandbox is refused" true (Result.is_error (parse connected));
  check bool "a form without network access is refused" true (Result.is_error (parse placed));
  let ready = set "network_mode" "none" placed in
  let parse_exn fields =
    match parse fields with
    | Ok parsed -> parsed
    | Error result -> fail (Keeper_types_profile.tool_result_body result)
  in
  let base =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Ok meta -> meta
    | Error error -> fail error
  in
  let save fields =
    let parsed = parse_exn fields in
    let meta =
      { base with instructions = Option.value ~default:"" parsed.instructions_opt
                ; sandbox_profile = Keeper_types_profile_sandbox.Docker
                ; sandbox_image = parsed.profile_defaults.sandbox_image }
    in
    Store.persist ~expected_revision:(current_revision_exn ctx.config name)
      ~config:ctx.config ~parsed ~meta ()
  in
  let base_path = ctx.config.base_path in
  check bool "no role invented for a new Keeper" true (Option.is_none (parse_exn ready).instructions_opt);
  (match save ready with
   | Error (Store.Io_error _) -> ()
   | Error error -> fail (Store.error_to_string error)
   | Ok _ -> fail "the unfinished role was saved");
  check bool "no declaration appeared" true
    (Option.is_none (Keeper_types_profile.keeper_toml_path_opt_for_base_path ~base_path name));
  let save_and_read fields expected =
    (match save fields with
     | Ok _ -> ()
     | Error error -> fail (Store.error_to_string error));
    match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path name with
    | Error error -> fail error.detail
    | Ok profile -> check (option string) "role at next boot" (Some expected) profile.instructions
  in
  let first = "Compare both files.\n보고는 한글로 작성합니다." in
  save_and_read (set "instructions" first ready) first;
  save_and_read ready first;
  let revised = "Check the release." in
  save_and_read (set "instructions" revised ready) revised
;;

(* [network_mode] was resolved twice, and the two answers disagreed: update
   read the caller's argument, create computed one from [profile_defaults] and
   dropped the caller's. A keeper created for web search landed on "none" and
   its operator edited the TOML by hand. The cases below hold the shared
   resolver to what both branches now need. *)
let test_a_requested_network_mode_survives_the_fallback () =
  let module A = Keeper_turn_up_args in
  check
    bool
    "the caller's inherit wins over a declared none"
    true
    (A.resolve_requested_network_mode
       ~requested:(Some Keeper_types_profile_sandbox.Network_inherit)
       ~sandbox_profile:Keeper_types_profile_sandbox.Docker
       ~fallback:(Some Keeper_types_profile_sandbox.Network_none)
     = Ok Keeper_types_profile_sandbox.Network_inherit)
;;

let test_an_absent_network_mode_takes_the_declared_fallback () =
  let module A = Keeper_turn_up_args in
  check
    bool
    "no argument takes the TOML declaration"
    true
    (A.resolve_requested_network_mode
       ~requested:None
       ~sandbox_profile:Keeper_types_profile_sandbox.Docker
       ~fallback:(Some Keeper_types_profile_sandbox.Network_inherit)
     = Ok Keeper_types_profile_sandbox.Network_inherit);
  check
    bool
    "no argument and no declaration takes the docker default"
    true
    (A.resolve_requested_network_mode
       ~requested:None
       ~sandbox_profile:Keeper_types_profile_sandbox.Docker
       ~fallback:None
     = Ok Keeper_types_profile_sandbox.Network_none)
;;

(* [parse] reads the mode once and hands the typed value on, so create and
   update never see a value it could not read. *)
let test_a_network_mode_rejection_names_every_accepted_spelling () =
  with_test_context
  @@ fun ctx ->
  let parse value =
    parse_stating_a_profile ctx
      (`Assoc [ "name", `String "network-mode-parse"; "network_mode", value ])
  in
  (match parse (`String "lan") with
   | Ok _ -> failf "an unparseable network_mode must not resolve"
   | Error result ->
     let message = Keeper_types_profile.tool_result_body result in
     check bool "the rejection says which field" true
       (contains "invalid network_mode" message);
     List.iter
       (fun spelling ->
          check
            bool
            (Printf.sprintf "the rejection names %s" spelling)
            true
            (contains spelling message))
       Keeper_types_profile_sandbox.valid_network_mode_strings);
  List.iter
    (fun value ->
       match parse value with
       | Ok _ -> failf "a non-string network_mode must not be read as absent"
       | Error result ->
         check bool "the refusal says network_mode must be a string" true
           (contains "network_mode must be a string"
              (Keeper_types_profile.tool_result_body result)))
    [ `Null; `Int 1 ]
;;

(* The pair that a create wrote and the next config load refused. [remote_ssh]
   is transport-only, so it cannot cut the guest off from the network; the
   keeper TOML parser has always said so, and the resolver did not, which let
   a create write a file that the loader would not read back. The resolver
   answers now, before the meta is built. *)
(* Every profile against every mode, from the module's own enumerations.

   The pairs used to be hand-picked here, and a hand-picked set is one a new
   variant walks past: [Network_policy] arrived in #33085 while
   [network_mode_rejection] was being written in #33092, each PR green against
   a base without the other, and main merged with three pairs undecided. The
   function's comment had promised that exactly this could not happen -- "a
   new profile or a new mode fails to compile here until someone decides its
   answer" -- and it was right about the compiler and silent about two green
   PRs landing minutes apart.

   So the table is walked rather than sampled. A new profile or mode fails
   here until its answer is written down, whichever order the PRs land in. *)
let test_every_profile_and_mode_pair_has_a_decided_answer () =
  let module S = Keeper_types_profile_sandbox in
  let expected profile mode =
    match profile, mode with
    (* microVM is the backend policy mode was built for. *)
    | S.Micro_vm, _ -> `Accepted
    | S.Docker, (S.Network_none | S.Network_inherit) -> `Accepted
    (* The Docker egress boundary is unmeasured. *)
    | S.Docker, S.Network_policy -> `Refused
    | S.Remote_ssh, S.Network_inherit -> `Accepted
    (* Phase 1 is transport-only and holds no network knob. *)
    | S.Remote_ssh, (S.Network_none | S.Network_policy) -> `Refused
  in
  List.iter
    (fun profile ->
       List.iter
         (fun mode ->
            let label =
              Printf.sprintf
                "%s + %s"
                (S.sandbox_profile_to_string profile)
                (S.network_mode_to_string mode)
            in
            match S.network_mode_rejection profile mode, expected profile mode with
            | None, `Accepted -> ()
            | Some _, `Refused -> ()
            | Some message, `Accepted ->
              failf "%s must be accepted, and was refused: %s" label message
            | None, `Refused -> failf "%s must be refused, and was accepted" label)
         S.all_network_modes)
    S.all_sandbox_profiles
;;

(* A refusal an operator cannot act on is one they file a bug about, so each
   names the profile, the mode, and what to do instead. *)
let test_every_refusal_names_the_pair_it_refuses () =
  let module S = Keeper_types_profile_sandbox in
  List.iter
    (fun profile ->
       List.iter
         (fun mode ->
            match S.network_mode_rejection profile mode with
            | None -> ()
            | Some message ->
              let names needle =
                check
                  bool
                  (Printf.sprintf
                     "the refusal of %s + %s names %S"
                     (S.sandbox_profile_to_string profile)
                     (S.network_mode_to_string mode)
                     needle)
                  true
                  (contains needle message)
              in
              names (S.sandbox_profile_to_string profile);
              names (S.network_mode_to_string mode))
         S.all_network_modes)
    S.all_sandbox_profiles
;;

let test_remote_ssh_refuses_a_network_mode_it_cannot_hold () =
  let module A = Keeper_turn_up_args in
  (match
     A.resolve_requested_network_mode
       ~requested:(Some Keeper_types_profile_sandbox.Network_none)
       ~sandbox_profile:Keeper_types_profile_sandbox.Remote_ssh
       ~fallback:None
   with
   | Ok _ ->
     failf "remote_ssh with network_mode none must not resolve: the loader refuses it"
   | Error message ->
     check
       bool
       "the refusal carries the config loader's own code"
       true
       (contains "remote_ssh_no_network_mode" message));
  (* The pair remote_ssh does hold, and the docker pairs, still resolve: the
     check refuses one combination, not the field. *)
  check
    bool
    "remote_ssh with inherit resolves"
    true
    (A.resolve_requested_network_mode
       ~requested:(Some Keeper_types_profile_sandbox.Network_inherit)
       ~sandbox_profile:Keeper_types_profile_sandbox.Remote_ssh
       ~fallback:None
     = Ok Keeper_types_profile_sandbox.Network_inherit);
  check
    bool
    "docker with none resolves"
    true
    (A.resolve_requested_network_mode
       ~requested:(Some Keeper_types_profile_sandbox.Network_none)
       ~sandbox_profile:Keeper_types_profile_sandbox.Docker
       ~fallback:None
     = Ok Keeper_types_profile_sandbox.Network_none)
;;

(* The stem leaves the network field empty on purpose: "none"
   blocks the guest's network and "inherit" opens it, and a form that suggests
   either decides for an operator who is not reading it. A value that parses
   would restore exactly the trap the form exists to close. *)
let test_the_creation_stem_network_mode_is_not_a_mode () =
  let declared =
    match Yojson.Safe.from_string Keeper_turn_up_args.creation_stem with
    | `Assoc fields ->
      (match List.assoc_opt "network_mode" fields with
       | Some (`String raw) -> raw
       | Some _ | None -> failf "the stem must carry a network_mode string")
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      failf "the stem must be a JSON object"
  in
  check
    bool
    "the stem's network_mode is not a mode any parse accepts"
    true
    (Option.is_none (Keeper_types_profile_sandbox.network_mode_of_string declared))
;;

let preflight_fixture ~ok : Keeper_sandbox_runtime.docker_preflight =
  { ok
  ; image = Ok "masc-sandbox-base:test"
  ; docker_runtime_ok = ok
  ; docker_runtime_error =
      (if ok
       then None
       else
         Some
           "docker info failed while validating sandbox runtime: failed to connect to \
            the docker API at unix:///fixture/docker.sock")
  ; hardening_ok = true
  ; hardening_error = None
  ; image_present = true
  ; image_error = None
  ; failure_classes = (if ok then [] else [ "docker_runtime_error" ])
  ; next_actions =
      (if ok
       then []
       else [ "Ensure Docker is installed and the daemon is reachable from this shell." ])
  }
;;

let docker_args ~profile =
  `Assoc
    [ "name", `String "preflight-fixture"
    ; "sandbox_profile", `String profile
    ; "sandbox_image", `String "base"
    ]
;;

(* #37523. A docker keeper whose call and TOML both name no image is refused
   at admission, before any preflight, rather than admitted onto the general
   image. The same call with an image is the control: it reaches the
   preflight. *)
let test_a_docker_keeper_naming_no_image_is_refused () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let docker_preflight ~image:_ ~timeout_sec:_ () =
    incr probes;
    None
  in
  (match
     Keeper_turn_up_args.parse ~docker_preflight ctx
       (`Assoc [ "name", `String "imageless"; "sandbox_profile", `String "docker" ])
   with
   | Ok _ -> fail "a docker keeper naming no image was admitted"
   | Error result ->
     check bool "the refusal names the missing key" true
       (contains "sandbox_image is required"
          (Keeper_types_profile.tool_result_body result));
     check int "refused before the preflight" 0 !probes);
  match Keeper_turn_up_args.parse ~docker_preflight ctx (docker_args ~profile:"docker") with
  | Ok _ -> check int "the declared image reaches the preflight" 1 !probes
  | Error result -> fail (Keeper_types_profile.tool_result_body result)
;;

(* new-keeper, 2026-09-02: admitted from the TUI in 33 ms on a host with no
   daemon, then every Execute failed on docker_container_probe_failed until
   it was purged eleven minutes later. The refusal belongs at admission. *)
let test_docker_profile_is_refused_when_its_preflight_fails () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let docker_preflight ~image:_ ~timeout_sec:_ () =
    incr probes;
    Some (preflight_fixture ~ok:false)
  in
  match Keeper_turn_up_args.parse ~docker_preflight ctx (docker_args ~profile:"docker") with
  | Ok _ -> fail "a docker keeper whose daemon the preflight cannot reach was admitted"
  | Error result ->
    let body = Keeper_types_profile.tool_result_body result in
    check bool "named under the shared label" true
      (String.starts_with
         ~prefix:(Keeper_sandbox_runtime.docker_preflight_failed_label ^ ":")
         body);
    check bool "carries the probe error" true
      (contains "failed to connect to the docker API" body);
    check bool "carries the next action" true
      (contains "Ensure Docker is installed" body);
    check int "probed once" 1 !probes
;;

let test_docker_profile_is_admitted_when_its_preflight_passes () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let docker_preflight ~image:_ ~timeout_sec:_ () =
    incr probes;
    Some (preflight_fixture ~ok:true)
  in
  (match Keeper_turn_up_args.parse ~docker_preflight ctx (docker_args ~profile:"docker") with
   | Ok _ -> ()
   | Error result ->
     failf
       "a docker keeper with a passing preflight was refused: %s"
       (Keeper_types_profile.tool_result_body result));
  check int "probed once" 1 !probes
;;

(* The master switch off ([None]) admits without a verdict, and no other
   profile consults the docker probe at all. *)
let test_docker_preflight_is_consulted_only_for_the_docker_profile () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let switched_off ~image:_ ~timeout_sec:_ () =
    incr probes;
    None
  in
  (match Keeper_turn_up_args.parse ~docker_preflight:switched_off ctx (docker_args ~profile:"docker") with
   | Ok _ -> ()
   | Error result ->
     failf
       "docker with the preflight switched off must be admitted: %s"
       (Keeper_types_profile.tool_result_body result));
  check int "docker consulted the probe" 1 !probes;
  let failing ~image:_ ~timeout_sec:_ () =
    incr probes;
    Some (preflight_fixture ~ok:false)
  in
  (* A microvm keeper's image is looked up in its runtime's store, so that
     store has the build here. *)
  Masc_test_deps.write_sandbox_image_catalog
    ~store:(Keeper_sandbox_image_catalog.Microvm Keeper_microvm_backend.Apple_container)
    ~base_path:ctx.config.base_path catalog_images;
  let microvm_args =
    match docker_args ~profile:"microvm" with
    | `Assoc fields -> `Assoc (fields @ [ "microvm_backend", `String "apple_container" ])
    | other -> other
  in
  (match Keeper_turn_up_args.parse ~docker_preflight:failing ctx microvm_args with
   | Ok _ -> ()
   | Error result ->
     failf
       "microvm must not be judged by the docker preflight: %s"
       (Keeper_types_profile.tool_result_body result));
  check int "microvm never consulted the probe" 1 !probes
;;

(* A name the catalog lacks is refused before the preflight, with the names
   the catalog has, and the preflight's switch does not change that: keeper
   up starts the keeper it creates, and boot refuses the same name. The probe
   here answers [None], which is the switch being off. *)
let test_a_name_the_catalog_lacks_is_refused_before_the_preflight () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let switched_off ~image:_ ~timeout_sec:_ () =
    incr probes;
    None
  in
  match
    Keeper_turn_up_args.parse ~docker_preflight:switched_off ctx
      (`Assoc
        [ "name", `String "unbuilt"
        ; "sandbox_profile", `String "docker"
        ; "sandbox_image", `String "rust"
        ])
  with
  | Ok _ -> fail "a docker keeper naming an image the catalog lacks was admitted"
  | Error result ->
    let body = Keeper_types_profile.tool_result_body result in
    check bool "refused as unresolved" true
      (String.starts_with ~prefix:"sandbox_image_unresolved: " body);
    check bool "the catalog's refusal" true
      (contains "sandbox_image \"rust\" is not in the image catalog" body);
    check bool "with the names it has" true (contains "base, ocaml" body);
    check int "refused before the preflight" 0 !probes
;;

(* [group] names a group file the way [sandbox_image] names a catalog entry:
   Patchbay delivers a group's cables through that file. A name with no file
   behind it, or a text that is no id, is refused before anything is written
   and before the profile's preflight runs. The same name is admitted once the
   file exists, and clearing the group names nothing, so it needs no file. *)
let test_a_group_with_no_group_file_is_refused () =
  with_test_context
  @@ fun ctx ->
  let probes = ref 0 in
  let preflight ~image:_ ~timeout_sec:_ () =
    incr probes;
    None
  in
  let parse group =
    let args =
      match docker_args ~profile:"docker" with
      | `Assoc fields -> `Assoc (fields @ [ "group", group ])
      | other -> other
    in
    Keeper_turn_up_args.parse ~docker_preflight:preflight ctx args
  in
  let refused label group expected =
    match parse group with
    | Ok _ -> failf "%s was admitted" label
    | Error result ->
      let body = Keeper_types_profile.tool_result_body result in
      check bool label true (contains expected body)
  in
  refused "a group with no group file is refused" (`String "reviewers")
    "group 'reviewers' has no group file";
  refused "a text that is no id is refused" (`String "Reviewers") "Reviewers";
  check int "refused before the preflight" 0 !probes;
  let groups_dir =
    Filename.concat
      (Config_dir_resolver.config_root_path_for_base_path
         ~base_path:ctx.config.Workspace.base_path)
      "groups"
  in
  Fs_compat.mkdir_p groups_dir;
  let channel = open_out_bin (Filename.concat groups_dir "reviewers.toml") in
  Fun.protect
    ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel "[group]\nname = \"Reviewers\"\n");
  (match parse (`String "reviewers") with
   | Ok parsed ->
     check bool "the group the call stores is the id" true
       (parsed.patch.group = Keeper_manifest_patch.Store "reviewers");
     check bool "an admitted call reaches the preflight" true (!probes > 0)
   | Error result ->
     failf "a group with a group file was refused: %s"
       (Keeper_types_profile.tool_result_body result));
  List.iter
    (fun clear ->
      match parse clear with
      | Ok parsed ->
        check bool "a clear stores no group" true
          (parsed.patch.group = Keeper_manifest_patch.Clear)
      | Error result ->
        failf "clearing the group was refused: %s"
          (Keeper_types_profile.tool_result_body result))
    [ `Null; `String "  " ]
;;

let write_group_file (ctx : _ Keeper_types_profile.context) id =
  let groups_dir =
    Filename.concat
      (Config_dir_resolver.config_root_path_for_base_path
         ~base_path:ctx.config.Workspace.base_path)
      "groups"
  in
  Fs_compat.mkdir_p groups_dir;
  let path = Filename.concat groups_dir (id ^ ".toml") in
  let channel = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel "[group]\nname = \"Reviewers\"\n");
  path
;;

let group_fixture_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "instructions", `String "grouped" ])
  with
  | Ok meta -> meta
  | Error error -> fail error
;;

let parse_with_group ctx name group =
  match
    parse_stating_a_profile ctx
      (`Assoc
         [ "name", `String name; "instructions", `String "grouped"; "group", group ])
  with
  | Ok parsed -> parsed
  | Error result -> fail (Keeper_types_profile.tool_result_body result)
;;

(* The commit checks the group under the group config lock. A group delete
   that holds the lock when the commit starts finishes first, and the commit
   then finds no group file and writes nothing. A check before the lock would
   have seen the file and stored a group that is gone
   ([proofs/group_membership], [bug_keeper_up_checks_outside_the_lock]). *)
let test_the_group_check_waits_for_the_group_config_lock () =
  with_persisting_context
  @@ fun ctx ->
  let name = "group-lock-fixture" in
  let meta = group_fixture_meta name in
  let group_file = write_group_file ctx "reviewers" in
  let parsed = parse_with_group ctx name (`String "reviewers") in
  let writer_started, resolve_writer_started = Eio.Promise.create () in
  let writer_done, resolve_writer_done = Eio.Promise.create () in
  (match
     Keeper_group_config.with_group_config_lock
       ~base_path:ctx.config.Workspace.base_path
       (fun () ->
         Eio.Fiber.fork ~sw:ctx.sw (fun () ->
           Eio.Promise.resolve resolve_writer_started ();
           Eio.Promise.resolve resolve_writer_done
             (Keeper_turn_up_config_persistence.persist
                ~expected_revision:missing_config_revision
                ~config:ctx.config
                ~parsed
                ~meta
                ()));
         Eio.Promise.await writer_started;
         Eio.Fiber.yield ();
         check bool "the commit waits for the group config lock" true
           (Option.is_none (Eio.Promise.peek writer_done));
         Sys.remove group_file)
   with
   | Ok { Keeper_group_config.value = (); release_error = None } -> ()
   | Ok { Keeper_group_config.release_error = Some detail; _ } -> fail detail
   | Error detail -> fail detail);
  (match Eio.Promise.await writer_done with
   | Error
       (Keeper_turn_up_config_persistence.Group_refused
          (Keeper_group_config.No_group_file _)) -> ()
   | Error error -> fail (Keeper_turn_up_config_persistence.error_to_string error)
   | Ok _ -> fail "a group whose file was deleted under the lock was stored");
  check bool "the refused commit wrote nothing" true
    ((current_revision_exn ctx.config name).manifest
     = Keeper_turn_up_config_persistence.Missing)
;;

(* A microvm guest starts from its runtime's own image store, so a build
   promoted only in Docker's does not admit it. The same name promoted in the
   runtime's store does. *)
let test_a_microvm_keeper_needs_its_name_promoted_in_its_runtime_store () =
  with_test_context
  @@ fun ctx ->
  let args =
    `Assoc
      [ "name", `String "guest"
      ; "sandbox_profile", `String "microvm"
      ; "microvm_backend", `String "apple_container"
      ; "sandbox_image", `String "base"
      ]
  in
  (match Keeper_turn_up_args.parse ~docker_preflight:no_daemon_in_this_suite ctx args with
   | Ok _ -> fail "a microvm keeper with nothing promoted in its runtime's store was admitted"
   | Error result ->
     let body = Keeper_types_profile.tool_result_body result in
     check bool "refused as unresolved" true
       (String.starts_with ~prefix:"sandbox_image_unresolved: " body);
     check bool "names the runtime's store" true
       (contains "nothing is promoted for \"base\" in the apple_container image store"
          body));
  Masc_test_deps.write_sandbox_image_catalog
    ~store:(Keeper_sandbox_image_catalog.Microvm Keeper_microvm_backend.Apple_container)
    ~base_path:ctx.config.base_path catalog_images;
  match Keeper_turn_up_args.parse ~docker_preflight:no_daemon_in_this_suite ctx args with
  | Ok _ -> ()
  | Error result ->
    failf "a microvm keeper whose name is promoted in its runtime's store was refused: %s"
      (Keeper_types_profile.tool_result_body result)
;;

(* With no microvm_backend declared the store is the host's default runtime,
   which is what boot resolves too; a host with none has no store at all. *)
let test_an_undeclared_microvm_backend_is_looked_up_in_the_host_default () =
  with_test_context
  @@ fun ctx ->
  match
    Keeper_turn_up_args.parse ~docker_preflight:no_daemon_in_this_suite ctx
      (`Assoc
        [ "name", `String "guest"
        ; "sandbox_profile", `String "microvm"
        ; "sandbox_image", `String "base"
        ])
  with
  | Ok _ -> fail "a microvm keeper with nothing promoted in any runtime store was admitted"
  | Error result ->
    let body = Keeper_types_profile.tool_result_body result in
    let expected =
      match Keeper_microvm_backend.default_for_host () with
      | Some backend ->
        Printf.sprintf "nothing is promoted for \"base\" in the %s image store"
          (Keeper_microvm_backend.to_string backend)
      | None -> "no microvm_backend, so there is no image store"
    in
    check bool "refused as unresolved" true
      (String.starts_with ~prefix:"sandbox_image_unresolved: " body);
    check bool "names the store it looked in" true (contains expected body)
;;

(* The rule boot applies and keeper up shares: a profile that starts a
   container boots only on a name its own image store has a build for, and
   remote_ssh, which starts none, is not asked. The fixture catalog promotes
   [base] and [ocaml] in Docker's store only. *)
let test_boot_refuses_a_name_its_store_cannot_resolve () =
  with_test_context
  @@ fun ctx ->
  let module R = Keeper_sandbox_image_resolver in
  let meta ~profile ?backend image =
    match
      Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "booting" ])
    with
    | Error detail -> fail ("meta fixture: " ^ detail)
    | Ok meta ->
      { meta with
        sandbox_profile = profile
      ; sandbox_image = image
      ; microvm_backend = backend
      }
  in
  let refusal meta =
    Keeper_sandbox_image_admission.boot_refusal
      ~base_path:ctx.config.Workspace.base_path meta
  in
  (match refusal (meta ~profile:Keeper_types_profile_sandbox.Docker (Some "base")) with
   | None -> ()
   | Some error -> fail ("a promoted name was refused: " ^ R.error_to_string error));
  (match refusal (meta ~profile:Keeper_types_profile_sandbox.Docker (Some "rust")) with
   | Some (R.Unresolved (Keeper_sandbox_image_catalog.Unknown_image _)) -> ()
   | Some error -> fail ("an unknown name was refused for another reason: " ^ R.error_to_string error)
   | None -> fail "a name the catalog lacks booted");
  (match
     refusal
       (meta ~profile:Keeper_types_profile_sandbox.Micro_vm
          ~backend:Keeper_microvm_backend.Apple_container (Some "base"))
   with
   | Some (R.Unresolved (Keeper_sandbox_image_catalog.Not_built_on_host _)) -> ()
   | Some error -> fail ("a guest's unbuilt name was refused for another reason: " ^ R.error_to_string error)
   | None -> fail "a guest booted on a build promoted only in Docker's store");
  (match
     refusal (meta ~profile:Keeper_types_profile_sandbox.Micro_vm (Some "base"))
   with
   | Some (R.No_image_store _) -> ()
   | Some error -> fail ("a guest with no runtime was refused for another reason: " ^ R.error_to_string error)
   | None -> fail "a guest with no runtime to look in booted");
  check bool "remote_ssh is not asked" true
    (Option.is_none (refusal (meta ~profile:Keeper_types_profile_sandbox.Remote_ssh None)))

;;

(* A tag where a name belongs is refused where the call is read, not looked
   up in the catalog and missed. *)
let test_a_tag_in_sandbox_image_is_refused () =
  with_test_context
  @@ fun ctx ->
  match
    parse_stating_a_profile ctx
      (`Assoc [ "name", `String "tagged"; "sandbox_image", `String "masc-sandbox:general" ])
  with
  | Ok _ -> fail "an image tag was accepted as a sandbox_image name"
  | Error result ->
    check bool "the refusal says it is not a catalog name" true
      (contains "is not an image catalog name"
         (Keeper_types_profile.tool_result_body result))
;;

let test_docker_preflight_receives_sandbox_image_from_profile_defaults () =
  with_test_context
  @@ fun ctx ->
  let keeper_name = "custom-image-keeper" in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path
      ~base_path:ctx.config.Workspace.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  let toml_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let toml_content =
    {|
[keeper]
instructions = "Exercise the declared custom sandbox image."
sandbox_profile = "docker"
sandbox_image = "ocaml"
network_mode = "none"
|}
  in
  Out_channel.with_open_bin toml_path (fun oc ->
    Out_channel.output_string oc toml_content);
  let probed_image = ref None in
  let docker_preflight ~image ~timeout_sec:_ () =
    probed_image := Some image;
    Some (preflight_fixture ~ok:true)
  in
  let args =
    `Assoc
      [ "name", `String keeper_name
      ; "sandbox_profile", `String "docker"
      ]
  in
  match Keeper_turn_up_args.parse ~docker_preflight ctx args with
  | Ok parsed ->
    check (option string) "the preflight probes the build the TOML's name resolves to"
      (Some "masc-sandbox-ocaml:t1")
      !probed_image;
    check (option string) "parsed profile_defaults keeps the name"
      (Some "ocaml")
      parsed.profile_defaults.sandbox_image;
    (match Keeper_turn_up_args.parse ~docker_preflight ctx
       (`Assoc ["name", `String keeper_name; "sandbox_profile", `String "docker";
                "sandbox_image", `String "base"]) with
     | Ok parsed ->
       check (option string) "explicit image is preflighted instead of old TOML"
         (Some "masc-sandbox-base:test") !probed_image;
       check (option string) "requested image materializes"
         (Some "base") parsed.profile_defaults.sandbox_image
     | Error result -> fail (Keeper_types_profile.tool_result_body result));
    let failing_docker_preflight ~image ~timeout_sec:_ () =
      probed_image := Some image;
      Some (preflight_fixture ~ok:false)
    in
    (match Keeper_turn_up_args.parse ~docker_preflight:failing_docker_preflight ctx args with
     | Ok _ -> fail "admission should fail when custom image preflight fails"
     | Error result ->
       let body = Keeper_types_profile.tool_result_body result in
       check bool "rejected under docker_preflight_failed" true
         (String.starts_with
            ~prefix:(Keeper_sandbox_runtime.docker_preflight_failed_label ^ ":")
            body))
  | Error result ->
    failf "unexpected parse error: %s"
      (Keeper_types_profile.tool_result_body result)
;;

(* The schema the model reads and the parse that answers it have to say the
   same thing about [sandbox_profile]. They did not: the schema advertised
   [default = "docker"] -- nothing in masc applies it, it is a statement to
   the caller that omitting the field is safe -- while [parse] rejects the
   omission and the same param's own description says "Pass explicitly".
   #32078 settled which one is right: absence is an error, because "execution
   outside a boundary is not a profile the fleet offers".

   Pinned from both sides so removing either half fails: the schema must not
   offer a default, and the parse must still refuse the omission. A later
   change that re-adds the default has to delete this test to do it. *)
let test_the_schema_does_not_promise_a_default_parse_refuses () =
  let schema =
    match
      List.find_opt
        (fun (schema : Masc_domain.tool_schema) ->
           String.equal schema.name "masc_keeper_up")
        Masc.Keeper_schema.schemas
    with
    | Some schema -> schema.input_schema
    | None -> fail "masc_keeper_up must have a schema"
  in
  let advertised_default =
    Yojson.Safe.Util.(
      schema
      |> member "properties"
      |> member "sandbox_profile"
      |> member "default")
  in
  check
    bool
    "the schema offers no default for sandbox_profile"
    true
    (advertised_default = `Null);
  with_test_context
  @@ fun ctx ->
  match
    Keeper_turn_up_args.parse ctx (`Assoc [ "name", `String "no-default-fixture" ])
  with
  | Error _ -> ()
  | Ok _ -> fail "omitting sandbox_profile must stay an error"
;;

let test_parse_requires_a_sandbox_profile () =
  with_test_context @@ fun ctx ->
  match
    Keeper_turn_up_args.parse ctx (`Assoc [ "name", `String "no-profile-fixture" ])
  with
  | Error result ->
    check
      bool
      "the rejection names the three profiles"
      true
      (contains
         "docker, microvm, remote_ssh"
         (Keeper_types_profile.tool_result_body result))
  | Ok _ ->
    fail "a keeper_up call that states no sandbox_profile must be rejected"
;;

(* [parse] reads the profile once and hands the typed value on, so a value it
   cannot read is refused here; create and update never see one. *)
let test_parse_types_the_sandbox_profile () =
  with_test_context @@ fun ctx ->
  let parse profile =
    parse_stating_a_profile ctx
      (`Assoc
         [ "name", `String "profile-parse"
         ; "sandbox_profile", profile
         ; "sandbox_image", `String "base"
         ])
  in
  (match parse (`String "docker") with
   | Ok parsed ->
     check bool "typed sandbox profile" true
       (parsed.patch.sandbox_profile = Some Keeper_types_profile_toml.Docker)
   | Error result -> fail (Keeper_types_profile.tool_result_body result));
  List.iter
    (fun (value, refusal) ->
       match parse value with
       | Error result ->
         check bool
           (Printf.sprintf "the refusal says %S" refusal)
           true
           (contains refusal (Keeper_types_profile.tool_result_body result))
       | Ok _ -> fail "an unreadable sandbox_profile was admitted")
    [ `String "chroot", "invalid sandbox_profile"
    ; `String "local", "invalid sandbox_profile"
    ; `Null, "sandbox_profile must be a string"
    ; `Int 1, "sandbox_profile must be a string"
    ]
;;

let suites =
  [ ( "sandbox_profile"
    , [ test_case
            "requested profile wins over the TOML fallback"
            `Quick
            test_requested_sandbox_profile_wins_over_the_toml_fallback
      ; test_case
            "parse types the sandbox_profile once"
            `Quick
            test_parse_types_the_sandbox_profile
      ; test_case
            "a call that states no sandbox_profile is rejected"
            `Quick
            test_parse_requires_a_sandbox_profile
      ; test_case
            "the editor keeps an existing role and sends only a supplied replacement"
            `Quick
            test_edit_only_changes_the_role_when_supplied
      ; test_case
            "the schema does not promise a default parse refuses"
            `Quick
            test_the_schema_does_not_promise_a_default_parse_refuses
      ; test_case
            "remote endpoint required and registry-resolved"
            `Quick
            test_remote_endpoint_validation
      ; test_case "only fresh create-only requests use the installed pool" `Quick test_new_workspace_only
      ; test_case
            "a docker keeper naming no image is refused"
            `Quick
            test_a_docker_keeper_naming_no_image_is_refused
      ; test_case
            "docker profile is refused when its preflight fails"
            `Quick
            test_docker_profile_is_refused_when_its_preflight_fails
      ; test_case
            "docker profile is admitted when its preflight passes"
            `Quick
            test_docker_profile_is_admitted_when_its_preflight_passes
      ; test_case
            "docker preflight is consulted only for the docker profile"
            `Quick
            test_docker_preflight_is_consulted_only_for_the_docker_profile
      ; test_case "a tag in sandbox_image is refused" `Quick
            test_a_tag_in_sandbox_image_is_refused
      ; test_case "boot refuses a name its store cannot resolve" `Quick
            test_boot_refuses_a_name_its_store_cannot_resolve
      ; test_case
            "a name the catalog lacks is refused before the preflight"
            `Quick
            test_a_name_the_catalog_lacks_is_refused_before_the_preflight
      ; test_case "a group with no group file is refused" `Quick
            test_a_group_with_no_group_file_is_refused
      ; test_case "the group check waits for the group config lock" `Quick
            test_the_group_check_waits_for_the_group_config_lock
      ; test_case
            "a microvm keeper needs its name promoted in its runtime's store"
            `Quick
            test_a_microvm_keeper_needs_its_name_promoted_in_its_runtime_store
      ; test_case
            "an undeclared microvm backend is looked up in the host default"
            `Quick
            test_an_undeclared_microvm_backend_is_looked_up_in_the_host_default
      ; test_case
            "docker preflight receives sandbox_image from profile defaults"
            `Quick
            test_docker_preflight_receives_sandbox_image_from_profile_defaults
      ; test_case
            "remote endpoint persists and null clears"
            `Quick
            test_remote_endpoint_persistence_round_trip
      ; test_case "microvm backend persists and clears on profile change" `Quick
            test_microvm_backend_persistence_round_trip
      ; test_case "microvm backend rejects unknown type and profile combinations" `Quick
            test_microvm_backend_rejects_invalid_declarations
      ] )
  ; ( "network_mode"
    , [ test_case
            "a requested mode survives the fallback"
            `Quick
            test_a_requested_network_mode_survives_the_fallback
      ; test_case
            "an absent mode takes the declared fallback"
            `Quick
            test_an_absent_network_mode_takes_the_declared_fallback
      ; test_case
            "a rejection names every accepted spelling"
            `Quick
            test_a_network_mode_rejection_names_every_accepted_spelling
      ; test_case
            "every profile and mode pair has a decided answer"
            `Quick
            test_every_profile_and_mode_pair_has_a_decided_answer
      ; test_case
            "every refusal names the pair it refuses"
            `Quick
            test_every_refusal_names_the_pair_it_refuses
      ; test_case
            "remote_ssh refuses a mode it cannot hold"
            `Quick
            test_remote_ssh_refuses_a_network_mode_it_cannot_hold
      ; test_case
            "the creation stem's network_mode is not a mode"
            `Quick
            test_the_creation_stem_network_mode_is_not_a_mode
      ] )
  ]
