open Masc

(* The dashboard's "new Keeper" writes the definition through the config patch
   route. A Keeper made there is an operator Keeper, and the engine runs one
   only when the authorization log names its owner, so the route records that
   owner before it writes the file. *)

module Patch = Server_dashboard_http_candle_config

let trusted_zone (fx : Masc_test_rbac_fixture.t) =
  match Authz_zone.read fx.zone with
  | Ok trusted -> trusted
  | Error _ -> Alcotest.fail "fixture zone uncertain"
;;

let admin_caller (fx : Masc_test_rbac_fixture.t) =
  let trusted = trusted_zone fx in
  let gate_req : Auth_gate.request =
    { credentials =
        { authorization = []
        ; internal_token = []
        ; session_cookies = [ Authz_browser_session.Cookie.to_value fx.admin_session ]
        ; query_credential = false
        }
    ; method_ = Authz_browser_request.Safe
    ; origin = Authz_browser_request.No_origin
    ; csrf = None
    }
  in
  match Auth_gate.decide trusted ~now_ms:(fx.now_ms ()) Route_access.Read_auth gate_req with
  | Ok (Auth_gate.Authenticated caller) ->
    { Server_auth_context.caller; state = (trusted :> Authz_zone.snapshot).Authz_zone.state }
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) | Error _ ->
    Alcotest.fail "fixture admin session refused by Auth_gate"
;;

let owner_label fx name =
  let state = (trusted_zone fx :> Authz_zone.snapshot).Authz_zone.state in
  match Authz_keeper_state.engine_owner state.Authz_state.keepers name with
  | None -> "none"
  | Some Authz_keeper_state.Operator -> "operator"
  | Some (Authz_keeper_state.Person _) -> "person"
;;

let set table key value : Yojson.Safe.t =
  `Assoc
    [ "op", `String "set_string"
    ; "table", `String table
    ; "key", `String key
    ; "value", `String value
    ]
;;

let set_keeper key value = set "keeper" key value

let set_keeper_int key value : Yojson.Safe.t =
  `Assoc
    [ "op", `String "set_int"; "table", `String "keeper"
    ; "key", `String key; "value", `Int value ]
;;

let role = "Read the change.\n  Record \"why\" before deciding."
let instructions = set_keeper "instructions" role
let docker = [ set_keeper "sandbox_profile" "docker"; set_keeper "sandbox_image" "base" ]
let bootable = instructions :: docker

let create ?(changes = bootable) ~config ~caller ~dry_run name =
  Patch.config_patch_json
    ~config
    ~actor:"dashboard-test"
    ~caller
    ~body_str:
      (Yojson.Safe.to_string
         (`Assoc
             [ "target", `String "keeper_create"
             ; "keeper_name", `String name
             ; "dry_run", `Bool dry_run
             ; "changes", `List changes
             ]))
    ()
;;

let status_of = function
  | Ok (_ : Yojson.Safe.t) -> 200
  | Error (status, (_ : Yojson.Safe.t)) -> Httpun.Status.to_code status
;;

let with_fixture f =
  let dir = Filename.temp_file "dashboard-keeper-create" ".dir" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      Masc_test_rbac_fixture.with_fixture ~base_path:dir (fun fx ->
        f ~config:(Workspace_utils.default_config dir) fx))
;;

let definition_path ~config name =
  Config_dir_resolver.keeper_toml_path_for_base_path
    ~base_path:config.Workspace.base_path
    name
;;

let definition_exists ~config name = Sys.file_exists (definition_path ~config name)

let check_role_at_boot ~config name expected =
  match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
          ~base_path:config.Workspace.base_path name with
  | Error error -> Alcotest.fail error.detail
  | Ok profile ->
    Alcotest.(check (option string)) "boot reads the operator's instructions"
      (Some expected) profile.instructions
;;

let test_correct_creation_from_the_keyboard () =
  with_fixture (fun ~config fx ->
    let name = "tui-create" and instructions = "Read the changes" in
    let check_unwritten () =
      Alcotest.(check string) "no owner before saving" "none" (owner_label fx name);
      Alcotest.(check bool) "no definition before saving" false (definition_exists ~config name)
    in
    Keeper_create_correction.run ~config ~base_path:config.Workspace.base_path
      ~caller:(Some (admin_caller fx)) ~name ~instructions ~check_unwritten;
    Alcotest.(check string) "the corrected Keeper has an owner" "operator" (owner_label fx name);
    check_role_at_boot ~config name instructions)
;;

let test_a_created_keeper_is_an_operator_keeper () =
  with_fixture (fun ~config fx ->
    let name = "dashboard-made" in
    let caller = Some (admin_caller fx) in
    let snapshot_directory = Workspace.keepers_runtime_dir config in
    let existed = Sys.file_exists snapshot_directory in
    Alcotest.(check int) "the preview answers" 200 (status_of (create ~config ~caller ~dry_run:true name));
    Alcotest.(check bool) "preview creates no snapshot directory" existed
      (Sys.file_exists snapshot_directory);
    Alcotest.(check string) "a preview registers nobody" "none" (owner_label fx name);
    Alcotest.(check bool) "a preview writes no file" false (definition_exists ~config name);
    Alcotest.(check int) "the create answers" 200 (status_of (create ~config ~caller ~dry_run:false name));
    Alcotest.(check string)
      "the log names the created Keeper an operator Keeper"
      "operator"
      (owner_label fx name);
    check_role_at_boot ~config name role)
;;

(* The form sends the answer to "when does it work" with the create. Boot and
   every wake read it from the definition, so each answer must be there. *)
let test_docker_limits_inherit_independently () =
  with_fixture (fun ~config fx ->
    let caller = Some (admin_caller fx) in
    let name = "sized-docker" in
    let changes =
      set_keeper "docker_memory" "512m"
      :: set_keeper_int "docker_nofile_limit" 4096
      :: set_keeper "docker_tmpfs_size" "64m"
      :: bootable
    in
    Alcotest.(check int) "created with a subset of limits" 200
      (create ~changes ~config ~caller ~dry_run:false name |> status_of);
    let reload () =
      match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
              ~base_path:config.Workspace.base_path name with
      | Error error -> Alcotest.fail error.detail
      | Ok profile -> profile.docker_limits
    in
    let edit changes =
      let source = In_channel.with_open_bin (definition_path ~config name) In_channel.input_all in
      let body_str = Yojson.Safe.to_string
        (`Assoc [ "target", `String ("keeper:" ^ name)
                ; "expected_sha256", `String (Server_dashboard_http_v2_envelope.sha256_hex source)
                ; "dry_run", `Bool false; "changes", `List changes ]) in
      Patch.config_patch_json ~config ~actor:"dashboard-test" ~caller ~body_str () |> status_of
    in
    let declared = reload () in
    Alcotest.(check bool) "the unset limit stayed absent" true (Option.is_none declared.pids_limit);
    let module Workspace_limits = Env_config_sandbox.Hardening in
    Masc_test_deps.with_process_env Workspace_limits.pids_limit_env (Some "99") @@ fun () ->
    Masc_test_deps.with_process_env Workspace_limits.memory_env (Some "3g") @@ fun () ->
    let before = Keeper_docker_limits.resolve declared in
    Alcotest.(check string) "declared memory" "512m" before.memory_arg;
    Alcotest.(check int) "inherited PID limit" 99 before.max_pids;
    Alcotest.(check int) "declared open files" 4096 before.max_open_files;
    Alcotest.(check string) "declared tmpfs" "64m" before.tmpfs_size_arg;
    let clear_memory =
      `Assoc [ "op", `String "remove"; "table", `String "keeper"; "key", `String "docker_memory" ]
    in
    Alcotest.(check int) "a failed change refuses the entire edit" 422
      (edit [ clear_memory; set_keeper "docker_tmpfs_size" "0m" ]);
    Alcotest.(check string) "failed edit did not drop memory" "512m"
      (Keeper_docker_limits.resolve (reload ())).memory_arg;
    Alcotest.(check int) "clear and update separate dimensions" 200
      (edit [ clear_memory; set_keeper_int "docker_pids_limit" 48 ]);
    let stored = reload () in
    Alcotest.(check bool) "memory override removed from the file" true (Option.is_none stored.memory);
    let after = Keeper_docker_limits.resolve stored in
    Alcotest.(check string) "memory follows the workspace again" "3g" after.memory_arg;
    Alcotest.(check int) "a new PID limit" 48 after.max_pids;
    Alcotest.(check int) "unrelated setting remains" 4096 after.max_open_files;
    Masc_test_deps.with_process_env Workspace_limits.memory_env (Some "1g") @@ fun () ->
    Alcotest.(check string) "a later default follows through" "1g"
      (Keeper_docker_limits.resolve stored).memory_arg)
;;

let test_a_created_keeper_works_when_the_person_chose () =
  with_fixture (fun ~config fx ->
    let caller = Some (admin_caller fx) in
    List.iter
      (fun mode ->
        let chosen = Keeper_activation_mode.to_string mode in
        let name = "works-" ^ String.map (function '_' -> '-' | c -> c) chosen in
        Alcotest.(check int) (chosen ^ ": created") 200
          (status_of
             (create ~changes:(bootable @ [ set_keeper "activation_mode" chosen ])
                ~config ~caller ~dry_run:false name));
        match
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path:config.Workspace.base_path name
        with
        | Error error -> Alcotest.fail error.detail
        | Ok profile ->
          Alcotest.(check (option string)) (chosen ^ ": boot reads the choice")
            (Some chosen)
            (Option.map Keeper_activation_mode.to_string profile.activation_mode))
      Keeper_activation_mode.all)
;;

let test_create_does_not_adopt_a_snapshot () =
  with_fixture (fun ~config fx ->
    let name = "snapshot-only" in
    let caller = Some (admin_caller fx) in
    let meta =
      match Masc_test_deps.meta_of_json_fixture
              (`Assoc [ "name", `String name; "trace_id", `String "snapshot-only-trace" ]) with
      | Ok meta -> meta
      | Error detail -> Alcotest.fail detail
    in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let path = Keeper_types_profile.keeper_meta_path config name in
    let before = Fs_compat.load_file path in
    List.iter
      (fun dry_run ->
        Alcotest.(check int) "an existing snapshot conflicts" 409
          (status_of (create ~config ~caller ~dry_run name));
        Alcotest.(check string) "no operator grant" "none" (owner_label fx name);
        Alcotest.(check bool) "no declaration" false (definition_exists ~config name);
        Alcotest.(check string) "snapshot untouched" before (Fs_compat.load_file path))
      [ true; false ])
;;

let test_a_role_edit_does_not_break_boot () =
  with_fixture (fun ~config fx ->
    let name = "role-edit" in
    let caller = Some (admin_caller fx) in
    Alcotest.(check int) "created" 200 (status_of (create ~config ~caller ~dry_run:false name));
    let path = definition_path ~config name in
    let original = Fs_compat.load_file path in
    let edit change =
      Patch.config_patch_json ~config ~actor:"dashboard-test" ~caller
        ~body_str:(Yojson.Safe.to_string
          (`Assoc
             [ "target", `String ("keeper:" ^ name)
             ; "expected_sha256", `String (Server_dashboard_http_v2_envelope.sha256_hex original)
             ; "dry_run", `Bool false
             ; "changes", `List [ change ]
             ]))
        ()
      |> status_of
    in
    let remove = `Assoc [ "op", `String "remove"; "table", `String "keeper";
                          "key", `String "instructions" ] in
    Alcotest.(check int) "refuses removal" 422 (edit remove);
    Alcotest.(check int) "refuses a placeholder" 422 (edit (set_keeper "instructions" "OPERATOR_TODO"));
    let replacement = "Check the release." in
    Alcotest.(check int) "accepts a new role at the same revision" 200
      (edit (set_keeper "instructions" replacement));
    check_role_at_boot ~config name replacement)
;;

(* The sandbox screens answer from the Keeper's file, so everyone who has one
   open hears that it was saved. A preview saves nothing. *)
let test_a_saved_file_is_told_to_the_sandbox_screens () =
  with_fixture (fun ~config fx ->
    let name = "told" in
    let caller = Some (admin_caller fx) in
    let heard = Atomic.make 0 in
    let id = "keeper-file-saved" in
    Sse.subscribe_external ~may_read:(fun _ -> true) ~id
      ~callback:(fun (event : Sse.external_event) ->
        match Json_util.assoc_string_opt "dataset" event.ext_payload with
        | Some "infra_sandboxes" -> Atomic.incr heard
        | Some _ | None -> ())
      ();
    Fun.protect ~finally:(fun () -> Sse.unsubscribe_external id) @@ fun () ->
    let hears label expected status =
      Alcotest.(check int) label 200 status;
      Alcotest.(check int) (label ^ " is told") expected (Atomic.exchange heard 0)
    in
    hears "a new Keeper" 1 (status_of (create ~config ~caller ~dry_run:false name));
    let edit ~dry_run =
      let written = Fs_compat.load_file (definition_path ~config name) in
      Patch.config_patch_json ~config ~actor:"dashboard-test" ~caller
        ~body_str:(Yojson.Safe.to_string
          (`Assoc
             [ "target", `String ("keeper:" ^ name)
             ; "expected_sha256", `String (Server_dashboard_http_v2_envelope.sha256_hex written)
             ; "dry_run", `Bool dry_run
             ; "changes", `List [ set_keeper "network_mode" "inherit" ]
             ]))
        ()
      |> status_of
    in
    hears "a preview" 0 (edit ~dry_run:true);
    hears "a change" 1 (edit ~dry_run:false))
;;

(* The settings editor and boot answer alike about a file someone wrote by
   hand: a declaration may leave [name] to its file, and one whose name is not
   the file's is no Keeper. *)
let test_a_hand_written_file_is_judged_as_boot_judges_it () =
  with_fixture (fun ~config fx ->
    let caller = Some (admin_caller fx) in
    let edit ~written name =
      let path = definition_path ~config name in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc written);
      Patch.config_patch_json ~config ~actor:"dashboard-test" ~caller
        ~body_str:
          (Yojson.Safe.to_string
             (`Assoc
                 [ "target", `String ("keeper:" ^ name)
                 ; "expected_sha256", `String (Server_dashboard_http_v2_envelope.sha256_hex written)
                 ; "dry_run", `Bool false
                 ; "changes", `List [ set_keeper "instructions" "Check the release." ]
                 ]))
        ()
      |> status_of
    in
    let nameless = "[keeper]\ninstructions = \"Read the change.\"\n" in
    Alcotest.(check int) "a file that leaves its name out is edited" 200
      (edit ~written:nameless "nameless");
    check_role_at_boot ~config "nameless" "Check the release.";
    let padded = "[keeper]\nname = \" padded \"\ninstructions = \"Read the change.\"\n" in
    Alcotest.(check int) "a name that is not the file's is refused" 422
      (edit ~written:padded "padded"))
;;

let test_a_person_keepers_name_is_refused () =
  with_fixture (fun ~config fx ->
    let name = "kp-dashboard-person" in
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"dashboard-person"
      ~engine_name:name;
    let caller = Some (admin_caller fx) in
    let refused () =
      List.iter (fun dry_run ->
        Alcotest.(check int) "a person's Keeper name is refused as a conflict" 409
          (status_of (create ~config ~caller ~dry_run name)))
        [ true; false ]
    in
    refused ();
    (* If the preview inspects this path before checking the owner it
       answers with a storage error and discloses a difference. *)
    Fs_compat.mkdir_p (Keeper_types_profile.keeper_meta_path config name);
    refused ();
    Alcotest.(check string) "the person still owns it" "person" (owner_label fx name);
    Alcotest.(check bool) "no operator definition is written" false (definition_exists ~config name))
;;

(* The editor's routes admit any Admin, and a person's definition is its
   owner's. A preview answers with the lines around the change, so it is
   refused as the write is. *)
let test_a_persons_definition_is_not_opened () =
  with_fixture (fun ~config fx ->
    let name = "kp-dashboard-private" in
    Masc_test_rbac_fixture.create_person_keeper
      fx
      ~owner:fx.worker_user_id
      ~keeper_id:"dashboard-private"
      ~engine_name:name;
    let path = definition_path ~config name in
    let written = "[keeper]\ninstructions = \"Only my owner reads this.\"\n" in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc written);
    let edit ~dry_run =
      Patch.config_patch_json
        ~config
        ~actor:"dashboard-test"
        ~caller:(Some (admin_caller fx))
        ~body_str:
          (Yojson.Safe.to_string
             (`Assoc
                 [ "target", `String ("keeper:" ^ name)
                 ; "dry_run", `Bool dry_run
                 ; "changes", `List [ set_keeper "instructions" "The operator's words." ]
                 ]))
        ()
    in
    Alcotest.(check int)
      "the schema is refused"
      403
      (status_of
         (Patch.config_schema_json
            ~base_path:config.Workspace.base_path
            ~target:(Patch.Target_keeper name)
            ()));
    Alcotest.(check int) "the preview is refused" 403 (status_of (edit ~dry_run:true));
    Alcotest.(check int) "the write is refused" 403 (status_of (edit ~dry_run:false));
    Alcotest.(check string)
      "the definition is as it was"
      written
      (In_channel.with_open_bin path In_channel.input_all))
;;

(* However the target spells the Keeper, a refused name is answered with the
   rule it breaks. *)
let test_a_refused_name_is_told_why () =
  with_fixture (fun ~config fx ->
    let refusal target =
      match
        Patch.config_patch_json
          ~config
          ~actor:"dashboard-test"
          ~caller:(Some (admin_caller fx))
          ~body_str:
            (Yojson.Safe.to_string
               (`Assoc (target @ [ "dry_run", `Bool true; "changes", `List bootable ])))
          ()
      with
      | Ok _ -> Alcotest.fail "a name with a capital letter was accepted"
      | Error (_, body) ->
        Yojson.Safe.Util.(body |> member "error" |> member "message" |> to_string)
    in
    let object_target kind =
      [ "target", `Assoc [ "kind", `String kind; "keeper", `String "Foo" ] ]
    in
    List.iter
      (fun (spelling, target) ->
        Alcotest.(check string)
          spelling
          (Keeper_config.invalid_name_error "Foo")
          (refusal target))
      [ "a new Keeper", [ "target", `String "keeper_create"; "keeper_name", `String "Foo" ]
      ; "a new Keeper as an object", object_target "keeper_create"
      ; "an existing Keeper", [ "target", `String "keeper:Foo" ]
      ; "an existing Keeper as an object", object_target "keeper_toml"
      ])
;;

let test_a_refused_create_records_no_owner () =
  with_fixture (fun ~config fx ->
    let name = "dashboard-existing" in
    let path = definition_path ~config name in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun oc ->
      Out_channel.output_string oc (Printf.sprintf "[keeper]\nname = %S\n" name));
    let caller = Some (admin_caller fx) in
    Alcotest.(check int)
      "a create over an existing definition is refused as a conflict"
      409
      (status_of (create ~config ~caller ~dry_run:false name));
    Alcotest.(check string) "the refused create records no owner" "none" (owner_label fx name))
;;

(* Reject incomplete definitions before the patch records an owner or writes
   a file. Each refusal supplies the other facts boot requires. *)
let test_a_create_boot_would_refuse_is_refused () =
  with_fixture (fun ~config fx ->
    let caller = Some (admin_caller fx) in
    let refused ~field name changes =
      List.iter
        (fun dry_run ->
          let response = create ~changes ~config ~caller ~dry_run name in
          Alcotest.(check int) (name ^ ": refused as invalid") 422
            (status_of response);
          match response with
          | Error (_, body) ->
            let open Yojson.Safe.Util in
            Alcotest.(check (option string)) (name ^ ": the editor can identify the rejected field")
              (Some field) (body |> member "error" |> member "field" |> to_string_option)
          | Ok _ -> Alcotest.fail "an invalid declaration was accepted")
        [ true; false ];
      Alcotest.(check string) (name ^ ": no owner") "none" (owner_label fx name);
      Alcotest.(check bool) (name ^ ": no file") false (definition_exists ~config name)
    in
    let invalid_role = refused ~field:"keeper.instructions" in
    invalid_role "no-role" docker;
    invalid_role "blank-role" (set_keeper "instructions" " \n\t " :: docker);
    invalid_role "placeholder-role" (set_keeper "instructions" "OPERATOR_TODO" :: docker);
    refused ~field:"keeper.sandbox_profile" "no-profile" [ instructions ];
    let missing_image = refused ~field:"keeper.sandbox_image" in
    missing_image "docker-no-image" [ instructions; set_keeper "sandbox_profile" "docker" ];
    let vm = [ instructions; set_keeper "sandbox_profile" "microvm" ] in
    (match Keeper_microvm_backend.default_for_host () with
     | None -> refused ~field:"keeper.microvm_backend" "microvm-no-runtime" vm
     | Some _ -> missing_image "microvm-host-runtime" vm);
    let backend = Keeper_microvm_backend.(to_string Microsandbox) in
    missing_image "microvm-no-image" (set_keeper "microvm_backend" backend :: vm);
    missing_image "docker-blank-image"
      [ instructions; set_keeper "sandbox_profile" "docker"; set_keeper "sandbox_image" " " ];
    missing_image "docker-invalid-image"
      [ instructions; set_keeper "sandbox_profile" "docker"; set_keeper "sandbox_image" "bad/tag" ];
    refused ~field:"keeper.microvm_backend" "invalid-vm-backend"
      (set_keeper "microvm_backend" "unrecognized" :: vm);
    refused ~field:"keeper.activation_mode" "invalid-activation"
      (set_keeper "activation_mode" "sometimes" :: bootable);
    refused ~field:"keeper.max_context_override" "wrong-limit-type"
      (set_keeper "max_context_override" "128001" :: bootable);
    refused ~field:"keeper.docker_memory" "docker-memory-too-small"
      (set_keeper "docker_memory" "5m" :: bootable);
    refused ~field:"keeper.docker_memory" "docker-memory-overflow"
      (set_keeper "docker_memory" "8796093022208m" :: bootable);
    refused ~field:"keeper.docker_pids_limit" "docker-pid-floor"
      (set_keeper_int "docker_pids_limit" 31 :: bootable);
    refused ~field:"keeper.docker_nofile_limit" "docker-file-floor"
      (set_keeper_int "docker_nofile_limit" 1023 :: bootable);
    refused ~field:"keeper.docker_tmpfs_size" "docker-tmpfs-units"
      (set_keeper "docker_tmpfs_size" "512" :: bootable);
    refused ~field:"keeper.docker_pids_limit" "docker-pid-type"
      (set_keeper "docker_pids_limit" "64" :: bootable);
    refused ~field:"keeper.remote_endpoint" "remote-no-endpoint"
      [ instructions; set_keeper "sandbox_profile" "remote_ssh" ];
    let name = "remote-made" in
    Alcotest.(check int)
      "remote_ssh is created with its endpoint and no image"
      200
      (status_of
         (create
            ~changes:
              [ instructions
              ; set_keeper "sandbox_profile" "remote_ssh"
              ; set_keeper "remote_endpoint" "lab"
              ]
            ~config
            ~caller
            ~dry_run:false
            name));
    Alcotest.(check bool) "its definition is written" true (definition_exists ~config name))
;;

let keeper_field ~config target full_key =
  match
    Config_schema_projection.read ~base_path:config.Workspace.base_path ~target ()
  with
  | Error _ -> Alcotest.fail "the schema does not read"
  | Ok schema ->
    (match
       List.concat_map
         (fun (category : Config_schema_projection.category_spec) -> category.fields)
         schema.Config_schema_projection.categories
       |> List.find_opt (fun (field : Config_schema_projection.field_spec) ->
         String.equal field.full_key full_key)
     with
     | Some field -> field
     | None -> Alcotest.fail ("the schema has no " ^ full_key))
;;

let sandbox_image_kind ~config target =
  (keeper_field ~config target "keeper.sandbox_image").kind
;;

let policy_backends ~config target =
  let open Yojson.Safe.Util in
  match Config_schema_projection.read ~base_path:config.Workspace.base_path ~target () with
  | Error _ -> Alcotest.fail "cannot load the Keeper schema"
  | Ok schema ->
    let fields = Config_schema_projection.schema_data_to_json schema
      |> member "categories" |> to_list
      |> List.concat_map (fun category -> member "fields" category |> to_list) in
    match List.find_opt (fun row -> member "full_key" row = `String "keeper.network_mode") fields with
    | None -> Alcotest.fail "the network editor is missing"
    | Some row -> member "policy_backends" row |> to_list |> List.map to_string
;;

let test_create_firecracker_keeper () =
  with_fixture (fun ~config fx ->
    let name = "firecracker-made" in
    let field = keeper_field ~config Config_schema_projection.Target_keeper_create
        "keeper.microvm_backend" in
    let declared_default = match field.default_value with
      | Config_schema_projection.Val_null -> None
      | Config_schema_projection.Val_string value -> Some value
      | _ -> Alcotest.fail "invalid default microVM runtime" in
    Alcotest.(check (option string)) "the editor resolves an omitted runtime like boot"
      (Option.map Keeper_microvm_backend.to_string (Keeper_microvm_backend.default_for_host ()))
      declared_default;
    Alcotest.(check bool) "a host default is not a declared runtime" true
      (field.current_value = Config_schema_projection.Val_null);
    let selected = match field.kind with
      | Shared_types.Config_field_kind.Enum {first; rest} ->
        (match List.find_opt (String.equal "firecracker") (first :: rest) with
         | Some value -> value
         | None -> Alcotest.fail "Firecracker is missing from the runtime picker")
      | _ -> Alcotest.fail "the VM backend cannot be selected" in
    let supported = policy_backends ~config Config_schema_projection.Target_keeper_create in
    Alcotest.(check bool) "the creation editor offers policy for this runtime" true
      (List.mem selected supported);
    let changes =
      [ instructions; set_keeper "sandbox_profile" "microvm"; set_keeper "sandbox_image" "base"
      ; set_keeper "microvm_backend" selected; set_keeper "network_mode" "policy" ] in
    Alcotest.(check int) "Keeper created" 200
      (status_of (create ~changes ~config ~caller:(Some (admin_caller fx)) ~dry_run:false name));
    let settings = policy_backends ~config (Config_schema_projection.Target_keeper name) in
    List.iter (fun backend ->
        let id = Keeper_microvm_backend.to_string backend in
        let proxy = Option.is_some (Keeper_microvm_backend.policy_transport backend) in
        Alcotest.(check bool) ("creation offers a working proxy for " ^ id) proxy (List.mem id supported);
        Alcotest.(check bool) ("settings offer a working proxy for " ^ id) proxy (List.mem id settings))
      Keeper_microvm_backend.all;
    match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path:config.Workspace.base_path name with
    | Error error -> Alcotest.fail error.detail
    | Ok profile ->
      Alcotest.(check bool) "the saved profile selects Firecracker at boot" true
        (profile.microvm_backend = Some Keeper_microvm_backend.Firecracker);
      Alcotest.(check bool) "the saved profile requests the allowlist proxy" true
        (profile.network_mode = Some Keeper_types_profile_sandbox.Network_policy))
;;

let test_a_switch_the_file_sets_is_shown () =
  with_fixture (fun ~config fx ->
    let name = "always-allowed" in
    let always_allow =
      `Assoc
        [ "op", `String "set_bool"
        ; "table", `String "keeper"
        ; "key", `String "always_allow"
        ; "value", `Bool true
        ]
    in
    Alcotest.(check int) "a Keeper is created" 200
      (status_of
         (create
            ~changes:(always_allow :: bootable)
            ~config
            ~caller:(Some (admin_caller fx))
            ~dry_run:false
            name));
    match
      (keeper_field ~config (Config_schema_projection.Target_keeper name) "keeper.always_allow")
        .current_value
    with
    | Config_schema_projection.Val_bool true -> ()
    | _ -> Alcotest.fail "the settings do not show the switch the file sets")
;;

(* The create dialog picks from the names this binary ships. An existing
   Keeper's file may name one it no longer ships, so its field stays a line. *)
let test_a_new_keeper_picks_a_shipped_image () =
  with_fixture (fun ~config fx ->
    (match sandbox_image_kind ~config Config_schema_projection.Target_keeper_create with
     | Shared_types.Config_field_kind.Enum { first; rest } ->
       Alcotest.(check bool) "base is offered" true (List.mem "base" (first :: rest))
     | _ -> Alcotest.fail "the create field is not a list of shipped names");
    let name = "existing-image" in
    Alcotest.(check int) "a Keeper is created" 200
      (status_of (create ~config ~caller:(Some (admin_caller fx)) ~dry_run:false name));
    match sandbox_image_kind ~config (Config_schema_projection.Target_keeper name) with
    | Shared_types.Config_field_kind.Line -> ()
    | _ -> Alcotest.fail "an existing Keeper's image field is not a line")
;;

(* The step of [main] makes the runtime [alpha.one], and its name goes away
   when the step changes: a Keeper is offered the order and put on that only. *)
let one_order =
  {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "alpha", model = "one" }]

[runtime.services.alpha.models.one]
max-context = 64000
tools-support = true

[providers.alpha]
protocol = "openai-compatible-http"
endpoint = "https://alpha.invalid/v1"
|}
;;

let write_runtime_toml ~config text =
  let runtime_path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:config.Workspace.base_path
  in
  Fs_compat.mkdir_p (Filename.dirname runtime_path);
  Out_channel.with_open_bin runtime_path (fun oc -> Out_channel.output_string oc text)
;;

let test_keeper_choices_follow_workspace_files () =
  with_fixture (fun ~config fx ->
    let base_path = config.Workspace.base_path in
    let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    let write path text =
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)
    in
    let group id text = write (Filename.concat root ("groups/" ^ id ^ ".toml")) text in
    let runtime = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
    write runtime
      (one_order ^ {|
[exec.ssh.endpoints.builder]
host = "example.invalid"
user = "operator"
remote_root = "/work"

[exec.ssh.endpoints.pool]
host = "127.0.0.1"
user = "worker"
remote_root = "/masc-work"
workspace_pool = "firecracker"
default_for_new_keepers = true
|});
    group "editors" "[group]\nname = \"Editorial desk\"\n";
    group "empty" "[group]\nname = \"No members yet\"\n";
    group "broken" "[group]\nname = 42\n";
    let offered target key expected =
      match (keeper_field ~config target key).kind with
      | Shared_types.Config_field_kind.Enum { first; rest } ->
        Alcotest.(check (list string)) key expected (first :: rest)
      | _ -> Alcotest.fail (key ^ " did not offer a choice")
    in
    let creation = Config_schema_projection.Target_keeper_create in
    offered creation "keeper.remote_endpoint" [ "builder"; "pool" ];
    let connection = keeper_field ~config creation "keeper.remote_endpoint" in
    Alcotest.(check (list string)) "only the pool is offline" [ "pool" ] connection.workspace_pools;
    (match connection.default_value with
     | Val_string id -> Alcotest.(check string) "pool default" "pool" id
     | _ -> Alcotest.fail "the pool was not offered on creation");
    let name = "on-the-desk" in
    let caller = Some (admin_caller fx) in
    let changes = [ instructions; set_keeper "group" "editors"; set_keeper "sandbox_profile" "remote_ssh";
                    set_keeper "remote_endpoint" "builder" ] in
    Alcotest.(check int) "the chosen names are accepted" 200
      (status_of (create ~changes ~config ~caller ~dry_run:false name));
    let target = Config_schema_projection.Target_keeper name in
    offered target "keeper.group" [ "editors"; "empty" ];
    offered target "keeper.remote_endpoint" [ "builder"; "pool" ];
    let stored = keeper_field ~config target "keeper.remote_endpoint" in
    (match stored.current_value, stored.default_value with
     | Val_string id, Val_null -> Alcotest.(check string) "explicit endpoint" "builder" id
     | _ -> Alcotest.fail "the new-Keeper default leaked into an existing Keeper");
    group "editors" "[group]\nname = false\n";
    offered target "keeper.group" [ "empty" ];
    (match (keeper_field ~config target "keeper.group").current_value with
     | Config_schema_projection.Val_string id ->
       Alcotest.(check string) "a stranded Keeper still shows its stored group" "editors" id
     | _ -> Alcotest.fail "the existing group id was lost");
    write runtime one_order;
    match (keeper_field ~config target "keeper.remote_endpoint").kind with
    | Shared_types.Config_field_kind.Line -> ()
    | _ -> Alcotest.fail "an empty registry should allow entering a name")
;;

let test_a_new_keeper_is_put_on_an_order_only () =
  with_fixture (fun ~config fx ->
    write_runtime_toml ~config one_order;
    (match
       (keeper_field
          ~config
          Config_schema_projection.Target_keeper_create
          "runtime.assignments.runtime")
         .kind
     with
     | Shared_types.Config_field_kind.Runtime_target { first; rest } ->
       Alcotest.(check (list string)) "the orders are offered" [ "main" ] (first :: rest)
     | _ -> Alcotest.fail "the field is not a list of orders");
    let preview order =
      status_of
        (create
           ~changes:(set "runtime.assignments" "runtime" order :: bootable)
           ~config
           ~caller:(Some (admin_caller fx))
           ~dry_run:true
           "on-an-order")
    in
    Alcotest.(check int) "an order is taken" 200 (preview "main");
    Alcotest.(check int) "the runtime of its step is not" 422 (preview "alpha.one"))
;;

(* A Keeper whose runtime.toml cannot be read is not a Keeper without an order,
   and its own settings stay open. *)
let test_an_order_nobody_can_read_is_said () =
  with_fixture (fun ~config fx ->
    let name = "put-on-main" in
    Alcotest.(check int) "a Keeper is created" 200
      (status_of (create ~config ~caller:(Some (admin_caller fx)) ~dry_run:false name));
    let assigned = one_order ^ Printf.sprintf "\n[runtime.assignments]\n%s = \"main\"\n" name in
    let order_in text =
      write_runtime_toml ~config text;
      keeper_field
        ~config
        (Config_schema_projection.Target_keeper name)
        "runtime.assignments.runtime"
    in
    (match order_in assigned with
     | { Config_schema_projection.current_value = Val_string order
       ; problem = None
       ; writable = true
       ; _
       } -> Alcotest.(check string) "the order it is put on" "main" order
     | _ -> Alcotest.fail "the settings do not show the order of the Keeper");
    List.iter
      (fun (label, text) ->
         let field = order_in text in
         Alcotest.(check bool) (label ^ " is said") true (Option.is_some field.problem);
         Alcotest.(check bool) (label ^ " takes no order") false field.writable)
      [ "a file that is not TOML", assigned ^ "[runtime.assignments\n"
      ; "a file that MASC refuses", assigned ^ "[providers.beta]\nprotocol = 1\n"
      ])
;;

(* The answer to one change of a file that exists. It writes nothing. *)
let preview ~config ~caller ~target change =
  Patch.config_patch_json
    ~config
    ~actor:"dashboard-test"
    ~caller
    ~body_str:
      (Yojson.Safe.to_string
         (`Assoc
             [ "target", `String target; "dry_run", `Bool true; "changes", `List [ change ] ]))
    ()
;;

let changed_lines label = function
  | Ok answer ->
    Yojson.Safe.Util.(answer |> member "data" |> member "unified_diff" |> to_string)
    |> String.split_on_char '\n'
  | Error (_, refusal) -> Alcotest.failf "%s: %s" label (Yojson.Safe.to_string refusal)
;;

let with_a_keeper f =
  with_fixture (fun ~config fx ->
    let caller = Some (admin_caller fx) in
    let name = "alice" in
    Alcotest.(check int) "a Keeper is created" 200
      (status_of (create ~config ~caller ~dry_run:false name));
    f ~config ~name (preview ~config ~caller))
;;

(* TOML spells one name in several ways, and the change of an order is known by
   the name of its table. A quoted one went to the Keeper's file, which holds no
   order. *)
let test_an_order_changes_however_its_table_is_spelled () =
  with_a_keeper (fun ~config ~name preview ->
    write_runtime_toml ~config one_order;
    let put_on_main table =
      changed_lines table (preview ~target:("keeper:" ^ name) (set table "runtime" "main"))
    in
    let plain = put_on_main "keeper" in
    Alcotest.(check bool) "the Keeper is put on the order" true
      (List.mem ("+" ^ name ^ " = \"main\"") plain);
    List.iter
      (fun table -> Alcotest.(check (list string)) table plain (put_on_main table))
      [ {|"keeper"|}; "'keeper'"; {|"k\u0065eper"|}; {|runtime."assignments"|} ])
;;

(* A name with an escape in it got a setting past the check of its connector,
   which then did not start. *)
let test_a_connector_setting_is_checked_however_its_table_is_spelled () =
  with_fixture (fun ~config fx ->
    write_runtime_toml ~config one_order;
    let reply_mode table mode =
      status_of
        (preview
           ~config
           ~caller:(Some (admin_caller fx))
           ~target:"runtime"
           (set table "reply_mode" mode))
    in
    List.iter
      (fun table ->
         Alcotest.(check int) (table ^ " takes a mode there is") 200 (reply_mode table "self-chat");
         Alcotest.(check int) (table ^ " takes no other") 422 (reply_mode table "everyone"))
      [ "imessage"; {|"imessage"|}; {|"imessag\u0065"|} ])
;;

(* A Keeper's name may hold a dot, so its key in a table stands in quotes. The
   settings screens send the key of a row back as they got it. *)
let test_a_setting_whose_name_needs_quotes_is_saved () =
  with_fixture (fun ~config fx ->
    write_runtime_toml
      ~config
      (one_order ^ "\n[voice.tts.agent_voices]\n\"night.desk\" = \"Yuna\"\n");
    let row =
      keeper_field
        ~config
        Config_schema_projection.Target_runtime
        {|voice.tts.agent_voices."night.desk"|}
    in
    Alcotest.(check bool) "the row can be changed" true row.writable;
    let lines =
      preview
        ~config
        ~caller:(Some (admin_caller fx))
        ~target:"runtime"
        (set row.table row.key "Sora")
      |> changed_lines "the voice"
    in
    Alcotest.(check bool) "the new voice is on its line" true
      (List.mem {|+"night.desk" = "Sora"|} lines))
;;

(* A name that is no text was read as one that is not there, so the change went
   on with the other names. *)
let test_a_name_that_is_no_text_is_refused () =
  with_a_keeper (fun ~config:_ ~name preview ->
    List.iter
      (fun (wrong, others) ->
         let change =
           `Assoc
             ((wrong, `Int 5)
              :: ("value", `String "Check the release.")
              :: List.map (fun (field, text) -> field, `String text) others)
         in
         match preview ~target:("keeper:" ^ name) change with
         | Ok _ -> Alcotest.failf "a change with the %s 5 is taken" wrong
         | Error (_, refusal) ->
           Alcotest.(check string) "the refusal names it" ("changes[0]." ^ wrong)
             Yojson.Safe.Util.(refusal |> member "error" |> member "field" |> to_string))
      [ "op", [ "table", "keeper"; "key", "instructions" ]
      ; "table", [ "key", "keeper.instructions" ]
      ; "key", [ "full_key", "keeper.instructions" ]
      ; "full_key", [ "table", "keeper"; "key", "instructions" ]
      ])
;;

(* [null] takes a setting out for a change that says so or names no op. Any
   other op names something else to do, and it took the setting out as well. *)
let test_null_removes_only_when_the_op_says_so () =
  with_a_keeper (fun ~config ~name preview ->
    write_runtime_toml
      ~config
      (one_order ^ Printf.sprintf "\n[runtime.assignments]\n%s = \"main\"\n" name);
    let taken_off op =
      preview
        ~target:("keeper:" ^ name)
        (`Assoc (op @ [ "table", `String "keeper"; "key", `String "runtime"; "value", `Null ]))
    in
    let named op = [ "op", `String op ] in
    List.iter
      (fun (label, op) ->
         Alcotest.(check bool) (label ^ " takes the Keeper off its order") true
           (List.mem ("-" ^ name ^ " = \"main\"") (changed_lines label (taken_off op))))
      [ "no op", []; "remove", named "remove" ];
    List.iter
      (fun op ->
         Alcotest.(check int) (op ^ " does not") 422 (status_of (taken_off (named op))))
      [ "set_string"; "rename" ])
;;

(* No settings file holds a setting above its tables. A switch written there
   under the name of a table was saved, and that table could not be written any
   more. One a person wrote by hand is shown, and no screen offers to change
   what the server refuses. *)
let test_a_setting_outside_every_table_is_refused () =
  with_fixture (fun ~config fx ->
    write_runtime_toml ~config ("debug = true\n" ^ one_order);
    let row = keeper_field ~config Config_schema_projection.Target_runtime "debug" in
    Alcotest.(check bool) "the row is not one to change" false row.writable;
    let switch =
      `Assoc
        [ "op", `String "set_bool"
        ; "table", `String row.table
        ; "key", `String row.key
        ; "value", `Bool false
        ]
    in
    match preview ~config ~caller:(Some (admin_caller fx)) ~target:"runtime" switch with
    | Ok _ -> Alcotest.fail "a setting above every table is taken"
    | Error (_, refusal) ->
      Alcotest.(check string) "the refusal asks for the table" "changes[0].table"
        Yojson.Safe.Util.(refusal |> member "error" |> member "field" |> to_string))
;;

(* The settings list what an inline table holds too. The editor writes the new
   value under a header, and a file that holds one table twice is no TOML. The
   person got a server error without a reason. *)
let test_a_change_that_repeats_a_table_is_refused () =
  with_fixture (fun ~config fx ->
    write_runtime_toml
      ~config
      (one_order ^ "\n[voice]\ntts = { default_voice = \"Yuna\" }\n");
    let row =
      keeper_field ~config Config_schema_projection.Target_runtime "voice.tts.default_voice"
    in
    Alcotest.(check int) "the person gets the reason" 422
      (status_of
         (preview
            ~config
            ~caller:(Some (admin_caller fx))
            ~target:"runtime"
            (set row.table row.key "Sora"))))
;;

let path_exists path =
  try
    ignore (Unix.lstat path : Unix.stats);
    true
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> false
;;

let write_snapshot path ~mtime content =
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc content);
  Unix.utimes path mtime mtime
;;

let test_prune_config_snapshots () =
  let root = Filename.temp_file "dashboard-snap-prune" ".dir" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root)
  @@ fun () ->
  let missing_dir = Filename.concat root "missing" in
  Alcotest.(check int)
    "missing dir returns 0"
    0
    (Patch.prune_config_snapshots ~snaps_dir:missing_dir ~keep:2);
  let snaps_dir = Filename.concat root "snapshots" in
  Unix.mkdir snaps_dir 0o700;
  let outside_target = Filename.concat root "target.toml" in
  write_snapshot outside_target ~mtime:10.0 "target";
  let snap name mtime =
    let p = Filename.concat snaps_dir name in
    write_snapshot p ~mtime name;
    p
  in
  let s_old_1 = snap "snap-100.toml" 100.0 in
  let s_old_2 = snap "snap-200.toml" 200.0 in
  let s_tie_a = snap "snap-300-a.toml" 300.0 in
  let s_tie_b = snap "snap-300-b.toml" 300.0 in
  let s_new = snap "snap-400.toml" 400.0 in
  let other_txt = snap "notes.txt" 50.0 in
  let other_bak = snap "snap-keep.bak" 50.0 in
  let other_toml = snap "other-500.toml" 50.0 in
  let snap_dir = Filename.concat snaps_dir "snap-dir.toml" in
  Unix.mkdir snap_dir 0o700;
  let evil_link = Filename.concat snaps_dir "snap-evil.toml" in
  Unix.symlink outside_target evil_link;
  Alcotest.(check int)
    "prunes oldest 3 regular snapshots"
    3
    (Patch.prune_config_snapshots ~snaps_dir ~keep:2);
  Alcotest.(check bool) "newest retained" true (path_exists s_new);
  Alcotest.(check bool) "same-mtime higher name retained" true (path_exists s_tie_b);
  Alcotest.(check bool) "same-mtime lower name removed" false (path_exists s_tie_a);
  Alcotest.(check bool) "older removed (200)" false (path_exists s_old_2);
  Alcotest.(check bool) "older removed (100)" false (path_exists s_old_1);
  Alcotest.(check bool) "non-snap .txt preserved" true (path_exists other_txt);
  Alcotest.(check bool) "non-.toml preserved" true (path_exists other_bak);
  Alcotest.(check bool) "non-snap- .toml preserved" true (path_exists other_toml);
  Alcotest.(check bool) "snap-*.toml dir preserved" true (path_exists snap_dir);
  Alcotest.(check bool) "snap-evil.toml symlink preserved" true (path_exists evil_link);
  Alcotest.(check bool) "symlink target preserved" true (path_exists outside_target);
  Alcotest.(check int)
    "keep=0 removes remaining regular snapshots"
    2
    (Patch.prune_config_snapshots ~snaps_dir ~keep:0);
  Alcotest.(check bool) "newest removed when keep=0" false (path_exists s_new);
  Alcotest.(check bool) "tie winner removed when keep=0" false (path_exists s_tie_b);
  Alcotest.(check bool) "symlink still preserved when keep=0" true (path_exists evil_link);
  Alcotest.(check bool) "dir still preserved when keep=0" true (path_exists snap_dir);
  Alcotest.(check bool) "non-snap file still preserved when keep=0" true (path_exists other_txt)
;;

let () =
  Alcotest.run
    "dashboard_keeper_create_owner"
    [ ( "create"
      , [ Alcotest.test_case
            "a created Keeper is an operator Keeper"
            `Quick
            test_a_created_keeper_is_an_operator_keeper
        ; Alcotest.test_case
            "Docker limits save, clear and inherit independently"
            `Quick test_docker_limits_inherit_independently
        ; Alcotest.test_case
            "keyboard input corrects each missing field before the Keeper is written"
            `Quick
            test_correct_creation_from_the_keyboard
        ; Alcotest.test_case
            "a created Keeper works when the person chose"
            `Quick
            test_a_created_keeper_works_when_the_person_chose
        ; Alcotest.test_case
            "preview and commit refuse a name with only a snapshot"
            `Quick
            test_create_does_not_adopt_a_snapshot
        ; Alcotest.test_case
            "only a usable role can replace the saved instructions"
            `Quick
            test_a_role_edit_does_not_break_boot
        ; Alcotest.test_case
            "a saved file is told to the sandbox screens"
            `Quick
            test_a_saved_file_is_told_to_the_sandbox_screens
        ; Alcotest.test_case
            "a hand-written file is judged as boot judges it"
            `Quick
            test_a_hand_written_file_is_judged_as_boot_judges_it
        ; Alcotest.test_case
            "a person's Keeper name is refused"
            `Quick
            test_a_person_keepers_name_is_refused
        ; Alcotest.test_case
            "a person's definition is not opened"
            `Quick
            test_a_persons_definition_is_not_opened
        ; Alcotest.test_case
            "a refused name is told why"
            `Quick
            test_a_refused_name_is_told_why
        ; Alcotest.test_case
            "a refused create records no owner"
            `Quick
            test_a_refused_create_records_no_owner
        ; Alcotest.test_case
            "a create boot would refuse is refused"
            `Quick
            test_a_create_boot_would_refuse_is_refused
        ; Alcotest.test_case
            "a new Keeper picks a shipped image"
            `Quick
            test_a_new_keeper_picks_a_shipped_image
        ; Alcotest.test_case
            "the selected Firecracker backend and network reach the stored profile"
            `Quick
            test_create_firecracker_keeper
        ; Alcotest.test_case
            "the settings show a switch the file sets"
            `Quick
            test_a_switch_the_file_sets_is_shown
        ; Alcotest.test_case
            "group and SSH choices follow the workspace files"
            `Quick
            test_keeper_choices_follow_workspace_files
        ; Alcotest.test_case
            "a new Keeper is put on an order only"
            `Quick
            test_a_new_keeper_is_put_on_an_order_only
        ; Alcotest.test_case
            "an order nobody can read is said"
            `Quick
            test_an_order_nobody_can_read_is_said
        ] )
    ; ( "change"
      , [ Alcotest.test_case
            "an order changes however its table is spelled"
            `Quick
            test_an_order_changes_however_its_table_is_spelled
        ; Alcotest.test_case
            "a connector's setting is checked however its table is spelled"
            `Quick
            test_a_connector_setting_is_checked_however_its_table_is_spelled
        ; Alcotest.test_case
            "a setting whose name needs quotes is saved"
            `Quick
            test_a_setting_whose_name_needs_quotes_is_saved
        ; Alcotest.test_case
            "a name that is no text is refused"
            `Quick
            test_a_name_that_is_no_text_is_refused
        ; Alcotest.test_case
            "null removes only when the op says so"
            `Quick
            test_null_removes_only_when_the_op_says_so
        ; Alcotest.test_case
            "a setting outside every table is refused"
            `Quick
            test_a_setting_outside_every_table_is_refused
        ; Alcotest.test_case
            "a change that repeats a table is refused"
            `Quick
            test_a_change_that_repeats_a_table_is_refused
        ] )
    ; ( "snapshots"
      , [ Alcotest.test_case
            "prune_config_snapshots retains newest regular snap-*.toml files only"
            `Quick
            test_prune_config_snapshots
        ] )
    ]
;;
