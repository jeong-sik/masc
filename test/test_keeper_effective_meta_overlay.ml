module Workspace = Masc.Workspace
module Store = Masc.Keeper_meta_store
module Profile = Masc.Keeper_types_profile
module Keeper_schema = Masc.Keeper_schema
module Status_detail = Masc.Keeper_status_detail
module Status_options_defaults = Masc.Keeper_status_options_defaults
module Turn_setup = Masc.Keeper_turn_setup
module Turn = Masc.Keeper_turn
module Keeper_tool_surface = Masc.Keeper_tool_surface
module Keeper_tool_surface_ops = Masc.Keeper_tool_surface_ops
module Heartbeat_presence = Masc.Keeper_heartbeat_loop_presence
module Turn_up_args = Masc.Keeper_turn_up_args
module Turn_up_config = Masc.Keeper_turn_up_config_persistence
(* [Runtime] (init_default) lives in the unwrapped [masc_runtime] library, so it
   is referenced directly (not via [Masc.]); [Keeper_runtime] (ensure_keeper_meta)
   lives in the main [masc] library. Same pattern as test_keeper_lifecycle_registry_dispatch. *)
module Keeper_runtime = Masc.Keeper_runtime
module Pre_dispatch = Masc.Keeper_unified_turn_pre_dispatch
module Sandbox_control = Masc.Keeper_sandbox_control

let with_owner_inventory_env config f =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  (match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error error ->
     Alcotest.fail (Masc.Keeper_owner_registry.install_error_to_string error));
  f ~env ~sw
;;

let with_owner_inventory config f = with_owner_inventory_env config (fun ~env:_ ~sw:_ -> f ())

let temp_dir () =
  let path = Filename.temp_file "keeper-effective-meta-" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)

let runtime_toml =
  {|
[runtime]
default = "main"

[providers.test_provider]
display-name = "Test Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[runtime.orders.main]
steps = [{ service = "test_provider", model = "test-model" }]

[runtime.services.test_provider.models.test-model]
max-context = 8192
tools-support = true
|}
;;

let init_runtime_default_for_tests () =
  let path = Filename.temp_file "keeper_effective_meta_runtime_" ".toml" in
  write_file path runtime_toml;
  match Runtime.init_default ~config_path:path with
  | Ok () -> ()
  | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e
;;

let rec rm_rf path =
  try
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Sys.readdir path
        |> Array.iter (fun name -> rm_rf (Filename.concat path name));
        Unix.rmdir path)
      else Sys.remove path
  with _ -> ()

let json_string_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`String value) -> Some value
      | _ -> None)
  | _ -> None

let json_field key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let json_bool_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Bool value) -> Some value
      | _ -> None)
  | _ -> None

let json_int_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Int value) -> Some value
      | _ -> None)
  | _ -> None

let json_assoc_field key = function
  | `Assoc fields -> (
      match List.assoc_opt key fields with
      | Some (`Assoc nested) -> `Assoc nested
      | _ -> `Null)
  | _ -> `Null

let with_config_dir f =
  let base = temp_dir () in
  let config_dir = Filename.concat base ".masc/config" in
  let keepers_dir = Filename.concat config_dir "keepers" in
  mkdir_p keepers_dir;
  Fun.protect
    ~finally:(fun () -> rm_rf base)
    (fun () ->
      Masc_test_deps.with_workspace base (fun () ->
        f ~base ~config_dir ~keepers_dir))

let seed_runtime_meta config name =
  let json =
    `Assoc
      [
        ("name", `String name);
        ("trace_id", `String ("trace-" ^ name));
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Error err -> Alcotest.fail err
  | Ok meta -> (
      match Store.replace_snapshot config meta with
      | Ok () -> meta
  | Error err -> Alcotest.failf "write_meta failed: %s" err)

(* [microvm_backend] is a required parameter rather than an optional one: an
   optional with no positional after it cannot be erased, and every call site
   that omitted it would become a partial application the compiler accepts and
   the test never runs. *)
let write_keeper_toml_with_backend ~keepers_dir ~name ~sandbox_profile
      ~microvm_backend ~instructions =
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    (Printf.sprintf
       {|[keeper]
sandbox_profile = "%s"
%s%sinstructions = %S
|}
       sandbox_profile
       (if String.equal sandbox_profile "remote_ssh" then "" else "sandbox_image = \"base\"\n")
       (match microvm_backend with
        | None -> ""
        | Some backend -> Printf.sprintf "microvm_backend = %S\n" backend)
       instructions)

let write_keeper_toml ~keepers_dir ~name ~sandbox_profile ~instructions =
  write_keeper_toml_with_backend ~keepers_dir ~name ~sandbox_profile
    ~microvm_backend:None ~instructions

let write_keeper_agent ~keepers_dir ~name instructions =
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker" ~instructions

let status_instructions_with ?(agent_name = "test-agent") ?name config =
  let args =
    match name with
    | Some name -> `Assoc [ ("name", `String name); ("fast", `Bool true) ]
    | None -> `Assoc [ ("fast", `Bool true) ]
  in
  let result =
    Status_detail.handle_keeper_status_config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
      ~config
      ~agent_name
      args
  in
  if not (Profile.tool_result_success result) then
    Alcotest.failf "status failed: %s" (Profile.tool_result_body result);
  let json = Yojson.Safe.from_string (Profile.tool_result_body result) in
  match json_string_field "instructions" json with
  | Some instructions -> instructions
  | None -> Alcotest.fail "status response missing instructions"

let status_instructions config name = status_instructions_with ~name config

let status_json_with ?(agent_name = "test-agent") ?name config =
  let args =
    match name with
    | Some name -> `Assoc [ ("name", `String name); ("fast", `Bool true) ]
    | None -> `Assoc [ ("fast", `Bool true) ]
  in
  let result =
    Status_detail.handle_keeper_status_config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn ~config ~agent_name args
  in
  if not (Profile.tool_result_success result) then
    Alcotest.failf "status failed: %s" (Profile.tool_result_body result);
  Yojson.Safe.from_string (Profile.tool_result_body result)

let status_json_with_args config args =
  let result =
    Status_detail.handle_keeper_status_config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
      ~config
      ~agent_name:"test-agent"
      args
  in
  if not (Profile.tool_result_success result) then
    Alcotest.failf "status failed: %s" (Profile.tool_result_body result);
  Yojson.Safe.from_string (Profile.tool_result_body result)

let status_result_with_args config args =
  Status_detail.handle_keeper_status_config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn
    ~config
    ~agent_name:"test-agent"
    args

let resolved_keeper_name config name =
  match
    Keeper_tool_surface_ops.resolve_keeper_name_config
      ~config
      (`Assoc [ ("name", `String name) ])
  with
  | Ok resolved -> resolved
  | Error err -> Alcotest.failf "resolve_keeper_name_config failed: %s" err

(* Typed existence for the channel-gate routes. Pins that the
   new keeper_exists_config answers through the same candidate spellings as
   the status resolver, and that unknown and invalid names are a typed
   [Ok false] — the answer the removed "keeper not found" substring
   classifier used to reverse-engineer out of a rendered error. *)
let test_keeper_exists_config_answers_typed () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "existsprobe" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"exists probe instructions";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let exists raw =
    match Status_detail.keeper_exists_config ~config raw with
    | Ok value -> value
    | Error err -> Alcotest.failf "keeper_exists_config failed: %s" err
  in
  Alcotest.(check bool) "canonical name exists" true (exists name);
  Alcotest.(check bool)
    "the wrapper spelling is not the keeper (RFC-0393)"
    false
    (exists "keeper-existsprobe-agent");
  Alcotest.(check bool) "unknown name is Ok false" false (exists "no-such-keeper");
  Alcotest.(check bool)
    "invalid name is Ok false, not an error"
    false
    (exists "not/a valid;name")

(* The keeper name is the only spelling a status/surface call
   understands — wrapper forms are ordinary (unknown) names. *)
let test_status_reads_the_keeper_name_only () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "aliasprobe" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"alias status instructions";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Alcotest.(check string)
    "the keeper name reaches its instructions"
    "alias status instructions"
    (status_instructions_with ~name config)

(* A name is a Keeper name before a file is opened for it: a text that leads
   out of the folder of the records is refused, and no answer quotes the file
   it leads to. *)
let test_no_record_is_read_for_a_name_no_keeper_can_have () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir:_ ->
  let config = Workspace.default_config base in
  let records = Workspace.keepers_runtime_dir config in
  mkdir_p records;
  let text = "words of another file" in
  write_file (Filename.concat (Filename.dirname records) "notes.json") text;
  let answer =
    Keeper_tool_surface_ops.keeper_status_body
      ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn ~config ~agent_name:"test-agent"
      (`Assoc [ ("name", `String "../notes"); ("fast", `Bool true) ])
  in
  Alcotest.(check bool) "the status is refused" false (Profile.tool_result_success answer);
  Alcotest.(check bool) "the answer holds none of the file" false
    (String_util.string_contains_substring ~needle:text (Profile.tool_result_body answer));
  match Store.read_effective_meta config "../notes" with
  | Ok None -> ()
  | Ok (Some _) -> Alcotest.fail "the file outside was read as a record"
  | Error detail -> Alcotest.failf "the file outside was opened: %s" detail

(* A caller who may not read the Keeper learns that it runs, not what it was
   told, and [withheld] names what was left out (RFC
   keeper-events-reach-their-readers D7). *)
let test_status_withholds_the_text_of_another_persons_keeper () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "personal" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"words for the owner";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Masc_test_rbac_fixture.with_fixture ~base_path:base
  @@ fun (accounts : Masc_test_rbac_fixture.t) ->
  Masc_test_rbac_fixture.create_person_keeper accounts
    ~owner:accounts.worker_user_id ~keeper_id:name ~engine_name:name;
  let seen_by keeper_caller =
    let result =
      Status_detail.handle_keeper_status_config ~keeper_caller ~config
        ~agent_name:"reader"
        (`Assoc [ ("name", `String name); ("fast", `Bool true) ])
    in
    if not (Profile.tool_result_success result) then
      Alcotest.failf "status failed: %s" (Profile.tool_result_body result);
    Profile.tool_result_body result
  in
  let quotes body =
    String_util.string_contains_substring ~needle:"words for the owner" body
  in
  let withheld body =
    match Yojson.Safe.Util.member "withheld" (Yojson.Safe.from_string body) with
    | `Null -> []
    | names -> List.map Yojson.Safe.Util.to_string (Yojson.Safe.Util.to_list names)
  in
  let linked person = Masc.Keeper_access.Slack_linked_person person in
  let owner = seen_by (linked accounts.worker_user_id) in
  Alcotest.(check bool) "the owner reads the instructions" true (quotes owner);
  Alcotest.(check bool) "and nothing of the text is withheld" false
    (List.mem "instructions" (withheld owner));
  List.iter
    (fun (who, caller, told_where_it_runs) ->
      let body = seen_by caller in
      Alcotest.(check bool) (who ^ " reads none of its text") false (quotes body);
      List.iter
        (fun part ->
          Alcotest.(check bool) (who ^ " is told of " ^ part) true
            (List.mem part (withheld body)))
        [ "instructions"; "proactive.last_reason" ];
      Alcotest.(check bool) (who ^ " is told where it runs") told_where_it_runs
        (not (List.mem "sandbox_live" (withheld body))))
    [ "another person", linked accounts.admin_user_id, true
    ; "an operator Keeper's turn", Masc.Keeper_access.Operator_keeper_turn, true
    ; "a turn nobody is named for", Masc.Keeper_access.Unresolved_turn, false
    ]

let test_keeper_surface_uses_the_name_verbatim () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "aliasmsg" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"verbatim keeper surface";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Alcotest.(check string)
    "the keeper name resolves for keeper surface tools"
    name
    (resolved_keeper_name config name)

let test_toml_overlay_reaches_effective_meta () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "delta" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Analyze carefully."
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Store.read_effective_meta config name with
  | Error err -> Alcotest.failf "read_effective_meta failed: %s" err
  | Ok None -> Alcotest.fail "expected seeded keeper meta"
  | Ok (Some meta) ->
      Alcotest.(check string)
        "sandbox_profile overlays from TOML"
        "docker"
        (Profile.sandbox_profile_to_string meta.sandbox_profile);
      Alcotest.(check string)
        "docker default network overlays from TOML profile"
        "none"
        (Profile.network_mode_to_string meta.network_mode)

let test_sandbox_log_target_uses_effective_meta () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "microvm-logs" in
  (* The runtime is declared, so the assertion below is host-independent and
     says what #32837 changed: the log backend is the Keeper's own runtime,
     not Apple's for every microvm Keeper. *)
  write_keeper_toml_with_backend ~keepers_dir ~name ~sandbox_profile:"microvm"
    ~microvm_backend:(Some "microsandbox")
    ~instructions:"Read the effective log backend.";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Sandbox_control.resolve_sandbox_log_target ~config ~keeper_name:name with
  | Error Sandbox_control.Sandbox_logs_keeper_not_found ->
    Alcotest.fail "expected seeded keeper meta"
  | Error (Sandbox_control.Sandbox_logs_meta_read_failed detail)
  | Error (Sandbox_control.Sandbox_logs_backend_failed detail) ->
    Alcotest.failf "sandbox log target resolution failed: %s" detail
  | Ok (Sandbox_control.Local_backend Sandbox_control.Docker_logs, _) ->
    Alcotest.fail "durable meta placeholder selected Docker for a microvm Keeper"
  | Ok (Sandbox_control.No_local_stream reason, _) ->
    Alcotest.failf "microvm Keeper reported no local stream: %s" reason
  | Ok (Sandbox_control.Local_backend (Sandbox_control.Micro_vm_logs resolved), effective_name) ->
    Alcotest.(check bool) "log reader uses the declared runtime" true
      (resolved = Masc.Keeper_microvm_backend.Microsandbox);
    Alcotest.(check string) "effective keeper name" name effective_name

(* The volume sweep starts from the
   Owner projection, which is durable meta. Its volumes come from the TOML. *)
let test_volume_sweep_names_volumes_from_effective_meta () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "microvm-volumes" in
  write_keeper_toml_with_backend ~keepers_dir ~name ~sandbox_profile:"microvm"
    ~microvm_backend:(Some "apple_container")
    ~instructions:"Name the image-backed volumes.";
  let config = Workspace.default_config base in
  let durable = seed_runtime_meta config name in
  let module Microvm = Masc.Keeper_sandbox_microvm in
  let module Watch = Masc.Keeper_volume_filesystem_watch in
  let base_path = config.base_path in
  let named = function
    | Ok name -> name
    | Error detail -> Alcotest.failf "volume name refused: %s" detail
  in
  let volumes work build =
    [ { Watch.name = named work; kind = Watch.Work }; { name = named build; kind = Watch.Build } ]
  in
  let legacy =
    volumes
      (Microvm.work_volume_name ~keeper_name:name)
      (Microvm.scoped_build_volume_name ~base_path ~keeper_name:name)
  in
  let scoped =
    volumes
      (Microvm.scoped_work_volume_name ~base_path ~keeper_name:name)
      (Microvm.scoped_build_volume_name ~base_path ~keeper_name:name)
  in
  let select probe = snd (Watch.select ~now:1. ~probe ~base_path durable) in
  let failed ~volume_name:_ = Microvm.Volume_probe_failed "listing failed" in
  let present listed ~volume_name =
    if List.exists (fun (volume : Watch.volume) -> String.equal volume.name volume_name) listed
    then Microvm.Volume_present
    else Microvm.Volume_absent
  in
  let check label volumes answer =
    Alcotest.(check bool) label true (answer = Watch.Established volumes)
  in
  let check_failed label known answer =
    match answer with
    | Watch.Established _ -> Alcotest.failf "%s: a failed listing named the volumes" label
    | Watch.Not_established _ ->
      Alcotest.(check bool) label true (Watch.known_volumes answer = known)
  in
  check_failed "a first listing that fails knows no volume" [] (select failed);
  Alcotest.(check bool) "and no work volume is named" true
    (Result.is_error (Watch.selected_work_volume ~base_path ~keeper_name:name));
  check "a legacy work volume" legacy (select (present legacy));
  check "the workspace-scoped pair" scoped (select (present scoped));
  check "the scoped pair before a legacy one" scoped (select (present (legacy @ scoped)));
  check_failed "a later listing that fails keeps the volumes" scoped (select failed);
  check_failed "so does the one after it" scoped (select failed);
  Alcotest.(check (result string string)) "the work volume is still named"
    (Microvm.scoped_work_volume_name ~base_path ~keeper_name:name)
    (Watch.selected_work_volume ~base_path ~keeper_name:name)

(* Named once and asserted by both tests below, so a reworded sentence is one
   edit rather than a pair that can drift apart. *)
let expected_no_local_stream_reason =
  "This Keeper runs on its configured SSH endpoint, so no container log \
   stream exists on this host; read the logs on the endpoint."

(* A remote_ssh Keeper owns no container here. That is the profile working as
   declared, so resolution answers a source rather than an error: the route
   that reads it must be able to say 200. *)
let test_sandbox_log_target_reports_no_local_stream_for_remote_ssh () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "remote-logs" in
  (* [write_keeper_toml] writes no [remote_endpoint]. The TOML is written out
     here so the fixture matches a deployed remote_ssh Keeper, which names the
     endpoint its dispatch reads. The loader does not require the key: it
     rejects [remote_endpoint] under any other profile, not its absence under
     this one. *)
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
sandbox_profile = "remote_ssh"
remote_endpoint = "test-endpoint"
instructions = "Run on the endpoint."
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Sandbox_control.resolve_sandbox_log_target ~config ~keeper_name:name with
  | Error Sandbox_control.Sandbox_logs_keeper_not_found ->
    Alcotest.fail "expected seeded keeper meta"
  | Error (Sandbox_control.Sandbox_logs_meta_read_failed detail)
  | Error (Sandbox_control.Sandbox_logs_backend_failed detail) ->
    Alcotest.failf "remote_ssh log target resolution failed: %s" detail
  | Ok (Sandbox_control.Local_backend _, _) ->
    Alcotest.fail "remote_ssh selected a local container backend"
  | Ok (Sandbox_control.No_local_stream reason, effective_name) ->
    Alcotest.(check string) "effective keeper name" name effective_name;
    Alcotest.(check string) "operator is told where the logs are"
      expected_no_local_stream_reason reason

(* The one [logs] branch that starts no process, and the branch this fix
   exists for. It pins the wire the TUI decoder parses: the same keys in
   the same order as the two local shapes, a null backend, an empty instance
   list, and the reason carried through. Without it the payload is asserted
   only by a hand-written fixture on the reader's side, which cannot notice
   the producer moving. *)
let test_logs_answer_no_local_stream_for_remote_ssh () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "remote-logs-json" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
sandbox_profile = "remote_ssh"
remote_endpoint = "test-endpoint"
instructions = "Run on the endpoint."
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match
    Sandbox_control.logs ~config ~keeper_name:name ~timeout_sec:5.0 ~tail:200
    |> Result.map Sandbox_control.logs_to_json
  with
  | Error Sandbox_control.Sandbox_logs_keeper_not_found ->
    Alcotest.fail "expected seeded keeper meta"
  | Error (Sandbox_control.Sandbox_logs_meta_read_failed detail)
  | Error (Sandbox_control.Sandbox_logs_backend_failed detail) ->
    Alcotest.failf "remote_ssh logs failed: %s" detail
  | Ok
      (`Assoc
        [ ("keeper", `String keeper)
        ; ("backend", `Null)
        ; ("state", `String state)
        ; ("reason", `String reason)
        ; ("reason_code", `String reason_code)
        ; ("kata_host_environment_alignment", `Null)
        ; ("tail", `Int tail)
        ; ("instances", `List instances)
        ]) ->
    Alcotest.(check string) "canonical keeper name" name keeper;
    Alcotest.(check string) "state" "no_local_stream" state;
    Alcotest.(check string) "reason" expected_no_local_stream_reason reason;
    Alcotest.(check string) "typed location" "remote_ssh" reason_code;
    Alcotest.(check int) "the requested tail is echoed" 200 tail;
    Alcotest.(check int) "no instances" 0 (List.length instances)
  | Ok payload ->
    Alcotest.failf "logs answered an unexpected shape: %s"
      (Yojson.Safe.to_string payload)

(* The direct-turn path holds profile defaults it loaded once and overlays with
   them, rather than re-reading the profile per use: two reads inside one turn
   could otherwise disagree. That is why the overlay is reachable on its own and
   not only through [effective_meta_result], which loads and applies together.

   Persisted runtime meta omits TOML-owned fields, so a turn reading it raw sees
   the wrong sandbox — the overlay is what makes the turn's meta effective. *)
let test_profile_defaults_overlay_applies_without_reloading () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "overlay-once" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Analyze carefully."
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let config = Workspace.default_config base in
  let persisted = seed_runtime_meta config name in
  match Profile.load_keeper_profile_defaults_result_for_base_path ~base_path:base name with
  | Error error ->
    Alcotest.failf
      "profile defaults load failed: %s"
      (Profile.keeper_toml_load_error_to_string error)
  | Ok defaults ->
    (match
       Masc.Keeper_meta_contract.effective_meta_of_profile_defaults defaults persisted
     with
     | Error error -> Alcotest.failf "overlay failed: %s" error
     | Ok effective ->
       Alcotest.(check string)
         "overlay carries the TOML sandbox onto persisted meta"
         "docker"
         (Profile.sandbox_profile_to_string effective.sandbox_profile);
       (* The same defaults applied twice must land on the same meta: the turn
          reuses one load, so the overlay cannot depend on when it runs. *)
       (match
          Masc.Keeper_meta_contract.effective_meta_of_profile_defaults defaults persisted
        with
        | Error error -> Alcotest.failf "second overlay failed: %s" error
        | Ok again ->
          Alcotest.(check string)
            "reapplying the same defaults is stable"
            (Profile.sandbox_profile_to_string effective.sandbox_profile)
            (Profile.sandbox_profile_to_string again.sandbox_profile)))
;;

(* A running record can still hold what an earlier version of the file said. *)
let test_an_absent_key_unsets_the_live_value () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "key-removed" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Analyze carefully."
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let live =
    { (seed_runtime_meta (Workspace.default_config base) name) with
      always_allow = Some true
    ; voice_always_allow = Some true
    }
  in
  match Profile.load_keeper_profile_defaults_result_for_base_path ~base_path:base name with
  | Error error ->
    Alcotest.failf
      "profile defaults load failed: %s"
      (Profile.keeper_toml_load_error_to_string error)
  | Ok defaults ->
    (match Masc.Keeper_meta_contract.effective_meta_of_profile_defaults defaults live with
     | Error error -> Alcotest.failf "overlay failed: %s" error
     | Ok effective ->
       Alcotest.(check (list (option bool)))
         "the approval queue is back"
         [ None; None ]
         [ effective.always_allow; effective.voice_always_allow ])
;;

let test_keeper_instructions_reach_meta_json () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "probe" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "keeper instructions"
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Store.read_effective_meta config name with
  | Error err -> Alcotest.failf "read_effective_meta failed: %s" err
  | Ok None -> Alcotest.fail "expected seeded keeper meta"
  | Ok (Some meta) ->
      Alcotest.(check string)
        "instructions overlay from Keeper AGENT"
        "keeper instructions"
        meta.instructions;
      let json = Masc.Keeper_meta_json.meta_to_json meta in
      Alcotest.(check (option string))
        "meta json keeps instructions snapshot"
        (Some "keeper instructions")
        (json_string_field "instructions" json);
      (match Masc.Keeper_meta_json.meta_of_json json with
       | Error err -> Alcotest.failf "meta json roundtrip failed: %s" err
       | Ok roundtrip ->
         Alcotest.(check string)
           "roundtrip keeps instructions"
           "keeper instructions"
           roundtrip.instructions);
      let status_result =
        Status_detail.handle_keeper_status_config ~keeper_caller:Masc.Keeper_access.Operator_keeper_turn ~config ~agent_name:"test-agent"
          (`Assoc [ ("name", `String name); ("fast", `Bool true) ])
      in
      if not (Profile.tool_result_success status_result) then
        Alcotest.failf "status failed: %s" (Profile.tool_result_body status_result);
      let status_json =
        Yojson.Safe.from_string (Profile.tool_result_body status_result)
      in
      Alcotest.(check (option string))
        "status keeps instructions snapshot"
        (Some "keeper instructions")
        (json_string_field "instructions" status_json)

let test_ensure_keeper_meta_persists_toml_identity_snapshot () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "omicron-improver" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Improve MASC autonomously"
sandbox_profile = "docker"
sandbox_image = "base"
docker_memory = "512m"
activation_mode = "autonomous"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let persisted =
    match Store.read_meta config name with
    | Ok (Some meta) -> meta
    | Ok None -> Alcotest.fail "expected seeded keeper meta"
    | Error err -> Alcotest.failf "read_meta failed: %s" err
  in
  let stale =
    {
      persisted with
      instructions = "stale instructions";
      activation_mode = Masc.Keeper_activation_mode.On_demand;
    }
  in
  (match Store.replace_snapshot config stale with
   | Ok () -> ()
   | Error err -> Alcotest.failf "write stale meta failed: %s" err);
  with_owner_inventory config @@ fun () ->
  let reconcile () =
    match Keeper_runtime.ensure_keeper_meta config name with
    | Ok meta -> meta
    | Error err -> Alcotest.failf "ensure_keeper_meta failed: %s" err
  in
  let returned = reconcile () in
  let own_memory (meta : Masc.Keeper_meta_contract.keeper_meta) =
    (meta.docker_limits.memory :> string option)
  in
  Alcotest.(check (option string)) "reconciliation keeps the declared limit"
    (Some "512m") (own_memory returned);
  Alcotest.(check (option string)) "the next read takes it from the file again"
    (Some "512m") (own_memory (reconcile ()));
  let disk_json = Yojson.Safe.from_file (Profile.keeper_meta_path config name) in
  let leaked_config_keys =
    match disk_json with
    | `Assoc fields ->
      fields
      |> List.filter_map (fun (key, _) ->
        if List.mem key Masc.Keeper_meta_json.current_field_names
        then None
        else Some key)
    | _ -> Alcotest.fail "expected keeper meta JSON object"
  in
  Alcotest.(check (list string))
    "disk meta contains only current fields"
    []
    leaked_config_keys;
  Alcotest.(check string)
    "returned instructions are TOML canonical"
    "Improve MASC autonomously"
    returned.instructions;
  Alcotest.(check bool)
    "returned proactive enabled is TOML canonical"
    true
    (Masc.Keeper_activation_mode.spontaneous returned.activation_mode);
  Alcotest.(check string)
    "returned sandbox_profile is TOML canonical"
    "docker"
    (Profile.sandbox_profile_to_string returned.sandbox_profile);
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Improve MASC autonomously"
sandbox_profile = "docker"
sandbox_image = "base"
activation_mode = "autonomous"
|};
  Alcotest.(check (option string)) "removal restores workspace inheritance on re-read"
    None (own_memory (reconcile ()))

let test_ensure_keeper_meta_preserves_live_usage_during_reconcile () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "reconcile-live-usage" in
  write_keeper_agent ~keepers_dir ~name "fresh instructions";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let persisted =
    match Store.read_meta config name with
    | Ok (Some meta) -> meta
    | Ok None -> Alcotest.fail "expected seeded keeper meta"
    | Error err -> Alcotest.failf "read_meta failed: %s" err
  in
  let stale = { persisted with instructions = "stale instructions" } in
  (match Store.replace_snapshot config stale with
   | Ok () -> ()
   | Error err -> Alcotest.failf "write stale meta failed: %s" err);
  Masc.Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path name stale);
      let reconciled =
        with_owner_inventory config (fun () ->
          (match
             Masc.Keeper_owner_registry.apply_meta
               ~base_path:config.base_path
               ~keeper_name:name
               (Masc.Keeper_owner_reducer.Commit_turn_runtime
                  { expected_trace_id = stale.runtime.trace_id
                  ; usage =
                      { turns = 0
                      ; input_tokens = 0
                      ; output_tokens = 0
                      ; total_tokens = 0
                      ; cost_usd = Keeper_cost_coverage.empty
                      ; last_turn_ts = stale.runtime.usage.last_turn_ts
                      ; last_input_tokens = 123
                      ; last_output_tokens = 4
                      ; last_total_tokens = 127
                      ; last_usage_reported_at = Some 1_700_000_000.0
                      ; last_latency_ms = stale.runtime.usage.last_latency_ms
                      }
                  ; counters = { proactive_count = 0; proactive_visible_count = 0 }
                  ; next_keeper_id = stale.keeper_id
                  ; next_trace_id = stale.runtime.trace_id
                  ; proactive_observation = Unchanged
                  ; usage_cursor = Unchanged
                  ; last_usage_resolution = Unchanged
                  ; message_scope_ack_id = Unchanged
                  ; updated_at = stale.updated_at
                  })
           with
           | Ok (Some _) -> ()
           | Ok None -> Alcotest.fail "owner usage commit removed metadata"
           | Error error ->
             Alcotest.fail
               (Masc.Keeper_owner_registry.command_error_to_string error));
          match Keeper_runtime.ensure_keeper_meta config name with
          | Ok meta -> meta
          | Error err -> Alcotest.failf "ensure_keeper_meta failed: %s" err)
      in
      Alcotest.(check int)
        "reconcile result preserves live observed input"
        123
        reconciled.runtime.usage.last_input_tokens;
      match Masc.Keeper_registry.get ~base_path:config.base_path name with
      | Some entry ->
        Alcotest.(check string)
          "reconcile installs fresh instructions"
          "fresh instructions"
          entry.meta.instructions;
        Alcotest.(check int)
          "reconcile preserves live observed input"
          123
          entry.meta.runtime.usage.last_input_tokens;
        Alcotest.(check (option (float 0.0)))
          "reconcile preserves live observation timestamp"
          (Some 1_700_000_000.0)
          entry.meta.runtime.usage.last_usage_reported_at
      | None -> Alcotest.fail "expected registered keeper after reconcile")

let declaration_sync_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    job |> member "name" |> to_string
    |> String.ends_with ~suffix:".sync_running_declarations")
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* A sweep's pass over the fleet: one keeper whose file was edited, one that
   already says what its file says, and one that the registry does not hold as
   running when the pass writes. *)
let test_a_sweep_syncs_running_keepers_from_one_pool_job () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let config = Workspace.default_config base in
  let base_path = config.base_path in
  let edited = "sweep-edited" and settled = "sweep-settled" and stopped = "sweep-stopped" in
  let seed name ~declared ~stored =
    write_keeper_agent ~keepers_dir ~name declared;
    let meta = { (seed_runtime_meta config name) with instructions = stored } in
    (match Store.replace_snapshot config meta with
     | Ok () -> ()
     | Error err -> Alcotest.failf "write stored meta failed: %s" err);
    meta
  in
  let edited_meta = seed edited ~declared:"edited instructions" ~stored:"old instructions" in
  let settled_meta = seed settled ~declared:"kept instructions" ~stored:"kept instructions" in
  ignore
    (seed stopped ~declared:"edited instructions" ~stored:"old instructions"
     : Masc.Keeper_meta_contract.keeper_meta);
  Masc.Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:Masc.Keeper_registry.For_testing.clear
  @@ fun () ->
  List.iter
    (fun (name, meta) ->
       ignore (Masc.Keeper_registry.For_testing.register ~base_path name meta))
    [ edited, edited_meta; settled, settled_meta ];
  with_owner_inventory_env config @@ fun ~env ~sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let stored name =
    match Store.read_meta config name with
    | Ok (Some meta) -> meta
    | Ok None -> Alcotest.failf "%s has no stored meta" name
    | Error err -> Alcotest.failf "read_meta failed: %s" err
  in
  let failed name =
    Option.is_some (Keeper_runtime.boot_meta_failure_for ~base_path ~name)
  in
  let settled_before = stored settled in
  let jobs = declaration_sync_jobs () in
  let sync () =
    Keeper_runtime.sync_running_declarations config [ edited; settled; stopped ]
  in
  sync ();
  Alcotest.(check int) "the fleet is one pool job" 1 (declaration_sync_jobs () - jobs);
  Alcotest.(check string) "an edited declaration is stored" "edited instructions"
    (stored edited).instructions;
  Alcotest.(check string) "a keeper in step is not written" settled_before.updated_at
    (stored settled).updated_at;
  Alcotest.(check string) "a keeper that is not running is left as it is" "old instructions"
    (stored stopped).instructions;
  let toml = Filename.concat keepers_dir (settled ^ ".toml") in
  let away = toml ^ ".away" in
  Sys.rename toml away;
  sync ();
  Alcotest.(check (pair bool bool)) "a declaration that does not load is recorded"
    (true, false) (failed settled, failed edited);
  Sys.rename away toml;
  sync ();
  Alcotest.(check bool) "the record goes when it loads again" false (failed settled)
;;

let test_turn_setup_uses_effective_meta () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "turnsetup" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Prepare the turn."
sandbox_profile = "docker"
sandbox_image = "base"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let ctx : _ Profile.context =
    {
      config;
      agent_name = "test-agent";
      sw;
      clock = Eio.Stdenv.clock env;
      proc_mgr = None;
      net = None;
      publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider;
    }
  in
  match Turn_setup.ensure_keeper_exists ~ctx ~name with
  | Error err -> Alcotest.failf "ensure_keeper_exists failed: %s" err
  | Ok meta ->
      Alcotest.(check string)
        "turn setup sees TOML sandbox overlay"
        "docker"
        (Profile.sandbox_profile_to_string meta.sandbox_profile)

let test_keepalive_meta_selection_overlays_disk_meta () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "fixture-keeper" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Coordinate the work."
sandbox_profile = "docker"
sandbox_image = "base"
network_mode = "inherit"
|};
  let config = Workspace.default_config base in
  let raw_meta = seed_runtime_meta config name in
  let observed_meta =
    {
      raw_meta with
      runtime =
        {
          raw_meta.runtime with
          usage =
            {
              raw_meta.runtime.usage with
              last_input_tokens = 123;
              last_output_tokens = 4;
              last_total_tokens = 127;
              last_usage_reported_at = Some 1_700_000_000.0;
            };
        };
    }
  in
  Masc.Keeper_registry.For_testing.clear ();
  ignore
    (Masc.Keeper_registry.For_testing.register
       ~base_path:config.base_path
       name
       observed_meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      let effective =
        Heartbeat_presence.effective_keepalive_meta
          ~base_path:config.base_path
          ~fallback:raw_meta
          ~disk_meta_opt:(Some raw_meta)
      in
      Alcotest.(check string)
        "keepalive disk meta selection applies TOML sandbox overlay"
        "docker"
        (Profile.sandbox_profile_to_string effective.sandbox_profile);
      Alcotest.(check string)
        "keepalive disk meta selection applies TOML network overlay"
        "inherit"
        (Profile.network_mode_to_string effective.network_mode);
      Alcotest.(check int)
        "disk refresh preserves process-local observed input"
        123
        effective.runtime.usage.last_input_tokens;
      Alcotest.(check (option (float 0.0)))
        "disk refresh preserves process-local observation timestamp"
        (Some 1_700_000_000.0)
        effective.runtime.usage.last_usage_reported_at)

let test_missing_sandbox_profile_fails_loud_for_profile_source () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "nosandbox" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Missing sandbox profile"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Store.read_effective_meta config name with
  | Ok _ -> Alcotest.fail "expected missing sandbox_profile to fail loudly"
  | Error err ->
      Alcotest.(check bool)
        "error names missing sandbox_profile"
        true
        (String_util.string_contains_substring ~needle:"sandbox_profile is required" err)

let test_keeper_up_rejects_profile_source_without_sandbox_profile () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "nosandboxup" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Missing sandbox profile"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let ctx : _ Profile.context =
    {
      config;
      agent_name = "test-agent";
      sw;
      clock = Eio.Stdenv.clock env;
      proc_mgr = None;
      net = None;
      publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider;
    }
  in
  let result = Turn.handle_keeper_up ctx (`Assoc [ ("name", `String name) ]) in
  if Profile.tool_result_success result then
    Alcotest.fail "keeper_up should reject TOML profile without sandbox_profile";
  Alcotest.(check bool)
    "keeper_up error names missing sandbox_profile"
    true
    (String_util.string_contains_substring
       ~needle:"sandbox_profile is required"
       (Profile.tool_result_body result))

let test_keeper_up_materializes_missing_profile_source () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "nosourceup" in
  let config = Workspace.default_config base in
  (* keeper up refuses a sandbox_image with nothing promoted on this host. *)
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base
    [ "base", Masc_test_deps.live_sandbox_image_tag ];
  let runtime_meta = seed_runtime_meta config name in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let ctx : _ Profile.context =
    {
      config;
      agent_name = "test-agent";
      sw;
      clock = Eio.Stdenv.clock env;
      proc_mgr = None;
      net = None;
      publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider;
    }
  in
  let args =
    `Assoc
      [ "name", `String name
      ; "instructions", `String "durable direct instructions"
      ; "sandbox_profile", `String "docker" ; "sandbox_image", `String "base"
      ; "mention_targets", `List [ `String "operator" ]
      ; "board_interests", `List [ `String "MASC runtime" ]
      ; "activation_mode", `String "manual"
      ; "max_context_override", `Int 128_001
      ]
  in
  let parsed =
    match Turn_up_args.parse ctx args with
    | Ok parsed -> parsed
    | Error result ->
      Alcotest.failf "keeper_up args failed: %s" (Profile.tool_result_body result)
  in
  let meta =
    { runtime_meta with
      instructions = "durable direct instructions"
    ; sandbox_profile = Profile.Docker
    ; mention_targets = [ "operator" ]
    ; board_interests = [ "MASC runtime" ]
    ; activation_mode = Masc.Keeper_activation_mode.Manual
    ; max_context_override = Some 128_001
    }
  in
  let expected_revision =
    match Turn_up_config.current_config_revision ~config ~keeper_name:name with
    | Ok revision -> revision
    | Error error ->
      Alcotest.failf "keeper config revision read failed: %s" error
  in
  (match Turn_up_config.persist ~expected_revision ~config ~parsed ~meta () with
   | Ok _ -> ()
   | Error error ->
     Alcotest.failf "keeper config persistence failed: %s"
       (Turn_up_config.error_to_string error));
  let toml_path = Filename.concat keepers_dir (name ^ ".toml") in
  Alcotest.(check bool) "keeper TOML created" true (Sys.file_exists toml_path);
  match Profile.load_keeper_toml toml_path with
  | Error error ->
    Alcotest.failf "created TOML failed to load: %s"
      (Profile.keeper_toml_load_error_to_string error)
  | Ok (_, defaults) ->
    Alcotest.(check (option bool))
      "proactive persisted"
      (Some false)
      (Option.map Masc.Keeper_activation_mode.spontaneous defaults.activation_mode);
    Alcotest.(check (option bool))
      "autoboot persisted"
      (Some false)
      (Option.map Masc.Keeper_activation_mode.restore_owner defaults.activation_mode);
    Alcotest.(check (option int))
      "context override persisted"
      (Some 128_001)
      defaults.max_context_override;
    Alcotest.(check (list string))
      "Board interests persisted"
      [ "MASC runtime" ]
      defaults.board_interests;
    ()

let test_missing_profile_source_is_rejected () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir:_ ->
  let name = "nosource" in
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  (* #36066 (audit F386): the profile loader refuses a keeper with no
     keepers/<name>.toml as [Declaration_not_found] before the manifest's
     sandbox_profile is ever examined, so the refusal names the declaration. *)
  match Store.read_effective_meta config name with
  | Error err ->
    Alcotest.(check bool)
      "the refusal names the missing declaration"
      true
      (String_util.string_contains_substring
         ~needle:"has no declaration"
         err)
  | Ok None -> Alcotest.fail "seeded keeper meta disappeared"
  | Ok (Some _) -> Alcotest.fail "a keeper with no declared profile was admitted"

let test_status_tracks_toml_overlay_changes () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "statuscache" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"first cache instructions";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Alcotest.(check string)
    "initial TOML instructions reach status"
    "first cache instructions"
    (status_instructions config name);
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"second cache instructions after toml edit";
  Alcotest.(check string)
    "TOML edit invalidates cached status"
    "second cache instructions after toml edit"
    (status_instructions config name)

let test_status_keeps_short_answers_and_excludes_internal_sources () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-history" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"read persisted conversation history";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let history_path = Masc.Keeper_types_support.keeper_history_path config
      (Keeper_id.Trace_id.to_string meta.runtime.trace_id) in
  mkdir_p (Filename.dirname history_path);
  let answers = [ "OK"; "42"; "완료"; "https://example.com/or" ] in
  let row source text =
    Yojson.Safe.to_string (`Assoc
      [ "role", `String "assistant"; "source", `String source
      ; "ts_unix", `Float 1.0
      ; "content_blocks", `List [ `Assoc [ "type", `String "text"; "text", `String text ] ] ]) in
  write_file history_path
    (String.concat "\n"
       (List.map (row "direct_assistant") answers
        @ [ row "internal_assistant" "Internal context." ]) ^ "\n");
  let status = status_json_with_args config (`Assoc
      [ "name", `String name; "fast", `Bool true
      ; "include_context", `Bool false; "include_history_tail", `Bool true
      ; "tail_messages", `Int 10 ]) in
  let visible = Yojson.Safe.Util.(status |> member "history_tail" |> to_list
      |> List.map (fun item -> item |> member "content" |> to_string)) in
  Alcotest.(check (list string)) "persisted answers survive source-based history selection"
    answers visible

(* The history file keeps the rows of a conversation that a clear has ended. *)
let test_status_tail_stays_in_the_running_conversation () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-conversation" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"read persisted conversation history";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let turn absolute_turn = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  let history_path = Masc.Keeper_types_support.keeper_history_path config trace_id in
  mkdir_p (Filename.dirname history_path);
  let row absolute_turn text =
    Yojson.Safe.to_string (`Assoc
      [ "role", `String "user"; "source", `String "direct_user"
      ; "ts_unix", `Float 1.0
      ; "turn_ref", Ids.Turn_ref.to_yojson (turn absolute_turn)
      ; "content_blocks", `List [ `Assoc [ "type", `String "text"; "text", `String text ] ] ])
  in
  write_file history_path
    (row 1 "a guest wrote this" ^ "\n" ^ row 2 "asked after the clear" ^ "\n");
  let place = Masc.Keeper_session_record.place ~base_path:config.base_path ~keeper_name:name in
  Masc_test_deps.start_session_record place;
  Masc_test_deps.clear_session_record place ~next_turn:(turn 2) ~chat_end:0;
  let status () =
    status_json_with_args config (`Assoc
      [ "name", `String name; "fast", `Bool true
      ; "include_context", `Bool false; "include_history_tail", `Bool true
      ; "tail_messages", `Int 10 ])
  in
  let open Yojson.Safe.Util in
  Alcotest.(check (list string)) "the tail starts where the conversation starts"
    [ "asked after the clear" ]
    (status () |> member "history_tail" |> to_list
     |> List.map (fun item -> item |> member "content" |> to_string));
  Out_channel.with_open_gen [ Open_wronly; Open_append ] 0o600
    (Masc.Keeper_session_record.path place)
    (fun output -> output_string output "{}\n");
  let refused = status () in
  Alcotest.(check bool) "a record that does not read gives no tail" true
    (member "history_tail" refused = `Null);
  Alcotest.(check bool) "and the answer says why" true
    (member "history_tail_error" refused <> `Null)

(* The status's message count is the head's: it holds with the messages'
   objects gone. *)
let test_status_message_count_reads_the_head () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-message-count" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"count from the head";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session_dir = Masc.Keeper_types_support.keeper_session_dir config trace_id in
  let checkpoint : Agent_core.Checkpoint.t =
    { provider_binding = None; version = Agent_core.Checkpoint.checkpoint_version
    ; session_id = trace_id; agent_name = name; model = "test-model"; system_prompt = None
    ; messages = [ Agent_core.Types.user_msg "ask"; Agent_core.Types.assistant_msg "answer" ]
    ; usage = Agent_core.Types.empty_usage; turn_count = 1; created_at = 1.0; tools = []
    ; tool_choice = None; disable_parallel_tool_use = false; temperature = None; top_p = None
    ; top_k = None; min_p = None; enable_thinking = None; preserve_thinking = None
    ; response_format = Agent_core.Types.Off; reasoning_effort = None; cache_system_prompt = false
    ; context = Agent_core.Context.create_sync (); pending_input = None
    ; working_context = None }
  in
  ignore
    (Masc_test_deps.write_checkpoint_head ~session_dir
       ~path:(Masc.Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:trace_id)
       checkpoint
     : string);
  Fs_compat.remove_tree (Filename.concat session_dir Masc.Keeper_checkpoint_object_store.dirname);
  let status =
    status_json_with_args config (`Assoc
      [ "name", `String name; "fast", `Bool true; "include_context", `Bool true ])
  in
  Alcotest.(check (option int)) "the head's message count" (Some 2)
    (json_assoc_field "context" status |> json_int_field "message_count")

let test_status_reports_normalized_options () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-options-cache" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"normalized status options";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let common_fields =
    [ "name", `String name
    ; "fast", `Bool false
    ; "include_metrics_overview", `Bool false
    ; "include_history_tail", `Bool false
    ]
  in
  let context_enabled = status_json_with_args config (`Assoc common_fields) in
  let default_options = json_assoc_field "status_options" context_enabled in
  Alcotest.(check (option int))
    "tail turns runtime default"
    (Some Masc.Keeper_status_options_defaults.tail_turns)
    (json_int_field "tail_turns" default_options);
  Alcotest.(check (option int))
    "tail messages runtime default"
    (Some Masc.Keeper_status_options_defaults.tail_messages)
    (json_int_field "tail_messages" default_options);
  Alcotest.(check (option int))
    "tail bytes runtime default"
    (Some Masc.Keeper_status_options_defaults.tail_bytes)
    (json_int_field "tail_bytes" default_options);
  Alcotest.(check (option bool))
    "derived include_context default is true"
    (Some true)
    (json_assoc_field "status_options" context_enabled
     |> json_bool_field "include_context");
  let context_disabled =
    status_json_with_args config
      (`Assoc (("include_context", `Bool false) :: common_fields))
  in
  Alcotest.(check (option bool))
    "explicit include_context false is reported"
    (Some false)
    (json_assoc_field "status_options" context_disabled
     |> json_bool_field "include_context");
  Alcotest.(check (option bool))
    "disabled context is observable"
    (Some true)
    (json_assoc_field "context" context_disabled |> json_bool_field "skipped");
  Alcotest.(check (option bool))
    "disabled context skips the next request forecast"
    (Some true)
    (json_assoc_field "next_request" context_disabled |> json_bool_field "skipped");
  let fast_context_enabled =
    status_json_with_args config (`Assoc
      [ "name", `String name; "fast", `Bool true; "include_context", `Bool true ])
  in
  Alcotest.(check (option bool))
    "fast mode retains the explicit context option"
    (Some true)
    (json_assoc_field "status_options" fast_context_enabled |> json_bool_field "include_context");
  Alcotest.(check (option bool))
    "fast mode skips forecast even with context enabled"
    (Some true)
    (json_assoc_field "next_request" fast_context_enabled |> json_bool_field "skipped");
  let forecast_calls = ref 0 in
  let forecast () = incr forecast_calls; Error "forecast sentinel" in
  List.iter
    (fun (fast, include_context) ->
       let projected = Status_detail.For_testing.next_request ~fast ~include_context ~forecast in
       Alcotest.(check (option bool)) "disabled forecast reports skipped"
         (Some true) (json_bool_field "skipped" projected))
    [ true, true; true, false; false, false ];
  Alcotest.(check int) "skipped forecasts are never called" 0 !forecast_calls;
  let projected = Status_detail.For_testing.next_request
      ~fast:false ~include_context:true ~forecast in
  Alcotest.(check int) "enabled forecast is called once" 1 !forecast_calls;
  Alcotest.(check (option string)) "forecast failure remains visible"
    (Some "forecast sentinel") (json_string_field "error" projected);
  let projected = Status_detail.For_testing.next_request
      ~fast:false ~include_context:true
      ~forecast:(fun () -> Ok (`Assoc
        [ "schema", `String "test"; "checkpoint_messages", `Int 3
        ; "walk", `Null
        ; "candidates", `List [ `Assoc
            [ "runtime_id", `String "r"; "carried", `Int 5; "other", `Int 9 ] ] ])) in
  Alcotest.(check bool) "forecast projection preserves its supported fields" true
    (projected = `Assoc
       [ "schema", `String "test"; "checkpoint_messages", `Int 3; "walk", `Null
       ; "candidates", `List [ `Assoc [ "runtime_id", `String "r"; "carried", `Int 5 ] ] ]);
  (match Yojson.Safe.Util.member "next_request" context_enabled with
   | `Assoc fields ->
     Alcotest.(check bool)
       "enabled context reports a forecast or why there is none"
       true
       (List.mem_assoc "candidates" fields || List.mem_assoc "error" fields)
   | _ -> Alcotest.fail "next_request must be an object when the context is read");
  let first_window =
    status_json_with_args config
      (`Assoc
        [ "name", `String name
        ; "fast", `Bool true
        ; ( "tail_bytes"
          , `Int Masc.Keeper_status_options_defaults.min_tail_bytes )
        ])
  in
  let first_options = json_assoc_field "status_options" first_window in
  Alcotest.(check (option int))
    "minimum tail bytes is preserved"
    (Some Masc.Keeper_status_options_defaults.min_tail_bytes)
    (json_int_field "tail_bytes" first_options);
  let second_window =
    status_json_with_args config
      (`Assoc
        [ "name", `String name
        ; "fast", `Bool true
        ; "tail_bytes", `Int 8_000
        ])
  in
  let second_options = json_assoc_field "status_options" second_window in
  Alcotest.(check (option int))
    "tail byte window is reported"
    (Some 8_000)
    (json_int_field "tail_bytes" second_options)

let test_status_repository_inspection_selection () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-repository-selection" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"select repository inspection explicitly";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let status ~fast selection =
    status_json_with_args config (`Assoc
      ([ "name", `String name; "fast", `Bool fast
       ; "include_context", `Bool false; "include_metrics_overview", `Bool false
       ; "include_history_tail", `Bool false ]
       @ Option.to_list (Option.map (fun value -> "include_repository_checkouts", `Bool value) selection))) in
  let projection json = json_assoc_field "execution_context" json
      |> json_assoc_field "repository_checkouts" in
  let skipped label json =
    Alcotest.(check (option string)) (label ^ " remains explicitly uninspected")
      (Some "not_inspected") (json_string_field "state" (projection json));
    Alcotest.(check (option bool)) (label ^ " reports the selected section")
      (Some false) (json_assoc_field "status_options" json |> json_bool_field "include_repository_checkouts") in
  skipped "default fast read" (status ~fast:true None);
  skipped "explicit opt-out of full status" (status ~fast:false (Some false));
  let selected = status ~fast:true (Some true) in
  Alcotest.(check (option bool)) "explicit fast opt-in is retained"
    (Some true) (json_assoc_field "status_options" selected |> json_bool_field "include_repository_checkouts");
  Alcotest.(check bool) "requested inspection is distinct from not inspecting"
    false (json_string_field "state" (projection selected) = Some "not_inspected")

let test_status_rejects_tail_order_outside_schema () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-tail-order" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"strict tail order";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let result =
    status_result_with_args config
      (`Assoc
        [ "name", `String name
        ; "fast", `Bool true
        ; "tail_order", `String "desc"
        ])
  in
  Alcotest.(check bool)
    "unadvertised alias is rejected"
    false
    (Profile.tool_result_success result);
  Alcotest.(check bool)
    "error names exact allowed values"
    true
    (String_util.string_contains_substring
       ~needle:"allowed: oldest_first, newest_first"
       (Profile.tool_result_body result))

let test_status_rejects_malformed_options () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-malformed-options" in
  write_keeper_toml
    ~keepers_dir
    ~name
    ~sandbox_profile:"docker"
    ~instructions:"strict status options";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let check_rejected label args needle =
    let result = status_result_with_args config args in
    Alcotest.(check bool)
      (label ^ " fails")
      false
      (Profile.tool_result_success result);
    Alcotest.(check bool)
      (label ^ " explains the rejected field")
      true
      (String_util.string_contains_substring ~needle (Profile.tool_result_body result))
  in
  check_rejected
    "tail bytes below schema minimum"
    (`Assoc
      [ "name", `String name
      ; ( "tail_bytes"
        , `Int (Masc.Keeper_status_options_defaults.min_tail_bytes - 1) )
      ])
    "tail_bytes\" must be at least";
  check_rejected
    "negative tail turns"
    (`Assoc [ "name", `String name; "tail_turns", `Int (-1) ])
    "tail_turns\" must be at least";
  check_rejected
    "tail turns above schema maximum"
    (`Assoc
      [ "name", `String name
      ; ( "tail_turns"
        , `Int (Masc.Keeper_status_options_defaults.max_tail_turns + 1) )
      ])
    "tail_turns\" must be at most";
  check_rejected
    "tail bytes above schema maximum"
    (`Assoc
      [ "name", `String name
      ; ( "tail_bytes"
        , `Int (Masc.Keeper_status_options_defaults.max_tail_bytes + 1) )
      ])
    "tail_bytes\" must be at most";
  check_rejected
    "string tail messages"
    (`Assoc [ "name", `String name; "tail_messages", `String "10" ])
    "tail_messages\" must be an integer";
  check_rejected
    "integer fast flag"
    (`Assoc [ "name", `String name; "fast", `Int 1 ])
    "fast\" must be a boolean";
  check_rejected
    "non-boolean repository inspection"
    (`Assoc [ "name", `String name; "include_repository_checkouts", `String "false" ])
    "include_repository_checkouts\" must be a boolean";
  check_rejected
    "non-string tail order"
    (`Assoc [ "name", `String name; "tail_order", `Bool true ])
    "tail_order\" must be a string";
  check_rejected
    "non-string keeper name"
    (`Assoc [ "name", `Int 7 ])
    "name\" must be a string";
  check_rejected
    "non-object arguments"
    (`List [])
    "must be a JSON object";
  check_rejected
    "unknown argument"
    (`Assoc [ "name", `String name; "mystery", `Bool true ])
    "unknown keeper_status argument \"mystery\"";
  check_rejected
    "duplicate known argument"
    (`Assoc
      [ "name", `String name
      ; "fast", `Bool true
      ; "fast", `Bool false
      ])
    "argument \"fast\" must occur at most once";
  check_rejected
    "blank keeper name"
    (`Assoc [ "name", `String " " ])
    "argument \"name\" must not be blank";
  check_rejected
    "blank tail order"
    (`Assoc
      [ "name", `String name
      ; "tail_order", `String " "
      ])
    "invalid tail_order";
  check_rejected
    "padded tail order"
    (`Assoc
      [ "name", `String name
      ; "tail_order", `String " oldest_first "
      ])
    "invalid tail_order"

let test_status_schema_tracks_argument_contract () =
  let schema =
    List.find_opt
      (fun (schema : Masc_domain.tool_schema) ->
        String.equal schema.name "masc_keeper_status")
      Keeper_schema.schemas
    |> Option.get
  in
  let properties =
    match json_field "properties" schema.input_schema with
    | Some (`Assoc fields) -> List.map fst fields
    | _ -> Alcotest.fail "keeper_status schema has no object properties"
  in
  Alcotest.(check (list string))
    "schema properties use the runtime argument SSOT"
    (List.sort String.compare Status_options_defaults.Argument.all)
    (List.sort String.compare properties);
  Alcotest.(check (option bool))
    "schema rejects unknown properties"
    (Some false)
    (json_bool_field "additionalProperties" schema.input_schema);
  let tail_order_values =
    match
      List.assoc_opt
        Status_options_defaults.Argument.tail_order
        (match json_field "properties" schema.input_schema with
         | Some (`Assoc fields) -> fields
         | _ -> [])
    with
    | Some (`Assoc fields) ->
        (match List.assoc_opt "enum" fields with
         | Some (`List values) ->
             List.filter_map
               (function
                 | `String value -> Some value
                 | _ -> None)
               values
         | _ -> [])
    | _ -> []
  in
  Alcotest.(check (list string))
    "tail order schema follows the typed variants"
    Masc.Keeper_status_options_defaults.valid_tail_order_strings
    tail_order_values;
  let properties =
    match json_field "properties" schema.input_schema with
    | Some (`Assoc fields) -> fields
    | _ -> []
  in
  let schema_maximum argument =
    match List.assoc_opt argument properties with
    | Some (`Assoc fields) ->
        (match List.assoc_opt "maximum" fields with
         | Some (`Int value) -> Some value
         | _ -> None)
    | _ -> None
  in
  Alcotest.(check (option int))
    "tail turns schema maximum follows runtime SSOT"
    (Some Status_options_defaults.max_tail_turns)
    (schema_maximum Status_options_defaults.Argument.tail_turns);
  Alcotest.(check (option int))
    "tail bytes schema maximum follows runtime SSOT"
    (Some Status_options_defaults.max_tail_bytes)
    (schema_maximum Status_options_defaults.Argument.tail_bytes)

let test_status_tracks_persisted_meta_without_updated_at () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-persisted-meta-cache" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"persisted meta cache";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let initial = status_json_with ~name config in
  Alcotest.(check (option bool))
    "initial status is active"
    (Some false)
    (json_assoc_field "meta" initial |> json_bool_field "paused");
  let paused = { meta with paused = true } in
  write_file
    (Profile.keeper_meta_path config name)
    (Masc.Keeper_meta_json.meta_to_json paused |> Yojson.Safe.to_string);
  let refreshed = status_json_with ~name config in
  Alcotest.(check (option bool))
    "persisted paused change is observed without updated_at change"
    (Some true)
    (json_assoc_field "meta" refreshed |> json_bool_field "paused")

let test_status_reads_live_registry_each_call () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-live-registry" in
  write_keeper_toml
    ~keepers_dir
    ~name
    ~sandbox_profile:"docker"
    ~instructions:"live registry observation";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:config.base_path
           name
           meta);
      let status () =
        status_json_with_args config
          (`Assoc [ "name", `String name; "fast", `Bool true ])
      in
      Masc.Keeper_registry.set_last_error_entry
        ~base_path:config.base_path
        ~name
        "first live error";
      Alcotest.(check (option string))
        "first registry observation"
        (Some "first live error")
        (json_string_field "keeper_last_error" (status ()));
      Masc.Keeper_registry.set_last_error_entry
        ~base_path:config.base_path
        ~name
        "second live error";
      Alcotest.(check (option string))
        "second registry observation is not frozen by a response cache"
        (Some "second live error")
        (json_string_field "keeper_last_error" (status ())))

let test_status_shows_the_turn_running_now () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "status-live-turn" in
  write_keeper_toml
    ~keepers_dir
    ~name
    ~sandbox_profile:"docker"
    ~instructions:"live turn observation";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:config.base_path
           name
           meta);
      let status () =
        status_json_with_args config
          (`Assoc [ "name", `String name; "fast", `Bool true ])
      in
      Alcotest.(check bool)
        "no turn runs before mark_turn_started"
        true
        (json_field "live_turn" (status ()) = Some `Null);
      let observation_token = Masc.Keeper_turn_observation_token.fresh () in
      Masc.Keeper_registry.mark_turn_started ~turn_id:1
        ~observation_token
        ~base_path:config.base_path
        ~wake:Masc.Keeper_registry.Proactive_tick
        name;
      Masc.Keeper_registry.record_turn_tool_inflight
        ~observation_token
        ~base_path:config.base_path
        name
        ~count:(fun () -> 2);
      let live = json_assoc_field "live_turn" (status ()) in
      Alcotest.(check bool)
        "the running turn carries its id"
        true
        (Option.is_some (json_int_field "turn_id" live));
      Alcotest.(check (option int))
        "the running turn carries its in-flight tool count"
        (Some 2)
        (json_int_field "active_tool_count" live))

let test_status_surfaces_chat_operation_runtime () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "chat-operation-status" in
  write_keeper_toml ~keepers_dir ~name ~sandbox_profile:"docker"
    ~instructions:"chat operation status";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Eio_main.run @@ fun _env ->
  Eio_guard.enable ();
  Fun.protect
    ~finally:Eio_guard.disable
    (fun () ->
      Eio.Switch.run @@ fun sw ->
      (match
         Masc.Keeper_owner_registry.install_from_store
           ~sw
           ~operation_runner:None
           config
       with
       | Ok 1 -> ()
       | Ok count -> Alcotest.failf "expected one owner, got %d" count
       | Error error ->
         Alcotest.fail
           (Masc.Keeper_owner_registry.install_error_to_string error));
      let operation_id =
        match
          Masc.Keeper_owner.Chat_operation.Operation_id.of_string
            "kmsg-status-probe"
        with
        | Ok operation_id -> operation_id
        | Error detail -> Alcotest.fail detail
      in
      (match
         Masc.Keeper_owner_registry.submit_operation
           ~base_path:config.base_path
           ~keeper_name:name
           ~operation_id
           ~source:(`Assoc [ "kind", `String "dashboard" ])
           ~input:(`Assoc [ "message", `String "queued status probe" ])
       with
       | Ok acceptance ->
         Alcotest.(check string)
           "operation remains queued without an executor"
           "queued"
           (Masc.Keeper_owner.Chat_operation.state_to_string
              acceptance.operation.state)
       | Error error ->
         Alcotest.fail
           (Masc.Keeper_owner_registry.command_error_to_string error));
      let status_json = status_json_with ~name config in
      let chat_operations = json_assoc_field "chat_operations" status_json in
      Alcotest.(check (option int))
        "status exposes queued operation depth"
        (Some 1)
        (json_int_field "queued_count" chat_operations);
      Alcotest.(check (option bool))
        "status exposes owner projection availability"
        (Some true)
        (json_bool_field "snapshot_available" chat_operations))
let test_keeper_list_row_surfaces_effective_meta_errors () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "badprofile" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Missing sandbox profile"
|};
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
  | None -> Alcotest.fail "expected error row for invalid effective meta"
  | Some row ->
      Alcotest.(check (option string))
        "row status is error"
        (Some "error")
        (json_string_field "status" row);
      (match row with
       | `Assoc fields ->
           Alcotest.(check bool)
             "row includes actionable error"
             true
             (List.mem_assoc "effective_meta_error" fields)
       | _ -> Alcotest.fail "expected object row")

(* Runs [f] in an Eio main loop, with its file system behind [Fs_compat]. *)
let within_eio f =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  f ()

let test_config_snapshot_accounts_only_resolved_usage () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  within_eio @@ fun () ->
  let name = "accounted-usage" in
  write_keeper_agent ~keepers_dir ~name "Record usage";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let module Cost = Keeper_cost_coverage in
  let observed readings =
    List.fold_left (fun acc reading -> Result.get_ok (Cost.observe acc reading)) Cost.empty readings
  in
  let check readings expected =
    let meta = Masc.Keeper_meta_contract.map_usage (fun usage ->
      {usage with total_input_tokens = 24; total_output_tokens = 6; total_tokens = 30;
                  total_cost_usd = observed readings; last_usage_reported_at = None}) meta in
    Result.iter_error Alcotest.fail (Store.replace_snapshot config meta);
    match Dashboard_http_keeper_snapshot.keeper_config_json config name with
    | `Not_found, _ -> Alcotest.fail "missing config snapshot"
    | `OK, json ->
      let metrics = json_assoc_field "metrics" json in
      Alcotest.(check bool) "accounted usage retains its reading coverage"
        true (json_field "accounted_usage" metrics = Some expected)
  in
  let tokens cost = `Assoc ["input_tokens", `Int 24; "output_tokens", `Int 6; "cost_usd", cost] in
  check [Cost.Priced 0.] (tokens (`Float 0.));
  check [Cost.Price_not_reported] (tokens `Null);
  check [Cost.Priced 0.1; Cost.Price_not_reported] (tokens `Null);
  check [Cost.Priced 0.1; Cost.Price_delta_unresolved] (tokens `Null);
  check [Cost.Price_delta_unresolved; Cost.Usage_unresolved] `Null;
  check [Cost.Priced 0.1; Cost.Attempt_unobserved] `Null;
  check [Cost.Usage_unresolved] `Null;
  check [] `Null

(* #38866: an assignment may name a declared lane, but the snapshot
   carried runtime ids only, and a keeper already on a lane had that lane's id
   mixed into [runtime_options]. The lanes travel as their own list. *)
let runtime_toml_with_lane ~keeper_name =
  Printf.sprintf
    {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "primary", model = "test_model" }]

[runtime.orders.resilient]
steps = [
  { service = "primary", model = "test_model" },
  { service = "fallback", model = "test_model" },
]

[runtime.assignments]
%s = "resilient"

[providers.primary]
display-name = "Primary Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
max-concurrent = 1

[providers.fallback]
display-name = "Fallback Provider"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:2"
max-concurrent = 1

[runtime.services.primary.models.test_model]
max-context = 8192
tools-support = true

[runtime.services.fallback.models.test_model]
max-context = 4096
tools-support = true
|}
    keeper_name

let test_status_resolves_declared_lane_context_budget () =
  with_config_dir @@ fun ~base ~config_dir ~keepers_dir ->
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let runtime_path = Filename.concat config_dir "runtime.toml" in
  let name = "lane-status-budget" in
  write_file runtime_path (runtime_toml_with_lane ~keeper_name:name);
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
      (match Runtime.init_default ~config_path:runtime_path with
       | Ok () -> ()
       | Error e -> Alcotest.failf "Runtime.init_default failed: %s" e);
      write_file (Filename.concat keepers_dir (name ^ ".toml"))
        "[keeper]\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\ninstructions = \"lane status fixture\"\n";
      let config = Workspace.default_config base in
      ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
      let json = status_json_with ~name config in
      let context_budget = json_assoc_field "context_budget" json in
      Alcotest.(check bool) "no capacity_error on lane-assigned keeper" true
        (json_field "capacity_error" context_budget = None);
      Alcotest.(check (option string)) "context_budget resolves lane head runtime_id"
        (Some "primary.test_model")
        (json_string_field "runtime_id" context_budget);
      Alcotest.(check (option int)) "context_budget reports lane head effective_budget"
        (Some 8192)
        (match json_field "effective_budget" context_budget with
         | Some (`Int value) -> Some value
         | Some _ | None -> None);
      let limit = json_assoc_field "lane_limit" context_budget in
      Alcotest.(check (option string)) "the narrow fallback bounds the shared prompt"
        (Some "fallback.test_model") (json_string_field "runtime_id" limit);
      Alcotest.(check bool) "effective budget accounts for failover" true
        (json_field "effective_budget" limit = Some (`Int 4096));
      Alcotest.(check bool) "all candidate windows were resolved" true
        (json_field "unresolved_candidates" limit = Some (`List [])))

(* The server stays up when it cannot use runtime.toml. The status then says
   why nothing runs. *)
let test_status_answers_without_a_loaded_runtime () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  let reason = Runtime_startup_state.Config_invalid { detail = "no such model" } in
  let name = "no-runtime-loaded" in
  write_keeper_agent ~keepers_dir ~name "no runtime fixture";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore runtime_snapshot;
      Runtime_startup_state.set startup)
    (fun () ->
      Runtime.enter_setup_required ~reason ();
      let status =
        status_json_with_args config
          (`Assoc
            [ "name", `String name
            ; "fast", `Bool false
            ; "include_metrics_overview", `Bool false
            ; "include_history_tail", `Bool false
            ])
      in
      Alcotest.(check (option string)) "the status says why no runtime is loaded"
        (Some (Runtime_startup_state.message reason))
        (json_string_field "capacity_error" (json_assoc_field "context_budget" status)))

let test_keeper_list_error_row_preserves_keepalive_state () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "badprofile-running" in
  write_file
    (Filename.concat keepers_dir (name ^ ".toml"))
    {|[keeper]
instructions = "Missing sandbox profile"
|};
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
      | None -> Alcotest.fail "expected error row for invalid effective meta"
      | Some row ->
          Alcotest.(check (option bool))
            "error row keeps live keepalive state"
            (Some true)
            (json_bool_field "keepalive_running" row))

(* A turn-failure streak leaves the registry phase Running, and the keepalive
   is alive and still executing turns. keepalive_running answers liveness, so
   it stays true there, and the health reads "failing" from the observation,
   not "offline". *)
let test_keeper_list_row_with_turn_failure_is_not_offline () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "failing-not-offline" in
  (* A declared sandbox profile, because this row has to be the ordinary one.
     Written like the error-row cases above it, the keeper has no profile, so
     [read_effective_meta] refuses and the row is the error row -- which
     carries keepalive_running but no phase and no health, leaving two of the
     three assertions below comparing None against nothing. *)
  write_keeper_agent ~keepers_dir ~name "Fails a turn and keeps running";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      Masc.Keeper_registry.increment_turn_failures ~base_path:config.base_path meta.name;
      (match Masc.Keeper_registry.get_phase ~base_path:config.base_path meta.name with
       | Some phase ->
         Alcotest.(check string) "phase after the failure" "running"
           (Keeper_state_machine.phase_to_string phase)
       | None -> Alcotest.fail "expected a registered phase");
      Alcotest.(check bool) "a failing keepalive is still running" true
        (Masc.Keeper_status_bridge.runtime_keepalive_running config meta);
      match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
      | None -> Alcotest.fail "expected a keeper row"
      | Some row ->
          Alcotest.(check (option bool)) "row keepalive_running" (Some true)
            (json_bool_field "keepalive_running" row);
          Alcotest.(check (option string)) "row phase" (Some "running")
            (json_string_field "phase" row);
          Alcotest.(check (option string)) "row health reads the failure"
            (Some "failing") (json_string_field "health" row))

(* The row carries the run of failed turns: how many, and when it began. A
   streak restored from the durable store has a count and no start; without
   the count a Keeper that has failed 63 turns reads like one that failed
   once. *)
let turn_failure_streak_field row =
  match json_field "turn_failure_streak" row with
  | Some (`Assoc fields) ->
    `Streak (List.assoc_opt "count" fields, List.assoc_opt "since" fields)
  | Some `Null -> `No_streak
  | Some _ | None -> `Unexpected
;;

let test_keeper_list_row_carries_the_turn_failure_streak () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "failing-three-turns" in
  write_keeper_agent ~keepers_dir ~name "Fails three turns in a row";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      let row () =
        match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
        | None -> Alcotest.fail "expected a keeper row"
        | Some row -> row
      in
      Alcotest.(check bool) "no failed turn, no streak" true
        (turn_failure_streak_field (row ()) = `No_streak);
      for _ = 1 to 3 do
        Masc.Keeper_registry.increment_turn_failures ~base_path:config.base_path meta.name
      done;
      Alcotest.(check bool) "three failed turns, with the start this process saw" true
        (match turn_failure_streak_field (row ()) with
         | `Streak (Some (`Int 3), Some (`Float _)) -> true
         | `Streak _ | `No_streak | `Unexpected -> false);
      Masc.Keeper_registry.reset_turn_failures ~base_path:config.base_path meta.name;
      Alcotest.(check bool) "a successful turn ends the streak" true
        (turn_failure_streak_field (row ()) = `No_streak))

(* The streak is sent while the phase is Running, when health reads failing.
   A paused Keeper keeps its count in the registry and its row carries none. *)
let test_keeper_list_row_of_a_paused_keeper_carries_no_streak () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "failing-then-paused" in
  write_keeper_agent ~keepers_dir ~name "Fails three turns and is paused";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      for _ = 1 to 3 do
        Masc.Keeper_registry.increment_turn_failures ~base_path:config.base_path meta.name
      done;
      (match
         Masc.Keeper_registry.dispatch_event
           ~base_path:config.base_path
           meta.name
           Keeper_state_machine.Operator_pause
       with
       | Ok _ -> ()
       | Error error ->
         Alcotest.fail (Keeper_state_machine.transition_error_to_string error));
      (match Masc.Keeper_registry.get_phase ~base_path:config.base_path meta.name with
       | Some phase ->
         Alcotest.(check string) "phase after the pause" "paused"
           (Keeper_state_machine.phase_to_string phase)
       | None -> Alcotest.fail "expected a registered phase");
      Alcotest.(check int) "the pause keeps the count in the registry" 3
        (Masc.Keeper_registry.get_turn_failures ~base_path:config.base_path meta.name);
      match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
      | None -> Alcotest.fail "expected a keeper row"
      | Some row ->
          Alcotest.(check bool) "a paused Keeper's row carries no streak" true
            (turn_failure_streak_field row = `No_streak);
          Alcotest.(check bool) "and no start" true
            (json_field "failing_since" row = Some `Null))

let test_keeper_list_row_keeps_the_count_of_a_restored_streak () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "failing-before-restart" in
  write_keeper_agent ~keepers_dir ~name "Was failing when the server stopped";
  let config = Workspace.default_config base in
  let meta = seed_runtime_meta config name in
  let streak_path =
    Masc.Keeper_turn_failure_streak_store.path_for
      ~base_path:config.base_path
      ~keeper_name:meta.name
  in
  mkdir_p (Filename.dirname streak_path);
  write_file streak_path {|{"schema":"keeper.turn_failure_streak.v1","count":63}|};
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path:config.base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      Alcotest.(check int) "registration restored the durable count" 63
        (Masc.Keeper_registry.get_turn_failures ~base_path:config.base_path meta.name);
      let row () =
        match Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name with
        | None -> Alcotest.fail "expected a keeper row"
        | Some row -> row
      in
      Alcotest.(check (option string)) "the row reads failing" (Some "failing")
        (json_string_field "health" (row ()));
      Alcotest.(check bool) "no start is known for the row" true
        (json_field "failing_since" (row ()) = Some `Null);
      Alcotest.(check bool) "the streak keeps its count and says its start is not known" true
        (turn_failure_streak_field (row ()) = `Streak (Some (`Int 63), Some `Null));
      (* A heartbeat failure gives the row a start. It is not the streak's. *)
      (match Masc.Keeper_registry.get ~base_path:config.base_path meta.name with
       | None -> Alcotest.fail "expected a registry entry"
       | Some entry ->
         Alcotest.(check bool) "heartbeat failure recorded" true
           (Masc.Keeper_registry.record_heartbeat_failure_exact entry ~consecutive:1));
      Alcotest.(check bool) "the row has a start from the heartbeat failure" true
        (match json_field "failing_since" (row ()) with
         | Some (`Float _) -> true
         | Some _ | None -> false);
      Alcotest.(check bool) "the streak's start is still not known" true
        (turn_failure_streak_field (row ()) = `Streak (Some (`Int 63), Some `Null)))

(* Health is computed from the turn observation, not the phase. An
   autonomous failure advances the streak and the phase stays Running. A chat
   turn that then succeeds clears the streak through the production success
   reset. The row must read healthy: when health followed a stored phase,
   code-reviewer read failing for 1h38m after such a success while
   last_failure was null (2026-12-03). *)
let test_chat_success_after_autonomous_failure_reads_healthy () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "chat-success-after-failure" in
  write_keeper_agent ~keepers_dir ~name "Fails autonomously, then answers a chat";
  let config = Workspace.default_config base in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String name
          ; "trace_id", `String ("trace-" ^ name)
          ; "total_turns", `Int 3
          ])
    with
    | Error err -> Alcotest.fail err
    | Ok meta ->
      (match Store.replace_snapshot config meta with
       | Ok () -> meta
       | Error err -> Alcotest.failf "write_meta failed: %s" err)
  in
  let base_path = config.base_path in
  Masc.Keeper_registry.For_testing.clear ();
  ignore (Masc.Keeper_registry.For_testing.register ~base_path meta.name meta);
  Fun.protect
    ~finally:Masc.Keeper_registry.For_testing.clear
    (fun () ->
      let count =
        Masc.Keeper_turn_failure_streak.increment ~base_path ~keeper_name:meta.name
      in
      Masc.Keeper_registry.set_failure_reason ~base_path meta.name
        (Some (Masc.Keeper_registry.Turn_consecutive_failures count));
      let row () =
        match
          Keeper_tool_surface_ops.keeper_list_row_json ~runtime_class:"keeper" config name
        with
        | Some row -> row
        | None -> Alcotest.fail "expected a keeper row"
      in
      Alcotest.(check (option string)) "health after the autonomous failure"
        (Some "failing") (json_string_field "health" (row ()));
      Alcotest.(check bool) "the chat success reset commits" true
        (Masc.Keeper_turn_failure_streak.reset ~base_path ~keeper_name:meta.name);
      let after = row () in
      Alcotest.(check (option string)) "the phase stays running"
        (Some "running") (json_string_field "phase" after);
      Alcotest.(check (option string)) "health after the chat success"
        (Some "healthy") (json_string_field "health" after))

(* The turn path's own entry point. Durable keeper JSON carries no config
   fields, so the raw store read below is [Local] no matter what the TOML says
   -- the assertion is that one call gets both the snapshot and a meta that
   already has it applied. Loading the snapshot without applying it ran every
   heartbeat turn's [Execute] on the host against a [docker] declaration
   (#30982). *)
let test_turn_profile_and_meta_applies_the_declared_profile () =
  with_config_dir @@ fun ~base ~config_dir:_ ~keepers_dir ->
  let name = "containment" in
  write_keeper_toml
    ~keepers_dir
    ~name
    ~sandbox_profile:"docker"
    ~instructions:"Stay in the container.";
  let config = Workspace.default_config base in
  ignore (seed_runtime_meta config name : Masc.Keeper_meta_contract.keeper_meta);
  let entry_meta =
    match Store.read_meta config name with
    | Ok (Some meta) -> meta
    | Ok None -> Alcotest.fail "expected seeded keeper meta"
    | Error err -> Alcotest.failf "read_meta failed: %s" err
  in
  match
    Pre_dispatch.turn_profile_and_meta
      ~base_path:config.Workspace.base_path
      ~entry_meta
  with
  | Error err ->
    Alcotest.failf "turn_profile_and_meta failed: %s" (Agent_core.Error.to_string err)
  | Ok (defaults, meta) ->
    Alcotest.(check string)
      "the meta a turn runs with carries the declared profile"
      "docker"
      (Profile.sandbox_profile_to_string meta.sandbox_profile);
    Alcotest.(check (option string))
      "the snapshot returned alongside it declares the same profile"
      (Some "docker")
      (Option.map Profile.sandbox_profile_to_string defaults.sandbox_profile)
;;

let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  init_runtime_default_for_tests ();
  Alcotest.run "keeper_effective_meta_overlay"
    [
      ( "effective_meta",
        [
          Alcotest.test_case "TOML sandbox overlay reaches effective meta"
            `Quick test_toml_overlay_reaches_effective_meta;
          Alcotest.test_case
            "sandbox logs use the effective TOML profile"
            `Quick test_sandbox_log_target_uses_effective_meta;
          Alcotest.test_case
            "volume sweep names volumes from the effective TOML profile"
            `Quick test_volume_sweep_names_volumes_from_effective_meta;
          Alcotest.test_case
            "remote_ssh sandbox logs answer no local stream"
            `Quick test_sandbox_log_target_reports_no_local_stream_for_remote_ssh;
          Alcotest.test_case
            "remote_ssh logs answer the no-local-stream payload"
            `Quick test_logs_answer_no_local_stream_for_remote_ssh;
          Alcotest.test_case
            "turn_profile_and_meta applies the declared sandbox profile"
            `Quick test_turn_profile_and_meta_applies_the_declared_profile;
          Alcotest.test_case
            "profile-defaults overlay applies without reloading the profile"
            `Quick test_profile_defaults_overlay_applies_without_reloading;
          Alcotest.test_case "an absent key unsets the live value" `Quick
            test_an_absent_key_unsets_the_live_value;
          Alcotest.test_case "keeper_exists_config answers existence typed"
            `Quick test_keeper_exists_config_answers_typed;
          Alcotest.test_case
            "profile identity snapshot reaches meta JSON"
            `Quick test_keeper_instructions_reach_meta_json;
          Alcotest.test_case
            "ensure keeper meta persists TOML identity snapshot"
            `Quick test_ensure_keeper_meta_persists_toml_identity_snapshot;
          Alcotest.test_case
            "ensure keeper meta preserves live usage during reconcile"
            `Quick
            test_ensure_keeper_meta_preserves_live_usage_during_reconcile;
          Alcotest.test_case
            "a sweep syncs running keepers from one pool job"
            `Quick test_a_sweep_syncs_running_keepers_from_one_pool_job;
          Alcotest.test_case "status resolves keeper alias names" `Quick
            test_status_reads_the_keeper_name_only;
          Alcotest.test_case "no record is read for a name no Keeper can have" `Quick
            test_no_record_is_read_for_a_name_no_keeper_can_have;
          Alcotest.test_case "status withholds the text of another person's keeper" `Quick
            test_status_withholds_the_text_of_another_persons_keeper;
          Alcotest.test_case "keeper surface resolves alias names" `Quick
            test_keeper_surface_uses_the_name_verbatim;
          Alcotest.test_case "turn setup uses effective meta" `Quick
            test_turn_setup_uses_effective_meta;
          Alcotest.test_case
            "keepalive meta selection overlays disk meta"
            `Quick test_keepalive_meta_selection_overlays_disk_meta;
          Alcotest.test_case
            "profile source without sandbox_profile fails loudly"
            `Quick test_missing_sandbox_profile_fails_loud_for_profile_source;
          Alcotest.test_case
            "keeper_up rejects profile source without sandbox_profile"
            `Quick test_keeper_up_rejects_profile_source_without_sandbox_profile;
          Alcotest.test_case "keeper_up materializes missing profile source" `Quick
            test_keeper_up_materializes_missing_profile_source;
          Alcotest.test_case
            "missing profile source is rejected"
            `Quick test_missing_profile_source_is_rejected;
          Alcotest.test_case "status tracks TOML overlay edits" `Quick
            test_status_tracks_toml_overlay_changes;
          Alcotest.test_case "status reports normalized options"
            `Quick test_status_reports_normalized_options;
          Alcotest.test_case "status message count reads the head"
            `Quick test_status_message_count_reads_the_head;
          Alcotest.test_case "status keeps short answers and excludes internal sources"
            `Quick test_status_keeps_short_answers_and_excludes_internal_sources;
          Alcotest.test_case "the history tail stays in the running conversation"
            `Quick test_status_tail_stays_in_the_running_conversation;
          Alcotest.test_case "fast status selects repository inspection explicitly"
            `Quick test_status_repository_inspection_selection;
          Alcotest.test_case "status rejects tail order outside schema" `Quick
            test_status_rejects_tail_order_outside_schema;
          Alcotest.test_case "status rejects malformed options" `Quick
            test_status_rejects_malformed_options;
          Alcotest.test_case "status schema tracks argument contract" `Quick
            test_status_schema_tracks_argument_contract;
          Alcotest.test_case "status tracks persisted meta without updated_at"
            `Quick test_status_tracks_persisted_meta_without_updated_at;
          Alcotest.test_case "status reads live registry each call" `Quick
            test_status_reads_live_registry_each_call;
          Alcotest.test_case "status shows the turn running now" `Quick
            test_status_shows_the_turn_running_now;
          Alcotest.test_case "status surfaces chat operation runtime" `Quick
            test_status_surfaces_chat_operation_runtime;
          Alcotest.test_case "keeper list surfaces effective meta errors"
            `Quick test_keeper_list_row_surfaces_effective_meta_errors;
          Alcotest.test_case "config snapshot accounts only resolved usage" `Quick
            test_config_snapshot_accounts_only_resolved_usage;
          Alcotest.test_case "status resolves declared lane context_budget" `Quick
            test_status_resolves_declared_lane_context_budget;
          Alcotest.test_case "status answers without a loaded runtime" `Quick
            test_status_answers_without_a_loaded_runtime;
          Alcotest.test_case
            "keeper list error row preserves keepalive state"
            `Quick test_keeper_list_error_row_preserves_keepalive_state;
          Alcotest.test_case
            "keeper list row with a turn failure is not offline"
            `Quick test_keeper_list_row_with_turn_failure_is_not_offline;
          Alcotest.test_case
            "keeper list row carries the turn failure streak"
            `Quick test_keeper_list_row_carries_the_turn_failure_streak;
          Alcotest.test_case
            "keeper list row of a paused keeper carries no streak"
            `Quick test_keeper_list_row_of_a_paused_keeper_carries_no_streak;
          Alcotest.test_case
            "keeper list row keeps the count of a restored streak"
            `Quick test_keeper_list_row_keeps_the_count_of_a_restored_streak;
          Alcotest.test_case
            "chat success after an autonomous failure reads healthy"
            `Quick test_chat_success_after_autonomous_failure_reads_healthy;
        ] );
    ]
