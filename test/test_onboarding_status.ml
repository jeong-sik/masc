open Alcotest

let with_workspace f =
  let path = Filename.temp_file "masc-onboarding-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree path) (fun () -> f path)

let write path bytes = Out_channel.with_open_bin path (fun ch -> output_string ch bytes)
let read path = In_channel.with_open_bin path In_channel.input_all
let condition id state =
  (List.find (fun (c : Onboarding_status.check) -> c.id = id) state.Onboarding_status.checks).condition

let message id state =
  (List.find (fun (c : Onboarding_status.check) -> c.id = id) state.Onboarding_status.checks).message

module Readiness = Masc.Sandbox_readiness

(* Commands the sandbox probe may issue, answered from a table. A command the
   table does not list is a missing executable, as on a host without it. The
   calls are kept so a test can bound how many commands one inspection spends. *)
let fixture_runner responses =
  let calls = ref [] in
  let run argv =
    calls := argv :: !calls;
    match List.assoc_opt argv responses with
    | Some reply -> reply
    | None -> Error Readiness.Missing_command in
  run, (fun () -> List.rev !calls)

let linux_host = [ ["uname"; "-s"], Ok "Linux\n"; ["uname"; "-m"], Ok "x86_64\n" ]
let macos26_arm64_host =
  [ ["uname"; "-s"], Ok "Darwin\n"; ["uname"; "-m"], Ok "arm64\n";
    ["sw_vers"; "-productVersion"], Ok "26.0\n" ]
let docker_info = ["docker"; "info"; "--format"; "{{json .}}"]
let healthy_docker =
  linux_host @ [ docker_info, Ok {|{"OSType":"linux","SecurityOptions":[]}|} ]
let apple_inventory = ["container"; "list"; "-a"; "--format"; "json"]
let apple_properties = ["container"; "system"; "property"; "list"; "--format"; "json"]
let rosetta_receipt = ["pkgutil"; "--pkg-info"; "com.apple.pkg.RosettaUpdateAuto"]
let rosetta_installed = rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n"
let rosetta_absent = rosetta_receipt, Error Readiness.Command_failed
let apple_settings ~rosetta ~kernel =
  apple_properties,
  Ok (Printf.sprintf {|{"build":{"rosetta":%b},"kernel":%s}|} rosetta
        (if kernel then {|{"binaryPath":"opt/kata/vmlinux"}|} else "{}"))

(* The sandbox check of a workspace the other tests build, answered by a Linux
   host with a healthy Docker engine. *)
let inspect = Onboarding_status.inspect
  ~run:(fst (fixture_runner healthy_docker))

let absent_workspace () =
  let observed = inspect ~base_path:None in
  check bool "offers a workspace when none is chosen" true
    (condition Onboarding_status.Workspace observed = Onboarding_status.Needs_setup)

let new_location_stays_untouched () = with_workspace @@ fun base ->
  let observed = inspect ~base_path:(Some base) in
  check bool "location needs initialization" true
    (condition Onboarding_status.Workspace observed = Onboarding_status.Needs_setup);
  check int "inspection writes nothing" 0 (Array.length (Sys.readdir base))

(* A workspace with its config root and the release runtime.toml, as setup
   leaves it before any Keeper exists. *)
let runtime_workspace base =
  let root = Filename.concat base ".masc" in
  let config = Filename.concat root "config" in
  List.iter (fun path -> Unix.mkdir path 0o700) [root; config];
  write (Filename.concat config "runtime.toml") (read "../scripts/fixtures/release-evidence/runtime.toml")

let a_saved_model_is_not_verified () = with_workspace @@ fun base ->
  runtime_workspace base;
  let root = Filename.concat base ".masc" in
  let runtime_path = Filename.concat root "config/runtime.toml" in
  let runtime_before = read runtime_path in
  let observed = inspect ~base_path:(Some base) in
  check bool "a saved model is not a verified model call" true
    (condition Onboarding_status.Model_connection observed = Onboarding_status.Needs_verification);
  check bool "an answering sandbox service is not a running guest" true
    (condition Onboarding_status.Sandbox observed = Onboarding_status.Needs_verification);
  check string "runtime preserved" runtime_before (read runtime_path);
  check bool "no Keeper yet has no persisted history" true
    (condition Onboarding_status.Keeper_persistence observed = Onboarding_status.Needs_setup);
  check bool "and the action is the first Keeper on the Patchbay" true
    ((List.find (fun (c : Onboarding_status.check) -> c.id = Onboarding_status.Keeper_persistence)
        observed.Onboarding_status.checks).actions
     = [Onboarding_status.Create_first_keeper]);
  check bool "a workspace with a model and no Keeper verifies, then opens the Patchbay" true
    (Onboarding_status.opening observed = Onboarding_status.Verify_then_patchbay);
  check bool "read does not create keeper runtime directory" false
    (Sys.file_exists (Filename.concat root "keepers"));
  let invalid_configs = [
    String.concat "\n" (List.filter (fun line -> not (String.starts_with ~prefix:"default = " line)) (String.split_on_char '\n' runtime_before))
      ^ "\n[runtime.assignments]\nscout = \"main\"\n";
    runtime_before ^ "\n[runtime.orders.broken]\nsteps = [{ service = \"nobody\", model = \"any\" }]\n";
    runtime_before ^ "\n[runtime.assignments]\nscout = \"never-declared-anywhere\"\n"
  ] in
  List.iter (fun invalid ->
    write runtime_path invalid;
    let state = inspect ~base_path:(Some base) in
    check bool "invalid runtime references are not merely unverified" true
      (condition Onboarding_status.Runtime_configuration state = Onboarding_status.Invalid);
    check bool "and keep the journey" true
      (Onboarding_status.opening state = Onboarding_status.Needs_journey);
    check string "invalid config preserved" invalid (read runtime_path)) invalid_configs;
  write runtime_path (runtime_before ^ "\n[runtime.assignments]\nscout = \"main\"\n");
  let assigned = inspect ~base_path:(Some base) in
  check bool "an assignment to an order of the file loads" true
    (condition Onboarding_status.Model_connection assigned = Onboarding_status.Needs_verification);
  write runtime_path runtime_before;
  let metadata_dir = Filename.concat root "keepers" in
  Unix.mkdir metadata_dir 0o700;
  let metadata_path = Filename.concat metadata_dir "scout.json" in
  let valid_meta = Yojson.Safe.to_string (Masc_test_deps.current_meta_json_fixture ~name:"scout" ()) in
  write metadata_path valid_meta;
  let persisted = inspect ~base_path:(Some base) in
  check bool "canonical metadata records history" true
    (condition Onboarding_status.Keeper_persistence persisted = Onboarding_status.Satisfied);
  check bool "persisted history is not sandbox proof" true
    (condition Onboarding_status.Sandbox persisted = Onboarding_status.Needs_verification);
  check string "metadata observation is read-only" valid_meta (read metadata_path);
  write metadata_path "{broken";
  let corrupt = inspect ~base_path:(Some base) in
  check bool "corrupt metadata is invalid, not absent" true
    (condition Onboarding_status.Keeper_persistence corrupt = Onboarding_status.Invalid);
  check string "read does not repair metadata" "{broken" (read metadata_path);
  write runtime_path "[providers.secret]\napi_key = \"DO_NOT_PROJECT\"\ninvalid = [";
  let broken = inspect ~base_path:(Some base) in
  check bool "bad config remains inspectable" true
    (condition Onboarding_status.Runtime_configuration broken = Onboarding_status.Invalid);
  let serialized = Yojson.Safe.to_string (Onboarding_status.to_json broken) in
  check bool "credential-bearing parser input is not exposed" false
    (String_util.contains_substring serialized "DO_NOT_PROJECT")


(* Every load failure still reports Invalid. What changed is that the check
   now carries the reason: which site, and which id failed to resolve. *)
let a_load_failure_says_what_failed () = with_workspace @@ fun base ->
  let root = Filename.concat base ".masc" in
  let config = Filename.concat root "config" in
  List.iter (fun path -> Unix.mkdir path 0o700) [root; config];
  let runtime_path = Filename.concat config "runtime.toml" in
  let fixture = read "../scripts/fixtures/release-evidence/runtime.toml" in

  write runtime_path (fixture ^ "\n[runtime.assignments]\nscout = \"absent\"\n");
  let assignment = inspect ~base_path:(Some base) in
  check bool "an unresolved assignment names the site it was written at" true
    (String_util.contains_substring
       (message Onboarding_status.Runtime_configuration assignment)
       "[runtime.assignments]");

  write runtime_path (fixture ^ "\n[providers.extra]\napi_key = \"DO_NOT_PROJECT\"\n");
  let refused = message Onboarding_status.Runtime_configuration (inspect ~base_path:(Some base)) in
  check bool "a key no account has is named" true
    (String_util.contains_substring refused "providers.extra.api_key");
  check bool "what it holds is not" false (String_util.contains_substring refused "DO_NOT_PROJECT");

  let no_such_default line =
    if String.equal line "default = \"main\"" then "default = \"absent\"" else line
  in
  write runtime_path
    (String.concat "\n" (List.map no_such_default (String.split_on_char '\n' fixture)));
  let default = inspect ~base_path:(Some base) in
  check bool "a default that names no order needs the file edited" true
    (condition Onboarding_status.Runtime_configuration default = Onboarding_status.Invalid);
  check bool "the message names the order nobody declared" true
    (String_util.contains_substring
       (message Onboarding_status.Runtime_configuration default)
       "absent")

(* History belongs to the workspace, not to one name: any Keeper the boot
   reconcile admits opens it. *)
let persisted_history_opens_whatever_its_names () =
  with_workspace @@ fun base ->
  runtime_workspace base;
  let root = Filename.concat base ".masc" in
  check bool "before any Keeper, the journey checks the model, then opens the Patchbay" true
    (Onboarding_status.opening (inspect ~base_path:(Some base))
     = Onboarding_status.Verify_then_patchbay);
  let metadata_dir = Filename.concat root "keepers" in
  Unix.mkdir metadata_dir 0o700;
  let persist name =
    write (Filename.concat metadata_dir (name ^ ".json"))
      (Yojson.Safe.to_string (Masc_test_deps.current_meta_json_fixture ~name ())) in
  persist "geek-scout";
  persist "glossary-maniac";
  let observed = inspect ~base_path:(Some base) in
  check bool "Keepers' history is persisted history" true
    (condition Onboarding_status.Keeper_persistence observed = Onboarding_status.Satisfied);
  check bool "the workspace opens its history" true
    (Onboarding_status.opening observed = Onboarding_status.Open_existing_history);
  (* Once .masc/config exists the server does not write runtime.toml again, so
     a missing one boots it with no runtime; the journey's model step writes it. *)
  let runtime_path = Filename.concat root "config/runtime.toml" in
  let runtime_text = read runtime_path in
  Sys.remove runtime_path;
  let no_runtime = inspect ~base_path:(Some base) in
  check bool "a missing runtime.toml needs setup" true
    (condition Onboarding_status.Runtime_configuration no_runtime = Onboarding_status.Needs_setup);
  check bool "and keeps the journey" true
    (Onboarding_status.opening no_runtime = Onboarding_status.Needs_journey);
  write runtime_path "[runtime]\nmax-context = 400000\n";
  let no_model = inspect ~base_path:(Some base) in
  check bool "so does one without a model, which is not wrong" true
    (condition Onboarding_status.Runtime_configuration no_model = Onboarding_status.Needs_setup);
  write runtime_path runtime_text;
  (* The server's boot reconcile refuses every Keeper when one metadata file
     cannot be read, so the readable ones do not make the workspace openable. *)
  write (Filename.concat metadata_dir "broken-one.json") "{broken";
  let one_broken = inspect ~base_path:(Some base) in
  check bool "one unreadable Keeper is invalid history" true
    (condition Onboarding_status.Keeper_persistence one_broken = Onboarding_status.Invalid);
  check bool "and keeps the journey, as boot would refuse" true
    (Onboarding_status.opening one_broken = Onboarding_status.Needs_journey);
  check bool "the unreadable Keeper is named" true
    (String_util.contains_substring
       (message Onboarding_status.Keeper_persistence one_broken) "broken-one");
  check string "observation does not repair it" "{broken"
    (read (Filename.concat metadata_dir "broken-one.json"))

(* A link that leads to itself stands for a directory the doctor may not
   enter. Whether it holds a Keeper is not known, so the doctor does not offer
   to create the first one. *)
let an_unread_history_is_not_an_empty_one () = with_workspace @@ fun base ->
  runtime_workspace base;
  let keepers = Filename.concat base ".masc/keepers" in
  Unix.symlink keepers keepers;
  let observed = inspect ~base_path:(Some base) in
  check bool "the history is invalid, not absent" true
    (condition Onboarding_status.Keeper_persistence observed = Onboarding_status.Invalid);
  check bool "and the journey stays, as nothing says the history is empty" true
    (Onboarding_status.opening observed = Onboarding_status.Needs_journey)

(* A server starts on each of these files and goes past what it cannot use, so
   the history opens as it does beside that server. The doctor names what the
   server goes past. *)
let what_a_server_goes_past_keeps_history_open () =
  with_workspace @@ fun base ->
  runtime_workspace base;
  let root = Filename.concat base ".masc" in
  let metadata_dir = Filename.concat root "keepers" in
  Unix.mkdir metadata_dir 0o700;
  write (Filename.concat metadata_dir "scout.json")
    (Yojson.Safe.to_string (Masc_test_deps.current_meta_json_fixture ~name:"scout" ()));
  let runtime_path = Filename.concat root "config/runtime.toml" in
  let settings = read runtime_path in
  let with_next_step step =
    String.split_on_char '\n' settings
    |> List.map (fun line ->
      if String.starts_with ~prefix:"steps = [" line
      then Printf.sprintf "%s, { %s }]" (String.sub line 0 (String.length line - 1)) step
      else line)
    |> String.concat "\n" in
  let without_its_key = {|
[providers.moved]
display-name = "Moved"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"
credentials = { type = "file", path = "/nowhere/key" }

[runtime.services.moved.models."deepseek-v4.1-flash"]
max-context = 32768
tools-support = true
|} in
  let a_job_without_a_deadline =
    (String.split_on_char '\n' settings
     |> List.filter (fun line -> not (String.starts_with ~prefix:"exact-body-timeout-s" line))
     |> String.concat "\n")
    ^ {|
[runtime.exact_output_lanes.board_attention_exact]
steps = [{ service = "ollama_cloud", model = "deepseek-v4.1-flash" }]
|} in
  List.iter (fun (what, text, place) ->
    write runtime_path text;
    let observed = inspect ~base_path:(Some base) in
    check bool (what ^ ": the history opens") true
      (Onboarding_status.opening observed = Onboarding_status.Open_existing_history);
    check bool (what ^ ": the doctor says where it is") true
      (String_util.contains_substring
         (message Onboarding_status.Runtime_configuration observed) place))
    [ "a step of a service nobody has"
    , with_next_step {|service = "nobody", model = "any"|}
    , "runtime.orders.main.steps.2.service"
    ; "an account whose key file is gone"
    , with_next_step {|service = "moved", model = "deepseek-v4.1-flash"|} ^ without_its_key
    , "providers.moved.credentials"
    ; "a job on an account that says no deadline"
    , a_job_without_a_deadline
    , "providers.ollama_cloud.exact-body-timeout-s"
    ]

(* Only what every Keeper shares holds history closed; the model connection,
   this computer's sandbox and runtime roots of persons are advisory. Pinned
   per id so moving a check across fails here instead of silently changing
   what a bare `masc` opens. *)
let only_shared_checks_hold_history_closed () =
  (* Exhaustive, so a new check id does not compile here until its role is
     decided in this test too. *)
  let expected : Onboarding_status.check_id -> Onboarding_status.role = function
    | Workspace | Runtime_configuration | Keeper_persistence | Auth_config_refused ->
      Required_to_open
    | Model_connection | Sandbox | Person_account_homes -> Advisory
  in
  List.iter (fun id ->
      check bool (Onboarding_status.check_id_name id) true
        (Onboarding_status.role id = expected id))
    Onboarding_status.[ Workspace; Runtime_configuration; Keeper_persistence;
                        Model_connection; Sandbox;
                        Auth_config_refused; Person_account_homes ];
  check bool "no workspace never opens history" true
    (Onboarding_status.opening (inspect ~base_path:None)
     = Onboarding_status.Needs_journey)

(* A workspace whose config asks for accounts boots the account server. Its
   history does not open and the journey of a single user does not run,
   whatever else the workspace holds, and this computer's sandbox is not
   probed. *)
let a_workspace_that_asks_for_accounts_is_an_account_installation () =
  with_workspace @@ fun base ->
  runtime_workspace base;
  let root = Filename.concat base ".masc" in
  let metadata_dir = Filename.concat root "keepers" in
  Unix.mkdir metadata_dir 0o700;
  write (Filename.concat metadata_dir "geek-scout.json")
    (Yojson.Safe.to_string (Masc_test_deps.current_meta_json_fixture ~name:"geek-scout" ()));
  let run, calls = fixture_runner healthy_docker in
  let inspect () =
    Onboarding_status.inspect ~run ~base_path:(Some base) in
  check bool "without a request, the history opens" true
    (Onboarding_status.opening (inspect ()) = Onboarding_status.Open_existing_history);
  check bool "and this computer's sandbox was probed" true (calls () <> []);
  let auth = Filename.concat root "auth" in
  Unix.mkdir auth 0o700;
  let config = Filename.concat auth "config.json" in
  let old_keys = {|{"enabled":true,"require_token":true,"account_mode":"Multi_account"}|} in
  let login_clients = {|{}|} in
  write config login_clients;
  check bool "a config.json that decodes opens existing history" true
    (Onboarding_status.opening (inspect ()) = Onboarding_status.Open_existing_history);
  (* Runtime roots that persons left behind are reported, with the turns the
     server refuses while they are there; the history still opens. *)
  let ids observed =
    List.map (fun (c : Onboarding_status.check) -> Onboarding_status.check_id_name c.id)
      observed.Onboarding_status.checks in
  check bool "no runtime roots of persons, no check" false
    (List.mem "person_account_homes" (ids (inspect ())));
  let left_behind = Filename.concat root Runtime_account_home_layout.accounts_dir in
  Unix.mkdir left_behind 0o700;
  check bool "empty folders of persons, no check" false
    (List.mem "person_account_homes" (ids (inspect ())));
  let login = Filename.concat left_behind "login" in
  Out_channel.with_open_bin login (fun (_ : Out_channel.t) -> ());
  let with_roots = inspect () in
  check bool "runtime roots of persons are reported" true
    (condition Onboarding_status.Person_account_homes with_roots = Onboarding_status.Needs_setup);
  check (option string) "with the sentence a refused turn would get first"
    (Runtime_account_access.person_homes_notice (Ok true))
    (Some (message Onboarding_status.Person_account_homes with_roots));
  check (option string) "a workspace without them is told nothing" None
    (Runtime_account_access.person_homes_notice (Ok false));
  check bool "and the history still opens" true
    (Onboarding_status.opening with_roots = Onboarding_status.Open_existing_history);
  Sys.remove login;
  Unix.rmdir left_behind;
  write config old_keys;
  let asked = List.length (calls ()) in
  let observed = inspect () in
  check bool "a config.json with the removed keys is refused by boot" true
    (Onboarding_status.opening observed = Onboarding_status.Refused_by_boot);
  check (list string) "the workspace and the refusal are its checks"
    [ "workspace"; "auth_config_refused" ]
    (List.map (fun (c : Onboarding_status.check) -> Onboarding_status.check_id_name c.id)
       observed.Onboarding_status.checks);
  check int "no command is issued for it" asked (List.length (calls ()));
  check string "the config is left as it was" old_keys (read config);
  (* A config.json the boot does not decode: the boot of this workspace stops,
     so the doctor says so in the words of the boot and offers no journey. *)
  let unknown = {|{"account_mode":"multi_account"}|} in
  write config unknown;
  let asked = List.length (calls ()) in
  let observed = inspect () in
  check bool "an undecodable config is refused, not a journey" true
    (Onboarding_status.opening observed = Onboarding_status.Refused_by_boot);
  check (list string) "the workspace and the refusal are its checks"
    [ "workspace"; "auth_config_refused" ]
    (ids observed);
  check bool "the refusal is invalid" true
    (condition Onboarding_status.Auth_config_refused observed = Onboarding_status.Invalid);
  (* The refusal a boot of this file gives (test_authz_boot_mode_read pins
     that the boot decides it), in the boot's words. *)
  let boot_sentence =
    Authz_boot_mode.refusal_to_string
      (Authz_boot_mode.Config_unreadable {|auth_config_of_yojson fields mismatch (unknown=[account_mode])|})
  in
  check bool "with the sentence the boot stops with" true
    (String.starts_with ~prefix:boot_sentence
       (message Onboarding_status.Auth_config_refused observed));
  check int "no command is issued for it" asked (List.length (calls ()));
  (match Onboarding_status.to_json observed with
   | `Assoc fields ->
     check bool "the document names the opening" true
       (List.assoc_opt "opening" fields = Some (`String "refused_by_boot"))
   | _ -> fail "the document is an object");
  check string "the config is left as it was" unknown (read config)

let sandbox_of state = Onboarding_status.sandbox_check_of_entry
  { Readiness.backend = Readiness.Apple_container; state; guest_verification = Readiness.Not_run }

let sandbox_check_of_entry_for backend state = Onboarding_status.sandbox_check_of_entry
  { Readiness.backend; state; guest_verification = Readiness.Not_run }

let sandbox_check_of observed =
  List.find (fun (c : Onboarding_status.check) -> c.id = Onboarding_status.Sandbox)
    observed.Onboarding_status.checks

(* The doctor's answer for this computer's sandbox, with the commands it spent. *)
let doctor_sandbox responses = with_workspace @@ fun base ->
  runtime_workspace base;
  let run, calls = fixture_runner responses in
  let observed = Onboarding_status.inspect ~run ~base_path:(Some base) in
  sandbox_check_of observed, calls ()

(* What the probe itself answers for Apple Container on the same fixture. *)
let apple_probe responses =
  let run, _ = fixture_runner responses in
  (Readiness.probe ~host:Readiness.Macos ~run
     ~require_rootless:false ~require_userns:false Readiness.Apple_container).state

(* On macOS 26 the doctor asks Apple Container first. The four situations
   below are different facts about it: each one must reach the check as its
   own condition and its own reason. None of these fixtures answers for
   Docker, so the Apple reason is the one shown. *)
let this_macs_apple_container_is_probed_not_assumed () =
  let healthy = macos26_arm64_host
    @ [ apple_inventory, Ok "[]"; rosetta_installed; apple_settings ~rosetta:true ~kernel:true ] in
  let ready, ready_calls = doctor_sandbox healthy in
  check bool "a service that answers is ready but unverified" true
    (ready = sandbox_of Readiness.Service_ready);
  check bool "an answering service is Needs_verification" true
    (ready.condition = Onboarding_status.Needs_verification);
  check bool "a ready Apple Container leaves Docker unasked" false (List.mem docker_info ready_calls);

  (* The builder VM starts with Rosetta unless build.rosetta is false, and does
     not start on a Mac without it. *)
  let no_rosetta = macos26_arm64_host
    @ [ apple_inventory, Ok "[]"; rosetta_absent; apple_settings ~rosetta:true ~kernel:true ] in
  let rosetta, rosetta_calls = doctor_sandbox no_rosetta in
  let rosetta_state = apple_probe no_rosetta in
  check bool "the probe says a prerequisite is missing" true
    (match rosetta_state with Readiness.Missing_prerequisite _ -> true | _ -> false);
  check bool "that is the Rosetta question, not the kernel one" true
    (rosetta_state <> Readiness.Missing_prerequisite Readiness.kernel_missing_reason);
  check bool "the doctor carries the probe's own Rosetta reason" true
    (rosetta = sandbox_of rosetta_state);
  check bool "a builder that cannot start needs setup" true
    (rosetta.condition = Onboarding_status.Needs_setup);
  check bool "the setup action is offered" true
    (rosetta.actions = [Onboarding_status.Configure_sandbox]);
  check bool "Docker is asked next" true (List.mem docker_info rosetta_calls);
  check bool "Rosetta is what the CLI's own question names" true
    (Readiness.apple_container_needs_rosetta
       ~run:(fst (fixture_runner no_rosetta)));

  let no_kernel = macos26_arm64_host
    @ [ apple_inventory, Ok "[]"; rosetta_installed; apple_settings ~rosetta:true ~kernel:false ] in
  let kernel, kernel_calls = doctor_sandbox no_kernel in
  check bool "a missing default kernel names the kernel" true
    (kernel = sandbox_of (Readiness.Missing_prerequisite Readiness.kernel_missing_reason));
  check bool "a missing default kernel needs setup" true
    (kernel.condition = Onboarding_status.Needs_setup);
  check bool "Rosetta and kernel are told apart" true (kernel.message <> rosetta.message);
  check bool "the CLI's kernel question agrees" true
    (Readiness.apple_container_needs_default_kernel
       ~run:(fst (fixture_runner no_kernel)));

  let stopped = macos26_arm64_host
    @ [ apple_inventory, Error Readiness.Command_failed; rosetta_installed;
        apple_settings ~rosetta:true ~kernel:true ] in
  let stopped_check, stopped_calls = doctor_sandbox stopped in
  check bool "a service that refuses its inventory needs setup" true
    (stopped_check.condition = Onboarding_status.Needs_setup);
  check bool "the probe calls that Probe_failed" true
    (match apple_probe stopped with Readiness.Probe_failed _ -> true | _ -> false);
  check bool "a stopped service is not an answering one" true
    (stopped_check <> ready);
  let absent, absent_calls = doctor_sandbox macos26_arm64_host in
  check bool "a missing container command needs setup" true
    (absent.condition = Onboarding_status.Needs_setup);
  check bool "a missing command and a stopped service say different things" true
    (absent.message <> stopped_check.message);
  List.iter (fun (what, calls) ->
    check bool (what ^ " stays within a handful of read-only commands") true
      (List.length calls <= 8))
    [ "healthy", ready_calls; "no Rosetta", rosetta_calls; "no kernel", kernel_calls;
      "stopped", stopped_calls; "absent", absent_calls ];
  check int "a healthy Apple Container costs six commands" 6 (List.length ready_calls)

(* An Apple Container that cannot be used does not hide a Docker that can. *)
let a_ready_docker_answers_for_a_mac_whose_apple_container_cannot () =
  let fallback = macos26_arm64_host
    @ [ apple_inventory, Ok "[]"; rosetta_absent; apple_settings ~rosetta:true ~kernel:true;
        docker_info, Ok {|{"OSType":"linux","SecurityOptions":[]}|} ] in
  let observed, _ = doctor_sandbox fallback in
  check bool "the ready Docker is what the doctor reports" true
    (observed = sandbox_check_of_entry_for Readiness.Docker Readiness.Service_ready)

let linux_asks_docker_only () =
  let ready, calls = doctor_sandbox healthy_docker in
  check bool "a Docker engine that answers is ready but unverified" true
    (ready.condition = Onboarding_status.Needs_verification);
  check bool "the Docker probe asks the Docker engine" true
    (List.mem docker_info calls);
  check bool "no Apple Container command is issued on Linux" false
    (List.exists (fun argv -> List.mem argv [apple_inventory; apple_properties; rosetta_receipt]) calls);
  let down, _ = doctor_sandbox
    (linux_host @ [ docker_info, Error Readiness.Command_failed ]) in
  check bool "a Docker daemon that refuses to answer needs setup" true
    (down.condition = Onboarding_status.Needs_setup);
  check bool "a stopped daemon is not rated like a healthy one" true (down <> ready);
  let no_docker, _ = doctor_sandbox linux_host in
  check bool "a host without docker needs setup" true
    (no_docker.condition = Onboarding_status.Needs_setup);
  let unknown_host, no_commands = doctor_sandbox [] in
  check bool "a host that cannot be identified needs setup" true
    (unknown_host.condition = Onboarding_status.Needs_setup);
  check string "with the sentence that names the hosts MASC serves"
    Readiness.unsupported_host_reason unknown_host.message;
  check bool "host detection alone is what a failed host spends" true (List.length no_commands <= 3)

(* A Keeper file names its own sandbox; the doctor reads none of them. A
   Keeper declaring Kata on a Linux host leaves the doctor asking Docker. *)
let the_doctor_reads_no_keeper_file () = with_workspace @@ fun base ->
  runtime_workspace base;
  let keepers = Filename.concat base ".masc/config/keepers" in
  Unix.mkdir keepers 0o700;
  write (Filename.concat keepers "scout.toml")
    "[keeper]\nactivation_mode = \"manual\"\nsandbox_profile = \"microvm\"\nmicrovm_backend = \"nerdctl_kata\"\nsandbox_image = \"base\"\n";
  let run, calls = fixture_runner healthy_docker in
  let observed = sandbox_check_of (Onboarding_status.inspect ~run ~base_path:(Some base)) in
  check bool "Docker is reported" true
    (observed = sandbox_check_of_entry_for Readiness.Docker Readiness.Service_ready);
  check bool "Kata is not asked" false
    (List.exists (fun argv -> List.mem "nerdctl" argv || List.mem "kata-runtime" argv) (calls ()))

(* Every state the probe can return, once, so a new variant breaks this table
   and the mapping together. *)
let every_probe_state_has_one_condition () =
  let condition state = (sandbox_of state).condition in
  let setup = Onboarding_status.Needs_setup and verify = Onboarding_status.Needs_verification in
  check bool "Service_ready" true (condition Readiness.Service_ready = verify);
  check bool "Needs_configuration" true (condition (Readiness.Needs_configuration "r") = setup);
  check bool "Missing_prerequisite" true (condition (Readiness.Missing_prerequisite "r") = setup);
  check bool "Unsupported_host" true (condition (Readiness.Unsupported_host "r") = setup);
  check bool "Unsupported_capability" true (condition (Readiness.Unsupported_capability "r") = setup);
  check bool "Probe_failed" true (condition (Readiness.Probe_failed "r") = setup);
  List.iter (fun state ->
    check bool "a probe reason reaches the operator whole" true
      (String_util.contains_substring (sandbox_of state).message "the one reason"))
    Readiness.[ Needs_configuration "the one reason"; Missing_prerequisite "the one reason";
                Unsupported_host "the one reason"; Unsupported_capability "the one reason";
                Probe_failed "the one reason" ]

let () = run "Onboarding observations"
  ["first use", [test_case "missing environment is an actionable state" `Quick absent_workspace;
                 test_case "uninitialized workspace is read-only" `Quick new_location_stays_untouched;
                 test_case "a saved model is not verified" `Quick a_saved_model_is_not_verified;
                 test_case "a load failure names its site and id" `Quick
                   a_load_failure_says_what_failed;
                 test_case "persisted history opens whatever its names" `Quick
                   persisted_history_opens_whatever_its_names;
                 test_case "an unread history is not an empty one" `Quick
                   an_unread_history_is_not_an_empty_one;
                 test_case "what a server goes past keeps history open" `Quick
                   what_a_server_goes_past_keeps_history_open;
                 test_case "only checks every Keeper shares hold history closed" `Quick
                   only_shared_checks_hold_history_closed;
                 test_case "a workspace that asks for accounts is an account installation" `Quick
                   a_workspace_that_asks_for_accounts_is_an_account_installation];
   "sandbox probe", [test_case "this Mac's Apple Container is probed, not assumed" `Quick
                       this_macs_apple_container_is_probed_not_assumed;
                     test_case "a ready Docker answers for a Mac whose Apple Container cannot" `Quick
                       a_ready_docker_answers_for_a_mac_whose_apple_container_cannot;
                     test_case "Linux asks Docker only" `Quick linux_asks_docker_only;
                     test_case "the doctor reads no Keeper file" `Quick the_doctor_reads_no_keeper_file;
                     test_case "every probe state has one condition" `Quick
                       every_probe_state_has_one_condition]]
