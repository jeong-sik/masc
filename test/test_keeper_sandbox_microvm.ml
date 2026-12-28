(* The argv is built before anything can run it, so these tests are what say
   it is right. Measured against container CLI 1.3.0 on 2026-08-28: every
   flag asserted here was accepted by a live `container run`, and the two in
   [unsupported_docker_flags] were rejected with "Unknown option". *)

module M = Masc.Keeper_sandbox_microvm
module Backend = Masc.Keeper_microvm_backend
module Runtime = Masc.Keeper_sandbox_runtime
module Profile = Keeper_types_profile_sandbox

(* [List.ends_with] does not exist in the standard library; this is the
   suffix check the probe-argv assertions below need. *)
let list_ends_with suffix lst =
  let suffix_len = List.length suffix in
  let rec drop n l = if n <= 0 then l else drop (n - 1) (List.tl l) in
  List.length lst >= suffix_len && drop (List.length lst - suffix_len) lst = suffix
;;

(* This file is Apple's lane. Measured against container CLI 1.3.0, and the
   per-runtime table lives in test_keeper_microvm_backend.ml, so a boot argv
   here is the Apple one made unconditional. A refusal would mean the Apple
   arm lost a guarantee it has a flag for, which is the failure worth a loud
   test rather than a silent [Error]. *)
let apple_boot_argv = function
  | Ok argv -> argv
  | Error refusals ->
    Alcotest.fail
      (M.constraint_refusals_message Backend.Apple_container refusals)
;;

let probe_mount_args =
  [ "-v"; "/base/.masc/config:/tmp/masc-runtime/.masc/config:ro" ]
  @ M.work_volume_mount_args ~volume_name:"masc-keeper-work-probe"
  @ M.shim_mount_args ~host_dir:"/base/.masc/microvm/shim"
      ~config_host_dir:"/base/.masc/microvm/shim-config/base"

(* Apple's runtime can spell both modes, so a refusal here is a defect in the
   fixture rather than a case the boot argv tests are about. *)
let apple_network_args ~dns network =
  match M.network_args_for Backend.Apple_container ~dns ~keeper_name:"probe" ~policy_proxy:None network with
  | Ok args -> args
  | Error detail ->
    Alcotest.failf "Apple's runtime refused a network mode it can spell: %s" detail

let guest_size ~memory ~cpus =
  match
    ( Keeper_microvm_guest_size.memory_of_string memory
    , Keeper_microvm_guest_size.cpus_of_int cpus )
  with
  | Ok memory, Ok cpus -> { Keeper_microvm_guest_size.memory; cpus }
  | Error detail, (Ok _ | Error _) | Ok _, Error detail -> Alcotest.fail detail

let argv ?(network = Profile.Network_none) () =
  apple_boot_argv
  @@ M.turn_start_argv_for
    Backend.Apple_container
    ~container_name:"masc-keeper-vm-probe"
    ~label_args:[ "--label"; "masc.mcp.kind=keeper-vm" ]
    ~uid:501
    ~gid:20
    ~guest_size:(guest_size ~memory:"2g" ~cpus:4)
    ~network_args:(apple_network_args ~dns:(Some "1.1.1.1") network)
    ~mount_args:probe_mount_args
    ~image:"masc-keeper-sandbox:local"
    ~constraints:Backend.all_guest_constraints

let contains needle haystack = List.exists (String.equal needle) haystack

let index_of needle haystack =
  let rec go i = function
    | [] -> None
    | x :: _ when String.equal x needle -> Some i
    | _ :: rest -> go (i + 1) rest
  in
  go 0 haystack


let adjacent ~flag ~value argv =
  let rec go = function
    | a :: b :: rest -> (String.equal a flag && String.equal b value) || go (b :: rest)
    | _ -> false
  in
  go argv

(* container errors on an unknown option instead of ignoring it, so copying
   Docker's argv wholesale would fail every call rather than quietly weaken
   the sandbox. This is the assertion that catches that copy. *)
let test_omits_flags_container_rejects () =
  let a = argv () in
  List.iter
    (fun flag ->
       if contains flag a
       then
         Alcotest.failf
           "turn_start_argv passes %s, which container run rejects with \"Unknown \
            option\" -- every boot would fail"
           flag)
    M.unsupported_docker_flags

(* The hardening that does carry over. Dropping any of these silently is the
   failure this pins: the profile is chosen for isolation, so an argv that
   forgets --read-only still runs, and nothing else would notice. *)
let test_keeps_the_hardening_container_accepts () =
  let a = argv () in
  Alcotest.(check bool) "drops capabilities" true (adjacent ~flag:"--cap-drop" ~value:"ALL" a);
  Alcotest.(check bool) "read-only rootfs" true (contains "--read-only" a);
  Alcotest.(check bool) "removes the container" true (contains "--rm" a);
  Alcotest.(check bool) "runs as the caller" true (adjacent ~flag:"--user" ~value:"501:20" a);
  Alcotest.(check bool) "caps memory" true (adjacent ~flag:"--memory" ~value:"2048m" a)

(* The guest's tree is its work volume. A host playground path on
   the boot argv would put the tree back on virtiofs, where every file the
   guest touches pins a host vnode -- the mount that panicked the host. *)
let test_never_mounts_the_host_playground () =
  let a = argv () in
  List.iter
    (fun arg ->
       if String.length arg >= 16 && String.equal (String.sub arg 0 16) "/base/.masc/play"
       then Alcotest.failf "turn_start_argv mounts the host playground: %s" arg)
    a;
  Alcotest.(check bool)
    "the work volume is mounted at its guest root"
    true
    (adjacent ~flag:"--volume" ~value:("masc-keeper-work-probe:" ^ M.work_volume_guest_root) a);
  Alcotest.(check bool)
    "starts on the work volume"
    true
    (adjacent ~flag:"--workdir" ~value:M.work_volume_guest_root a)

(* Network_none has to reach the command as an argument. An empty list here
   would leave the guest on the default network while the profile reported
   "none" -- the shape of #31178, one layer down. *)
let test_closed_network_is_spelled_on_the_command () =
  Alcotest.(check (list string))
    "none closes the network"
    [ "--network"; "none" ]
    (apple_network_args ~dns:(Some "1.1.1.1") Profile.Network_none);
  (* inherit uses container's NAT, which routes outside. What it needs is a
     nameserver: the guest's resolver points at the gateway and the gateway
     refuses DNS from inside, so an inherit guest with no --dns routes fine
     and resolves nothing -- which reads as a dead network and is what made
     an earlier version refuse inherit on a claim that was wrong. *)
  Alcotest.(check (list string))
    "inherit carries the nameserver"
    [ "--dns"; "1.1.1.1" ]
    (apple_network_args ~dns:(Some "1.1.1.1") Profile.Network_inherit);
  Alcotest.(check (list string))
    "an empty nameserver passes no --dns"
    []
    (apple_network_args ~dns:(Some "") Profile.Network_inherit);
  Alcotest.(check bool)
    "the closed network reaches the boot argv"
    true
    (adjacent ~flag:"--network" ~value:"none" (argv ~network:Profile.Network_none ()));
  Alcotest.(check bool)
    "an inherit guest is given a resolver"
    true
    (adjacent ~flag:"--dns" ~value:"1.1.1.1" (argv ~network:Profile.Network_inherit ()))

(* The policy network's two reads disagree about [--format json]: [network
   list] answers a human table without it, while [network inspect] rejects the
   flag outright ("Unknown option '--format'", container 1.3.1, 2026-09-05)
   and already answers JSON. #33135 removed the flag from the inspect argv
   after every policy boot failed at reading the gateway; an argument-
   consistency cleanup that re-adds it would reintroduce that failure with
   build and tests both silent, so each argv is pinned as it was measured. *)
let test_policy_network_inspect_omits_the_flag_list_keeps_it () =
  let keeper_name = "test-keeper" in
  match M.policy_network_inspect_argv_for Backend.Apple_container ~keeper_name with
  | Error detail ->
    Alcotest.failf "Apple's policy lane refused the inspect argv: %s" detail
  | Ok inspect ->
    (match M.policy_network_list_argv_for Backend.Apple_container with
     | Error detail ->
       Alcotest.failf "Apple's policy lane refused the list argv: %s" detail
     | Ok listing ->
       Alcotest.(check (list string))
         "inspect carries no --format (container rejects it)"
         [ "container"; "network"; "inspect"; M.policy_network_name ~keeper_name ]
         inspect;
       Alcotest.(check (list string))
         "list is asked for the machine form"
         [ "container"; "network"; "list"; "--format"; "json" ]
         listing);
  (* The refusal is half the contract: a backend with no policy lane must
     not grow a network argv silently. *)
  List.iter
    (fun backend ->
       match M.policy_network_inspect_argv_for backend ~keeper_name with
       | Error message ->
         Alcotest.(check bool)
           "non-policy backends refuse by name"
           true
           (Astring.String.is_infix ~affix:"microvm_policy_network_unsupported" message)
       | Ok argv ->
         Alcotest.failf
           "%s has no policy lane but built a network inspect argv: %s"
           (Backend.to_string backend)
           (String.concat " " argv))
    [ Backend.Microsandbox; Backend.Nerdctl_kata ]
;;

let test_policy_gateway_requires_one_strict_ipv4_observation () =
  List.iter (fun inspect ->
    match M.policy_network_gateway ~inspect with
    | Ok gateway -> Alcotest.(check string) "actual IPv4 gateway" "192.0.2.1" gateway
    | Error detail -> Alcotest.fail detail)
    [ {|{"status":{"ipv4Gateway":"192.0.2.1"}}|}
    ; {|[{"status":{"ipv4Gateway":"192.0.2.1"}}]|} ];
  List.iter (fun inspect ->
    match M.policy_network_gateway ~inspect with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "ambiguous or non-IPv4 gateway was admitted")
    [ "not json"; "[]"
    ; {|[{"status":{"ipv4Gateway":"192.0.2.1"}},{"status":{"ipv4Gateway":"192.0.2.2"}}]|}
    ; {|{"status":{"ipv4Gateway":"192.0.2.1"},"status":{"ipv4Gateway":"192.0.2.2"}}|}
    ; {|{"status":{"ipv4Gateway":"192.0.2.1","ipv4Gateway":"192.0.2.2"}}|}
    ; {|{"status":{"ipv4Gateway":""}}|}
    ; {|{"status":{"ipv4Gateway":"proxy.example"}}|}
    ; {|{"status":{"ipv4Gateway":"999.0.2.1"}}|}
    ; {|{"status":{"ipv4Gateway":"::1"}}|}
    ; {|{"status":{"ipv4Gateway":"192.0.2.1:8080"}}|}
    ; {|{"status":{"ipv4Gateway":null}}|} ]
;;

let inspect_result status stdout stderr = status, stdout, stderr

let test_image_probe_uses_structured_evidence () =
  let present =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 0) {|[{"configuration":{}}]|} "")
      ~listing:None
  in
  (match present with
   | M.Image_present -> ()
   | _ -> Alcotest.fail "valid inspect JSON must establish image presence");
  let missing =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 1) "any human prose" "any stderr")
      ~listing:(Some (inspect_result (Unix.WEXITED 0) "[]" ""))
  in
  (match missing with
   | M.Image_missing -> ()
   | _ -> Alcotest.fail "a healthy structured listing must distinguish a missing image");
  let service_dead =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 1) "same exit code" "")
      ~listing:(Some (inspect_result (Unix.WEXITED 1) "" "service unavailable"))
  in
  (match service_dead with
   | M.Image_probe_failed { phase = M.Image_list; _ } -> ()
   | _ -> Alcotest.fail "an unreadable image store must stay probe-failed");
  let malformed =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 0) "not json" "")
      ~listing:None
  in
  (match malformed with
   | M.Image_probe_failed { phase = M.Image_inspect; _ } -> ()
   | _ -> Alcotest.fail "successful status with malformed JSON must fail closed");
  let malformed_listing =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 1) "" "")
      ~listing:(Some (inspect_result (Unix.WEXITED 0) "not json" ""))
  in
  (match malformed_listing with
   | M.Image_probe_failed { phase = M.Image_list; _ } -> ()
   | _ -> Alcotest.fail "malformed listing JSON must not establish image absence");
  let cli_missing =
    M.classify_image_probe
      ~inspect_shape:M.Json_array
      ~listing_shape:M.Json_array
      ~inspect:(inspect_result (Unix.WEXITED 127) "" "not found")
      ~listing:None
  in
  match cli_missing with
  | M.Image_cli_unavailable -> ()
  | _ -> Alcotest.fail "exit 127 must preserve the CLI-unavailable class"

let test_image_lock_marker_is_read_from_inspect_json () =
  let with_marker =
    {|[{"Config":{"Labels":{"masc.sandbox.opam_lock_sha256":"abc123"}}}]|}
  in
  Alcotest.(check (option string)) "marker" (Some "abc123")
    (M.image_lock_marker_from_inspect with_marker);
  Alcotest.(check (option string)) "object response marker" (Some "def456")
    (M.image_lock_marker_from_inspect
       {|{"config":{"labels":{"masc.sandbox.opam_lock_sha256":"def456"}}}|});
  Alcotest.(check (option string)) "missing marker" None
    (M.image_lock_marker_from_inspect {|[{"Config":{"Labels":{}}}]|})

(* [msb image inspect --format json] answers a bare object where the other
   two answer an array of one (measured 0.6.16, 2026-09-04). Read with the
   array check, an image that is present classified as "the probe could not
   say" -- the inverse of what the probe exists for, and it took every msb
   keeper down before boot. *)
let test_the_inspect_shape_follows_the_runtime () =
  let msb_inspect_stdout = {|{"architecture":"arm64","reference":"x:local"}|} in
  Alcotest.(check bool)
    "msb answers an object"
    true
    (match M.image_inspect_shape_for Backend.Microsandbox with
     | M.Json_object -> true
     | M.Json_array | M.Json_lines -> false);
  (match
     M.classify_image_probe
       ~inspect_shape:
         (M.image_inspect_shape_for Backend.Microsandbox)
       ~listing_shape:
         (M.image_listing_shape_for Backend.Microsandbox)
       ~inspect:(inspect_result (Unix.WEXITED 0) msb_inspect_stdout "")
       ~listing:None
   with
   | M.Image_present -> ()
   | M.Image_missing | M.Image_cli_unavailable | M.Image_probe_failed _ ->
     Alcotest.fail "an msb image that is present must classify as present");
  (* And the object is not accepted where an array is the runtime's answer,
     so the shape is a real discriminator rather than a widened check. *)
  match
    M.classify_image_probe
      ~inspect_shape:
        (M.image_inspect_shape_for Backend.Apple_container)
      ~listing_shape:
        (M.image_listing_shape_for Backend.Apple_container)
      ~inspect:(inspect_result (Unix.WEXITED 0) msb_inspect_stdout "")
      ~listing:None
  with
  | M.Image_probe_failed { phase = M.Image_inspect; _ } -> ()
  | M.Image_present | M.Image_missing | M.Image_cli_unavailable
  | M.Image_probe_failed _ ->
    Alcotest.fail "Apple's runtime must not accept msb's inspect shape"

(* ── Refusal wiring ─────────────────────────────────────────────
   The profile parses, the argv builder exists, and nothing starts the
   guest yet. These pin the contract of that gap: every dispatch surface
   refuses with the shared sentence instead of running docker. *)

let temp_dir prefix =
  let dir = Filename.temp_file prefix "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

(* The shipped catalog's layouts: a started server writes one shim config
   for each (RFC guest-shim-config-follows-its-image D3). *)
let shipped_images () =
  match Masc.Keeper_sandbox_image_resolver.shipped_layouts () with
  | Ok images -> images
  | Error error -> Alcotest.fail (Masc.Keeper_sandbox_image_catalog.load_error_to_string error)

let microvm_meta ~name : Masc.Keeper_meta_contract.keeper_meta =
  let json =
    `Assoc
      [ ("name", `String name)
      ; ("trace_id", `String ("trace-" ^ name))
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  (* A guest that reached dispatch was booted on a runtime, so the fixture
     carries one. Durable meta leaves the field empty and the TOML resolve
     fills it; skipping it here would test a state no booted guest is in. *)
  | Ok meta ->
    { meta with
      sandbox_profile = Profile.Micro_vm
    ; microvm_backend = Some Backend.Apple_container
      (* Booting needs an image name too: the reconcile fills it from the
         Keeper TOML, and the guest mounts that image's shim config. *)
    ; sandbox_image = Some "base"
    }
  | Error e -> Alcotest.fail e

(* Off Micro_vm the runtime field is empty: the TOML load refuses the key
   there, and a Docker keeper carrying one would be a second place for the
   answer to live. *)
let docker_meta ~name =
  { (microvm_meta ~name) with
    sandbox_profile = Profile.Docker
  ; microvm_backend = None
  }

let with_eio_fs f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing f

(* Each fixture owns its complete base, including sealed immutable snapshots. *)
let remove_snapshot_fixture base =
  let rec writable path =
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_DIR ->
      Unix.chmod path 0o700;
      Array.iter (fun name -> writable (Filename.concat path name)) (Sys.readdir path)
    | Unix.S_REG | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK | Unix.S_CHR | Unix.S_BLK -> ()
  in
  writable base;
  Fs_compat.remove_tree base
;;

let with_fake_apple_inventory ?(on_inspect = ":") ~base use =
  let bin = Filename.concat base "bin" in
  Unix.mkdir bin 0o700;
  let listing = Filename.concat base "inventory.json" in
  let calls = Filename.concat base "inventory-calls" in
  let write path content = Out_channel.with_open_bin path (fun out -> output_string out content) in
  write listing "[]";
  write calls "";
  let cli = Filename.concat bin "container" in
  write cli (Printf.sprintf {|#!/bin/sh
printf '%%s\n' "$*" >> %s
case "$*" in
  "list --all --format json") /bin/cat %s ;;
  "inspect "*) %s; if [ -f %s ]; then /bin/cat %s; else exit 99; fi ;;
  *) exit 99 ;;
esac
|} (Filename.quote calls) (Filename.quote listing) on_inspect
    (Filename.quote (Filename.concat base "guest-inspect.json"))
    (Filename.quote (Filename.concat base "guest-inspect.json")));
  Unix.chmod cli 0o700;
  let previous = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin ^ ":" ^ previous);
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" previous)
    (fun () -> use ~listing ~calls)
;;

(* [published_sockets] are (host path, guest path) pairs, as
   [container inspect] reports them. *)
let fake_apple_guest_inspect_publishing ~published_sockets ~container_name ~labels =
  `List [`Assoc
    ["id", `String container_name; "status", `Assoc ["state", `String "running"];
     "configuration", `Assoc
       ["id", `String container_name;
        "image", `Assoc ["reference", `String "fixture:image";
          "descriptor", `Assoc ["digest", `String ("sha256:" ^ String.make 64 'a')]];
        "platform", `Assoc ["architecture", `String "arm64"; "os", `String "linux"];
        "resources", `Assoc ["cpus", `Int 1; "memoryInBytes", `Int 1048576];
        "initProcess", `Assoc ["user", `Assoc ["raw", `Assoc ["userString", `String "0:0"]];
          "workingDirectory", `String "/masc-work"; "executable", `String "tail";
          "arguments", `List [`String "-f"; `String "/dev/null"]; "environment", `List []];
        "mounts", `List []; "readOnly", `Bool true; "capDrop", `List [];
        "capAdd", `List [];
        "publishedSockets", `List (List.map (fun (host_path, guest_path) ->
          `Assoc ["hostPath", `String host_path; "containerPath", `String guest_path])
          published_sockets);
        "useInit", `Bool false;
        "networks", `List [];
        "labels", `Assoc (List.map (fun (key, value) -> key, `String value) labels)]]]
;;

let fake_apple_guest_inspect ~container_name ~labels =
  fake_apple_guest_inspect_publishing ~published_sockets:[] ~container_name ~labels
;;

(* This test binary's source identity: the server under test runs only a
   shim that declares it (#52968, RFC host-and-shim-share-one-build-identity). *)
let this_source =
  match Source_identity.current with
  | Some identity -> identity
  | None -> failwith "this test build has no source identity"
;;

let this_source_declaration = Source_identity.declaration this_source

(* A source this test build is not: no git object name is all zeros. *)
let other_source = { this_source with Source_identity.commit = String.make 40 '0' }

let other_source_shim_fixture =
  "#!/bin/sh\nexit 0\n# " ^ Source_identity.declaration other_source ^ "\n"
;;

(* A fixture shim this server will mount: it declares this build's source. *)
let current_shim_fixture = "#!/bin/sh\nexit 0\n# " ^ this_source_declaration ^ "\n"

let initialize_fixture_shim ~base =
  let shim_dir = Config_dir_resolver.microvm_shim_dir ~base_path:base in
  Fs_compat.mkdir_p shim_dir;
  let binary = Filename.concat shim_dir M.shim_binary_name in
  Out_channel.with_open_bin binary (fun out -> output_string out current_shim_fixture);
  Unix.chmod binary 0o700;
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  match Masc.Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error)
;;

let publish_fixture_identity ~(config : Masc.Workspace.config) ~(meta : Masc.Keeper_meta_contract.keeper_meta) ~replace =
  let module Store = Masc.Keeper_microvm_github_identity in
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  let captured = match Masc.Keeper_github_identity.capture_tool_identity ~config ~keeper_name:meta.name with
    | Ok captured -> captured
    | Error error -> Alcotest.fail error in
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  let coordinator = Lifecycle.create () in
  Lifecycle.with_keeper_scope coordinator ~keeper_name:meta.name (fun scope ->
    if replace then (
      match Store.remove_if_guest_absent ~fs ~coordinator ~scope ~base_path:config.base_path
          ~keeper_name:meta.name ~backend:Backend.Apple_container ~network_mode:meta.network_mode ~timeout_sec:5. with
      | Ok (Store.Removed | Store.Already_absent) -> ()
      | Error error -> Alcotest.fail (Store.error_message error));
    match Store.publish_if_guest_absent ~fs ~coordinator ~scope ~base_path:config.base_path
        ~keeper_name:meta.name ~backend:Backend.Apple_container ~network_mode:meta.network_mode ~timeout_sec:5. captured with
    | Ok snapshot -> snapshot
    | Error error -> Alcotest.fail (Store.error_message error))
;;

let test_image_admission_inspects_once () =
  with_eio_fs @@ fun () ->
  let dir = temp_dir "microvm-image-cli-" in
  let cli = Filename.concat dir "container" in
  let log = Filename.concat dir "calls" in
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" previous_path;
      List.iter (fun p -> if Sys.file_exists p then Unix.unlink p) [cli; log];
      Unix.rmdir dir)
  @@ fun () ->
  let oc = open_out cli in
  Printf.fprintf oc
    "#!/bin/sh\nprintf '%%s\\n' \"$*\" >> %s\nprintf '%%s\\n' '[{}]'\n"
    (Filename.quote log);
  close_out oc;
  Unix.chmod cli 0o755;
  (match M.image_present_for Backend.Apple_container ~name:(Some "base")
           ~image:"fixture:local" ~timeout_sec:5.0 with
   | Ok () -> ()
   | Error reason -> Alcotest.fail reason);
  Alcotest.(check string) "admission and marker share one inspect"
    "image inspect fixture:local\n" (Fs_compat.load_file log)
;;

let test_live_structured_image_probe () =
  match Sys.getenv_opt "MASC_MICROVM_IMAGE_PROBE_LIVE" with
  | None -> ()
  | Some _ ->
    with_eio_fs @@ fun () ->
    match
      M.image_present_for
        Backend.Apple_container
        ~name:(Some "base")
        ~image:"masc-keeper-sandbox:local"
        ~timeout_sec:15.0
    with
    | Ok () -> ()
    | Error reason -> Alcotest.fail reason

(* The gate never builds: a Keeper's image is the build the host catalog
   promoted, and only [masc sandbox-image] builds one. An absent image comes
   back as the plain refusal; a build that ran would say so in its own
   error. *)
let test_live_an_absent_image_is_refused_not_built () =
  match Sys.getenv_opt "MASC_MICROVM_IMAGE_PROBE_LIVE" with
  | None -> ()
  | Some _ ->
    with_eio_fs @@ fun () ->
    (match
       M.image_present_for
         Backend.Apple_container
         ~name:(Some "base")
         ~image:"masc-proof-definitely-missing:never"
         ~timeout_sec:15.0
     with
     | Ok () ->
       Alcotest.fail "an absent image passed the gate"
     | Error message ->
       Alcotest.(check bool)
         "the refusal is the missing-image one"
         true
         (Astring.String.is_infix ~affix:"microvm_image_missing" message))

(* A missing promoted build needs different repair steps for each backend.
   Every store takes a promote; msb's gets its build through `msb load`
   because masc cannot build into it. *)
let test_a_missing_image_names_supported_recovery_for_its_backend () =
  let refusal backend name =
    match
      M.image_present_result_for backend ~name ~image:"masc-sandbox-ocaml:t1"
        M.Image_missing
    with
    | Ok () -> Alcotest.fail "a missing image passed the gate"
    | Error message -> message
  in
  let has message needle = Astring.String.is_infix ~affix:needle message in
  List.iter
    (fun (backend, runtime) ->
       let message = refusal backend (Some "ocaml") in
       List.iter
         (fun needle -> Alcotest.(check bool) (runtime ^ ": " ^ needle) true (has message needle))
         [ "masc-sandbox-ocaml:t1"
         ; "masc sandbox-image --recipe ocaml --source <checkout> --runtime " ^ runtime
         ; "masc sandbox-image promote ocaml <tag> --runtime " ^ runtime
         ];
       Alcotest.(check bool) (runtime ^ " is not told to roll back") false
         (has message "rollback");
       Alcotest.(check bool) (runtime ^ " is not told about a digest") false
         (has message "digest"))
    [ Backend.Apple_container, "apple_container"; Backend.Nerdctl_kata, "nerdctl_kata" ];
  let msb = refusal Backend.Microsandbox (Some "ocaml") in
  Alcotest.(check bool) "msb load is how a build reaches msb" true
    (has msb "msb load");
  Alcotest.(check bool) "msb promotes what it loaded" true
    (has msb "masc sandbox-image promote ocaml <tag> --runtime microsandbox");
  Alcotest.(check bool) "msb is not told to build" false
    (has msb "masc sandbox-image --recipe")

let test_factory_resolves_microvm_to_a_profile_carrying_runtime () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm_factory_" in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:"vm-runtime-factory" in
  let factory = Masc.Keeper_sandbox_factory.create ~config ~meta () in
  (match
     Masc.Keeper_sandbox_factory.resolve
       factory
       ~cwd:(Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta)
   with
   | Runtime { guest_profile = Micro_vm_guest; _ } -> ()
   | Runtime { guest_profile = Docker_guest; _ } ->
     Alcotest.fail "microvm factory froze a Docker contract"
   | No_factory ->
     Alcotest.fail "expected a runtime for Micro_vm"
   | Remote_ssh_profile ->
     Alcotest.fail "microvm meta must never resolve to Remote_ssh_profile");
  Masc.Keeper_sandbox_factory.cleanup factory

let test_guest_target_follows_the_factory_contract () =
  with_eio_fs @@ fun () ->
  let resolve (meta : Masc.Keeper_meta_contract.keeper_meta) =
    let base = temp_dir "guest_target_contract_" in
    let config = Masc.Workspace.default_config base in
    let store =
      match meta.sandbox_profile with
      | Profile.Micro_vm ->
        Masc.Keeper_sandbox_image_catalog.Microvm Backend.Apple_container
      | Profile.Docker -> Masc.Keeper_sandbox_image_catalog.Docker_daemon
      | Profile.Remote_ssh -> Alcotest.fail "expected a guest profile"
    in
    Masc_test_deps.write_sandbox_image_catalog ~store ~base_path:base
      [ "base", "alpine:test" ];
    let meta = { meta with sandbox_image = Some "base" } in
    let factory = Masc.Keeper_sandbox_factory.create ~config ~meta () in
    let result =
      match
        Masc.Keeper_sandbox_factory.resolve
          factory
          ~cwd:(Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta)
      with
      | Runtime binding ->
        Masc.Keeper_sandbox_shell_ir_target.guest_target
          ~binding
          ~meta
          ~cwd:(Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta)
          ~timeout_sec:60.0
          ~base_path:base
          ()
      | No_factory -> Alcotest.fail "expected a guest runtime"
      | Remote_ssh_profile -> Alcotest.fail "expected a guest, not remote SSH"
    in
    Masc.Keeper_sandbox_factory.cleanup factory;
    match result, meta.sandbox_profile with
    (* A guest endpoint runs one command per shim connection, as an OpenSSH
       endpoint does: no pipeline runner, so a pipeline is dispatched stage
       by stage. *)
    | Ok { target = Masc_exec.Sandbox_target.Micro_vm { pipeline_runner = None; _ }; _ }
      , Profile.Micro_vm
    | Ok { target = Masc_exec.Sandbox_target.Docker { pipeline_runner = Some _; _ }; _ }
      , Profile.Docker -> ()
    | Ok { target = Masc_exec.Sandbox_target.Micro_vm { pipeline_runner = Some _; _ }; _ }
      , Profile.Micro_vm ->
      Alcotest.fail "a microvm target carried a pipeline runner the shim cannot honour"
    | Ok { target = Masc_exec.Sandbox_target.Docker { pipeline_runner = None; _ }; _ }
      , Profile.Docker ->
      Alcotest.fail "the Docker target lost its pipeline runner"
    | Ok _, _ -> Alcotest.fail "guest target kind differs from the keeper profile"
    | Error error, _ -> Alcotest.fail error.message
  in
  resolve (microvm_meta ~name:"microvm-contract-probe");
  resolve (docker_meta ~name:"docker-contract-probe")

let test_guest_target_refuses_a_profile_mismatch () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "guest_target_mismatch_" in
  let config = Masc.Workspace.default_config base in
  let docker = docker_meta ~name:"contract-mismatch" in
  let microvm = { docker with sandbox_profile = Profile.Micro_vm } in
  let assert_mismatch ~factory_meta ~caller_meta =
    let factory = Masc.Keeper_sandbox_factory.create ~config ~meta:factory_meta () in
    let result =
      match
        Masc.Keeper_sandbox_factory.resolve
          factory
          ~cwd:(Masc.Keeper_sandbox.host_root_abs_of_meta ~config caller_meta)
      with
      | Runtime binding ->
        Masc.Keeper_sandbox_shell_ir_target.guest_target
          ~binding
          ~meta:caller_meta
          ~cwd:(Masc.Keeper_sandbox.host_root_abs_of_meta ~config caller_meta)
          ~timeout_sec:60.0
          ~base_path:base
          ()
      | No_factory -> Alcotest.fail "expected a guest runtime"
      | Remote_ssh_profile -> Alcotest.fail "expected a guest, not remote SSH"
    in
    Masc.Keeper_sandbox_factory.cleanup factory;
    match result with
    | Ok _ -> Alcotest.fail "a mismatched factory and caller profile reached dispatch"
    | Error error ->
      Alcotest.(check (option string))
        "typed mismatch code"
        (Some "sandbox_profile_contract_mismatch")
        (match List.assoc_opt "code" error.fields with
         | Some (`String code) -> Some code
         | Some _ | None -> None)
  in
  assert_mismatch ~factory_meta:docker ~caller_meta:microvm;
  assert_mismatch ~factory_meta:microvm ~caller_meta:docker

(* The guest's tree is its work volume. Every docker-shaped exec
   entrypoint refuses a microvm keeper before touching any CLI, so a runtime
   that says it is running needs no container behind it here. *)
let test_docker_shaped_exec_refuses_a_microvm_keeper () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm_exec_refusal_" in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:"vm-exec-refusal" in
  let runtime =
    Masc.Keeper_turn_sandbox_runtime.For_testing.create_minimal
      ~config ~meta
      ~state:(Running { container_name = "masc-keeper-vm-vm-exec-refusal-deadbeef" })
  in
  let refused label = function
    | Error message ->
      Alcotest.(check bool) (label ^ " names the remote lane") true
        (String.starts_with ~prefix:"microvm_exec_is_remote:" message)
    | Ok _ -> Alcotest.failf "%s built a docker-shaped exec for a microvm keeper" label
  in
  refused "exec_argv"
    (Masc.Keeper_turn_sandbox_runtime.exec_argv
       ~validate_cached_container:false runtime ~cwd:base ~command_argv:[ "true" ]);
  refused "run_exec_pipeline_observed"
    (Masc.Keeper_turn_sandbox_runtime.run_exec_pipeline_observed
       ~timeout_sec:1.0 runtime ~cwd:base
       ~stages:[ { Masc.Keeper_turn_sandbox_runtime.command_argv = [ "true" ]; cwd = None } ])
;;

(* What the keeper is shown: the host keeps its bookkeeping bundle for its
   own use, and the execution location names the guest's Keeper root, where
   the command runs, so the keeper's next command can reuse the name. *)
let test_execution_location_names_the_guest_root () =
  let base = temp_dir "microvm_guest_root_" in
  let config = Masc.Workspace.default_config base in
  let keeper = "vm-guest-root" in
  let meta = microvm_meta ~name:keeper in
  let host_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Alcotest.(check string) "host root stays the bookkeeping bundle"
    (Filename.concat base ".masc/playground/vm-guest-root/")
    host_root;
  let sandbox = Masc.Keeper_sandbox.of_meta ~config ~meta in
  Alcotest.(check bool) "no container root for a tree the guest owns" true
    (Option.is_none sandbox.container_root);
  let guest_root = M.keeper_work_root ~keeper_name:keeper in
  Alcotest.(check string) "the guest root is the keeper's directory on the work volume"
    "/masc-work/vm-guest-root" guest_root;
  let location ~remote_workspace_root cwd =
    Masc.Keeper_sandbox_repo_path.execution_location_json ~remote_workspace_root
      ~config ~meta ~args:(`Assoc []) ~cwd
  in
  let text name json = Yojson.Safe.Util.(member name json |> to_string) in
  let at_root = location ~remote_workspace_root:(Some guest_root) host_root in
  Alcotest.(check string) "cwd names the guest root" guest_root (text "cwd" at_root);
  Alcotest.(check string) "playground root names the guest root" guest_root
    (text "playground_root" at_root);
  Alcotest.(check string) "the guest root is the playground root" "playground_root"
    (text "scope" at_root);
  let in_repo =
    location ~remote_workspace_root:(Some guest_root)
      (Filename.concat host_root "repos/masc/lib")
  in
  Alcotest.(check string) "a checkout cwd names the guest path"
    "/masc-work/vm-guest-root/repos/masc/lib" (text "cwd" in_repo);
  Alcotest.(check string) "the checkout root names the guest path"
    "/masc-work/vm-guest-root/repos/masc" (text "repo_root" in_repo);
  Alcotest.(check string) "a checkout subpath keeps its scope" "repo_subpath"
    (text "scope" in_repo);
  let unresolved = location ~remote_workspace_root:None host_root in
  Alcotest.(check bool) "an unresolved guest root names no host path" true
    (Yojson.Safe.Util.member "cwd" unresolved = `Null);
  Alcotest.(check string) "an unresolved guest root says so"
    "microvm_namespace_unresolved" (text "reason" unresolved);
  let refused = location ~remote_workspace_root:(Some guest_root) "/masc-work/vm-other" in
  Alcotest.(check bool) "a refused cwd names no path" true
    (Yojson.Safe.Util.member "cwd" refused = `Null);
  Alcotest.(check string) "a refused cwd names the guest lane and the guest root"
    "microvm_remote_path_jail_violation: /masc-work/vm-other is outside the \
     Keeper's guest root /masc-work/vm-guest-root"
    (text "reason" refused);
  (* The prompt's workspace and the status default cwd come from here. *)
  Alcotest.(check (result string string)) "the prompt workspace is the guest root"
    (Ok guest_root)
    (Masc.Keeper_workspace_namespace.resolve ~config ~meta
       ~profile_defaults:Masc.Keeper_types_profile_defaults.empty_keeper_profile_defaults);
  (* Read and Grep name a file the way the guest's commands reach it. *)
  Alcotest.(check (result string string)) "a file the Keeper reads is named in the guest"
    (Ok "/masc-work/vm-guest-root/repos/masc/README.md")
    (Masc.Keeper_sandbox_read_backend.container_path_of_host ~config ~meta
       ~host_path:(Filename.concat host_root "repos/masc/README.md"));
  (* The keeper reuses the cwd it was shown. The host reads it back as the
     bundle path, which the remote lane maps into the guest. *)
  let normalize = Masc.Keeper_alerting_path.normalize_path_for_check_stripped in
  (match
     Masc.Keeper_tool_execute_path.resolve_tool_execute_cwd
       ~remote_workspace_root:(Some guest_root) ~config ~meta ~write_enabled:false
       ~args:(`Assoc [ "cwd", `String "/masc-work/vm-guest-root/repos/masc" ])
   with
   | Ok cwd ->
     Alcotest.(check string) "the shown guest cwd resolves to the host bundle"
       (normalize (Filename.concat host_root "repos/masc")) (normalize cwd)
   | Error error -> Alcotest.failf "the shown guest cwd was refused: %s" error);
  Alcotest.(check bool) "a sibling keeper's guest cwd stays refused" true
    (Result.is_error
       (Masc.Keeper_tool_execute_path.resolve_tool_execute_cwd
          ~remote_workspace_root:(Some guest_root) ~config ~meta ~write_enabled:false
          ~args:(`Assoc [ "cwd", `String "/masc-work/vm-other" ])));
  (* Read and Grep take the same guest cwd: one resolver serves every tool. *)
  (match
     Masc.Keeper_tool_shared_runtime.resolve_keeper_read_path ~config ~meta
       ~raw_path:"/masc-work/vm-guest-root/repos/masc"
   with
   | Ok cwd ->
     Alcotest.(check string) "Read resolves the shown guest cwd to the host bundle"
       (normalize (Filename.concat host_root "repos/masc")) (normalize cwd)
   | Error (refusal : Masc.Keeper_alerting_path.path_refusal) ->
     Alcotest.failf "Read refused the shown guest cwd: %s" refusal.message);
  Alcotest.(check bool) "Read still refuses a sibling keeper's guest path" true
    (Result.is_error
       (Masc.Keeper_tool_shared_runtime.resolve_keeper_read_path ~config ~meta
          ~raw_path:"/masc-work/vm-other/notes.txt"))
;;

(* An Execute refused for its cwd is answered in the guest's words: the
   result names the microVM lane and the guest root, and no host path. *)
let test_refused_execute_cwd_names_the_guest_lane () =
  let base = temp_dir "microvm_refused_cwd_" in
  let config = Masc.Workspace.default_config base in
  let keeper = "vm-refused-cwd" in
  let meta = microvm_meta ~name:keeper in
  let raw =
    Masc.Keeper_tool_execute_runtime.handle_tool_execute
      ~result_projection:Tool_output.default_model_projection
      ~shell_ir_rewrite:Masc.Keeper_shell_tool_command.refuse_reserved_command
      ~turn_sandbox_factory:None ~config ~meta
      ~args:
        (`Assoc
          [ "argv", `List [ `String "pwd" ]; "cwd", `String "/masc-work/vm-other" ])
      ()
  in
  Alcotest.(check bool) "the refusal names no host path" false
    (Astring.String.is_infix ~affix:base raw);
  let json = Yojson.Safe.from_string raw in
  let open Yojson.Safe.Util in
  Alcotest.(check string) "the cwd refusal is the caller's" "cwd_outside_sandbox"
    (member "code" json |> to_string);
  let location = member "execution_location" json in
  Alcotest.(check bool) "the refused cwd is not shown as a location" true
    (member "cwd" location = `Null);
  Alcotest.(check string) "the reason names the guest lane and the guest root"
    "microvm_remote_path_jail_violation: /masc-work/vm-other is outside the \
     Keeper's guest root /masc-work/vm-refused-cwd"
    (member "reason" location |> to_string)
;;

let test_turn_start_argv_shape () =
  let a =
    apple_boot_argv
    @@ M.turn_start_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-turn-probe"
      ~label_args:[ "--label"; "masc.mcp.kind=turn" ]
      ~uid:501
      ~gid:20
      ~guest_size:(guest_size ~memory:"2g" ~cpus:4)
      ~network_args:(apple_network_args ~dns:None Profile.Network_none)
      ~mount_args:[ "-v"; "/base/.masc/config:/home/keeper/.masc/config:ro" ]
      ~image:"masc-keeper-sandbox:local"
      ~constraints:Backend.all_guest_constraints
  in
  List.iter
    (fun flag ->
       if contains flag a
       then Alcotest.failf "turn_start_argv passes %s (container rejects it)" flag)
    M.unsupported_docker_flags;
  (* Options precede the image. The image entrypoint is overridden so its
     wrapper cannot change the requested hold process. *)
  if not (contains "/base/.masc/config:/home/keeper/.masc/config:ro" a)
  then Alcotest.fail "turn_start_argv drops mount_args";
  (match
     ( index_of "-v" a
     , index_of "masc-keeper-sandbox:local" a )
   with
   | Some mount_at, Some image_at when mount_at < image_at -> ()
   | _ -> Alcotest.fail "mount_args must precede the image");
  (match List.rev a with
   | "/dev/null" :: "-f" :: image :: _ ->
     Alcotest.(check string) "detached hold arguments follow the image"
       "masc-keeper-sandbox:local" image
   | rest ->
     Alcotest.failf
       "turn_start_argv must end with <image> -f /dev/null, got: %s"
       (String.concat " " (List.rev rest)));
  Alcotest.(check bool) "hold executable overrides the image entrypoint" true
    (adjacent ~flag:"--entrypoint" ~value:"tail" a);
  List.iter
    (fun needle ->
       if not (contains needle a)
       then Alcotest.failf "turn_start_argv is missing %s" needle)
    [ "-d"; "--rm"; "--read-only"; "--tmpfs"; "--label" ];
  if not (adjacent ~flag:"--cpus" ~value:"4" a)
  then Alcotest.fail "the CPU count must reach --cpus on every boot";
  let sized =
    apple_boot_argv
    @@ M.turn_start_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-turn-probe"
      ~label_args:[]
      ~uid:501
      ~gid:20
      ~guest_size:(guest_size ~memory:"8g" ~cpus:8)
      ~network_args:[]
      ~mount_args:[]
      ~image:"masc-keeper-sandbox:local"
      ~constraints:Backend.all_guest_constraints
  in
  if not (adjacent ~flag:"--cpus" ~value:"8" sized)
  then Alcotest.fail "the CPU count must reach --cpus <count>";
  if not (adjacent ~flag:"--memory" ~value:"8192m" sized)
  then Alcotest.fail "memory must reach --memory in MiB"

let test_inspect_state_parser () =
  let running =
    {|[{"configuration":{"id":"x"},"status":{"state":"running","startedDate":"now"}}]|}
  in
  let stopped =
    {|[{"configuration":{"id":"x"},"status":{"state":"stopped"}}]|}
  in
  (match M.running_of_inspect_json_for Backend.Apple_container running with
   | Ok true -> ()
   | Ok false | Error _ -> Alcotest.fail "running JSON must parse as running");
  (match M.running_of_inspect_json_for Backend.Apple_container stopped with
   | Ok false -> ()
   | Ok true | Error _ -> Alcotest.fail "stopped JSON must parse as not running");
  List.iter (fun raw ->
    match M.running_of_inspect_json_for Backend.Apple_container raw with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "ambiguous inspect must not become a guest state")
    [ "not json"; "[]"
    ; {|[{"status":{"state":"starting"}}]|}
    ; {|[{"status":{"state":"paused"}}]|}
    ; {|[{"status":{"state":false}}]|}
    ; {|[{"status":{}}]|}
    ; {|[{"configuration":{},"configuration":{},"status":{"state":"stopped"}}]|}
    ; {|[{"status":{"state":"running","state":"stopped"}}]|}
    ; {|[{"status":{"state":"stopped"},"status":{"state":"running"}}]|}
    ; {|[{"status":{"state":"stopped"}},{"status":{"state":"running"}}]|}
    ]
;;

(* Live smoke: starts a real guest through the turn runtime and runs one
   command in it. Opt-in via MASC_MICROVM_LIVE=1 — it needs Apple's
   [container] CLI, the sandbox image in container's store, and ~5s for
   the VM boot, none of which a CI runner has. *)
(* The guest runs commands through a statically linked Linux shim mounted
   from the base path. It is a build artifact, not something a test can
   produce, so the path is named rather than guessed: guessing would tie this
   to one developer's home. *)
let install_shim ~base =
  match Sys.getenv_opt "MASC_MICROVM_SHIM" with
  | None ->
    Alcotest.fail
      "live microvm tests need MASC_MICROVM_SHIM pointing at a built \
       masc-exec-shim (scripts/remote-ssh/build-shim.sh --arch arm64)"
  | Some source ->
    let dir = Filename.concat (Filename.concat base ".masc") "microvm" in
    let shim_dir = Filename.concat dir "shim" in
    List.iter
      (fun d -> if not (Sys.file_exists d) then Unix.mkdir d 0o755)
      [ Filename.concat base ".masc"; dir; shim_dir ];
    let target = Filename.concat shim_dir "masc-exec-shim" in
    let ic = open_in_bin source in
    let body = really_input_string ic (in_channel_length ic) in
    close_in ic;
    let oc = open_out_bin target in
    output_string oc body;
    close_out oc;
    Unix.chmod target 0o755;
    let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
    (match Masc.Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base
        ~images:(shipped_images ()) with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error))
;;

let test_live_turn_runtime_cat () =
  match Sys.getenv_opt "MASC_MICROVM_LIVE" with
  | None | Some "" -> ()
  | Some _ ->
    with_eio_fs @@ fun () ->
    let base = temp_dir "microvm_live_" in
    install_shim ~base;
    let config = Masc.Workspace.default_config base in
    let meta = microvm_meta ~name:"vm-live" in
    let host_root = Masc.Keeper_sandbox.host_root_abs_of_meta ~config meta in
    let rec mkdir_p dir =
      if not (Sys.file_exists dir)
      then (
        mkdir_p (Filename.dirname dir);
        Unix.mkdir dir 0o755)
    in
    mkdir_p host_root;
    let prepare_identity runtime =
      match
        Masc.Keeper_turn_sandbox_runtime.prepare_github_identity_secret_files
          ~timeout_sec:60.0
          runtime
      with
      | Ok (path :: _) -> path
      | Ok [] -> Alcotest.fail "guest identity preparation returned no snapshot path"
      | Error error ->
        Alcotest.failf
          "guest GitHub identity preparation failed: %s"
          (Masc.Keeper_turn_sandbox_runtime.github_identity_preparation_error_message error)
    in
    (* A turn's runtime comes from its factory, as in dispatch; the binding
       is what the Execute target is built from. *)
    let turn () =
      let factory = Masc.Keeper_sandbox_factory.create ~config ~meta () in
      match Masc.Keeper_sandbox_factory.resolve factory ~cwd:host_root with
      | Runtime binding -> factory, binding
      | No_factory | Remote_ssh_profile ->
        Alcotest.fail "a microvm meta must resolve to a guest runtime"
    in
    (* The guest's tree is its work volume, so the probe is written there by
       the guest itself and read back over the same lane: the host bundle
       holds nothing the guest sees. *)
    let cat (binding : Masc.Keeper_sandbox_factory.runtime_binding) =
      let target =
        match
          Masc.Keeper_sandbox_shell_ir_target.guest_target
            ~binding ~meta ~cwd:host_root ~timeout_sec:60.0
            ~base_path:config.Masc.Workspace.base_path ()
        with
        | Ok { target; _ } -> target
        | Error error -> Alcotest.failf "guest target: %s" error.message
      in
      let runner =
        match target with
        | Masc_exec.Sandbox_target.Micro_vm { runner; _ } -> runner
        | _ -> Alcotest.fail "a microvm binding must build a Micro_vm target"
      in
      match
        Masc_exec.Sandbox_target.status_tuple
          (runner
             ~on_stdout_chunk:None
             ~on_stderr_chunk:None
             ~stdin_content:None
             ~argv:[ "sh"; "-c"; "printf hello-from-microvm > probe.txt && cat probe.txt" ]
             ~env:[||]
             ~cwd:(Some host_root))
      with
      | Unix.WEXITED 0, out, _ ->
        if not (Astring.String.is_infix ~affix:"hello-from-microvm" out)
        then Alcotest.failf "guest cat returned unexpected output: %s" out
      | st, out, err ->
        Alcotest.failf
          "guest cat failed: %s: %s %s"
          (match st with
           | Unix.WEXITED n -> Printf.sprintf "exit %d" n
           | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
           | Unix.WSTOPPED n -> Printf.sprintf "stopped %d" n)
          out
          err
    in
    let final_snapshot_dir = ref None in
    Fun.protect
      ~finally:(fun () ->
        match
          Masc.Keeper_turn_sandbox_runtime.teardown_keeper_sandbox_by_name ~config
            ~keeper_name:meta.name ~backend:meta.sandbox_profile
            ?microvm_backend:meta.microvm_backend ()
        with
        | Ok () -> ()
        | Error message -> Alcotest.failf "teardown failed: %s" message)
      (fun () ->
         (* Turn 1 pays the boot. *)
         let factory1, turn1 = turn () in
         let first_secret = prepare_identity turn1.runtime in
         let first_snapshot_dir = Filename.dirname first_secret in
         let first_snapshot_fd = Unix.openfile first_snapshot_dir [Unix.O_RDONLY] 0 in
         Fun.protect ~finally:(fun () -> Unix.close first_snapshot_fd) @@ fun () ->
         let first_identity = Unix.fstat first_snapshot_fd in
         cat turn1;
         Masc.Keeper_sandbox_factory.cleanup factory1;
         if not (Sys.file_exists first_snapshot_dir)
         then Alcotest.fail "turn cleanup removed the running guest's identity";
         (* Turn 2 must adopt the surviving guest, not boot a second one. *)
         let factory2, turn2 = turn () in
         let second_secret = prepare_identity turn2.runtime in
         Alcotest.(check string)
           "the adopted guest keeps the same identity snapshot"
           first_secret
           second_secret;
         cat turn2;
         Masc.Keeper_sandbox_factory.cleanup factory2;
         let adopted_identity = Unix.lstat first_snapshot_dir in
         Alcotest.(check bool) "adoption retains the same immutable directory inode" true
           (adopted_identity.Unix.st_dev = first_identity.Unix.st_dev
            && adopted_identity.Unix.st_ino = first_identity.Unix.st_ino);
         (* A central login change replaces both the guest and its immutable
            snapshot. The next turn must not keep using the old token or try
            Docker's rm command against an Apple container guest. *)
         mkdir_p (Masc.Workspace.keepers_runtime_dir config);
         let identity_dir =
           match
             Masc.Keeper_github_identity.ensure_config_dir
               ~config
               ~keeper_name:meta.name
           with
           | Ok path -> path
           | Error message -> Alcotest.failf "cannot prepare test identity: %s" message
         in
         let hosts_path = Filename.concat identity_dir "hosts.yml" in
         let oc = open_out hosts_path in
         output_string oc "github.com:\n  oauth_token: fake-test-token\n";
         close_out oc;
         Unix.chmod hosts_path 0o600;
         let factory3, turn3 = turn () in
         let third_secret = prepare_identity turn3.runtime in
         let third_snapshot_dir = Filename.dirname third_secret in
         final_snapshot_dir := Some third_snapshot_dir;
         Alcotest.(check string) "refresh retains the deterministic guest mount source"
           first_snapshot_dir third_snapshot_dir;
         let refreshed_identity = Unix.lstat third_snapshot_dir in
         Alcotest.(check bool) "refresh replaces the old directory, held open to prevent inode reuse"
           false (refreshed_identity.Unix.st_dev = first_identity.Unix.st_dev
                  && refreshed_identity.Unix.st_ino = first_identity.Unix.st_ino);
         Alcotest.(check string) "new guest snapshot carries the changed central login"
           (Fs_compat.load_file hosts_path) (Fs_compat.load_file third_secret);
         cat turn3;
         Masc.Keeper_sandbox_factory.cleanup factory3);
    Option.iter
      (fun snapshot_dir ->
         if Sys.file_exists snapshot_dir
         then Alcotest.fail "guest teardown left its identity snapshot on disk")
      !final_snapshot_dir;
    (* After teardown the stable name must be gone. *)
    (match
       Masc.Keeper_turn_sandbox_runtime.teardown_keeper_sandbox_by_name ~config
         ~keeper_name:meta.name ~backend:meta.sandbox_profile
         ?microvm_backend:meta.microvm_backend ()
     with
     | Ok () -> ()
     | Error message ->
       Alcotest.failf "teardown of an absent guest must be Ok: %s" message)

(* A workspace whose config root exists, as the Docker lane mounts it. *)

let with_config_base f =
  let root =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-microvm-env-%d" (Unix.getpid ()))
  in
  let masc = Filename.concat root ".masc" in
  let config = Filename.concat masc "config" in
  List.iter
    (fun dir -> try Sys.mkdir dir 0o700 with Sys_error _ -> ())
    [ root; masc; config ];
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun dir -> try Sys.rmdir dir with Sys_error _ -> ())
        [ config; masc; root ])
    (fun () -> f root)

(* task-847: a sandbox has no terminal, so a git that wants to prompt fails
   immediately instead of hanging the call. The credential wiring itself is
   the identity snapshot's knowledge, not this env's — pinned in the
   keeper_github_identity suite. *)
let test_docker_lane_disables_git_terminal_prompts () =
  with_config_base (fun base_path ->
    let docker_env =
      Masc.Keeper_sandbox_runtime.docker_sandbox_env_args
        ~base_path
    in
    if not (List.mem "GIT_TERMINAL_PROMPT=0" docker_env)
    then Alcotest.fail "docker env is missing GIT_TERMINAL_PROMPT=0";
    List.iter
      (fun stale ->
        if List.exists (fun arg -> arg = stale) docker_env
        then Alcotest.failf "credential wiring leaked back into the env: %S" stale)
      [ "GIT_CONFIG_COUNT=1"
      ; "GIT_CONFIG_KEY_0=credential.https://github.com.helper"
      ])


(* Process-bound Nerdctl sweep remains PID-based. Apple selection belongs
   to the complete inventory plus current declaration roster below. *)

let sweep_base_path = "/workspace-a"

let entry ?(base_path = sweep_base_path) ?(kind = "keeper-vm") ?owner_pid
    ?(keeper = "probe") id =
  let labels =
    [ "masc.mcp.component", `String Runtime.sandbox_component_label_value
    ; "masc.mcp.base_path_hash", `String (Runtime.base_path_hash base_path)
    ; "masc.mcp.kind", `String kind
    ; "masc.mcp.keeper", `String keeper
    ]
    @ (match owner_pid with Some p -> [ "masc.mcp.owner_pid", `String p ] | None -> [])
  in
  `Assoc [ "configuration", `Assoc [ "id", `String id; "labels", `Assoc labels ] ]

let dead_pid = 999999
let live_pid = 1
let is_pid_alive pid = pid = live_pid

let nerdctl_entry ~base_path ~keeper ~id ~name =
  let labels = match entry ~base_path ~keeper ~owner_pid:(string_of_int dead_pid) name with
    | `Assoc [("configuration", `Assoc fields)] -> List.assoc "labels" fields
    | _ -> Alcotest.fail "fixture entry has no labels" in
  Yojson.Safe.to_string (`Assoc
    ["id", `String id; "name", `String name; "image", `String "fixture:image";
     "status", `String "Up"; "created_at", `String "fixture";
     "runtime", `String Backend.kata_containerd_shim; "labels", labels])
;;

(* The process-bound collector asks only Nerdctl. Missing CLI and unreadable
   inventory remove nothing; Apple uses declaration-aware complete inventory. *)
let test_sweep_skips_listing_when_cli_is_unavailable () =
  let spawn_count = ref 0 in
  let run_argv ~timeout_sec:_ argv =
    incr spawn_count;
    Unix.WEXITED 0, (match argv with "nerdctl" :: _ -> "" | _ -> "[]")
  in
  let asked = ref [] in
  let unavailable =
    M.sweep_abandoned_guests
      ~base_path:sweep_base_path
      ~command_available:(fun command ->
        asked := command :: !asked;
        false)
      ~timeout_sec:1.0
      ~is_pid_alive
      ~run_argv
  in
  Alcotest.(check (list string))
    "only the process-bound runtime is asked for its executable"
    [Backend.cli_name Backend.Nerdctl_kata]
    (List.rev !asked);
  Alcotest.(check int) "unavailable row count" 0 (List.length unavailable);
  Alcotest.(check int) "unavailable spawn count" 0 !spawn_count;
  let available =
    M.sweep_abandoned_guests
      ~base_path:sweep_base_path
      ~command_available:(fun _ -> true)
      ~timeout_sec:1.0
      ~is_pid_alive
      ~run_argv
  in
  (* Only Kata retains the process-bound collector. *)
  Alcotest.(check int) "available listing count" 1 !spawn_count;
  Alcotest.(check (list string)) "available backend inventory rows"
    [ "nerdctl_kata" ]
    (List.map (fun (backend, _) -> Backend.to_string backend) available);
  List.iter (fun (_, outcome) ->
    Alcotest.(check (list string)) "available removed" [] outcome.M.removed;
    Alcotest.(check int) "available failures" 0 (List.length outcome.M.failed)) available


let test_startup_sweep_serializes_inventory_with_boot () =
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let bin_dir = temp_dir "microvm-sweep-cli-" in
  let cli = Filename.concat bin_dir "container" in
  let oc = open_out cli in
  output_string oc
    "#!/bin/sh\ncase \"$1\" in\nstop|delete) exit 0;;\ninspect) exit 1;;\nlist) printf '[]\\n';;\nimage) exit 2;;\n*) exit 99;;\nesac\n";
  close_out oc;
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin_dir ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Process_eio.reset_spawn_guard_for_testing ();
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      remove_snapshot_fixture bin_dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let config = Masc.Workspace.default_config bin_dir in
  let meta = microvm_meta ~name:"sweep-race" in
  let runtime = Turn.For_testing.create_minimal ~config ~meta
      ~state:Turn.Not_started in
  let name = Turn.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:meta.name ~network_mode:Profile.Network_none in
  let listing_started, listing_started_r = Eio.Promise.create () in
  let release_listing, release_listing_r = Eio.Promise.create () in
  let delete_started, delete_started_r = Eio.Promise.create () in
  let release_delete, release_delete_r = Eio.Promise.create () in
  let boot_attempted, boot_attempted_r = Eio.Promise.create () in
  let boot_finished, boot_finished_r = Eio.Promise.create () in
  let guest_removed = ref false in
  let boot_command_ran = ref false in
  Process_eio.set_spawn_guard
    { run = (fun run ->
        boot_command_ran := true;
        Alcotest.(check bool) "boot cannot touch the guest before sweep removal"
          true !guest_removed;
        run ()) };
  let deleted_id = String.make 64 'a' in
  let run_argv ~timeout_sec:_ argv =
    match argv with
    | "nerdctl" :: "ps" :: _ ->
      Eio.Promise.resolve listing_started_r ();
      Eio.Promise.await release_listing;
      Unix.WEXITED 0,
      nerdctl_entry ~base_path:bin_dir ~keeper:meta.name ~id:deleted_id ~name
    | [ "nerdctl"; "rm"; "--force"; target ] ->
      Alcotest.(check string) "delete the full id from the inventory" deleted_id target;
      Eio.Promise.resolve delete_started_r ();
      Eio.Promise.await release_delete;
      guest_removed := true;
      Unix.WEXITED 0, ""
    | argv -> Alcotest.failf "unexpected sweep command: %s" (String.concat " " argv)
  in
  Server_runtime_startup_maintenance.start_maintenance ~sw
    ~task:Server_runtime_startup_maintenance.Microvm_guest_sweep ~run:(fun () ->
      ignore (Turn.sweep_abandoned_microvm_guests
        ~base_path:bin_dir
        ~command_available:(String.equal "nerdctl")
        ~timeout_sec:1.0 ~is_pid_alive ~run_argv));
  Eio.Promise.await listing_started;
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve boot_attempted_r ();
    (match Turn.microvm_remote_endpoint runtime with
     | Error _ -> () (* Fake CLI refuses the image after the lifecycle calls. *)
     | Ok _ -> Alcotest.fail "fake CLI should refuse the image");
    Eio.Promise.resolve boot_finished_r ());
  Eio.Promise.await boot_attempted;
  (* Yield to the boot fiber before observing the absence of its command.
     The parent fiber is unrelated lane work and continues at both holds. *)
  Eio.Fiber.yield ();
  Alcotest.(check bool) "boot waits while listing is held" false !boot_command_ran;
  Eio.Promise.resolve release_listing_r ();
  Eio.Promise.await delete_started;
  Eio.Fiber.yield ();
  Alcotest.(check bool) "boot waits until deletion finishes" false !boot_command_ran;
  Eio.Promise.resolve release_delete_r ();
  Eio.Promise.await boot_finished;
  Alcotest.(check bool) "boot proceeds after deletion" true !boot_command_ran
;;

(* The config root a server of [base] reads, empty. *)
let create_workspace_config_root base =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:base in
  Unix.mkdir (Filename.dirname config_root) 0o700;
  Unix.mkdir config_root 0o700
;;

let test_runtime_sweep_preserves_declared_guest () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let base = temp_dir "microvm-declared-sweep-" in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    remove_snapshot_fixture base)
  @@ fun () ->
  create_workspace_config_root base;
  let roster = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  Unix.mkdir roster 0o700;
  Out_channel.with_open_bin (Filename.concat roster "alias.toml") (fun out ->
    output_string out "[keeper]\nname = \"declared\"\nsandbox_profile = \"microvm\"\nsandbox_image = \"base\"\nmicrovm_backend = \"apple_container\"\nnetwork_mode = \"none\"\n");
  with_fake_apple_inventory ~base @@ fun ~listing ~calls ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let name = Masc.Keeper_sandbox_container_name.make
      (Masc.Keeper_sandbox_container_name.Micro_vm_persistent
         {base_path=base; keeper_name="declared"; network_mode=Profile.Network_none})
    |> Masc.Keeper_sandbox_container_name.to_string in
  Out_channel.with_open_bin listing (fun out -> output_string out
    (Yojson.Safe.to_string (`List [entry ~base_path:base ~keeper:"declared"
      ~owner_pid:(string_of_int dead_pid) name])));
  let outcomes = Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_microvm_guests
      ~base_path:base ~command_available:(String.equal "container") ~timeout_sec:5.
      ~is_pid_alive ~run_argv:(fun ~timeout_sec:_ _ ->
        Alcotest.fail "Apple sweep must use the canonical complete-output transport") in
  let commands = Fs_compat.load_file calls |> String.split_on_char '\n'
      |> List.filter (fun line -> line <> "") in
  Alcotest.(check bool) "complete actual inventory was requested" true (commands <> []);
  Alcotest.(check bool) "declared guest needs no deletion or boot" true
    (List.for_all (String.equal "list --all --format json") commands);
  Alcotest.(check int) "one Apple inventory outcome" 1 (List.length outcomes);
  List.iter (fun (_, (outcome : M.sweep_outcome)) ->
    Alcotest.(check (list string)) "declared guest survives its dead owner" [] outcome.removed;
    Alcotest.(check int) "no sweep failure" 0 (List.length outcome.failed)) outcomes
;;

let test_runtime_sweep_rechecks_guest_owner () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let base = temp_dir "microvm-owner-sweep-" in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    remove_snapshot_fixture base)
  @@ fun () ->
  create_workspace_config_root base;
  Unix.mkdir (Config_dir_resolver.keepers_dir_for_base_path ~base_path:base) 0o700;
  with_fake_apple_inventory ~base @@ fun ~listing ~calls ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let keeper = "removed-keeper" in
  let name = Masc.Keeper_sandbox_container_name.make
      (Masc.Keeper_sandbox_container_name.Micro_vm_persistent
         {base_path=base; keeper_name=keeper; network_mode=Profile.Network_none})
    |> Masc.Keeper_sandbox_container_name.to_string in
  Out_channel.with_open_bin listing (fun out -> output_string out
    (Yojson.Safe.to_string (`List [entry ~base_path:base ~keeper name])));
  let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path:base ~keeper_name:keeper
      ~container_kind:M.keeper_vm_container_kind ~network_label:"none"
    @ [M.microvm_backend_label_key, Backend.to_string Backend.Apple_container] in
  let key = Masc.Keeper_sandbox_runtime_setup.sandbox_base_path_hash_label_key in
  let labels = (key, "foreign-workspace") :: List.remove_assoc key labels in
  Out_channel.with_open_bin (Filename.concat base "guest-inspect.json") (fun out ->
    output_string out (Yojson.Safe.to_string (fake_apple_guest_inspect ~container_name:name ~labels)));
  let outcomes = Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_microvm_guests
      ~base_path:base ~command_available:(String.equal "container") ~timeout_sec:5.
      ~is_pid_alive ~run_argv:(fun ~timeout_sec:_ _ ->
        Alcotest.fail "Apple sweep must use the canonical complete-output transport") in
  let commands = Fs_compat.load_file calls |> String.split_on_char '\n'
      |> List.filter (fun line -> line <> "") in
  Alcotest.(check bool) "the candidate is inspected again" true
    (List.mem ("inspect " ^ name) commands);
  Alcotest.(check bool) "the foreign guest is never deleted" true
    (List.for_all (fun command -> not (String.starts_with ~prefix:"delete " command)) commands);
  List.iter (fun (_, (outcome : M.sweep_outcome)) ->
    Alcotest.(check (list string)) "no guest is removed" [] outcome.removed;
    Alcotest.(check int) "the ownership failure is reported" 1 (List.length outcome.failed)) outcomes
;;

let test_runtime_sweep_rechecks_roster_after_inspect () =
  List.iter (fun remove_roster ->
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let base = temp_dir "microvm-roster-sweep-" in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    remove_snapshot_fixture base)
  @@ fun () ->
  create_workspace_config_root base;
  let roster = Config_dir_resolver.keepers_dir_for_base_path ~base_path:base in
  Unix.mkdir roster 0o700;
  let declaration_source = Filename.concat base "new-declaration" in
  Out_channel.with_open_bin declaration_source (fun out ->
    output_string out "[keeper]\nname = \"removed-keeper\"\nsandbox_profile = \"microvm\"\nsandbox_image = \"base\"\nmicrovm_backend = \"apple_container\"\nnetwork_mode = \"none\"\n");
  let destination = Filename.concat roster "new.toml" in
  let on_inspect = if remove_roster then Printf.sprintf "/bin/rmdir %s" (Filename.quote roster)
    else Printf.sprintf "/bin/cp %s %s"
      (Filename.quote declaration_source) (Filename.quote destination) in
  with_fake_apple_inventory ~on_inspect ~base @@ fun ~listing ~calls ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let keeper = "removed-keeper" in
  let name = Masc.Keeper_sandbox_container_name.make
      (Masc.Keeper_sandbox_container_name.Micro_vm_persistent
         {base_path=base; keeper_name=keeper; network_mode=Profile.Network_none})
    |> Masc.Keeper_sandbox_container_name.to_string in
  Out_channel.with_open_bin listing (fun out -> output_string out
    (Yojson.Safe.to_string (`List [entry ~base_path:base ~keeper name])));
  let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path:base ~keeper_name:keeper
      ~container_kind:M.keeper_vm_container_kind ~network_label:"none"
    @ [M.microvm_backend_label_key, Backend.to_string Backend.Apple_container] in
  Out_channel.with_open_bin (Filename.concat base "guest-inspect.json") (fun out ->
    output_string out (Yojson.Safe.to_string (fake_apple_guest_inspect ~container_name:name ~labels)));
  let outcomes = Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_microvm_guests
      ~base_path:base ~command_available:(String.equal "container") ~timeout_sec:5.
      ~is_pid_alive ~run_argv:(fun ~timeout_sec:_ _ ->
        Alcotest.fail "Apple sweep must use the canonical complete-output transport") in
  let commands = Fs_compat.load_file calls |> String.split_on_char '\n'
      |> List.filter (fun line -> line <> "") in
  Alcotest.(check bool) "inspect changed or removed the roster" true
    (if remove_roster then not (Sys.file_exists roster) else Sys.file_exists destination);
  Alcotest.(check bool) "candidate was inspected" true (List.mem ("inspect " ^ name) commands);
  Alcotest.(check bool) "changed roster prevents delete" true
    (List.for_all (fun command -> not (String.starts_with ~prefix:"delete " command)) commands);
  match outcomes with
  | [_, (outcome : M.sweep_outcome)] ->
    Alcotest.(check (list string)) "no guest was removed" [] outcome.removed;
    Alcotest.(check (list (pair string string))) "roster change is reported"
      [name, (if remove_roster then "keeper declaration filesystem unavailable"
        else "keeper declaration roster changed during observation")] outcome.failed
  | _ -> Alcotest.fail "expected one Apple sweep outcome") [false; true]
;;

let test_sweep_exception_does_not_poison_lifecycle raise_error =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () -> Eio_context.restore_state context) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let sweep run_argv =
    Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_microvm_guests
      ~base_path:sweep_base_path
      ~command_available:(String.equal "nerdctl")
      ~timeout_sec:1.0 ~is_pid_alive ~run_argv
  in
  let original = ref None in
  let run_argv ~timeout_sec:_ _ =
    try raise_error (); Alcotest.fail "expected an exception" with
    | (Exit | Eio.Cancel.Cancelled _) as exn ->
      let backtrace = Printexc.get_raw_backtrace () in
      original := Some exn;
      Printexc.raise_with_backtrace exn backtrace
  in
  let caught =
    try
      (* The sweep must propagate this exact exception after releasing the lock. *)
      ignore (sweep run_argv);
      Alcotest.fail "CLI exception must remain visible"
    with
    | (Exit | Eio.Cancel.Cancelled _) as caught -> caught
  in
  Alcotest.(check bool) "the original exception reaches the caller" true
    (Option.exists (fun expected -> caught == expected) !original);
  let outcomes = sweep (fun ~timeout_sec:_ _ -> Unix.WEXITED 0, "") in
  Alcotest.(check int) "the lifecycle lock is reusable after a CLI failure"
    1 (List.length outcomes)
;;

let test_startup_maintenance_is_owned_by_its_switch () =
  List.iter (fun task ->
    Eio_main.run @@ fun _ ->
    let started, started_r = Eio.Promise.create () in
    let cancelled = ref false in
    (try
       Eio.Switch.run @@ fun sw ->
       Server_runtime_startup_maintenance.start_maintenance ~sw ~task
         ~run:(fun () ->
           Eio.Promise.resolve started_r ();
           try Eio.Fiber.await_cancel () with
           | Eio.Cancel.Cancelled _ as exn -> cancelled := true; raise exn);
       Eio.Promise.await started;
       Eio.Switch.fail sw Exit
     with Exit -> ());
    Alcotest.(check bool) "shutdown cancels owned maintenance" true !cancelled)
    [ Server_runtime_startup_maintenance.Jsonl_retention;
      Server_runtime_startup_maintenance.Microvm_guest_sweep ]
;;

let live_entry ~base_path ~keeper_name ~id =
  let label key value = key, `String value in
  let labels =
    [ label Runtime.sandbox_component_label_key Runtime.sandbox_component_label_value
    ; label Runtime.sandbox_base_path_hash_label_key (Runtime.base_path_hash base_path)
    ; label Runtime.sandbox_keeper_label_key (Runtime.sanitize_label_value keeper_name)
    ; label Runtime.sandbox_kind_label_key
        (Masc.Keeper_sandbox_runtime_classify.container_kind_to_string
           M.keeper_vm_container_kind)
    ; label Runtime.sandbox_network_label_key "inherit"
    ; label Runtime.sandbox_owner_pid_label_key "42"
    ; label Runtime.sandbox_started_at_label_key "123.5"
    ]
  in
  `Assoc
    [ ( "configuration"
      , `Assoc
          [ "id", `String id
          ; "creationDate", `String "2026-09-01T08:13:09Z"
          ; "image", `Assoc [ "reference", `String "masc-keeper-sandbox:local" ]
          ; "labels", `Assoc labels
          ; ( "resources"
            , `Assoc [ "cpus", `Int 4; "memoryInBytes", `Int 2_147_483_648 ] )
          ] )
    ; ( "status"
      , `Assoc
          [ "state", `String "running"
          ; ( "networks"
            , `List
                [ `Assoc
                    [ "hostname", `String id
                    ; "ipv4Address", `String "192.168.64.64/24"
                    ; "ipv4Gateway", `String "192.168.64.1"
                    ; "ipv6Address", `String "fd00::64/64"
                    ]
                ] )
          ] )
    ]

let test_live_container_listing_is_scoped_to_the_keeper () =
  let base_path = "/workspace" in
  let keeper_name = "lane-smith" in
  let visible = live_entry ~base_path ~keeper_name ~id:"lane-vm" in
  let other = live_entry ~base_path ~keeper_name:"edgar.a.poe" ~id:"edgar-vm" in
  match M.live_containers_of_json ~base_path ~keeper_name (`List [ visible; other ]) with
  | Error detail -> Alcotest.fail detail
  | Ok [ container ] ->
    Alcotest.(check string) "Apple Container id" "lane-vm" container.id;
    Alcotest.(check string) "Apple Container image" "masc-keeper-sandbox:local" container.image;
    Alcotest.(check (option bool)) "Apple Container running" (Some true) container.running;
    Alcotest.(check string) "keeper-lifetime kind" "keeper-vm"
      (Option.fold ~none:"" ~some:Masc.Keeper_sandbox_runtime_classify.container_kind_to_string
         container.container_kind);
    Alcotest.(check (option int)) "actual CPU" (Some 4) container.cpus;
    Alcotest.(check (option int)) "actual memory"
      (Some 2_147_483_648) container.memory_bytes;
    Alcotest.(check (option string)) "actual IPv4"
      (Some "192.168.64.64/24") container.ipv4_address;
    Alcotest.(check (option string)) "actual gateway"
      (Some "192.168.64.1") container.gateway
  | Ok containers ->
    Alcotest.failf "expected exactly one scoped Apple Container VM, got %d" (List.length containers)


(* Build output on a block device instead of the virtiofs share.

   Measured on macOS 26.6.1 / M3 Max, container CLI 1.3.1, writing 20,000
   files and counting host descriptors on the VM process: ext4 volume
   26 -> 26, virtiofs bind mount 26 -> 20,027, [_build] symlinked onto the
   volume 59 -> 61. Three kernel panics between 2026-08-30 and 2026-09-01
   came from that middle row filling [kern.maxvnodes]. *)

let ok_exn = function
  | Ok v -> v
  | Error e -> Alcotest.failf "expected Ok, got Error %S" e
;;

let error_exn = function
  | Ok v -> Alcotest.failf "expected Error, got Ok %S" v
  | Error e -> e
;;

(* ── The build volume
   A volume holding only derived output can be deleted and recreated with
   zero data-loss risk, which is what host disk reclaim needs and the work
   volume holding the checkout cannot offer. Apple_container only; see the
   .mli. *)

let test_build_volume_name_is_keeper_scoped () =
  Alcotest.(check string)
    "one volume per keeper"
    "masc-keeper-build-lane-smith"
    (ok_exn (M.build_volume_name ~keeper_name:"lane-smith"));
  Alcotest.(check string)
    "dots are container-safe"
    "masc-keeper-build-edgar.a.poe"
    (ok_exn (M.build_volume_name ~keeper_name:"edgar.a.poe"))
;;

let test_build_volume_name_refuses_unsafe_names () =
  (* A name reaching [container] as an argument and a state directory is
     refused rather than escaped. *)
  List.iter
    (fun name -> ignore (error_exn (M.build_volume_name ~keeper_name:name) : string))
    [ ""; "../escape"; "has space"; "semi;colon"; "slash/inside" ]
;;

let test_build_volume_mount_targets_the_guest_root () =
  Alcotest.(check bool)
    "volume is mounted at the documented guest root"
    true
    (adjacent
       ~flag:"--volume"
       ~value:("masc-keeper-build-polisher:" ^ M.build_volume_guest_root)
       (M.build_volume_mount_args ~volume_name:"masc-keeper-build-polisher"))
;;

let test_apple_volume_delete_argv_names_the_volume () =
  let argv = M.apple_volume_delete_argv ~volume_name:"masc-keeper-build-x" in
  Alcotest.(check bool) "goes through container" true (contains "container" argv);
  Alcotest.(check bool) "deletes a volume" true (adjacent ~flag:"volume" ~value:"delete" argv);
  Alcotest.(check bool) "names it" true (contains "masc-keeper-build-x" argv)
;;

(* A dissolved keeper's work and build volume removal against a scripted
   runtime: [deletes] answers each [volume delete] in order and [listing]
   answers the one [volume list] that settles absence. The calls are recorded
   so a case can check what was sent. *)
let run_volume_removal ~deletes ~listing ~keeper_name =
  let sent = ref [] in
  let deletes = ref deletes in
  let run ~timeout_sec:_ argv =
    sent := argv :: !sent;
    if adjacent ~flag:"volume" ~value:"delete" argv
    then (
      match !deletes with
      | answer :: rest ->
        deletes := rest;
        answer
      | [] -> Alcotest.fail "more volume deletes than scripted")
    else if adjacent ~flag:"volume" ~value:"list" argv
    then listing
    else Alcotest.failf "unexpected command: %s" (String.concat " " argv)
  in
  let result =
    M.remove_apple_volumes_by_names ~run ~timeout_sec:1.0
      ~volume_names:[ "masc-keeper-work-" ^ keeper_name; "masc-keeper-build-" ^ keeper_name ]
  in
  result, List.rev !sent
;;

let deleted_volume_names sent =
  List.filter_map
    (fun argv ->
       if adjacent ~flag:"volume" ~value:"delete" argv
       then Some (List.nth argv (List.length argv - 1))
       else None)
    sent
;;

let test_dissolution_removes_both_volumes_of_the_keeper () =
  let ok = Unix.WEXITED 0, "", "" in
  let result, sent =
    run_volume_removal
      ~deletes:[ ok; ok ]
      ~listing:(Unix.WEXITED 0, {|[{"id":"masc-keeper-work-other"}]|}, "")
      ~keeper_name:"retired"
  in
  Alcotest.(check (result unit string)) "both gone is a removal" (Ok ()) result;
  Alcotest.(check (list string))
    "exactly this keeper's work and build volumes are deleted"
    [ "masc-keeper-work-retired"; "masc-keeper-build-retired" ]
    (deleted_volume_names sent)
;;

let test_a_failed_work_delete_still_deletes_the_build_volume () =
  let result, sent =
    run_volume_removal
      ~deletes:[ (Unix.WEXITED 1, "", "volume not found"); (Unix.WEXITED 0, "", "") ]
      ~listing:(Unix.WEXITED 0, "[]", "")
      ~keeper_name:"retired"
  in
  Alcotest.(check (result unit string))
    "an already-absent volume is a removal" (Ok ()) result;
  Alcotest.(check (list string))
    "the build volume delete is still sent"
    [ "masc-keeper-work-retired"; "masc-keeper-build-retired" ]
    (deleted_volume_names sent)
;;

let test_a_volume_still_listed_is_an_error () =
  let result, _ =
    run_volume_removal
      ~deletes:[ (Unix.WEXITED 1, "", "volume in use"); (Unix.WEXITED 0, "", "") ]
      ~listing:(Unix.WEXITED 0, {|[{"id":"masc-keeper-work-retired"}]|}, "")
      ~keeper_name:"retired"
  in
  match result with
  | Ok () -> Alcotest.fail "a volume still listed was reported removed"
  | Error detail ->
    Alcotest.(check bool)
      "the error names the volume left behind"
      true
      (Astring.String.is_infix ~affix:"masc-keeper-work-retired" detail)
;;

let test_an_unreadable_volume_listing_is_an_error () =
  let ok = Unix.WEXITED 0, "", "" in
  let result, _ =
    run_volume_removal
      ~deletes:[ ok; ok ]
      ~listing:(Unix.WEXITED 1, "", "container system is not running")
      ~keeper_name:"retired"
  in
  Alcotest.(check bool)
    "absence that cannot be read is not a removal"
    true
    (Result.is_error result)
;;

let test_msb_volume_creation_requires_an_identified_inventory () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "msb-volume-inventory-" in
  let cli = Filename.concat dir "msb" in
  let log = Filename.concat dir "calls" in
  let previous_path = Sys.getenv_opt "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ Option.value previous_path ~default:"");
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state context;
      (match previous_path with
       | Some path -> Unix.putenv "PATH" path
       | None -> Unix.unsetenv "PATH");
      List.iter (fun path -> if Sys.file_exists path then Unix.unlink path) [ cli; log ];
      Unix.rmdir dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let check bytes expected expected_calls =
    Out_channel.with_open_bin log (fun _ -> ());
    Out_channel.with_open_bin cli (fun out ->
      Printf.fprintf out
        "#!/bin/sh\nprintf '%%s\\n' \"$*\" >> %s\n\
         case \"$*\" in\n\
         'volume list --format json') printf '%%s\\n' %s;;\n\
         'volume create --kind dir target') exit 0;;\n\
         *) exit 99;;\n\
         esac\n"
        (Filename.quote log) (Filename.quote bytes));
    Unix.chmod cli 0o755;
    let result =
      M.ensure_work_volume_for Backend.Microsandbox
        ~volume_name:"target" ~size:"128g" ~timeout_sec:5.0
    in
    (match expected, result with
     | `Created, Ok `Created | `Present, Ok `Already_present | `Refused, Error _ -> ()
     | (`Created | `Present | `Refused), (Ok _ | Error _) ->
       Alcotest.failf "unexpected msb provisioning outcome for %s" bytes);
    Alcotest.(check (list string)) "only confirmed absence permits create"
      expected_calls (In_channel.with_open_bin log In_channel.input_lines)
  in
  let listing = [ "volume list --format json" ] in
  check "[]" `Created (listing @ [ "volume create --kind dir target" ]);
  check {|[{"name":"target","kind":"dir"}]|} `Present listing;
  List.iter (fun bytes -> check bytes `Refused listing)
    [ {|[{}]|}; {|[{"id":"target"}]|}; {|[{"name":42}]|}
    ; {|[null]|}; {|["target"]|}; {|[{"name":""}]|}; {|[{"name":"  \t"}]|}
    ; {|[{"name":"other"},{}]|}
    ; {|[{"name":"other","name":"target"}]|}
    ; {|[{"name":"target","name":"target"}]|}
    ]
;;

let test_a_malformed_volume_listing_does_not_prove_removal () =
  let ok = Unix.WEXITED 0, "", "" in
  let result, sent =
    run_volume_removal
      ~deletes:[ ok; ok ]
      ~listing:(Unix.WEXITED 0, {|[{"configuration":{}}]|}, "")
      ~keeper_name:"retired"
  in
  Alcotest.(check bool)
    "an unidentified row cannot establish absence" true (Result.is_error result);
  Alcotest.(check (list string)) "both deletes were attempted before verification"
    [ "masc-keeper-work-retired"; "masc-keeper-build-retired" ]
    (deleted_volume_names sent)
;;

(* ── The work volume claims marker ────────────────────────────────────
   A claim is a workspace base path; the marker is a JSON array of them,
   written by the root helper scripts. Three layers are tested separately:
   the strict decode of marker content and of the release helper's outcome
   protocol (pure), the exact production scripts against a plain file
   through the host's /bin/sh, and the release decision against a scripted
   runtime. *)

let test_volume_claims_decode_is_strict () =
  Alcotest.(check bool) "no marker is absence" true
    (match M.volume_claims_of_output "" with
     | M.Marker_absent -> true
     | _ -> false);
  Alcotest.(check bool) "an array of claimants is read" true
    (match M.volume_claims_of_output {|["/ws/a","/ws/b"]|} with
     | M.Claims_read [ "/ws/a"; "/ws/b" ] -> true
     | _ -> false);
  let invalid input =
    match M.volume_claims_of_output input with
    | M.Claims_invalid _ -> true
    | M.Marker_absent | M.Claims_read _ -> false
  in
  Alcotest.(check bool) "a non-array is invalid" true (invalid {|{"claims":[]}|});
  Alcotest.(check bool) "a non-string element is invalid" true (invalid {|[42]|});
  Alcotest.(check bool) "an empty claimant is invalid" true (invalid {|[""]|});
  Alcotest.(check bool) "a claimant with a quote is invalid" true (invalid {|["/ws/has\"quote"]|});
  Alcotest.(check bool) "unparseable JSON is invalid" true (invalid "not json")
;;

let test_volume_claim_helper_report_decode_is_strict () =
  let report output = M.volume_claim_helper_report_of_output output in
  Alcotest.(check bool) "absent" true
    (match report "absent\n" with M.Claims_marker_absent -> true | _ -> false);
  Alcotest.(check bool) "not-claimed" true
    (match report "not-claimed\n" with M.Claimant_not_present -> true | _ -> false);
  Alcotest.(check bool) "released-last" true
    (match report "released-last\n" with M.Released_last_claim -> true | _ -> false);
  Alcotest.(check bool) "kept carries the remaining claimants" true
    (match report {|kept
["/ws/other"]
|} with
     | M.Kept_with_claimants [ "/ws/other" ] -> true
     | _ -> false);
  Alcotest.(check bool) "kept with an unreadable array is unrecognized" true
    (match report "kept\nnope\n" with
     | M.Report_unrecognized _ -> true
     | _ -> false);
  Alcotest.(check bool) "kept with extra output is unrecognized" true
    (match report "kept\n[\"/ws/other\"]\nextra\n" with
     | M.Report_unrecognized _ -> true
     | M.Claims_marker_absent | M.Claimant_not_present | M.Released_last_claim
     | M.Kept_with_claimants _ -> false);
  Alcotest.(check bool) "an unknown outcome word is unrecognized" true
    (match report "bogus\n" with
     | M.Report_unrecognized "bogus" -> true
     | _ -> false);
  List.iter
    (fun word ->
       Alcotest.(check bool) (word ^ " with extra output is unrecognized") true
         (match report (word ^ "\nextra\n") with
          | M.Report_unrecognized _ -> true
          | M.Claims_marker_absent | M.Claimant_not_present | M.Released_last_claim
          | M.Kept_with_claimants _ -> false))
    [ "absent"; "not-claimed"; "released-last" ];
  Alcotest.(check bool) "output without a line is unrecognized" true
    (match report "added" with
     | M.Report_unrecognized "added" -> true
     | _ -> false)
;;

(* The exact production scripts, run through the host's [/bin/sh] against a
   plain file standing in for the marker. What these cases pin is the
   on-disk format: claims are never dropped, [add] only inserts, [release]
   regenerates without ours and removes the file when ours was the last. *)
let run_claim_script ~dir ?(claimant = "/ws/fixture") ?(left = "left.json") ?path script =
  let script_path = Filename.concat dir "script.sh" in
  let stdout_path = Filename.concat dir "stdout" in
  Out_channel.with_open_bin script_path (fun out -> output_string out script);
  let path_env = Option.fold ~none:"" ~some:(fun path ->
    Printf.sprintf "PATH=%s " (Filename.quote path)) path in
  let code =
    Sys.command
      (Printf.sprintf
         "%sMASC_VOLUME_CLAIMANT=%s MASC_VOLUME_LEFT_NAME=%s MASC_VOLUME_LEFT_ENTRY=%s \
          /bin/sh %s > %s 2> %s"
         path_env
         (Filename.quote claimant)
         (Filename.quote left)
         (Filename.quote ("left " ^ claimant))
         (Filename.quote script_path)
         (Filename.quote stdout_path)
         (Filename.quote (Filename.concat dir "stderr")))
  in
  let stdout = In_channel.with_open_bin stdout_path In_channel.input_all in
  code, stdout
;;

let read_file path =
  if Sys.file_exists path then Some (In_channel.with_open_bin path In_channel.input_all) else None
;;

let test_claim_scripts_add_is_idempotent_and_only_inserts () =
  let dir = temp_dir "volume-claims-script-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let run = run_claim_script ~dir in
       let code, stdout = run (M.volume_claim_add_script_with ~marker) in
       Alcotest.(check int) "first claim records" 0 code;
       Alcotest.(check string) "helper says added" "added\n" stdout;
       Alcotest.(check string) "one-element array"
         "[\n\"/ws/fixture\"\n]\n"
         (Option.value (read_file marker) ~default:"");
       let code, stdout = run (M.volume_claim_add_script_with ~marker) in
       Alcotest.(check int) "second claim is idempotent" 0 code;
       Alcotest.(check string) "helper says present" "present\n" stdout;
       Alcotest.(check string) "content unchanged"
         "[\n\"/ws/fixture\"\n]\n"
         (Option.value (read_file marker) ~default:"");
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/other" (M.volume_claim_add_script_with ~marker)
       in
       Alcotest.(check int) "another workspace's claim appends" 0 code;
       Alcotest.(check string) "helper says added" "added\n" stdout;
       Alcotest.(check string) "both claims, none dropped"
         "[\n\"/ws/fixture\"\n,\"/ws/other\"\n]\n"
         (Option.value (read_file marker) ~default:"");
       let unicode = "/ws/한글 \194\133 $[]*%" in
       Alcotest.(check bool) "non-ASCII bytes and shell punctuation are valid" true
         (M.valid_volume_claimant unicode);
       let code, stdout =
         run_claim_script ~dir ~claimant:unicode (M.volume_claim_add_script_with ~marker)
       in
       Alcotest.(check int) "Unicode claimant is recorded" 0 code;
       Alcotest.(check string) "Unicode addition is reported" "added\n" stdout;
       let code, stdout =
         run_claim_script ~dir ~claimant:unicode (M.volume_claim_release_script_with ~marker)
       in
       Alcotest.(check int) "Unicode claimant is released" 0 code;
       Alcotest.(check string) "other claims survive Unicode release"
         "kept\n[\n\"/ws/fixture\"\n,\"/ws/other\"\n]\n" stdout;
       Alcotest.(check bool) "no temporary file is left behind" true
         (not (Sys.file_exists (marker ^ ".tmp")));
       (* A folder in its place cannot be taken away, so the helper stops there. *)
       let left = Filename.concat dir ".masc-volume-left/left.json" in
       Sys.remove left;
       Unix.mkdir left 0o700;
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/back" (M.volume_claim_add_script_with ~marker)
       in
       Alcotest.(check bool) "one that cannot forget that it left fails" true (code <> 0);
       Alcotest.(check string) "and reports no success" "" stdout;
       Alcotest.(check string) "it is named on the volume all the same"
         "[\n\"/ws/fixture\"\n,\"/ws/other\"\n,\"/ws/back\"\n]\n"
         (Option.value (read_file marker) ~default:""))
;;

let test_claim_scripts_refuse_a_marker_they_do_not_understand () =
  let dir = temp_dir "volume-claims-corrupt-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let malformed =
         [ "garbage row", "[\ngarbage\n]\n"
         ; "standalone claimant", "\"/ws/fixture\"\n"
         ; "truncated array", "[\n\"/ws/fixture\"\n"
         ; "missing comma", "[\n\"/ws/fixture\"\n\"/ws/other\"\n]\n"
         ; "extra row after array", "[\n\"/ws/fixture\"\n]\n\"/ws/other\"\n"
         ; "duplicate opening bracket", "[\n[\n\"/ws/fixture\"\n]\n"
         ; "escaped quote", "[\n\"/ws/fixture\\\"extra\"\n]\n"
         ; "control character", "[\n\"/ws/fixture\tbad\"\n]\n"
         ; "nul after array", "[\n\"/ws/fixture\"\n]\000\n" ]
       in
       List.iter
         (fun (label, original) ->
            Out_channel.with_open_bin marker (fun out -> output_string out original);
            List.iter
              (fun (operation, script) ->
                 let code, stdout = run_claim_script ~dir script in
                 Alcotest.(check bool) (label ^ ": " ^ operation ^ " refuses") true (code <> 0);
                 Alcotest.(check string) (label ^ ": no success report") "" stdout;
                 Alcotest.(check (option string)) (label ^ ": marker is unchanged")
                   (Some original) (read_file marker);
                 Alcotest.(check bool) (label ^ ": no temporary file") false
                   (Sys.file_exists (marker ^ ".tmp")))
              [ "add", M.volume_claim_add_script_with ~marker
              ; "release", M.volume_claim_release_script_with ~marker ])
         malformed)
;;

let test_claim_scripts_refuse_existing_marker_without_cmp () =
  let dir = temp_dir "volume-claims-no-cmp-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let tools = Filename.concat dir "tools" in
       Unix.mkdir tools 0o700;
       Unix.symlink "/bin/rm" (Filename.concat tools "rm");
       let original = "[\n\"/ws/fixture\"\n]\n" in
       let code, stdout =
         run_claim_script ~dir ~path:tools (M.volume_claim_add_script_with ~marker) in
       Alcotest.(check bool) "add refuses a missing marker without cmp" true (code <> 0);
       Alcotest.(check string) "no success report for a missing marker" "" stdout;
       Alcotest.(check bool) "add did not create an unmaintainable marker" false
         (Sys.file_exists marker);
       Out_channel.with_open_bin marker (fun out -> output_string out original);
       List.iter
         (fun (operation, script) ->
            let code, stdout = run_claim_script ~dir ~path:tools script in
            Alcotest.(check bool) (operation ^ " refuses without cmp") true (code <> 0);
            Alcotest.(check string) (operation ^ " gives no success report") "" stdout;
            Alcotest.(check (option string)) (operation ^ " preserves the marker")
              (Some original) (read_file marker);
            Alcotest.(check bool) (operation ^ " removes its temporary file") false
              (Sys.file_exists (marker ^ ".tmp")))
         [ "add", M.volume_claim_add_script_with ~marker
         ; "release", M.volume_claim_release_script_with ~marker ])
;;

let test_claim_scripts_release_the_last_claim_and_keep_others () =
  let dir = temp_dir "volume-claims-release-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let left = Filename.concat dir ".masc-volume-left/left.json" in
       let run = run_claim_script ~dir in
       ignore (run (M.volume_claim_add_script_with ~marker));
       ignore (run_claim_script ~dir ~claimant:"/ws/other" (M.volume_claim_add_script_with ~marker));
       let code, stdout = run (M.volume_claim_release_script_with ~marker) in
       Alcotest.(check int) "release succeeds" 0 code;
       Alcotest.(check string) "the other claim survives with the kept report"
         "kept\n[\n\"/ws/other\"\n]\n"
         stdout;
       Alcotest.(check (option string)) "and the volume says that we left"
         (Some "left /ws/fixture\n") (read_file left);
       Alcotest.(check string) "the marker no longer names us"
         "[\n\"/ws/other\"\n]\n"
         (Option.value (read_file marker) ~default:"");
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/other" (M.volume_claim_release_script_with ~marker)
       in
       Alcotest.(check int) "the last claim releases" 0 code;
       Alcotest.(check string) "released-last names the empty marker" "released-last\n" stdout;
       Alcotest.(check bool) "the marker file is gone" true (not (Sys.file_exists marker));
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/never-claimed" ~left:"never.json"
           (M.volume_claim_release_script_with ~marker)
       in
       Alcotest.(check int) "an absent marker is not an error" 0 code;
       Alcotest.(check string) "absent is reported" "absent\n" stdout;
       Alcotest.(check (option string)) "one that was not there did not leave"
         (Some "left /ws/other\n") (read_file left);
       ignore (run (M.volume_claim_add_script_with ~marker));
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/never-claimed" ~left:"never.json"
           (M.volume_claim_release_script_with ~marker)
       in
       Alcotest.(check int) "a foreign release is not an error" 0 code;
       Alcotest.(check string) "not-claimed is reported" "not-claimed\n" stdout;
       Alcotest.(check bool) "nor did one that is not named" false (Sys.file_exists left);
       Alcotest.(check string) "the marker still stands"
         "[\n\"/ws/fixture\"\n]\n"
         (Option.value (read_file marker) ~default:"");
       let code, stdout = run (M.volume_claims_read_script_with ~marker) in
       Alcotest.(check int) "read succeeds" 0 code;
       Alcotest.(check string) "read returns the exact content"
         "[\n\"/ws/fixture\"\n]\n"
         stdout)
;;

let test_a_release_that_is_asked_again () =
  let dir = temp_dir "volume-claims-again-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let left claimant = Filename.basename claimant ^ ".json" in
       let run claimant script =
         let code, stdout = run_claim_script ~dir ~claimant ~left:(left claimant) script in
         Alcotest.(check int) (claimant ^ " succeeds") 0 code;
         stdout
       in
       let release claimant = run claimant (M.volume_claim_release_script_with ~marker) in
       let twice label claimant expected =
         Alcotest.(check string) label expected (release claimant);
         Alcotest.(check string) (label ^ ", asked again") expected (release claimant)
       in
       List.iter
         (fun claimant ->
            ignore (run claimant (M.volume_claim_add_script_with ~marker) : string))
         [ "/ws/first"; "/ws/second" ];
       twice "another workspace remains" "/ws/first" "kept\n[\n\"/ws/second\"\n]\n";
       twice "nobody remains" "/ws/second" "released-last\n";
       Alcotest.(check string) "one that never claimed it did not leave" "absent\n"
         (release "/ws/never-claimed"))
;;

let test_a_release_says_first_that_it_leaves () =
  let dir = temp_dir "volume-claims-order-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       ignore (run_claim_script ~dir (M.volume_claim_add_script_with ~marker) : int * string);
       (* A file where the folder belongs, so that nothing can be written in it. *)
       Out_channel.with_open_bin (Filename.concat dir ".masc-volume-left") ignore;
       let code, stdout = run_claim_script ~dir (M.volume_claim_release_script_with ~marker) in
       Alcotest.(check bool) "the helper stops there" true (code <> 0);
       Alcotest.(check string) "and reports no success" "" stdout;
       Alcotest.(check (option string)) "the claim is still there"
         (Some "[\n\"/ws/fixture\"\n]\n") (read_file marker))
;;

let test_claims_read_argv_and_claimant_validation () =
  let argv =
    M.apple_volume_claim_add_argv
      ~keeper_name:"polisher"
      ~volume_name:"masc-keeper-work-polisher"
      ~image:"masc-test-minimal:image"
      ~claimant:"/ws/claiming"
  in
  Alcotest.(check bool) "the claimant travels in the env" true
    (adjacent ~flag:"--env" ~value:"MASC_VOLUME_CLAIMANT=/ws/claiming" argv);
  Alcotest.(check bool) "the work volume is mounted at the claims root" true
    (adjacent ~flag:"--volume" ~value:"masc-keeper-work-polisher:/masc-claims" argv);
  Alcotest.(check bool) "every capability is dropped" true
    (adjacent ~flag:"--cap-drop" ~value:"ALL" argv);
  Alcotest.(check string) "the helper is named for the keeper"
    "masc-keeper-work-polisher-claims"
    (M.volume_claim_helper_name ~keeper_name:"polisher");
  Alcotest.(check bool) "an ordinary base path is a valid claimant" true
    (M.valid_volume_claimant "/Users/some one/me with spaces");
  List.iter
    (fun claimant ->
       Alcotest.(check bool)
         (Printf.sprintf "claimant %S is refused" claimant)
         false
         (M.valid_volume_claimant claimant))
    [ ""; "/ws/has\"quote"; "/ws/has\\backslash"; "/ws/has\nnewline" ]
;;

(* A release against a scripted runtime: [containers] answers the one
   [list --all] that settles owner and helper presence, [helper] answers the
   release helper, [deletes] answer each [volume delete] in order and
   [volumes] answers the [volume list] that settles removal. Calls are
   recorded so a case can check what was sent. *)
let run_claim_release ~keeper_name ~containers ~helper ?(deletes = []) ~volumes () =
  let sent = ref [] in
  let deletes = ref deletes in
  let run ~timeout_sec:_ argv =
    sent := argv :: !sent;
    if List.exists (String.equal "--all") argv
    then containers
    else if List.exists (String.equal "run") argv
    then helper
    else if adjacent ~flag:"volume" ~value:"delete" argv
    then (
      match !deletes with
      | answer :: rest ->
        deletes := rest;
        answer
      | [] -> Alcotest.fail "more volume deletes than scripted")
    else if adjacent ~flag:"volume" ~value:"list" argv
    then volumes
    else Alcotest.failf "unexpected command: %s" (String.concat " " argv)
  in
  let outcome =
    M.release_apple_work_volume_claim ~run ~timeout_sec:1.0 ~keeper_name
      ~volume_name:("masc-keeper-work-" ^ keeper_name)
      ~image:"masc-test-minimal:image"
      ~claimant:"/ws/retiring"
      ~at:"2026-12-26T00:00:00Z"
  in
  outcome, List.rev !sent
;;

let test_malformed_marker_cannot_authorize_volume_deletion () =
  let dir = temp_dir "volume-claims-no-delete-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
       let marker = Filename.concat dir ".masc-volume-claims.json" in
       let original = "\"/ws/retiring\"\n" in
       Out_channel.with_open_bin marker (fun out -> output_string out original);
       let code, stdout =
         run_claim_script ~dir ~claimant:"/ws/retiring"
           (M.volume_claim_release_script_with ~marker)
       in
       let outcome, sent =
         run_claim_release ~keeper_name:"retired"
           ~containers:(Unix.WEXITED 0, "[]", "")
           ~helper:(Unix.WEXITED code, stdout, "invalid marker")
           ~volumes:(Unix.WEXITED 0, "[]", "") ()
       in
       (match outcome with
        | M.Skipped_unverified _ -> ()
        | M.Kept_for_claimants _ | M.Kept_for_containers _ | M.Kept_unclaimed ->
          Alcotest.fail "malformed marker was accepted as a claim release");
       Alcotest.(check (list string)) "no volume deletion is requested" []
         (deleted_volume_names sent);
       Alcotest.(check (option string)) "original malformed evidence is retained"
         (Some original) (read_file marker))
;;

let test_release_keeps_both_volumes_when_the_claim_was_sole () =
  let outcome, sent =
    run_claim_release
      ~keeper_name:"retired"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 0, "released-last\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  (match outcome with
   | M.Kept_unclaimed -> ()
   | M.Skipped_unverified detail ->
     Alcotest.failf "the release of a sole claim is a result, not a skip: %s" detail
   | M.Kept_for_claimants others | M.Kept_for_containers others ->
     Alcotest.failf "nobody else is there, got kept for %s" (String.concat ", " others));
  Alcotest.(check (list string))
    "no volume delete is sent for a sole released claim"
    []
    (deleted_volume_names sent)
;;

let test_release_does_not_delete_on_extra_helper_output () =
  List.iter
    (fun stdout ->
       let outcome, sent =
         run_claim_release
           ~keeper_name:"retired"
           ~containers:(Unix.WEXITED 0, "[]", "")
           ~helper:(Unix.WEXITED 0, stdout, "")
           ~volumes:(Unix.WEXITED 0, "[]", "")
           ()
       in
       (match outcome with
        | M.Skipped_unverified detail ->
          Alcotest.(check bool) "the unrecognized report is named" true
            (Astring.String.is_infix ~affix:"microvm_volume_claims_unrecognized" detail)
        | M.Kept_for_claimants _ | M.Kept_for_containers _ | M.Kept_unclaimed ->
          Alcotest.fail "extra helper output must not authorize volume deletion");
       Alcotest.(check (list string)) "no volume delete is sent" []
         (deleted_volume_names sent))
    [ "released-last\nextra\n"; "released-last\n\n" ]
;;

let test_release_keeps_volumes_for_the_remaining_claimants () =
  let outcome, sent =
    run_claim_release
      ~keeper_name:"shared"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 0, "kept\n[\n\"/ws/other\"\n]\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  (match outcome with
   | M.Kept_for_claimants [ "/ws/other" ] -> ()
   | M.Kept_for_claimants claimants ->
     Alcotest.failf "the remaining claimant is named, got %s" (String.concat ", " claimants)
   | M.Kept_for_containers _ -> Alcotest.fail "no container references this keeper"
   | M.Kept_unclaimed -> Alcotest.fail "another claimant remains"
   | M.Skipped_unverified detail -> Alcotest.failf "a shared claim is a keep, not a skip: %s" detail);
  (* The keep came through the release helper, which is also what removed
     our claim from the marker: the argv names our workspace. *)
  Alcotest.(check bool) "our claim was released by the helper" true
    (List.exists
       (fun argv ->
          List.exists (String.equal "run") argv
          && adjacent ~flag:"--env" ~value:"MASC_VOLUME_CLAIMANT=/ws/retiring" argv)
       sent);
  Alcotest.(check (list string)) "no volume delete is sent" [] (deleted_volume_names sent)
;;

let test_release_skips_on_legacy_absent_and_unreadable_and_foreign_markers () =
  let skipped_with affix outcome =
    match outcome with
    | M.Skipped_unverified detail ->
      Alcotest.(check bool)
        (Printf.sprintf "the skip names %s" affix)
        true
        (Astring.String.is_infix ~affix detail)
    | M.Kept_for_claimants claimants ->
      Alcotest.failf "expected a skip (%s), got kept for %s" affix (String.concat ", " claimants)
    | M.Kept_for_containers owners ->
      Alcotest.failf "expected a skip (%s), got kept for containers %s" affix
         (String.concat ", " owners)
    | M.Kept_unclaimed -> Alcotest.failf "expected a skip (%s), got a release" affix
  in
  let outcome, sent =
    run_claim_release
      ~keeper_name:"legacy"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 0, "absent\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  skipped_with "microvm_volume_claims_absent" outcome;
  Alcotest.(check (list string)) "a legacy volume is not deleted" [] (deleted_volume_names sent);
  let outcome, _sent =
    run_claim_release
      ~keeper_name:"foreign"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 0, "not-claimed\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  skipped_with "microvm_volume_claims_not_claimed" outcome;
  let outcome, _sent =
    run_claim_release
      ~keeper_name:"unreadable"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 0, "kept\nnot-an-array\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  skipped_with "microvm_volume_claims_unrecognized" outcome;
  let outcome, _sent =
    run_claim_release
      ~keeper_name:"failed-helper"
      ~containers:(Unix.WEXITED 0, "[]", "")
      ~helper:(Unix.WEXITED 99, "", "helper exploded")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  skipped_with "microvm_volume_claim_helper_failed" outcome;
  let outcome, _sent =
    run_claim_release
      ~keeper_name:"failed-inventory"
      ~containers:(Unix.WEXITED 1, "", "container system is not running")
      ~helper:(Unix.WEXITED 0, "released-last\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  skipped_with "microvm_volume_claims_inventory_failed" outcome
;;

let test_release_releases_our_claim_but_keeps_volumes_for_containers () =
  (* The inventory decoder projects a row's labels to [None] unless all four
     scoping labels are present, so the guest row carries the full set --
     exactly what a booted guest is labeled with. *)
  let guest_listing name =
    Unix.WEXITED 0,
    String.concat ""
      [ {|[{"id":"masc-keeper-vm-|} ; name ; {|-net-none-abcd1234",|}
      ; {|"configuration":{"labels":{|}
      ; {|"masc.mcp.component":"keeper-sandbox",|}
      ; {|"masc.mcp.base_path_hash":"abcd1234",|}
      ; {|"masc.mcp.kind":"persistent",|}
      ; {|"masc.mcp.keeper":"|} ; name ; {|"}}}|}
      ; "]"
      ],
      ""
  in
  (* A live guest of this keeper: the release helper still runs -- a
     dissolved workspace must not leave its claim in the marker -- and the
     volumes are kept with the guest named. *)
  let outcome, sent =
    run_claim_release
      ~keeper_name:"live"
      ~containers:(guest_listing "live")
      ~helper:(Unix.WEXITED 0, "released-last\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  (match outcome with
   | M.Kept_for_containers owners ->
     Alcotest.(check bool) "the live guest is named" true
       (List.exists (Astring.String.is_infix ~affix:"masc-keeper-vm-live") owners)
   | M.Kept_for_claimants _ -> Alcotest.fail "no claimant remains; the guest is the reason"
   | M.Kept_unclaimed -> Alcotest.fail "the live guest is the reason"
   | M.Skipped_unverified detail ->
     Alcotest.failf "a live guest keeps the volumes after releasing the claim: %s" detail);
  Alcotest.(check bool) "the release helper ran and released the claim" true
    (List.exists
       (fun argv ->
          List.exists (String.equal "run") argv
          && adjacent ~flag:"--env" ~value:"MASC_VOLUME_CLAIMANT=/ws/retiring" argv)
       sent);
  Alcotest.(check (list string)) "no volume delete is sent" [] (deleted_volume_names sent);
  (* A present volume helper of this keeper keeps the volumes the same way;
     with another claimant remaining the outcome still names claimants. *)
  let outcome, _ =
    run_claim_release
      ~keeper_name:"helped"
      ~containers:(Unix.WEXITED 0, {|[{"id":"masc-keeper-work-helped-trim"}]|}, "")
      ~helper:(Unix.WEXITED 0, "kept\n[\n\"/ws/other\"\n]\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  (match outcome with
   | M.Kept_for_claimants [ "/ws/other" ] -> ()
   | M.Kept_for_containers _ ->
     Alcotest.fail "the helper's report wins; containers do not override remaining claimants"
   | M.Kept_unclaimed -> Alcotest.fail "another claimant remains"
   | M.Kept_for_claimants claimants ->
     Alcotest.failf "the remaining claimant is named, got %s" (String.concat ", " claimants)
   | M.Skipped_unverified detail ->
     Alcotest.failf "a shared claim is a keep, not a skip: %s" detail)
;;

(* An unreadable owner listing still releases the claim -- dissolution is
   one-shot, and this workspace will not come back to release it -- and
   never deletes: the volumes are kept by not deleting, and the skip names
   both the listing failure and what the release did. *)
let test_release_releases_the_claim_when_the_owner_listing_fails () =
  let outcome, sent =
    run_claim_release
      ~keeper_name:"unlisted"
      ~containers:(Unix.WEXITED 1, "", "container system is not running")
      ~helper:(Unix.WEXITED 0, "released-last\n", "")
      ~volumes:(Unix.WEXITED 0, "[]", "")
      ()
  in
  (match outcome with
   | M.Skipped_unverified detail ->
     Alcotest.(check bool) "the unreadable listing is named" true
       (Astring.String.is_infix ~affix:"microvm_volume_claims_inventory_failed" detail);
     Alcotest.(check bool) "the skip says owner evidence was unavailable" true
       (Astring.String.is_infix ~affix:"microvm_volume_release_owner_unverified" detail)
   | M.Kept_for_claimants claimants ->
     Alcotest.failf "expected a skip naming the listing failure, got kept for %s"
       (String.concat ", " claimants)
   | M.Kept_for_containers owners ->
     Alcotest.failf "expected a skip naming the listing failure, got kept for %s"
       (String.concat ", " owners)
   | M.Kept_unclaimed -> Alcotest.fail "without a listing nobody is known to be gone");
  Alcotest.(check bool) "the release helper ran and released the claim" true
    (List.exists
       (fun argv ->
          List.exists (String.equal "run") argv
          && adjacent ~flag:"--env" ~value:"MASC_VOLUME_CLAIMANT=/ws/retiring" argv)
       sent);
  Alcotest.(check (list string)) "no volume delete is sent" [] (deleted_volume_names sent)
;;

let test_add_records_and_refuses_a_present_helper () =
  let sent = ref [] in
  let run_with_containers containers ~timeout_sec:_ argv =
    sent := argv :: !sent;
    if List.exists (String.equal "--all") argv
    then containers
    else if List.exists (String.equal "run") argv
    then Unix.WEXITED 0, "added\n", ""
    else Alcotest.failf "unexpected command: %s" (String.concat " " argv)
  in
  (match
     M.add_apple_work_volume_claim
       ~run:(run_with_containers (Unix.WEXITED 0, "[]", ""))
       ~timeout_sec:1.0
       ~keeper_name:"booting"
       ~volume_name:"masc-keeper-work-booting"
       ~image:"masc-test-minimal:image"
       ~claimant:"/ws/booting"
   with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "an empty inventory permits the claim: %s" detail);
  let claim_argv = List.find (fun argv -> List.exists (String.equal "run") argv) !sent in
  Alcotest.(check bool) "the claim helper carries the workspace's base path" true
    (adjacent ~flag:"--env" ~value:"MASC_VOLUME_CLAIMANT=/ws/booting" claim_argv);
  (* A claims helper still present under the shared name has an unknown
     owner; writing through it is refused, not retried. *)
  (match
     M.add_apple_work_volume_claim
       ~run:
         (run_with_containers
            (Unix.WEXITED 0, {|[{"id":"masc-keeper-work-busy-claims"}]|}, ""))
       ~timeout_sec:1.0
       ~keeper_name:"busy"
       ~volume_name:"masc-keeper-work-busy"
       ~image:"masc-test-minimal:image"
       ~claimant:"/ws/busy"
   with
   | Error detail ->
     Alcotest.(check bool) "a present helper is named" true
       (Astring.String.is_infix ~affix:"microvm_volume_claim_helper_present" detail)
   | Ok () -> Alcotest.fail "a present claims helper must refuse the write")
;;

let test_add_requires_an_exact_success_report () =
  let cases =
    [ Unix.WEXITED 0, "added\n", true
    ; Unix.WEXITED 0, "present\n", true
    ; Unix.WEXITED 0, "", false
    ; Unix.WEXITED 0, "added", false
    ; Unix.WEXITED 0, "added\nextra\n", false
    ; Unix.WEXITED 1, "added\n", false ]
  in
  List.iter
    (fun (status, stdout, accepted) ->
       let run ~timeout_sec:_ argv =
         if List.exists (String.equal "--all") argv
         then Unix.WEXITED 0, "[]", ""
         else if List.exists (String.equal "run") argv
         then status, stdout, ""
         else Alcotest.failf "unexpected command: %s" (String.concat " " argv)
       in
       let result =
         M.add_apple_work_volume_claim ~run ~timeout_sec:1.0 ~keeper_name:"booting"
           ~volume_name:"masc-keeper-work-booting" ~image:"masc-test-minimal:image"
           ~claimant:"/ws/booting"
       in
       Alcotest.(check bool) (Printf.sprintf "claim report %S" stdout)
         accepted (Result.is_ok result))
    cases
;;


(* The build volume goes through the same [container volume] probe and
   sized create as the work volume; only the error code differs. A fake
   [container] on PATH records every call and keeps the volume's existence
   in a marker file, so the delete-then-create order and the create's [-s]
   are read off the log, and a probe fault (inspect exit 2) must be
   reported under each volume's own code. A create that fails must come
   back as [microvm_build_volume_create_failed], both when the volume was
   absent and when it was deleted first. *)
let test_recreate_apple_build_volume_shares_the_work_volume_commands () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "apple-build-volume-cli-" in
  let cli = Filename.concat dir "container" in
  let log = Filename.concat dir "calls" in
  let marker = Filename.concat dir "present" in
  let volume_name = "masc-keeper-build-fixture" in
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      List.iter (fun p -> if Sys.file_exists p then Unix.unlink p) [ cli; log; marker ];
      Unix.rmdir dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let install ?(create_exit = 0) ~inspect_absent_exit () =
    let oc = open_out cli in
    Printf.fprintf
      oc
      "#!/bin/sh\n\
       printf '%%s\\n' \"$*\" >> %s\n\
       case \"$*\" in\n\
       'volume inspect %s') [ -e %s ] && exit 0; exit %d;;\n\
       'volume list --format json') printf '[]\\n'; exit 0;;\n\
       'volume delete %s') rm -f %s; exit 0;;\n\
       'volume create -s 128g %s') [ %d -eq 0 ] || exit %d; : > %s; exit 0;;\n\
       *) exit 99;;\n\
       esac\n"
      (Filename.quote log)
      volume_name
      (Filename.quote marker)
      inspect_absent_exit
      volume_name
      (Filename.quote marker)
      volume_name
      create_exit
      create_exit
      (Filename.quote marker);
    close_out oc;
    Unix.chmod cli 0o755;
    if Sys.file_exists log then Unix.unlink log
  in
  let calls () =
    let ic = open_in log in
    let text = In_channel.input_all ic in
    close_in ic;
    text
  in
  install ~inspect_absent_exit:1 ();
  close_out (open_out marker);
  (match M.recreate_apple_build_volume ~volume_name ~size:"128g" ~timeout_sec:5.0 with
   | Ok `Created -> ()
   | Ok `Already_present -> Alcotest.fail "a present build volume must be recreated"
   | Error message -> Alcotest.failf "recreate failed: %s" message);
  Alcotest.(check string)
    "delete, then the work volume's probe and sized create"
    (String.concat
       ""
       [ "volume inspect masc-keeper-build-fixture\n"
       ; "volume delete masc-keeper-build-fixture\n"
       ; "volume inspect masc-keeper-build-fixture\n"
       ; "volume list --format json\n"
       ; "volume create -s 128g masc-keeper-build-fixture\n"
       ])
    (calls ());
  install ~inspect_absent_exit:2 ();
  if Sys.file_exists marker then Unix.unlink marker;
  let expect_error ~prefix = function
    | Error message ->
      Alcotest.(check bool)
        (Printf.sprintf "%S starts with %S" message prefix)
        true
        (String.starts_with ~prefix message)
    | Ok _ -> Alcotest.fail "an ambiguous probe must not be read as a volume"
  in
  expect_error
    ~prefix:"microvm_build_volume_probe_failed: "
    (M.recreate_apple_build_volume ~volume_name ~size:"128g" ~timeout_sec:5.0);
  expect_error
    ~prefix:"microvm_work_volume_probe_failed: "
    (M.ensure_work_volume_for
       Masc.Keeper_microvm_backend.Apple_container
       ~volume_name
       ~size:"128g"
       ~timeout_sec:5.0);
  (* Any non-zero create exit; 3 is distinct from the probe's 1 and 2. *)
  let failing_create_exit = 3 in
  install ~create_exit:failing_create_exit ~inspect_absent_exit:1 ();
  if Sys.file_exists marker then Unix.unlink marker;
  expect_error
    ~prefix:"microvm_build_volume_create_failed: "
    (M.recreate_apple_build_volume ~volume_name ~size:"128g" ~timeout_sec:5.0);
  Alcotest.(check string)
    "absent: recreate's probe, ensure's probe, then the failing create, no delete"
    (String.concat
       ""
       [ "volume inspect masc-keeper-build-fixture\n"
       ; "volume list --format json\n"
       ; "volume inspect masc-keeper-build-fixture\n"
       ; "volume list --format json\n"
       ; "volume create -s 128g masc-keeper-build-fixture\n"
       ])
    (calls ());
  install ~create_exit:failing_create_exit ~inspect_absent_exit:1 ();
  close_out (open_out marker);
  expect_error
    ~prefix:"microvm_build_volume_create_failed: "
    (M.recreate_apple_build_volume ~volume_name ~size:"128g" ~timeout_sec:5.0);
  Alcotest.(check string)
    "present: delete, probe, then the failing create"
    (String.concat
       ""
       [ "volume inspect masc-keeper-build-fixture\n"
       ; "volume delete masc-keeper-build-fixture\n"
       ; "volume inspect masc-keeper-build-fixture\n"
       ; "volume list --format json\n"
       ; "volume create -s 128g masc-keeper-build-fixture\n"
       ])
    (calls ())
;;

type timed_out_volume_state = Confirmed_present | Still_absent | Probe_unreadable
type volume_create_fixture_completion = Process_timeout | Native_timeout_status | Create_failure

let with_timed_out_apple_volume ?(completion = Native_timeout_status) ~build ~state f =
  with_eio_fs @@ fun () ->
  let dir = temp_dir "apple-volume-timeout-" in
  let cli = Filename.concat dir "container" in
  let log = Filename.concat dir "calls" in
  let attempted = Filename.concat dir "attempted" in
  let present = Filename.concat dir "present" in
  let volume_name = if build then "masc-keeper-build-timeout" else "masc-keeper-work-timeout" in
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Process_eio.reset_spawn_guard_for_testing ();
      Unix.putenv "PATH" previous_path;
      List.iter (fun p -> if Sys.file_exists p then Unix.unlink p)
        [ cli; log; attempted; present ];
      Unix.rmdir dir)
  @@ fun () ->
  let oc = open_out cli in
  Printf.fprintf oc
    "#!/bin/sh\n\
     printf '%%s\\n' \"$*\" >> %s\n\
     case \"$*\" in\n\
     'volume inspect %s') %s; [ -e %s ] && exit 0; exit 1;;\n\
     'volume list --format json') printf '[{\"id\":\"other-volume\"}]\\n'; exit 0;;\n\
     'volume create -s 128g %s') : > %s; %s; printf 'creating-fixture\\n' >&2; %s;;\n\
     *) exit 99;;\n\
     esac\n"
    (Filename.quote log) volume_name
    (match state with
     | Probe_unreadable -> "[ ! -e " ^ Filename.quote attempted ^ " ] || exit 2"
     | Confirmed_present | Still_absent -> ":")
    (Filename.quote present) volume_name (Filename.quote attempted)
    (match state with
     | Confirmed_present -> ": > " ^ Filename.quote present
     | Still_absent | Probe_unreadable -> ":")
    (match completion with
     | Process_timeout -> "exec sleep 60"
     | Native_timeout_status -> "exit 124"
     | Create_failure -> "exit 3");
  close_out oc;
  Unix.chmod cli 0o755;
  let ensure () =
    if build then
      (M.recreate_apple_build_volume ~volume_name ~size:"128g" ~timeout_sec:5.0
       :> ([ `Created | `Already_present | `Ensured ], string) result)
    else M.ensure_work_volume_for Backend.Apple_container ~volume_name ~size:"128g" ~timeout_sec:5.0
  in
  let calls () =
    if Sys.file_exists log then
      In_channel.with_open_bin log (fun channel -> In_channel.input_lines channel)
    else []
  in
  f ~volume_name ~ensure ~calls
;;

let check_apple_volume_timeout ?(completion = Native_timeout_status) ~build ~state () =
  with_timed_out_apple_volume ~completion ~build ~state @@ fun ~volume_name ~ensure ~calls ->
  let result = ensure () in
  (match state, result with
   | Confirmed_present, Ok `Already_present -> ()
   | Confirmed_present, Ok (`Created | `Ensured) ->
     Alcotest.fail "a timeout may confirm presence, not the origin of creation"
   | Confirmed_present, Error message -> Alcotest.failf "confirmed volume was refused: %s" message
   | (Still_absent | Probe_unreadable), Error message ->
     let prefix = if build then "microvm_build_volume_create_failed: " else "microvm_work_volume_create_failed: " in
     Alcotest.(check string) "original role-specific create failure remains unchanged"
       (prefix ^ volume_name ^ " (exit 124; creating-fixture)") message
   | (Still_absent | Probe_unreadable), Ok _ ->
     Alcotest.fail "an unconfirmed backend effect must remain a failure");
  let inspect = "volume inspect " ^ volume_name in
  let listing = "volume list --format json" in
  let create = "volume create -s 128g " ^ volume_name in
  let initial = if build then [ inspect; listing; inspect; listing ] else [ inspect; listing ] in
  let reconciliation =
    match state with
    | Confirmed_present | Probe_unreadable -> [ inspect ]
    | Still_absent -> [ inspect; listing ]
  in
  Alcotest.(check (list string)) "one create followed by one exact-name probe, without replay"
    (initial @ [ create ] @ reconciliation) (calls ())
;;

let test_apple_volume_non_timeout_failure_is_not_reconciled () =
  with_timed_out_apple_volume ~completion:Create_failure ~build:false ~state:Confirmed_present
  @@ fun ~volume_name ~ensure ~calls ->
  (match ensure () with
   | Error message ->
     Alcotest.(check string) "non-timeout failure remains unchanged despite a present marker"
       ("microvm_work_volume_create_failed: " ^ volume_name ^ " (exit 3; creating-fixture)") message
   | Ok _ -> Alcotest.fail "a non-timeout error must not be reconciled");
  Alcotest.(check (list string)) "no post-failure probe or repeated create"
    [ "volume inspect " ^ volume_name; "volume list --format json";
      "volume create -s 128g " ^ volume_name ] (calls ())
;;

let test_apple_volume_create_preserves_gate_and_cancellation () =
  List.iter (fun cancel ->
    with_timed_out_apple_volume ~build:false ~state:Confirmed_present
    @@ fun ~volume_name ~ensure ~calls ->
    let invocations = ref 0 in
    let caught =
      try
        Eio.Cancel.sub (fun context ->
          Process_eio.set_spawn_guard
            { run = (fun run ->
                incr invocations;
                if !invocations = 3 then (
                  if cancel then (
                    Eio.Cancel.cancel context Exit;
                    Eio.Fiber.await_cancel ())
                  else raise Exit)
                else run ()) };
          ignore (ensure ()));
        false
      with
      | Eio.Cancel.Cancelled _ -> cancel
      | Exit -> not cancel
    in
    Alcotest.(check bool) "pre-create interruption reaches the caller" true caught;
    Alcotest.(check int) "no recovery process is dispatched after interruption" 3 !invocations;
    Alcotest.(check (list string)) "create never ran after the guard refused it"
      [ "volume inspect " ^ volume_name; "volume list --format json" ] (calls ()))
    [ false; true ]
;;

let test_plan_build_link_never_deletes_real_build_output () =
  let target = "/masc-build/masc-t362" in
  Alcotest.(check bool)
    "absent -> create"
    true
    (M.plan_build_link ~target M.Build_absent = M.Link_create target);
  Alcotest.(check bool)
    "correct link -> no work"
    true
    (M.plan_build_link ~target (M.Build_symlink target) = M.Link_already_correct);
  Alcotest.(check bool)
    "a differently targeted link is preserved"
    true
    (M.plan_build_link ~target (M.Build_symlink "/masc-build/old")
     = M.Link_preserve_symlink { existing = "/masc-build/old"; expected = target });
  (* The one that matters: the scan runs in a live guest whose build may be
     using a real directory, so it is reported and left for the boot helper. *)
  Alcotest.(check bool)
    "real directory -> refused, never deleted"
    true
    (M.plan_build_link ~target M.Build_real_directory = M.Link_refused_real_directory)
;;

let test_build_link_target_is_flat_and_unique_per_checkout () =
  Alcotest.(check string)
    "top-level checkout"
    "/masc-build/masc-t362"
    (ok_exn (M.build_link_target ~playground_relative:"masc-t362"));
  Alcotest.(check string)
    "nested checkout flattens"
    "/masc-build/repos:wt-370"
    (ok_exn (M.build_link_target ~playground_relative:"repos/wt-370"));
  Alcotest.(check bool)
    "siblings do not collide"
    false
    (String.equal
       (ok_exn (M.build_link_target ~playground_relative:"repos/wt-370"))
       (ok_exn (M.build_link_target ~playground_relative:"repos/wt-370-landing")))
;;

let test_build_link_target_refuses_ambiguous_paths () =
  List.iter (fun playground_relative ->
    ignore (error_exn (M.build_link_target ~playground_relative) : string))
    [ "repos:wt/a"; "repos//wt"; ""; "/absolute"; "."; "..";
      "../victim"; "repo/../victim"; "repo/./child" ]
;;

let test_build_scan_argv_runs_as_the_keeper_in_the_work_root () =
  let argv =
    M.build_scan_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-vm-polisher-abc"
      ~keeper_work_root:"/masc-work/polisher"
      ~uid:501
      ~gid:20
  in
  Alcotest.(check bool) "goes through container exec" true (contains "exec" argv);
  Alcotest.(check bool)
    "runs as the keeper, whose tree it is -- not root"
    true
    (adjacent ~flag:"--user" ~value:"501:20" argv);
  Alcotest.(check bool)
    "cwd is the keeper's work root"
    true
    (adjacent ~flag:"-w" ~value:"/masc-work/polisher" argv);
  let script =
    match List.rev argv with
    | script :: "-c" :: "sh" :: _ -> script
    | _ -> Alcotest.fail "scan is not a sh -c script"
  in
  List.iter
    (fun needle ->
      Alcotest.(check bool)
        (needle ^ " is in the scan")
        true
        (Astring.String.is_infix ~affix:needle script))
    [ "find ."; "_build"; ".git"; "dune-project"; "readlink" ]
;;

let test_build_scan_rows_of_output_parses_the_three_shapes () =
  Alcotest.(check bool)
    "absent"
    true
    (M.build_scan_rows_of_output "masc-t362\000absent\000\000"
     = Ok [ { M.checkout = "masc-t362"; state = M.Build_absent } ]);
  Alcotest.(check bool)
    "real"
    true
    (M.build_scan_rows_of_output "repos/wt-370\000real\000\000"
     = Ok [ { M.checkout = "repos/wt-370"; state = M.Build_real_directory } ]);
  Alcotest.(check bool)
    "symlink carries its current target"
    true
    (M.build_scan_rows_of_output "repo\n../victim\tabsent\000symlink\000/old\n../victim\tabsent\n\000"
     = Ok [ { M.checkout = "repo\n../victim\tabsent";
              state = M.Build_symlink "/old\n../victim\tabsent\n" } ]);
  Alcotest.(check bool)
    "empty output has no rows"
    true
    (M.build_scan_rows_of_output "" = Ok [])
;;

let test_build_scan_rows_of_output_refuses_malformed_streams () =
  List.iter (fun raw ->
    Alcotest.(check bool) "malformed or truncated stream refuses every row" true
      (Result.is_error (M.build_scan_rows_of_output raw)))
    [ "garbage"; "repo\000absent\000"; "repo\000unknown\000\000";
      "repo\000real\000unexpected\000"; "repo\000absent\000\000bad" ]
;;

let test_build_link_rows_of_scan_decides_purely () =
  let rows =
    M.build_link_rows_of_scan
      [ { M.checkout = "masc-t362"; state = M.Build_absent }
      ; { M.checkout = "repos/wt-370"; state = M.Build_symlink "/masc-build/repos:wt-370" }
      ; { M.checkout = "repos/wt-370-stale"; state = M.Build_symlink "/masc-build/old" }
      ; { M.checkout = "occupied"; state = M.Build_real_directory }
      ]
  in
  let plan_for checkout =
    (List.find (fun (r : M.build_link_row) -> String.equal r.checkout checkout) rows).plan
  in
  Alcotest.(check bool)
    "absent creates"
    true
    (match plan_for "masc-t362" with
     | M.Link_create _ -> true
     | _ -> false);
  Alcotest.(check bool)
    "an already-correct link is a no-op"
    true
    (plan_for "repos/wt-370" = M.Link_already_correct);
  Alcotest.(check bool)
    "a differently targeted link is preserved"
    true
    (match plan_for "repos/wt-370-stale" with
     | M.Link_preserve_symlink { existing = "/masc-build/old"; _ } -> true
     | _ -> false);
  (* The one that matters: real build output is refused, never deleted. *)
  Alcotest.(check bool)
    "real output is refused"
    true
    (plan_for "occupied" = M.Link_refused_real_directory)
;;

let test_invalid_build_link_path_keeps_its_refusal_reason () =
  let checkout = "repos/ambiguous:name" in
  let rows = M.build_link_rows_of_scan [ { M.checkout; state = M.Build_absent } ] in
  (match rows, M.build_link_target ~playground_relative:checkout with
   | [ { target = None; plan = M.Link_refused_invalid_path { detail; state = M.Build_absent }; _ } ],
     Error expected ->
     Alcotest.(check string) "original path refusal retained" expected detail
   | _ -> Alcotest.fail "invalid path was reported as a real directory or accepted");
  Alcotest.(check bool) "no guest link action" true (M.build_link_actions rows = []);
  Alcotest.(check bool) "no guest target directory" true (M.build_link_targets rows = [])
;;

(* An invalid path over a non-symlink [_build] keeps the scanned state, so the
   caller can warn about a later handoff without logging the checkout. *)
let test_invalid_build_link_path_keeps_a_real_directory () =
  let checkout = "repos/ambiguous:name" in
  let rows = M.build_link_rows_of_scan [ { M.checkout; state = M.Build_real_directory } ] in
  (match rows with
   | [ { target = None; plan = M.Link_refused_invalid_path { state = M.Build_real_directory; _ }; _ } ] -> ()
   | _ -> Alcotest.fail "the real directory under an invalid path was dropped");
  Alcotest.(check bool) "no guest link action" true (M.build_link_actions rows = []);
  let message state = M.build_link_warning
      (M.Link_refused_invalid_path {detail="private-detail"; state}) in
  Alcotest.(check bool) "only the real directory reports its removal" true
    (message M.Build_real_directory <> message M.Build_absent)
;;

let test_build_link_warning_is_static_and_state_aware () =
  let warning plan = match M.build_link_warning plan with
    | Some message -> message
    | None -> Alcotest.fail "refusal must report a warning" in
  let message = warning M.Link_refused_real_directory in
  Alcotest.(check bool)
    "warns that a real directory can be deleted on a later handoff"
    true
    (Astring.String.is_infix ~affix:"can stage and delete it" message);
  Alcotest.(check bool)
    "names the keep marker"
    true
    (Astring.String.is_infix ~affix:M.build_keep_marker message);
  let detail = "private-detail-should-not-appear" in
  let invalid state = warning (M.Link_refused_invalid_path {detail; state}) in
  let real = invalid M.Build_real_directory and absent = invalid M.Build_absent in
  let symlink = invalid (M.Build_symlink "/private-target-should-not-appear") in
  Alcotest.(check bool) "invalid non-symlink gets the same preservation warning" true
    (Astring.String.is_infix ~affix:M.build_keep_marker real);
  Alcotest.(check bool) "absent entry has no directory removal warning" false
    (Astring.String.is_infix ~affix:M.build_keep_marker absent);
  Alcotest.(check bool) "symlink has no directory removal warning" false
    (Astring.String.is_infix ~affix:M.build_keep_marker symlink);
  List.iter (fun text ->
    Alcotest.(check bool) "warning excludes private detail and target" false
      (Astring.String.is_infix ~affix:detail text
       || Astring.String.is_infix ~affix:"/private-target-should-not-appear" text))
    [real; absent; symlink]
;;

(* The boot helper's removal runs against a real tree: which directories it
   deletes is decided by find, test and rm, so only running the script shows
   it. *)
let run_build_output_removal ~keeper_root =
  let ic =
    Unix.open_process_args_in
      "/bin/sh"
      [| "/bin/sh"; "-eu"; "-c"; M.first_handoff_build_cleanup_script ~keeper_work_root:keeper_root |]
  in
  let out = In_channel.input_all ic in
  Unix.close_process_in ic, out
;;

let test_build_output_removal_script_removes_only_unkept_dune_output () =
  let root = temp_dir "build_output_removal_" in
  let keeper_root = Filename.concat root "k" in
  (* Checked again after the parent exists: "k/." exists once "k" does. *)
  let rec mkdir_p dir =
    if not (Sys.file_exists dir)
    then (
      mkdir_p (Filename.dirname dir);
      if not (Sys.file_exists dir) then Unix.mkdir dir 0o755)
  in
  let touch path =
    mkdir_p (Filename.dirname path);
    Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc "x")
  in
  let under rel = Filename.concat keeper_root rel in
  let build rel = under (Filename.concat rel M.build_output_dir_name) in
  let checkout ?(keep = false) rel =
    touch (under (Filename.concat rel M.build_root_marker));
    if keep then touch (under (Filename.concat rel M.build_keep_marker));
    touch (Filename.concat (build rel) "default/t.exe")
  in
  let exists path =
    match Unix.lstat path with
    | _ -> true
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
  in
  checkout "masc";
  checkout "masc/.worktrees/task-1";
  checkout "my repo";
  checkout ".";
  checkout "a/b/c/d";
  checkout ~keep:true "kept";
  checkout "r/.git";
  touch (Filename.concat (build "notdune") "f");
  let elsewhere = Filename.concat root "elsewhere" in
  touch (Filename.concat elsewhere "f");
  touch (under (Filename.concat "linked" M.build_root_marker));
  Unix.symlink elsewhere (build "linked");
  let status, _out = run_build_output_removal ~keeper_root in
  Alcotest.(check bool) "script exits 0" true (status = Unix.WEXITED 0);
  List.iter
    (fun rel -> Alcotest.(check bool) (rel ^ " build output removed") false (exists (build rel)))
    [ "masc"; "masc/.worktrees/task-1"; "my repo" ];
  List.iter
    (fun (rel, why) -> Alcotest.(check bool) (rel ^ " kept: " ^ why) true (exists (build rel)))
    [ ".", "the keeper root is not a checkout the scan links"
    ; "a/b/c/d", "deeper than the scan looks"
    ; "kept", "holds the keep marker"
    ; "r/.git", "inside .git"
    ; "notdune", "no dune-project"
    ; "linked", "a symlink, not a real directory"
    ];
  Alcotest.(check bool) "the link is still a link" true
    ((Unix.lstat (build "linked")).st_kind = Unix.S_LNK);
  Alcotest.(check bool) "the link's target is untouched" true
    (Sys.file_exists (Filename.concat elsewhere "f"));
  Alcotest.(check bool) "the checkout itself stays" true
    (Sys.file_exists (under (Filename.concat "masc" M.build_root_marker)));
  Alcotest.(check bool) "staged output has been fully removed" false
    (Sys.file_exists (Filename.concat keeper_root ".masc-build-removing"))
;;

let test_build_output_removal_script_skips_a_missing_keeper_root () =
  let root = temp_dir "build_output_removal_absent_" in
  let status, out =
    run_build_output_removal ~keeper_root:(Filename.concat root "never-booted")
  in
  Alcotest.(check bool) "script exits 0" true (status = Unix.WEXITED 0);
  Alcotest.(check string) "nothing to report" "" out
;;

(* find prints one path per line, so reading its output line by line would
   turn a directory named "a<newline>z" into the checkout "a" and remove all
   of it. The removal takes paths as -exec arguments instead. *)
let test_build_output_removal_script_keeps_a_checkout_named_by_a_newline () =
  let keeper_root = Filename.concat (temp_dir "build_output_removal_newline_") "k" in
  let write path = Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc "x") in
  let checkouts = [ "a"; "a\nz" ] in
  Unix.mkdir keeper_root 0o755;
  List.iter
    (fun name ->
      let checkout = Filename.concat keeper_root name in
      Unix.mkdir checkout 0o755;
      write (Filename.concat checkout M.build_root_marker);
      Unix.mkdir (Filename.concat checkout "src") 0o755;
      write (Filename.concat checkout "src/precious.ml");
      Unix.mkdir (Filename.concat checkout M.build_output_dir_name) 0o755)
    checkouts;
  let status, _ = run_build_output_removal ~keeper_root in
  Alcotest.(check bool) "script exits 0" true (status = Unix.WEXITED 0);
  List.iter
    (fun name ->
      let checkout = Filename.concat keeper_root name in
      Alcotest.(check bool) (String.escaped name ^ " source kept") true
        (Sys.file_exists (Filename.concat checkout "src/precious.ml"));
      Alcotest.(check bool) (String.escaped name ^ " build output removed") false
        (Sys.file_exists (Filename.concat checkout M.build_output_dir_name)))
    checkouts
;;

let test_build_link_actions_only_includes_create () =
  let rows =
    [ { M.checkout = "a"; target = Some "/masc-build/a"; plan = M.Link_create "/masc-build/a" }
    ; { M.checkout = "b"; target = Some "/masc-build/b";
        plan = M.Link_preserve_symlink { existing = "/old"; expected = "/masc-build/b" } }
    ; { M.checkout = "c"; target = Some "/masc-build/c"; plan = M.Link_already_correct }
    ; { M.checkout = "d"; target = None; plan = M.Link_refused_real_directory }
    ]
  in
  Alcotest.(check bool)
    "only an absent destination produces a guest action"
    true
    (M.build_link_actions rows = [ "a", "/masc-build/a" ])
;;

let test_build_link_targets_include_already_correct_links () =
  let rows =
    [ { M.checkout = "a"; target = Some "/masc-build/a"; plan = M.Link_create "/masc-build/a" }
    ; { M.checkout = "b"; target = Some "/masc-build/b";
        plan = M.Link_preserve_symlink { existing = "/old"; expected = "/masc-build/b" } }
    ; { M.checkout = "c"; target = Some "/masc-build/c"; plan = M.Link_already_correct }
    ; { M.checkout = "d"; target = None; plan = M.Link_refused_real_directory }
    ]
  in
  Alcotest.(check (list string))
    "a fresh build volume is empty, so an already-correct link needs its target made too"
    [ "/masc-build/a"; "/masc-build/c" ]
    (M.build_link_targets rows)
;;

let one_request = function
  | [ argv ] -> argv
  | requests -> Alcotest.failf "expected one build request, got %d" (List.length requests)
;;

(* The count and the fields a build helper request carries after its name. *)
let build_fields_after name argv =
  let rec find = function
    | helper :: count :: fields when String.equal helper name -> count, fields
    | _ :: rest -> find rest
    | [] -> Alcotest.failf "the build helper %s is missing" name
  in
  find argv
;;

let test_build_link_apply_argv_carries_positional_pairs () =
  let argv =
    one_request
      (M.build_link_apply_requests_for
         Backend.Apple_container
         ~container_name:"masc-keeper-vm-polisher-abc"
         ~keeper_work_root:"/masc-work/polisher"
         ~uid:501
         ~gid:20
         ~actions:[ "masc-t362", "/masc-build/masc-t362"; "repos/wt-370", "/masc-build/repos:wt-370" ])
  in
  Alcotest.(check bool) "goes through container exec" true (contains "exec" argv);
  Alcotest.(check bool)
    "runs as the keeper, whose tree it is -- not root"
    true
    (adjacent ~flag:"--user" ~value:"501:20" argv);
  Alcotest.(check bool)
    "cwd is the keeper's work root"
    true
    (adjacent ~flag:"-w" ~value:"/masc-work/polisher" argv);
  Alcotest.(check bool) "stdin is not attached" false (contains "-i" argv);
  Alcotest.(check (pair string (list string))) "the pairs follow the helper name and their count"
    ("4", [ "masc-t362"; "/masc-build/masc-t362"; "repos/wt-370"; "/masc-build/repos:wt-370" ])
    (build_fields_after "masc-build-link" argv)
;;

let test_build_link_apply_with_no_actions_is_no_request () =
  Alcotest.(check int) "no guest exec" 0
    (List.length
       (M.build_link_apply_requests_for
          Backend.Apple_container
          ~container_name:"masc-keeper-vm-polisher-abc"
          ~keeper_work_root:"/masc-work/polisher"
          ~uid:501
          ~gid:20
          ~actions:[]))
;;

(* The scan shell uses GNU readlink in the Linux guest. Skip its host test if
   GNU readlink is unavailable rather than testing a different command. *)
let gnu_tool names =
  let rec find = function
    | [] -> Alcotest.skip ()
    | name :: rest ->
      let input = Unix.open_process_in ("command -v " ^ name ^ " 2>/dev/null") in
      let found = String.trim (In_channel.input_all input) in
      let status = Unix.close_process_in input in
      if status = Unix.WEXITED 0 && found <> ""
         && Sys.command (Filename.quote found ^ " --version >/dev/null 2>&1") = 0
      then found else find rest
  in
  find names
;;

let build_input_args_after marker argv =
  let rec find = function
    | ("/bin/sh" :: "-c" :: _ :: helper :: _ :: name :: _ :: _ as command)
      when String.equal helper "masc-build-helper" && String.equal name marker ->
      command
    | _ :: rest -> find rest
    | [] -> Alcotest.fail "generated build input request not found"
  in
  find argv
;;

let rec waitpid_no_eintr pid =
  match Unix.waitpid [] pid with
  | _, status -> status
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_no_eintr pid
;;

(* Runs the helper part of a request on the host, in [root], with stdin on
   /dev/null as the request attaches none, and with [root] on PYTHONPATH so
   that a module planted there would run if isolated mode did not stop it. *)
let run_build_request ~root ~marker argv =
  let null_fd = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
  let args = Array.of_list
    ([ "/bin/sh"; "-c";
       "cd \"$1\" || exit 1; shift; PYTHONPATH=\"$PWD\"; export PYTHONPATH; exec \"$@\"";
       "fixture"; root ] @ build_input_args_after marker argv) in
  let pid = Fun.protect ~finally:(fun () -> Unix.close null_fd)
    (fun () -> Unix.create_process "/bin/sh" args null_fd null_fd null_fd) in
  waitpid_no_eintr pid
;;

(* The request with its count and fields replaced, as a guest would get a
   request that does not hold to the helper's contract. *)
let replace_build_fields argv ~count ~fields =
  let rec replace = function
    | "/bin/sh" :: "-c" :: wrapper :: helper :: script :: marker :: _count :: _fields
      when String.equal helper "masc-build-helper" ->
      [ "/bin/sh"; "-c"; wrapper; helper; script; marker; count ] @ fields
    | first :: rest -> first :: replace rest
    | [] -> Alcotest.fail "generated build request not found"
  in
  replace argv
;;

(* Tests substitute the two fixed literals only inside the generated wrapper;
   all other arguments and wrapper logic remain those used in production. *)
let replace_wrapper_path wrapper ~path ~replacement =
  let result = Buffer.create (String.length wrapper) in
  let len = String.length wrapper and path_len = String.length path in
  let rec copy offset count =
    if offset = len then count
    else if offset + path_len <= len && String.sub wrapper offset path_len = path then (
      Buffer.add_string result (Filename.quote replacement);
      copy (offset + path_len) (count + 1))
    else (
      Buffer.add_char result wrapper.[offset];
      copy (offset + 1) count)
  in
  let count = copy 0 0 in
  Alcotest.(check int) "fixed path occurs in the check and exec" 2 count;
  Buffer.contents result
;;

let replace_build_input_paths argv ~python_primary ~python_secondary =
  let rec replace = function
    | "/bin/sh" :: "-c" :: wrapper :: helper :: rest
      when String.equal helper "masc-build-helper" ->
      let wrapper = replace_wrapper_path wrapper ~path:"/usr/bin/python3" ~replacement:python_primary in
      let wrapper = replace_wrapper_path wrapper ~path:"/usr/local/bin/python3" ~replacement:python_secondary in
      [ "/bin/sh"; "-c"; wrapper; helper ] @ rest
    | first :: rest -> first :: replace rest
    | [] -> Alcotest.fail "generated build input request not found"
  in
  replace argv
;;

let test_build_input_wrapper_selects_one_interpreter () =
  let root = temp_dir "build-input-selection-" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let argv = one_request (M.build_link_apply_requests_for Backend.Apple_container
        ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1
        ~actions:[ "a", "/fixture/a" ]) in
    let rec script_arg = function
      | "/bin/sh" :: "-c" :: _ :: "masc-build-helper" :: script :: _ -> script
      | _ :: rest -> script_arg rest
      | [] -> Alcotest.fail "generated build input request not found"
    in
    let script = script_arg argv in
    let marker = Filename.concat root "selected" in
    let create_program name label status =
      let path = Filename.concat root name in
      Out_channel.with_open_bin path (fun output ->
        output_string output "#!/bin/sh\n";
        Printf.fprintf output
          "[ \"$#\" = 8 ] && [ \"$1\" = '-I' ] && [ \"$2\" = '-S' ] && [ \"$3\" = '-c' ] && [ \"$4\" = %s ] && [ \"$5\" = 'masc-build-link' ] && [ \"$6\" = '2' ] && [ \"$7\" = 'a' ] && [ \"$8\" = '/fixture/a' ] || exit 90\n"
          (Filename.quote script);
        Printf.fprintf output "printf '%%s\\n' %s >> %s\nexit %d\n"
          (Filename.quote label) (Filename.quote marker) status);
      Unix.chmod path 0o755;
      path
    in
    let primary = create_program "python-primary" "primary" 0 in
    let secondary = create_program "python-secondary" "secondary" 0 in
    let failed_python = create_program "python-failed" "python-failed" 127 in
    let failed_other = create_program "python-failed-other" "python-failed-other" 2 in
    let non_executable = create_program "python-non-executable" "non-executable" 0 in
    Unix.chmod non_executable 0o644;
    let absent = Filename.concat root "absent" in
    let check_selection description ~python_primary ~python_secondary ~expected_status ~expected_marker =
      Out_channel.with_open_bin marker (fun _ -> ());
      let selected = replace_build_input_paths argv ~python_primary ~python_secondary in
      let status = run_build_request ~root ~marker:"masc-build-link" selected in
      Alcotest.(check bool) (description ^ " status") true (status = Unix.WEXITED expected_status);
      Alcotest.(check string) (description ^ " selection") expected_marker
        (In_channel.with_open_bin marker In_channel.input_all)
    in
    check_selection "primary Python wins" ~python_primary:primary ~python_secondary:secondary
      ~expected_status:0 ~expected_marker:"primary\n";
    check_selection "secondary Python is selected" ~python_primary:absent ~python_secondary:secondary
      ~expected_status:0 ~expected_marker:"secondary\n";
    check_selection "non-executable Python is skipped" ~python_primary:non_executable ~python_secondary:secondary
      ~expected_status:0 ~expected_marker:"secondary\n";
    check_selection "no interpreter fails" ~python_primary:absent ~python_secondary:absent
      ~expected_status:127 ~expected_marker:"";
    check_selection "failed primary does not try secondary" ~python_primary:failed_python ~python_secondary:secondary
      ~expected_status:127 ~expected_marker:"python-failed\n";
    check_selection "other failure does not try secondary" ~python_primary:failed_other ~python_secondary:secondary
      ~expected_status:2 ~expected_marker:"python-failed-other\n";
    check_selection "failed secondary does not retry" ~python_primary:absent ~python_secondary:failed_python
      ~expected_status:127 ~expected_marker:"python-failed\n";
    let checkout = Filename.concat root "checkout" in
    Unix.mkdir checkout 0o700;
    let link_argv = one_request (M.build_link_apply_requests_for Backend.Apple_container
        ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1
        ~actions:[ "checkout", "/fixture/target" ]) in
    let link_argv = replace_build_input_paths link_argv ~python_primary:absent ~python_secondary:absent in
    Alcotest.(check bool) "missing Python fails the link request" true
      (run_build_request ~root ~marker:"masc-build-link" link_argv = Unix.WEXITED 127);
    Alcotest.(check bool) "missing Python creates no link" false
      (match Unix.lstat (Filename.concat checkout "_build") with
       | _ -> true | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false);
    let target = Filename.concat root "target" in
    let mkdir_argv = one_request (M.build_target_mkdir_requests ~container_name:"fixture" ~targets:[ target ]) in
    let mkdir_argv = replace_build_input_paths mkdir_argv ~python_primary:absent ~python_secondary:absent in
    Alcotest.(check bool) "missing Python fails the mkdir request" true
      (run_build_request ~root ~marker:"masc-build-mkdir" mkdir_argv = Unix.WEXITED 127);
    Alcotest.(check bool) "missing Python creates no target" false (Sys.file_exists target))
;;

let test_build_scan_does_not_turn_newlines_into_checkout_rows () =
  let readlink = gnu_tool [ "greadlink"; "readlink" ] in
  let root = temp_dir "build-scan-framing-" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let bin = Filename.concat root "bin" and work = Filename.concat root "work" in
    Unix.mkdir bin 0o700; Unix.mkdir work 0o700;
    Unix.symlink readlink (Filename.concat bin "readlink");
    let checkout = Filename.concat work "checkout" in
    Unix.mkdir checkout 0o700;
    Out_channel.with_open_bin (Filename.concat checkout "dune-project") (fun _ -> ());
    let original_target = "/fixture/old\n../victim\tabsent\n" in
    Unix.symlink original_target (Filename.concat checkout "_build");
    let unusual_name = "odd\nname\tvalue" in
    let unusual = Filename.concat work unusual_name in
    Unix.mkdir unusual 0o700;
    Out_channel.with_open_bin (Filename.concat unusual "dune-project") (fun _ -> ());
    let argv = M.build_scan_argv_for Backend.Apple_container
        ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1 in
    let script = match List.rev argv with
      | script :: "-c" :: "sh" :: _ -> script
      | _ -> Alcotest.fail "scan script not found" in
    let input = Unix.open_process_args_in "/bin/sh"
        [| "/bin/sh"; "-c";
           "cd \"$1\" || exit 1; PATH=\"$2:$PATH\"; export PATH; exec /bin/sh -c \"$3\"";
           "fixture"; work; bin; script |] in
    let output = In_channel.input_all input in
    Alcotest.(check bool) "actual scan succeeded" true (Unix.close_process_in input = Unix.WEXITED 0);
    let rows = ok_exn (M.build_scan_rows_of_output output) in
    Alcotest.(check int) "only the two actual checkouts are reported" 2 (List.length rows);
    let row name = List.find (fun (row : M.build_scan_row) -> String.equal row.checkout name) rows in
    Alcotest.(check bool) "link target, including its final newline, is data" true
      ((row "checkout").state = M.Build_symlink original_target);
    Alcotest.(check bool) "newline in a checkout name is data" true
      ((row unusual_name).state = M.Build_absent);
    let actions = M.build_link_rows_of_scan rows |> M.build_link_actions in
    Alcotest.(check bool) "no forged parent traversal action" false
      (List.exists (fun (name, _) -> String.equal name "../victim") actions))
;;

let test_build_link_apply_preserves_racing_entries_and_continues () =
  let root = temp_dir "build-link-race-" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let checkout name =
      let dir = Filename.concat root name in Unix.mkdir dir 0o700; dir in
    let real_dir = checkout "dir" in
    let regular = checkout "file" in
    let linked = checkout "linked" in
    let dangling = checkout "dangling" in
    ignore (checkout "-leading");
    let real_build = Filename.concat real_dir "_build" in
    Unix.mkdir real_build 0o700;
    let marker = Filename.concat real_build "result" in
    Out_channel.with_open_bin marker (fun out -> output_string out "directory marker");
    let regular_build = Filename.concat regular "_build" in
    Out_channel.with_open_bin regular_build (fun out -> output_string out "file marker");
    let existing_target = Filename.concat root "existing-target" in
    Unix.mkdir existing_target 0o700;
    Unix.symlink existing_target (Filename.concat linked "_build");
    Unix.symlink "/missing-fixture-target" (Filename.concat dangling "_build");
    let paths = [ real_build; regular_build; Filename.concat linked "_build";
                  Filename.concat dangling "_build" ] in
    let inodes = List.map (fun path -> (Unix.lstat path).st_ino) paths in
    let actions = List.map (fun name -> name, "/fixture/result")
        [ "dir"; "file"; "linked"; "dangling"; "-leading" ] in
    let argv = one_request (M.build_link_apply_requests_for Backend.Apple_container
        ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1 ~actions) in
    let status = run_build_request ~root ~marker:"masc-build-link" argv in
    Alcotest.(check bool) "collisions are reported" true (status <> Unix.WEXITED 0);
    Alcotest.(check (list int)) "existing entries keep their inodes" inodes
      (List.map (fun path -> (Unix.lstat path).st_ino) paths);
    Alcotest.(check string) "real directory contents survive" "directory marker"
      (In_channel.with_open_bin marker In_channel.input_all);
    Alcotest.(check string) "regular file survives" "file marker"
      (In_channel.with_open_bin regular_build In_channel.input_all);
    Alcotest.(check string) "existing symlink remains" existing_target
      (Unix.readlink (Filename.concat linked "_build"));
    Alcotest.(check string) "dangling symlink remains" "/missing-fixture-target"
      (Unix.readlink (Filename.concat dangling "_build"));
    Alcotest.(check string) "a later checkout still gets its new link" "/fixture/result"
      (Unix.readlink (Filename.concat root "-leading/_build")))
;;

let test_build_target_mkdir_argv_runs_as_root_for_every_target () =
  (* dune does not create the directory a _build symlink points at -- it
     lstats _build, sees the link, and opens _build/.lock straight away
     ("Error: open(_build/.lock): No such file or directory"). The host
     cannot create it either, since it lives inside the volume's ext4 image.
     So the guest creates as root with a mode that lets the keeper write. *)
  let argv =
    one_request
      (M.build_target_mkdir_requests
         ~container_name:"masc-keeper-vm-polisher-abc"
         ~targets:[ "/masc-build/masc-t362"; "/masc-build/repos:wt-370" ])
  in
  Alcotest.(check bool) "goes through container exec" true (contains "exec" argv);
  Alcotest.(check bool) "names the guest" true (contains "masc-keeper-vm-polisher-abc" argv);
  Alcotest.(check bool) "creates as root" true (adjacent ~flag:"--user" ~value:"0:0" argv);
  Alcotest.(check bool) "stdin is not attached" false (contains "-i" argv);
  Alcotest.(check (pair string (list string))) "both targets follow the helper name and their count"
    ("2", [ "/masc-build/masc-t362"; "/masc-build/repos:wt-370" ])
    (build_fields_after "masc-build-mkdir" argv)
;;

let test_build_link_input_is_checked_before_effects () =
  let root = temp_dir "build-link-input-" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let checkout = Filename.concat root "odd\nname\tvalue" in
    Unix.mkdir checkout 0o700;
    let argv = one_request (M.build_link_apply_requests_for Backend.Apple_container
      ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1
      ~actions:[ "odd\nname\tvalue", "/fixture/target" ]) in
    let linked () =
      match Unix.lstat (Filename.concat checkout "_build") with
      | _ -> true | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false in
    List.iter (fun (description, count, fields) ->
      Alcotest.(check bool) description true
        (run_build_request ~root ~marker:"masc-build-link" (replace_build_fields argv ~count ~fields)
         <> Unix.WEXITED 0);
      Alcotest.(check bool) (description ^ ": no link") false (linked ()))
      [ "a count above the fields is rejected", "3", [ "odd\nname\tvalue"; "/fixture/target" ]
      ; "a count below the fields is rejected", "1", [ "odd\nname\tvalue"; "/fixture/target" ]
      ; "a count that is not a number is rejected", "two", [ "odd\nname\tvalue"; "/fixture/target" ]
      ; "an odd field count is rejected", "1", [ "odd\nname\tvalue" ]
      ; "an empty first field is rejected", "2", [ ""; "/fixture/target" ]
      ; "an empty last field is rejected", "2", [ "odd\nname\tvalue"; "" ]
      ; "an empty middle field is rejected", "3", [ "odd\nname\tvalue"; ""; "/fixture/target" ]
      ];
    (* site would import sitecustomize from PYTHONPATH without -I and -S. *)
    let marker = Filename.concat root "module-ran" in
    Out_channel.with_open_bin (Filename.concat root "sitecustomize.py") (fun output ->
      Printf.fprintf output "open(%S, 'w').write('bad')\n" marker);
    Alcotest.(check bool) "the request succeeds" true
      (run_build_request ~root ~marker:"masc-build-link" argv = Unix.WEXITED 0);
    Alcotest.(check bool) "no module from the cwd or PYTHONPATH runs" false (Sys.file_exists marker);
    Alcotest.(check string) "newline and tab are preserved" "/fixture/target"
      (Unix.readlink (Filename.concat checkout "_build")))
;;

(* The authoritative limits a request meets: macOS counts argv and the
   environment together against ARG_MAX, and Linux counts each string against
   MAX_ARG_STRLEN (execve(2)). *)
let macos_arg_max = 1_048_576
let linux_max_arg_strlen = 131_072

let test_build_target_input_is_checked_before_effects () =
  let root = temp_dir "build-target-input-" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
    let target = Filename.concat root "target" in
    let mkdir targets = M.build_target_mkdir_requests ~container_name:"fixture" ~targets in
    let run argv = run_build_request ~root ~marker:"masc-build-mkdir" argv in
    let argv = one_request (mkdir [ target ]) in
    List.iter (fun (description, count, fields) ->
      Alcotest.(check bool) description true (run (replace_build_fields argv ~count ~fields) <> Unix.WEXITED 0);
      Alcotest.(check bool) (description ^ ": no target") false (Sys.file_exists target))
      [ "a count above the targets fails", "2", [ target ]
      ; "a count below the targets fails", "0", [ target ]
      ; "an empty target fails", "2", [ target; "" ]
      ];
    Alcotest.(check bool) "the target is made" true (run argv = Unix.WEXITED 0);
    Unix.chmod target 0o700;
    Alcotest.(check bool) "existing target succeeds" true (run argv = Unix.WEXITED 0);
    Alcotest.(check int) "existing mode is preserved" 0o700 ((Unix.stat target).st_perm);
    (* More path bytes than one macOS execve can carry. *)
    let many = List.init (macos_arg_max / (String.length target + 1) + 1) (fun _ -> target) in
    let requests = mkdir many in
    Alcotest.(check bool) "the paths are split across requests" true (List.length requests > 1);
    Alcotest.(check (list string)) "the requests carry every path, in order" many
      (List.concat_map (fun argv -> snd (build_fields_after "masc-build-mkdir" argv)) requests);
    Alcotest.(check bool) "every request succeeds" true
      (List.for_all (fun argv -> run argv = Unix.WEXITED 0) requests);
    let nested = Filename.concat root "nested/child" in
    Alcotest.(check bool) "missing parent directories are made" true
      (run (one_request (mkdir [ nested ])) = Unix.WEXITED 0);
    Alcotest.(check bool) "nested target exists" true (Sys.is_directory nested);
    let alias = Filename.concat root "directory-alias" in
    Unix.symlink nested alias;
    Alcotest.(check bool) "an existing directory symlink succeeds" true
      (run (one_request (mkdir [ alias ])) = Unix.WEXITED 0);
    let blocked = Filename.concat root "regular-file" in
    Out_channel.with_open_bin blocked (fun output -> output_string output "preserve");
    let later = Filename.concat root "later" in
    Alcotest.(check bool) "a regular-file parent is reported" true
      (run (one_request (mkdir [ Filename.concat blocked "child"; later ])) <> Unix.WEXITED 0);
    Alcotest.(check string) "regular-file parent is preserved" "preserve"
      (In_channel.with_open_bin blocked In_channel.input_all);
    Alcotest.(check bool) "a later target is still made" true (Sys.is_directory later))
;;

(* The longest checkouts a scan reports are three segments of NAME_MAX (255)
   bytes, as it walks three levels. Two thousand of them is far over ARG_MAX in
   one argv. *)
let test_build_requests_stay_under_the_exec_limits () =
  let checkout i =
    String.concat "/" [ String.make 255 'a'; String.make 255 'b'; Printf.sprintf "%0255d" i ] in
  let actions = List.init 2000 (fun i ->
    let checkout = checkout i in
    checkout, ok_exn (M.build_link_target ~playground_relative:checkout)) in
  let environment =
    Array.fold_left (fun total entry -> total + String.length entry + 1) 0 (Unix.environment ()) in
  let within label requests =
    Alcotest.(check bool) (label ^ ": split") true (List.length requests > 1);
    List.iter (fun argv ->
      let bytes = List.fold_left (fun total value -> total + String.length value + 1) 0 argv in
      Alcotest.(check bool) (label ^ ": argv and environment under ARG_MAX") true
        (bytes + environment < macos_arg_max);
      Alcotest.(check bool) (label ^ ": each string under MAX_ARG_STRLEN") true
        (List.for_all (fun value -> String.length value < linux_max_arg_strlen) argv))
      requests in
  let links = M.build_link_apply_requests_for Backend.Apple_container
      ~container_name:"fixture" ~keeper_work_root:"/fixture" ~uid:1 ~gid:1 ~actions in
  within "link" links;
  Alcotest.(check (list string)) "a pair stays in one request, in order"
    (List.concat_map (fun (checkout, target) -> [ checkout; target ]) actions)
    (List.concat_map (fun argv ->
       let count, fields = build_fields_after "masc-build-link" argv in
       Alcotest.(check bool) "the count is the even number of fields" true
         (int_of_string count = List.length fields && List.length fields mod 2 = 0);
       fields) links);
  within "mkdir" (M.build_target_mkdir_requests ~container_name:"fixture" ~targets:(List.map snd actions))
;;

let test_volume_create_argv_carries_a_size () =
  let argv = M.apple_volume_create_argv ~volume_name:"masc-keeper-work-x" ~size:"64g" in
  Alcotest.(check bool) "goes through container" true (contains "container" argv);
  Alcotest.(check bool) "creates a volume" true (adjacent ~flag:"volume" ~value:"create" argv);
  (* The image is sparse -- 4 GiB nominal measured at 84 MB on disk -- so the
     size is a ceiling, not an allocation. *)
  Alcotest.(check bool) "size is passed" true (adjacent ~flag:"-s" ~value:"64g" argv)
;;

let test_volume_repair_argv_grants_only_sys_admin () =
  let argv =
    M.apple_volume_repair_argv ~keeper_name:"x" ~volume_name:"masc-keeper-work-x" ~image:"masc-sandbox:general"
  in
  let drop_all =
    match Backend.run_constraint_argv Backend.Apple_container Backend.Drop_all_capabilities with
    | Backend.Expressed tokens -> tokens
    | Backend.Not_expressible reason -> Alcotest.failf "Apple cannot spell it: %s" reason
  in
  let rec contains_run run = function
    | [] -> false
    | _ :: rest as whole ->
      (List.length whole >= List.length run
       && List.equal String.equal run (List.filteri (fun i _ -> i < List.length run) whole))
      || contains_run run rest
  in
  Alcotest.(check bool) "a one-shot container" true (contains "--rm" argv);
  Alcotest.(check bool) "cleanup can address this exact helper" true
    (adjacent ~flag:"--name" ~value:"masc-keeper-work-x-repair" argv);
  Alcotest.(check bool) "runs as root" true (adjacent ~flag:"--user" ~value:"0" argv);
  Alcotest.(check bool) "drops every capability first" true (contains_run drop_all argv);
  (* SYS_ADMIN to unmount. e2fsck writes the block device, not files, so
     DAC_OVERRIDE is not needed. *)
  Alcotest.(check bool) "only CAP_SYS_ADMIN is added" true
    (adjacent ~flag:"--cap-add" ~value:"CAP_SYS_ADMIN" argv
     && List.length (List.filter (String.equal "--cap-add") argv) = 1);
  Alcotest.(check bool) "no network" true (adjacent ~flag:"--network" ~value:"none" argv);
  Alcotest.(check bool) "read-only root" true (contains "--read-only" argv);
  Alcotest.(check bool) "a writable /tmp for e2fsck" true (adjacent ~flag:"--tmpfs" ~value:"/tmp" argv);
  Alcotest.(check bool) "fixed script entrypoint" true (adjacent ~flag:"--entrypoint" ~value:"/bin/sh" argv);
  Alcotest.(check bool) "mounts the volume at the repair root" true
    (adjacent ~flag:"--volume" ~value:("masc-keeper-work-x:" ^ M.volume_repair_guest_root) argv);
  Alcotest.(check (list string)) "the image runs the fixed script"
    [ "masc-sandbox:general"; "-eu"; "-c"; M.volume_repair_script ]
    (let n = List.length argv in
     List.filteri (fun i _ -> i >= n - 4) argv)
;;

(* The production script, run by /bin/sh against stub tools: findmnt names a
   device and then reports the mount gone (or still there), and e2fsck exits
   1 for the repair pass, as it does after fixing errors. *)
let run_repair_script ~still_mounted =
  let dir = Filename.temp_dir "volume-repair-script" "" in
  let path name = Filename.concat dir name in
  let write name contents =
    Out_channel.with_open_bin (path name) (fun channel -> Out_channel.output_string channel contents);
    Unix.chmod (path name) 0o755
  in
  write "findmnt"
    (Printf.sprintf
       "#!/bin/sh\necho \"$*\" >> %s\ncase \"$*\" in\n*--noheadings*) echo /dev/vdz ;;\n*) [ -f %s ] && exit 0; exit 1 ;;\nesac\n"
       (Filename.quote (path "findmnt.log"))
       (Filename.quote (path "still-mounted")));
  write "umount" "#!/bin/sh\nexit 0\n";
  write "e2fsck"
    (Printf.sprintf
       "#!/bin/sh\necho \"$*\" >> %s\ncase \"$2\" in\n-y) exit 1 ;;\n*) exit 0 ;;\nesac\n"
       (Filename.quote (path "e2fsck.log")));
  if still_mounted then write "still-mounted" "";
  let script =
    M.volume_repair_script_with ~findmnt:(path "findmnt") ~umount:(path "umount")
      ~e2fsck:(path "e2fsck") ~guest_root:"/masc-repair"
  in
  Out_channel.with_open_bin (path "repair.sh") (fun channel -> Out_channel.output_string channel script);
  let code =
    Sys.command
      (Printf.sprintf "/bin/sh -eu %s > %s 2>&1" (Filename.quote (path "repair.sh"))
         (Filename.quote (path "out")))
  in
  let read name =
    if Sys.file_exists (path name) then In_channel.with_open_bin (path name) In_channel.input_all else ""
  in
  let result = code, read "out", read "e2fsck.log", read "findmnt.log" in
  Array.iter (fun name -> Sys.remove (path name)) (Sys.readdir dir);
  Sys.rmdir dir;
  result
;;

let test_volume_repair_script_runs_e2fsck_after_unmount () =
  let code, out, e2fsck, findmnt = run_repair_script ~still_mounted:false in
  (* e2fsck exits 1 after fixing errors; the script still reaches the
     verify pass and exits 0, and the host reads the superblock. *)
  Alcotest.(check int) "the script finishes" 0 code;
  Alcotest.(check string) "repair then verify, on the unmounted device"
    "-f -y /dev/vdz\n-f -n /dev/vdz\n" e2fsck;
  (* --target would find the root filesystem once the volume is unmounted
     (measured 2026-10-22); only --mountpoint answers for the volume. *)
  Alcotest.(check string) "found and checked by mount point"
    "--noheadings --output SOURCE --mountpoint /masc-repair\n--mountpoint /masc-repair\n" findmnt;
  Alcotest.(check bool) "both exit codes are printed" true
    (List.for_all
       (fun line -> List.mem line (String.split_on_char '\n' out))
       [ "e2fsck repair exit 1"; "e2fsck verify exit 0" ])
;;

let test_volume_repair_script_refuses_a_mounted_volume () =
  let code, out, e2fsck, _ = run_repair_script ~still_mounted:true in
  Alcotest.(check int) "the script stops" 1 code;
  Alcotest.(check string) "e2fsck never runs" "" e2fsck;
  Alcotest.(check bool) "says why" true
    (List.mem "volume is still mounted; e2fsck not run" (String.split_on_char '\n' out))
;;

let test_trim_names_fit_apple_and_distinguish_long_keepers () =
  List.iter (fun keeper_name ->
    Alcotest.(check string) "existing valid helper names survive upgrades"
      ("masc-keeper-work-" ^ keeper_name ^ "-trim")
      (M.work_volume_trim_name ~keeper_name))
    [ "x"; "Mixed.Case_9-name"; String.make 41 'a' ];
  Alcotest.(check int) "the first overlong name is bounded" 63
    (String.length (M.work_volume_trim_name ~keeper_name:(String.make 42 'a')));
  let keeper = String.make 127 'a' in
  let first = M.work_volume_trim_name ~keeper_name:(keeper ^ "x") in
  let second = M.work_volume_trim_name ~keeper_name:(keeper ^ "y") in
  let repeated = M.work_volume_trim_name ~keeper_name:(keeper ^ "x") in
  Alcotest.(check int) "Apple's maximum is respected" 63 (String.length first);
  Alcotest.(check bool) "distinct suffixes survive truncation" false (first = second);
  Alcotest.(check string) "name is stable for cleanup" first repeated
;;

let test_apple_provision_refuses_unowned_volume_helpers () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "volume-helper-provision-" in
  let cli = Filename.concat dir "container" in
  let listing = Filename.concat dir "listing" in
  let log = Filename.concat dir "calls" in
  let keeper_name = "volume-helper-provision" in
  let config = Masc.Workspace.default_config dir in
  let meta = microvm_meta ~name:keeper_name in
  Out_channel.with_open_bin cli (fun out ->
    Printf.fprintf out {|#!/bin/sh
listing=%s
log=%s
printf '%%s\n' "$*" >> "$log"
case "$1:$2" in
  list:--all) /bin/cat "$listing" ;;
  volume:list) printf '[]\n' ;;
  volume:inspect) exit 2 ;;
  *) exit 91 ;;
esac
|} (Filename.quote listing) (Filename.quote log));
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
  let cases =
    [ Yojson.Safe.to_string (`List [`Assoc ["id", `String (M.work_volume_trim_name ~keeper_name)]]),
      Some "microvm_volume_helper_ownership_unverified"
    ; Yojson.Safe.to_string (`List [`Assoc ["id", `String (M.volume_repair_name ~keeper_name)]]),
      Some "microvm_volume_helper_ownership_unverified"
    ; "[{}]", Some "microvm_volume_helper_inventory_unverified"
    ; "[]", None ]
  in
  List.iter (fun (contents, expected_refusal) ->
    Out_channel.with_open_bin listing (fun out -> output_string out contents);
    Out_channel.with_open_bin log (fun _ -> ());
    let result = Turn.For_testing_microvm.provision_guest runtime
      ~backend:Backend.Apple_container ~timeout_sec:5. in
    let calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
    (match expected_refusal, result with
     | Some prefix, Error detail ->
       Alcotest.(check bool) "helper refusal remains visible" true
         (Astring.String.is_infix ~affix:prefix detail)
     | None, Error _ -> () (* The fixture refuses the subsequent volume inspect. *)
     | Some _, Ok () -> Alcotest.fail "unowned helper allowed provisioning"
     | None, Ok () -> Alcotest.fail "the fixture unexpectedly provisioned a volume");
    let expected_work_volume =
      match M.scoped_work_volume_name ~base_path:dir ~keeper_name with
      | Ok v -> v
      | Error detail -> Alcotest.fail detail
    in
    Alcotest.(check bool) "only verified absence reaches volume inspection"
      (Option.is_none expected_refusal)
      (List.mem ("volume inspect " ^ expected_work_volume) calls);
    Alcotest.(check bool) "no helper is deleted or started" false
      (List.exists (fun call -> String.starts_with ~prefix:"delete " call
        || String.starts_with ~prefix:"run " call) calls)) cases
;;

let test_apple_provision_requires_a_confirmed_work_claim () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "volume-claim-provision-" in
  let cli = Filename.concat dir "container" in
  let mode = Filename.concat dir "mode" in
  let log = Filename.concat dir "calls" in
  let keeper_name = "volume-claim-provision" in
  let config = Masc.Workspace.default_config dir in
  let meta = microvm_meta ~name:keeper_name in
  Out_channel.with_open_bin cli (fun out ->
    Printf.fprintf out {|#!/bin/sh
mode=%s
log=%s
keeper=%s
printf '%%s %%s %%s\n' "$1" "${2-}" "${3-}" >> "$log"
case "$1:${2-}:${3-}" in
  list:--all:--format) printf '[]\n' ;;
  volume:inspect:masc-keeper-ws-*-build-*) exit 2 ;;
  volume:inspect:masc-keeper-ws-*) exit 1 ;;
  volume:list:--format) printf '[{"id":"masc-keeper-work-%%s"}]\n' "$keeper" ;;
  volume:inspect:masc-keeper-work-*) exit 0 ;;
  run:--rm:--name)
    case "$(/bin/cat "$mode")" in
      fail) printf 'claim failed\n' >&2; exit 17 ;;
      empty) exit 0 ;;
      unknown) printf 'unexpected\n' ;;
      added) printf 'added\n' ;;
      present) printf 'present\n' ;;
      *) exit 91 ;;
    esac ;;
  *) exit 92 ;;
esac
|} (Filename.quote mode) (Filename.quote log) (Filename.quote keeper_name));
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
  List.iter (fun (answer, accepted) ->
    Out_channel.with_open_bin mode (fun out -> output_string out answer);
    Out_channel.with_open_bin log (fun _ -> ());
    let result = Turn.For_testing_microvm.provision_guest runtime
      ~backend:Backend.Apple_container ~timeout_sec:5. in
    let calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
    let build_probe =
      match M.scoped_build_volume_name ~base_path:config.base_path ~keeper_name with
      | Ok name -> "volume inspect " ^ name
      | Error detail -> Alcotest.fail detail
    in
    Alcotest.(check int) (answer ^ ": one claim helper attempt") 1
      (List.length (List.filter (String.equal "run --rm --name") calls));
    (match result with
     | Error detail ->
       let expected = if accepted then "microvm_build_volume_probe_failed"
         else "microvm_volume_claim_unconfirmed" in
       Alcotest.(check bool) (answer ^ ": expected stop") true
         (Astring.String.is_infix ~affix:expected detail)
     | Ok () -> Alcotest.fail "fixture must stop at the claim or build probe");
    Alcotest.(check bool) (answer ^ ": build probe follows confirmed claim")
      accepted (List.mem build_probe calls);
    Alcotest.(check bool) (answer ^ ": the legacy build volume is not touched") false
      (List.exists (fun call -> Astring.String.is_infix ~affix:"masc-keeper-build-" call) calls);
    Alcotest.(check bool) (answer ^ ": no volume deletion") false
      (List.exists (String.starts_with ~prefix:"volume delete ") calls))
    [ "fail", false; "empty", false; "unknown", false; "added", true; "present", true ]
;;

let test_teardown_preserves_unowned_volume_helpers () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "trim-teardown-" in
  let cli = Filename.concat dir "container" in
  let log = Filename.concat dir "calls" in
  let marker = Filename.concat dir "helper-present" in
  let keeper_name = String.make 128 'a' in
  let trim = M.work_volume_trim_name ~keeper_name in
  let repair = M.volume_repair_name ~keeper_name in
  let previous_path = Sys.getenv "PATH" in
  let oc = open_out cli in
  Printf.fprintf oc {|#!/bin/sh
marker=%s
log=%s
trim=%s
repair=%s
printf '%%s\n' "$*" >> "$log"
case "$*" in
  "delete --force $trim"|"delete --force $repair") rm -f "$marker"; exit 0 ;;
  "list --all --format json")
    if [ -e "$marker" ]; then /bin/cat "$marker"; else printf '[]\n'; fi ;;
  inspect\ *) exit 1 ;;
  stop\ *|delete\ --force\ *) exit 0 ;;
  *) exit 99 ;;
esac
|} (Filename.quote marker) (Filename.quote log) (Filename.quote trim) (Filename.quote repair);
  close_out oc;
  Unix.chmod cli 0o755;
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    (* The real teardown also creates workspace state below this owned root. *)
    Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let config = Masc.Workspace.default_config dir in
  let guests = List.map (fun network_mode ->
    Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
      ~config ~keeper_name ~network_mode) Profile.all_network_modes in
  let teardown () =
    Masc.Keeper_turn_sandbox_runtime.teardown_keeper_sandbox_by_name
      ~timeout_sec:5. ~config ~keeper_name ~backend:Masc.Keeper_sandbox.Micro_vm
      ~microvm_backend:Backend.Apple_container ()
  in
  List.iter (fun name ->
    Out_channel.with_open_bin marker (fun out ->
      output_string out (Yojson.Safe.to_string (`List [`Assoc ["id", `String name]])));
    Out_channel.with_open_bin log (fun _ -> ());
    (match teardown () with
     | Error detail ->
       Alcotest.(check bool) "unknown helper owner is reported" true
         (Astring.String.is_infix ~affix:"microvm_volume_helper_ownership_unverified" detail)
     | Ok () -> Alcotest.fail "a present helper was reported absent");
    Alcotest.(check bool) "unowned helper is preserved" true (Sys.file_exists marker);
    let calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
    Alcotest.(check bool) "teardown reads complete inventory" true
      (List.mem "list --all --format json" calls);
    List.iter (fun guest -> Alcotest.(check bool) ("inspect " ^ guest) true
      (List.mem ("inspect " ^ guest) calls)) guests;
    Alcotest.(check bool) "neither absent guests nor helper receive effects" false
      (List.exists (fun call -> String.starts_with ~prefix:"stop " call
        || String.starts_with ~prefix:"delete " call) calls)) [ trim; repair ];
  Out_channel.with_open_bin marker (fun out -> output_string out "[{}]");
  Out_channel.with_open_bin log (fun _ -> ());
  (match teardown () with
   | Error detail ->
     Alcotest.(check bool) "malformed inventory also leaves guest teardown unknown" true
       (Astring.String.is_infix ~affix:"full guest inventory could not be read" detail)
   | Ok () -> Alcotest.fail "malformed helper inventory was accepted");
  let malformed_calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
  Alcotest.(check bool) "malformed inventory was read during guest preflight" true
    (List.mem "list --all --format json" malformed_calls
     && List.exists (String.starts_with ~prefix:"inspect ") malformed_calls);
  Alcotest.(check bool) "malformed inventory prevents all guest and helper effects" false
    (List.exists (fun call -> String.starts_with ~prefix:"stop " call
      || String.starts_with ~prefix:"delete " call) malformed_calls);
  Alcotest.(check bool) "malformed inventory fixture is preserved" true (Sys.file_exists marker);
  Sys.remove marker;
  (match teardown () with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "absent helpers refused teardown: %s" detail)
;;

(* The fixture CLI logs each call as its argv joined by spaces. Apple's stop
   carries [--time 0] (see [stop_argv_for]), so the logged stop line is not the
   bare [stop <guest>] the other runtimes log. *)
let apple_stop_call guest = "stop --time 0 " ^ guest

(* An unowned helper must not spare owned guests, while an unverified guest
   blocks the whole preflight before any guest or helper effect. *)
let test_teardown_removes_guests_despite_unowned_helper () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "trim-teardown-sweep-" in
  let cli = Filename.concat dir "container" in
  let log = Filename.concat dir "calls" in
  let stuck = Filename.concat dir "guest-stuck" in
  let guest_dir = Filename.concat dir "guests" in
  Unix.mkdir guest_dir 0o700;
  let keeper_name = "trim-teardown-sweep" in
  let config = Masc.Workspace.default_config dir in
  let guests = List.map (fun mode -> mode,
    Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name ~network_mode:mode)
    Profile.all_network_modes in
  let first, second = match guests with
    | first :: second :: _ -> first, second
    | _ -> Alcotest.fail "fixture needs at least two network modes" in
  let stuck_guest = snd first in
  let path guest = Filename.concat guest_dir (guest ^ ".json") in
  let write_guest (network_mode, guest) ~base_path ~state =
    let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path ~keeper_name
      ~container_kind:M.keeper_vm_container_kind
      ~network_label:(Profile.network_mode_to_string network_mode)
      @ [M.microvm_backend_label_key, Backend.to_string Backend.Apple_container] in
    let inspect = match fake_apple_guest_inspect ~container_name:guest ~labels with
      | `List [`Assoc fields] -> `List [`Assoc
          (("status", `Assoc ["state", `String state]) :: List.remove_assoc "status" fields)]
      | _ -> Alcotest.fail "fixture inspect shape" in
    Out_channel.with_open_bin (path guest) (fun out ->
      output_string out (Yojson.Safe.to_string inspect)) in
  let trim = M.work_volume_trim_name ~keeper_name in
  let previous_path = Sys.getenv "PATH" in
  let oc = open_out cli in
  Printf.fprintf oc {|#!/bin/sh
log=%s
trim=%s
stuck_guest=%s
stuck=%s
guest_dir=%s
printf '%%s\n' "$*" >> "$log"
case "$*" in
  "list --all --format json")
    printf '[{"id":"%%s"}' "$trim"
    for file in "$guest_dir"/*.json; do
      [ -f "$file" ] || continue
      name=${file##*/}; name=${name%%.json}
      printf ',{"id":"%%s"}' "$name"
    done
    printf ']\n' ;;
  inspect\ *)
    if [ -f "$guest_dir/$2.json" ]; then /bin/cat "$guest_dir/$2.json"; else exit 1; fi ;;
  stop\ *) exit 0 ;;
  delete\ --force\ *)
    if [ "$3" = "$stuck_guest" ] && [ -e "$stuck" ]; then exit 0; fi
    /bin/rm -f "$guest_dir/$3.json" ;;
  *) exit 99 ;;
esac
|} (Filename.quote log) (Filename.quote trim) (Filename.quote stuck_guest)
    (Filename.quote stuck) (Filename.quote guest_dir);
  close_out oc;
  Unix.chmod cli 0o755;
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    (* The real teardown also creates workspace state below this owned root. *)
    Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let teardown () =
    Turn.teardown_keeper_sandbox_by_name
      ~timeout_sec:5. ~config ~keeper_name ~backend:Masc.Keeper_sandbox.Micro_vm
      ~microvm_backend:Backend.Apple_container ()
  in
  let calls () =
    In_channel.with_open_bin log In_channel.input_all
    |> String.split_on_char '\n'
  in
  let attempted lines name =
    List.mem (apple_stop_call name) lines && List.mem ("delete --force " ^ name) lines
  in
  let other_base = Filename.concat dir "other-workspace" in
  Unix.mkdir other_base 0o700;
  initialize_fixture_shim ~base:dir;
  initialize_fixture_shim ~base:other_base;
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  let verify base_path backend = Masc.Keeper_microvm_shim_readiness.verify
      ~fs ~base_path ~backend ~guest_name:stuck_guest in
  List.iter (fun base_path ->
    Turn.For_testing_microvm.mark_microvm_work_root_ready
      ~base_path ~backend:Backend.Apple_container ~container_name:stuck_guest;
    match verify base_path Backend.Apple_container with
    | Ok () -> ()
    | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error))
    [dir; other_base];
  Turn.For_testing_microvm.mark_microvm_work_root_ready
    ~base_path:dir ~backend:Backend.Nerdctl_kata ~container_name:stuck_guest;
  (match verify dir Backend.Nerdctl_kata with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error));
  write_guest first ~base_path:dir ~state:"running";
  write_guest second ~base_path:dir ~state:"stopped";
  (match teardown () with
   | Error detail ->
     Alcotest.(check bool) "helper uncertainty surfaces when guests are removed" true
       (Astring.String.is_infix ~affix:"microvm_volume_helper_ownership_unverified" detail)
     | Ok () -> Alcotest.fail "an unowned helper was reported absent");
  let first_calls = calls () in
  List.iter (fun (_, guest) ->
    Alcotest.(check bool) ("owned guest is stopped and deleted: " ^ guest) true
      (attempted first_calls guest);
    Alcotest.(check bool) "deleted guest is absent" false (Sys.file_exists (path guest)))
    [first; second];
  List.iter (fun (_, guest) ->
    if guest <> snd first && guest <> snd second then (
      Alcotest.(check bool) ("absent guest inspected: " ^ guest) true
        (List.mem ("inspect " ^ guest) first_calls);
      Alcotest.(check bool) "absent guest is never stopped" false
        (List.mem (apple_stop_call guest) first_calls);
      Alcotest.(check bool) "absent guest is never deleted" false
        (List.mem ("delete --force " ^ guest) first_calls))) guests;
  Alcotest.(check bool) "unowned helper is not deleted" false
    (List.mem ("delete --force " ^ trim) first_calls);
  List.iter (fun base_path ->
    Alcotest.(check bool) "deletion clears every colliding Apple work root" false
      (Turn.For_testing_microvm.microvm_work_root_ready
        ~base_path ~backend:Backend.Apple_container ~container_name:stuck_guest);
    let binary = Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path) M.shim_binary_name in
    Unix.chmod binary 0o600;
    Alcotest.(check bool) "deletion clears every colliding Apple shim" true
      (Result.is_error (verify base_path Backend.Apple_container));
    Unix.chmod binary 0o700) [dir; other_base];
  Alcotest.(check bool) "deletion preserves same-name Kata work root" true
    (Turn.For_testing_microvm.microvm_work_root_ready
      ~base_path:dir ~backend:Backend.Nerdctl_kata ~container_name:stuck_guest);
  let binary = Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path:dir) M.shim_binary_name in
  Unix.chmod binary 0o600;
  Alcotest.(check bool) "deletion preserves same-name Kata shim" true
    (Result.is_ok (verify dir Backend.Nerdctl_kata));
  Unix.chmod binary 0o700;
  write_guest first ~base_path:dir ~state:"running";
  close_out (open_out stuck);
  close_out (open_out log);
  (match teardown () with
   | Error detail ->
     Alcotest.(check bool) "guest failure wins over the helper observation" true
       (Astring.String.is_infix ~affix:"microvm_teardown_failed" detail)
   | Ok () -> Alcotest.fail "a stuck guest was reported as removed");
  Alcotest.(check bool) "stuck guest evidence remains after failed teardown" true
    (Sys.file_exists stuck);
  let second_calls = calls () in
  Alcotest.(check bool) "teardown requested full inventory before reporting presence" true
    (List.mem "list --all --format json" second_calls);
  Alcotest.(check bool) "owned stuck guest is actually stopped and deleted" true
    (attempted second_calls stuck_guest);
  List.iter (fun (_, guest) ->
    if guest <> stuck_guest then (
      Alcotest.(check bool) ("other mode inspected: " ^ guest) true
        (List.mem ("inspect " ^ guest) second_calls);
      Alcotest.(check bool) "absent mode has no stop or delete" false
        (List.mem (apple_stop_call guest) second_calls || List.mem ("delete --force " ^ guest) second_calls))) guests;
  Sys.remove stuck;
  Sys.remove (path stuck_guest);
  List.iter (fun (kind, make_bad, prefix) ->
    write_guest first ~base_path:dir ~state:"running";
    make_bad ();
    let first_bytes = In_channel.with_open_bin (path (snd first)) In_channel.input_all in
    let bad_bytes = In_channel.with_open_bin (path (snd second)) In_channel.input_all in
    close_out (open_out log);
    (match teardown () with
     | Error detail -> Alcotest.(check bool) (kind ^ " refusal") true
         (Astring.String.is_infix ~affix:prefix detail)
     | Ok () -> Alcotest.failf "%s guest was accepted" kind);
    let observed = calls () in
    Alcotest.(check bool) (kind ^ " guest was inspected") true
      (List.mem ("inspect " ^ snd second) observed);
    Alcotest.(check bool) (kind ^ " preflight has no stop or delete") false
      (List.exists (fun call -> String.starts_with ~prefix:"stop " call
        || String.starts_with ~prefix:"delete " call) observed);
    Alcotest.(check string) "owned guest bytes survive preflight refusal" first_bytes
      (In_channel.with_open_bin (path (snd first)) In_channel.input_all);
    Alcotest.(check string) (kind ^ " guest bytes survive") bad_bytes
      (In_channel.with_open_bin (path (snd second)) In_channel.input_all);
    Sys.remove (path (snd first)); Sys.remove (path (snd second)))
    [ "foreign", (fun () -> write_guest second ~base_path:(dir ^ "-foreign") ~state:"running"),
        "microvm_guest_ownership_unverified";
      "malformed", (fun () -> Out_channel.with_open_bin (path (snd second))
        (fun out -> output_string out (Yojson.Safe.to_string
          (`List [`Assoc ["id", `String (snd second); "status", `Assoc ["state", `String "running"]]])))),
        "container inspect: invalid or missing configuration" ]
;;

(* Drive the real boot entrypoint on the process-bound Nerdctl lane while
   the CLI refuses to release a volume owner. No image, volume or trim
   operation may start on that uncertainty. *)
let test_boot_confirms_previous_guests_absent_before_provisioning () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  List.iter (fun (previous_mode, removal) ->
    let context = Eio_context.snapshot_state () in
    let dir = temp_dir "microvm-volume-owner-" in
    let cli = Filename.concat dir "nerdctl" in
    let removed = Filename.concat dir "delete-attempted" in
    let provisioned = Filename.concat dir "provisioning-attempted" in
    let config = Masc.Workspace.default_config dir in
    let meta =
      { (microvm_meta ~name:"volume-owner") with
        microvm_backend = Some Backend.Nerdctl_kata } in
    let guest = Turn.For_testing_microvm.microvm_container_name
        ~config ~keeper_name:meta.name ~network_mode:previous_mode in
    let state = match previous_mode with
      | Profile.Network_none -> "false"
      | Network_inherit | Network_policy -> "true" in
    let removal_label = match removal with
      | `Remains -> "remains" | `Unknown -> "unknown" | `Absent -> "absent" in
    Out_channel.with_open_bin cli (fun channel ->
      Printf.fprintf channel {|#!/bin/sh
guest=%s
removed=%s
provisioned=%s
state=%s
removal=%s
case "$1" in
  stop) exit 0 ;;
  rm)
    if [ "$3" = "$guest" ]; then : > "$removed"; fi
    exit 0 ;;
  inspect)
    # nerdctl inspect --mode dockercompat --format {{json .State.Running}} NAME
    if [ "$6" = "$guest" ]; then
      if [ -e "$removed" ] && [ "$removal" != remains ]; then exit 1; fi
      printf '%%s\n' "$state"; exit 0
    fi
    exit 1 ;;
  ps)
    # The post-delete absence check reads the inventory only after a failed
    # inspect; nerdctl rows carry no state, so the fixture answers either an
    # empty listing (absent) or no answer at all (unknown).
    if [ -e "$removed" ] && [ "$removal" = unknown ]; then exit 2; fi
    exit 0 ;;
  image|volume|run) : > "$provisioned"; exit 2 ;;
  *) exit 99 ;;
esac
|} (Filename.quote guest) (Filename.quote removed) (Filename.quote provisioned)
        (Filename.quote state) (Filename.quote removal_label));
    Unix.chmod cli 0o755;
    let previous_path = Sys.getenv "PATH" in
    Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
    Fun.protect ~finally:(fun () ->
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      Fs_compat.remove_tree dir)
    @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.set_switch sw;
    (* The shim is checked before any guest is removed (#52968). *)
    initialize_fixture_shim ~base:dir;
    let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
    (match Turn.microvm_remote_endpoint runtime with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "the fixture cannot boot a guest");
    Alcotest.(check bool) "the old guest removal was attempted" true
      (Sys.file_exists removed);
    Alcotest.(check bool) "only confirmed absence permits provisioning"
      (removal = `Absent) (Sys.file_exists provisioned))
    [ Profile.Network_none, `Remains; Profile.Network_none, `Unknown;
      Profile.Network_none, `Absent; Profile.Network_inherit, `Remains;
      Profile.Network_inherit, `Unknown; Profile.Network_inherit, `Absent ]
;;

let test_warm_adoption_does_not_remove_other_network_modes () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "microvm-warm-adoption-" in
  let cli = Filename.concat dir "nerdctl" in
  let log = Filename.concat dir "calls" in
  let running = Filename.concat dir "running" in
  let config = Masc.Workspace.default_config dir in
  let meta =
    { (microvm_meta ~name:"warm-adoption") with
      microvm_backend = Some Backend.Nerdctl_kata } in
  let guest = Turn.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:meta.name ~network_mode:Profile.Network_none in
  initialize_fixture_shim ~base:dir;
  Out_channel.with_open_bin cli (fun channel ->
    Printf.fprintf channel {|#!/bin/sh
guest=%s
running=%s
log=%s
printf '%%s\n' "$1" >> "$log"
case "$1" in
  stop) exit 0 ;;
  rm) [ "$3" != "$guest" ] || rm -f "$running"; exit 0 ;;
  inspect)
    # nerdctl inspect --mode dockercompat --format {{json .State.Running}} NAME
    if [ "$6" = "$guest" ] && [ -e "$running" ]; then
      printf 'true\n'; exit 0
    fi
    exit 1 ;;
  ps) exit 0 ;;
  image) printf '[{"Image":{"Name":"fixture:image","Target":{"digest":"sha256:0"}}}]\n' ;;
  volume)
    case "$2" in
      inspect)
        printf '[{"Name":"%%s","Mountpoint":"/var/lib/nerdctl/volumes/%%s/_data"}]\n' "$3" "$3" ;;
      *) exit 0 ;;
    esac ;;
  run)
    for argument in "$@"; do
      if [ "$argument" = -d ]; then : > "$running"; fi
    done ;;
  exec) printf 'mounted\n'; exit 0 ;;
  *) exit 99 ;;
esac
|} (Filename.quote guest) (Filename.quote running) (Filename.quote log));
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    Fs_compat.remove_tree dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let endpoint () =
    (* A fresh turn runtime must adopt the process-owned guest, rather than
       reusing the first runtime's already-Running shortcut. *)
    let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
    match Turn.microvm_remote_endpoint runtime with
    | Ok endpoint -> Masc.Keeper_sandbox_remote.name endpoint
    | Error detail -> Alcotest.failf "fixture guest unavailable: %s" detail
  in
  Alcotest.(check string) "first turn booted the guest" guest (endpoint ());
  Out_channel.with_open_bin log (fun _ -> ());
  Alcotest.(check string) "next turn adopts the same guest" guest (endpoint ());
  let calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
  Alcotest.(check bool) "adoption still checks the mounted work volume" true (List.mem "exec" calls);
  List.iter (fun operation ->
    Alcotest.(check bool) ("warm adoption does not " ^ operation) false (List.mem operation calls))
    ["stop"; "rm"; "image"; "volume"; "run"];
  match Turn.teardown_keeper_sandbox_by_name ~timeout_sec:5. ~config ~keeper_name:meta.name
      ~backend:Masc.Keeper_sandbox.Micro_vm ~microvm_backend:Backend.Nerdctl_kata () with
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail
;;

(* A refused fresh boot retains a sealed durable identity until a later
   authoritative absence cleanup. A new boot invalidates guest shim readiness. *)
let test_preboot_refusals_retain_durable_identity_and_recheck_shim () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  List.iter (fun policy_listing_fails ->
    let context = Eio_context.snapshot_state () in
    let dir = temp_dir "preboot-identity-" in
    let bin = Filename.concat dir "bin" in
    let base = Filename.concat dir "base" in
    List.iter (fun path -> Unix.mkdir path 0o755) [ bin; base ];
    let cli = Filename.concat bin "container" in
    let log = Filename.concat dir "calls" in
    let keeper_name = "preboot-identity" in
    let masc = Filename.concat base ".masc" in
    let microvm = Filename.concat masc "microvm" in
    let shim_dir = Filename.concat microvm "shim" in
    List.iter (fun path -> Unix.mkdir path 0o755) [ masc; microvm; shim_dir ];
    let shim = Filename.concat shim_dir M.shim_binary_name in
    let shim_contents = current_shim_fixture in
    Out_channel.with_open_bin shim (fun channel -> output_string channel shim_contents);
    Unix.chmod shim 0o755;
    (* The first request verifies the current guest generation before policy
       refuses the boot. A subsequent Boot must invalidate that verification. *)
    Out_channel.with_open_bin (Filename.concat shim_dir M.shim_sidecar_name)
      (fun channel -> output_string channel
        (Agent_core_sha256.hex shim_contents ^ "  masc-exec-shim\n"));
    (* Whole seconds round-trip through utimes on both Linux and macOS. *)
    let timestamp = floor (Unix.stat shim).Unix.st_mtime in
    Unix.utimes shim timestamp timestamp;
    let original_shim = Unix.stat shim in
    Out_channel.with_open_bin cli (fun channel ->
      Printf.fprintf channel {|#!/bin/sh
log=%s
listing_fails=%s
claims=%s
keeper=%s
printf '%%s\n' "$*" >> "$log"
case "$1" in
  stop|delete) exit 0 ;;
  inspect) exit 1 ;;
  image) printf '[{}]\n'; exit 0 ;;
  volume)
    case "$2" in
      inspect)
        case "$3" in
          "masc-keeper-work-$keeper"|"masc-keeper-build-$keeper") exit 0 ;;
          *) exit 1 ;;
        esac ;;
      list)
        printf '[{"id":"masc-keeper-work-%%s"},{"id":"masc-keeper-build-%%s"}]\n' "$keeper" "$keeper"
        exit 0 ;;
      create|delete) exit 0 ;;
      *) exit 99 ;;
    esac ;;
  list) printf '[]\n'; exit 0 ;;
  run)
    if [ "${2-}" = "--rm" ] && [ "${3-}" = "--name" ] && [ "${4-}" = "$claims" ]; then
      case "$*" in
        *'{"claims":'*) printf '{"claims":null,"left":[]}\n' ;;
        *) printf 'added\n' ;;
      esac
      exit 0
    fi
    exit 99 ;;
  network)
    case "$2" in
      list) printf '[]\n'; exit "$listing_fails" ;;
      create) exit 0 ;;
      inspect) printf '[{"status":{"ipv4Gateway":"192.0.2.1"}}]\n'; exit 0 ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
|} (Filename.quote log) (if policy_listing_fails then "1" else "0")
        (Filename.quote (M.volume_claim_helper_name ~keeper_name))
        (Filename.quote keeper_name));
    Unix.chmod cli 0o755;
    let previous_path = Sys.getenv "PATH" in
    Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
    Fun.protect ~finally:(fun () ->
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      remove_snapshot_fixture dir)
    @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.set_switch sw;
    let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
    (match Masc.Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error));
    let config = Masc.Workspace.default_config base in
    let meta = { (microvm_meta ~name:keeper_name) with network_mode = Profile.Network_policy } in
    let runtime = Turn.create ~config ~meta ~image:(Ok "trim-fixture")
      ~network_mode:Profile.Network_policy () in
    let expected = if policy_listing_fails then "microvm_policy_network_unreadable"
      else "microvm_policy_proxy_unknown" in
    (match Turn.microvm_remote_endpoint ~timeout_sec:5. runtime with
     | Error detail ->
       Alcotest.(check bool) "reached the intended pre-boot refusal" true
         (Astring.String.is_infix ~affix:expected detail)
     | Ok _ -> Alcotest.fail "a refused policy boot returned an endpoint");
    let snapshot_path = Masc.Keeper_microvm_github_identity.host_path ~base_path:base ~keeper_name
        ~backend:Backend.Apple_container ~network_mode:Profile.Network_policy in
    Alcotest.(check int) "pre-boot failure leaves the immutable snapshot sealed"
      0o500 (Unix.lstat snapshot_path).Unix.st_perm;
    let calls = In_channel.with_open_bin log In_channel.input_all
      |> String.split_on_char '\n' in
    Alcotest.(check bool) "policy lookup ran after durable snapshot publication" true
      (List.mem "network list --format json" calls);
    let runs = List.filter (String.starts_with ~prefix:"run ") calls in
    let claim_prefix = "run --rm --name " ^ M.volume_claim_helper_name ~keeper_name ^ " " in
    Alcotest.(check int) "the claims helper reads and adds before the policy refusal" 2
      (List.length runs);
    Alcotest.(check bool) "the started helper is the claims helper" true
      (List.for_all (String.starts_with ~prefix:claim_prefix) runs);
    Alcotest.(check bool) "current volume source was actually requested" true
      (List.mem ("volume inspect masc-keeper-work-" ^ keeper_name) calls);
    (* Rewrite the same inode with equal-length bytes and restore its mtime.
       A fresh runtime drives the real boot entry again, not just the hash
       helper; neither branch may admit this changed shim to a guest. *)
    Out_channel.with_open_bin shim (fun channel -> output_string channel
      ("#!/bin/sh\nexit 1\n# " ^ this_source_declaration ^ "\n"));
    Unix.utimes shim original_shim.Unix.st_atime original_shim.Unix.st_mtime;
    let changed_shim = Unix.stat shim in
    Alcotest.(check bool) "device/inode/size/mtime are unchanged" true
      (original_shim.Unix.st_dev = changed_shim.Unix.st_dev
       && original_shim.Unix.st_ino = changed_shim.Unix.st_ino
       && original_shim.Unix.st_size = changed_shim.Unix.st_size
       && original_shim.Unix.st_mtime = changed_shim.Unix.st_mtime);
    let retry = Turn.create ~config ~meta ~image:(Ok "trim-fixture")
      ~network_mode:Profile.Network_policy () in
    (match Turn.microvm_remote_endpoint ~timeout_sec:5. retry with
     | Error detail ->
       Alcotest.(check bool) "next boot refuses the rewritten shim before networking" true
         (Astring.String.is_infix ~affix:(Masc.Keeper_microvm_shim_readiness.error_message
           (Masc.Keeper_microvm_shim_readiness.Verification_failed
              (Masc.Keeper_microvm_shim_readiness.Sidecar_rejected "fixture"))) detail)
     | Ok _ -> Alcotest.fail "equal-metadata rewritten shim was admitted to a guest");
    let retry_calls = In_channel.with_open_bin log In_channel.input_all
      |> String.split_on_char '\n' in
    let retry_runs = List.filter (String.starts_with ~prefix:"run ") retry_calls in
    (* The retry observes the guest absent, which forgets the earlier
       verification, so the Boot arm reads the rewritten shim before it
       claims a volume (#52968): the log has only the first attempt's helpers. *)
    Alcotest.(check int) "the rejected shim is refused before the claims helper"
      (List.length runs) (List.length retry_runs);
    Alcotest.(check bool) "the rejected shim starts no guest or other helper" true
      (List.for_all (String.starts_with ~prefix:claim_prefix) retry_runs))
    [ true; false ]
;;

(* #52968. A running guest whose agent was built from another source is
   replaced by booting a new guest with the mounted shim. When that shim
   declares another source too, the new guest would be refused the same way, so the replacement is refused
   before the old guest is stopped: no stop, delete or run. Once the shim
   built from this source is mounted, the same request goes on to replace the
   guest. *)
let test_a_shim_of_another_source_refuses_the_replacement () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let module Ready = Masc.Keeper_microvm_shim_readiness in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "stale-relay-shim-" in
  let bin = Filename.concat dir "bin" in
  let base = Filename.concat dir "base" in
  List.iter (fun path -> Unix.mkdir path 0o755) [ bin; base ];
  let log = Filename.concat dir "calls" in
  let guest_file = Filename.concat dir "guest.json" in
  let keeper_name = "stale-relay-shim" in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:keeper_name in
  let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name
      ~network_mode:meta.network_mode in
  let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path:base ~keeper_name
      ~container_kind:M.keeper_vm_container_kind
      ~network_label:(Profile.network_mode_to_string meta.network_mode)
    @ [ M.microvm_backend_label_key, Backend.to_string Backend.Apple_container ] in
  Out_channel.with_open_bin guest_file (fun out ->
    output_string out (Yojson.Safe.to_string (fake_apple_guest_inspect ~container_name:guest ~labels)));
  let shim_dir = Config_dir_resolver.microvm_shim_dir ~base_path:base in
  Fs_compat.mkdir_p shim_dir;
  let shim = Filename.concat shim_dir M.shim_binary_name in
  let install contents =
    Out_channel.with_open_bin shim (fun out -> output_string out contents);
    Unix.chmod shim 0o755;
    Out_channel.with_open_bin (Filename.concat shim_dir M.shim_sidecar_name) (fun out ->
      output_string out
        (Agent_core_sha256.hex contents ^ "  masc-exec-shim-linux-arm64\n")) in
  (* A release shim of another source: verified by its sidecar. *)
  install other_source_shim_fixture;
  let cli = Filename.concat bin "container" in
  Out_channel.with_open_bin cli (fun out ->
    Printf.fprintf out {|#!/bin/sh
log=%s
guest=%s
guest_file=%s
printf '%%s\n' "$*" >> "$log"
case "$1" in
  list)
    if [ -f "$guest_file" ]; then printf '[{"id":"%%s"}]\n' "$guest"; else printf '[]\n'; fi ;;
  inspect)
    if [ "${2-}" = "$guest" ] && [ -f "$guest_file" ]; then /bin/cat "$guest_file"; else exit 1; fi ;;
  stop) exit 0 ;;
  delete) /bin/rm -f "$guest_file"; exit 0 ;;
  *) exit 99 ;;
esac
|} (Filename.quote log) (Filename.quote guest) (Filename.quote guest_file));
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
  (* The guest boots on the inherited network, so the server picks a resolver
     for it before it stops anything. Unless one is named here it copies the
     host's from /etc/resolv.conf, which on a Linux CI runner is the loopback
     stub of systemd-resolved. A guest cannot reach that, so the boot is
     refused before the old guest is stopped and the last assertion fails for
     a reason unrelated to the shim. A blank value is unset. *)
  let previous_dns = Option.value (Sys.getenv_opt "MASC_KEEPER_MICROVM_DNS") ~default:"" in
  Unix.putenv "MASC_KEEPER_MICROVM_DNS" "192.0.2.53";
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    Unix.putenv "MASC_KEEPER_MICROVM_DNS" previous_dns;
    remove_snapshot_fixture dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  (match Ready.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Ready.error_message error));
  let calls () = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
  let effects lines = List.filter (fun line ->
    List.exists (fun prefix -> String.starts_with ~prefix line) [ "stop "; "delete "; "run "; "volume " ])
    lines in
  let refusal = Ready.error_message
      (Ready.Verification_failed
         (Ready.Shim_from_other_source
            { shim = Source_identity.Declared other_source; server = Source_identity.current })) in
  let attempt () =
    Turn.microvm_remote_endpoint ~timeout_sec:5.
      (Turn.create ~config ~meta ~image:(Ok "fixture:image") ~network_mode:meta.network_mode ()) in
  (* Two turns: neither replaces the guest, so nothing repeats. *)
  List.iter (fun turn ->
    (match attempt () with
     | Error detail ->
       Alcotest.(check bool) (turn ^ " turn names the source refusal") true
         (Astring.String.is_infix ~affix:refusal detail)
     | Ok _ -> Alcotest.fail "a shim of another source was given an endpoint");
    Alcotest.(check (list string)) (turn ^ " turn stops, deletes or boots nothing") []
      (effects (calls ()));
    Alcotest.(check bool) (turn ^ " turn leaves the guest in place") true
      (Sys.file_exists guest_file))
    [ "first"; "second" ];
  install current_shim_fixture;
  (* Only the stop shows the replacement began, so the result is not checked.
     A failing run names the error the request ended with, because nothing
     else in the log does. *)
  let outcome = attempt () in
  let stopped = List.mem (apple_stop_call guest) (calls ()) in
  let why = match outcome with
    | Error detail when not stopped -> ": the request ended with " ^ detail
    | Error _ | Ok _ -> "" in
  Alcotest.(check bool) ("a current shim lets the replacement stop the old guest" ^ why) true
    stopped
;;

(* #52968, the process-bound runtimes. A boot on Nerdctl_kata or
   Microsandbox removes the guest it finds before provisioning reads the
   shim, so the shim is checked first: a stopped guest and a running one
   this process cannot adopt both stay where they are while the mounted shim
   declares another source. With the shim built from this source mounted, the same
   start goes on to stop the old guest. The Apple runtime is pinned by
   [test_a_shim_of_another_source_refuses_the_replacement]. *)
let test_a_shim_of_another_source_removes_no_process_bound_guest () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let module Ready = Masc.Keeper_microvm_shim_readiness in
  let case backend state =
    let label = Printf.sprintf "%s %s" (Backend.to_string backend) state in
    let context = Eio_context.snapshot_state () in
    let dir = temp_dir "stale-relay-process-bound-" in
    let bin = Filename.concat dir "bin" in
    let base = Filename.concat dir "base" in
    List.iter (fun path -> Unix.mkdir path 0o755) [ bin; base ];
    let log = Filename.concat dir "calls" in
    let keeper_name = "stale-relay-bound" in
    let config = Masc.Workspace.default_config base in
    let meta =
      { (microvm_meta ~name:keeper_name) with
        microvm_backend = Some backend; network_mode = Profile.Network_none } in
    let guest = Turn.For_testing_microvm.microvm_container_name ~config ~keeper_name
        ~network_mode:meta.network_mode in
    let shim_dir = Config_dir_resolver.microvm_shim_dir ~base_path:base in
    Fs_compat.mkdir_p shim_dir;
    let shim = Filename.concat shim_dir M.shim_binary_name in
    let install contents =
      Out_channel.with_open_bin shim (fun out -> output_string out contents);
      Unix.chmod shim 0o755;
      Out_channel.with_open_bin (Filename.concat shim_dir M.shim_sidecar_name) (fun out ->
        output_string out
          (Agent_core_sha256.hex contents ^ "  masc-exec-shim-linux-arm64\n")) in
    install other_source_shim_fixture;
    (* nerdctl inspect --mode dockercompat --format {{json .State.Running}} NAME
       answers a literal; msb inspect NAME --format json answers a status. *)
    let script = match backend with
      | Backend.Nerdctl_kata ->
        Printf.sprintf {|#!/bin/sh
printf '%%s\n' "$*" >> %s
case "$1" in
  inspect) if [ "$6" = %s ]; then printf '%%s\n' %s; exit 0; fi; exit 1 ;;
  ps) exit 0 ;;
  *) exit 2 ;;
esac
|} (Filename.quote log) (Filename.quote guest)
          (Filename.quote (if String.equal state "running" then "true" else "false"))
      | Backend.Microsandbox ->
        Printf.sprintf {|#!/bin/sh
printf '%%s\n' "$*" >> %s
case "$1" in
  inspect) if [ "$2" = %s ]; then printf '{"status":"%%s"}\n' %s; exit 0; fi; exit 1 ;;
  list) printf '[]\n'; exit 0 ;;
  *) exit 2 ;;
esac
|} (Filename.quote log) (Filename.quote guest) (Filename.quote state)
      | Backend.Apple_container | Backend.Firecracker ->
        Alcotest.fail "the guest-agent runtimes use a separate boot path" in
    let cli = Filename.concat bin (Backend.cli_name backend) in
    Out_channel.with_open_bin cli (fun out -> output_string out script);
    Unix.chmod cli 0o755;
    let previous_path = Sys.getenv "PATH" in
    Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
    Fun.protect ~finally:(fun () ->
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      remove_snapshot_fixture dir)
    @@ fun () ->
    Eio.Switch.run @@ fun sw ->
    Eio_context.set_switch sw;
    let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
    (match Ready.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Ready.error_message error));
    let calls () =
      if Sys.file_exists log
      then In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n'
      else [] in
    let effects lines = List.filter (fun line ->
      List.exists (fun prefix -> String.starts_with ~prefix line)
        [ "stop "; "rm "; "remove "; "run "; "volume "; "image "; "network " ])
      lines in
    let refusal = Ready.error_message
        (Ready.Verification_failed
           (Ready.Shim_from_other_source
              { shim = Source_identity.Declared other_source; server = Source_identity.current })) in
    let attempt () =
      Turn.microvm_remote_endpoint ~timeout_sec:5.
        (Turn.create ~config ~meta ~image:(Ok "fixture:image") ~network_mode:meta.network_mode ()) in
    (match attempt () with
     | Error detail ->
       Alcotest.(check bool) (label ^ ": the start names the source refusal") true
         (Astring.String.is_infix ~affix:refusal detail)
     | Ok _ -> Alcotest.fail (label ^ ": a shim of another source was given an endpoint"));
    Alcotest.(check (list string)) (label ^ ": nothing is stopped, removed or booted") []
      (effects (calls ()));
    install current_shim_fixture;
    ignore (attempt ());
    Alcotest.(check bool) (label ^ ": a current shim lets the boot stop the old guest") true
      (List.mem ("stop " ^ guest) (calls ())) in
  List.iter (fun backend -> List.iter (case backend) [ "stopped"; "running" ])
    [ Backend.Nerdctl_kata; Backend.Microsandbox ]
;;

let test_nerdctl_volume_ensure_confirms_persistent_identity () =
  with_eio_fs @@ fun () ->
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "nerdctl-volume-cli-" in
  let cli = Filename.concat dir "nerdctl" in
  let log = Filename.concat dir "calls" in
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (dir ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state context;
      Unix.putenv "PATH" previous_path;
      List.iter (fun p -> if Sys.file_exists p then Unix.unlink p) [cli; log];
      Unix.rmdir dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let run ~create_exit ~inspect_exit ~payload =
    let oc = open_out cli in
    Printf.fprintf oc
      "#!/bin/sh\nprintf '%%s\\n' \"$*\" >> %s\ncase \"$*\" in\n'volume create masc-keeper-work-fixture') exit %d;;\n'volume inspect masc-keeper-work-fixture') printf '%%s\\n' %s; exit %d;;\n*) exit 99;;\nesac\n"
      (Filename.quote log) create_exit (Filename.quote payload) inspect_exit;
    close_out oc;
    Unix.chmod cli 0o755;
    M.ensure_work_volume_for Masc.Keeper_microvm_backend.Nerdctl_kata
      ~volume_name:"masc-keeper-work-fixture" ~size:"256g" ~timeout_sec:5.0
  in
  let valid = {|[{"Name":"masc-keeper-work-fixture","Mountpoint":"/managed/fixture/_data"}]|} in
  for _ = 1 to 2 do
    match run ~create_exit:0 ~inspect_exit:0 ~payload:valid with
    | Ok `Ensured -> ()
    | _ -> Alcotest.fail "repeated ensure must confirm identity without claiming new creation"
  done;
  let ic = open_in log in
  let calls = In_channel.input_all ic in
  close_in ic;
  Alcotest.(check string) "only idempotent create and inspect, no size/list/remove"
    "volume create masc-keeper-work-fixture\nvolume inspect masc-keeper-work-fixture\nvolume create masc-keeper-work-fixture\nvolume inspect masc-keeper-work-fixture\n"
    calls;
  List.iter
    (fun payload ->
      match run ~create_exit:0 ~inspect_exit:0 ~payload with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "malformed or mismatched inspect must fail")
    [ "[]"; "not json"; {|[{"Name":"other","Mountpoint":"/managed/x"}]|}
    ; {|[{"Name":"masc-keeper-work-fixture","Mountpoint":"relative"}]|}
    ; {|[{"Name":"masc-keeper-work-fixture","Name":"other","Mountpoint":"/managed/x"}]|} ];
  List.iter
    (fun (create_exit, inspect_exit) ->
      match run ~create_exit ~inspect_exit ~payload:valid with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "CLI failure must not be read as an ensured volume")
    [1, 0; 0, 1]
;;

let test_work_volume_is_named_and_mounted_at_its_root () =
  Alcotest.(check string)
    "one work volume per keeper"
    "masc-keeper-work-lane-smith"
    (ok_exn (M.work_volume_name ~keeper_name:"lane-smith"));
  ignore (error_exn (M.work_volume_name ~keeper_name:"has space") : string);
  Alcotest.(check bool)
    "mounted at the guest work root"
    true
    (adjacent
       ~flag:"--volume"
       ~value:("masc-keeper-work-lane-smith:" ^ M.work_volume_guest_root)
       (M.work_volume_mount_args ~volume_name:"masc-keeper-work-lane-smith"));
  Alcotest.(check string)
    "keeper root sits on the volume"
    "/masc-work/lane-smith"
    (M.keeper_work_root ~keeper_name:"lane-smith")
;;

(* Two spellings of the same choice, the keeper TOML's and the
   shim request's, mapped in one place so they cannot drift. *)
let test_the_box_the_toml_names_is_the_box_the_shim_is_asked_for () =
  let mode run =
    Exec_ssh_protocol.mode_to_string
      (Masc.Keeper_sandbox_shell_ir_target.protocol_mode_of_run run)
  in
  Alcotest.(check string) "observe" "observe" (mode Profile.Observe);
  Alcotest.(check string) "guest_local" "guest_local" (mode Profile.Guest_local)
;;

(* The installer leaves a sha256 sidecar beside the shim, and
   the boot reads the pair. A matching pair is verified, a missing sidecar is
   a hand-built shim run unverified, and a binary that disagrees with its
   sidecar -- or a sidecar that is not a digest -- refuses the boot by name. *)
let test_the_shim_sidecar_decides_the_boot () =
  let dir = temp_dir "masc-shim-sidecar" in
  let binary = Filename.concat dir M.shim_binary_name in
  let sidecar = Filename.concat dir M.shim_sidecar_name in
  let write path content = ignore (Fs_compat.save_file_atomic path content) in
  let shim = "#!/bin/sh\necho shim\n# " ^ this_source_declaration ^ "\n" in
  write binary shim;
  let digest = Agent_core_sha256.hex shim in
  (match M.inspect_shim ~dir with
   | Ok { M.provenance = M.Shim_unverified; source = Source_identity.Declared declared } ->
     Alcotest.(check string) "the declared source" (Source_identity.to_string this_source)
       (Source_identity.to_string declared)
   | Ok _ -> Alcotest.fail "a hand-built current shim read as something else"
   | Error e -> Alcotest.fail e);
  write sidecar (digest ^ "  masc-exec-shim-linux-arm64\n");
  (match M.inspect_shim ~dir with
   | Ok { M.provenance = M.Shim_verified { sha256 }; source = _ } ->
     Alcotest.(check string) "the digest" digest sha256
   | Ok { M.provenance = M.Shim_unverified; _ } -> Alcotest.fail "a matching sidecar read as absent"
   | Error e -> Alcotest.fail e);
  write binary "#!/bin/sh\necho another shim\n";
  (match M.inspect_shim ~dir with
   | Error e ->
     Alcotest.(check bool) "named mismatch" true
       (String_util.contains_substring e "microvm_shim_hash_mismatch");
     Alcotest.(check bool) "carries the sidecar's digest" true
       (String_util.contains_substring e digest)
   | Ok _ -> Alcotest.fail "a binary that disagrees with its sidecar passed");
  write sidecar "not a digest\n";
  match M.inspect_shim ~dir with
  | Error e ->
    Alcotest.(check bool) "named invalid sidecar" true
      (String_util.contains_substring e "microvm_shim_sidecar_invalid")
  | Ok _ -> Alcotest.fail "a sidecar without a digest passed"
;;

(* A layout as the shipped catalog states one: only the catalog's readers
   make a layout. *)
let layout ~path ~read_roots =
  let list entries = "[" ^ String.concat ", " (List.map (Printf.sprintf "%S") entries) ^ "]" in
  let shipped =
    Printf.sprintf "[images.fixture]\npath = %s\nread_roots = %s\n" (list path) (list read_roots)
  in
  match Masc.Keeper_sandbox_image_catalog.shipped_layouts ~shipped with
  | Ok [ (_, layout) ] -> layout
  | Ok _ -> Alcotest.fail "the fixture catalog holds one image"
  | Error e -> Alcotest.fail (Masc.Keeper_sandbox_image_catalog.load_error_to_string e)
;;

let test_shim_travels_read_only_with_its_config () =
  let args =
    M.shim_mount_args ~host_dir:"/host/.masc/microvm/shim"
      ~config_host_dir:"/host/.masc/microvm/shim-config/ocaml"
  in
  Alcotest.(check bool) "shim dir is a read-only mount" true
    (adjacent ~flag:"--volume" ~value:("/host/.masc/microvm/shim:" ^ M.shim_guest_dir ^ ":ro") args);
  Alcotest.(check bool) "the image's config dir is a read-only mount of its own" true
    (adjacent ~flag:"--volume"
       ~value:("/host/.masc/microvm/shim-config/ocaml:" ^ M.shim_config_guest_dir ^ ":ro") args);
  Alcotest.(check string) "shim path" "/opt/masc-exec-shim/masc-exec-shim" M.shim_guest_path;
  Alcotest.(check string) "config path" "/opt/masc-exec-shim-config/masc-exec-shim.conf"
    M.shim_config_guest_path;
  (* The allowlist names the config env the endpoint injects: the shim drops
     request env it was not told to accept, and the guest was given the
     config mount, so the names that point at it must get through. The two
     roots are what the guest's Effect box opens besides the work root: the
     image's toolchain, read and run, and the build volume, written (RFC
     effect-mode-stays-inside-the-keeper-root D6). The PATH and the read
     roots are the image's catalog layout, so the config is the same on every
     host. *)
  let content =
    M.shim_config_content
      (layout
         ~path:[ "/home/opam/.opam/5.5/bin"; "/usr/local/bin"; "/usr/bin"; "/bin" ]
         ~read_roots:[ "/home/opam/.opam" ])
  in
  Alcotest.(check string) "the whole config for the ocaml layout"
    "remote_root=/masc-work\n\
     path=/home/opam/.opam/5.5/bin:/usr/local/bin:/usr/bin:/bin\n\
     env_allowlist=GIT_CONFIG_GLOBAL\n\
     read_roots=/home/opam/.opam\n\
     write_roots=/masc-build\n"
    content;
  let lines content = String.split_on_char '\n' content in
  Alcotest.(check bool) "and no scratch_root a v2 shim would refuse" false
    (List.exists (fun line -> String.starts_with ~prefix:"scratch_root=" line) (lines content));
  Alcotest.(check bool) "a layout with no read root writes no read_roots line" false
    (List.exists (fun line -> String.starts_with ~prefix:"read_roots=" line)
       (lines (M.shim_config_content (layout ~path:[ "/usr/bin"; "/bin" ] ~read_roots:[]))));
  (* The boot mounts the scratch at the shim's default scratch root: the
     same constant on both sides, so the box the shim builds has a place to
     write on the guest this argv boots. *)
  Alcotest.(check bool)
    "the boot mounts an in-memory scratch where the shim config points"
    true
    (adjacent ~flag:"--tmpfs" ~value:Backend.scratch_guest_root (argv ()))
;;

(* RFC guest-shim-config-follows-its-image D4: a guest mounts its own image's
   config directory, at the one guest path every image shares, so the config
   path its agent hands each request does not depend on the image. A Keeper
   with no image name, or a name that is not one directory, plans no guest. *)
let test_a_guest_mounts_its_own_images_shim_config () =
  let base_path = temp_dir "microvm_shim_config_plan_" in
  let config = Masc.Workspace.default_config base_path in
  let plan sandbox_image =
    let meta = { (microvm_meta ~name:"shim-config-plan") with sandbox_image } in
    let runtime = Masc.Keeper_turn_sandbox_runtime_record.create ~config ~meta ~image:(Ok "fixture:image") () in
    Masc.Keeper_turn_sandbox_runtime_start_failure.requested_apple_plan runtime ~image:"fixture:image"
      ~guest_size:(guest_size ~memory:"2g" ~cpus:4) ~identity_host_dir:(Filename.concat base_path "identity")
      ~environment:[] ~config_mount:None ~stable_labels:[]
  in
  let planned image =
    match plan (Some image) with
    | Error failure ->
      Alcotest.fail (Masc.Keeper_turn_sandbox_runtime_start_failure.microvm_start_failure_message failure)
    | Ok (plan : Masc.Keeper_microvm_boot_plan.t) ->
      let config_mounts =
        List.filter_map
          (function
            | Masc.Keeper_microvm_boot_plan.Host_dir { source; destination; read_only }
              when String.equal destination M.shim_config_guest_dir -> Some (source, read_only)
            | Masc.Keeper_microvm_boot_plan.Host_dir _ | Tmpfs _ | Named_volume _ -> None)
          plan.mounts
      in
      config_mounts, plan.environment
  in
  let base_mounts, base_environment = planned "base" in
  let ocaml_mounts, ocaml_environment = planned "ocaml" in
  Alcotest.(check (list (pair string bool))) "a base guest mounts base's config, read-only"
    [ M.shim_config_host_dir ~base_path ~image:"base", true ] base_mounts;
  Alcotest.(check (list (pair string bool))) "an ocaml guest mounts ocaml's config, read-only"
    [ M.shim_config_host_dir ~base_path ~image:"ocaml", true ] ocaml_mounts;
  Alcotest.(check (list (pair string string))) "both guests' requests name the same config path"
    base_environment ocaml_environment;
  List.iter
    (fun (label, sandbox_image) ->
       match plan sandbox_image with
       | Error failure ->
         Alcotest.(check bool) (label ^ " says why") true
           (Astring.String.is_infix ~affix:"microvm_shim_config_unnamed"
              (Masc.Keeper_turn_sandbox_runtime_start_failure.microvm_start_failure_message failure))
       | Ok _ -> Alcotest.fail (label ^ " planned a guest"))
    [ "no image name", None; "a name with a slash", Some "../base" ]
;;

(* Existence is proved by root's mkdir; use only by a write as the keeper's
   own uid. A tree imported under another uid passes [ls] and fails every
   Write, so the probe runs as that uid and names the owner on failure. *)
let test_keeper_work_root_write_probe_runs_as_the_keeper () =
  let argv =
    M.keeper_work_root_write_probe_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-vm-x" ~uid:502 ~gid:20 ~keeper_name:"lane-smith"
  in
  Alcotest.(check bool) "runs as the keeper's uid, not root" true
    (adjacent ~flag:"--user" ~value:"502:20" argv);
  Alcotest.(check bool) "targets the keeper root" true
    (String.equal (List.nth argv (List.length argv - 1)) "/masc-work/lane-smith");
  let script =
    match List.rev argv with
    | _root :: _name :: script :: "-c" :: "sh" :: _ -> script
    | _ -> Alcotest.fail "probe is not a sh -c script with the root as $1"
  in
  List.iter
    (fun needle ->
       Alcotest.(check bool) (needle ^ " is in the probe") true
         (Astring.String.is_infix ~affix:needle script))
    [ "mktemp"; "unlink"; "stat -c"; "owner=%u:%g"; "exit 1" ]
;;

let test_keeper_work_root_is_created_as_root_with_a_mode () =
  let argv =
    M.keeper_work_root_mkdir_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-vm-x" ~keeper_name:"lane-smith"
  in
  Alcotest.(check bool) "runs as root" true (adjacent ~flag:"--user" ~value:"0:0" argv);
  Alcotest.(check bool) "explicit mode" true (adjacent ~flag:"-m" ~value:"0777" argv);
  Alcotest.(check bool) "creates the keeper root" true (contains "/masc-work/lane-smith" argv)
;;

(* Boot invariant: the mkdir and the write probe above both pass
   against a writable rootfs directory, so they cannot catch a guest whose
   work volume is not mounted. Only /proc/mounts can. *)
let mounted_probe_script () =
  let argv =
    M.work_volume_mounted_probe_argv_for
      Backend.Apple_container
      ~container_name:"masc-keeper-vm-x"
  in
  match List.rev argv with
  | "/proc/mounts" :: pattern :: "masc-mount-probe" :: script :: "-c" :: "sh" :: _ ->
    argv, pattern, script
  | _ -> Alcotest.fail "probe does not run the guest mount observation script"
;;

let test_work_volume_mounted_probe_reads_proc_mounts () =
  let argv, pattern, _script = mounted_probe_script () in
  Alcotest.(check bool) "execs into the guest" true
    (adjacent ~flag:"exec" ~value:"--user" argv && contains "masc-keeper-vm-x" argv);
  Alcotest.(check bool) "runs as root" true (adjacent ~flag:"--user" ~value:"0:0" argv);
  (* The workdir is /, not the path under test: a probe that starts inside
     the would-be mountpoint would fail to exec on a guest missing the
     directory, reading as "not mounted" for the wrong reason. *)
  Alcotest.(check bool) "runs at the guest root" true (adjacent ~flag:"-w" ~value:"/" argv);
  (* The mountpoint field with its surrounding spaces, matched as a fixed
     string: an exact field match, so a prefix like /masc-work-stale cannot
     pass for the volume. *)
  Alcotest.(check string)
    "the pattern is the work root as a /proc/mounts mountpoint field"
    (Printf.sprintf " %s " M.work_volume_guest_root)
    pattern
;;

(* Run the guest's actual probe script against mount fixtures. A transport
   failure or incomplete response must not be mistaken for its missing-volume
   observation, even if it contains a partial missing marker. *)
let test_work_volume_mounted_probe_grep_against_fixture_mounts () =
  let _argv, pattern, script = mounted_probe_script () in
  let dir = temp_dir "microvm_mounts_fixture_" in
  let stdout_file = Filename.concat dir "stdout" in
  let stderr_file = Filename.concat dir "stderr" in
  let read path = In_channel.with_open_bin path In_channel.input_all in
  let run path =
    let code =
      Sys.command
        (Printf.sprintf "sh -c %s masc-mount-probe %s %s > %s 2> %s"
           (Filename.quote script) (Filename.quote pattern) (Filename.quote path)
           (Filename.quote stdout_file) (Filename.quote stderr_file))
    in
    let stdout = read stdout_file and stderr = read stderr_file in
    M.work_volume_mount_probe_of_result ~status:(Unix.WEXITED code) ~stdout ~stderr
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) @@ fun () ->
  let check_fixture name contents expected =
    let file = Filename.concat dir name in
    let oc = open_out file in
    output_string oc contents;
    close_out oc;
    match run file with
    | M.Work_volume_mounted -> Alcotest.(check bool) name expected true
    | M.Work_volume_not_mounted -> Alcotest.(check bool) name expected false
    | M.Work_volume_probe_unverified _ ->
      Alcotest.failf "%s did not produce its guest observation" name
  in
  check_fixture
    "the volume mounted is accepted"
    "/dev/vda / ext4 rw,relatime 0 0\nmasc-keeper-work-x /masc-work ext4 rw,relatime 0 0\n"
    true;
  check_fixture
    "no mount is refused"
    "/dev/vda / ext4 rw,relatime 0 0\n"
    false;
  check_fixture
    "a path prefix is not the mountpoint"
    "/dev/vdb /masc-workfoo ext4 rw,relatime 0 0\n"
    false;
  check_fixture
    "a submount alone is not the volume"
    "/dev/vdb /masc-work/lane-smith ext4 rw,relatime 0 0\n"
    false;
  (match run (Filename.concat dir "missing-file") with
   | M.Work_volume_probe_unverified _ -> ()
   | M.Work_volume_mounted | M.Work_volume_not_mounted ->
     Alcotest.fail "a failed /proc/mounts read claimed a mount state");
  let check_unverified status stdout =
    match M.work_volume_mount_probe_of_result ~status ~stdout ~stderr:"failure" with
    | M.Work_volume_probe_unverified _ -> ()
    | M.Work_volume_mounted | M.Work_volume_not_mounted ->
      Alcotest.fail "an incomplete probe claimed a mount state"
  in
  check_unverified Process_eio.timed_out_status "not_mounted\n";
  check_unverified (Unix.WEXITED 1) "";
  check_unverified (Unix.WSIGNALED Sys.sigterm) "mounted\n";
  check_unverified (Unix.WEXITED 0) "";
  check_unverified (Unix.WEXITED 0) "not_mounted\nunexpected output\n"
;;

let test_work_volume_admission_keeps_failed_probes_unverified () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm-mount-admission-" in
  let bin = Filename.concat base "bin" in
  Unix.mkdir bin 0o700;
  let mode = Filename.concat base "mode" in
  let calls = Filename.concat base "calls" in
  let cli = Filename.concat bin "container" in
  let write path contents =
    Out_channel.with_open_bin path (fun out -> output_string out contents)
  in
  write calls "";
  write cli
    (Printf.sprintf {|#!/bin/sh
printf '%%s\n' "$*" >> %s
case "$(/bin/cat %s)" in
  mounted) printf 'mounted\n' ;;
  missing) printf 'not_mounted\n' ;;
  transport_failure) printf 'container unavailable\n' >&2; exit 1 ;;
  timeout) printf 'not_mounted\n'; exec /bin/sleep 5 ;;
  malformed) printf 'unknown\n' ;;
  *) exit 2 ;;
esac
|} (Filename.quote calls) (Filename.quote mode));
  Unix.chmod cli 0o700;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () -> Unix.putenv "PATH" previous_path; remove_snapshot_fixture base)
  @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:"lane-smith" in
  let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
  let probe ~timeout_sec outcome =
    write mode outcome;
    Turn.For_testing_microvm.ensure_work_volume_mounted ~timeout_sec runtime
      ~backend:Backend.Apple_container ~container_name:"guest-x"
  in
  let require_error ~label ~prefix = function
    | Ok () -> Alcotest.failf "%s unexpectedly admitted the guest" label
    | Error detail ->
      Alcotest.(check bool) label true (String.starts_with ~prefix detail)
  in
  (match probe ~timeout_sec:5. "mounted" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "mounted guest was refused: %s" detail);
  require_error ~label:"explicit missing mount" ~prefix:"microvm_work_volume_not_mounted:"
    (probe ~timeout_sec:5. "missing");
  List.iter
    (fun (outcome, timeout_sec) ->
       require_error ~label:outcome ~prefix:"microvm_work_volume_probe_unverified:"
         (probe ~timeout_sec outcome))
    [ "transport_failure", 5.; "malformed", 5.; "timeout", 0.2 ];
  let commands =
    In_channel.with_open_bin calls In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal line ""))
  in
  Alcotest.(check int) "each admission uses exactly one probe" 5 (List.length commands);
  Alcotest.(check bool) "admission never removes or recreates the guest" true
    (List.for_all (String.starts_with ~prefix:"exec ") commands)
;;

(* The container CLI may fail before the guest runs the write probe, or after
   it creates a temporary file. Neither result proves a permissions failure. *)
let test_keeper_work_root_admission_keeps_failed_probes_unverified () =
  let previous_fs = Fs_compat.get_fs_opt () in
  Fun.protect
    ~finally:(fun () ->
      match previous_fs with
      | Some fs -> Fs_compat.set_fs fs
      | None -> Fs_compat.clear_fs ())
  @@ fun () ->
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm-work-root-admission-" in
  let bin = Filename.concat base "bin" in
  Unix.mkdir bin 0o700;
  let mode = Filename.concat base "mode" in
  let calls = Filename.concat base "calls" in
  let cli = Filename.concat bin "container" in
  let write path contents =
    Out_channel.with_open_bin path (fun out -> output_string out contents)
  in
  write calls "";
  write cli
    (Printf.sprintf {|#!/bin/sh
printf '%%s\n' "$*" >> %s
case "$*" in
  *masc-mount-probe*) printf 'mounted\n' ;;
  *masc-probe*)
    case "$(/bin/cat %s)" in
      success) exit 0 ;;
      empty_failure) exit 1 ;;
      exit_124) exit 124 ;;
      with_stderr) printf 'fixture transport failed\n' >&2; exit 7 ;;
      signal) kill -TERM "$$" ;;
      timeout) exec /bin/sleep 5 ;;
      *) exit 2 ;;
    esac ;;
  *' mkdir -p -m '*) exit 0 ;;
  *) exit 3 ;;
esac
|} (Filename.quote calls) (Filename.quote mode));
  Unix.chmod cli 0o700;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" previous_path;
      remove_snapshot_fixture base)
  @@ fun () ->
  Masc_test_deps.with_workspace base @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:"lane-smith" in
  let runtime = Turn.For_testing.create_minimal ~config ~meta ~state:Turn.Not_started in
  let read_calls () =
    In_channel.with_open_bin calls In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal line ""))
  in
  let probe ~timeout_sec outcome =
    write mode outcome;
    let before = List.length (read_calls ()) in
    let result =
      Turn.For_testing_microvm.ensure_keeper_work_root ~timeout_sec runtime
        ~backend:Backend.Apple_container ~container_name:"guest-x"
    in
    let commands = List.drop before (read_calls ()) in
    Alcotest.(check int) (outcome ^ " calls mount, mkdir and probe once") 3
      (List.length commands);
    List.iter2
      (fun needle command ->
        Alcotest.(check bool) (outcome ^ " runs " ^ needle) true
          (String.starts_with ~prefix:"exec " command
           && Astring.String.is_infix ~affix:needle command))
      [ "masc-mount-probe"; "mkdir -p -m"; "masc-probe" ] commands;
    result
  in
  (match probe ~timeout_sec:5. "success" with
   | Ok () -> ()
   | Error detail -> Alcotest.failf "successful probe was refused: %s" detail);
  List.iter
    (fun (outcome, timeout_sec, status) ->
      match probe ~timeout_sec outcome with
      | Ok () -> Alcotest.failf "%s unexpectedly admitted the guest" outcome
      | Error detail ->
        Alcotest.(check bool) (outcome ^ " remains unverified") true
          (String.starts_with ~prefix:"microvm_keeper_work_root_probe_unverified:" detail);
        Alcotest.(check bool) (outcome ^ " preserves process status") true
          (Astring.String.is_infix ~affix:status detail);
        Alcotest.(check bool) (outcome ^ " does not assert a permissions failure") false
          (Astring.String.is_infix ~affix:"not_writable" detail);
        if String.equal outcome "with_stderr" then
          Alcotest.(check bool) "available probe output is retained" true
            (Astring.String.is_infix ~affix:"fixture transport failed" detail))
    [ "empty_failure", 5., "exit=1"
    ; "exit_124", 5., "exit=124"
    ; "with_stderr", 5., "exit=7"
    ; "signal", 5., "signal="
    ; "timeout", 1.5, "exit=124"
    ];
  Alcotest.(check int) "all admissions use exactly three commands" 18
    (List.length (read_calls ()))
;;

(* The running guest as a remote endpoint: each request goes to the agent
   socket the guest publishes, the shim it names is the mounted one, and the
   identity it injects is the snapshot the guest already mounts. A guest that
   does not publish the agent is refused. *)
let test_running_guest_is_a_remote_endpoint () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm_remote_endpoint_" in
  Fun.protect ~finally:(fun () -> remove_snapshot_fixture base) @@ fun () ->
  with_fake_apple_inventory ~base @@ fun ~listing:_ ~calls:_ ->
  initialize_fixture_shim ~base;
  (* A config root on the host means the guest was booted with the config
     mount, so the endpoint must name it to every request. *)
  List.iter
    (fun dir -> try Sys.mkdir dir 0o700 with Sys_error _ -> ())
    [ Filename.concat base ".masc"; Filename.concat base ".masc/config" ];
  let config = Masc.Workspace.default_config base in
  let meta = { (microvm_meta ~name:"lane-smith") with network_mode = Profile.Network_none } in
  let snapshot = publish_fixture_identity ~config ~meta ~replace:false in
  let snapshot_path = Masc.Keeper_microvm_github_identity.path snapshot in
  let container_name = Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:meta.name ~network_mode:meta.network_mode in
  let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path:base ~keeper_name:meta.name
      ~container_kind:M.keeper_vm_container_kind ~network_label:"none"
    @ [ M.microvm_backend_label_key, Backend.to_string Backend.Apple_container ] in
  let host_socket =
    Masc.Keeper_microvm_agent_socket.host_path ~base_path:base ~guest_name:container_name
  in
  let write_inspect ~published_sockets =
    Out_channel.with_open_bin (Filename.concat base "guest-inspect.json") (fun output ->
      output_string output (Yojson.Safe.to_string
        (fake_apple_guest_inspect_publishing ~published_sockets ~container_name ~labels)))
  in
  let runtime =
    Masc.Keeper_turn_sandbox_runtime.For_testing.create_minimal
      ~config ~meta ~state:(Running { container_name })
  in
  write_inspect ~published_sockets:[];
  (match
     Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint_of_running
       runtime ~container_name
   with
   | Ok _ -> Alcotest.fail "a guest without the agent's socket must not become an endpoint"
   | Error message ->
     Alcotest.(check bool) "the missing agent is named" true
       (String.starts_with ~prefix:"microvm_agent_not_published:" message));
  write_inspect
    ~published_sockets:[ host_socket, Masc.Keeper_microvm_agent_socket.guest_path ];
  match
    Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint_of_running
      runtime ~container_name
  with
  | Error message -> Alcotest.fail message
  | Ok endpoint ->
    (match Masc.Keeper_sandbox_remote.carrier endpoint with
     | Masc.Keeper_sandbox_remote.Guest_agent { host_socket = reached; expected; connection } ->
       Alcotest.(check bool) "Apple uses its published socket" true
         (connection = Masc.Keeper_guest_socket.Published_socket);
       Alcotest.(check string) "reaches the socket the guest publishes" host_socket reached;
       (* [create_minimal] runs as 0:0, so this is the runtime's own pair
          the agent's hello must report rather than a value the endpoint
          invented. *)
       Alcotest.(check (pair int int)) "expects the runtime's uid:gid" (0, 0)
         (expected.uid, expected.gid)
     | Masc.Keeper_sandbox_remote.Local_process _ | Masc.Keeper_sandbox_remote.Ssh_client _ ->
       Alcotest.fail "an Apple guest is reached through its agent, not an exec");
    Alcotest.(check string) "keeper root is on the work volume" "/masc-work/lane-smith"
      (Masc.Keeper_sandbox_remote.workspace_root endpoint);
    Alcotest.(check string) "endpoint is named after the guest" container_name
      (Masc.Keeper_sandbox_remote.name endpoint);
    let injected = Masc.Keeper_sandbox_remote.injected_env endpoint in
    Alcotest.(check (option string))
      "an unconfigured keeper does not point GIT_CONFIG_GLOBAL at a missing gitconfig"
      None
      (List.assoc_opt "GIT_CONFIG_GLOBAL" injected);
    Alcotest.(check bool) "the lane's own env still leads" true
      (List.mem_assoc "GH_CONFIG_DIR" injected);
    Alcotest.(check (option string)) "commits carry the keeper as author"
      (Some "lane-smith")
      (List.assoc_opt "GIT_AUTHOR_NAME" injected);
    Alcotest.(check (option string)) "commits carry the keeper as committer"
      (Some "lane-smith")
      (List.assoc_opt "GIT_COMMITTER_NAME" injected);
    Fs_compat.mkdir_p (Masc.Workspace.keepers_runtime_dir config);
    let host_gh_dir =
      match
        Masc.Keeper_github_identity.ensure_config_dir
          ~config
          ~keeper_name:"lane-smith"
      with
      | Error message -> Alcotest.fail message
      | Ok dir -> dir
    in
    let hosts_path = Filename.concat host_gh_dir "hosts.yml" in
    Out_channel.with_open_bin hosts_path (fun channel ->
      output_string channel "github.com:\n  oauth_token: gho_fixture\n");
    Unix.chmod hosts_path 0o600;
    (match Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint_of_running runtime ~container_name with
     | Error message -> Alcotest.fail message
     | Ok unchanged ->
       Alcotest.(check (option string)) "attached identity still comes from the mounted empty snapshot"
         None (List.assoc_opt "GIT_CONFIG_GLOBAL" (Masc.Keeper_sandbox_remote.injected_env unchanged)));
    Alcotest.(check int) "central login did not mutate the immutable empty snapshot"
      0 (Array.length (Sys.readdir snapshot_path));
    ignore (publish_fixture_identity ~config ~meta ~replace:true);
    (match
       Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint_of_running
         runtime ~container_name
     with
     | Error message -> Alcotest.fail message
     | Ok configured_endpoint ->
       let configured_injected =
         Masc.Keeper_sandbox_remote.injected_env configured_endpoint
       in
       Alcotest.(check (option string))
         "git credential config is named by its env when GitHub identity is configured"
         (Some "/tmp/masc-runtime/.masc/keepers/lane-smith/github-cli/gitconfig")
         (List.assoc_opt "GIT_CONFIG_GLOBAL" configured_injected));
    (match Masc.Keeper_sandbox_remote.transport endpoint with
     | Masc.Keeper_sandbox_remote.Microvm
         { container_name = guest
         ; shim_path
         ; delivery = Masc.Keeper_sandbox_remote.Agent_socket { host_socket = carried; _ }
         } ->
       Alcotest.(check string) "the transport is this guest's" container_name guest;
       Alcotest.(check string) "names the mounted shim" M.shim_guest_path shim_path;
       Alcotest.(check string) "the transport carries the same socket" host_socket carried
     | Masc.Keeper_sandbox_remote.Microvm
         { delivery = Masc.Keeper_sandbox_remote.Exec_per_request _; _ }
     | Masc.Keeper_sandbox_remote.Openssh _ | Masc.Keeper_sandbox_remote.Docker_exec _ ->
       Alcotest.fail "an Apple guest keeps the agent transport");
    let docker =
      Masc.Keeper_turn_sandbox_runtime.For_testing.create_minimal
        ~config ~meta:(docker_meta ~name:"lane-smith") ~state:(Running { container_name })
    in
    (match
       Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint_of_running
         docker ~container_name
     with
     | Ok _ -> Alcotest.fail "a Docker keeper must not become a guest endpoint"
     | Error message ->
       Alcotest.(check bool) "refusal is named" true
         (String.starts_with ~prefix:"microvm_remote_endpoint_requires_microvm:" message))
;;

let test_shim_exec_prefix_for_microsandbox_probe_omits_stream () =
  let container_name = "masc-keeper-vm-msb-probe" in
  let remote_root = "/masc-work" in
  let shim_config_path = "/opt/masc-exec-shim/masc-exec-shim.conf" in
  (match
     Masc.Keeper_sandbox_microvm.shim_exec_prefix_for
       ~stdin:true
       Masc.Keeper_microvm_backend.Microsandbox_exec
       ~container_name
       ~uid:501
       ~gid:20
       ~remote_root
       ~shim_config_path
   with
   | Error err -> Alcotest.fail err
   | Ok prefix ->
     Alcotest.(check bool) "stdin prefix includes --stream" true
       (List.mem "--stream" prefix);
     Alcotest.(check bool) "stdin prefix includes command separator --" true
       (List.mem "--" prefix));
  (match
     Masc.Keeper_sandbox_microvm.shim_exec_prefix_for
       ~stdin:false
       Masc.Keeper_microvm_backend.Microsandbox_exec
       ~container_name
       ~uid:501
       ~gid:20
       ~remote_root
       ~shim_config_path
   with
   | Error err -> Alcotest.fail err
   | Ok probe_prefix ->
     Alcotest.(check bool) "probe prefix omits --stream (#33431)" false
       (List.mem "--stream" probe_prefix);
     Alcotest.(check bool) "probe prefix still ends with command separator --" true
       (list_ends_with [ "--" ] probe_prefix);
     Alcotest.(check bool) "probe prefix retains remote_root" true
       (contains remote_root probe_prefix);
     Alcotest.(check bool) "probe prefix retains shim config env" true
       (contains ("MASC_EXEC_SHIM_CONFIG=" ^ shim_config_path) probe_prefix));
  (match
     Masc.Keeper_sandbox_microvm.shim_exec_prefix_for
       ~stdin:false
       Masc.Keeper_microvm_backend.Nerdctl_kata_exec
       ~container_name
       ~uid:501
       ~gid:20
       ~remote_root
       ~shim_config_path
   with
   | Error err -> Alcotest.fail err
   | Ok probe_prefix ->
     Alcotest.(check bool) "nerdctl probe prefix omits -i" false
       (List.mem "-i" probe_prefix))
;;

(* The volume probe's ambiguity: [container volume inspect] exits 1 for an
   absent volume and for a stopped container system alike. *)

let wexited code stdout stderr = Unix.WEXITED code, stdout, stderr

let listing_json names =
  "["
  ^ String.concat
      ","
      (List.map
         (fun n ->
           Printf.sprintf {|{"id":%S,"configuration":{"name":%S,"format":"ext4"}}|} n n)
         names)
  ^ "]"
;;

let test_volume_names_of_json_reads_ids () =
  let json = Yojson.Safe.from_string (listing_json [ "a"; "masc-keeper-work-polisher" ]) in
  match M.volume_names_of_json json with
  | Error e -> Alcotest.failf "expected Ok, got %S" e
  | Ok names ->
    Alcotest.(check (list string))
      "ids in order"
      [ "a"; "masc-keeper-work-polisher" ]
      names
;;

let test_volume_names_of_json_refuses_non_arrays () =
  match M.volume_names_of_json (`String "nope") with
  | Ok _ -> Alcotest.fail "expected Error for a non-array payload"
  | Error _ -> ()
;;

let test_volume_names_require_an_unambiguous_name_for_every_row () =
  let accepted =
    Yojson.Safe.from_string
      {|[{"id":"by-id"},{"configuration":{"name":"by-name"}},{"id":"both","configuration":{"name":"both"}},{"id":"foreign 외부 volume"}]|}
  in
  (match M.volume_names_of_json accepted with
   | Error detail -> Alcotest.failf "valid rows rejected: %s" detail
   | Ok names ->
     Alcotest.(check (list string)) "both identity forms in order"
       [ "by-id"; "by-name"; "both"; "foreign 외부 volume" ] names);
  List.iter
    (fun row ->
       let json = Yojson.Safe.from_string ("[{\"id\":\"other\"}," ^ row ^ "]") in
       match M.volume_names_of_json json with
       | Error _ -> ()
       | Ok _ -> Alcotest.failf "accepted malformed volume row %s" row)
    [ {|"string row"|}
    ; {|{}|}
    ; {|{"id":42}|}
    ; {|{"id":""}|}
    ; {|{"id":" \t\n"}|}
    ; {|{"configuration":{"name":"  "}}|}
    ; {|{"id":"v","configuration":null}|}
    ; {|{"id":"v","configuration":{}}|}
    ; {|{"id":null,"configuration":{"name":"v"}}|}
    ; {|{"configuration":{"name":42}}|}
    ; {|{"id":"other","configuration":{"name":"v"}}|}
    ; {|{"id":"other","id":"v"}|}
    ; {|{"configuration":{"name":"other","name":"v"}}|}
    ; {|{"id":"other","configuration":{"name":"other"},"configuration":{"name":"v"}}|}
    ]
;;

let test_volume_probe_exit_zero_is_present () =
  Alcotest.(check bool)
    "inspect 0 needs no listing"
    true
    (M.classify_volume_probe
       ~volume_name:"v"
       ~inspect:(wexited 0 "{}" "")
       ~listing:None
     = M.Volume_present)
;;

let test_volume_probe_confirms_exit_one_against_the_listing () =
  (* The point of the second command: exit 1 alone does not distinguish
     "no such volume" from a stopped container system, and creating over an
     existing volume would land on a keeper's build cache. *)
  Alcotest.(check bool)
    "absent when the listing does not carry it"
    true
    (M.classify_volume_probe
       ~volume_name:"masc-keeper-work-polisher"
       ~inspect:(wexited 1 "" "not found")
       ~listing:(Some (wexited 0 (listing_json [ "other" ]) ""))
     = M.Volume_absent);
  Alcotest.(check bool)
    "present when the listing does carry it, despite inspect exiting 1"
    true
    (M.classify_volume_probe
       ~volume_name:"masc-keeper-work-polisher"
       ~inspect:(wexited 1 "" "not found")
       ~listing:(Some (wexited 0 (listing_json [ "masc-keeper-work-polisher" ]) ""))
     = M.Volume_present)
;;

let test_volume_probe_refuses_to_guess () =
  let failed = function
    | M.Volume_probe_failed _ -> true
    | _ -> false
  in
  Alcotest.(check bool)
    "exit 1 with no listing is not read as absence"
    true
    (failed
       (M.classify_volume_probe
          ~volume_name:"v"
          ~inspect:(wexited 1 "" "")
          ~listing:None));
  Alcotest.(check bool)
    "a failing listing is not read as absence"
    true
    (failed
       (M.classify_volume_probe
          ~volume_name:"v"
          ~inspect:(wexited 1 "" "")
          ~listing:(Some (wexited 125 "" "container system is not running"))));
  Alcotest.(check bool)
    "invalid listing JSON is not read as absence"
    true
    (failed
       (M.classify_volume_probe
          ~volume_name:"v"
          ~inspect:(wexited 1 "" "")
          ~listing:(Some (wexited 0 "not json" ""))));
  List.iter
    (fun listing ->
       Alcotest.(check bool)
         "an unidentified row is not read as absence"
         true
         (failed
            (M.classify_volume_probe
               ~volume_name:"v"
               ~inspect:(wexited 1 "" "")
               ~listing:(Some (wexited 0 listing "")))))
    [ {|[{"configuration":{}}]|}; {|[{"id":42}]|}; {|["v"]|} ];
  Alcotest.(check bool)
    "an unexpected inspect status is not read as presence"
    true
    (failed
       (M.classify_volume_probe ~volume_name:"v" ~inspect:(wexited 3 "" "") ~listing:None))
;;

(* Nerdctl retains process-memory boot records under RFC Q7. Its recorded
   policy route must still match the bound listener; Apple facts/adoption are
   covered by the durable runtime integration fixtures. *)
let route = Masc.Keeper_turn_sandbox_runtime.For_testing.policy_route_holds

(* The lane's proxy fiber raised and the port was cleared, but the keeper's
   lane ran on and the guest booted under it is still up. Adopting it points
   the keeper at a port nothing holds, and nothing reports that: the guest's
   connections fail at the socket, so the keeper reads as idle. *)
let test_a_policy_guest_is_not_adopted_once_its_listener_is_gone () =
  Alcotest.(check bool)
    "no listener, no adoption"
    false
    (route ~network_mode:Profile.Network_policy ~booted_port:(Some 51_022)
       ~bound_port:None)
;;

(* The lane restarted inside this process and rebound. The registry entry is
   the same one, so the guest is still "ours" by every other test -- but the
   port moved and its environment did not. *)
let test_a_rebound_lane_replaces_the_guest_it_no_longer_matches () =
  Alcotest.(check bool)
    "a moved port is a different route"
    false
    (route ~network_mode:Profile.Network_policy ~booted_port:(Some 51_022)
       ~bound_port:(Some 51_099));
  Alcotest.(check bool)
    "the same port is the same route"
    true
    (route ~network_mode:Profile.Network_policy ~booted_port:(Some 51_022)
       ~bound_port:(Some 51_022));
  (* A guest this process did not boot has no recorded port. It may be intact,
     but what it was told is unknown, and unknown is not adoptable. *)
  Alcotest.(check bool)
    "an unrecorded guest is not adoptable"
    false
    (route ~network_mode:Profile.Network_policy ~booted_port:None
       ~bound_port:(Some 51_022))
;;

(* The other two modes carry no proxy address, so there is no route to go
   stale and this question must not cost them their adoption. *)
let test_the_other_modes_are_untouched_by_the_route_check () =
  List.iter
    (fun mode ->
       Alcotest.(check bool)
         (Profile.network_mode_to_string mode ^ " adopts regardless")
         true
         (route ~network_mode:mode ~booted_port:None ~bound_port:None))
    [ Profile.Network_none; Profile.Network_inherit ]
;;

(* ── The live lane ───────────────────────────────────────────────

   These boot a real guest on the real runtime, so they run only when asked
   for by name. Everything above this line is argv and decision shape; this
   is the part that says the shapes add up to a guest that behaves.

   Set MASC_MICROVM_LANE_LIVE=1 and have `container` running with the
   masc-keeper-sandbox:local image present. *)

let live_lane_requested () = Option.is_some (Sys.getenv_opt "MASC_MICROVM_LANE_LIVE")

let guest_names_now () =
  let ic = Unix.open_process_in "container list --all --format json 2>/dev/null" in
  let body = In_channel.input_all ic in
  ignore (Unix.close_process_in ic);
  match Yojson.Safe.from_string body with
  | `List rows ->
    List.filter_map
      (fun row ->
         match row with
         | `Assoc _ ->
           (match Yojson.Safe.Util.member "configuration" row with
            | `Assoc _ as cfg ->
              (match Yojson.Safe.Util.member "id" cfg with
               | `String id -> Some id
               | _ -> None)
            | _ ->
              (match Yojson.Safe.Util.member "id" row with
               | `String id -> Some id
               | _ -> None))
         | _ -> None)
      rows
  | _ -> []
  | exception _ -> []
;;

(* Booting is asking for the endpoint: a microvm keeper's commands go over
   the remote lane, not a docker-shaped exec, and the endpoint call is what
   ensures the guest is up. *)
(* The image is named for the same reason the shim is: which build this host
   has is not something a test can know. *)
let live_image () =
  match Sys.getenv_opt "MASC_MICROVM_LANE_IMAGE" with
  | Some image when String.trim image <> "" -> image
  | Some _ | None ->
    Alcotest.fail
      "MASC_MICROVM_LANE_LIVE needs MASC_MICROVM_LANE_IMAGE naming an image \
       the container runtime has (the tag `masc sandbox-image` printed)"
;;

let boot_once ~config ~meta ~network_mode =
  let runtime =
    Masc.Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok (live_image ()))
      ~network_mode ()
  in
  Masc.Keeper_turn_sandbox_runtime.microvm_remote_endpoint ~timeout_sec:180.0 runtime
;;

(* A keeper that changed network mode had a guest under the previous mode's
   name still running, on the wrong network, until the server stopped. The
   sweep that fixes it runs at boot, so this is what says it runs. *)
let test_live_a_mode_change_removes_the_old_guest () =
  if not (live_lane_requested ())
  then ()
  else
    with_eio_fs @@ fun () ->
    let base = temp_dir "microvm_mode_sweep_" in
    let config = Masc.Workspace.default_config base in
    install_shim ~base;
    let meta = microvm_meta ~name:"modesweep" in
    let name_for mode =
      Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
        ~config ~keeper_name:meta.name ~network_mode:mode
    in
    (* Delete by the exact names this test made, and nothing else. The live
       server runs its keepers on this same container runtime, so a sweep by
       label here would be a sweep across somebody's working guests. *)
    let teardown () =
      List.iter
        (fun mode ->
           ignore
             (Sys.command
                (Printf.sprintf
                   "container delete --force %s >/dev/null 2>&1"
                   (Filename.quote (name_for mode)))
              : int))
        Profile.all_network_modes
    in
    Fun.protect ~finally:teardown @@ fun () ->
    (match boot_once ~config ~meta ~network_mode:Profile.Network_inherit with
     | Error detail -> Alcotest.failf "the inherit guest did not boot: %s" detail
     | Ok _ -> ());
    let after_inherit = guest_names_now () in
    Alcotest.(check bool)
      "the inherit guest is up"
      true
      (List.exists (String.equal (name_for Profile.Network_inherit)) after_inherit);
    (match boot_once ~config ~meta ~network_mode:Profile.Network_none with
     | Error detail -> Alcotest.failf "the none guest did not boot: %s" detail
     | Ok _ -> ());
    let after_none = guest_names_now () in
    Alcotest.(check bool)
      "the none guest is up"
      true
      (List.exists (String.equal (name_for Profile.Network_none)) after_none);
    Alcotest.(check bool)
      "and the guest from the previous mode is gone"
      false
      (List.exists (String.equal (name_for Profile.Network_inherit)) after_none)
;;

let guest_proxy_env ~name =
  let ic =
    Unix.open_process_in
      (Printf.sprintf "container inspect %s 2>/dev/null" (Filename.quote name))
  in
  let body = In_channel.input_all ic in
  ignore (Unix.close_process_in ic);
  match Yojson.Safe.from_string body with
  | exception _ -> None
  | json ->
    let row = match json with `List (r :: _) -> r | other -> other in
    (match
       Yojson.Safe.Util.(row |> member "configuration" |> member "initProcess"
                         |> member "environment")
     with
     | `List entries ->
       List.find_map
         (fun entry ->
            match entry with
            | `String text when String.length text > 12
                                && String.equal (String.sub text 0 12) "HTTPS_PROXY=" ->
              Some (String.sub text 12 (String.length text - 12))
            | _ -> None)
         entries
     | _ -> None)
;;

(* A policy guest carries the lane's proxy port in its environment. The port
   is ephemeral and the guest is not, so when the lane rebinds the two part
   and the still-running guest keeps CONNECTing to a port nothing holds --
   silently, because it fails at the socket. This boots one, moves the port,
   and asks what the guest is pointed at afterwards. *)
let test_live_a_moved_proxy_port_replaces_the_guest () =
  if not (live_lane_requested ())
  then ()
  else
    with_eio_fs @@ fun () ->
    let base = temp_dir "microvm_policy_adopt_" in
    let config = Masc.Workspace.default_config base in
    install_shim ~base;
    let meta = microvm_meta ~name:"adoptport" in
    let entry = Masc.Keeper_registry.register_offline ~base_path:base meta.name meta in
    let name =
      Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
        ~config ~keeper_name:meta.name ~network_mode:Profile.Network_policy
    in
    let teardown () =
      ignore
        (Sys.command
           (Printf.sprintf "container delete --force %s >/dev/null 2>&1"
              (Filename.quote name))
         : int);
      ignore
        (Sys.command
           (Printf.sprintf "container network delete %s >/dev/null 2>&1"
              (Filename.quote (M.policy_network_name ~keeper_name:meta.name)))
         : int)
    in
    Fun.protect ~finally:teardown @@ fun () ->
    let boot () = boot_once ~config ~meta ~network_mode:Profile.Network_policy in
    let port_the_guest_names () =
      match guest_proxy_env ~name with
      | None -> Alcotest.fail "the guest names no HTTPS_PROXY"
      | Some value -> value
    in
    let bind port =
      Atomic.set entry.Masc.Keeper_registry_types.egress_proxy
        (Some { Masc.Keeper_egress_lane.address = Tcp port; auth = "test-credential" })
    in
    bind 51_022;
    (match boot () with
     | Error detail -> Alcotest.failf "the policy guest did not boot: %s" detail
     | Ok _ -> ());
    let first = port_the_guest_names () in
    Alcotest.(check bool)
      "the guest is pointed at the bound port"
      true
      (String_util.contains_substring first ":51022");
    (* The port did not move, so this guest is the right one and adoption is
       what should happen. If it were replaced here, every turn would pay a
       VM boot. *)
    (match boot () with
     | Error detail -> Alcotest.failf "the second boot failed: %s" detail
     | Ok _ -> ());
    Alcotest.(check string)
      "an unchanged port adopts the guest it already has"
      first
      (port_the_guest_names ());
    (* Now the lane rebound. *)
    bind 51_099;
    (match boot () with
     | Error detail -> Alcotest.failf "the boot after the port moved failed: %s" detail
     | Ok _ -> ());
    let after = port_the_guest_names () in
    Alcotest.(check bool)
      "a moved port leaves the guest pointed at the new one"
      true
      (String_util.contains_substring after ":51099");
    Alcotest.(check bool)
      "which means it was replaced, not adopted"
      true
      (not (String.equal first after))
let test_colliding_guest_names_keep_readiness_scoped () =
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let base_a = "/synthetic-workspaces/workspace-36434" in
  let base_b = "/synthetic-workspaces/workspace-83774" in
  let config_a = Masc.Workspace.default_config base_a in
  let config_b = Masc.Workspace.default_config base_b in
  let apple = microvm_meta ~name:"collision-test" in
  let kata = {apple with microvm_backend = Some Backend.Nerdctl_kata} in
  let name config = Turn.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:apple.name ~network_mode:apple.network_mode in
  Alcotest.(check string) "the shortened names collide" (name config_a) (name config_b);
  Alcotest.(check bool) "the full ownership hashes differ" true
    (Runtime.base_path_hash base_a <> Runtime.base_path_hash base_b);
  let ready config meta = Turn.is_microvm_guest_booted ~config ~meta () in
  let mark config meta = Turn.For_testing_microvm.mark_microvm_guest_booted ~config ~meta () in
  let forget config meta = Turn.forget_microvm_guest_booted ~config ~meta () in
  Fun.protect ~finally:(fun () -> forget config_a apple; forget config_b apple; forget config_a kata)
    (fun () ->
      mark config_a apple;
      Alcotest.(check bool) "first workspace is ready" true (ready config_a apple);
      Alcotest.(check bool) "colliding workspace is not ready" false (ready config_b apple);
      Alcotest.(check bool) "same-name Kata guest is not ready" false (ready config_a kata);
      mark config_b apple;
      mark config_a kata;
      forget config_a apple;
      Alcotest.(check bool) "first Apple key was forgotten" false (ready config_a apple);
      Alcotest.(check bool) "colliding workspace is also forgotten" false (ready config_b apple);
      Alcotest.(check bool) "Kata readiness is retained" true (ready config_a kata);
      mark config_b apple;
      Alcotest.(check bool) "re-admitted workspace becomes ready" true (ready config_b apple);
      Alcotest.(check bool) "re-admission does not mark the first workspace" false (ready config_a apple))
;;

let test_unbooted_microvm_guest_is_not_booted_and_skips_freshness_scan () =
  with_eio_fs @@ fun () ->
  let base = temp_dir "microvm_freshness_" in
  let config = Masc.Workspace.default_config base in
  let meta = microvm_meta ~name:"vm-freshness-unbooted" in
  Alcotest.(check bool) "initially not booted" false
    (Masc.Keeper_turn_sandbox_runtime.is_microvm_guest_booted ~config ~meta ());
  Alcotest.(check bool) "lane reflects not booted" false
    (Masc.Keeper_sandbox_remote_lane.is_guest_booted ~config ~meta ());
  let expected_root =
    Filename.concat
      Masc.Keeper_sandbox_microvm.work_volume_guest_root
      (Playground_paths.sanitize_keeper_name meta.name)
  in
  (match
     Masc.Keeper_sandbox_remote_checkouts.discover_and_inspect
       ~timeout_sec:5.0 ~config ~meta ~catalog:(Ok Repo_store.empty) ()
   with
   | Error (Masc.Keeper_playground_checkouts.Root_missing { root }) ->
     Alcotest.(check string) "root is keeper playground root" expected_root root
   | Error (Root_unreadable { detail; _ }) ->
     Alcotest.failf "unexpected Root_unreadable: %s" detail
   | Error (Root_not_directory _) ->
     Alcotest.fail "unexpected Root_not_directory"
   | Error (Root_probe_unreachable { reason; _ }) ->
     Alcotest.failf "unexpected Root_probe_unreachable: %s" reason
   | Ok _ -> Alcotest.fail "expected Root_missing for unbooted microvm guest");
  Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.mark_microvm_guest_booted
    ~config ~meta ();
  Alcotest.(check bool) "marked booted" true
    (Masc.Keeper_turn_sandbox_runtime.is_microvm_guest_booted ~config ~meta ());
  Alcotest.(check bool) "lane reflects booted" true
    (Masc.Keeper_sandbox_remote_lane.is_guest_booted ~config ~meta ());
  Masc.Keeper_turn_sandbox_runtime.forget_microvm_guest_booted ~config ~meta ();
  Alcotest.(check bool) "evicted not booted" false
    (Masc.Keeper_turn_sandbox_runtime.is_microvm_guest_booted ~config ~meta ());
  Alcotest.(check bool) "lane reflects evicted" false
    (Masc.Keeper_sandbox_remote_lane.is_guest_booted ~config ~meta ())
;;

let test_unrelated_keeper_prepares_while_one_guest_is_slow () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let release, signal = Eio.Promise.create () in
    let events = ref [] in
    let record event = events := event :: !events in
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"Alpha" (fun () ->
      record "alpha-start";
      Eio.Promise.await release;
      record "alpha-finish"));
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () ->
      record "alpha-next"));
    Lifecycle.with_keeper lifecycle ~keeper_name:"beta" (fun () ->
      record "beta-ready";
      Eio.Promise.resolve signal ());
    Lifecycle.with_inventory lifecycle (fun () ->
      Alcotest.(check (list string)) "different Keeper progresses; same Keeper stays ordered"
        ["alpha-start"; "beta-ready"; "alpha-finish"; "alpha-next"] (List.rev !events))))
;;

let test_inventory_excludes_adoption_until_deletion_finishes () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let release_guest, signal_guest = Eio.Promise.create () in
    let inventory_started, signal_inventory_started = Eio.Promise.create () in
    let release_inventory, signal_inventory = Eio.Promise.create () in
    let guest_done = ref false in
    let next_started = ref false in
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () ->
      Eio.Promise.await release_guest;
      guest_done := true));
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_inventory lifecycle (fun () ->
      Alcotest.(check bool) "listing waits for earlier guest lifecycle" true !guest_done;
      Eio.Promise.resolve signal_inventory_started ();
      Eio.Promise.await release_inventory;
      Alcotest.(check bool) "adoption cannot race deletion" false !next_started));
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"beta" (fun () ->
      next_started := true));
    Eio.Promise.resolve signal_guest ();
    Eio.Promise.await inventory_started;
    Alcotest.(check bool) "new guest remains outside inventory ownership" false !next_started;
    Eio.Promise.resolve signal_inventory ()))
;;

let test_cancelled_waiter_does_not_strand_inventory () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let release, signal = Eio.Promise.create () in
    let waiting, signal_waiting = Eio.Promise.create () in
    let cancelled, signal_cancelled = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () ->
      Eio.Promise.await release));
    Eio.Fiber.fork ~sw (fun () ->
      (try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve signal_waiting context;
        Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () ->
          Alcotest.fail "cancelled waiter entered guest lifecycle"))
       with Eio.Cancel.Cancelled _ -> ());
      Eio.Promise.resolve signal_cancelled ());
    Eio.Cancel.cancel (Eio.Promise.await waiting) Exit;
    Eio.Promise.await cancelled;
    Eio.Promise.resolve signal ();
    Lifecycle.with_inventory lifecycle (fun () -> ());
    Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () -> ())))
;;

let test_cancelled_inventory_wait_reopens_keeper_admission () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let release, signal = Eio.Promise.create () in
    let waiting, signal_waiting = Eio.Promise.create () in
    let cancelled, signal_cancelled = Eio.Promise.create () in
    let next_ready, signal_next_ready = Eio.Promise.create () in
    let inventory_ran = ref false in
    let next_started = ref false in
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () ->
      Eio.Promise.await release));
    Eio.Fiber.fork ~sw (fun () ->
      (try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve signal_waiting context;
        Lifecycle.with_inventory lifecycle (fun () -> inventory_ran := true))
       with Eio.Cancel.Cancelled _ -> ());
      Eio.Promise.resolve signal_cancelled ());
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"beta" (fun () ->
      next_started := true;
      Eio.Promise.resolve signal_next_ready ()));
    Eio.Cancel.cancel (Eio.Promise.await waiting) Exit;
    Eio.Promise.resolve signal ();
    Eio.Promise.await cancelled;
    Alcotest.(check bool) "cancelled inventory never lists or deletes" false !inventory_ran;
    Eio.Promise.await next_ready;
    Lifecycle.with_inventory lifecycle (fun () ->
      Alcotest.(check bool) "Keeper admission reopens after cancellation" true !next_started)))
;;

let test_failed_lifecycle_releases_its_keeper_and_inventory () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ ->
    let lifecycle = Lifecycle.create () in
    (try Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () -> raise Exit)
     with Exit -> ());
    Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () -> ());
    (try Lifecycle.with_inventory lifecycle (fun () -> raise Exit) with Exit -> ());
    Lifecycle.with_keeper lifecycle ~keeper_name:"beta" (fun () -> ()))
;;

let expect_scope_error label expected actual =
  Alcotest.(check bool) label true (actual = Error expected)
;;

let test_borrowed_scope_rejects_wrong_owner_and_expired_use () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ ->
    let lifecycle = Lifecycle.create () in
    let foreign = Lifecycle.create () in
    let rejected_callback_ran = ref false in
    let rejected () = rejected_callback_ran := true in
    let scope = Lifecycle.with_keeper_scope lifecycle ~keeper_name:"Alpha" (fun scope ->
      expect_scope_error "different coordinator cannot borrow" Lifecycle.Other_coordinator
        (Lifecycle.with_borrowed_scope foreign ~scope ~keeper_name:"alpha" rejected);
      expect_scope_error "different Keeper cannot borrow" Lifecycle.Other_keeper
        (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"beta" rejected);
      Alcotest.(check bool) "canonical case alias borrows" true
        (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () -> ()) = Ok ());
      scope) in
    expect_scope_error "escaped scope cannot start a mutation" Lifecycle.Scope_closed
      (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"Alpha" rejected);
    Alcotest.(check bool) "rejected callbacks never run" false !rejected_callback_ran;
    Lifecycle.with_inventory lifecycle (fun () -> ()))
;;

let test_borrow_drain_retains_keeper_and_inventory ~owner_raises () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let scoped, publish_scope = Eio.Promise.create () in
    let borrowed, mark_borrowed = Eio.Promise.create () in
    let release, release_borrower = Eio.Promise.create () in
    let returning, mark_returning = Eio.Promise.create () in
    let owner_done, mark_owner_done = Eio.Promise.create () in
    let inventory_done, mark_inventory_done = Eio.Promise.create () in
    let borrow_finished = ref false in
    let same_keeper_started = ref false in
    let inventory_started = ref false in
    let late_callback_ran = ref false in
    Eio.Fiber.fork ~sw (fun () ->
      let raised = try
        Lifecycle.with_keeper_scope lifecycle ~keeper_name:"Alpha" (fun scope ->
          Eio.Promise.resolve publish_scope scope;
          Eio.Fiber.fork ~sw (fun () ->
            match Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () ->
              Eio.Promise.resolve mark_borrowed ();
              Eio.Promise.await release;
              borrow_finished := true) with
            | Ok () -> ()
            | Error _ -> Alcotest.fail "live owner rejected its admitted borrower");
          Eio.Promise.await borrowed;
          Eio.Promise.resolve mark_returning ();
          if owner_raises then raise Exit);
        false
      with Exit -> true in
      Eio.Promise.resolve mark_owner_done raised);
    Eio.Promise.await returning;
    let scope = Eio.Promise.await scoped in
    let closed_result = Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha"
      (fun () -> late_callback_ran := true) in
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_keeper lifecycle ~keeper_name:"ALPHA" (fun () ->
      same_keeper_started := true));
    Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_inventory lifecycle (fun () ->
      inventory_started := true;
      Eio.Promise.resolve mark_inventory_done !borrow_finished));
    let premature_keeper = !same_keeper_started in
    let premature_inventory = !inventory_started in
    Eio.Promise.resolve release_borrower ();
    let raised = Eio.Promise.await owner_done in
    let inventory_saw_finished = Eio.Promise.await inventory_done in
    expect_scope_error "closing rejects a new borrower" Lifecycle.Scope_closed closed_result;
    Alcotest.(check bool) "closing callback did not run" false !late_callback_ran;
    Alcotest.(check bool) "same Keeper waits for borrowed work" false premature_keeper;
    Alcotest.(check bool) "inventory waits for borrowed work" false premature_inventory;
    Alcotest.(check bool) "inventory sees completed borrowed work" true inventory_saw_finished;
    Alcotest.(check bool) "owner exception propagates after drain" owner_raises raised;
    Alcotest.(check bool) "same Keeper is eventually admitted" true !same_keeper_started))
;;

let test_failed_borrow_releases_without_poisoning_owner () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ ->
    let lifecycle = Lifecycle.create () in
    Lifecycle.with_keeper_scope lifecycle ~keeper_name:"alpha" (fun scope ->
      let raised = try
        ignore (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () -> raise Exit));
        false
      with Exit -> true in
      Alcotest.(check bool) "borrower exception propagates" true raised;
      match Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () -> ()) with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "failed borrower poisoned the live owner");
    Lifecycle.with_keeper lifecycle ~keeper_name:"alpha" (fun () -> ());
    Lifecycle.with_inventory lifecycle (fun () -> ()))
;;

let test_cancelled_caller_cannot_admit_borrow () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ ->
    let lifecycle = Lifecycle.create () in
    let callback_ran = ref false in
    Lifecycle.with_keeper_scope lifecycle ~keeper_name:"alpha" (fun scope ->
      let cancelled = try
        Eio.Cancel.sub (fun context ->
          Eio.Cancel.cancel context Exit;
          ignore (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha"
            (fun () -> callback_ran := true)));
        false
      with Eio.Cancel.Cancelled _ -> true in
      Alcotest.(check bool) "pre-admission cancellation propagates" true cancelled;
      Alcotest.(check bool) "cancelled caller did not mutate" false !callback_ran);
    Lifecycle.with_inventory lifecycle (fun () -> ()))
;;

let test_existing_scope_borrows_while_inventory_waits () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ -> Eio.Switch.run (fun sw ->
    let lifecycle = Lifecycle.create () in
    let inventory_done, mark_inventory_done = Eio.Promise.create () in
    let borrowed = ref false in
    Lifecycle.with_keeper_scope lifecycle ~keeper_name:"alpha" (fun scope ->
      Eio.Fiber.fork ~sw (fun () -> Lifecycle.with_inventory lifecycle (fun () ->
        Eio.Promise.resolve mark_inventory_done !borrowed));
      match Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha"
        (fun () -> borrowed := true) with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "waiting inventory blocked an already owned workflow");
    Alcotest.(check bool) "inventory observes the completed owned workflow" true
      (Eio.Promise.await inventory_done)))
;;

let test_admitted_borrow_is_cancellation_protected () =
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  Eio_main.run (fun _ ->
    let lifecycle = Lifecycle.create () in
    let completed = ref false in
    Lifecycle.with_keeper_scope lifecycle ~keeper_name:"alpha" (fun scope ->
      (try Eio.Cancel.sub (fun context ->
        ignore (Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () ->
          Eio.Cancel.cancel context Exit;
          Eio.Fiber.yield ();
          completed := true)))
       with Eio.Cancel.Cancelled _ -> ());
      Alcotest.(check bool) "admitted borrower finishes across cancellation and yield" true !completed;
      match Lifecycle.with_borrowed_scope lifecycle ~scope ~keeper_name:"alpha" (fun () -> ()) with
      | Ok () -> ()
      | Error _ -> Alcotest.fail "cancellation stranded the live scope");
    Lifecycle.with_inventory lifecycle (fun () -> ()))
;;

let test_workspace_scoped_volume_removal_and_protection () =
  let keeper_name = "retired-agent" in
  let fresh_workspace prefix =
    let base_path = temp_dir prefix in
    let name make =
      match make ~base_path ~keeper_name with
      | Ok v -> v
      | Error detail -> Alcotest.fail detail
    in
    base_path, name M.scoped_work_volume_name, name M.scoped_build_volume_name
  in
  let base_path, scoped_work, scoped_build = fresh_workspace "ws-alpha-" in
  let other_work =
    match M.scoped_work_volume_name ~base_path:"/tmp/ws-beta" ~keeper_name with
    | Ok v -> v
    | Error detail -> Alcotest.fail detail
  in
  let remaining = ref [ scoped_work; scoped_build; other_work ] in
  let deleted = ref [] in
  let run_empty ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] ->
      let json =
        `List (List.map (fun id -> `Assoc [ "id", `String id ]) !remaining)
        |> Yojson.Safe.to_string
      in
      Unix.WEXITED 0, json, ""
    | [ "container"; "list"; "--all"; "--format"; "json" ] ->
      Unix.WEXITED 0, "[]", ""
    | [ "container"; "volume"; "delete"; name ] ->
      deleted := name :: !deleted;
      remaining := List.filter (fun v -> not (String.equal v name)) !remaining;
      Unix.WEXITED 0, "", ""
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  (match
     Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
       ~run:run_empty
       ~timeout_sec:5.0
       ~base_path
       ~keeper_name
       ()
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (list string))
    "deletes only this workspace's scoped volumes without requiring sandbox_image"
    (List.sort String.compare [ scoped_work; scoped_build ])
    (List.sort String.compare !deleted);
  Alcotest.(check (list string))
    "other workspace volume stays intact"
    [ other_work ]
    !remaining;
  let ws_hash = M.base_path_volume_hash ~base_path in
  let active_container_listing =
    Yojson.Safe.to_string
      (`List
         [ `Assoc
             [ "id", `String ("masc-keeper-vm-" ^ keeper_name ^ "-net-none-" ^ ws_hash)
             ; ( "configuration"
               , `Assoc
                   [ ( "labels"
                     , `Assoc
                         [ "masc.mcp.component", `String "keeper-sandbox"
                         ; "masc.mcp.base_path_hash", `String (ws_hash ^ "000000000000000000000000")
                         ; "masc.mcp.kind", `String "persistent"
                         ; "masc.mcp.keeper", `String keeper_name
                         ] )
                   ] )
             ]
         ])
  in
  let active_deleted = ref [] in
  let run_busy ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] ->
      Unix.WEXITED 0, Yojson.Safe.to_string (`List [ `Assoc [ "id", `String scoped_work ] ]), ""
    | [ "container"; "list"; "--all"; "--format"; "json" ] ->
      Unix.WEXITED 0, active_container_listing, ""
    | [ "container"; "volume"; "delete"; name ] ->
      active_deleted := name :: !active_deleted;
      Unix.WEXITED 0, "", ""
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  (match
     Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
       ~run:run_busy
       ~timeout_sec:5.0
       ~base_path
       ~keeper_name
       ()
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (list string)) "active owner container blocks volume delete" [] !active_deleted;
  (* Multi-workspace dissolution: when this workspace's scoped volume coexists
     with another workspace's legacy volume and sandbox_image is None, remove
     this workspace's scoped volume cleanly without failing or touching the
     foreign legacy volume. *)
  let foreign_legacy =
    match M.work_volume_name ~keeper_name with
    | Ok v -> v
    | Error detail -> Alcotest.fail detail
  in
  let mixed_remaining = ref [ scoped_work; foreign_legacy ] in
  let mixed_deleted = ref [] in
  let run_mixed ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] ->
      let json =
        `List (List.map (fun id -> `Assoc [ "id", `String id ]) !mixed_remaining)
        |> Yojson.Safe.to_string
      in
      Unix.WEXITED 0, json, ""
    | [ "container"; "list"; "--all"; "--format"; "json" ] ->
      Unix.WEXITED 0, "[]", ""
    | [ "container"; "volume"; "delete"; name ] ->
      mixed_deleted := name :: !mixed_deleted;
      mixed_remaining := List.filter (fun v -> not (String.equal v name)) !mixed_remaining;
      Unix.WEXITED 0, "", ""
    | argv -> Alcotest.failf "unexpected argv (must not probe foreign legacy): %s" (String.concat " " argv)
  in
  (match
     Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
       ~run:run_mixed
       ~timeout_sec:5.0
       ~base_path
       ~keeper_name
       ()
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check (list string)) "deletes only owned scoped volume" [ scoped_work ] !mixed_deleted;
  Alcotest.(check (list string)) "foreign legacy volume untouched" [ foreign_legacy ] !mixed_remaining;
  (* A Keeper on the legacy work volume has a workspace-scoped build volume
     beside it. Removal deletes that one and still releases the claim, or the
     removed Keeper's workspace would stay on the marker. No Keeper of this
     name was removed here before this one. *)
  let base_path, scoped_work, scoped_build = fresh_workspace "ws-first-removal-" in
  let shared_remaining = ref [ scoped_build; foreign_legacy ] in
  let shared_deleted = ref [] in
  let releases = ref 0 in
  let run_shared ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] ->
      let json =
        `List (List.map (fun id -> `Assoc [ "id", `String id ]) !shared_remaining)
        |> Yojson.Safe.to_string
      in
      Unix.WEXITED 0, json, ""
    | [ "container"; "list"; "--all"; "--format"; "json" ] -> Unix.WEXITED 0, "[]", ""
    | [ "container"; "volume"; "delete"; name ] ->
      shared_deleted := name :: !shared_deleted;
      shared_remaining := List.filter (fun v -> not (String.equal v name)) !shared_remaining;
      Unix.WEXITED 0, "", ""
    | "container" :: "run" :: _ as argv ->
      Alcotest.(check bool) "the release names this workspace" true
        (adjacent ~flag:"--env" ~value:("MASC_VOLUME_CLAIMANT=" ^ base_path) argv);
      incr releases;
      Unix.WEXITED 0, "kept\n[\n\"/ws/other\"\n]\n", ""
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  (match
     Masc.Keeper_turn_sandbox_runtime.remove_apple_keeper_volumes_for_workspace_with
       ~run:run_shared
       ~timeout_sec:5.0
       ~base_path
       ~keeper_name
       ~sandbox_image:"masc-test-minimal:image"
       ()
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Alcotest.(check int) "the legacy work volume's claim is released once" 1 !releases;
  Alcotest.(check (list string)) "only the workspace's build volume is deleted"
    [ scoped_build ] !shared_deleted;
  match
    M.resolve_apple_volume_names_with
      ~list:(fun () -> Ok [ foreign_legacy ])
      ~base_path
      ~keeper_name
      ~created_at:"2026-12-26T00:00:00Z"
  with
  | Ok (`Workspace_scoped (work, _)) ->
    Alcotest.(check string) "a new Keeper of the name starts on its own volume" scoped_work work
  | Ok (`Legacy _) -> Alcotest.fail "a new Keeper starts on the removed Keeper's files"
  | Error detail -> Alcotest.fail detail
;;

module Volume_record = Masc.Keeper_microvm_volume_record

let volume_record ~base_path ~keeper_name =
  match Volume_record.load ~base_path ~keeper_name with
  | Ok record -> record
  | Error detail -> Alcotest.fail detail
;;

let written = function
  | Ok () -> ()
  | Error detail -> Alcotest.fail detail
;;

let test_a_boot_does_not_delete_or_use_a_volume_whose_removal_is_unfinished () =
  let module Runtime = Masc.Keeper_turn_sandbox_runtime in
  let base_path = temp_dir "ws-unfinished-" in
  let keeper_name = "alice" in
  let work = Result.get_ok (M.scoped_work_volume_name ~base_path ~keeper_name) in
  let deletable = ref false in
  let listed = ref [ work ] in
  let run ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] ->
      ( Unix.WEXITED 0
      , Yojson.Safe.to_string (`List (List.map (fun id -> `Assoc [ "id", `String id ]) !listed))
      , "" )
    | [ "container"; "list"; "--all"; "--format"; "json" ] -> Unix.WEXITED 0, "[]", ""
    | [ "container"; "volume"; "delete"; name ] when !deletable ->
      listed := List.filter (fun id -> not (String.equal id name)) !listed;
      Unix.WEXITED 0, "", ""
    | [ "container"; "volume"; "delete"; _ ] -> Unix.WEXITED 1, "", "volume is in use"
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  let first = "2026-12-01T00:00:00Z" and second = "2026-12-02T00:00:00Z" in
  let finish ?(created_at = second) () =
    Runtime.finish_apple_volume_removal_with
      ~run ~timeout_sec:5.0 ~base_path ~keeper_name ~created_at ~sandbox_image:"base"
  in
  written (Volume_record.note_in_use ~base_path ~keeper_name ~created_at:first ~volume:work);
  written (finish ~created_at:first ());
  Alcotest.(check (list string)) "a Keeper that was not removed keeps its volume" [ work ] !listed;
  Alcotest.(check bool) "the failed removal is reported" true
    (Result.is_error
       (Runtime.remove_apple_keeper_volumes_for_workspace_with
          ~run ~timeout_sec:5.0 ~base_path ~keeper_name ()));
  Alcotest.(check bool) "the record still asks for the removal" true
    (Volume_record.previous_keeper ~base_path ~created_at:second
       (volume_record ~base_path ~keeper_name)
     = Volume_record.Removal_unfinished);
  let starts_on created_at =
    match
      M.resolve_apple_volume_names_with ~base_path ~keeper_name ~created_at
        ~list:(fun () -> Ok !listed)
    with
    | Ok (`Workspace_scoped (volume, _) | `Legacy (volume, _)) -> volume
    | Error detail -> Alcotest.fail detail
  in
  let numbered number =
    Result.get_ok (M.numbered_work_volume_name ~base_path ~keeper_name ~number)
  in
  let boots created_at =
    written (finish ~created_at ());
    let volume = starts_on created_at in
    written (Volume_record.note_in_use ~base_path ~keeper_name ~created_at ~volume);
    listed := List.sort_uniq String.compare (volume :: !listed);
    volume
  in
  let remove () =
    Runtime.remove_apple_keeper_volumes_for_workspace_with
      ~run ~timeout_sec:5.0 ~base_path ~keeper_name ()
  in
  Alcotest.(check string) "a Keeper that is still here after its removal failed keeps its volume" work
    (boots first);
  Alcotest.(check bool) "removing it fails again" true (Result.is_error (remove ()));
  (* It could be deleted now, but a Keeper created under a version that does
     not read the record may have worked on it since. *)
  deletable := true;
  Alcotest.(check string) "the new Keeper starts on another volume" (numbered 1) (boots second);
  Alcotest.(check string) "and stays on it" (numbered 1) (boots second);
  Alcotest.(check bool) "the old volume is still there" true (List.mem work !listed);
  written (remove ());
  Alcotest.(check (list string)) "removing the new Keeper deletes only its own volume" [ work ]
    !listed;
  let third = "2026-12-03T00:00:00Z" and fourth = "2026-12-04T00:00:00Z" in
  Alcotest.(check string) "the next Keeper does not start on the old volume" (numbered 1)
    (boots third);
  deletable := false;
  Alcotest.(check bool) "its removal fails too" true (Result.is_error (remove ()));
  Alcotest.(check string) "it keeps a numbered volume too" (numbered 1) (boots third);
  Alcotest.(check bool) "and fails to be removed again" true (Result.is_error (remove ()));
  Alcotest.(check string) "a volume that is left keeps its number" (numbered 2) (boots fourth);
  (* The operator deletes the others by hand. *)
  listed := [ numbered 2 ];
  deletable := true;
  written (remove ());
  Alcotest.(check (list string)) "nothing is left on disk" [] !listed;
  Alcotest.(check string) "a free name of the workspace is used again" work
    (boots "2026-12-05T00:00:00Z")
;;

(* Each case removes a Keeper the way finalization does, with the older volume
   on disk, and asks which volume the next Keeper of that name starts on. *)
let test_a_removal_that_could_not_be_recorded_in_full_hands_over_no_files () =
  let module Runtime = Masc.Keeper_turn_sandbox_runtime in
  let keeper_name = "alice" in
  let first = "2026-12-01T00:00:00Z" and second = "2026-12-02T00:00:00Z" in
  let legacy = Result.get_ok (M.work_volume_name ~keeper_name) in
  let run ~listing ~timeout_sec:_ = function
    | [ "container"; "volume"; "list"; "--format"; "json" ] -> listing
    | [ "container"; "list"; "--all"; "--format"; "json" ] -> Unix.WEXITED 0, "[]", ""
    | "container" :: "run" :: _ -> Unix.WEXITED 0, "kept\n[\n\"/ws/other\"\n]\n", ""
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  let volumes names =
    ( Unix.WEXITED 0
    , Yojson.Safe.to_string (`List (List.map (fun id -> `Assoc [ "id", `String id ]) names))
    , "" )
  in
  let remove ~base_path ~listing () =
    Runtime.remove_apple_keeper_volumes_for_workspace_with
      ~run:(run ~listing) ~timeout_sec:5.0 ~base_path ~keeper_name ~sandbox_image:"base" ()
  in
  let finalize ~base_path ~teardown ~remove =
    ignore
      (Masc.Keeper_shutdown_finalize.For_testing.remove_volumes_after_teardown
         ~base_path ~keeper_name ~teardown ~remove
       : (unit, string) result)
  in
  let finish ~base_path ~created_at ~present =
    Runtime.finish_apple_volume_removal_with
      ~run:(run ~listing:(volumes present)) ~timeout_sec:5.0 ~base_path ~keeper_name ~created_at
      ~sandbox_image:"base"
  in
  let starts_on ~base_path ~created_at ~present =
    match
      M.resolve_apple_volume_names_with ~base_path ~keeper_name ~created_at
        ~list:(fun () -> Ok present)
    with
    | Ok (`Legacy _) -> "the older volume"
    | Ok (`Workspace_scoped _) -> "its own volume"
    | Error detail when String.starts_with ~prefix:"microvm_volume_choice_waiting" detail ->
      "the operator chooses"
    | Error detail -> Alcotest.fail detail
  in
  let check label expected ~created_at prepare =
    let base_path = temp_dir "ws-unrecorded-" in
    prepare ~base_path;
    written (finish ~base_path ~created_at ~present:[ legacy ]);
    Alcotest.(check string) label expected
      (starts_on ~base_path ~created_at ~present:[ legacy ])
  in
  let booted ~base_path =
    written (Volume_record.note_in_use ~base_path ~keeper_name ~created_at:first ~volume:legacy)
  in
  check "no Keeper was removed" "the older volume" ~created_at:first (fun ~base_path:_ -> ());
  check "the same Keeper boots again" "the older volume" ~created_at:first booted;
  check "removed with its guest unconfirmed" "its own volume" ~created_at:second
    (fun ~base_path ->
       finalize ~base_path ~teardown:(Error "guest state unknown")
         ~remove:(remove ~base_path ~listing:(volumes [ legacy ])));
  check "removed while the volumes could not be listed" "its own volume" ~created_at:second
    (fun ~base_path ->
       finalize ~base_path ~teardown:(Ok ())
         ~remove:(remove ~base_path ~listing:(Unix.WEXITED 1, "", "no daemon")));
  check "removed after it moved to another sandbox" "its own volume" ~created_at:second
    (fun ~base_path -> finalize ~base_path ~teardown:(Ok ()) ~remove:(fun () -> Ok ()));
  check "removed without a mark on its record" "the operator chooses" ~created_at:second booted;
  (* A volume of the newer name that no record gives to the removed Keeper is
     neither used nor deleted: [run] fails the test on a delete. *)
  let base_path = temp_dir "ws-unrecorded-" in
  let work = Result.get_ok (M.scoped_work_volume_name ~base_path ~keeper_name) in
  finalize ~base_path ~teardown:(Error "guest state unknown")
    ~remove:(remove ~base_path ~listing:(volumes [ work ]));
  written (finish ~base_path ~created_at:second ~present:[ work ]);
  Alcotest.(check bool) "an unrecorded volume of the removed Keeper is set aside" true
    (Volume_record.withheld (volume_record ~base_path ~keeper_name) ~volume:work);
  (* Losing a committed record is different from starting in a fresh folder.
     A remaining preservation file permits neither removal nor adoption. *)
  let primary = Volume_record.path ~base_path ~keeper_name in
  Sys.remove primary;
  let no_command ~timeout_sec:_ _ =
    Alcotest.fail "a missing primary must stop recovery before any container command"
  in
  Alcotest.(check bool) "removal cannot finish from the preservation file" true
    (Result.is_error
       (Runtime.finish_apple_volume_removal_with ~run:no_command ~timeout_sec:5.0
          ~base_path ~keeper_name ~created_at:second ~sandbox_image:"base"));
  Alcotest.(check bool) "no work volume is offered to another Keeper" true
    (Result.is_error
       (M.resolve_apple_volume_names_with ~base_path ~keeper_name ~created_at:second
          ~list:(fun () -> Ok [ work ])));
  Alcotest.(check bool) "no replacement record was invented" false (Sys.file_exists primary);
  Alcotest.(check bool) "the recovery evidence still prevents treating this as a new folder" true
    (Result.is_error (Volume_record.load ~base_path ~keeper_name));
  let base_path = temp_dir "ws-other-keeper-" in
  let work = Result.get_ok (M.scoped_work_volume_name ~base_path ~keeper_name) in
  written (finish ~base_path ~created_at:second ~present:[ work ]);
  written (Volume_record.note_in_use ~base_path ~keeper_name ~created_at:first ~volume:work);
  written (finish ~base_path ~created_at:second ~present:[ work ]);
  Alcotest.(check string) "another Keeper's record" "the operator chooses"
    (starts_on ~base_path ~created_at:second ~present:[ work ])
;;

let test_a_moved_folder_keeps_its_volume_record_and_a_copy_does_not () =
  let root = temp_dir "ws-moved-" in
  let keeper_name = "alice" in
  let folder name = Filename.concat root name in
  let note ~base_path =
    let volume = Result.get_ok (M.scoped_work_volume_name ~base_path ~keeper_name) in
    written
      (Volume_record.note_in_use ~base_path ~keeper_name ~created_at:"2026-12-01T00:00:00Z"
         ~volume);
    volume
  in
  let left ~base_path =
    match volume_record ~base_path ~keeper_name with
    | None -> Alcotest.fail "the record is missing"
    | Some record ->
      List.map (fun { Volume_record.left_volume; _ } -> left_volume) record.leftovers
  in
  Unix.mkdir (folder "old") 0o755;
  let first = note ~base_path:(folder "old") in
  Unix.rename (folder "old") (folder "new");
  ignore (note ~base_path:(folder "new") : string);
  Alcotest.(check (list string)) "the volume used before the move is remembered" [ first ]
    (left ~base_path:(folder "new"));
  Unix.mkdir (folder "copy") 0o755;
  let copied = Volume_record.path ~base_path:(folder "copy") ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname copied);
  Fs_compat.save_file copied
    (Fs_compat.load_file (Volume_record.path ~base_path:(folder "new") ~keeper_name));
  ignore (note ~base_path:(folder "copy") : string);
  Alcotest.(check (list string)) "a copy starts its own record" []
    (left ~base_path:(folder "copy"))
;;

let test_an_unreadable_volume_record_names_no_volume () =
  let base_path = temp_dir "ws-unreadable-" in
  let keeper_name = "alice" in
  let path = Volume_record.path ~base_path ~keeper_name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path {|{"workspace":"/ws","used":null,"removal":"later","leftovers":[]}|};
  match
    M.resolve_apple_volume_names_with
      ~list:(fun () -> Ok []) ~base_path ~keeper_name ~created_at:"2026-12-26T00:00:00Z"
  with
  | Ok _ -> Alcotest.fail "a volume was chosen without its record"
  | Error detail ->
    Alcotest.(check bool) "the error names the file" true
      (Astring.String.is_infix ~affix:path detail)
;;

let test_a_running_guests_volumes_are_read_from_its_mounts () =
  let module Plan = Masc.Keeper_microvm_boot_plan in
  let base_path = "/tmp/ws-adopt" in
  let keeper_name = "alice" in
  let named = function Ok name -> name | Error detail -> Alcotest.fail detail in
  let scoped_work = named (M.scoped_work_volume_name ~base_path ~keeper_name) in
  let scoped_build = named (M.scoped_build_volume_name ~base_path ~keeper_name) in
  let legacy_work = named (M.work_volume_name ~keeper_name) in
  let legacy_build = named (M.build_volume_name ~keeper_name) in
  let observed work build =
    Masc.Keeper_turn_sandbox_runtime_start_failure.observed_apple_volume_names
      ~base_path ~keeper_name
      [ Plan.Host_dir { source = "/tmp"; destination = "/shim"; read_only = true }
      ; Plan.Named_volume { name = work; destination = M.work_volume_guest_root }
      ; Plan.Named_volume { name = build; destination = M.build_volume_guest_root }
      ]
  in
  let check label expected answer =
    Alcotest.(check (pair (option string) (option string))) label expected answer
  in
  check "both carry the workspace" (Some scoped_work, Some scoped_build)
    (observed scoped_work scoped_build);
  check "a guest booted before the build volume was renamed" (Some legacy_work, Some legacy_build)
    (observed legacy_work legacy_build);
  check "a legacy work volume with this workspace's build volume"
    (Some legacy_work, Some scoped_build)
    (observed legacy_work scoped_build);
  let other = named (M.scoped_build_volume_name ~base_path:"/tmp/ws-other" ~keeper_name) in
  check "another workspace's build volume is not this Keeper's" (Some legacy_work, None)
    (observed legacy_work other);
  let numbered ~base_path = named (M.numbered_work_volume_name ~base_path ~keeper_name ~number:2) in
  check "a numbered work volume" (Some (numbered ~base_path), Some scoped_build)
    (observed (numbered ~base_path) scoped_build);
  check "another workspace's numbered volume is not this Keeper's" (None, Some scoped_build)
    (observed (numbered ~base_path:"/tmp/ws-other") scoped_build);
  check "a number is only for the work volume" (Some scoped_work, None)
    (observed scoped_work (numbered ~base_path))
;;

let test_resolve_apple_volume_names_prefers_scoped_over_legacy () =
  let base_path = "/tmp/ws-scoped-priority" in
  let keeper_name = "alice" in
  let scoped_work =
    match M.scoped_work_volume_name ~base_path ~keeper_name with
    | Ok v -> v
    | Error detail -> Alcotest.fail detail
  in
  let scoped_build =
    match M.scoped_build_volume_name ~base_path ~keeper_name with
    | Ok v -> v
    | Error detail -> Alcotest.fail detail
  in
  let legacy_work =
    match M.work_volume_name ~keeper_name with
    | Ok v -> v
    | Error detail -> Alcotest.fail detail
  in
  let resolve list =
    Masc.Keeper_turn_sandbox_runtime.For_testing_microvm.resolve_apple_volume_names_with
      ~list ~base_path ~keeper_name ~created_at:"2026-12-26T00:00:00Z"
  in
  let check label expected listed =
    match resolve (fun () -> Ok listed) with
    | Ok names -> Alcotest.(check bool) label true (names = expected)
    | Error detail -> Alcotest.fail detail
  in
  check "the scoped volume comes before a legacy one"
    (`Workspace_scoped (scoped_work, scoped_build))
    [ legacy_work; scoped_work ];
  (* The legacy work volume stays in use, and the build volume boot deletes is
     still this workspace's own. *)
  check "a legacy volume alone" (`Legacy (legacy_work, scoped_build)) [ legacy_work ];
  check "a new Keeper" (`Workspace_scoped (scoped_work, scoped_build)) [];
  Alcotest.(check bool) "a listing that fails names no volume" true
    (Result.is_error (resolve (fun () -> Error "daemon down")))
;;

let test_policy_network_rollback_on_inspect_failure () =
  with_eio_fs @@ fun () ->
  let module Turn = Masc.Keeper_turn_sandbox_runtime in
  let context = Eio_context.snapshot_state () in
  let dir = temp_dir "policy-rb-" in
  let bin = Filename.concat dir "bin" in
  let base = Filename.concat dir "base" in
  List.iter (fun path -> Unix.mkdir path 0o755) [ bin; base ];
  let cli = Filename.concat bin "container" in
  let log = Filename.concat dir "calls" in
  let keeper_name = "policy-rb" in
  let masc = Filename.concat base ".masc" in
  let microvm = Filename.concat masc "microvm" in
  let shim_dir = Filename.concat microvm "shim" in
  List.iter (fun path -> Unix.mkdir path 0o755) [ masc; microvm; shim_dir ];
  let shim = Filename.concat shim_dir M.shim_binary_name in
  Out_channel.with_open_bin shim (fun channel -> output_string channel current_shim_fixture);
  Unix.chmod shim 0o755;
  Out_channel.with_open_bin (Filename.concat shim_dir M.shim_sidecar_name)
    (fun channel -> output_string channel
      (Agent_core_sha256.hex current_shim_fixture ^ "  masc-exec-shim\n"));
  Out_channel.with_open_bin cli (fun channel ->
    Printf.fprintf channel {|#!/bin/sh
log=%s
printf '%%s\n' "$*" >> "$log"
case "$1" in
  stop|delete) exit 0 ;;
  inspect) exit 1 ;;
  image) printf '[{}]\n'; exit 0 ;;
  volume)
    case "$2" in
      inspect|create|delete) exit 0 ;;
      list) printf '[]\n'; exit 0 ;;
      *) exit 99 ;;
    esac ;;
  list) printf '[]\n'; exit 0 ;;
  network)
    case "$2" in
      list) printf '[]\n'; exit 0 ;;
      create) exit 0 ;;
      inspect) printf 'gateway unavailable\n' >&2; exit 1 ;;
      delete) exit 0 ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
|} (Filename.quote log));
  Unix.chmod cli 0o755;
  let previous_path = Sys.getenv "PATH" in
  Unix.putenv "PATH" (bin ^ ":" ^ previous_path);
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    Unix.putenv "PATH" previous_path;
    remove_snapshot_fixture dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  (match Masc.Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error));
  let config = Masc.Workspace.default_config base in
  let meta = { (microvm_meta ~name:keeper_name) with network_mode = Profile.Network_policy } in
  let runtime = Turn.create ~config ~meta ~image:(Ok "trim-fixture")
    ~network_mode:Profile.Network_policy () in
  (match Turn.microvm_remote_endpoint ~timeout_sec:5. runtime with
   | Error detail ->
     Alcotest.(check bool) "failed on policy network inspect" true
       (Astring.String.is_infix ~affix:"microvm_policy_network_unreadable" detail)
   | Ok _ -> Alcotest.fail "inspect failure must fail boot");
  let calls = In_channel.with_open_bin log In_channel.input_all |> String.split_on_char '\n' in
  let net_name = M.policy_network_name ~keeper_name in
  Alcotest.(check bool) "policy network was created" true
    (List.exists
       (fun line ->
          String.starts_with ~prefix:"network create " line
          && Astring.String.is_infix ~affix:net_name line)
       calls);
  Alcotest.(check bool) "newly created policy network was rolled back after inspect failure" true
    (List.mem ("network delete " ^ net_name) calls);
  (* Also verify cancellation during gateway_of_network still rolls back via Eio.Cancel.protect. *)
  let inspect_started = Filename.concat dir "inspect-started" in
  let cancel_log = Filename.concat dir "calls-cancel" in
  let cancel_keeper = "policy-rb-c" in
  Out_channel.with_open_bin cli (fun channel ->
    Printf.fprintf channel {|#!/bin/sh
log=%s
started=%s
printf '%%s\n' "$*" >> "$log"
case "$1" in
  stop|delete) exit 0 ;;
  inspect) exit 1 ;;
  image) printf '[{}]\n'; exit 0 ;;
  volume)
    case "$2" in
      inspect|create|delete) exit 0 ;;
      list) printf '[]\n'; exit 0 ;;
      *) exit 99 ;;
    esac ;;
  list) printf '[]\n'; exit 0 ;;
  network)
    case "$2" in
      list) printf '[]\n'; exit 0 ;;
      create) exit 0 ;;
      inspect) : > "$started"; sleep 5; exit 1 ;;
      delete) exit 0 ;;
      *) exit 99 ;;
    esac ;;
  *) exit 99 ;;
esac
|} (Filename.quote cancel_log) (Filename.quote inspect_started));
  Unix.chmod cli 0o755;
  let cancel_meta = { (microvm_meta ~name:cancel_keeper) with network_mode = Profile.Network_policy } in
  let cancel_runtime = Turn.create ~config ~meta:cancel_meta ~image:(Ok "trim-fixture")
    ~network_mode:Profile.Network_policy () in
  let rec wait_started n =
    if Sys.file_exists inspect_started || n <= 0
    then ()
    else (
      Eio_unix.sleep 0.02;
      wait_started (n - 1))
  in
  Eio.Fiber.first
    (fun () -> ignore (Turn.microvm_remote_endpoint ~timeout_sec:5. cancel_runtime))
    (fun () -> wait_started 150);
  Alcotest.(check bool) "reached blocking network inspect before cancelling" true
    (Sys.file_exists inspect_started);
  let cancel_calls =
    In_channel.with_open_bin cancel_log In_channel.input_all |> String.split_on_char '\n'
  in
  let cancel_net = M.policy_network_name ~keeper_name:cancel_keeper in
  Alcotest.(check bool) "cancelled boot created policy network" true
    (List.exists
       (fun line ->
          String.starts_with ~prefix:"network create " line
          && Astring.String.is_infix ~affix:cancel_net line)
       cancel_calls);
  Alcotest.(check bool) "cancelled boot rolled back newly created policy network under Cancel.protect" true
    (List.mem ("network delete " ^ cancel_net) cancel_calls)
;;

let test_policy_network_delete_and_sweep_safety () =
  Alcotest.(check bool)
    "non-policy network refused"
    true
    (Result.is_error
       (M.policy_network_delete_argv_for Backend.Apple_container ~network_name:"default"));
  (match
     M.policy_network_delete_argv_for
       Backend.Apple_container
       ~network_name:"masc-egress-policy-orphan"
   with
   | Ok [ "container"; "network"; "delete"; "masc-egress-policy-orphan" ] -> ()
   | Ok argv -> Alcotest.failf "unexpected delete argv: %s" (String.concat " " argv)
   | Error detail -> Alcotest.fail detail);
  let networks =
    ref
      [ "default"
      ; M.policy_network_name ~keeper_name:"declared"
      ; M.policy_network_name ~keeper_name:"busy"
      ; M.policy_network_name ~keeper_name:"orphan"
      ]
  in
  let deleted = ref [] in
  let containers_json =
    Yojson.Safe.to_string
      (`List
         [ `Assoc
             [ "id", `String "masc-keeper-vm-busy-net-policy-abcd1234"
             ; ( "configuration"
               , `Assoc
                   [ ( "labels"
                     , `Assoc
                         [ "masc.mcp.component", `String "keeper-sandbox"
                         ; "masc.mcp.base_path_hash", `String "abcd1234"
                         ; "masc.mcp.kind", `String "persistent"
                         ; "masc.mcp.keeper", `String "busy"
                         ] )
                   ; "networks", `List [ `Assoc [ "network", `String (M.policy_network_name ~keeper_name:"busy") ] ]
                   ] )
             ]
         ])
  in
  let run ~timeout_sec:_ = function
    | [ "container"; "network"; "list"; "--format"; "json" ] ->
      let payload =
        `List (List.map (fun id -> `Assoc [ "id", `String id ]) !networks)
        |> Yojson.Safe.to_string
      in
      Unix.WEXITED 0, payload, ""
    | [ "container"; "list"; "--all"; "--format"; "json" ] ->
      Unix.WEXITED 0, containers_json, ""
    | [ "container"; "network"; "delete"; name ] ->
      deleted := name :: !deleted;
      networks := List.filter (fun n -> not (String.equal n name)) !networks;
      Unix.WEXITED 0, "", ""
    | argv -> Alcotest.failf "unexpected argv: %s" (String.concat " " argv)
  in
  let outcome =
    Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_apple_policy_networks_with
      ~run
      ~timeout_sec:5.0
      ~protected_keeper_names:[ "declared" ]
      ~revalidate:(fun () -> Ok ())
  in
  Alcotest.(check (list string))
    "only dead unattached orphan network is deleted"
    [ M.policy_network_name ~keeper_name:"orphan" ]
    outcome.removed;
  Alcotest.(check int) "no sweep failures" 0 (List.length outcome.failed);
  Alcotest.(check (list string))
    "declared, busy, and default networks remain"
    [ "default"
    ; M.policy_network_name ~keeper_name:"declared"
    ; M.policy_network_name ~keeper_name:"busy"
    ]
    !networks;
  networks := M.policy_network_name ~keeper_name:"orphan2" :: !networks;
  let reval_outcome =
    Masc.Keeper_turn_sandbox_runtime.sweep_abandoned_apple_policy_networks_with
      ~run
      ~timeout_sec:5.0
      ~protected_keeper_names:[ "declared" ]
      ~revalidate:(fun () -> Error "roster changed")
  in
  Alcotest.(check (list string)) "revalidation failure deletes nothing" [] reval_outcome.removed;
  Alcotest.(check bool)
    "orphan2 preserved on revalidation failure"
    true
    (List.mem (M.policy_network_name ~keeper_name:"orphan2") !networks)
;;

let () =
  Alcotest.run
    "keeper_sandbox_microvm"
    [ ( "lifecycle"
      , [ Alcotest.test_case "unrelated Keeper bypasses a slow guest" `Quick
            test_unrelated_keeper_prepares_while_one_guest_is_slow
        ; Alcotest.test_case "inventory excludes adoption through deletion" `Quick
            test_inventory_excludes_adoption_until_deletion_finishes
        ; Alcotest.test_case "cancelled waiter does not strand inventory" `Quick
            test_cancelled_waiter_does_not_strand_inventory
        ; Alcotest.test_case "cancelled inventory wait reopens admission" `Quick
            test_cancelled_inventory_wait_reopens_keeper_admission
        ; Alcotest.test_case "failed lifecycle releases ownership" `Quick
            test_failed_lifecycle_releases_its_keeper_and_inventory
        ; Alcotest.test_case "borrowed scope rejects wrong and expired owners" `Quick
            test_borrowed_scope_rejects_wrong_owner_and_expired_use
        ; Alcotest.test_case "borrow drain retains Keeper and inventory ownership" `Quick
            (test_borrow_drain_retains_keeper_and_inventory ~owner_raises:false)
        ; Alcotest.test_case "owner failure drains before releasing ownership" `Quick
            (test_borrow_drain_retains_keeper_and_inventory ~owner_raises:true)
        ; Alcotest.test_case "failed borrower leaves owner usable" `Quick
            test_failed_borrow_releases_without_poisoning_owner
        ; Alcotest.test_case "cancelled caller cannot admit a borrow" `Quick
            test_cancelled_caller_cannot_admit_borrow
        ; Alcotest.test_case "existing scope borrows while inventory waits" `Quick
            test_existing_scope_borrows_while_inventory_waits
        ; Alcotest.test_case "admitted borrow is protected across cancellation" `Quick
            test_admitted_borrow_is_cancellation_protected ])
    ; ( "argv"
      , [ Alcotest.test_case "omits flags container rejects" `Quick
            test_omits_flags_container_rejects
        ; Alcotest.test_case "keeps the hardening container accepts" `Quick
            test_keeps_the_hardening_container_accepts
        ; Alcotest.test_case "never mounts the host playground" `Quick
            test_never_mounts_the_host_playground
        ; Alcotest.test_case "closed network is spelled on the command" `Quick
            test_closed_network_is_spelled_on_the_command
        ; Alcotest.test_case "policy network inspect omits --format, list keeps it" `Quick
            test_policy_network_inspect_omits_the_flag_list_keeps_it
        ; Alcotest.test_case "policy gateway requires one strict IPv4 observation" `Quick
            test_policy_gateway_requires_one_strict_ipv4_observation
        ; Alcotest.test_case "image probe uses structured evidence" `Quick
            test_image_probe_uses_structured_evidence
        ; Alcotest.test_case "the inspect shape follows the runtime" `Quick
            test_the_inspect_shape_follows_the_runtime
        ; Alcotest.test_case "image lock marker is read from inspect JSON" `Quick
            test_image_lock_marker_is_read_from_inspect_json
        ; Alcotest.test_case "live structured image probe" `Slow
            test_live_structured_image_probe
        ; Alcotest.test_case "image admission inspects once" `Quick
            test_image_admission_inspects_once
        ; Alcotest.test_case "an absent image is refused, not built"
            `Slow test_live_an_absent_image_is_refused_not_built
        ; Alcotest.test_case "a missing image gives backend-supported recovery" `Quick
            test_a_missing_image_names_supported_recovery_for_its_backend
        ; Alcotest.test_case "lists only this Keeper's Apple Container VM" `Quick
            test_live_container_listing_is_scoped_to_the_keeper
        ; Alcotest.test_case "startup sweep serializes inventory with boot" `Quick
            test_startup_sweep_serializes_inventory_with_boot
        ; Alcotest.test_case "sweep failure does not poison lifecycle" `Quick
            (fun () -> test_sweep_exception_does_not_poison_lifecycle (fun () -> raise Exit))
        ; Alcotest.test_case "sweep cancellation propagates without poisoning lifecycle" `Quick
            (fun () -> test_sweep_exception_does_not_poison_lifecycle (fun () ->
               Eio.Cancel.sub (fun cancel_context ->
                 Eio.Cancel.cancel cancel_context Exit;
                 Eio.Cancel.check cancel_context)))
        ; Alcotest.test_case "startup maintenance is owned by its switch" `Quick
            test_startup_maintenance_is_owned_by_its_switch
        ; Alcotest.test_case "runtime sweep preserves a declared guest with a dead owner" `Quick
            test_runtime_sweep_preserves_declared_guest
        ; Alcotest.test_case "runtime sweep rechecks guest ownership" `Quick
            test_runtime_sweep_rechecks_guest_owner
        ; Alcotest.test_case "runtime sweep rechecks roster after inspect" `Quick
            test_runtime_sweep_rechecks_roster_after_inspect
        ; Alcotest.test_case "skips listing when CLI is unavailable" `Quick
            test_sweep_skips_listing_when_cli_is_unavailable
        ] )
    ; ( "live"
      , [ Alcotest.test_case "a mode change removes the old guest" `Slow
            test_live_a_mode_change_removes_the_old_guest
        ; Alcotest.test_case "a moved proxy port replaces the guest" `Slow
            test_live_a_moved_proxy_port_replaces_the_guest
        ] )
    ; ( "adoption"
      , [ Alcotest.test_case "a policy guest is not adopted once its listener is gone"
            `Quick test_a_policy_guest_is_not_adopted_once_its_listener_is_gone
        ; Alcotest.test_case "a rebound lane replaces the guest it no longer matches"
            `Quick test_a_rebound_lane_replaces_the_guest_it_no_longer_matches
        ; Alcotest.test_case "the other modes are untouched by the route check"
            `Quick test_the_other_modes_are_untouched_by_the_route_check
        ] )
    ; ( "turn"
      , [ Alcotest.test_case "factory resolves to a profile-carrying runtime" `Quick
            test_factory_resolves_microvm_to_a_profile_carrying_runtime
        ; Alcotest.test_case "guest target follows the factory contract" `Quick
            test_guest_target_follows_the_factory_contract
        ; Alcotest.test_case "guest target refuses a profile mismatch" `Quick
            test_guest_target_refuses_a_profile_mismatch
        ; Alcotest.test_case "docker-shaped exec refuses a microvm keeper" `Quick
            test_docker_shaped_exec_refuses_a_microvm_keeper
        ; Alcotest.test_case "execution location names the guest root" `Quick
            test_execution_location_names_the_guest_root
        ; Alcotest.test_case "a refused Execute cwd names the guest lane" `Quick
            test_refused_execute_cwd_names_the_guest_lane
        ; Alcotest.test_case "turn start argv shape" `Quick
            test_turn_start_argv_shape
        ; Alcotest.test_case "inspect state parser" `Quick
            test_inspect_state_parser
        ; Alcotest.test_case "unbooted microvm guest skips freshness scan" `Quick
            test_unbooted_microvm_guest_is_not_booted_and_skips_freshness_scan
        ; Alcotest.test_case "colliding guest names keep readiness scoped" `Quick
            test_colliding_guest_names_keep_readiness_scoped
        ; Alcotest.test_case "live guest cat (MASC_MICROVM_LIVE=1)" `Slow
            test_live_turn_runtime_cat
        ] )
    ; ( "work volume"
      , [ Alcotest.test_case "nerdctl ensure confirms persistent volume identity" `Quick
            test_nerdctl_volume_ensure_confirms_persistent_identity
        ; Alcotest.test_case "work volume is named and mounted at its root" `Quick
            test_work_volume_is_named_and_mounted_at_its_root
        ; Alcotest.test_case "create argv carries a size" `Quick
            test_volume_create_argv_carries_a_size
        ; Alcotest.test_case "volume repair argv grants only CAP_SYS_ADMIN" `Quick
            test_volume_repair_argv_grants_only_sys_admin
        ; Alcotest.test_case "volume repair script runs e2fsck after unmount" `Quick
            test_volume_repair_script_runs_e2fsck_after_unmount
        ; Alcotest.test_case "volume repair script refuses a mounted volume" `Quick
            test_volume_repair_script_refuses_a_mounted_volume
        ; Alcotest.test_case "trim names preserve existing helpers and bound long names" `Quick
            test_trim_names_fit_apple_and_distinguish_long_keepers
        ; Alcotest.test_case "Apple provisioning refuses unowned volume helpers" `Quick
            test_apple_provision_refuses_unowned_volume_helpers
        ; Alcotest.test_case "Apple provisioning requires a confirmed work claim" `Quick
            test_apple_provision_requires_a_confirmed_work_claim
        ; Alcotest.test_case "teardown preserves unowned volume helpers" `Quick
            test_teardown_preserves_unowned_volume_helpers
        ; Alcotest.test_case "teardown attempts every guest after helper or guest errors" `Quick
            test_teardown_removes_guests_despite_unowned_helper
        ; Alcotest.test_case "boot confirms previous guests absent before provisioning" `Quick
            test_boot_confirms_previous_guests_absent_before_provisioning
        ; Alcotest.test_case "warm adoption does not remove other network modes" `Quick
            test_warm_adoption_does_not_remove_other_network_modes
        ; Alcotest.test_case "pre-boot refusals retain durable identity and recheck shim bytes" `Quick
            test_preboot_refusals_retain_durable_identity_and_recheck_shim
        ; Alcotest.test_case "shim travels read-only with its config" `Quick
            test_shim_travels_read_only_with_its_config
        ; Alcotest.test_case "a guest mounts its own image's shim config" `Quick
            test_a_guest_mounts_its_own_images_shim_config
        ; Alcotest.test_case "the shim sidecar decides the boot" `Quick
            test_the_shim_sidecar_decides_the_boot
        ; Alcotest.test_case "a shim of another source refuses the replacement" `Quick
            test_a_shim_of_another_source_refuses_the_replacement
        ; Alcotest.test_case "a shim of another source removes no process-bound guest" `Quick
            test_a_shim_of_another_source_removes_no_process_bound_guest
        ; Alcotest.test_case "the box the TOML names is the box the shim is asked for" `Quick
            test_the_box_the_toml_names_is_the_box_the_shim_is_asked_for
        ; Alcotest.test_case "keeper work root is created as root with a mode" `Quick
            test_keeper_work_root_is_created_as_root_with_a_mode
        ; Alcotest.test_case "work volume mounted probe reads /proc/mounts" `Quick
            test_work_volume_mounted_probe_reads_proc_mounts
        ; Alcotest.test_case "work volume mounted probe grep against fixture mounts" `Quick
            test_work_volume_mounted_probe_grep_against_fixture_mounts
        ; Alcotest.test_case "work volume admission keeps failed probes unverified" `Quick
            test_work_volume_admission_keeps_failed_probes_unverified
        ; Alcotest.test_case "keeper work root admission keeps failed probes unverified" `Quick
            test_keeper_work_root_admission_keeps_failed_probes_unverified
        ; Alcotest.test_case "keeper work root write probe runs as the keeper" `Quick
            test_keeper_work_root_write_probe_runs_as_the_keeper
        ; Alcotest.test_case "running guest is a remote endpoint" `Quick
            test_running_guest_is_a_remote_endpoint
        ; Alcotest.test_case
            "shim exec prefix for microsandbox probe omits stream"
            `Quick
            test_shim_exec_prefix_for_microsandbox_probe_omits_stream
        ] )
    ; ( "work volume provisioning"
      , [ Alcotest.test_case "volume names parse from the listing" `Quick
            test_volume_names_of_json_reads_ids
        ; Alcotest.test_case "listing must be an array" `Quick
            test_volume_names_of_json_refuses_non_arrays
        ; Alcotest.test_case "listing requires identifiable rows" `Quick
            test_volume_names_require_an_unambiguous_name_for_every_row
        ; Alcotest.test_case "exit 0 is present" `Quick
            test_volume_probe_exit_zero_is_present
        ; Alcotest.test_case "exit 1 is confirmed against the listing" `Quick
            test_volume_probe_confirms_exit_one_against_the_listing
        ; Alcotest.test_case "ambiguity is never read as absence" `Quick
            test_volume_probe_refuses_to_guess
        ] )
    ; ( "build volume"
      , [ Alcotest.test_case "build volume is named and mounted at its root" `Quick
            test_build_volume_name_is_keeper_scoped
        ; Alcotest.test_case "build volume name refuses unsafe names" `Quick
            test_build_volume_name_refuses_unsafe_names
        ; Alcotest.test_case "build volume mount targets the guest root" `Quick
            test_build_volume_mount_targets_the_guest_root
        ; Alcotest.test_case "apple volume delete argv names the volume" `Quick
            test_apple_volume_delete_argv_names_the_volume
        ; Alcotest.test_case "dissolution removes both volumes of the keeper" `Quick
            test_dissolution_removes_both_volumes_of_the_keeper
        ; Alcotest.test_case "a failed work delete still deletes the build volume" `Quick
            test_a_failed_work_delete_still_deletes_the_build_volume
        ; Alcotest.test_case "a volume still listed is an error" `Quick
            test_a_volume_still_listed_is_an_error
        ; Alcotest.test_case "an unreadable volume listing is an error" `Quick
            test_an_unreadable_volume_listing_is_an_error
        ; Alcotest.test_case "msb volume creation requires an identified inventory" `Quick
            test_msb_volume_creation_requires_an_identified_inventory
        ; Alcotest.test_case "a malformed volume listing does not prove removal" `Quick
            test_a_malformed_volume_listing_does_not_prove_removal
        ; Alcotest.test_case "claims marker decode is strict" `Quick
            test_volume_claims_decode_is_strict
        ; Alcotest.test_case "claims helper report decode is strict" `Quick
            test_volume_claim_helper_report_decode_is_strict
        ; Alcotest.test_case "add script is idempotent and only inserts" `Quick
            test_claim_scripts_add_is_idempotent_and_only_inserts
        ; Alcotest.test_case "claim scripts refuse a marker they do not understand" `Quick
            test_claim_scripts_refuse_a_marker_they_do_not_understand
        ; Alcotest.test_case "claim scripts refuse an existing marker without cmp" `Quick
            test_claim_scripts_refuse_existing_marker_without_cmp
        ; Alcotest.test_case "malformed marker cannot authorize volume deletion" `Quick
            test_malformed_marker_cannot_authorize_volume_deletion
        ; Alcotest.test_case "release script drops only our claim" `Quick
            test_claim_scripts_release_the_last_claim_and_keep_others
        ; Alcotest.test_case "a release that is asked again answers the same" `Quick
            test_a_release_that_is_asked_again
        ; Alcotest.test_case "a release says first that it leaves" `Quick
            test_a_release_says_first_that_it_leaves
        ; Alcotest.test_case "claims argv carries the claimant and validates it" `Quick
            test_claims_read_argv_and_claimant_validation
        ; Alcotest.test_case "release keeps both volumes when the claim was sole" `Quick
            test_release_keeps_both_volumes_when_the_claim_was_sole
        ; Alcotest.test_case "release does not delete on extra helper output" `Quick
            test_release_does_not_delete_on_extra_helper_output
        ; Alcotest.test_case "release keeps volumes for the remaining claimants" `Quick
            test_release_keeps_volumes_for_the_remaining_claimants
        ; Alcotest.test_case "release skips on legacy, foreign and failed reads" `Quick
            test_release_skips_on_legacy_absent_and_unreadable_and_foreign_markers
        ; Alcotest.test_case "release releases our claim but keeps volumes for containers" `Quick
            test_release_releases_our_claim_but_keeps_volumes_for_containers
        ; Alcotest.test_case "release releases the claim when the owner listing fails" `Quick
            test_release_releases_the_claim_when_the_owner_listing_fails
        ; Alcotest.test_case "add records a claim and refuses a present helper" `Quick
            test_add_records_and_refuses_a_present_helper
        ; Alcotest.test_case "add requires an exact success report" `Quick
            test_add_requires_an_exact_success_report
        ; Alcotest.test_case "recreate shares the work volume's commands" `Quick
            test_recreate_apple_build_volume_shares_the_work_volume_commands
        ; Alcotest.test_case "work create timeout reconciles confirmed presence" `Quick
            (check_apple_volume_timeout ~completion:Process_timeout ~build:false ~state:Confirmed_present)
        ; Alcotest.test_case "build create timeout reconciles confirmed presence" `Quick
            (check_apple_volume_timeout ~build:true ~state:Confirmed_present)
        ; Alcotest.test_case "create timeout with absent volume remains a failure" `Quick
            (check_apple_volume_timeout ~build:false ~state:Still_absent)
        ; Alcotest.test_case "create timeout with unreadable volume remains a failure" `Quick
            (check_apple_volume_timeout ~build:true ~state:Probe_unreadable)
        ; Alcotest.test_case "non-timeout create failure never reconciles" `Quick
            test_apple_volume_non_timeout_failure_is_not_reconciled
        ; Alcotest.test_case "volume create preserves gate refusal and cancellation" `Quick
            test_apple_volume_create_preserves_gate_and_cancellation
        ; Alcotest.test_case "plan never deletes real build output" `Quick
            test_plan_build_link_never_deletes_real_build_output
        ; Alcotest.test_case "build link target is flat and unique per checkout" `Quick
            test_build_link_target_is_flat_and_unique_per_checkout
        ; Alcotest.test_case "build link target refuses ambiguous paths" `Quick
            test_build_link_target_refuses_ambiguous_paths
        ; Alcotest.test_case "build scan argv runs as the keeper in the work root" `Quick
            test_build_scan_argv_runs_as_the_keeper_in_the_work_root
        ; Alcotest.test_case "build scan rows of output parses the three shapes" `Quick
            test_build_scan_rows_of_output_parses_the_three_shapes
        ; Alcotest.test_case "build scan refuses malformed and truncated streams" `Quick
            test_build_scan_rows_of_output_refuses_malformed_streams
        ; Alcotest.test_case "build link rows of scan decides purely" `Quick
            test_build_link_rows_of_scan_decides_purely
        ; Alcotest.test_case "invalid path retains its refusal reason" `Quick
            test_invalid_build_link_path_keeps_its_refusal_reason
        ; Alcotest.test_case "invalid path keeps a real directory" `Quick
            test_invalid_build_link_path_keeps_a_real_directory
        ; Alcotest.test_case "build link warning is static and state aware" `Quick
            test_build_link_warning_is_static_and_state_aware
        ; Alcotest.test_case "boot removal deletes only unkept dune build output" `Quick
            test_build_output_removal_script_removes_only_unkept_dune_output
        ; Alcotest.test_case "boot removal skips a keeper root that does not exist" `Quick
            test_build_output_removal_script_skips_a_missing_keeper_root
        ; Alcotest.test_case "boot removal keeps a checkout named by a newline" `Quick
            test_build_output_removal_script_keeps_a_checkout_named_by_a_newline
        ; Alcotest.test_case "build link actions only includes create" `Quick
            test_build_link_actions_only_includes_create
        ; Alcotest.test_case "build link targets include already-correct links" `Quick
            test_build_link_targets_include_already_correct_links
        ; Alcotest.test_case "build link apply sends pairs in argv" `Quick
            test_build_link_apply_argv_carries_positional_pairs
        ; Alcotest.test_case "build link apply with no actions is no request" `Quick
            test_build_link_apply_with_no_actions_is_no_request
        ; Alcotest.test_case "build input wrapper selects one interpreter" `Quick
            test_build_input_wrapper_selects_one_interpreter
        ; Alcotest.test_case "build scan preserves newlines and tabs as data" `Quick
            test_build_scan_does_not_turn_newlines_into_checkout_rows
        ; Alcotest.test_case "build link apply preserves racing entries and continues" `Quick
            test_build_link_apply_preserves_racing_entries_and_continues
        ; Alcotest.test_case "build link input is checked before effects" `Quick
            test_build_link_input_is_checked_before_effects
        ; Alcotest.test_case "build target input is checked before effects" `Quick
            test_build_target_input_is_checked_before_effects
        ; Alcotest.test_case "build requests stay under the exec limits" `Quick
            test_build_requests_stay_under_the_exec_limits
        ; Alcotest.test_case "build target mkdir argv runs as root for every target" `Quick
            test_build_target_mkdir_argv_runs_as_root_for_every_target
        ; Alcotest.test_case "workspace-scoped volume removal deletes owned and protects active" `Quick
            test_workspace_scoped_volume_removal_and_protection
        ; Alcotest.test_case "a boot neither deletes nor uses a volume left by a removal" `Quick
            test_a_boot_does_not_delete_or_use_a_volume_whose_removal_is_unfinished
        ; Alcotest.test_case "a removal not recorded in full hands over no files" `Quick
            test_a_removal_that_could_not_be_recorded_in_full_hands_over_no_files
        ; Alcotest.test_case "a moved folder keeps its volume record, a copy does not" `Quick
            test_a_moved_folder_keeps_its_volume_record_and_a_copy_does_not
        ; Alcotest.test_case "an unreadable volume record names no volume" `Quick
            test_an_unreadable_volume_record_names_no_volume
        ; Alcotest.test_case "a running guest's volumes are read from its mounts" `Quick
            test_a_running_guests_volumes_are_read_from_its_mounts
        ; Alcotest.test_case "resolve_apple_volume_names prefers existing scoped over legacy" `Quick
            test_resolve_apple_volume_names_prefers_scoped_over_legacy
        ; Alcotest.test_case "policy network newly created before inspect failure rolls back" `Quick
            test_policy_network_rollback_on_inspect_failure
        ; Alcotest.test_case "policy network delete and sweep protect declared and attached networks" `Quick
            test_policy_network_delete_and_sweep_safety
        ] )
    ; ( "guest env"
      , [ Alcotest.test_case
            "docker lane disables git terminal prompts"
            `Quick
            test_docker_lane_disables_git_terminal_prompts
        ] )
    ]
