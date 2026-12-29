(** Tests for Keeper_sandbox_read_backend.

    docker-routed reads for Docker keepers.
    These tests cover the pure path-mapping and routing logic;
    the actual [docker run] call is exercised only in environments
    where docker is available, gated through env-set integration
    tests. *)

module Workspace = Masc.Workspace
module Keeper_sandbox_read_backend = Masc.Keeper_sandbox_read_backend
module Keeper_sandbox_shell_ir_target = Masc.Keeper_sandbox_shell_ir_target
module Keeper_turn_sandbox_runtime = Masc.Keeper_turn_sandbox_runtime
module Keeper_sandbox_factory = Masc.Keeper_sandbox_factory
module Keeper_sandbox = Masc.Keeper_sandbox
module Keeper_sandbox_runtime = Masc.Keeper_sandbox_runtime
module Keeper_sandbox_remote_lane = Masc.Keeper_sandbox_remote_lane
module Keeper_sandbox_remote = Masc.Keeper_sandbox_remote
module Keeper_sandbox_microvm = Masc.Keeper_sandbox_microvm
module Keeper_microvm_backend = Masc.Keeper_microvm_backend
module Fd_accountant = Fd_accountant

(* ── Helpers ─────────────────────────────────────────────────────── *)

let with_env key value f =
  let prior = try Some (Sys.getenv key) with Not_found -> None in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () ->
      match prior with
      | Some v -> Unix.putenv key v
      | None -> Unix.putenv key "")
    f

let temp_dir () =
  let d = Filename.temp_file "keeper_sandbox_read_backend_" "" in
  Unix.unlink d;
  Unix.mkdir d 0o755;
  d

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let cleanup_fixture_dir dir =
  let rec writable path =
    if Sys.file_exists path then (
      (try Unix.chmod path 0o700 with Unix.Unix_error _ -> ());
      if (Unix.lstat path).Unix.st_kind = Unix.S_DIR
      then Array.iter (fun name -> writable (Filename.concat path name)) (Sys.readdir path))
  in
  writable dir;
  cleanup_dir dir
;;

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) @@ fun () ->
  output_string oc content

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  really_input_string ic (in_channel_length ic)

let env_file_path_from_docker_line line =
  let rec loop = function
    | "--env-file" :: path :: _ -> Some path
    | _ :: rest -> loop rest
    | [] -> None
  in
  loop (String.split_on_char ' ' line)

let docker_spawn_in_flight () =
  let snapshot = Fd_accountant.fd_snapshot () in
  List.assoc Fd_accountant.Docker_spawn snapshot.per_kind

let wait_until ~clock ~attempts predicate =
  let rec loop remaining =
    if predicate () then true
    else if remaining <= 0 then false
    else (
      Eio.Time.sleep clock 0.001;
      loop (remaining - 1))
  in
  loop attempts

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" then ()
  else if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    Unix.mkdir path 0o755)

let make_meta ~name ~sandbox =
  let json =
    `Assoc
      [
        ("name", `String name);
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok m ->
    { m with Masc.Keeper_meta_contract.sandbox_profile = sandbox }
  | Error e -> Alcotest.fail e

(* ── container_path_of_host pure mapping ─────────────────────────── *)

(* An Apple guest publishes its agent at
   [<base>/.masc/microvm/agent/<16 hex>.sock], and a socket path holds at
   most 103 bytes on macOS, where the per-user TMPDIR alone takes about
   half. A base that serves an agent is made under /tmp. *)
let agent_base_parent = "/tmp"
let agent_temp_dir () = Filename.temp_dir ~temp_dir:agent_base_parent ~perms:0o755 "masc-rb-" ""

let setup_config ?(base = temp_dir ()) name =
  Unix.mkdir (Filename.concat base Common.masc_dirname) 0o755;
  let config = Workspace.default_config base in
  let meta =
    make_meta ~name ~sandbox:Keeper_types_profile_sandbox.Docker
  in
  base, config, meta

let with_fake_docker ?(guest = false) script f =
  let dir = temp_dir () in
  let docker_path = Filename.concat dir "docker" in
  write_file docker_path (if guest then Sandbox_read_fixture.guest_payload script else script);
  Unix.chmod docker_path 0o755;
  let path =
    match Sys.getenv_opt "PATH" with
    | Some prior when String.trim prior <> "" -> dir ^ ":" ^ prior
    | _ -> dir
  in
  Fun.protect ~finally:(fun () -> cleanup_dir dir) @@ fun () ->
  with_env "MASC_TEST_FAKE_DOCKER_PATH" docker_path @@ fun () ->
  with_env "PATH" path f

(* [shim] is the script of the endpoint's shim, and [on_dial] is shell text
   every ssh runs first. *)
let with_fake_ssh ?on_dial shim f =
  let dir = temp_dir () in
  Masc.Keeper_sandbox_ssh.For_testing.set_ssh_bin_override
    (Some (Ssh_stand_in.install ?on_dial ~dir ~shim ()));
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_sandbox_ssh.For_testing.set_ssh_bin_override None;
      cleanup_dir dir)
    (fun () -> Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw f))

let fake_docker_log_path () =
  Filename.concat
    (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH"))
    "docker.log"

let test_container_path_root_maps () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let croot = Keeper_sandbox.container_root meta.name in
  match
    Keeper_sandbox_read_backend.container_path_of_host ~config ~meta
      ~host_path:host_root
  with
  | Ok mapped ->
      Alcotest.(check string) "host playground root maps to container root"
        croot mapped
  | Error e -> Alcotest.fail e

let test_container_path_nested_maps_with_suffix () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_path = Filename.concat host_root "scratch/scratch.md" in
  let croot = Keeper_sandbox.container_root meta.name in
  match
    Keeper_sandbox_read_backend.container_path_of_host ~config ~meta ~host_path
  with
  | Ok mapped ->
      Alcotest.(check string)
        "host nested path maps with suffix"
        (Filename.concat croot "scratch/scratch.md")
        mapped
  | Error e -> Alcotest.fail e

(* A microvm keeper's tree is on its work volume, so a host path
   under the keeper's bundle root maps to /masc-work/<keeper>/<suffix> whether
   or not that suffix exists on the host. The suffix here does not: the host
   bundle is bookkeeping, and the guest is the authority on what is there. *)
let test_microvm_host_path_maps_to_the_work_volume () =
  let base, config, docker = setup_config "jazz-developer" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let meta =
    { docker with
      Masc.Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Micro_vm }
  in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir host_root;
  let host_path = Filename.concat host_root "lib" in
  Alcotest.(check bool) "the suffix is absent on the host" false (Sys.file_exists host_path);
  match
    Keeper_sandbox_read_backend.container_path_of_host ~config ~meta ~host_path
  with
  | Ok mapped ->
    Alcotest.(check string) "guest volume path"
      (Filename.concat
         (Filename.concat Keeper_sandbox_microvm.work_volume_guest_root "jazz-developer")
         "lib")
      mapped
  | Error e -> Alcotest.fail e

(* A guest's /tmp stays closed: masc mounts the keeper's GitHub login there,
   and a read does not hide a token the way Execute output does. *)
let test_container_path_outside_playground_errors () =
  let base, config, docker = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let microvm =
    { docker with
      Masc.Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Micro_vm }
  in
  List.iter
    (fun (meta, outside) ->
       match
         Keeper_sandbox_read_backend.container_path_of_host ~config ~meta
           ~host_path:outside
       with
       | Ok mapped ->
         Alcotest.failf
           "expected error for outside-playground path, got Ok %s" mapped
       | Error _ -> ())
    [ docker, "/etc/passwd"; docker, "/tmp/pr_body.md"; microvm, "/tmp/pr_body.md" ]

(* ── Integration: read_file error paths
   (exercised without invoking docker) ──────────────────────────── *)

let test_read_outside_playground_returns_mapping_error () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.read_file ~config ~meta
      ~host_path:"/etc/passwd" ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected mapping error for /etc/passwd"
  | Error (Keeper_sandbox_read_backend.Read_failed msg) ->
      Alcotest.(check bool) "error mentions playground" true
        (let needle = "playground" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0)
  | Error error ->
      Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)

let test_read_missing_file_preflight_errors () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_path = Filename.concat host_root "scratch/x" in
  match
    Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected missing-file preflight error"
  | Error (Keeper_sandbox_read_backend.Missing_file msg) ->
      Alcotest.(check bool) "error mentions path_not_found" true
        (let needle = "path_not_found" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0);
      let visible = Filename.concat (Keeper_sandbox.container_root meta.name) "scratch/x" in
      Alcotest.(check bool) "missing file is named in the Keeper workspace" true
        (String_util.contains_substring msg visible);
      (* The preflight never ran a backend, so its tag names the sandbox
         profile the keeper actually has, not a docker program. *)
      Alcotest.(check bool) "preflight tag names the sandbox profile" true
        (String_util.contains_substring msg
           (Keeper_types_profile_sandbox.sandbox_profile_to_string
              meta.Masc.Keeper_meta_contract.sandbox_profile
            ^ "_read_failed"))
  | Error error ->
      Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)

(* Read on a directory must point the keeper at a tool that actually
   exists. The old message said "use the currently exposed read/listing
   tools" without naming one; the current surface directs agents to
   Execute ls. Guards against the message regressing to a phantom-tool
   reference. *)
let test_read_directory_names_a_real_listing_tool () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let dir_path = Filename.concat host_root "scratch/somedir" in
  ensure_dir dir_path;
  match
    Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path:dir_path
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected path_is_directory error for a directory"
  | Error (Keeper_sandbox_read_backend.Not_a_file msg) ->
      Alcotest.(check bool) "error reports path_is_directory" true
        (String_util.contains_substring msg "path_is_directory");
      let visible = Filename.concat (Keeper_sandbox.container_root meta.name) "scratch/somedir" in
      Alcotest.(check bool) "listing command names the directory inside the container" true
        (String_util.contains_substring msg (Printf.sprintf "argv=['ls','-la','%s']" visible))
  | Error error ->
      Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)

(* ── run_command error paths
   (exercised without invoking docker) ──────────────────────────── *)

let test_run_command_empty_argv_errors () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command ~config ~meta
      ~command_argv:[] ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected error for empty command_argv"
  | Error msg ->
      Alcotest.(check bool) "mentions empty command_argv" true
        (let needle = "command_argv is empty" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0)

let test_run_command_empty_image_errors () =
  let base, config, meta = setup_config "acme-sandbox" in
  let meta = { meta with sandbox_image = Some "" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command ~config ~meta
      ~command_argv:[ "ls"; "/" ] ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected image-config error"
  | Error msg ->
      (* An absent/blank sandbox_image is Keeper_sandbox_image_resolver's
         Not_declared case, not a raw docker-image complaint: the image is
         now a catalog name, not a tag the caller hands docker directly. *)
      Alcotest.(check bool) "mentions sandbox_image is not set" true
        (let needle = "sandbox_image is not set" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0)

let test_run_command_remote_ssh_endpoint_error_before_image_guard () =
  (* A remote_ssh keeper with no endpoint declaration must see the named
     endpoint error, not the Docker empty-image complaint. *)
  let base, config, meta = setup_config "remote-ssh" in
  let meta =
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
    ; sandbox_image = Some ""
    }
  in
  (* #36066: the endpoint resolve loads the keeper's declaration first. The
     declaration carries the meta's profile and no remote_endpoint, so the
     named endpoint error is what the resolve answers. *)
  Masc_test_deps.declare_fixture_keeper
    ~base_path:base
    ~sandbox_profile:(Some Keeper_types_profile_sandbox.Remote_ssh)
    "remote-ssh";
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_sandbox_factory.cleanup factory;
      cleanup_dir base)
  @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command_with_status
      ~turn_sandbox_factory:factory ~config ~meta
      ~command_argv:[ "ls"; "/" ] ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected remote_ssh_endpoint_missing"
  | Error msg ->
      Alcotest.(check bool) "named read error, not image guard" true
        (let needle = "remote_ssh_endpoint_missing" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0)

let test_run_command_rejects_factory_profile_drift_in_both_directions () =
  let base, config, docker = setup_config "read-profile-contract" in
  let remote =
    { docker with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
  in
  let assert_mismatch ~factory_meta ~caller_meta =
    let factory = Keeper_sandbox_factory.create ~config ~meta:factory_meta () in
    Fun.protect
      ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory)
    @@ fun () ->
    match
      Keeper_sandbox_read_backend.run_command_with_status
        ~turn_sandbox_factory:factory
        ~config
        ~meta:caller_meta
        ~command_argv:[ "ls"; "/" ]
        ~max_bytes:4096
        ~timeout_sec:5.0
        ()
    with
    | Ok _ -> Alcotest.fail "profile drift reached a read backend"
    | Error message ->
      Alcotest.(check bool)
        "typed contract mismatch"
        true
        (String_util.contains_substring
           message
           "sandbox profile contract mismatch")
  in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  assert_mismatch ~factory_meta:docker ~caller_meta:remote;
  assert_mismatch ~factory_meta:remote ~caller_meta:docker

(* The refusal these tests used to pin claimed the guest was "known only to
   the turn's sandbox factory". It is not: the name below is built from the
   keeper and the base path alone, which every caller already has, and the
   guest outlives the turn that booted it. What the old test was really
   protecting -- that a microvm read never quietly becomes a Docker or host
   read -- is asserted here on the route and the endpoint instead. *)
(* Three pieces, matching the name the runtime builds: the network mode sits
   between the keeper and the base-path hash so a guest booted under one mode
   is never adopted under another. *)
let expected_guest_name ~config ~keeper_name ~network_mode =
  Printf.sprintf
    "masc-keeper-vm-%s-%s-%s"
    keeper_name
    (Keeper_types_profile_sandbox.network_mode_to_string network_mode)
    (String.sub
       (Keeper_sandbox_runtime.base_path_hash
          (config : Workspace.config).base_path)
       0
       8)

let test_microvm_without_a_turn_factory_routes_to_the_attached_guest () =
  let base, config, docker = setup_config "read-microvm-no-factory" in
  let microvm =
    { docker with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm; sandbox_image = Some "base" }
  in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.resolve_read_dispatch
      ~turn_sandbox_factory:None
      ~meta:microvm
      ~cwd:(Keeper_sandbox.host_root_abs_of_meta ~config microvm)
  with
  | Ok Keeper_sandbox_read_backend.Attached_guest -> ()
  | Ok Keeper_sandbox_read_backend.Docker_fallback ->
    Alcotest.fail "a microvm read fell back to Docker"
  | Ok Keeper_sandbox_read_backend.Remote_dispatch ->
    Alcotest.fail "a microvm read took the turn-owned lane without a turn"
  | Ok (Keeper_sandbox_read_backend.Turn_runtime _) ->
    Alcotest.fail "a microvm read resolved a runtime with no factory to hold it"
  | Error message ->
    Alcotest.failf "a running guest was reported unreachable: %s" message

let fake_shim_probe =
  Exec_ssh_protocol.render_probe
    { name = "masc-exec-shim"
    ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
    ; capabilities =
        [ Exec_ssh_protocol.observe_capability; Exec_ssh_protocol.effect_box_capability ]
    ; release = None
    ; source_identity = None
    ; boot_id = None
    }

(* The shell line by which a fake shim answers its probe. No command is sent to
   a shim that did not. *)
let answer_probe =
  Printf.sprintf "case \"$*\" in *--probe*) printf '%%s\\n' %s; exit 0 ;; esac\n"
    (Filename.quote fake_shim_probe)

let fake_shim_trailer =
  Exec_ssh_protocol.render_trailer
    { v = Exec_ssh_protocol.newest
    ; exit = Some 0
    ; signal = None
    ; timed_out = false
    ; shim_error = None
    ; observed_syscalls = []
    }

let fake_ssh_success_script =
  Printf.sprintf
    {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
esac
if [ "${1:-}" = list ]; then printf '[]\n'; exit 0; fi
cat >/dev/null 2>/dev/null &
printf 'remote-file-content'
printf '%%s' '%s' >&2
exit 0
|}
    fake_shim_probe fake_shim_trailer

(* Publish the identity against an empty inventory first; afterwards inspect
   reports the exact guest and full facts while exec retains the shim fixture. *)
let fake_apple_attached_script ~base ~(config : Workspace.config)
    ~(meta : Masc.Keeper_meta_contract.keeper_meta) =
  let guest = Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:meta.name ~network_mode:meta.network_mode in
  Printf.sprintf {|#!/bin/sh
if [ "$1" = inspect ]; then
  if [ "$2" = %s ] && [ -f %s ]; then /bin/cat %s; exit 0; fi
  exit 1
fi
%s|} (Filename.quote guest) (Filename.quote (Filename.concat base "guest-inspect.json"))
    (Filename.quote (Filename.concat base "guest-inspect.json")) fake_ssh_success_script

(* The agent an Apple guest publishes, with the answers
   [fake_ssh_success_script] gives: a hello this host's check accepts, then
   the shim's probe, or for a request the remote file and a clean trailer
   once the whole frame has arrived. It serves until [sw] ends. *)
let serve_fake_apple_agent ~sw ~net ~host_socket =
  let module Relay = Exec_ssh_protocol.Relay in
  ensure_dir (Filename.dirname host_socket);
  let listening = Eio.Net.listen ~sw ~backlog:8 net (`Unix host_socket) in
  let read flow length =
    let buffer = Cstruct.create length in
    Eio.Flow.read_exact flow buffer;
    Cstruct.to_string buffer
  in
  let answer flow =
    let send chunk = Eio.Flow.copy_string (Relay.encode chunk) flow in
    send (Relay.Hello { Relay.relay_version = Relay.version;
      source_identity = Source_identity.current; root_read_only = true;
      uid = Unix.getuid (); gid = Unix.getgid (); no_new_privs = true });
    match Relay.request_kind_of_byte (read flow 1).[0] with
    | Some Relay.Probe ->
      send (Relay.Stdout fake_shim_probe);
      send (Relay.Exit (Relay.Exited 0))
    | Some Relay.Run ->
      let header = read flow 8 in
      ignore (read flow (Int64.to_int (String.get_int64_be header 0)));
      send (Relay.Stdout "remote-file-content");
      send (Relay.Stderr fake_shim_trailer);
      send (Relay.Exit (Relay.Exited 0))
    | Some (Relay.Interactive_run | Relay.Vsock_interactive_run) ->
      Alcotest.fail "finite read fixture received an interactive request"
    | None -> Alcotest.fail "the fake agent received an unknown request kind"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec serve () =
      Eio.Net.accept_fork ~sw listening ~on_error:raise (fun flow _ -> answer flow);
      serve ()
    in
    serve ())

(* This test binary's source identity: the server under test runs only a
   shim that declares it (RFC host-and-shim-share-one-build-identity). *)
let this_source_declaration =
  match Source_identity.current with
  | Some identity -> Source_identity.declaration identity
  | None -> failwith "this test build has no source identity"

(* The shipped catalog's layouts: a started server writes one shim config
   for each (RFC guest-shim-config-follows-its-image D3). *)
let shipped_images () =
  match Masc.Keeper_sandbox_image_resolver.shipped_layouts () with
  | Ok images -> images
  | Error error -> Alcotest.fail (Masc.Keeper_sandbox_image_catalog.load_error_to_string error)

let initialize_apple_attached_read_fixture ~sw ~net
    ~base ~(config : Workspace.config) ~(meta : Masc.Keeper_meta_contract.keeper_meta) =
  let shim_dir = Config_dir_resolver.microvm_shim_dir ~base_path:base in
  Fs_compat.mkdir_p shim_dir;
  let binary = Filename.concat shim_dir Keeper_sandbox_microvm.shim_binary_name in
  write_file binary ("#!/bin/sh\nexit 0\n# " ^ this_source_declaration ^ "\n");
  Unix.chmod binary 0o700;
  let fs = match Fs_compat.get_fs_opt () with Some fs -> fs | None -> Alcotest.fail "fixture needs Eio FS" in
  (match Masc.Keeper_microvm_shim_readiness.initialize ~fs ~base_path:base ~images:(shipped_images ()) with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Masc.Keeper_microvm_shim_readiness.error_message error));
  let captured =
    match Masc.Keeper_github_identity.capture_tool_identity ~config ~keeper_name:meta.name with
    | Ok captured -> captured
    | Error error -> Alcotest.fail error
  in
  let module Lifecycle = Masc.Keeper_microvm_lifecycle in
  let coordinator = Lifecycle.create () in
  Lifecycle.with_keeper_scope coordinator ~keeper_name:meta.name (fun scope ->
    match
      Masc.Keeper_microvm_github_identity.publish_if_guest_absent
        ~fs ~coordinator ~scope ~base_path:config.base_path ~keeper_name:meta.name
        ~backend:Keeper_microvm_backend.Apple_container ~network_mode:meta.network_mode
        ~timeout_sec:5. captured
    with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Masc.Keeper_microvm_github_identity.error_message error));
  let guest = Keeper_turn_sandbox_runtime.For_testing_microvm.microvm_container_name
      ~config ~keeper_name:meta.name ~network_mode:meta.network_mode in
  let host_socket = Masc.Keeper_microvm_agent_socket.host_path ~base_path:base ~guest_name:guest in
  serve_fake_apple_agent ~sw ~net ~host_socket;
  let labels = Masc.Keeper_sandbox_runtime_setup.stable_labels ~base_path:base
      ~keeper_name:meta.name ~container_kind:Keeper_sandbox_microvm.keeper_vm_container_kind
      ~network_label:(Keeper_types_profile_sandbox.network_mode_to_string meta.network_mode)
    @ [Keeper_sandbox_microvm.microvm_backend_label_key,
       Keeper_microvm_backend.to_string Keeper_microvm_backend.Apple_container] in
  let inspect = `List [`Assoc ["id", `String guest; "status", `Assoc ["state", `String "running"];
    "configuration", `Assoc ["id", `String guest;
      "image", `Assoc ["reference", `String "fixture:image";
        "descriptor", `Assoc ["digest", `String ("sha256:" ^ String.make 64 'a')]];
      "platform", `Assoc ["architecture", `String "arm64"; "os", `String "linux"];
      "resources", `Assoc ["cpus", `Int 1; "memoryInBytes", `Int 1048576];
      "initProcess", `Assoc ["user", `Assoc ["raw", `Assoc ["userString", `String "0:0"]];
        "workingDirectory", `String "/masc-work"; "executable", `String "tail";
        "arguments", `List [`String "-f"; `String "/dev/null"]; "environment", `List []];
      "mounts", `List []; "readOnly", `Bool true; "capDrop", `List []; "capAdd", `List [];
      "publishedSockets", `List [`Assoc ["containerPath", `String Masc.Keeper_microvm_agent_socket.guest_path;
        "hostPath", `String host_socket]]; "useInit", `Bool false;
      "networks", `List []; "labels", `Assoc (List.map (fun (key, value) -> key, `String value) labels)]]] in
  write_file (Filename.concat base "guest-inspect.json") (Yojson.Safe.to_string inspect)
;;

let test_attached_guest_endpoint_names_the_derived_guest ~fs ~net () =
  let context = Eio_context.snapshot_state () in
  let previous_fs = Fs_compat.get_fs_opt () in
  let bin_dir = temp_dir () in
  let base = agent_temp_dir () in
  (* The fake agent's socket is an [Eio.Net.listen] on [sw], and the switch
     unlinks that socket file when it closes. The fixture directory must
     outlive the switch: if the cleanup inside the switch removes the socket
     first, the listener's own unlink raises Unix_error ENOENT and the switch
     re-raises it after the test body already passed (gate run 42657800048).
     So the cleanup runs in [finally] here, outside the switch. *)
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state context;
      (match previous_fs with None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs);
      cleanup_fixture_dir base;
      cleanup_dir bin_dir)
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  Eio_context.set_net net;
  Fs_compat.set_fs fs;
  let _, config, docker = setup_config ~base "read-microvm-attach" in
  let microvm =
    { docker with
      sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
    ; microvm_backend = Some Keeper_microvm_backend.Apple_container
    ; sandbox_image = Some "base"
    }
  in
  let cli_path = Filename.concat bin_dir "container" in
  write_file cli_path (fake_apple_attached_script ~base ~config ~meta:microvm);
  Unix.chmod cli_path 0o755;
  let path = bin_dir ^ ":" ^ Option.value ~default:"" (Sys.getenv_opt "PATH") in
  with_env "PATH" path @@ fun () ->
  initialize_apple_attached_read_fixture ~sw ~net ~base ~config ~meta:microvm;
  match
    Keeper_sandbox_remote_lane.attached_guest_endpoint ~config ~meta:microvm ()
  with
  | Error message -> Alcotest.failf "attaching to a named guest failed: %s" message
  | Ok endpoint ->
    Alcotest.(check string)
      "the guest name comes from the keeper and the base path"
      (expected_guest_name
         ~config
         ~keeper_name:microvm.name
         ~network_mode:microvm.network_mode)
      (Keeper_sandbox_remote.name endpoint);
    (match Keeper_sandbox_remote.transport endpoint with
     | Keeper_sandbox_remote.Microvm _ -> ()
     | Keeper_sandbox_remote.Openssh _ | Keeper_sandbox_remote.Docker_exec _ ->
       Alcotest.fail "a microvm attach produced another transport");
    Alcotest.(check string)
      "reads land on this keeper's guest workspace, not the host playground"
      (Filename.concat Keeper_sandbox_microvm.work_volume_guest_root microvm.name)
      (Keeper_sandbox_remote.workspace_root endpoint);
    let authority = match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:microvm () with
      | Ok (Some authority) -> authority
      | Ok None -> Alcotest.fail "microvm read authority was absent"
      | Error reason -> Alcotest.fail (Keeper_sandbox_remote_lane.unavailable_text reason) in
    let route = Keeper_sandbox_remote_lane.read_authority_route authority |> Yojson.Safe.to_string in
    let config_path =
      Filename.concat (Keeper_sandbox_microvm.shim_config_host_dir ~base_path:base ~image:"base")
        Keeper_sandbox_microvm.shim_config_name in
    Unix.unlink config_path;
    let other_backend = { microvm with microvm_backend = Some Keeper_microvm_backend.Nerdctl_kata } in
    let dispatched = ref false in
    let refused = Keeper_sandbox_remote_lane.with_read_authority_endpoint authority
        ~config ~meta:other_backend (fun _ -> dispatched := true; Ok ()) in
    (match refused with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "changed backend accepted a captured read authority");
    Alcotest.(check bool) "changed backend did not dispatch" false !dispatched;
    Alcotest.(check bool) "changed backend did not recreate the host config" false (Sys.file_exists config_path);
    let result = with_env "PATH" path (fun () ->
      Keeper_sandbox_read_backend.run_command ~read_authority:authority ~config ~meta:microvm
        ~command_argv:["cat"; "/masc-work/fixture"] ~max_bytes:4096 ~timeout_sec:5. ()) in
    (match result with
     | Ok text -> Alcotest.(check string) "captured endpoint answered" "remote-file-content" text
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "captured read restored the missing host config" true (Sys.file_exists config_path);
    Alcotest.(check string) "captured route remains unchanged" route
      (Keeper_sandbox_remote_lane.read_authority_route authority |> Yojson.Safe.to_string);
    let kata = { microvm with microvm_backend = Some Keeper_microvm_backend.Nerdctl_kata } in
    let kata_authority = match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta:kata () with
      | Ok (Some authority) -> authority
      | Ok None -> Alcotest.fail "Kata read authority was absent"
      | Error reason -> Alcotest.fail (Keeper_sandbox_remote_lane.unavailable_text reason) in
    let kata_route = Keeper_sandbox_remote_lane.read_authority_route kata_authority |> Yojson.Safe.to_string in
    let kata_root = Keeper_sandbox_remote_lane.read_authority_workspace_root kata_authority in
    Unix.unlink config_path;
    (match Keeper_sandbox_remote_lane.with_read_authority_endpoint kata_authority ~config ~meta:kata
        (fun endpoint -> Ok (Keeper_sandbox_remote.workspace_root endpoint)) with
     | Ok root -> Alcotest.(check string) "Kata callback kept the captured endpoint" kata_root root
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "Kata captured read restored the missing host config" true (Sys.file_exists config_path);
    Alcotest.(check string) "Kata captured route remains unchanged" kata_route
      (Keeper_sandbox_remote_lane.read_authority_route kata_authority |> Yojson.Safe.to_string)

(* The reachable half of the same guard: attaching is reached by routing, and
   routing must not send a Docker keeper there. Its tree is a shared mount, so
   the read stays in a container over that mount. *)
let test_docker_without_a_turn_factory_still_routes_to_the_container () =
  let base, config, docker = setup_config "read-docker-no-factory" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.resolve_read_dispatch
      ~turn_sandbox_factory:None
      ~meta:docker
      ~cwd:(Keeper_sandbox.host_root_abs_of_meta ~config docker)
  with
  | Ok Keeper_sandbox_read_backend.Docker_fallback -> ()
  | Ok Keeper_sandbox_read_backend.Attached_guest ->
    Alcotest.fail "a docker read was routed to a guest attach"
  | Ok _ -> Alcotest.fail "a docker read left the shared-mount route"
  | Error message -> Alcotest.failf "a shared mount was reported unreachable: %s" message

(* Attaching is a microvm affordance, not a way around the lane for every
   profile: a Docker keeper's tree is a shared mount with no endpoint, and
   asking for one still says so. *)
let test_attached_guest_endpoint_refuses_docker () =
  let base, config, docker = setup_config "read-attach-docker" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_remote_lane.attached_guest_endpoint ~config ~meta:docker ()
  with
  | Ok _ -> Alcotest.fail "a docker keeper produced a guest endpoint"
  | Error message ->
    Alcotest.(check bool)
      "docker has no remote lane"
      true
      (String_util.contains_substring message "docker_has_no_remote_lane")

(* The trailer the fake shim writes, rendered by the same function the real
   shim renders it with. It was a hand-typed string carrying ["v":1] while
   the wire had moved to 2, and nothing caught that because the fixture sat
   on a dead path (task-888). Typing the current version in its place would
   arm the same drift for the next one -- the version, the field names and
   the framing all come from [Exec_ssh_protocol] now, so a wire change either
   updates this fixture or fails to compile.

   [printf '%%s'] rather than the trailer as a format: the renderer escapes
   what belongs to JSON, not what belongs to printf. *)
let fake_ssh_read_status_script code =
  Printf.sprintf
    {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
esac
cat >/dev/null 2>/dev/null &
printf '%%s' '%s' >&2
exit 0
|}
    fake_shim_probe
    (Exec_ssh_protocol.render_trailer
       { v = Exec_ssh_protocol.newest
       ; exit = Some code
       ; signal = None
       ; timed_out = false
       ; shim_error = None
       ; observed_syscalls = []
       })

let test_remote_ssh_read_skips_host_existence_preflight () =
  let base, config, meta = setup_config "remote-reader" in
  let meta =
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
    }
  in
  let keepers_dir = Filename.concat base ".masc/config/keepers" in
  ensure_dir keepers_dir;
  write_file (Filename.concat keepers_dir "remote-reader.toml")
    {|[keeper]
instructions = "remote read test"
sandbox_profile = "remote_ssh"
remote_endpoint = "fixture"
|};
  (* The endpoint resolver reads .masc/config/runtime.toml — the live
     layout — not the .masc root this fixture used to write to. *)
    write_file
    (Filename.concat base ".masc/config/runtime.toml")
    (* R00: derive the fixture table from the typed record via
       Exec_ssh_endpoint.to_toml, the strict decoder mirror, so the
       fixture cannot drift from what Runtime_toml accepts. *)
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = "fixture"
         ; host = "fixture.invalid"
         ; user = "masc"
         ; port = default_port
         ; identity_file = default_identity_file ~name:"fixture"
         ; known_hosts_file = default_known_hosts_file ~name:"fixture"
         ; remote_root = "/srv/masc/playground"
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist = []
         ; channel = Exec_ssh_endpoint.Shell; tenant = None
         ; private_home = false
         ; allowed_paths = []
         });
  Ssh_stand_in.save_registered_keys ~base_path:base;
  let missing_host_path =
    Filename.concat
      (Keeper_sandbox.host_root_abs_of_meta ~config meta)
      "remote-only.txt"
  in
  Alcotest.(check bool) "host path intentionally absent" false
    (Sys.file_exists missing_host_path);
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  with_fake_ssh fake_ssh_success_script @@ fun () ->
  match
    Keeper_sandbox_read_backend.read_file ~config ~meta
      ~host_path:missing_host_path ~max_bytes:4096 ~timeout_sec:2.0 ()
  with
  | Error error ->
      Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)
  | Ok content ->
    Alcotest.(check string) "remote content" "remote-file-content" content;
    let module Store = Workspace_verification_store in
    let png = Base64.decode_exn "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC" in
    let endpoint_file = Filename.concat base "endpoint-render.bin" in
    write_file endpoint_file png;
    let trailer = Exec_ssh_protocol.render_trailer
        { v = Exec_ssh_protocol.newest; exit = Some 0; signal = None
        ; timed_out = false; shim_error = None; observed_syscalls = [] } in
    (* The fake shim answers every request with the same file. A request
       reaches it on stdin as a frame whose arguments are base64. The script
       reads that frame, decodes the command and writes which read the reader
       asked for, one line per call. A test can then count the reads of one
       file. *)
    let reads_log = Filename.concat base "ssh-reads.log" in
    let script = "#!/bin/sh\n" ^ answer_probe ^ "len=$(dd bs=1 count=8 2>/dev/null | od -An -tu1 | awk 'NR==1 {print $5*16777216 + $6*65536 + $7*256 + $8; exit}')\nframe=$(dd bs=1 count=$len 2>/dev/null)\ncommand=$(printf '%s' \"$frame\" | sed -E 's/^.*\"argv\":\\[\"[^\"]*\",\"[^\"]*\",\"([^\"]*)\".*$/\\1/' | base64 -d 2>/dev/null)\ncase \"$command\" in *'exec cat'*) echo whole;; *'head -c'*) echo prefix;; *) echo \"other:$(printf '%s' \"$command\" | head -c 80)\";; esac >> "
        ^ Filename.quote reads_log ^ "\ncat >/dev/null 2>/dev/null &\ncat "
        ^ Filename.quote endpoint_file ^ "\nprintf '%s' "
        ^ Filename.quote trailer ^ " >&2\nexit 0\n" in
    with_fake_ssh script @@ fun () ->
    let reader = match Masc.Keeper_tool_task_runtime.evidence_artifact_reader
        ~config ~meta () with
      | Some reader -> reader | None -> Alcotest.fail "expected endpoint reader" in
    let artifact_read = Some reader in
    let snapshot = Store.snapshot_submitted_evidence ?artifact_read
        ~request_id:"vrf-endpoint-image" ~base_path:base ~worker:meta.name
        ["artifact:render.PNG"] in
    let open Yojson.Safe.Util in
    let item = List.hd snapshot |> Store.submitted_evidence_item_to_yojson in
    Alcotest.(check string) "endpoint image is binary" "artifact_binary"
      (item |> member "kind" |> to_string);
    Alcotest.(check string) "canonical endpoint format" "png"
      (item |> member "format" |> to_string);
    let body = item |> member "body" |> to_string in
    Alcotest.(check string) "endpoint image body survives snapshot" png
      (read_file (Filename.concat (Workspace.masc_dir config) body));
    (* The requests the reader sent since [since], one line each: [whole],
       [prefix], or [other] with the start of a command that is neither. A
       request that reads no file is left out. One read of the endpoint costs
       the same number of requests whatever it reads, so a binary file that was
       read whole and then again would cost more requests than the text file. *)
    let request_lines () =
      if Sys.file_exists reads_log
      then
        List.filter (fun line -> line <> "")
          (String.split_on_char '\n' (read_file reads_log))
      else []
    in
    (* The lines logged after [before], which is the log as it stood. *)
    let reads_since before =
      List.filteri
        (fun index line ->
           index >= List.length before
           && not (String.starts_with ~prefix:"other" line))
        (request_lines ())
    in
    let expect_reads name kind reads =
      if reads = [] || not (List.for_all (fun read -> read = kind) reads)
      then
        Alcotest.fail
          (Printf.sprintf "%s: the file reads were [%s]" name (String.concat "; " reads))
    in
    write_file endpoint_file (png ^ String.make Store.verification_evidence_max_bytes 'x');
    let before = request_lines () in
    (match reader ~worker:meta.name ~relative:"render.PNG" with
     | Ok (Store.Binary_payload { data; bytes; _ }) ->
       Alcotest.(check int) "oversize endpoint image retained complete"
         (String.length png + Store.verification_evidence_max_bytes) bytes;
       Alcotest.(check string) "retained bytes are the whole file"
         (png ^ String.make Store.verification_evidence_max_bytes 'x') data
     | _ -> Alcotest.fail "oversize endpoint image must be retained complete");
    let binary_reads = reads_since before in
    expect_reads "a binary-format path" "whole" binary_reads;
    let before = request_lines () in
    write_file endpoint_file (String.make (Store.verification_evidence_max_bytes + 1) 'x');
    (match reader ~worker:meta.name ~relative:"summary.txt" with
     | Ok (Store.Text_payload { content = text; bytes }) ->
       Alcotest.(check int) "a text over the inline cap is read whole"
         (Store.verification_evidence_max_bytes + 1) bytes;
       Alcotest.(check int) "and nothing is cut" (String.length text) bytes
     | _ -> Alcotest.fail "a text over the inline cap must be read whole");
    let text_reads = reads_since before in
    expect_reads "any other path" "prefix" text_reads;
    Alcotest.(check int) "a binary-format path costs one read, as a text file does"
      (List.length text_reads) (List.length binary_reads)

let fake_docker_exit_1_script =
  "#!/bin/sh\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  printf 'no matches\\n'\n\
  printf 'warning\\n' >&2\n\
  exit 1\n\
fi\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_echo_command_script =
  "#!/bin/sh\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" != \"run\" ]; then\n\
  printf 'unexpected docker invocation\\n' >&2\n\
  exit 2\n\
fi\n\
shift\n\
while [ \"$#\" -gt 0 ]; do\n\
  if [ \"$1\" = \"alpine:test\" ]; then\n\
    shift\n\
    break\n\
  fi\n\
  shift\n\
done\n\
printf '%s\\n' \"$*\"\n\
exit 0\n"

let fake_docker_slow_run_script =
  "#!/bin/sh\n\
log_file=\"$(dirname \"$0\")/docker.log\"\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  if [ -n \"$log_file\" ]; then\n\
    printf 'run-started\\n' >> \"$log_file\"\n\
  fi\n\
  sleep 0.2\n\
  printf 'slow ok\\n'\n\
  exit 0\n\
fi\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_log_run_script =
  "#!/bin/sh\n\
log_file=\"$(dirname \"$0\")/docker.log\"\n\
if [ -n \"$log_file\" ]; then\n\
  printf '%s\\n' \"$*\" >> \"$log_file\"\n\
fi\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  printf 'ok\\n'\n\
  exit 0\n\
fi\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_env_dump_script =
  "#!/bin/sh\n\
if [ \"$1\" = \"info\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"image\" ] && [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
  printf '[]\\n'\n\
  exit 0\n\
fi\n\
if [ \"$1\" = \"run\" ]; then\n\
  env > \"$(dirname \"$0\")/docker.log.env\"\n\
  printf 'ok\\n'\n\
  exit 0\n\
fi\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_turn_runtime_script =
  "#!/bin/sh\n\
log_file=\"$(dirname \"$0\")/docker.log\"\n\
state_dir=$(dirname \"$0\")\n\
state_inspect_count_file=\"$state_dir/turn-state-inspect.count\"\n\
read_count() {\n\
  if [ -f \"$1\" ]; then\n\
    cat \"$1\"\n\
  else\n\
    printf '0'\n\
  fi\n\
}\n\
write_count() {\n\
  printf '%s' \"$2\" > \"$1\"\n\
}\n\
if [ -n \"$log_file\" ]; then\n\
  printf '%s\\n' \"$*\" >> \"$log_file\"\n\
fi\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    if [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
      printf '[]\\n'\n\
      exit 0\n\
    fi\n\
    printf 'missing image\\n' >&2\n\
    exit 1\n\
    ;;\n\
  run)\n\
    printf 'runtime-container\\n'\n\
    exit 0\n\
    ;;\n\
  start)\n\
    printf 'started\\n'\n\
    exit 0\n\
    ;;\n\
  ps)\n\
    # Absent modelling: the state inspect fails and the exact-name inventory\n\
    # probe must succeed with empty output.\n\
    exit 0\n\
    ;;\n\
  inspect)\n\
    case \"$3\" in\n\
      *State.Running*)\n\
        count=$(read_count \"$state_inspect_count_file\")\n\
        count=$((count + 1))\n\
        write_count \"$state_inspect_count_file\" \"$count\"\n\
        if [ \"$count\" = \"1\" ]; then\n\
          printf 'no such container\\n' >&2\n\
          exit 1\n\
        fi\n\
        printf 'true\\n'\n\
        exit 0\n\
        ;;\n\
    esac\n\
    printf 'runtime-container-id\\n'\n\
    exit 0\n\
    ;;\n\
  exec)\n\
    case \"$*\" in\n\
      *missing-binary*) exit 3 ;;\n\
      *not-file-binary*) exit 4 ;;\n\
      *outside-binary*) exit 6 ;;\n\
      *root-moved-binary*) exit 8 ;;\n\
      *failed-search*) printf 'partial'; exit 11 ;;\n\
      *matched-with-warning*) printf 'path:1:line\\n'; printf 'warning\\n' >&2; exit 0 ;;\n\
      *no-match-warning*) printf 'warning\\n' >&2; exit 1 ;;\n\
      *partial-search*) printf 'path:1:line\\n'; printf 'cannot search' >&2; exit 2 ;;\n\
      *binary-status*)\n\
        printf '\\377PNG'\n\
        printf 'partial\\n' >&2\n\
        exit 9\n\
        ;;\n\
      *binary-body*)\n\
        printf '\\377PNG'\n\
        printf 'warning\\n' >&2\n\
        exit 0\n\
        ;;\n\
      *stderr-only*)\n\
        printf 'only stderr\\n' >&2\n\
        exit 7\n\
        ;;\n\
    esac\n\
    printf 'exec ok\\n'\n\
    exit 0\n\
    ;;\n\
  rm)\n\
    printf 'removed\\n'\n\
    exit 0\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

(* A completed command can stop or lose its container before the next
   inspection. Its effect already happened. The fake shares only files next
   to its executable, just like a provider outside the scrubbed command env. *)
let fake_docker_recovery_script = {|#!/bin/sh
set -eu
base=$(dirname "$0")
state=$(cat "$base/state")
case "$1" in
  info|image) echo '[]' ;;
  inspect)
    case "$state" in
      running) echo true ;;
      stopped) echo false ;;
      absent|unknown) exit 1 ;;
    esac ;;
  ps) [ "$state" = absent ] ;;
  start|run)
    echo "$1" >> "$base/events"
    echo running > "$base/state"
    echo runtime-container ;;
  exec)
    for command do :; done
    if [ "$command" = stage ]; then
      echo stage >> "$base/events"
      printf prefix
      cat
      exit 0
    fi
    if [ "$command" = pipeline ]; then cat > "$base/received"; fi
    echo "$command" >> "$base/events"
    [ "$state" = running ] || exit 126
    if [ "$command" = next ]; then echo ready; exit 0; fi
    cat "$base/after" > "$base/state"
    echo delivered
    echo diagnostic >&2
    exit "$(cat "$base/status")" ;;
  rm) echo removed ;;
  *) exit 2 ;;
esac
|}

let fake_docker_streaming_script =
  "#!/bin/sh\n\
log_file=\"$(dirname \"$0\")/docker.log\"\n\
state_dir=$(dirname \"$0\")\n\
literal_failure_count_file=\"$state_dir/literal-failure.count\"\n\
if [ -n \"$log_file\" ]; then\n\
  printf '%s\\n' \"$*\" >> \"$log_file\"\n\
fi\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    if [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
      printf '[]\\n'\n\
      exit 0\n\
    fi\n\
    printf 'missing image\\n' >&2\n\
    exit 1\n\
    ;;\n\
  run)\n\
    printf 'runtime-container\\n'\n\
    exit 0\n\
    ;;\n\
  inspect)\n\
    case \"$3\" in\n\
      *State.Running*)\n\
        printf 'true\\n'\n\
        exit 0\n\
        ;;\n\
    esac\n\
    printf 'runtime-container-id\\n'\n\
    exit 0\n\
    ;;\n\
  exec)\n\
    case \"$*\" in\n\
      *real-124*) exit 124 ;;\n\
      *slow-timeout*)\n\
        sleep 2\n\
        printf 'late\\n'\n\
        exit 0\n\
        ;;\n\
      *sparse-progress*)\n\
        printf 'ready\\n'\n\
        sleep 1\n\
        printf 'done\\n'\n\
        exit 0\n\
        ;;\n\
      *progress*)\n\
        printf 'progress-1\\n'\n\
        sleep 1\n\
        printf 'progress-2\\n'\n\
        sleep 1\n\
        printf 'done\\n'\n\
        exit 0\n\
        ;;\n\
      *literal-failure*)\n\
        literal_failure_count=0\n\
        if [ -f \"$literal_failure_count_file\" ]; then\n\
          literal_failure_count=$(cat \"$literal_failure_count_file\")\n\
        fi\n\
        literal_failure_count=$((literal_failure_count + 1))\n\
        printf '%s' \"$literal_failure_count\" > \"$literal_failure_count_file\"\n\
        printf 'literal failure stdout\\n'\n\
        printf 'opaque process stderr\\n' >&2\n\
        exit 127\n\
        ;;\n\
    esac\n\
    printf 'exec ok\\n'\n\
    exit 0\n\
    ;;\n\
  rm)\n\
    printf 'removed\\n'\n\
    exit 0\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_preflight_ok_script =
  "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    if [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
      printf '[]\\n'\n\
      exit 0\n\
    fi\n\
    printf 'missing image\\n' >&2\n\
    exit 1\n\
    ;;\n\
  run)\n\
    printf 'preflight must not execute product/tool inventory\\n' >&2\n\
    exit 2\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_preflight_custom_image_script =
  "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    if [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"custom:test\" ]; then\n\
      printf '[]\\n'\n\
      exit 0\n\
    fi\n\
    printf 'missing image\\n' >&2\n\
    exit 1\n\
    ;;\n\
  run)\n\
    printf 'preflight must not execute product/tool inventory\\n' >&2\n\
    exit 2\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_preflight_missing_image_script =
  "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    printf 'Error: No such image: %s\\n' \"$3\" >&2\n\
    exit 1\n\
    ;;\n\
  run)\n\
    printf 'run should not execute when image inspect fails\\n' >&2\n\
    exit 2\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_preflight_daemon_unavailable_script =
  "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf 'Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?\\n' >&2\n\
    exit 1\n\
    ;;\n\
  image)\n\
    if [ \"$2\" = \"inspect\" ] && [ \"$3\" = \"alpine:test\" ]; then\n\
      printf '[]\\n'\n\
      exit 0\n\
    fi\n\
    printf 'unexpected image inspect\\n' >&2\n\
    exit 2\n\
    ;;\n\
  run)\n\
    exit 0\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

let fake_docker_preflight_image_timeout_script =
  "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf '[]\\n'\n\
    exit 0\n\
    ;;\n\
  image)\n\
    printf 'process error: timeout after 5s\\n' >&2\n\
    exit 124\n\
    ;;\n\
  run)\n\
    printf 'run should not execute when image inspect times out\\n' >&2\n\
    exit 2\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"

(* #38593: an OpenSSH endpoint declares /app, a Terminal-Bench task root, in
   [allowed_paths]. Execute may already name it (#38603); a Read of the same
   file must reach the endpoint as that path instead of failing the host
   bookkeeping check with path_outside_sandbox. *)
let remote_reader_at ~base ~allowed_paths =
  let base, config, meta = setup_config ~base "remote-reader" in
  let allowed_paths = allowed_paths base in
  let meta = { meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh } in
  let keepers_dir = Filename.concat base ".masc/config/keepers" in
  ensure_dir keepers_dir;
  write_file (Filename.concat keepers_dir "remote-reader.toml")
    {|[keeper]
instructions = "remote read test"
sandbox_profile = "remote_ssh"
remote_endpoint = "fixture"
|};
  write_file
    (Filename.concat base ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = "fixture"
         ; host = "fixture.invalid"
         ; user = "masc"
         ; port = default_port
         ; identity_file = default_identity_file ~name:"fixture"
         ; known_hosts_file = default_known_hosts_file ~name:"fixture"
         ; remote_root = "/srv/masc/playground"
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist = []
         ; channel = Exec_ssh_endpoint.Shell; tenant = None
         ; private_home = false
         ; allowed_paths
         });
  Ssh_stand_in.save_registered_keys ~base_path:base;
  base, config, meta

let remote_reader_with_allowed_paths ~allowed_paths =
  remote_reader_at ~base:(temp_dir ()) ~allowed_paths

(* The shim's stdin is the framed request; keep it so the test can read the
   argv the endpoint was asked to run. The runner holds stdin open until the
   child exits, so the frame is read by its own length -- an 8-byte big-endian
   prefix L, then L bytes -- never to EOF. The probe that precedes the first
   dispatch runs this same script; it answers as a shim and keeps nothing, or
   it would overwrite the frame. *)
let fake_ssh_recording_script ~frame_path =
  let quoted suffix = Filename.quote (frame_path ^ suffix) in
  Printf.sprintf
    {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
  *)
    dd bs=1 count=8 of=%s 2>/dev/null
    len=0
    for byte in $(od -An -tu1 %s); do len=$((len * 256 + byte)); done
    dd bs=1 count="$len" of=%s 2>/dev/null
    cat %s %s > %s
    ;;
esac
cat >/dev/null 2>/dev/null &
printf 'remote-file-content'
printf '%%s' '%s' >&2
exit 0
|}
    fake_shim_probe
    (quoted ".len") (quoted ".len") (quoted ".body") (quoted ".len") (quoted ".body")
    (Filename.quote frame_path)
    (Exec_ssh_protocol.render_trailer
       { v = Exec_ssh_protocol.newest
       ; exit = Some 0
       ; signal = None
       ; timed_out = false
       ; shim_error = None
       ; observed_syscalls = []
       })

(* The remote shim's typed exit is carried in its trailer, not in the host
   ssh process status. Exercise that wire boundary as well as the local sh
   script, including an unrelated command failure that must stay runtime. *)
let test_remote_read_classifies_only_the_declared_exit_codes () =
  let base, config, meta =
    remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ])
  in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let read ~start_line code =
    with_fake_ssh (fake_ssh_read_status_script code) @@ fun () ->
    Keeper_sandbox_read_backend.read_file ~config ~meta
      ~host_path:"/app/read-target" ~start_line ~max_bytes:4096
      ~timeout_sec:2.0 ()
  in
  List.iter
    (fun start_line ->
      (match read ~start_line
               (Keeper_sandbox_read_backend.confined_open_exit Keeper_sandbox_read_backend.Path_missing) with
       | Error (Keeper_sandbox_read_backend.Missing_file detail) ->
         Alcotest.(check bool) "missing path stays typed" true
           (String_util.contains_substring detail "path_not_found")
       | Error error -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)
       | Ok _ -> Alcotest.fail "missing path read as success");
      (match read ~start_line
               (Keeper_sandbox_read_backend.confined_open_exit Keeper_sandbox_read_backend.Not_a_regular_file) with
       | Error (Keeper_sandbox_read_backend.Not_a_file detail) ->
         Alcotest.(check bool) "directory stays typed" true
           (String_util.contains_substring detail "path_is_not_a_file")
       | Error error -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)
       | Ok _ -> Alcotest.fail "directory read as success");
      match read ~start_line 1 with
      | Error (Keeper_sandbox_read_backend.Read_failed _) -> ()
      | Error error -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)
      | Ok _ -> Alcotest.fail "unexpected command failure read as success")
    [ 1; 10 ]

(* A recall checks the sources of a Keeper's memory on a worker domain, and the
   connection to an endpoint belongs to the server's own. *)
let test_a_read_asked_on_a_worker_domain_reaches_the_endpoint ~domain_mgr () =
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> []) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  with_fake_ssh fake_ssh_success_script @@ fun () ->
  let asked_on, answer =
    Eio.Domain_manager.run domain_mgr (fun () ->
      ( Domain.self ()
      , Keeper_sandbox_read_backend.run_command_bytes ~config ~meta
          ~command_argv:[ "cat"; "notes.txt" ] ~timeout_sec:2.0 () ))
  in
  Alcotest.(check bool) "asked on another domain" false (asked_on = Domain.self ());
  match answer with
  | Ok (status, content) ->
    Alcotest.(check bool) "the command ended well" true (status = Unix.WEXITED 0);
    Alcotest.(check string) "with the endpoint's bytes" "remote-file-content" content
  | Error detail -> Alcotest.fail detail

let test_declared_endpoint_root_maps_as_itself () =
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ]) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let map host_path =
    Keeper_sandbox_read_backend.container_path_of_host ~config ~meta ~host_path
  in
  let own = Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "notes.md" in
  Alcotest.(check (result string string)) "a declared path is the endpoint's own"
    (Ok "/app/drift_monitor/windowing.py") (map "/app/drift_monitor/windowing.py");
  Alcotest.(check (result string string)) "it is normalized lexically"
    (Ok "/app/data/x.npy") (map "/app/./drift_monitor/../data/x.npy");
  Alcotest.(check (result string string)) "the keeper's own tree still translates"
    (Ok "/srv/masc/playground/remote-reader/notes.md") (map own);
  List.iter
    (fun host_path ->
       Alcotest.(check bool) (host_path ^ " stays refused") true
         (Result.is_error (map host_path)))
    [ "/app/../etc/passwd"; "/application/x"; "/etc/passwd" ];
  (* The root an opened file is checked against is the one that admitted
     its path: the declared root for a declared path, the keeper's endpoint
     workspace for its own (#35934). *)
  let root_of host_path =
    Result.map
      (fun (c : Keeper_sandbox_read_backend.confined_path) -> c.root)
      (Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path)
  in
  Alcotest.(check (result string string)) "a declared path is confined to its declared root"
    (Ok "/app") (root_of "/app/drift_monitor/windowing.py");
  Alcotest.(check (result string string)) "the keeper's own path is confined to its workspace"
    (Ok "/srv/masc/playground/remote-reader") (root_of own)

(* A declared root may cover the keeper's own bookkeeping tree. The tree
   keeps its meaning: its names still translate to the keeper's endpoint
   workspace, and only what the tree refused is read as an endpoint path. *)
let test_own_tree_translates_even_under_a_declared_root () =
  let base, config, meta =
    remote_reader_with_allowed_paths ~allowed_paths:(fun base ->
      [ Masc.Keeper_remote_path.normalize_remote base ])
  in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let map host_path =
    Keeper_sandbox_read_backend.container_path_of_host ~config ~meta ~host_path
  in
  let own = Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "notes.md" in
  let elsewhere =
    Filename.concat (Masc.Keeper_remote_path.normalize_remote base) "elsewhere/x.txt"
  in
  Alcotest.(check (result string string)) "the keeper's own file still translates"
    (Ok "/srv/masc/playground/remote-reader/notes.md") (map own);
  Alcotest.(check (result string string)) "the declared root is live for other paths"
    (Ok elsewhere) (map elsewhere)

let test_undeclared_endpoint_root_stays_refused () =
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> []) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Alcotest.(check bool) "without allowed_paths /app is outside the keeper" true
    (Result.is_error
       (Keeper_sandbox_read_backend.container_path_of_host ~config ~meta
          ~host_path:"/app/drift_monitor/windowing.py"));
  let called = Filename.concat base "ssh-called" in
  let spy = Printf.sprintf "#!/bin/sh\necho contacted >> %s\nexit 1\n" (Filename.quote called) in
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_fake_ssh spy @@ fun () ->
  let path = "/app/drift_monitor/windowing.py" in
  (match Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix
           ~config ~meta ~path ~max_bytes:4096 () with
   | Error (Keeper_sandbox_read_backend.Read_refused _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "expected a path refusal before preflight");
  let result = Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
      ~fits_ceiling:(fun _ -> true) ~turn_sandbox_factory:None ~config ~meta
      ~args:(`Assoc ["path", `String path]) in
  Alcotest.(check bool) "Read refuses the path as policy" true
    (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
  Alcotest.(check bool) "neither read asked the endpoint" false (Sys.file_exists called)

(* The keeper names no remote_endpoint, so whether /app is a declared root
   cannot be known. That is the operator's to fix and leads the refusal; the
   tree's own path_outside_sandbox follows it rather than being dropped. *)
let test_unresolved_endpoint_leads_and_keeps_the_tree_refusal () =
  let base, config, meta = setup_config "remote-unresolved" in
  let meta = { meta with sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keepers_dir = Filename.concat base ".masc/config/keepers" in
  ensure_dir keepers_dir;
  write_file (Filename.concat keepers_dir "remote-unresolved.toml")
    {|[keeper]
instructions = "remote read test"
sandbox_profile = "remote_ssh"
|};
  let contains ~needle hay =
    let n = String.length needle in
    let rec from i = i + n <= String.length hay && (String.sub hay i n = needle || from (i + 1)) in
    from 0
  in
  match
    Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ~config ~meta
      ~path:"/app/drift_monitor/windowing.py" ~max_bytes:4096 ()
  with
  | Ok _ -> Alcotest.fail "a path no endpoint could declare was read"
  | Error (Keeper_sandbox_read_backend.Read_failed message) ->
    Alcotest.(check bool) "the endpoint error leads" false
      (String.starts_with ~prefix:"path_outside_sandbox" message);
    Alcotest.(check bool) "the tree refusal follows" true
      (contains ~needle:"(the keeper's tree also refused the path: path_outside_sandbox" message)
  | Error error ->
    Alcotest.failf "expected a backend failure, got %s"
      (Keeper_sandbox_read_backend.read_error_to_string error)
;;

let test_failed_endpoint_preflight_keeps_original_error_and_tree_refusal () =
  (* Only a declared root outside the tree can reach preflight. *)
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> ["/app"]) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let probe =
    Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"
      ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
      ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
      ; release = None
      ; source_identity = None
      ; boot_id = None
      }
  in
  let script =
    Printf.sprintf
      {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
  *) cat >/dev/null 2>/dev/null & printf 'original-preflight-failure\n' >&2; exit 1 ;;
esac
|}
      probe
  in
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_fake_ssh script @@ fun () ->
  match
    Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ~config ~meta
      ~path:"/app/drift_monitor/windowing.py" ~max_bytes:4096 ()
  with
  | Ok _ -> Alcotest.fail "a read continued after the endpoint preflight failed"
  | Error (Keeper_sandbox_read_backend.Read_failed message) ->
    Alcotest.(check bool) "the original preflight failure survives" true
      (String_util.contains_substring message "original-preflight-failure");
    Alcotest.(check bool) "the tree refusal remains attached" true
      (String_util.contains_substring message
         "(the keeper's tree also refused the path: path_outside_sandbox")
  | Error error ->
    Alcotest.failf "expected a backend failure, got %s"
      (Keeper_sandbox_read_backend.read_error_to_string error)
;;

(* Exercise the public result producers through real endpoint dispatch, with
   the existing SSH shim fixture and an Apple-container CLI fixture. *)
let test_read_and_grep_report_the_endpoint_profile ~fs ~net () =
  (* [root] is the Keeper's root where its commands run: both tools name a
     file the way those commands reach it. *)
  let check_results ~config ~meta ~expected ~root =
    let check tool body_field expected_body expected_path
          (result : Masc.Keeper_tool_execution.t) =
      let json = Yojson.Safe.from_string result.raw_output in
      let open Yojson.Safe.Util in
      (match json |> member "ok" with
       | `Bool true -> ()
       | _ -> Alcotest.failf "%s did not succeed: %s" tool result.raw_output);
      Alcotest.(check string) (tool ^ " backend") expected
        (json |> member "via" |> to_string);
      Alcotest.(check bool) (tool ^ " endpoint output") true
        (member body_field json = expected_body);
      Alcotest.(check string) (tool ^ " names the Keeper's own path") expected_path
        (json |> member "path" |> to_string)
    in
    check "Read" "content" (`String "remote-file-content")
      (Filename.concat root "read-target.txt")
      (Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
         ~turn_sandbox_factory:None ~config ~meta
         ~args:(`Assoc [ "path", `String "read-target.txt" ]));
    check "Grep" "matches" (`List [ `String "remote-file-content" ]) root
      (Masc.Keeper_workspace_read_ops.try_handle_with_outcome
         ~turn_sandbox_factory:None ~config ~meta ~raw_path:"."
         ~args:(`Assoc [ "path", `String "."; "pattern", `String "remote" ]))
  in
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let base, config, meta = remote_reader_at ~base:(agent_temp_dir ()) ~allowed_paths:(fun _ -> []) in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_fake_ssh fake_ssh_success_script (fun () ->
    check_results ~config ~meta ~expected:"remote_ssh"
      ~root:"/srv/masc/playground/remote-reader");
  let meta =
    { meta with
      sandbox_profile = Keeper_types_profile_sandbox.Micro_vm;
      microvm_backend = Some Masc.Keeper_microvm_backend.Apple_container }
  in
  write_file (Filename.concat base ".masc/config/keepers/remote-reader.toml")
    {|[keeper]
instructions = "microvm read test"
sandbox_profile = "microvm"
|};
  let cli_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir cli_dir) @@ fun () ->
  let cli_path = Filename.concat cli_dir "container" in
  write_file cli_path (fake_apple_attached_script ~base ~config ~meta);
  Unix.chmod cli_path 0o755;
  let path = cli_dir ^ ":" ^ Option.value ~default:"" (Sys.getenv_opt "PATH") in
  let context = Eio_context.snapshot_state () in
  let previous_fs = Fs_compat.get_fs_opt () in
  Fun.protect ~finally:(fun () ->
    Eio_context.restore_state context;
    match previous_fs with None -> Fs_compat.clear_fs () | Some fs -> Fs_compat.set_fs fs) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Eio_context.set_switch sw;
  Eio_context.set_net net;
  Fs_compat.set_fs fs;
  with_env "PATH" path (fun () ->
    initialize_apple_attached_read_fixture ~sw ~net ~base ~config ~meta;
    check_results ~config ~meta ~expected:"microvm"
      ~root:(Masc.Keeper_sandbox_microvm.keeper_work_root ~keeper_name:meta.name))

(* Three endpoints for a Keeper whose own is [fixture]: [far-root] is shared,
   lies under another root and declares a path of its own; [solo] is a
   private account that is not this Keeper's. *)
let far_root = "/Users/builder/masc"

let named_endpoint_reader ?(far_settings = "allowed_paths = [\"/opt/far-data\"]\n") () =
  let base, config, meta = remote_reader_at ~base:(agent_temp_dir ()) ~allowed_paths:(fun _ -> []) in
  let table ?(extra = "") ~name ~host ~remote_root () =
    Printf.sprintf
      "[exec.ssh.endpoints.%s]\nhost = %S\nuser = \"masc\"\nremote_root = %S\n%s"
      name host remote_root extra
  in
  write_file
    (Filename.concat base ".masc/config/runtime.toml")
    (String.concat "\n"
       [ table ~name:"fixture" ~host:"fixture.invalid" ~remote_root:"/srv/masc/playground" ()
       ; table ~extra:far_settings ~name:"far-root"
           ~host:"far.invalid" ~remote_root:far_root ()
       ; table ~extra:"private_home = true\n" ~name:"solo" ~host:"solo.invalid"
           ~remote_root:"/srv/masc/playground" ()
       ]);
  Ssh_stand_in.save_registered_keys ~base_path:base;
  base, config, meta

(* Every ssh argv is kept, and [take_argv] returns what was kept since it was
   last asked: an empty string means no ssh process started. Every ssh then
   runs [ssh-dial], and the endpoint runs [fake-shim] for each command, so a
   test changes either by writing another text over it. *)
let with_logged_ssh ~base ?(dial = "") ~shim f =
  let ssh_log = Filename.concat base "ssh-argv.log" in
  let dial_path = Filename.concat base "ssh-dial" in
  let shim_path = Filename.concat base "fake-shim" in
  write_file dial_path dial;
  write_file shim_path shim;
  Unix.chmod shim_path 0o755;
  let on_dial =
    Printf.sprintf "printf '%%s\\n' \"$*\" >> %s\n. %s"
      (Filename.quote ssh_log) (Filename.quote dial_path)
  in
  let take_argv () =
    if Sys.file_exists ssh_log
    then (
      let argv = In_channel.with_open_bin ssh_log In_channel.input_all in
      Sys.remove ssh_log;
      argv)
    else ""
  in
  with_fake_ssh ~on_dial (Printf.sprintf "#!/bin/sh\nexec %s \"$@\"\n" (Filename.quote shim_path))
    (fun () -> f ~take_argv)

(* No connection opens: [ssh] ends with its own exit. *)
let dial_nobody_answers = "exit 255\n"

(* The files of one submission are read one after another. A check without an
   answer is not kept for the next call, so each file would wait for the
   connection again. *)
let test_evidence_asks_a_down_endpoint_once () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> []) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  with_logged_ssh ~base ~dial:dial_nobody_answers ~shim:fake_ssh_success_script
  @@ fun ~take_argv ->
  let module Store = Workspace_verification_store in
  let submission_asks () =
    match Masc.Keeper_tool_task_runtime.evidence_artifact_reader ~config ~meta () with
    | None -> Alcotest.fail "expected endpoint reader"
    | Some read ->
      List.map
        (fun relative ->
           (match read ~worker:meta.name ~relative with
            | Error (Store.Evidence_read_error _) -> ()
            | Ok _ | Error _ -> Alcotest.fail (relative ^ ": read from an endpoint that is down"));
           take_argv () <> "")
        [ "first.txt"; "second.txt"; "third.png" ]
  in
  Alcotest.(check (list bool)) "the first file asks for all of them" [ true; false; false ]
    (submission_asks ());
  Alcotest.(check (list bool)) "and the next submission asks for itself" [ true; false; false ]
    (submission_asks ())

(* Where a file belongs is asked of the endpoint's Git after the tool call that
   named the file. After a call that found the endpoint down, the question
   would wait for the connection a second time. *)
let test_a_file_is_not_placed_over_a_lane_that_just_failed () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_logged_ssh ~base ~dial:dial_nobody_answers ~shim:fake_ssh_success_script
  @@ fun ~take_argv ->
  let file_path =
    Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "notes.txt"
  in
  let read () =
    Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path:file_path ~max_bytes:4096
      ~timeout_sec:2.0 ()
  in
  (* Neither endpoint here has a checkout to name, so only the asking differs. *)
  let placing_asks () =
    ignore (take_argv () : string);
    (match
       Masc.Keeper_write_attribution.resolve_for_keeper ~config ~meta ~base_dir:base ~file_path
     with
     | Agent_observation.Unaddressed { reason; _ } ->
       Alcotest.(check string) "no checkout to name" "checkout_unavailable"
         (Agent_observation.Unattributed.reason_to_string reason)
     | Agent_observation.Addressed _ -> Alcotest.fail "the endpoint named a checkout");
    take_argv () <> ""
  in
  (match read () with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "read from an endpoint that is down");
  Alcotest.(check bool) "the lane that just failed is not asked" false (placing_asks ());
  write_file (Filename.concat base "ssh-dial") "";
  (match read () with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error));
  Alcotest.(check bool) "the lane that delivered is" true (placing_asks ());
  write_file (Filename.concat base "ssh-dial")
    ("case \"$*\" in *far.invalid*) " ^ dial_nobody_answers ^ ";; esac\n");
  (match
     (Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
        ~fits_ceiling:(fun _ -> true) ~turn_sandbox_factory:None ~config ~meta
        ~args:(`Assoc [ "path", `String "notes.txt"; "endpoint", `String "far-root" ]))
       .disposition
   with
   | Tool_result.Failed _ -> ()
   | Tool_result.Completed () | Tool_result.Deferred _ ->
     Alcotest.fail "read from a named endpoint that is down");
  Alcotest.(check bool) "and so is one after a call failed on another endpoint" true
    (placing_asks ())

let test_origin_lookup_keeps_the_keepers_command_result () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_logged_ssh ~base ~shim:fake_ssh_success_script @@ fun ~take_argv ->
  let cwd = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let file_path = Filename.concat cwd "notes.txt" in
  let endpoint =
    match Keeper_sandbox_remote_lane.endpoint ~config ~meta ~cwd ~access:Read_only () with
    | Ok endpoint -> endpoint
    | Error detail -> Alcotest.fail detail
  in
  let last () = (Keeper_sandbox_remote.report endpoint).last_dispatch in
  let status expected =
    match last () with
    | Some (Payload_finished { at; status = Unix.WEXITED code }) ->
      Alcotest.(check int) "reported command exit" expected code;
      at
    | _ -> Alcotest.fail "expected a command exit"
  in
  let shim = Filename.concat base "fake-shim" in
  let attribute () =
    ignore (take_argv () : string);
    (match
       Masc.Keeper_write_attribution.resolve_for_keeper ~config ~meta ~base_dir:base ~file_path
     with
     | Agent_observation.Unaddressed _ -> ()
     | Agent_observation.Addressed _ -> Alcotest.fail "no checkout in this fixture");
    Alcotest.(check bool) "the origin lookup reached the endpoint" true (take_argv () <> "")
  in
  write_file shim (fake_ssh_read_status_script 10);
  attribute ();
  Alcotest.(check bool) "no command before a tool runs" true (Option.is_none (last ()));
  write_file shim fake_ssh_success_script;
  (match
     Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path:file_path
       ~max_bytes:4096 ~timeout_sec:2.0 ()
   with
   | Ok body -> Alcotest.(check string) "read returned the file" "remote-file-content" body
   | Error error -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error));
  let read_at = status 0 in
  write_file shim (fake_ssh_read_status_script 10);
  attribute ();
  Alcotest.(check (float 0.)) "no checkout does not replace Read" read_at (status 0);
  (* The same exit is still visible when a regular command returns it. *)
  (match
     Keeper_sandbox_read_backend.run_command_bytes ~config ~meta ~ok_exit_codes:[ 10 ]
       ~command_argv:[ "sh"; "-c"; "exit 10" ] ~timeout_sec:2.0 ()
   with
   | Ok (Unix.WEXITED 10, _) -> ()
   | Ok _ -> Alcotest.fail "wrong command status"
   | Error detail -> Alcotest.fail detail);
  let failed_at = status 10 in
  write_file shim fake_ssh_success_script;
  attribute ();
  Alcotest.(check (float 0.)) "origin lookup cannot hide a nonzero exit" failed_at (status 10);
  let refused_at =
    with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
    with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
    attribute ();
    Alcotest.(check (float 0.)) "fresh preflight cannot hide the failed command"
      failed_at (status 10);
    write_file shim (fake_ssh_read_status_script 9);
    attribute ();
    Alcotest.(check (float 0.)) "a refused attribution preflight also leaves it intact"
      failed_at (status 10);
    (match Keeper_sandbox_remote_lane.endpoint ~config ~meta ~cwd ~access:Read_only () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "ordinary preflight should refuse the same endpoint");
    status 9
  in
  write_file (Filename.concat base "ssh-dial") dial_nobody_answers;
  attribute ();
  Alcotest.(check (float 0.)) "transport trouble preserves the refusal" refused_at (status 9);
  match Keeper_sandbox_remote.lane_standing ~base_path:base ~keeper_name:meta.name with
  | Some (Lane_failed _) -> ()
  | Some (Lane_answering _) | None -> Alcotest.fail "origin lookup lost its transport failure"

(* A Read or Grep call that names an endpoint reaches that endpoint: ssh is
   started for the named host, and the result names this Keeper's folder
   under that endpoint's root. A call that may not name the endpoint is
   refused before ssh starts, and a read on an authority its caller already
   captured cannot name another. *)
let test_read_and_grep_reach_the_endpoint_the_call_names () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_logged_ssh ~base ~shim:fake_ssh_success_script @@ fun ~take_argv ->
  let read ?read_authority ?(path = "read-target.txt") ~meta fields =
    let args = `Assoc (("path", `String path) :: fields) in
    match read_authority with
    | None ->
      Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
        ~turn_sandbox_factory:None ~config ~meta ~args
    | Some read_authority ->
      Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_authority ~fits_ceiling:(fun _ -> true)
        ~read_authority ~turn_sandbox_factory:None ~config ~meta ~args
  in
  let grep ?read_authority ~meta fields =
    let args = `Assoc ([ "path", `String "."; "pattern", `String "remote" ] @ fields) in
    match read_authority with
    | Some read_authority ->
      Masc.Keeper_workspace_ops.handle_tool_search_files_with_authority
        ~read_authority ~turn_sandbox_factory:None ~config ~meta ~args
    | None ->
      Masc.Keeper_workspace_read_ops.try_handle_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~raw_path:"." ~args
  in
  let named name = [ "endpoint", `String name ] in
  let path_of tool (result : Masc.Keeper_tool_execution.t) =
    let json = Yojson.Safe.from_string result.raw_output in
    (match Yojson.Safe.Util.member "ok" json with
     | `Bool true -> ()
     | _ -> Alcotest.failf "%s did not succeed: %s" tool result.raw_output);
    Yojson.Safe.Util.(member "path" json |> to_string)
  in
  let check_host label ~reached ~not_reached =
    let argv = take_argv () in
    Alcotest.(check bool) (label ^ " started ssh for " ^ reached) true
      (String_util.contains_substring argv reached);
    Alcotest.(check bool) (label ^ " started no ssh for " ^ not_reached) false
      (String_util.contains_substring argv not_reached)
  in
  let keeper_root remote_root =
    Keeper_sandbox_remote.keeper_root ~remote_root ~keeper_name:meta.name
  in
  let own_root = keeper_root "/srv/masc/playground" in
  let named_read = read ~meta (named "far-root") in
  Alcotest.(check string) "Read names this Keeper's folder on the named endpoint"
    (Filename.concat (keeper_root far_root) "read-target.txt")
    (path_of "Read" named_read);
  check_host "Read" ~reached:"far.invalid" ~not_reached:"fixture.invalid";
  Alcotest.(check bool) "a file read on a named endpoint is not a file of the Keeper workspace"
    true (Option.is_none named_read.file_target);
  let named_grep = grep ~meta (named "far-root") in
  Alcotest.(check string) "Grep names this Keeper's folder on the named endpoint"
    (keeper_root far_root)
    (path_of "Grep" named_grep);
  check_host "Grep" ~reached:"far.invalid" ~not_reached:"fixture.invalid";
  (* The result of a call on another endpoint says which one. A call that
     ran in the Keeper's own sandbox answers as it always did. *)
  let result_endpoint (result : Masc.Keeper_tool_execution.t) =
    Yojson.Safe.Util.member Masc.Keeper_tool_call_endpoint.result_field
      (Yojson.Safe.from_string result.raw_output)
  in
  Alcotest.(check bool) "the Read result names the endpoint it read on" true
    (result_endpoint named_read = `String "far-root");
  Alcotest.(check bool) "the Grep result names the endpoint it searched on" true
    (result_endpoint named_grep = `String "far-root");
  Alcotest.(check string) "a path the named endpoint declares is read there as itself"
    "/opt/far-data/x.txt"
    (path_of "Read of a declared path"
       (read ~path:"/opt/far-data/x.txt" ~meta (named "far-root")));
  check_host "Read of a declared path" ~reached:"far.invalid" ~not_reached:"fixture.invalid";
  Alcotest.(check bool) "the Keeper's own endpoint does not declare that path" false
    ((read ~path:"/opt/far-data/x.txt" ~meta []).disposition = Tool_result.Completed ());
  Alcotest.(check string) "a refused path starts no ssh" "" (take_argv ());
  let own_by_name = read ~meta (named "fixture") in
  Alcotest.(check string) "a Keeper may name its own endpoint"
    (Filename.concat own_root "read-target.txt")
    (path_of "Read on its own endpoint by name" own_by_name);
  check_host "Read on its own endpoint by name" ~reached:"fixture.invalid"
    ~not_reached:"far.invalid";
  Alcotest.(check bool) "a file read on the Keeper's own endpoint by name names that file" true
    (Option.is_some own_by_name.file_target);
  Alcotest.(check bool) "its result names no other endpoint" true
    (result_endpoint own_by_name = `Null);
  let unnamed = read ~meta [] in
  Alcotest.(check string) "a call that names nothing reads the Keeper's own folder"
    (Filename.concat own_root "read-target.txt")
    (path_of "Read" unnamed);
  check_host "a call that names nothing" ~reached:"fixture.invalid" ~not_reached:"far.invalid";
  Alcotest.(check bool) "a file read in the Keeper's own tree names that file" true
    (Option.is_some unnamed.file_target);
  Alcotest.(check bool) "the result of a call that names nothing has no endpoint field" true
    (result_endpoint unnamed = `Null);
  (* #56962: a Read the endpoint answered with a failure names that endpoint
     too. The endpoint runs [fake-shim] on every call, so swapping its script
     makes it answer each read with the given exit. *)
  let shim_path = Filename.concat base "fake-shim" in
  let with_read_exit code f =
    write_file shim_path (fake_ssh_read_status_script code);
    Fun.protect ~finally:(fun () -> write_file shim_path fake_ssh_success_script) f
  in
  let check_failed label ~expected (result : Masc.Keeper_tool_execution.t) =
    Alcotest.(check bool) (label ^ " failed: " ^ result.raw_output) true
      (match result.disposition with
       | Tool_result.Failed _ -> true
       | Tool_result.Completed () | Tool_result.Deferred () -> false);
    Alcotest.(check bool) (label ^ " names the endpoint it ran on, if another") true
      (result_endpoint result = expected)
  in
  let missing_exit =
    Keeper_sandbox_read_backend.confined_open_exit Keeper_sandbox_read_backend.Path_missing
  in
  List.iter
    (fun (label, code) ->
       with_read_exit code (fun () ->
         check_failed (label ^ " on a named endpoint") ~expected:(`String "far-root")
           (read ~meta (named "far-root"));
         check_failed (label ^ " on the Keeper's own endpoint") ~expected:`Null (read ~meta [])))
    [ "a Read of a missing file", missing_exit; "a Read that failed", 1 ];
  ignore (take_argv () : string);
  let check_refused label ~needle (result : Masc.Keeper_tool_execution.t) =
    Alcotest.(check bool) (label ^ " is the caller's refusal: " ^ result.raw_output) true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
    Alcotest.(check bool) (label ^ " says why: " ^ result.raw_output) true
      (String_util.contains_substring result.raw_output needle);
    Alcotest.(check bool) (label ^ " names no endpoint") true (result_endpoint result = `Null);
    Alcotest.(check string) (label ^ " started no ssh") "" (take_argv ())
  in
  List.iter
    (fun (tool, call) ->
       check_refused (tool ^ " naming an unregistered endpoint")
         ~needle:"remote_ssh_endpoint_unknown" (call ~meta (named "nowhere"));
       check_refused (tool ^ " naming a private account that is not its own")
         ~needle:"remote_ssh_endpoint_private_home" (call ~meta (named "solo"));
       check_refused (tool ^ " naming a blank endpoint")
         ~needle:"must name an endpoint" (call ~meta (named "  "));
       List.iter
         (fun sandbox_profile ->
            check_refused (tool ^ " naming an endpoint from a Keeper that is not remote_ssh")
              ~needle:"endpoint_requires_remote_ssh_sandbox"
              (call ~meta:{ meta with sandbox_profile } (named "far-root")))
         [ Keeper_types_profile_sandbox.Docker; Keeper_types_profile_sandbox.Micro_vm ])
    [ "Read", (fun ~meta fields -> read ~meta fields)
    ; "Grep", (fun ~meta fields -> grep ~meta fields)
    ];
  match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta () with
  | Error reason -> Alcotest.fail (Keeper_sandbox_remote_lane.unavailable_text reason)
  | Ok None -> Alcotest.fail "a remote_ssh Keeper captured no read authority"
  | Ok (Some read_authority) ->
    check_refused "a Read on a captured authority naming an endpoint"
      ~needle:"endpoint_fixed_for_this_read"
      (read ~read_authority ~meta (named "far-root"));
    check_refused "a Grep on a captured authority naming an endpoint"
      ~needle:"endpoint_fixed_for_this_read"
      (grep ~read_authority ~meta (named "far-root"))

let test_source_refusal_precedes_endpoint_preflight () =
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_logged_ssh ~base ~shim:"#!/bin/sh\nexit 1\n" @@ fun ~take_argv ->
  List.iter (fun path ->
    let args = `Assoc
        [ "path", `String path; "endpoint", `String "far-root"; "include_source", `Bool true ] in
    let result = Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
        ~fits_ceiling:(fun _ -> true) ~turn_sandbox_factory:None ~config ~meta ~args in
    Alcotest.(check bool) "a source outside this workspace is a caller refusal" true
      (result.disposition = Tool_result.Failed Tool_result.Policy_rejection);
    Alcotest.(check string) "no SSH preflight" "" (take_argv ()))
    [ "read-target.txt"; "/opt/far-data/read-target.txt" ]
;;

let test_read_plan_keeps_tenant_workspace () =
  let far_settings = {|tenant_id = "north"
tenant_remote_home = "/home/fixture"
tenant_corporation = "research"
|} in
  let base, config, meta = named_endpoint_reader ~far_settings () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let plan =
    match Masc.Keeper_tool_call_endpoint.plan_read ~config ~meta
            ~args:(`Assoc [ "endpoint", `String "far-root" ]) None with
    | Error refusal -> Alcotest.fail refusal.detail
    | Ok plan -> plan
  in
  let expected = Filename.concat far_root "tenants/north/corps/research/keepers/remote-reader" in
  Alcotest.(check (option string)) "paths resolve under the corporation" (Some expected) plan.workspace_root;
  match plan.acquire () with
  | Error refusal -> Alcotest.fail refusal.detail
  | Ok None -> Alcotest.fail "no named endpoint acquired"
  | Ok (Some authority) ->
    Alcotest.(check string) "acquired workspace agrees with the plan" expected
      (Keeper_sandbox_remote_lane.read_authority_workspace_root authority)
;;

let test_read_plan_pins_the_home_decision () =
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  let plan () =
    match Masc.Keeper_tool_call_endpoint.plan_read ~config ~meta
            ~args:(`Assoc [ "endpoint", `String "far-root" ]) None with
    | Error refusal -> Alcotest.fail refusal.detail
    | Ok plan -> plan
  in
  let first = plan () in
  write_file (Filename.concat base ".masc/config/keepers/remote-reader.toml")
    {|[keeper]
instructions = "remote read test"
sandbox_profile = "remote_ssh"
remote_endpoint = "far-root"
|};
  Alcotest.(check (option string)) "new call runs at home" None (plan ()).named;
  Alcotest.(check (option string)) "selected call still names another workspace"
    (Some "far-root") first.named
;;

(* The preflight of a call that names an endpoint asks that endpoint, and its
   failure is the endpoint's: a dependency failure, not the caller's mistake. *)
let test_a_named_endpoint_that_fails_its_preflight_is_unavailable () =
  let base, config, meta = named_endpoint_reader () in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  let shim =
    Printf.sprintf
      {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
  *) cat >/dev/null 2>/dev/null & printf 'named-preflight-failure\n' >&2; exit 1 ;;
esac
|}
      fake_shim_probe
  in
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_logged_ssh ~base ~shim @@ fun ~take_argv ->
  let result =
    Masc.Keeper_tool_filesystem_runtime.handle_read_file_with_outcome ~fits_ceiling:(fun _ -> true)
      ~turn_sandbox_factory:None ~config ~meta
      ~args:(`Assoc [ "path", `String "read-target.txt"; "endpoint", `String "far-root" ])
  in
  Alcotest.(check bool) ("the failed preflight is a dependency failure: " ^ result.raw_output)
    true
    (result.disposition = Tool_result.Failed Tool_result.Dependency_unavailable);
  let argv = take_argv () in
  Alcotest.(check bool) "the preflight asked the named host" true
    (String_util.contains_substring argv "far.invalid");
  Alcotest.(check bool) "the preflight asked nothing of the Keeper's own host" false
    (String_util.contains_substring argv "fixture.invalid")


(* The Keeper's folder on the endpoint as a call's cwd, and a path that climbs
   from it to [segments] (e.g. ["tmp"; "pr_body.md"]). The folder of this host
   that stands for it lies at another depth, so the same path climbs to another
   place from there. *)
let climb_to ~config ~(meta : Masc.Keeper_meta_contract.keeper_meta) segments =
  match Keeper_sandbox_remote_lane.workspace_root ~config ~meta with
  | Error detail -> Alcotest.fail detail
  | Ok cwd ->
    let up =
      String.split_on_char '/' cwd
      |> List.filter (fun part -> part <> "")
      |> List.map (fun (_ : string) -> "..")
    in
    let path = String.concat "/" (up @ segments) in
    cwd, path

let check_read_writers ~internal ~expected ?cwd ~path () =
  let descriptor =
    match Masc.Keeper_tool_descriptor.descriptors_for_internal internal with
    | d :: _ -> d
    | [] -> Alcotest.failf "no descriptor for %s" internal
  in
  let fields =
    ("path", `String path)
    :: (match cwd with None -> [] | Some c -> [ "cwd", `String c ])
  in
  let writers =
    Masc.Keeper_tool_effect.of_call
      ~sandbox:Keeper_types_profile_sandbox.(Remote_ssh, Network_inherit)
      descriptor (`Assoc fields)
    |> Masc.Keeper_tool_effect.writers_before_call
  in
  Alcotest.(check bool)
    (Printf.sprintf "%s writers for path=%s" internal path)
    true (writers = expected)

let test_read_of_a_declared_path_asks_the_endpoint_for_that_path () =
  let read ~base ~config ~meta ?cwd ~path () =
    let frame_path = Filename.concat base ("frame-" ^ string_of_int (Hashtbl.hash (cwd, path))) in
    with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
    match
      Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?cwd ~config ~meta ~path
        ~max_bytes:4096 ()
    with
    | Error message -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string message)
    | Ok content ->
      Alcotest.(check string) "content comes from the endpoint" "remote-file-content" content;
      (match Exec_ssh_protocol.decode_request (read_file frame_path) with
       | Error error -> Alcotest.fail error
       | Ok (request, _stdin) -> request.argv)
  in
  let expect_refused ~base ~config ~meta ?cwd ~path label =
    let frame_path =
      Filename.concat base ("refused-" ^ string_of_int (Hashtbl.hash (label, cwd, path)))
    in
    with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
    (match
       Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?cwd ~config ~meta ~path
         ~max_bytes:4096 ()
     with
     | Ok _ -> Alcotest.failf "%s: expected refusal, got Ok" label
     | Error _ -> ());
    Alcotest.(check bool) (label ^ ": ssh was not called") false (Sys.file_exists frame_path)
  in
  let check_prefix ?(declared_root = "/app") label path argv =
    match argv with
    | [ "sh"; "-c"; script; "sh"; root; actual_path; "4096" ] ->
      Alcotest.(check string) (label ^ " root is the declared path") declared_root root;
      Alcotest.(check string) (label ^ " path") path actual_path;
      Alcotest.(check bool) (label ^ " the opened file is checked against the root") true
        (String_util.contains_substring script "readlink /proc/self/fd/0");
      Alcotest.(check bool) (label ^ " sentinel guards missing paths") true
        (String_util.contains_substring script "if [ ! -e ");
      Alcotest.(check bool) (label ^ " sentinel guards non-files") true
        (String_util.contains_substring script "if [ ! -f ");
      Alcotest.(check bool) (label ^ " command bounds bytes") true
        (String_util.contains_substring script "head -c ")
    | _ ->
      Alcotest.failf "%s: unexpected argv: %s" label (String.concat " " argv)
  in
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  (* Endpoint declaring only /app: /app opens (including via ..), /tmp is refused. *)
  (let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ]) in
   Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
   check_prefix "an absolute declared path" "/app/drift_monitor/windowing.py"
     (read ~base ~config ~meta ~path:"/app/drift_monitor/windowing.py" ());
   check_prefix "a relative path under a declared cwd" "/app/data/reference_embeddings.npy"
     (read ~base ~config ~meta ~cwd:"/app" ~path:"data/reference_embeddings.npy" ());
   let app_cwd, app_climb = climb_to ~config ~meta [ "app"; "drift_monitor"; "windowing.py" ] in
   check_prefix "a climbing path into a declared root" "/app/drift_monitor/windowing.py"
     (read ~base ~config ~meta ~cwd:app_cwd ~path:app_climb ());
   check_read_writers ~internal:"tool_read_file" ~expected:[ Outside_text_laws.Workspace ]
     ~cwd:app_cwd ~path:app_climb ();
   expect_refused ~base ~config ~meta ~path:"/tmp/pr_body.md"
     "/tmp is refused when absent from allowed_paths";
   let tmp_cwd, tmp_climb = climb_to ~config ~meta [ "tmp"; "pr_body.md" ] in
   expect_refused ~base ~config ~meta ~cwd:tmp_cwd ~path:tmp_climb
     "a climbing path to /tmp is refused when absent from allowed_paths");
  (* Endpoint opting into /tmp via allowed_paths: /tmp opens and records Unknown_writer. *)
  let base, config, meta =
    remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app"; "/tmp" ])
  in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  check_prefix ~declared_root:"/tmp" "a file in /tmp when /tmp is in allowed_paths"
    "/tmp/pr_body.md" (read ~base ~config ~meta ~path:"/tmp/pr_body.md" ());
  check_read_writers ~internal:"tool_read_file" ~expected:[ Outside_text_laws.Unknown_writer ]
    ~path:"/tmp/pr_body.md" ();
  let cwd, path = climb_to ~config ~meta [ "tmp"; "pr_body.md" ] in
  Alcotest.(check bool) "the climbing call names a file in /tmp before it runs" true
    (Keeper_sandbox_remote_lane.names_shared_tmp meta.sandbox_profile ~path ~cwd:(Some cwd));
  check_prefix ~declared_root:"/tmp" "a path that climbs out of the Keeper's folder into /tmp"
    "/tmp/pr_body.md" (read ~base ~config ~meta ~cwd ~path ());
  check_read_writers ~internal:"tool_read_file" ~expected:[ Outside_text_laws.Unknown_writer ]
    ~cwd ~path ()

let test_grep_of_a_climbing_path_asks_the_endpoint_for_that_path () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  (* Without /tmp in allowed_paths, Grep refuses /tmp directly and via .. *)
  (let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> []) in
   Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
   let cwd, climb_path = climb_to ~config ~meta [ "tmp"; "pr_body.md" ] in
   List.iter
     (fun (label, args) ->
        let frame_path = Filename.concat base ("grep-refused-" ^ string_of_int (Hashtbl.hash label)) in
        with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
        let execution = Masc.Keeper_workspace_ops.handle_tool_search_files_with_outcome
            ~turn_sandbox_factory:None ~config ~meta ~args in
        Alcotest.(check bool) (label ^ ": refused as policy rejection") true
          (execution.disposition = Tool_result.Failed Tool_result.Policy_rejection);
        Alcotest.(check bool) (label ^ ": ssh was not called") false (Sys.file_exists frame_path))
     [ "direct /tmp", `Assoc [ "pattern", `String "title"; "path", `String "/tmp/pr_body.md" ]
     ; "climbing /tmp", `Assoc [ "pattern", `String "title"; "path", `String climb_path; "cwd", `String cwd ]
     ]);
  (* With /tmp in allowed_paths, Grep climbs to /tmp and classifies it as Unknown_writer. *)
  (let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/tmp" ]) in
   Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
   let cwd, path = climb_to ~config ~meta [ "tmp"; "pr_body.md" ] in
   Alcotest.(check bool) "the climbing Grep names /tmp before it runs" true
     (Keeper_sandbox_remote_lane.names_shared_tmp meta.sandbox_profile ~path ~cwd:(Some cwd));
   check_read_writers ~internal:"tool_search_files"
     ~expected:[ Outside_text_laws.Unknown_writer ] ~cwd ~path ();
   let frame_path = Filename.concat base "climb-tmp-frame" in
   with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
   let execution = Masc.Keeper_workspace_ops.handle_tool_search_files_with_outcome
       ~turn_sandbox_factory:None ~config ~meta
       ~args:(`Assoc [ "pattern", `String "title"; "path", `String path; "cwd", `String cwd ]) in
   Alcotest.(check bool) ("the remote search was dispatched: " ^ execution.raw_output) true
     (execution.disposition = Tool_result.Completed ());
   match Exec_ssh_protocol.decode_request (read_file frame_path) with
   | Error detail -> Alcotest.fail detail
   | Ok (request, _stdin) ->
     Alcotest.(check (option string)) "rg is given the file the call named"
       (Some "/tmp/pr_body.md") (List.nth_opt (List.rev request.argv) 0));
  (* With /app in allowed_paths, Grep climbs to /app and classifies it as Workspace. *)
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ]) in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  let cwd, path = climb_to ~config ~meta [ "app"; "notes.txt" ] in
  Alcotest.(check bool) "a climbing /app path is not /tmp" false
    (Keeper_sandbox_remote_lane.names_shared_tmp meta.sandbox_profile ~path ~cwd:(Some cwd));
  check_read_writers ~internal:"tool_search_files"
    ~expected:[ Outside_text_laws.Workspace ] ~cwd ~path ();
  let frame_path = Filename.concat base "climb-app-frame" in
  with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
  let execution = Masc.Keeper_workspace_ops.handle_tool_search_files_with_outcome
      ~turn_sandbox_factory:None ~config ~meta
      ~args:(`Assoc [ "pattern", `String "title"; "path", `String path; "cwd", `String cwd ]) in
  Alcotest.(check bool) ("the remote search was dispatched: " ^ execution.raw_output) true
    (execution.disposition = Tool_result.Completed ());
  match Exec_ssh_protocol.decode_request (read_file frame_path) with
  | Error detail -> Alcotest.fail detail
  | Ok (request, _stdin) ->
    Alcotest.(check (option string)) "rg is given the /app file the call named"
      (Some "/app/notes.txt") (List.nth_opt (List.rev request.argv) 0)

(* Check the public Grep translation, the real remote request, and rg's
   interpretation of that request. Only its final endpoint path is replaced
   with a local fixture so the command can run without a remote host. *)
let test_grep_preserves_regex_bytes_through_remote_dispatch () =
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ]) in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let descriptor = match Masc.Keeper_tool_descriptor.find_id "agent.search_files" with
    | Some descriptor -> descriptor
    | None -> Alcotest.fail "Grep descriptor is missing" in
  let source = Filename.concat base "grep.txt" in
  write_file source "needleX\nneedle \n needle\n   \nNEEDLE \n";
  List.iteri (fun index (pattern, insensitive, expected_pattern, expected_status, expected_output) ->
    let args = Masc.Keeper_tool_descriptor.translate_input_for_descriptor descriptor
        (`Assoc [ "path", `String "/app/grep.txt"; "pattern", `String pattern;
                  "-i", `Bool insensitive ]) in
    let frame_path = Filename.concat base (Printf.sprintf "grep-frame-%d" index) in
    with_fake_ssh (fake_ssh_recording_script ~frame_path) @@ fun () ->
    let execution = Masc.Keeper_workspace_ops.handle_tool_search_files_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~args in
    Alcotest.(check bool) "the remote search was dispatched" true
      (execution.disposition = Tool_result.Completed ());
    let argv = match Exec_ssh_protocol.decode_request (read_file frame_path) with
      | Error detail -> Alcotest.fail detail
      | Ok (request, _) -> request.argv in
    (match List.rev argv with
     | "/app/grep.txt" :: actual_pattern :: "-e" :: _ ->
       Alcotest.(check string) "only the declared case flag transforms the regex"
         expected_pattern actual_pattern
     | _ -> Alcotest.failf "unexpected Grep command: %s" (String.concat " " argv));
    let local_argv = match List.rev argv with
      | _endpoint_path :: rest -> List.rev rest @ [ source ]
      | [] -> Alcotest.fail "remote search lost its command" in
    let status, output = Process_eio.run_argv_with_status ~cwd:base ~timeout_sec:5.0 local_argv in
    Alcotest.(check bool) "rg decides the original regex validity" true
      (status = Unix.WEXITED expected_status);
    match expected_output with
    | Some expected -> Alcotest.(check string) "rg matches the requested text" expected output
    | None -> ())
    [ "needle ", false, "needle ", 0, Some "2:needle \n";
      " needle", false, " needle", 0, Some "3: needle\n";
      "   ", false, "   ", 0, Some "4:   \n";
      "needle ", true, "(?i)needle ", 0, Some "2:needle \n5:NEEDLE \n";
      "\nneedle", false, "\nneedle", 2, None ]

(* Dispatch N keeps the request the endpoint received as [frame_path].N, read by
   its own length as in [fake_ssh_recording_script], and answers with step N: the
   text on stdout, then the exit status in the trailer. [frame_path].count says
   how many dispatches there were. *)
let fake_ssh_scripted_script ~frame_path ~steps =
  let trailer code =
    Exec_ssh_protocol.render_trailer
      { v = Exec_ssh_protocol.newest
      ; exit = Some code
      ; signal = None
      ; timed_out = false
      ; shim_error = None
      ; observed_syscalls = []
      }
  in
  let arm index (code, stdout) =
    Printf.sprintf "  %d) printf '%%s' %s; printf '%%s' '%s' >&2 ;;" index
      (Filename.quote stdout) (trailer code)
  in
  Printf.sprintf
    {|#!/bin/sh
case "$*" in
  *--probe*) printf '%%s\n' '%s'; exit 0 ;;
esac
base=%s
count=$(cat "$base.count" 2>/dev/null || echo 0)
echo $((count + 1)) > "$base.count"
dd bs=1 count=8 of="$base.$count.len" 2>/dev/null
len=0
for byte in $(od -An -tu1 "$base.$count.len"); do len=$((len * 256 + byte)); done
dd bs=1 count="$len" of="$base.$count.body" 2>/dev/null
cat "$base.$count.len" "$base.$count.body" > "$base.$count"
cat >/dev/null 2>/dev/null &
case "$count" in
%s
  *) ;;
esac
exit 0
|}
    fake_shim_probe
    (Filename.quote frame_path)
    (String.concat "\n" (List.mapi arm steps))

(* rg exits 2 for a missing path, a bad pattern and a half-readable tree
   alike, and the endpoint owns the tree, so this host cannot look at the path.
   Only the endpoint's own "not there" answer makes the failure the caller's
   path. Any other answer leaves it a runtime failure, as before. *)
let test_grep_of_a_missing_endpoint_path_is_a_path_error () =
  let base, config, meta =
    remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ])
  in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let searches = ref 0 in
  let argv_of frame_path index =
    match Exec_ssh_protocol.decode_request (read_file (Printf.sprintf "%s.%d" frame_path index)) with
    | Ok (request, _) -> request.argv
    | Error detail -> Alcotest.fail detail
  in
  (* The failure, the path rg was given, and the path the probe asked about. *)
  let grep ~path ~test_exit =
    incr searches;
    let frame_path = Filename.concat base (Printf.sprintf "grep-frame-%d" !searches) in
    (* rg fails, the endpoint answers the path probe with [test_exit], and a path
       that is there goes on to the pattern probe, where rg accepts the pattern. *)
    let steps = [ 2, "rg: missing: No such file or directory (os error 2)\n"; test_exit, ""; 1, "" ] in
    with_fake_ssh (fake_ssh_scripted_script ~frame_path ~steps) @@ fun () ->
    let execution =
      Masc.Keeper_workspace_read_ops.try_handle_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~raw_path:path
        ~args:(`Assoc [ "path", `String path; "pattern", `String "needle" ])
    in
    let searched =
      match List.rev (argv_of frame_path 0) with
      | last :: _ -> last
      | [] -> Alcotest.fail "rg was dispatched with no arguments"
    in
    execution, searched, argv_of frame_path 1
  in
  (* POSIX: [test -e] exits 1 when the path does not exist. *)
  let missing, searched, probe = grep ~path:"/app/missing.txt" ~test_exit:1 in
  Alcotest.(check bool) "a path the endpoint says is missing is the caller's" true
    (missing.disposition = Tool_result.Failed Tool_result.Policy_rejection);
  Alcotest.(check bool) "the failure names the path and the way forward" true
    (String_util.contains_substring missing.raw_output "path_not_found: /app/missing.txt"
     && String_util.contains_substring missing.raw_output "list your workspace root");
  Alcotest.(check (list string)) "the probe asks the endpoint about that path"
    (Masc.Keeper_workspace_read_ops.path_probe_argv "/app/missing.txt") probe;
  Alcotest.(check string) "rg was given the same path" "/app/missing.txt" searched;
  let present, _, _ = grep ~path:"/app/missing.txt" ~test_exit:0 in
  Alcotest.(check bool) "a path that exists leaves rg's exit 2 a runtime failure" true
    (present.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  Alcotest.(check bool) "rg's own message survives" true
    (String_util.contains_substring present.raw_output "No such file or directory");
  let unknown, _, _ = grep ~path:"/app/missing.txt" ~test_exit:2 in
  Alcotest.(check bool) "an answer that is neither yes nor no proves nothing" true
    (unknown.disposition = Tool_result.Failed Tool_result.Runtime_failure);
  (* The keeper's own tree has a different name on the endpoint than on this
     host. The probe asks for the endpoint's name, the one rg was given. *)
  let own, searched, probe = grep ~path:"notes.md" ~test_exit:1 in
  Alcotest.(check bool) "rg was given the endpoint's name, not this host's" false
    (String.starts_with ~prefix:base searched);
  Alcotest.(check (list string)) "the probe asks the endpoint about the same name"
    (Masc.Keeper_workspace_read_ops.path_probe_argv searched) probe;
  Alcotest.(check bool) "the failure shows the endpoint's name" true
    (own.disposition = Tool_result.Failed Tool_result.Policy_rejection
     && String_util.contains_substring own.raw_output ("path_not_found: " ^ searched))

(* rg exits 2 for a pattern it cannot compile, and for a missing path, an unknown
   type and a half-readable tree alike. The backend that ran rg is asked to
   compile the pattern alone, and only its exit status makes the failure the
   caller's. Any other answer leaves it a runtime failure, as before. *)
let test_grep_of_a_pattern_rg_cannot_compile_is_the_callers () =
  let base, config, meta =
    remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> [ "/app" ])
  in
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let searches = ref 0 in
  let argv_of frame_path index =
    match Exec_ssh_protocol.decode_request (read_file (Printf.sprintf "%s.%d" frame_path index)) with
    | Ok (request, _) -> request.argv
    | Error detail -> Alcotest.fail detail
  in
  let rg_message = "rg: regex parse error: unopened group\n" in
  (* The failure, and the argv of every dispatch in the order they happened. *)
  let grep ?(file_type = "") ~pattern ~steps () =
    incr searches;
    let frame_path = Filename.concat base (Printf.sprintf "pattern-frame-%d" !searches) in
    with_fake_ssh (fake_ssh_scripted_script ~frame_path ~steps) @@ fun () ->
    let type_field = if file_type = "" then [] else [ "type", `String file_type ] in
    let execution =
      Masc.Keeper_workspace_read_ops.try_handle_with_outcome
        ~turn_sandbox_factory:None ~config ~meta ~raw_path:"/app/src"
        ~args:(`Assoc ([ "path", `String "/app/src"; "pattern", `String pattern ] @ type_field))
    in
    let dispatched = int_of_string (String.trim (read_file (frame_path ^ ".count"))) in
    execution, List.init dispatched (argv_of frame_path)
  in
  let is_class class_ (execution : Masc.Keeper_tool_execution.t) =
    execution.disposition = Tool_result.Failed class_
  in
  (* rg fails, the path is there, and the backend's rg cannot compile it. *)
  let bad, dispatched =
    grep ~pattern:"(" ~steps:[ 2, rg_message; 0, ""; 2, "" ] ()
  in
  Alcotest.(check bool) "a pattern the backend cannot compile is the caller's" true
    (is_class Tool_result.Policy_rejection bad);
  Alcotest.(check bool) "rg's own message survives" true
    (String_util.contains_substring bad.raw_output "regex parse error");
  Alcotest.(check int) "rg, the path probe, the pattern probe" 3 (List.length dispatched);
  Alcotest.(check (list string)) "the last dispatch compiles the pattern alone"
    (Masc.Keeper_workspace_read_ops.pattern_probe_argv "(") (List.nth dispatched 2);
  (* A pattern that starts with a dash is still the argument of -e. *)
  let dashed, dispatched =
    grep ~pattern:"-foo(" ~steps:[ 2, rg_message; 0, ""; 2, "" ] ()
  in
  Alcotest.(check bool) "a leading dash makes no difference" true
    (is_class Tool_result.Policy_rejection dashed);
  Alcotest.(check (list string)) "the pattern follows -e"
    [ "rg"; "-e"; "-foo("; "/dev/null" ] (List.nth dispatched 2);
  (* Exit 1 is rg accepting the pattern: the cause is something else. *)
  let accepted, _ = grep ~pattern:"needle" ~steps:[ 2, rg_message; 0, ""; 1, "" ] () in
  Alcotest.(check bool) "a pattern the backend accepts leaves exit 2 a runtime failure" true
    (is_class Tool_result.Runtime_failure accepted);
  (* A probe that ended some other way proves nothing. *)
  let unproven, _ = grep ~pattern:"needle" ~steps:[ 2, rg_message; 0, ""; 3, "" ] () in
  Alcotest.(check bool) "an answer that is neither yes nor no proves nothing" true
    (is_class Tool_result.Runtime_failure unproven);
  (* A missing path is judged first, and ends the questions. *)
  let missing, dispatched = grep ~pattern:"(" ~steps:[ 2, rg_message; 1, "" ] () in
  Alcotest.(check bool) "a missing path is still a path error" true
    (is_class Tool_result.Policy_rejection missing
     && String_util.contains_substring missing.raw_output "path_not_found: /app/src");
  Alcotest.(check int) "the pattern is not asked about" 2 (List.length dispatched);
  (* A type the backend knows leaves the pattern as the remaining suspect. *)
  let typed, dispatched =
    grep ~file_type:"ocaml" ~pattern:"(" ~steps:[ 2, rg_message; 0, ""; 0, "ocaml: *.ml\n"; 2, "" ] ()
  in
  Alcotest.(check bool) "a known type and an uncompilable pattern" true
    (is_class Tool_result.Policy_rejection typed);
  Alcotest.(check (list string)) "the type inventory comes before the pattern probe"
    [ "rg"; "--type-list" ] (List.nth dispatched 2);
  Alcotest.(check (list string)) "and the pattern probe is last"
    (Masc.Keeper_workspace_read_ops.pattern_probe_argv "(") (List.nth dispatched 3);
  (* A type the backend does not know is proof enough: the pattern is not asked. *)
  let unknown, dispatched =
    grep ~file_type:"mli" ~pattern:"needle" ~steps:[ 2, rg_message; 0, ""; 0, "ocaml: *.ml\n" ] ()
  in
  Alcotest.(check bool) "a type the backend does not know is the caller's" true
    (is_class Tool_result.Policy_rejection unknown);
  Alcotest.(check int) "rg, the path probe, the type inventory" 3 (List.length dispatched);
  (* An inventory that could not be read proves nothing about the type. *)
  let unread, dispatched =
    grep ~file_type:"mli" ~pattern:"needle" ~steps:[ 2, rg_message; 0, ""; 3, ""; 1, "" ] ()
  in
  Alcotest.(check bool) "an unreadable inventory leaves exit 2 a runtime failure" true
    (is_class Tool_result.Runtime_failure unread);
  Alcotest.(check int) "and the pattern is still asked about" 4 (List.length dispatched);
  (* So does an inventory with no type names in it. *)
  let unlisted, _ =
    grep ~file_type:"mli" ~pattern:"needle" ~steps:[ 2, rg_message; 0, ""; 0, "\n"; 1, "" ] ()
  in
  Alcotest.(check bool) "an inventory with no types in it proves nothing" true
    (is_class Tool_result.Runtime_failure unlisted)

(* analyze_image reads a generated image through this prefix. The endpoint's
   bytes come back as they are, even when they spell the keeper's remote
   root: the text reads map that root to the host's, which is right for
   Read's lines and corrupts an image. *)
let test_raw_prefix_keeps_remote_bytes_that_spell_the_workspace_root () =
  let base, config, meta = remote_reader_with_allowed_paths ~allowed_paths:(fun _ -> []) in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  let bytes = "\137PNG /srv/masc/playground/remote-reader\n" in
  let script =
    Printf.sprintf "#!/bin/sh\n%scat >/dev/null 2>/dev/null &\nprintf '%%b' %s\nprintf '%%s' %s >&2\nexit 0\n"
      answer_probe
      (Filename.quote "\\0211PNG /srv/masc/playground/remote-reader\\n")
      (Filename.quote
         (Exec_ssh_protocol.render_trailer
            { v = Exec_ssh_protocol.newest
            ; exit = Some 0
            ; signal = None
            ; timed_out = false
            ; shim_error = None
            ; observed_syscalls = []
            }))
  in
  with_fake_ssh script @@ fun () ->
  match
    Masc.Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ~config ~meta
      ~path:"shot.png" ~max_bytes:4096 ()
  with
  | Error message ->
    Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string message)
  | Ok content -> Alcotest.(check string) "the endpoint's bytes, unchanged" bytes content

let test_sandbox_container_label_args_include_owner_scope () =
  let args =
    Keeper_sandbox_runtime.docker_label_args
      ~base_path:"/tmp/masc"
      ~keeper_name:"min/jae"
      ~container_kind:Masc.Keeper_sandbox_runtime_classify.Turn_container
      ~network_label:"none" ()
  in
  let has_label value = List.mem value args in
  let has_label_prefix prefix =
    List.exists (String.starts_with ~prefix) args
  in
  Alcotest.(check bool) "component label" true
    (has_label "masc.mcp.component=keeper-sandbox");
  Alcotest.(check bool) "base path hash label" true
    (has_label_prefix "masc.mcp.base_path_hash=");
  Alcotest.(check bool) "sanitized keeper label" true
    (has_label "masc.mcp.keeper=min_jae");
  Alcotest.(check bool) "kind label" true
    (has_label "masc.mcp.kind=turn");
  Alcotest.(check bool) "owner pid label" true
    (has_label
       ("masc.mcp.owner_pid=" ^ string_of_int (Unix.getpid ())));
  Alcotest.(check bool) "started_at label" true
    (has_label_prefix "masc.mcp.started_at=");
  Alcotest.(check bool) "network label" true
    (has_label "masc.mcp.network=none")

let test_base_path_hash_relative_input_anchors_to_cwd_not_env_base () =
  let root = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir root) @@ fun () ->
  let cwd = Filename.concat root "cwd" in
  let env_base = Filename.concat root "env-base" in
  Unix.mkdir cwd 0o755;
  Unix.mkdir env_base 0o755;
  let saved_cwd = Sys.getcwd () in
  Masc_test_deps.with_workspace env_base @@ fun () ->
  Fun.protect
    ~finally:(fun () -> Sys.chdir saved_cwd)
    (fun () ->
       Sys.chdir cwd;
       Alcotest.(check string)
         "relative base hash anchor"
         (Filename.concat (Unix.realpath cwd) "relative-base")
         (Keeper_sandbox_runtime.normalize_base_path_for_hash "relative-base"))

let test_sandbox_container_label_args_include_managed_ttl () =
  let args =
    Keeper_sandbox_runtime.docker_label_args
      ~ttl_sec:90.0
      ~base_path:"/tmp/masc"
      ~keeper_name:"kappa-keeper"
      ~container_kind:Masc.Keeper_sandbox_runtime_classify.Managed_container
      ~network_label:"inherit" ()
  in
  let has_label value = List.mem value args in
  Alcotest.(check bool) "managed kind label" true
    (has_label "masc.mcp.kind=managed");
  Alcotest.(check bool) "ttl label" true
    (has_label "masc.mcp.ttl_sec=90");
  Alcotest.(check bool) "inherit network label" true
    (has_label "masc.mcp.network=inherit")

let docker_network_args_exn mode =
  match Keeper_sandbox_runtime.docker_network_args mode with
  | Ok pair -> pair
  | Error detail -> Alcotest.failf "expected docker network args, got %s" detail
;;

let test_docker_network_args_follow_masc_policy () =
  let args_none, label_none =
    docker_network_args_exn Keeper_types_profile_sandbox.Network_none
  in
  Alcotest.(check (list string)) "network none passes docker flag"
    [ "--network"; "none" ] args_none;
  Alcotest.(check string) "network none label" "none" label_none;
  let args_inherit, label_inherit =
    docker_network_args_exn Keeper_types_profile_sandbox.Network_inherit
  in
  Alcotest.(check (list string)) "network inherit uses host network (#10431)"
    [ "--network"; "host" ] args_inherit;
  Alcotest.(check string) "network inherit label" "inherit" label_inherit

(* The listing is parsed by column, not by substring: a network whose name
   contains the policy network's must not read as it already existing, or a
   policy guest boots onto a network nobody created. *)
let network_row id = Printf.sprintf {|{"id":"%s","status":{}}|} id

let present listing =
  match Masc.Keeper_sandbox_microvm.policy_network_present ~keeper_name:"probe" ~listing with
  | Ok answer -> answer
  | Error detail -> Alcotest.failf "expected the listing to decode: %s" detail
;;

let test_the_policy_network_is_matched_by_id_not_substring () =
  let name = Masc.Keeper_sandbox_microvm.policy_network_name ~keeper_name:"probe" in
  Alcotest.(check bool) "an exact id matches" true
    (present (Printf.sprintf "[%s]" (network_row name)));
  Alcotest.(check bool) "a longer name does not" false
    (present (Printf.sprintf "[%s]" (network_row (name ^ "-staging"))));
  Alcotest.(check bool) "a name it is a suffix of does not" false
    (present (Printf.sprintf "[%s]" (network_row ("old-" ^ name))));
  Alcotest.(check bool) "an empty array does not" false (present "[]");
  Alcotest.(check bool) "and it is found beside others" true
    (present (Printf.sprintf "[%s,%s]" (network_row "default") (network_row name)))

(* Output that does not decode is an error, never "absent": reading it as
   absence drives a create against a network that may already exist, and the
   guest is then refused with a message about the wrong step. *)
let test_undecodable_output_is_an_error_not_absence () =
  List.iter
    (fun (listing, label) ->
      Alcotest.(check bool) label true
        (Result.is_error
           (Masc.Keeper_sandbox_microvm.policy_network_present ~keeper_name:"probe" ~listing)))
    [ "NETWORK  SUBNET\nmasc-egress-policy  192.168.128.0/24\n", "the human table is refused"
    ; "", "empty output is refused"
    ; "{\"id\":\"masc-egress-policy\"}", "a bare object is refused"
    ; "not json", "garbage is refused"
    ; "[{}]", "a row without an id cannot establish absence"
    ; "[{\"id\":7}]", "a row with a non-string id is refused"
    ; "[{\"id\":\"  \"}]", "a blank id is refused"
    ; "[null]", "a non-object row is refused"
    ; "[{\"id\":\"default\",\"id\":\"masc-egress-policy-probe\"}]", "duplicate ids are refused"
    ; "[{\"id\":\"masc-egress-policy-probe\"},{}]", "a match does not hide a later malformed row"
    ; "[{}, {\"id\":\"masc-egress-policy-probe\"}]", "a match does not hide an earlier malformed row"
    ]

(* A policy guest has one route and it is the proxy. A boot that does not
   know that address would produce a guest reaching nothing with no way to
   say why, so it is refused instead -- which is the shape this lane shipped
   in and did not work. *)
let test_a_policy_boot_without_its_proxy_is_refused () =
  match
    Masc.Keeper_sandbox_microvm.network_args_for
      Masc.Keeper_microvm_backend.Apple_container
      ~dns:None
      ~keeper_name:"probe"
      ~policy_proxy:None
      Keeper_types_profile_sandbox.Network_policy
  with
  | Ok args ->
    Alcotest.failf "a policy guest booted with no proxy address: %s"
      (String.concat " " args)
  | Error detail ->
    Alcotest.(check bool) "the refusal names the missing address" true
      (String_util.contains_substring detail "proxy")

(* And with one, the guest is told where it is. Every spelling, because the
   clients do not agree on which they read. *)
let test_a_policy_boot_points_the_guest_at_its_proxy () =
  match
    Masc.Keeper_sandbox_microvm.network_args_for
      Masc.Keeper_microvm_backend.Apple_container
      ~dns:None
      ~keeper_name:"probe"
      ~policy_proxy:
        (Some
           { Masc.Keeper_sandbox_microvm.gateway = "192.168.128.1"
           ; port = 51234
           ; proxy_auth = None
           })
      Keeper_types_profile_sandbox.Network_policy
  with
  | Error detail -> Alcotest.failf "expected a policy boot, got %s" detail
  | Ok args ->
    let joined = String.concat " " args in
    Alcotest.(check bool) "attached to the host-only network" true
      (String_util.contains_substring
         joined
         (Masc.Keeper_sandbox_microvm.policy_network_name ~keeper_name:"probe"));
    Alcotest.(check bool) "with no resolver of its own" true
      (List.mem "--no-dns" args);
    List.iter
      (fun name ->
        Alcotest.(check bool) (name ^ " points at the proxy") true
          (String_util.contains_substring joined
             (name ^ "=http://192.168.128.1:51234")))
      [ "http_proxy"; "https_proxy"; "HTTP_PROXY"; "HTTPS_PROXY" ];
    (* An exception list here would be a second allowlist the proxy never
       sees and cannot record. *)
    Alcotest.(check bool) "and no NO_PROXY exception list" false
      (String_util.contains_substring joined "NO_PROXY");
    (match
       Masc.Keeper_sandbox_microvm.network_args_for
         Masc.Keeper_microvm_backend.Apple_container
         ~dns:None
         ~keeper_name:"probe"
         ~policy_proxy:
           (Some
              { Masc.Keeper_sandbox_microvm.gateway = "192.168.128.1"
              ; port = 51234
              ; proxy_auth = Some "deadbeef0123"
              })
         Keeper_types_profile_sandbox.Network_policy
     with
     | Error detail -> Alcotest.failf "expected a credentialed policy boot, got %s" detail
     | Ok authed_args ->
       let authed_joined = String.concat " " authed_args in
       List.iter
         (fun name ->
           Alcotest.(check bool) (name ^ " carries the per-listener credential") true
             (String_util.contains_substring authed_joined
                (name ^ "=http://masc:deadbeef0123@192.168.128.1:51234")))
         [ "http_proxy"; "https_proxy"; "HTTP_PROXY"; "HTTPS_PROXY" ])

(* Two keepers, two networks. A shared network plus a listener on every
   interface let a guest reach a neighbour's proxy port through the common
   gateway and go out under that keeper's allowlist, recorded as that keeper.
   Measured 2026-09-05: separate [--internal] networks get separate subnets
   and a guest on one cannot reach the other's gateway on any port. *)
let test_each_keeper_gets_its_own_policy_network () =
  let name keeper = Masc.Keeper_sandbox_microvm.policy_network_name ~keeper_name:keeper in
  Alcotest.(check bool) "two keepers do not share a network" false
    (String.equal (name "alder") (name "spruce"));
  Alcotest.(check bool) "and the name says whose it is" true
    (String_util.contains_substring (name "alder") "alder");
  (* The boot attaches the guest to its own keeper's network and no other. *)
  let args_for keeper =
    match
      Masc.Keeper_sandbox_microvm.network_args_for
        Masc.Keeper_microvm_backend.Apple_container
        ~dns:None
        ~keeper_name:keeper
        ~policy_proxy:
          (Some
             { Masc.Keeper_sandbox_microvm.gateway = "192.168.128.1"
             ; port = 51234
             ; proxy_auth = None
             })
        Keeper_types_profile_sandbox.Network_policy
    with
    | Ok args -> String.concat " " args
    | Error detail -> Alcotest.failf "expected a policy boot, got %s" detail
  in
  Alcotest.(check bool) "alder attaches to alder's network" true
    (String_util.contains_substring (args_for "alder") (name "alder"));
  Alcotest.(check bool) "and not to spruce's" false
    (String_util.contains_substring (args_for "alder") (name "spruce"))

let apple_policy_network_name_valid name =
  let length = String.length name in
  let is_lower_alnum = function
    | 'a' .. 'z' | '0' .. '9' -> true
    | _ -> false
  in
  let is_interior c =
    is_lower_alnum c || Char.equal c '.' || Char.equal c '-' || Char.equal c '_'
  in
  let rec interior_valid index =
    index >= length - 1 || (is_interior name.[index] && interior_valid (index + 1))
  in
  length > 0
  && length <= 63
  && is_lower_alnum name.[0]
  && is_lower_alnum name.[length - 1]
  && interior_valid 1
;;

let test_policy_network_names_fit_apple_and_preserve_owner_identity () =
  let name keeper = Masc.Keeper_sandbox_microvm.policy_network_name ~keeper_name:keeper in
  Alcotest.(check string) "an already-valid name is preserved"
    "masc-egress-policy-probe" (name "probe");
  let long_a = String.make 128 'a' in
  let long_b = String.make 127 'a' ^ "b" in
  let digest_shaped = "foo-0123456789abcdef0123456789abcdef" in
  List.iter
    (fun keeper ->
       Alcotest.(check bool)
         (Printf.sprintf "%S produces an Apple-valid network name" keeper)
         true
         (apple_policy_network_name_valid (name keeper)))
    [ "Foo"; "foo"; String.make 45 'a'; long_a; "trailing-"; "trailing."; "trailing_"; digest_shaped ];
  Alcotest.(check bool) "case-distinct keepers keep distinct networks" false
    (String.equal (name "Foo") (name "foo"));
  Alcotest.(check bool) "long names with a shared prefix stay distinct" false
    (String.equal (name long_a) (name long_b));
  Alcotest.(check bool) "a digest-shaped name cannot impersonate a hashed owner" false
    (String.equal (name digest_shaped) ("masc-egress-policy-" ^ digest_shaped))

(* The gateway is whatever container assigned the network, read rather than
   assumed: a compiled-in address is right until a host has a network on that
   subnet already. *)
let test_the_gateway_is_read_from_the_network () =
  Alcotest.(check (result string string)) "the inspected gateway comes through"
    (Ok "192.168.130.1")
    (Masc.Keeper_sandbox_microvm.policy_network_gateway
       ~inspect:{|[{"id":"masc-egress-policy","status":{"ipv4Gateway":"192.168.130.1"}}]|});
  List.iter
    (fun (inspect, label) ->
      Alcotest.(check bool) label true
        (Result.is_error
           (Masc.Keeper_sandbox_microvm.policy_network_gateway ~inspect)))
    [ {|[{"id":"masc-egress-policy","status":{}}]|}, "an absent gateway is an error"
    ; "[]", "an empty listing is an error"
    ; "not json", "garbage is an error"
    ]

(* Only the backend that carries the lane has a network to create. *)
let test_only_the_policy_backend_has_a_policy_network () =
  Alcotest.(check bool) "apple_container answers" true
    (match
       Masc.Keeper_sandbox_microvm.policy_network_create_argv_for
         Masc.Keeper_microvm_backend.Apple_container ~keeper_name:"probe"
     with
     | Ok argv -> List.mem "--internal" argv
     | Error _ -> false);
  List.iter
    (fun backend ->
      Alcotest.(check bool)
        (Masc.Keeper_microvm_backend.to_string backend ^ " refuses") true
        (match Masc.Keeper_sandbox_microvm.policy_network_create_argv_for backend ~keeper_name:"probe" with
         | Error _ -> true
         | Ok _ -> false))
    [ Masc.Keeper_microvm_backend.Microsandbox; Masc.Keeper_microvm_backend.Nerdctl_kata ]

(* Docker's egress boundary is unmeasured, so the policy lane refuses there
   rather than emitting args that might not close. A silent
   fallback to inherit is the failure this pins. *)
let test_docker_refuses_the_policy_lane () =
  match Keeper_sandbox_runtime.docker_network_args Keeper_types_profile_sandbox.Network_policy with
  | Ok (args, label) ->
    Alcotest.failf "docker accepted the policy lane: args=[%s] label=%s"
      (String.concat " " args) label
  | Error detail ->
    Alcotest.(check bool) "the refusal names the mode and the profile" true
      (String_util.contains_substring detail "policy"
       && String_util.contains_substring detail "docker")

let test_docker_config_mount_args () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let config_root = Filename.concat base ".masc/config" in
  ensure_dir config_root;
  Alcotest.(check string) "host config root"
    config_root
    (Keeper_sandbox_runtime.docker_config_host_root ~base_path:base);
  Alcotest.(check (list string)) "config mount"
    [ "-v"
    ; config_root ^ ":/tmp/masc-runtime/.masc/config:ro"
    ]
    (Keeper_sandbox_runtime.docker_config_mount_args
       ~base_path:base)

let test_docker_failure_class_is_typed_and_serializes_stable_string () =
  let open Masc.Keeper_sandbox_runtime_classify in
  Alcotest.(check string)
    "runtime error class serializes to stable string"
    "docker_runtime_error"
    (docker_failure_class_to_string Docker_runtime_error);
  Alcotest.(check bool)
    "info classifier maps timeout output to Docker_daemon_timeout"
    true
    (match
       classify_docker_info_failure
         ~status:(Unix.WEXITED 124)
     with
     | Docker_daemon_timeout -> true
     | _ -> false)

let test_docker_workspace_state_mount_args_expose_safe_subset () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let masc_root = Filename.concat base ".masc" in
  ensure_dir (Filename.concat masc_root "tasks");
  write_file (Filename.concat (Filename.concat masc_root "tasks") "backlog.json") "{}";
  write_file (Filename.concat masc_root "board_posts.jsonl") "";
  ensure_dir (Filename.concat masc_root "auth");
  write_file (Filename.concat (Filename.concat masc_root "auth") "keeper.token") "secret";
  let container_root = "/home/keeper/playground/acme-sandbox" in
  let specs =
    Keeper_sandbox_runtime.docker_workspace_state_mount_specs
      ~base_path:base
  in
  let tasks_host = Filename.concat masc_root "tasks" in
  let board_host = Filename.concat masc_root "board_posts.jsonl" in
  Alcotest.(check bool) "mounts tasks under runtime .masc" true
    (List.mem
       (tasks_host ^ ":/tmp/masc-runtime/.masc/tasks:ro")
       specs);
  Alcotest.(check bool) "does not mount tasks at host absolute target" false
    (List.mem (tasks_host ^ ":" ^ tasks_host ^ ":ro") specs);
  Alcotest.(check bool) "mounts board posts" true
    (List.mem
       (board_host ^ ":/tmp/masc-runtime/.masc/board_posts.jsonl:ro")
       specs);
  Alcotest.(check bool) "all targets stay under runtime .masc" true
    (List.for_all
       (fun spec ->
         match String.split_on_char ':' spec with
         | [ _source; target; "ro" ] ->
           String.starts_with ~prefix:"/tmp/masc-runtime/.masc/" target
         | _ -> false)
       specs);
  Alcotest.(check bool) "no targets nested under playground bind mount" true
    (List.for_all
       (fun spec ->
         match String.split_on_char ':' spec with
         | [ _source; target; "ro" ] ->
           not (String.starts_with ~prefix:(container_root ^ "/") target)
         | _ -> false)
       specs);
  Alcotest.(check bool) "does not mount auth" false
    (List.exists (fun spec -> String_util.contains_substring spec "/auth/") specs)

(* An image name the host catalog could not resolve is the image check's
   failure, and its reason reaches both the record and the admission refusal
   rather than being dropped for a missing tag. *)
let test_docker_preflight_keeps_the_unresolved_reason () =
  with_fake_docker fake_docker_preflight_ok_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let reason = "sandbox_image \"rust\" is not in the image catalog" in
  match Keeper_sandbox_runtime.docker_preflight ~image:(Error reason) ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
    Alcotest.(check bool) "not ok" false preflight.ok;
    Alcotest.(check (result string string)) "the reason is kept" (Error reason)
      preflight.image;
    (match Keeper_sandbox_runtime.docker_preflight_rejection preflight with
     | None -> Alcotest.fail "an unresolved image was not refused"
     | Some refusal ->
       Alcotest.(check bool) "the refusal carries the reason" true
         (String_util.contains_substring refusal reason));
    let json = Keeper_sandbox_runtime.docker_preflight_to_yojson preflight in
    Alcotest.(check string) "the JSON names the reason" reason
      (Yojson.Safe.Util.(json |> member "image_unresolved" |> to_string))

let test_docker_preflight_reports_ready_image () =
  with_fake_docker fake_docker_preflight_ok_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  match Keeper_sandbox_runtime.docker_preflight ~image:(Ok "alpine:test") ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
    Alcotest.(check bool) "preflight ok" true preflight.ok;
    Alcotest.(check bool) "image present" true preflight.image_present;
    Alcotest.(check (list string)) "no failure classes" []
      preflight.failure_classes;
    let json = Keeper_sandbox_runtime.docker_preflight_to_yojson preflight in
    Alcotest.(check bool)
      "no product command inventory"
      true
      Yojson.Safe.Util.(member "required_commands" json = `Null);
    Alcotest.(check bool)
      "no missing command admission field"
      true
      Yojson.Safe.Util.(member "missing_commands" json = `Null)

let test_docker_preflight_respects_custom_image_argument () =
  with_fake_docker fake_docker_preflight_custom_image_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  match Keeper_sandbox_runtime.docker_preflight ~image:(Ok "custom:test") ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
    Alcotest.(check bool) "custom image succeeds" true preflight.ok;
    Alcotest.(check bool) "custom image present" true preflight.image_present;
    Alcotest.(check (result string string)) "preflight record image matches custom"
      (Ok "custom:test") preflight.image

let test_docker_preflight_surfaces_image_inspect_error () =
  with_fake_docker fake_docker_preflight_missing_image_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  match Keeper_sandbox_runtime.docker_preflight ~image:(Ok "missing:test") ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
      Alcotest.(check bool) "preflight fails" false preflight.ok;
      Alcotest.(check bool) "image unavailable" false preflight.image_present;
      Alcotest.(check bool) "failure class is image_inspect_error" true
        (List.mem "image_inspect_error" preflight.failure_classes);
      Alcotest.(check bool) "failure class is not image timeout" false
        (List.mem "image_inspect_timeout" preflight.failure_classes);
      Alcotest.(check (list string))
        "next action preserves the generic inspect boundary"
        [ "Inspect the configured Docker image and daemon using the exact command output above." ]
        preflight.next_actions

let test_docker_preflight_does_not_infer_daemon_state_from_stderr () =
  with_fake_docker fake_docker_preflight_daemon_unavailable_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  match Keeper_sandbox_runtime.docker_preflight ~image:(Ok "alpine:test") ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
      Alcotest.(check bool) "preflight fails" false preflight.ok;
      Alcotest.(check bool) "failure class is generic runtime error" true
        (List.mem "docker_runtime_error" preflight.failure_classes);
      Alcotest.(check bool) "stderr does not create daemon semantic class" false
        (List.mem "docker_daemon_unavailable" preflight.failure_classes)

let test_docker_preflight_classifies_image_inspect_timeout () =
  with_fake_docker fake_docker_preflight_image_timeout_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  match Keeper_sandbox_runtime.docker_preflight ~image:(Ok "alpine:test") ~timeout_sec:5.0 () with
  | None -> Alcotest.fail "expected docker preflight report"
  | Some preflight ->
      Alcotest.(check bool) "preflight fails" false preflight.ok;
      Alcotest.(check bool) "image absent after timeout" false preflight.image_present;
      Alcotest.(check bool) "failure class is image inspect timeout" true
        (List.mem "image_inspect_timeout" preflight.failure_classes);
      Alcotest.(check bool) "not misclassified as image missing" false
        (List.mem "image_missing" preflight.failure_classes)

let fake_docker_security_options_script options_json =
  Printf.sprintf
    "#!/bin/sh\n\
case \"$1\" in\n\
  info)\n\
    printf '%%s\\n' %s\n\
    exit 0\n\
    ;;\n\
esac\n\
printf 'unexpected docker invocation\\n' >&2\n\
exit 2\n"
    (Filename.quote options_json)

let test_docker_hardening_parses_security_options_tokens () =
  (* Substrings in unrelated profile paths or option values must not satisfy
     the rootless or userns hardening gates. *)
  let deceptive =
    fake_docker_security_options_script
      {|["name=seccomp,profile=/etc/docker/rootless.json","name=apparmor,profile=no-userns","profile=rootless","name=rootless-fake"]|}
  in
  with_fake_docker deceptive (fun () ->
    with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" (fun () ->
      with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "true" (fun () ->
        with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" (fun () ->
          match Keeper_sandbox_runtime.ensure_keeper_sandbox_runtime ~timeout_sec:5.0 with
          | Ok _ ->
            Alcotest.fail "substring in seccomp profile path must not pass require_rootless"
          | Error msg ->
            Alcotest.(check bool) "reports missing rootless" true
              (String_util.contains_substring msg "rootless")));
      with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" (fun () ->
        with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "true" (fun () ->
          match Keeper_sandbox_runtime.ensure_keeper_sandbox_runtime ~timeout_sec:5.0 with
          | Ok _ ->
            Alcotest.fail "substring in apparmor profile must not pass require_userns"
          | Error msg ->
            Alcotest.(check bool) "reports missing userns" true
              (String_util.contains_substring msg "userns")))));
  (* Exact name=rootless / name=userns entries pass, as do bare tokens. *)
  List.iter
    (fun (label, payload) ->
       with_fake_docker (fake_docker_security_options_script payload) (fun () ->
         with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" (fun () ->
           with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "true" (fun () ->
             with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "true" (fun () ->
               match Keeper_sandbox_runtime.ensure_keeper_sandbox_runtime ~timeout_sec:5.0 with
               | Ok args -> Alcotest.(check (list string)) (label ^ " passes") [] args
               | Error msg -> Alcotest.failf "%s should pass hardening: %s" label msg)))))
    [ "key-value SecurityOptions", {|["name=seccomp,profile=builtin","name=rootless","name=userns"]|}
    ; "bare SecurityOptions tokens", {|["rootless","userns"]|}
    ]

let test_read_backend_preserves_image_inspect_timeout () =
  with_fake_docker fake_docker_preflight_image_timeout_script @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  match
    Keeper_sandbox_read_backend.run_command_with_status ~config ~meta
      ~command_argv:[ "sh"; "-c"; "exit 0" ]
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok _ -> Alcotest.fail "expected image inspect timeout to prevent the read"
  | Error message ->
    Alcotest.(check bool) message true
      (String.starts_with ~prefix:"docker_sh_failed: image_inspect_timeout: " message)

let test_run_command_nonzero_exit_errors_by_default () =
  with_fake_docker fake_docker_exit_1_script @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command_with_status ~config ~meta
      ~command_argv:[ "rg"; "needle"; "/home/keeper/playground/demo.txt" ]
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Ok (_st, _out) ->
      Alcotest.fail "expected exit=1 docker command to error by default"
  | Error msg ->
      Alcotest.(check bool) "error preserves exit code" true
        (let needle = "exit=1" in
         let nlen = String.length needle in
         let mlen = String.length msg in
         let rec loop i =
           if i + nlen > mlen then false
           else if String.sub msg i nlen = needle then true
           else loop (i + 1)
         in
         loop 0)

let test_run_command_allows_configured_nonzero_exit () =
  with_fake_docker ~guest:true fake_docker_exit_1_script @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command_with_status
      ~exits:[ 0, Stdout; 1, Stdout ] ~config ~meta
      ~command_argv:[ "rg"; "needle"; "/home/keeper/playground/demo.txt" ]
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Error msg ->
      Alcotest.failf "expected exit=1 to be allowed for rg, got %s" msg
  | Ok (st, out) ->
      Alcotest.(check (pair string int)) "preserves rg no-match status"
        ("exit", 1)
        (match st with
         | Unix.WEXITED code -> ("exit", code)
         | Unix.WSIGNALED code -> ("signaled", code)
         | Unix.WSTOPPED code -> ("stopped", code));
      Alcotest.(check string) "preserves stdout on allowed exit"
        "no matches\n" out

let test_run_command_preserves_bare_command_argv () =
  with_fake_docker fake_docker_echo_command_script @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command_with_status ~config ~meta
      ~command_argv:
        [ "head"; "-n"; "1"; "/home/keeper/playground/acme-sandbox/scratch/demo.txt" ]
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Error msg ->
      Alcotest.failf "expected bare command argv echo, got %s" msg
  | Ok (st, out) ->
      Alcotest.(check (pair string int)) "echo script exits cleanly"
        ("exit", 0)
        (match st with
         | Unix.WEXITED code -> ("exit", code)
         | Unix.WSIGNALED code -> ("signaled", code)
         | Unix.WSTOPPED code -> ("stopped", code));
      Alcotest.(check string) "preserves bare head argv"
        "head -n 1 /home/keeper/playground/acme-sandbox/scratch/demo.txt\n" out

(* Model an image whose default entrypoint intercepts an absent program and
   returns 1, the exit Grep accepts as no match. Clearing that entrypoint must
   expose the program's own outcome, including a genuine no-match exit 1. *)
let with_image_entrypoint_search ?(transport_failure = false) ~program_exit f =
  let script =  {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n'; exit 0 ;;
  run) shift ;;
  *) exit 2 ;;
esac
cleared=false
while [ "$#" -gt 0 ]; do
  case "$1" in
    --entrypoint)
      if [ "$2" = "" ]; then cleared=true; fi
      shift 2 ;;
    alpine:test) shift; break ;;
    *) shift ;;
  esac
done
if [ "$cleared" != true ]; then
  printf 'image entrypoint intercepted the read program\n' >&2
  exit 1
fi
PATH=$(dirname "$0"):$PATH
export PATH
exec "$@"
|} in
  let script = if transport_failure then fake_docker_exit_1_script else script in
  with_fake_docker script @@ fun () ->
  let rg = Filename.concat (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH")) "rg" in
  write_file rg (Printf.sprintf "#!/bin/sh\nexit %d\n" program_exit);
  Unix.chmod rg 0o700;
  let base, config, meta = setup_config "entrypoint-search" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  ensure_dir (Keeper_sandbox.host_root_abs_of_meta ~config meta);
  f (Masc.Keeper_workspace_read_ops.try_handle_with_outcome
      ~turn_sandbox_factory:None ~config ~meta ~raw_path:"."
      ~args:(`Assoc ["path", `String "."; "pattern", `String "needle"]))

let test_unconfirmed_search_is_runtime_failure () =
  with_image_entrypoint_search ~transport_failure:true ~program_exit:1 (fun execution ->
    Alcotest.(check bool) "a CLI exit cannot establish an empty result" true
      (execution.disposition = Tool_result.Failed Tool_result.Runtime_failure))

let test_guest_status_and_payload_are_separate () =
  let script = {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n';;
  run)
    while [ "$#" -gt 0 ] && [ "$1" != alpine:test ]; do shift; done
    shift
    exec "$@";;
  *) exit 2;;
esac
|} in
  with_fake_docker script @@ fun () ->
  let base, config, meta = setup_config "guest-read" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let literal = "two words ' \"\n$var" in
  let status_text = "\x1emasc-read-v1:1\x1e" in
  let argv =
    [ "sh"; "-c"; {|printf '%s' "$1"; printf '%s' "$2" >&2; exit 2|}
    ; "fixture"; literal; status_text ]
  in
  match Keeper_sandbox_read_backend.run_command_with_status ~config ~meta ~command_argv:argv
          ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ] ~max_bytes:256 ~timeout_sec:5. () with
  | Ok (Unix.WEXITED 2, body) ->
    Alcotest.(check string) "remove only the control suffix" (status_text ^ "\n" ^ literal) body
  | Ok _ -> Alcotest.fail "wrong guest status"
  | Error detail -> Alcotest.fail detail

let test_unconfirmed_guest_status () =
  let base, config, meta = setup_config "unconfirmed" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  List.iter (fun (code, stderr) ->
    let script = Printf.sprintf {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n';;
  run) printf 'partial'; printf '%%s' %s >&2; exit %d;;
  *) exit 2;;
esac
|} (Filename.quote stderr) code in
    with_fake_docker script @@ fun () ->
    Alcotest.(check bool) "a response requires both the launcher and the guest" true
      (Keeper_sandbox_read_backend.run_command_with_status ~config ~meta ~command_argv:[ "rg" ]
         ~exits:[ 0, Stdout; 1, Stdout ] ~max_bytes:256 ~timeout_sec:5. ()
       |> Result.is_error))
    [ 0, ""; 0, "\x1emasc-read-v1:1"; 0, "\x1emasc-read-v1:01\x1e"
    ; 0, "\x1emasc-read-v1:256\x1e"; 0, "\x1emasc-read-v1:1\x1etrailing"
    ; 1, "\x1emasc-read-v1:1\x1e" ]

let test_unrepresentable_docker_argument_precedes_launch () =
  let base, config, meta = setup_config "invalid-argument" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let attempted = Filename.concat base "attempted" in
  let script = Printf.sprintf "#!/bin/sh\nprintf x >> %s\nexit 1\n" (Filename.quote attempted) in
  with_fake_docker script @@ fun () ->
  List.iter (fun arg ->
    let result = Keeper_sandbox_read_backend.run_command_with_status
      ~config ~meta ~command_argv:[ "cat"; arg ] ~max_bytes:128 ~timeout_sec:5. () in
    Alcotest.(check bool) "invalid argv refused" true (Result.is_error result))
    [ "file\255"; "file\000tail" ];
  List.iter (fun command_argv ->
    let result = Keeper_sandbox_read_backend.run_command_with_status
      ~config ~meta ~command_argv ~exits:[0, Stdout; 1, Stdout] ~max_bytes:128 ~timeout_sec:5. () in
    Alcotest.(check bool) "invalid exec name refused" true (Result.is_error result))
    [ []; [""]; ["--"]; ["-c"]; ["-a"; "label"; "/usr/bin/printf"; "hi"] ];
  List.iter (fun code ->
    let result = Keeper_sandbox_read_backend.run_command_with_status
      ~config ~meta ~command_argv:["rg"; "-i"; "needle"] ~exits:[0, Stdout; code, Status_only]
      ~max_bytes:128 ~timeout_sec:5. () in
    Alcotest.(check bool) "shell failure cannot be an answer" true (Result.is_error result))
    [126; 127; 137];
  Alcotest.(check bool) "no Docker operation" false (Sys.file_exists attempted)

let test_negative_limit_before_path () =
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_path = Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "absent" in
  match Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path ~max_bytes:(-1) ~timeout_sec:5. () with
  | Error (Keeper_sandbox_read_backend.Read_failed _) -> ()
  | Ok _ | Error _ -> Alcotest.fail "invalid request was treated as a path observation"

let test_search_missing_program_is_runtime_failure () =
  with_image_entrypoint_search ~program_exit:127 (fun execution ->
    Alcotest.(check bool) "missing program is not successful lookup" true
      (execution.disposition = Tool_result.Failed Tool_result.Runtime_failure))

let test_search_real_no_match_survives_entrypoint_override () =
  with_image_entrypoint_search ~program_exit:1 (fun execution ->
    Alcotest.(check bool) "real no-match stays completed" true
      (execution.disposition = Tool_result.Completed ());
    match execution.data with
    | Some data ->
      Alcotest.(check bool) "successful empty search" true
        (Yojson.Safe.Util.member "ok" data = `Bool true
         && Yojson.Safe.Util.member "matches" data = `List [])
    | None -> Alcotest.fail "completed search lost its structured data")

(* What Grep lists when this host's rg searches [files]. The fake docker drops
   the last argument, the container spelling of the Keeper's folder, and
   searches the folder itself, one file after the other in name order. *)
let grep_with_host_rg ~files fields =
  let base, config, meta = setup_config "host-search" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir host_root;
  List.iter (fun (name, text) -> write_file (Filename.concat host_root name) text) files;
  let script =
    {|case "$1" in
  info|image) printf '[]\n'; exit 0;;
  run) ;;
  *) exit 2;;
esac
while [ "$1" != alpine:test ]; do shift; done
shift
[ "$1" = rg ] || exit 2
shift
kept=$(($# - 1))
while [ "$kept" -gt 0 ]; do
  set -- "$@" "$1"
  shift
  kept=$((kept - 1))
done
shift
cd |}
    ^ Filename.quote host_root
    ^ {| || exit 2
exec rg --sort path "$@" .
|}
  in
  with_fake_docker ~guest:true script @@ fun () ->
  match
    Masc.Keeper_workspace_read_ops.try_handle_with_outcome
      ~turn_sandbox_factory:None ~config ~meta ~raw_path:"."
      ~args:(`Assoc (("path", `String ".") :: fields))
  with
  | { data = Some data; _ } ->
    Yojson.Safe.Util.(member "matches" data |> to_list |> filter_string)
  | { data = None; raw_output; _ } ->
    Alcotest.failf "Grep gave no structured answer: %s" raw_output

(* The match is at the end of a line longer than all the output Grep reads. *)
let test_a_long_line_does_not_hide_the_other_matches () =
  let matches =
    grep_with_host_rg [ "pattern", `String "needle" ]
      ~files:
        [ "a_long.json", String.make 1_100_000 'x' ^ "needle\n"
        ; "b.ml", "let needle = 1\n"
        ; "c.ml", "let needle = 2\n"
        ]
  in
  Alcotest.(check (list string)) "every file with a match is named"
    [ "./a_long.json"; "./b.ml"; "./c.ml" ]
    (List.map (fun line -> List.hd (String.split_on_char ':' line)) matches)

let test_a_file_with_more_matches_than_shown_says_so () =
  let listed ~matching_lines =
    grep_with_host_rg [ "pattern", `String "needle"; "limit", `Int 2 ]
      ~files:[ "many.txt", String.concat "" (List.init matching_lines (fun _ -> "needle\n")) ]
    |> List.length
  in
  Alcotest.(check int) "two matches are the whole answer" 2 (listed ~matching_lines:2);
  Alcotest.(check int) "a third one adds an entry that says so" 3 (listed ~matching_lines:3)

(* [max_bytes] used to be a trim of a finished answer: [cat] wrote the whole
   file, the drainer read every byte to EOF, and only then was the prefix cut.
   The limit travels to the producer now, which is what this pins -- the
   returned value is the same bounded prefix either way, so restoring the
   [cat] argv passes every assertion except this one. *)
let test_read_asks_the_sandbox_for_a_bounded_prefix () =
  with_fake_docker ~guest:true fake_docker_echo_command_script @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_path = Filename.concat host_root "scratch/oversize.bin" in
  ensure_dir (Filename.dirname host_path);
  write_file host_path (String.make 8192 'x');
  let confined =
    match
      Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path
    with
    | Ok mapped -> mapped
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check string) "a shared-mount path is confined to the container root"
    (Keeper_sandbox.container_root meta.name) confined.root;
  match
    Keeper_sandbox_read_backend.read_file ~config ~meta ~host_path
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Error error ->
      Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string error)
  | Ok echoed_command ->
      Alcotest.(check string) "the sandbox is asked for the prefix, not the file"
        (String.concat " "
           (Keeper_sandbox_read_backend.confined_read_argv ~confined
              (Keeper_sandbox_read_backend.Line_window { start_line = 1; max_bytes = 4096 }))
         ^ "\n")
        echoed_command

let test_run_command_fallback_uses_docker_spawn_slot ~clock () =
  with_fake_docker fake_docker_slow_run_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let log_path = fake_docker_log_path () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let result = ref None in
  Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw (fun () ->
          result :=
            Some
              (Keeper_sandbox_read_backend.run_command_with_status
                 ~config ~meta
                 ~command_argv:
                   [ "cat"; "/home/keeper/playground/acme-sandbox/scratch/demo.txt" ]
                 ~max_bytes:4096 ~timeout_sec:5.0 ()));
      let run_started () =
        Sys.file_exists log_path
        && String_util.contains_substring (read_file log_path) "run-started"
      in
      Alcotest.(check bool)
        "fallback docker run holds Docker_spawn slot after run starts"
        true
        (wait_until ~clock ~attempts:300 (fun () ->
             run_started () && docker_spawn_in_flight () > 0)));
  (match !result with
   | None -> Alcotest.fail "expected docker read command result"
   | Some (Error msg) ->
       Alcotest.failf "expected docker read command success, got %s" msg
   | Some (Ok (st, out)) ->
       Alcotest.(check (pair string int)) "slow docker exits cleanly"
         ("exit", 0)
         (match st with
          | Unix.WEXITED code -> ("exit", code)
          | Unix.WSIGNALED code -> ("signaled", code)
          | Unix.WSTOPPED code -> ("stopped", code));
       Alcotest.(check string) "slow docker stdout" "slow ok\n" out);
   Alcotest.(check int) "Docker_spawn slot released" 0
     (docker_spawn_in_flight ())

let test_run_command_projects_keeper_secret_dir () =
  with_fake_docker fake_docker_log_run_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let log_path = fake_docker_log_path () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let secret_root =
    Filename.concat
      (Filename.concat (Filename.concat base Common.masc_dirname) "secrets")
      (Workspace_utils.safe_filename meta.name)
  in
  let token_path = Filename.concat (Filename.concat secret_root "env") "GH_TOKEN" in
  let ssh_path =
    Filename.concat
      (Filename.concat secret_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  ensure_dir (Filename.dirname token_path);
  ensure_dir (Filename.dirname ssh_path);
  write_file token_path "projected-token\n";
  write_file ssh_path "PRIVATE KEY";
  match
    Keeper_sandbox_read_backend.run_command_with_status
      ~config
      ~meta
      ~command_argv:[ "echo"; "hello" ]
      ~max_bytes:4096
      ~timeout_sec:5.0
      ()
  with
  | Error msg -> Alcotest.failf "expected success, got %s" msg
  | Ok (_st, _out) ->
    let line = read_file log_path in
    Alcotest.(check bool) "projected raw token not in docker argv" false
      (String_util.contains_substring line "projected-token");
    Alcotest.(check bool) "projected env uses env-file" true
      (String_util.contains_substring line "--env-file ");
    Alcotest.(check bool) "projected file mounted read-only" true
      (String_util.contains_substring line (ssh_path ^ ":/home/keeper/.ssh/id_ed25519:ro"));
    (match env_file_path_from_docker_line line with
     | None -> Alcotest.fail "missing --env-file path in docker log"
     | Some env_file ->
       Alcotest.(check bool) "env-file cleaned after docker run" false
         (Sys.file_exists env_file))

let test_run_command_scrubs_sensitive_env () =
  with_fake_docker fake_docker_env_dump_script @@ fun () ->
  with_env "GH_TOKEN" "ghp_secret" @@ fun () ->
  with_env "ANTHROPIC_API_KEY" "sk-ant-secret" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let log_path = fake_docker_log_path () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_sandbox_read_backend.run_command_with_status ~config ~meta
      ~command_argv:[ "echo"; "hello" ]
      ~max_bytes:4096 ~timeout_sec:5.0 ()
  with
  | Error msg -> Alcotest.failf "expected success, got %s" msg
  | Ok (_st, _out) ->
      let env_dump_path = log_path ^ ".env" in
      let env_dump = read_file env_dump_path in
      Alcotest.(check bool) "GH_TOKEN scrubbed" false
        (String_util.contains_substring env_dump "GH_TOKEN=");
      Alcotest.(check bool) "ANTHROPIC_API_KEY scrubbed" false
        (String_util.contains_substring env_dump "ANTHROPIC_API_KEY=")

let with_turn_runtime_reader ?(script = fake_docker_turn_runtime_script) f =
  with_fake_docker ~guest:true script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect ~finally:(fun () ->
    Keeper_sandbox_factory.cleanup factory;
    cleanup_dir base) @@ fun () ->
  f ~base ~config ~meta ~host_root ~host_config_dir ~factory

let test_turn_search_streams () =
  with_turn_runtime_reader @@ fun ~base:_ ~config ~meta ~host_root:_ ~host_config_dir:_ ~factory ->
  let search arg limit expected_status expected =
    match Keeper_sandbox_read_backend.run_command_with_status ~turn_sandbox_factory:factory
        ~config ~meta ~command_argv:[ "rg"; arg ] ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ]
        ~max_bytes:limit ~timeout_sec:5. () with
    | Error detail -> Alcotest.fail detail
    | Ok (status, body) ->
      Alcotest.(check bool) "original exit" true (status = Unix.WEXITED expected_status);
      Alcotest.(check string) arg expected body
  in
  search "matched-with-warning" 128 0 "path:1:line\n";
  search "no-match-warning" 128 1 "";
  search "partial-search" 128 2 "cannot search\npath:1:line\n";
  search "partial-search" 6 2 "cannot"

let test_turn_raw_reads_leave_no_files () =
  with_turn_runtime_reader @@ fun ~base ~config ~meta ~host_root ~host_config_dir:_ ~factory ->
  let capture_dir = Masc.Keeper_execute_output_files.capture_directory ~base_path:base in
  ensure_dir capture_dir;
  let retained = Filename.concat capture_dir "previous.raw" in
  Out_channel.with_open_bin retained (fun channel -> output_string channel "Execute");
  let check_ownership () =
    Alcotest.(check (list string)) "only Execute evidence remains" [ "previous.raw" ]
      (Sys.readdir capture_dir |> Array.to_list);
    Alcotest.(check string) "Execute evidence unchanged" "Execute" (read_file retained)
  in
  let read path =
    Keeper_sandbox_read_backend.read_complete_file ~turn_sandbox_factory:factory
      ~config ~meta ~host_path:(Filename.concat host_root path) ~timeout_sec:5. ()
  in
  Alcotest.(check (result string string)) "complete stdout" (Ok "exec ok\n") (read "demo.png");
  check_ownership ();
  Alcotest.(check (result string string)) "binary stdout excludes stderr"
    (Ok "\255PNG") (read "binary-body");
  check_ownership ();
  (match read "binary-status" with
   | Error detail ->
     Alcotest.(check bool) "failure doesn't leak binary" false (String.contains detail '\255');
     Alcotest.(check bool) "failed byte count" true (String_util.contains_substring detail "binary_bytes=4")
   | Ok _ -> Alcotest.fail "failed command returned a file");
  check_ownership ();
  (match Keeper_sandbox_read_backend.read_raw_prefix ~turn_sandbox_factory:factory
           ~config ~meta ~host_path:(Filename.concat host_root "stderr-only")
           ~max_bytes:4 ~timeout_sec:5. () with
   | Error (Keeper_sandbox_read_backend.Read_failed _) -> ()
   | Error detail -> Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string detail)
   | Ok _ -> Alcotest.fail "refusal returned bytes");
  check_ownership ()

let test_turn_refusal_without_capture ~restore () =
  let module Read = Keeper_sandbox_read_backend in
  with_turn_runtime_reader @@ fun ~base:_ ~config ~meta ~host_root ~host_config_dir:_ ~factory ->
  let search () = Read.run_command_bytes ~turn_sandbox_factory:factory
    ~ok_exit_codes:[ 0; 11 ] ~config ~meta ~command_argv:[ "failed-search" ]
    ~timeout_sec:5. ()
  in
  (match search () with
   | Ok (Unix.WEXITED 11, bytes) -> Alcotest.(check string) "failed search payload" "partial" bytes
   | Error detail -> Alcotest.fail detail
   | Ok _ -> Alcotest.fail "lost admitted command status");
  let read path =
    Read.read_raw_prefix ~turn_sandbox_factory:factory ~config ~meta
      ~host_path:(Filename.concat host_root path) ~max_bytes:4 ~timeout_sec:5. ()
  in
  Fun.protect ~finally:restore @@ fun () ->
  Process_eio.reset_for_testing ();
  List.iter (fun (path, refusal) ->
    match read path, refusal with
    | Error (Read.Missing_file _), Read.Path_missing
    | Error (Read.Not_a_file _), Read.Not_a_regular_file
    | Error (Read.Read_refused _), (Read.Outside_root | Read.Root_moved) -> ()
    | Error error, _ -> Alcotest.fail (Read.read_error_to_string error)
    | Ok _, _ -> Alcotest.fail "a refused file returned bytes")
    [ "missing-binary", Read.Path_missing; "not-file-binary", Read.Not_a_regular_file;
      "outside-binary", Read.Outside_root; "root-moved-binary", Read.Root_moved ];
  Alcotest.(check bool) "a preview cannot satisfy a successful read" true
    (Result.is_error (read "binary-body"));
  Alcotest.(check bool) "a preview cannot satisfy an admitted Git exit" true
    (Result.is_error (search ()))

(* Keep the name reserved but not yet running while more reads arrive.
   A second run of that name fails. An unrelated Keeper can still run. *)
let held_docker_start = {|#!/bin/sh
set -eu
base=$(dirname "$0")
case "$1" in
  info|image) echo '[]' ;;
  inspect) [ -f "$base/up-$4" ] && echo true ;;
  ps) exit 0 ;;
  run)
    if [ "$4" = "$(cat "$base/held")" ] && [ ! -f "$base/retry" ]; then
      if ! mkdir "$base/reserved"; then
        touch "$base/duplicate"
        exit 1
      fi
      printf x > "$base/entered"
      read -r answer < "$base/release"
      [ "$answer" = ready ] || exit 1
    fi
    touch "$base/up-$4"
    echo started ;;
  exec)
    for command do :; done
    mkdir "$base/sent-$command"
    if [ "$command" = first ]; then read -r wait < "$base/finish"; fi
    printf '%s' "$command" ;;
  *) exit 2 ;;
esac
|}

let with_fifo path f =
  Unix.mkfifo path 0o600;
  let fd = Unix.openfile path [Unix.O_RDWR; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)

type first_start = Starts | Refused | Starter_cancelled

let test_parallel_first_reads ~clock outcome () =
  with_turn_runtime_reader ~script:held_docker_start
  @@ fun ~base:_ ~config ~meta ~host_root ~host_config_dir:_ ~factory ->
  let file = Filename.concat (Filename.dirname (fake_docker_log_path ())) in
  let runtime factory =
    match Keeper_sandbox_factory.resolve factory ~cwd:host_root with
    | Runtime {runtime; _} -> runtime
    | No_factory | Remote_ssh_profile -> Alcotest.fail "expected a Docker runtime"
  in
  let module Runtime = Keeper_turn_sandbox_runtime in
  let first = runtime factory in
  let container_name = Runtime.For_testing.keeper_docker_container_name first in
  write_file (file "held") container_name;
  let next_turn = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect ~finally:(fun () -> Keeper_sandbox_factory.cleanup next_turn)
  @@ fun () ->
  let second = runtime next_turn in
  (* The FIFOs order the operations. A timeout only bounds a deadlock. *)
  let timeout_sec = 30. in
  let read factory command =
    Keeper_sandbox_read_backend.run_command ~turn_sandbox_factory:factory
      ~config ~meta ~command_argv:["cat"; command] ~max_bytes:(String.length command)
      ~timeout_sec ()
  in
  let received command = function
    | Ok data -> Alcotest.(check string) "own command returned" command data
    | Error detail -> Alcotest.fail detail
  in
  with_fifo (file "entered") @@ fun entered ->
  with_fifo (file "release") @@ fun release ->
  with_fifo (file "finish") @@ fun finish ->
  let signal fd answer =
    let line = answer ^ "\n" in
    let size = String.length line in
    if Unix.write_substring fd line 0 size <> size then Alcotest.fail "incomplete signal"
  in
  Eio.Time.with_timeout_exn clock timeout_sec @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let context, report = Eio.Promise.create () in
  let leader = Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun cancel ->
      Eio.Promise.resolve report cancel;
      read factory "first")) in
  Eio_unix.await_readable entered;
  let send factory command =
    command, Eio.Fiber.fork_promise ~sw (fun () -> read factory command)
  in
  let waiting =
    [send factory "one"; send factory "two"; send factory "three";
     send next_turn "four"; send next_turn "five"]
  in
  Eio.Fiber.first
    (fun () -> ignore (read factory "withdrawn"); Alcotest.fail "read bypassed startup")
    (fun () -> ());
  let other = make_meta ~name:"other-reader" ~sandbox:Keeper_types_profile_sandbox.Docker in
  let independent = Runtime.create ~config ~meta:other ~image:(Runtime.image first) () in
  ensure_dir (Runtime.host_root independent);
  (match Runtime.exec_argv ~validate_cached_container:true independent
           ~cwd:(Runtime.host_root independent) ~command_argv:["cat"; "other"] with
   | Ok _ -> ()
   | Error detail -> Alcotest.fail detail);
  (match outcome with
   | Starts -> signal release "ready"
   | Refused -> signal release "fail"
   | Starter_cancelled ->
     write_file (file "retry") "";
     Eio.Cancel.cancel (Eio.Promise.await context) Exit);
  let checked = List.map (fun (name, job) -> name, Eio.Promise.await_exn job) waiting in
  signal finish "finish";
  let leader_result = Eio.Promise.await leader in
  Alcotest.(check bool) "no conflicting run" false (Sys.file_exists (file "duplicate"));
  Alcotest.(check bool) "cancelled waiter sent no command" false
    (Sys.file_exists (file "sent-withdrawn"));
  match outcome, leader_result with
  | Refused, Ok (Error detail) ->
    List.iter (fun (name, answer) ->
      Alcotest.(check (result string string)) "shared start failure" (Error detail) answer;
      Alcotest.(check bool) "command not submitted" false
        (Sys.file_exists (file ("sent-" ^ name)))) checked;
    write_file (file "retry") "";
    received "retry" (read factory "retry")
  | Starts, Ok result ->
    received "first" result;
    List.iter (fun (name, result) -> received name result) checked;
    List.iter (fun handle ->
      Alcotest.(check bool) "each turn acquired the running container" true
        (Runtime.For_testing.get_state handle = Runtime.Running {container_name}))
      [first; second]
  | Starter_cancelled, Error (Eio.Cancel.Cancelled _) ->
    List.iter (fun (name, result) -> received name result) checked
  | _, Error exn -> raise exn
  | Refused, Ok (Ok _) | Starter_cancelled, Ok _ ->
    Alcotest.fail "the first request should not have succeeded"

let test_turn_runtime_reuses_single_container () =
  with_turn_runtime_reader @@ fun ~base:_ ~config ~meta ~host_root:_ ~host_config_dir ~factory ->
  let log_path = fake_docker_log_path () in
  let run_once () =
    match
      Keeper_sandbox_read_backend.run_command_with_status
        ~turn_sandbox_factory:factory
        ~config ~meta
        ~command_argv:[ "cat"; "/home/keeper/playground/acme-sandbox/scratch/demo.txt" ]
        ~max_bytes:4096 ~timeout_sec:5.0 ()
    with
    | Error msg -> Alcotest.failf "expected turn runtime command success, got %s" msg
    | Ok (st, out) ->
        Alcotest.(check (pair string int)) "runtime exec exits cleanly"
          ("exit", 0)
          (match st with
           | Unix.WEXITED code -> ("exit", code)
           | Unix.WSIGNALED code -> ("signaled", code)
           | Unix.WSTOPPED code -> ("stopped", code));
        Alcotest.(check string) "runtime exec output preserved" "exec ok\n" out
  in
  run_once ();
  run_once ();
  Keeper_sandbox_factory.cleanup factory;
  let lines =
    read_file log_path
    |> String.split_on_char '\n'
    |> List.filter (fun line -> String.trim line <> "")
  in
  let count prefix =
    List.fold_left
      (fun acc line ->
        if String.starts_with ~prefix line then acc + 1 else acc)
      0 lines
  in
  Alcotest.(check int) "docker run happens once" 1 (count "run -d ");
  Alcotest.(check int) "docker exec happens twice" 2 (count "exec ");
  (* The container is keeper-lifetime: turn cleanup drops the handle without
     a docker rm, so the second command adopts the container the first one
     created and nothing is removed. *)
  Alcotest.(check int) "docker rm never happens" 0 (count "rm -f ");
  let container_config_dir =
    Keeper_sandbox_runtime.container_masc_config_dir
  in
  let run_line =
    lines
    |> List.find_opt (fun line -> String.starts_with ~prefix:"run -d " line)
    |> Option.value ~default:""
  in
  Alcotest.(check bool) "turn run mounts config read-only" true
    (String_util.contains_substring
       run_line
       (host_config_dir ^ ":" ^ container_config_dir ^ ":ro"));
  Alcotest.(check bool) "turn run has a read-only root" true
    (String_util.contains_substring run_line "--read-only");
  Alcotest.(check bool) "turn run mounts /tmp noexec" true
    (String_util.contains_substring run_line "/tmp:rw,nosuid,nodev,noexec,size=")

let with_typed_docker script f =
  with_fake_docker script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "typed-target-preflight" in
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let log_path = fake_docker_log_path () in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir host_root;
  ensure_dir (Filename.concat (Filename.concat base Common.masc_dirname) "config");
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_sandbox_factory.cleanup factory;
      cleanup_dir base)
  @@ fun () ->
  let target ~timeout_sec ~capture =
    let binding =
      match Keeper_sandbox_factory.resolve factory ~cwd:host_root with
      | Runtime binding -> binding
      | No_factory -> Alcotest.fail "expected a guest runtime"
      | Remote_ssh_profile -> Alcotest.fail "expected Docker, not remote SSH"
    in
    match
      Keeper_sandbox_shell_ir_target.guest_target
        ~binding
        ~meta
        ~cwd:host_root
        ~timeout_sec
        ?capture_dir:(if capture then Some (Filename.concat base "capture") else None)
        ~base_path:base
        ()
    with
    | Error error -> Alcotest.fail error.message
    | Ok guest -> guest.target
  in
  f target log_path

let test_typed_guest_target_leaves_image_preflight_to_runtime_creation () =
  with_typed_docker fake_docker_turn_runtime_script @@ fun target log_path ->
  let run_once () =
    match target ~timeout_sec:60.0 ~capture:false with
    | Masc_exec.Sandbox_target.Docker { runner; _ } ->
      let status, _stdout, stderr =
        Masc_exec.Sandbox_target.status_tuple
          (runner
             ~on_stdout_chunk:None
             ~on_stderr_chunk:None
             ~stdin_content:None
             ~argv:[ "true" ]
             ~env:[||]
             ~cwd:None)
      in
      (match status with
       | Unix.WEXITED 0 -> ()
       | _ -> Alcotest.failf "typed target execution failed: %s" stderr)
    | _ -> Alcotest.fail "Docker factory produced a non-Docker target"
  in
  run_once ();
  run_once ();
  let image_inspects =
    read_file log_path
    |> String.split_on_char '\n'
    |> List.filter (String.starts_with ~prefix:"image inspect alpine:test")
    |> List.length
  in
  Alcotest.(check int)
    "only runtime creation inspects the image"
    1
    image_inspects

let test_guest_runner_deadline () =
  with_typed_docker fake_docker_streaming_script @@ fun target _ ->
  let module Target = Masc_exec.Sandbox_target in
  let run ~pipeline ~capture ~timeout_sec command =
    match target ~timeout_sec ~capture with
    | Target.Docker { runner; pipeline_runner = Some pipeline_runner; _ } ->
      if pipeline then
        let stage : Target.pipeline_stage = { argv = [command]; env = [||]; cwd = None } in
        pipeline_runner ~on_stdout_chunk:None ~on_stderr_chunk:None
          ~stdin_content:None ~stages:[stage;stage]
      else
        runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
          ~argv:[command] ~env:[||] ~cwd:None
    | _ -> Alcotest.fail "expected Docker runners"
  in
  List.iter (fun (pipeline, capture) ->
    let invoke = run ~pipeline ~capture in
    (match invoke ~timeout_sec:5.0 "real-124" with
     | Target.Ran {status = Unix.WEXITED 124; _} -> ()
     | _ -> Alcotest.fail "lost a real program exit");
    match invoke ~timeout_sec:0.2 "slow-timeout" with
    | Target.Transport_failed {failure = Runner_deadline _ as failure; output_files; _} ->
      Alcotest.(check bool) "status-only adapter preserves the timeout" true
        (Target.status_of_transport_failure failure = Process_eio.timed_out_status);
      Alcotest.(check bool) "retained requested file receipts" capture
        (Option.is_some output_files)
    | _ -> Alcotest.fail "a stalled runner reported a program exit")
    [false, false; false, true; true, false]

type submission = Buffered | Streamed | Captured | Pipeline

let pipeline_status result =
  Result.map
    (fun (completion, stdout, stderr) ->
       Process_eio.status_of_completion completion, stdout, stderr)
    result

let split_status result =
  Result.map
    (fun (completion, stdout, stderr, (_ : Process_output_capture.files option)) ->
       completion, stdout, stderr)
    result
  |> pipeline_status

type after_effect = Container_absent | Container_stopped | Probe_unavailable

let test_container_recovery ~after ~status submission () =
  with_fake_docker fake_docker_recovery_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir host_root;
  ensure_dir (Filename.concat (Filename.concat base Common.masc_dirname) "config");
  let file = Filename.concat (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH")) in
  write_file (file "state") "running";
  write_file (file "after")
    (match after with
     | Container_absent -> "absent"
     | Container_stopped -> "stopped"
     | Probe_unavailable -> "unknown");
  write_file (file "status") (string_of_int status);
  let module Runtime = Keeper_turn_sandbox_runtime in
  let runtime = Runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let stdout = Buffer.create 16 and stderr = Buffer.create 16 in
  let invoke ?on_stdout_chunk ?on_stderr_chunk command =
    Runtime.run_exec_observed ?on_stdout_chunk ?on_stderr_chunk
      ~timeout_sec:5.0 runtime ~cwd:host_root ~command_argv:[command] |> split_status in
  let dispatched, effects =
    match submission with
    | Buffered -> invoke "commit", "commit\n"
    | Streamed ->
      invoke ~on_stdout_chunk:(Buffer.add_string stdout)
        ~on_stderr_chunk:(Buffer.add_string stderr) "commit", "commit\n"
    | Captured ->
      let capture_dir = Filename.concat base "capture" in
      let result = Runtime.run_exec_observed ~timeout_sec:5.0 ~capture_dir
          runtime ~cwd:host_root ~command_argv:["commit"] in
      let read = function
        | Process_output_capture.Complete_file {path;_} -> read_file path
        | Redirected_file _ | Incomplete_file _ | Capture_failed _ -> Alcotest.fail "capture incomplete" in
      let observed = Result.map (fun (completion, out, err, files) ->
        let files : Process_output_capture.files = Option.get files in
        Alcotest.(check string) "original file stdout" "delivered\n" (read files.stdout);
        Alcotest.(check string) "original file stderr" "diagnostic\n" (read files.stderr);
        Process_eio.status_of_completion completion, out, err) result in
      observed, "commit\n"
    | Pipeline ->
      let stage command : Runtime.exec_pipeline_stage = {command_argv=[command];cwd=None} in
      (Runtime.run_exec_pipeline_observed ~stdin_content:"a\000b"
        ~on_stdout_chunk:(Buffer.add_string stdout) ~on_stderr_chunk:(Buffer.add_string stderr)
        ~timeout_sec:5.0 runtime ~cwd:host_root ~stages:[stage "stage";stage "pipeline"]
       |> pipeline_status),
      "stage\npipeline\n" in
  let events () = read_file (file "events") in
  Alcotest.(check string) "each submitted stage runs once" effects (events ());
  (match submission with
   | Pipeline ->
     Alcotest.(check string) "stage two consumes stage one, including caller input"
       "prefixa\000b" (read_file (file "received"))
   | Buffered | Streamed | Captured -> ());
  (match dispatched with
   | Ok (Unix.WEXITED code, out, err) ->
     Alcotest.(check int) "original status" status code;
     Alcotest.(check string) "original stdout" "delivered\n" out;
     Alcotest.(check string) "original stderr" "diagnostic\n" err
   | Ok _ -> Alcotest.fail "expected an exit status"
   | Error detail -> Alcotest.failf "lost the submitted outcome: %s" detail);
  (match submission with
   | Buffered | Captured -> ()
   | Streamed | Pipeline ->
     Alcotest.(check string) "one stdout delivery" "delivered\n" (Buffer.contents stdout);
     Alcotest.(check string) "one stderr delivery" "diagnostic\n" (Buffer.contents stderr));
  let next = invoke "next" in
  match after, next with
  | Probe_unavailable, Error _ ->
    Alcotest.(check string) "unavailable state blocks the next call" effects (events ())
  | (Container_absent | Container_stopped), Ok (Unix.WEXITED 0, "ready\n", _) ->
    let recovered = if after = Container_stopped then "start" else "run" in
    Alcotest.(check string) "recover before the next command"
      (effects ^ recovered ^ "\nnext\n") (events ())
  | _, Error detail -> Alcotest.failf "recovery failed: %s" detail
  | _, Ok _ -> Alcotest.fail "next call ran against an unconfirmed container"

let test_streaming_exec_preserves_split_stderr () =
  with_fake_docker fake_docker_turn_runtime_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  match
    Keeper_turn_sandbox_runtime.run_exec_observed
      ~on_stdout_chunk:(fun chunk -> stdout_chunks := chunk :: !stdout_chunks)
      ~on_stderr_chunk:(fun chunk -> stderr_chunks := chunk :: !stderr_chunks)
      ~timeout_sec:5.0
      runtime
      ~cwd:host_root
      ~command_argv:[ "stderr-only" ]
  |> split_status
  with
  | Error msg -> Alcotest.failf "expected split exec result, got %s" msg
  | Ok (Unix.WEXITED 7, stdout, stderr) ->
      Alcotest.(check string) "split stdout stays empty" "" stdout;
      Alcotest.(check string) "split stderr is preserved" "only stderr\n" stderr;
      Alcotest.(check string)
        "stdout callback stays empty"
        ""
        (String.concat "" (List.rev !stdout_chunks));
      Alcotest.(check string)
        "stderr callback receives stderr"
        "only stderr\n"
      (String.concat "" (List.rev !stderr_chunks))
  | Ok _ -> Alcotest.fail "expected stderr-only exec exit 7"

let test_streaming_exec_forwards_timeout_to_split_exec () =
  with_fake_docker fake_docker_streaming_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  (match
     Keeper_turn_sandbox_runtime.run_exec_observed
       ~timeout_sec:0.2
       runtime
       ~cwd:host_root
       ~command_argv:[ "slow-timeout" ]
   |> split_status
   with
   | Error msg -> Alcotest.failf "expected split timeout result, got %s" msg
   | Ok (Unix.WEXITED 124, stdout, stderr) ->
       Alcotest.(check string) "timeout stdout" "" stdout;
       Alcotest.(check bool)
         "timeout reports the caller budget"
         true
         (String_util.contains_substring stderr "timeout after 0.20s")
   | Ok _ -> Alcotest.fail "expected split exec timeout exit 124");
  (* Process cancellation includes termination grace independently of the
     command budget reported above. *)
  ()

let test_streaming_pipeline_forwards_timeout_to_split_exec () =
  with_fake_docker fake_docker_streaming_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let stdout_chunks = ref [] in
  (match
     Keeper_turn_sandbox_runtime.run_exec_pipeline_observed
       ~on_stdout_chunk:(fun chunk -> stdout_chunks := chunk :: !stdout_chunks)
       ~timeout_sec:0.2
       runtime
       ~cwd:host_root
       ~stages:
         [ { Keeper_turn_sandbox_runtime.command_argv = [ "slow-timeout" ]
           ; cwd = None
           }
         ; { command_argv = [ "slow-timeout" ]; cwd = None }
         ]
   |> pipeline_status
   with
   | Error msg -> Alcotest.failf "expected pipeline timeout result, got %s" msg
   | Ok (Unix.WEXITED 124, stdout, stderr) ->
       Alcotest.(check string) "pipeline timeout stdout" "" stdout;
       Alcotest.(check bool)
         "pipeline timeout reports the caller budget"
         true
         (String_util.contains_substring stderr "timeout after 0.20s")
   | Ok _ -> Alcotest.fail "expected pipeline timeout exit 124");
  Alcotest.(check string)
    "pipeline timeout callback stdout"
    ""
    (String.concat "" (List.rev !stdout_chunks));
  ()

let test_streaming_exec_surfaces_process_failure_once () =
  with_fake_docker fake_docker_streaming_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let count_path =
    Filename.concat
      (Filename.dirname (Sys.getenv "MASC_TEST_FAKE_DOCKER_PATH"))
      "literal-failure.count"
  in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let stdout_chunks = ref [] in
  let stderr_chunks = ref [] in
  (match
     Keeper_turn_sandbox_runtime.run_exec_observed
       ~on_stdout_chunk:(fun chunk -> stdout_chunks := chunk :: !stdout_chunks)
       ~on_stderr_chunk:(fun chunk -> stderr_chunks := chunk :: !stderr_chunks)
       ~timeout_sec:5.0
       runtime
       ~cwd:host_root
       ~command_argv:[ "literal-failure" ]
   |> split_status
   with
   | Error msg -> Alcotest.failf "expected exact process result, got %s" msg
   | Ok (Unix.WEXITED 127, stdout, stderr) ->
       Alcotest.(check string) "exact stdout" "literal failure stdout\n" stdout;
       Alcotest.(check string) "exact stderr" "opaque process stderr\n" stderr
   | Ok _ -> Alcotest.fail "expected literal failure exit 127");
  let streamed_stdout = String.concat "" (List.rev !stdout_chunks) in
  let streamed_stderr = String.concat "" (List.rev !stderr_chunks) in
  Alcotest.(check string)
    "callback receives exact stdout"
    "literal failure stdout\n"
    streamed_stdout;
  Alcotest.(check string)
    "callback receives exact stderr"
    "opaque process stderr\n"
    streamed_stderr;
  let literal_failure_invocations = read_file count_path |> int_of_string in
  Alcotest.(check int) "subprocess invoked once" 1 literal_failure_invocations

let test_streaming_exec_keeps_successful_progress_live () =
  with_fake_docker fake_docker_streaming_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let start = Unix.gettimeofday () in
  let first_stdout_at = ref None in
  let stdout_chunks = ref [] in
  (match
     Keeper_turn_sandbox_runtime.run_exec_observed
       ~on_stdout_chunk:(fun chunk ->
         if Option.is_none !first_stdout_at
         then first_stdout_at := Some (Unix.gettimeofday () -. start);
         stdout_chunks := chunk :: !stdout_chunks)
       ~timeout_sec:5.0
       runtime
       ~cwd:host_root
       ~command_argv:[ "progress" ]
   |> split_status
   with
   | Error msg -> Alcotest.failf "expected progress exec success, got %s" msg
   | Ok (Unix.WEXITED 0, stdout, stderr) ->
       Alcotest.(check string)
         "progress stdout"
         "progress-1\nprogress-2\ndone\n"
         stdout;
       Alcotest.(check string) "progress stderr" "" stderr
   | Ok _ -> Alcotest.fail "expected progress exec exit 0");
  let elapsed = Unix.gettimeofday () -. start in
  let first_stdout_at =
    match !first_stdout_at with
    | Some at -> at
    | None -> Alcotest.fail "expected progress stdout callback"
  in
  Alcotest.(check string)
    "progress callback stdout"
    "progress-1\nprogress-2\ndone\n"
    (String.concat "" (List.rev !stdout_chunks));
  Alcotest.(check bool)
    "progress callback arrives before command completion"
    true
    (first_stdout_at < elapsed -. 0.5)

let test_streaming_exec_keeps_sparse_progress_live () =
  with_fake_docker fake_docker_streaming_script @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE" "" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS" "false" @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_REQUIRE_USERNS" "false" @@ fun () ->
  let base, config, meta = setup_config "acme-sandbox" in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  let host_config_dir =
    Filename.concat (Filename.concat base Common.masc_dirname) "config"
  in
  ensure_dir host_root;
  ensure_dir host_config_dir;
  let runtime = Keeper_turn_sandbox_runtime.create ~config ~meta ~image:(Ok "alpine:test") () in
  Fun.protect ~finally:(fun () ->
    Keeper_turn_sandbox_runtime.cleanup runtime;
    cleanup_dir base) @@ fun () ->
  let start = Unix.gettimeofday () in
  let first_stdout_at = Atomic.make None in
  let callback_on_turn_switch = ref [] in
  let stdout_chunks = ref [] in
  let stdout_mu = Stdlib.Mutex.create () in
  Eio.Switch.run (fun turn_sw ->
    Eio_context.with_turn_switch turn_sw (fun () ->
      match
        Keeper_turn_sandbox_runtime.run_exec_observed
          ~on_stdout_chunk:(fun chunk ->
            if Option.is_none (Atomic.get first_stdout_at)
            then Atomic.set first_stdout_at (Some (Unix.gettimeofday () -. start));
            let saw_turn_switch =
              match Eio_context.get_switch_opt () with
              | Some sw -> sw == turn_sw
              | None -> false
            in
            Stdlib.Mutex.protect stdout_mu (fun () ->
              callback_on_turn_switch := saw_turn_switch :: !callback_on_turn_switch;
              stdout_chunks := chunk :: !stdout_chunks))
          ~timeout_sec:5.0
          runtime
          ~cwd:host_root
          ~command_argv:[ "sparse-progress" ]
      |> split_status
      with
      | Error msg ->
        Alcotest.failf "expected sparse progress exec success, got %s" msg
      | Ok (Unix.WEXITED 0, stdout, stderr) ->
        Alcotest.(check string) "sparse progress stdout" "ready\ndone\n" stdout;
        Alcotest.(check string) "sparse progress stderr" "" stderr
      | Ok _ -> Alcotest.fail "expected sparse progress exec exit 0"));
  let elapsed = Unix.gettimeofday () -. start in
  let first_stdout_at =
    match Atomic.get first_stdout_at with
    | Some at -> at
    | None -> Alcotest.fail "expected sparse progress stdout callback"
  in
  let streamed_stdout =
    Stdlib.Mutex.protect stdout_mu (fun () ->
      String.concat "" (List.rev !stdout_chunks))
  in
  let callback_on_turn_switch =
    Stdlib.Mutex.protect stdout_mu (fun () -> List.rev !callback_on_turn_switch)
  in
  Alcotest.(check string)
    "sparse progress callback stdout"
    "ready\ndone\n"
    streamed_stdout;
  Alcotest.(check bool)
    "sparse progress callback keeps turn switch"
    true
    (List.for_all Fun.id callback_on_turn_switch);
  Alcotest.(check bool)
    "single sparse progress callback arrives before command completion"
    true
    (first_stdout_at < elapsed -. 0.2)

(* Differential test ("차등탐지기") for the run_outcome silent-failure fix.
   A transport failure and grep's real "no match" were both Unix.WEXITED 1,
   so a down guest/SSH lane read as an empty search result on the Grep lane
   (both exits select stdout). run_outcome makes the two distinguishable, and
   classify_read_outcome must turn a transport failure into an Error even
   there. *)
let test_transport_failure_is_error_not_empty () =
  let outcome =
    Masc_exec.Sandbox_target.Transport_failed
      { failure = Masc_exec.Sandbox_target.Lane_unavailable; output_files = None; reason = "remote_ssh_version_error: trailer carries v=2"
      ; stdout = ""
      ; stderr = "remote_ssh_version_error"
      }
  in
  match
    Keeper_sandbox_read_backend.classify_read_outcome ~lane:"microvm_remote"
      ~endpoint_name:"guest" ~exits:[ 0, Stdout; 1, Stdout ] ~max_bytes:4096 outcome
  with
  | Ok _ ->
    Alcotest.fail
      "REGRESSION: a down lane read as a successful (empty) result -- the \
       silent-failure bug the run_outcome type exists to prevent"
  | Error _ -> ()

let test_real_no_match_is_ok () =
  let outcome =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 1; stdout = ""; stderr = "" }
  in
  match
    Keeper_sandbox_read_backend.classify_read_outcome ~lane:"microvm_remote"
      ~endpoint_name:"guest" ~exits:[ 0, Stdout; 1, Stdout ] ~max_bytes:4096 outcome
  with
  | Ok (_, output) -> Alcotest.(check string) "grep no-match empty output" "" output
  | Error message ->
    Alcotest.failf "grep real no-match (exit 1) should be Ok, got: %s" message

let test_read_lane_still_rejects_exit_1 () =
  (* Read accepts only exit zero: a real exit 1 stays an error. The fix
     must not weaken that. *)
  let outcome =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 1; stdout = ""; stderr = "boom" }
  in
  match
    Keeper_sandbox_read_backend.classify_read_outcome ~lane:"microvm_remote"
      ~endpoint_name:"guest" ~exits:[ 0, Stdout ] ~max_bytes:4096 outcome
  with
  | Ok _ -> Alcotest.fail "exit 1 must not be ok when only zero is admitted"
  | Error _ -> ()

(* The Grep lane accepts rg's exit 2. rg prints the reason on stderr, and an
   accepted exit used to return stdout alone: a search of a missing path came
   back as exit 2 with an empty output. *)
let rg_error_line = "rg: work/missing.ml: No such file or directory (os error 2)\n"

let test_accepted_nonzero_exit_keeps_stderr () =
  let outcome =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 2; stdout = ""; stderr = rg_error_line }
  in
  match
    Keeper_sandbox_read_backend.classify_read_outcome ~lane:"remote_ssh"
      ~endpoint_name:"guest" ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ] ~max_bytes:4096 outcome
  with
  | Ok (Unix.WEXITED 2, output) ->
    Alcotest.(check bool) "the error text reaches the caller" true
      (String_util.contains_substring output "No such file or directory")
  | Ok _ -> Alcotest.fail "the exit status changed"
  | Error message -> Alcotest.failf "exit 2 is accepted here, got: %s" message

let test_accepted_nonzero_exit_cut_keeps_the_error () =
  let stdout = String.make 200 'm' in
  let outcome =
    Masc_exec.Sandbox_target.Ran
      { output_files = None; status = Unix.WEXITED 2; stdout; stderr = rg_error_line }
  in
  match
    Keeper_sandbox_read_backend.classify_read_outcome ~lane:"remote_ssh"
      ~endpoint_name:"guest" ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ] ~max_bytes:64 outcome
  with
  | Ok (_, output) ->
    Alcotest.(check int) "the cut still applies" 64 (String.length output);
    Alcotest.(check bool) "the error text survives the cut" true
      (String_util.contains_substring output "No such file or directory")
  | Error message -> Alcotest.failf "exit 2 is accepted here, got: %s" message

(* Exit 0 is a match and exit 1 is no match: stdout is the result, and a
   warning on stderr must not become a match line. *)
let test_exit_zero_and_one_return_stdout_alone () =
  List.iter
    (fun code ->
       let outcome =
         Masc_exec.Sandbox_target.Ran
           { output_files = None
           ; status = Unix.WEXITED code
           ; stdout = "a.ml:1:match\n"
           ; stderr = "ssh: a warning\n"
           }
       in
       match
         Keeper_sandbox_read_backend.classify_read_outcome ~lane:"remote_ssh"
           ~endpoint_name:"guest" ~exits:[ 0, Stdout; 1, Stdout; 2, Diagnostic ] ~max_bytes:4096 outcome
       with
       | Ok (_, output) ->
         Alcotest.(check string) (Printf.sprintf "exit %d: stdout only" code) "a.ml:1:match\n" output
       | Error message -> Alcotest.failf "exit %d should be Ok, got: %s" code message)
    [ 0; 1 ]

let test_complete_binary_failure_has_safe_diagnostic () =
  let script = "#!/bin/sh\ncase \"$1\" in info|image) printf '[]\\n'; exit 0;; run) printf '\\377PNG'; exit 1;; *) exit 2;; esac\n" in
  with_fake_docker ~guest:true script (fun () ->
    let base_path = temp_dir () in
    Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
      let config = Workspace.default_config base_path in
      Masc_test_deps.write_sandbox_image_catalog ~base_path [ ("base", "alpine:test") ];
      let meta = { (make_meta ~name:"binary-error" ~sandbox:Keeper_types_profile_sandbox.Docker)
        with sandbox_image = Some "base" } in
      let path = Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "partial.png" in
      match Keeper_sandbox_read_backend.read_complete_file ~config ~meta ~host_path:path ~timeout_sec:5. () with
      | Ok _ -> Alcotest.fail "failed binary process was accepted"
      | Error detail ->
        Alcotest.(check bool) "diagnostic contains no binary byte" false (String.contains detail '\255');
        Alcotest.(check bool) "metadata records complete failed output size" true
          (String_util.contains_substring detail "binary_bytes=4");
        Alcotest.(check bool) "exit preserved" true (String_util.contains_substring detail "exit=1")))

let test_raw_prefix_bounds_command_and_preserves_binary () =
  let script = {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n'; exit 0;;
  run)
    while [ "$#" -gt 0 ] && [ "$1" != -c ]; do shift; done
    [ "$#" -eq 6 ] || exit 2
    case "$2" in *'head -c '*) ;; *) exit 2;; esac
    [ "$6" = 4 ] || exit 2
    printf '\377PNG'
    exit 0;;
  *) exit 2;;
esac
|} in
  with_fake_docker ~guest:true script (fun () ->
    let base_path = temp_dir () in
    Fun.protect ~finally:(fun () -> cleanup_dir base_path) (fun () ->
      let config = Workspace.default_config base_path in
      Masc_test_deps.write_sandbox_image_catalog ~base_path [ ("base", "alpine:test") ];
      let meta = { (make_meta ~name:"raw-prefix" ~sandbox:Keeper_types_profile_sandbox.Docker)
        with sandbox_image = Some "base" } in
      let path = Filename.concat (Keeper_sandbox.host_root_abs_of_meta ~config meta) "capture" in
      match Keeper_sandbox_read_backend.read_raw_prefix ~config ~meta ~host_path:path
          ~max_bytes:4 ~timeout_sec:5. () with
      | Ok bytes -> Alcotest.(check string) "binary prefix unchanged" "\255PNG" bytes
      | Error detail ->
        Alcotest.fail (Keeper_sandbox_read_backend.read_error_to_string detail)))

(* The confined read command runs as-is inside the backend. Running the same
   argv here checks the shell text itself: the line a window starts at, the
   byte bound, that a missing file or a directory exits non-zero even though
   the pipeline's own status is [head]'s, and that the opened file is held to
   its root. The check asks [/proc/self/fd/0] which file was opened, as every
   backend (a Linux guest) can; a host without [/proc] skips. *)
let require_proc_fd () =
  if not (Sys.file_exists "/proc/self/fd") then Alcotest.skip ()

let run_confined_read ~root ~path read =
  require_proc_fd ();
  let argv =
    Keeper_sandbox_read_backend.confined_read_argv
      ~confined:{ Keeper_sandbox_read_backend.root; path } read
  in
  let ic = Unix.open_process_args_in (List.hd argv) (Array.of_list argv) in
  let out = In_channel.input_all ic in
  (Unix.close_process_in ic, out)

(* A root must resolve to its own spelling, so a temporary directory reached
   through a symlink is given resolved. *)
let run_read_window ~start_line ~max_bytes path =
  run_confined_read ~root:(Unix.realpath (Filename.dirname path)) ~path
    (Keeper_sandbox_read_backend.Line_window { start_line; max_bytes })

let refusal_exit refusal =
  Unix.WEXITED (Keeper_sandbox_read_backend.confined_open_exit refusal)

(* #35934: a sandbox root, a file inside it, and a file outside it. *)
let with_symlink_sandbox f =
  let sandbox = Unix.realpath (temp_dir ()) in
  let outside = Unix.realpath (temp_dir ()) in
  Fun.protect
    ~finally:(fun () -> cleanup_dir sandbox; cleanup_dir outside)
    (fun () ->
      write_file (Filename.concat sandbox "inside.txt") "inside-plain";
      write_file (Filename.concat outside "secret.txt") "outside-secret";
      f ~sandbox ~outside)

let read_in_sandbox ~sandbox name =
  run_confined_read ~root:sandbox ~path:(Filename.concat sandbox name)
    (Keeper_sandbox_read_backend.Line_window { start_line = 1; max_bytes = 4096 })

let test_symlink_to_outside_is_refused () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    Unix.symlink (Filename.concat outside "secret.txt") (Filename.concat sandbox "link-out");
    let status, out = read_in_sandbox ~sandbox "link-out" in
    Alcotest.(check bool) "the outside-root exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Outside_root);
    Alcotest.(check string) "no outside byte" "" out)

let test_symlink_inside_is_read () =
  with_symlink_sandbox (fun ~sandbox ~outside:_ ->
    Unix.symlink "inside.txt" (Filename.concat sandbox "link-in");
    match read_in_sandbox ~sandbox "link-in" with
    | Unix.WEXITED 0, out -> Alcotest.(check string) "the inside file" "inside-plain" out
    | _, out -> Alcotest.fail ("inside link read failed: " ^ out))

let test_dangling_symlink_is_missing () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    Unix.symlink (Filename.concat outside "absent.txt") (Filename.concat sandbox "link-dangling");
    let status, out = read_in_sandbox ~sandbox "link-dangling" in
    Alcotest.(check bool) "the missing exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Path_missing);
    Alcotest.(check string) "no bytes" "" out)

let test_symlinked_directory_component () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    Unix.symlink outside (Filename.concat sandbox "dir-out");
    let status, out = read_in_sandbox ~sandbox "dir-out/secret.txt" in
    Alcotest.(check bool) "a directory link out of the root is refused" true
      (status = refusal_exit Keeper_sandbox_read_backend.Outside_root);
    Alcotest.(check string) "no outside byte" "" out;
    Unix.mkdir (Filename.concat sandbox "real") 0o755;
    write_file (Filename.concat sandbox "real/nested.txt") "nested";
    Unix.symlink "real" (Filename.concat sandbox "dir-in");
    match read_in_sandbox ~sandbox "dir-in/nested.txt" with
    | Unix.WEXITED 0, out -> Alcotest.(check string) "a directory link inside is read" "nested" out
    | _, out -> Alcotest.fail ("inside directory link read failed: " ^ out))

(* The root is compared with its configured spelling, never one resolved at
   read time (#35934). A keeper that can write the root's parent may swap
   the root for a symlink; the read is then refused, whatever the open
   reached. *)
let test_root_swapped_for_a_link_to_slash_is_refused () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    let root = Filename.concat sandbox "ws" in
    Unix.symlink "/" root;
    (* [<root>/<outside>/secret.txt] is the outside file once [root] is [/]. *)
    let path = root ^ Filename.concat outside "secret.txt" in
    let status, out = run_confined_read ~root ~path Keeper_sandbox_read_backend.Whole_file in
    Alcotest.(check bool) "the root-moved exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Root_moved);
    Alcotest.(check string) "no outside byte" "" out)

let test_root_swapped_for_a_link_elsewhere_is_refused () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    let root = Filename.concat sandbox "ws" in
    Unix.symlink outside root;
    let status, out =
      run_confined_read ~root ~path:(Filename.concat root "secret.txt")
        Keeper_sandbox_read_backend.Whole_file
    in
    Alcotest.(check bool) "the root-moved exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Root_moved);
    Alcotest.(check string) "no outside byte" "" out)

(* A root configured through a symlink is refused the same way: no lane
   resolves its root once when it is bound, so the configured spelling has
   to be the resolved directory. *)
let test_root_spelled_through_a_symlink_is_refused () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    let alias = Filename.concat outside "sandbox-alias" in
    Unix.symlink sandbox alias;
    let status, out =
      run_confined_read ~root:alias ~path:(Filename.concat alias "inside.txt")
        Keeper_sandbox_read_backend.Whole_file
    in
    Alcotest.(check bool) "the root-moved exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Root_moved);
    Alcotest.(check string) "no byte" "" out)

(* dash exits 2 when a plain [exec <] fails; the open must end with the
   open-failed exit instead. Root reads everything, so only a non-root run
   can make the open fail. *)
let test_open_failure_is_open_failed () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_symlink_sandbox (fun ~sandbox ~outside:_ ->
    let path = Filename.concat sandbox "inside.txt" in
    Unix.chmod path 0o000;
    let status, out =
      Fun.protect ~finally:(fun () -> Unix.chmod path 0o600) (fun () ->
        run_confined_read ~root:sandbox ~path Keeper_sandbox_read_backend.Whole_file)
    in
    Alcotest.(check bool) "the open-failed exit" true
      (status = refusal_exit Keeper_sandbox_read_backend.Open_failed);
    Alcotest.(check string) "no byte" "" out)

(* A FIFO is refused before anything opens it, so the read does not wait for
   a writer. *)
let test_fifo_is_refused_without_blocking () =
  with_symlink_sandbox (fun ~sandbox ~outside:_ ->
    let fifo = Filename.concat sandbox "pipe" in
    Unix.mkfifo fifo 0o600;
    let link = Filename.concat sandbox "link-pipe" in
    Unix.symlink "pipe" link;
    List.iter
      (fun path ->
        let status, out =
          run_confined_read ~root:sandbox ~path Keeper_sandbox_read_backend.Whole_file
        in
        Alcotest.(check bool) "the not-a-regular-file exit" true
          (status = refusal_exit Keeper_sandbox_read_backend.Not_a_regular_file);
        Alcotest.(check string) "no byte" "" out)
      [ fifo; link ])

let upload_limit_probe () =
  Sys.set_signal Sys.sigxfsz Sys.Signal_default;
  let module Lease = Browser_lane.Upload_lease in
  let files = ["item", fun () -> Ok (String.make 1025 'x')] in
  match Lease.with_staged_files ~files (fun _ -> ()) with
  | Error (Lease.Snapshot_failed _) -> exit 0
  | Error (Lease.Read_failed _) | Ok () -> exit 3

let test_upload_limits_before_handoff () =
  let module Lease = Browser_lane.Upload_lease in
  let files = ["big", fun () -> Ok (String.make (Lease.max_file_bytes + 1) 'x')] in
  (match Lease.with_staged_files ~files (fun _ -> Alcotest.fail "oversize handoff") with
   | Error (Lease.Snapshot_failed _) -> ()
   | Error (Lease.Read_failed _) | Ok _ -> Alcotest.fail "stager must check the per-file limit");
  let argv = [| "bash"; "-c"; {|set +o posix && builtin ulimit -S -f 1 && exec "$1" --upload-limit-probe|}
              ; "probe"; Unix.realpath Sys.executable_name |] in
  let pid = Unix.create_process "/bin/bash" argv Unix.stdin Unix.stdout Unix.stderr in
  let rec reap () =
    match Unix.waitpid [] pid with
    | _, status -> status
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
  in
  let status = reap () in
  Alcotest.(check bool) ("file limit: " ^ Process_exit_text.label status)
    true (status = Unix.WEXITED 0)

let test_upload_reads_one_binary_snapshot () =
  let module Upload = Masc.Keeper_browser_upload in
  let base, config, meta = setup_config "acme-sandbox" in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  Masc_test_deps.write_sandbox_image_catalog ~base_path:base [ ("base", "alpine:test") ];
  let meta = { meta with sandbox_image = Some "base" } in
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  ensure_dir host_root;
  write_file (Filename.concat host_root "snapshot.bin") "not the sandbox response";
  let source = Filename.concat base "response" in
  let calls = Filename.concat base "calls" in
  let script = Printf.sprintf {|#!/bin/sh
case "$1" in
  info|image) printf '[]\n';;
  run) printf x >> %s; cat %s;;
  *) exit 2;;
esac
|} (Filename.quote calls) (Filename.quote source) in
  with_fake_docker ~guest:true script @@ fun () ->
  let stage callback =
    Upload.with_staged_paths ~config ~meta ~paths:[ "snapshot.bin" ] callback
  in
  let bytes = String.init (Common.max_process_capture_head_bytes
      + Common.max_process_capture_tail_bytes + 1) (fun i -> Char.chr (i land 255)) in
  write_file source bytes;
  (match stage (function
     | [ path ] ->
       Alcotest.(check string) "basename" "snapshot.bin" (Filename.basename path);
       Alcotest.(check bool) "every sandbox byte" true (String.equal bytes (read_file path));
       path
     | _ -> Alcotest.fail "expected one upload") with
   | Ok path -> Alcotest.(check bool) "snapshot released" false (Sys.file_exists path)
   | Error (Upload.Path_refused refusal) -> Alcotest.fail refusal.message
   | Error (Upload.Staging_failed detail | Upload.File_too_large detail) -> Alcotest.fail detail);
  Alcotest.(check int) "one backend read" 1 (String.length (read_file calls));
  Unix.truncate source (Upload.max_file_bytes + 1);
  (match stage (fun _ -> Alcotest.fail "oversized upload reached browser") with
   | Error (Upload.File_too_large _) -> ()
   | Error _ | Ok _ -> Alcotest.fail "missing upload size refusal")

(* Every reader shares the open: the byte prefix and the whole-file read
   refuse the same link. *)
let test_every_reader_refuses_the_outside_link () =
  with_symlink_sandbox (fun ~sandbox ~outside ->
    let link = Filename.concat sandbox "link-out" in
    Unix.symlink (Filename.concat outside "secret.txt") link;
    List.iter
      (fun read ->
        let status, out = run_confined_read ~root:sandbox ~path:link read in
        Alcotest.(check bool) "the outside-root exit" true
          (status = refusal_exit Keeper_sandbox_read_backend.Outside_root);
        Alcotest.(check string) "no outside byte" "" out)
      [ Keeper_sandbox_read_backend.Byte_prefix { max_bytes = 4096 }
      ; Keeper_sandbox_read_backend.Whole_file
      ])

let with_numbered_lines count f =
  let path = Filename.temp_file "read-window-" ".txt" in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
    Out_channel.with_open_bin path (fun oc ->
      for i = 1 to count do Printf.fprintf oc "line-%d\n" i done);
    f path)

let test_read_window_reaches_lines_past_the_prefix () =
  (* 30,000 lines is about 300 KB, past the 200,000-byte prefix Read used to
     be limited to. *)
  with_numbered_lines 30_000 (fun path ->
    Alcotest.(check bool) "the file is larger than the old prefix" true
      ((Unix.stat path).Unix.st_size > 200_000);
    match run_read_window ~start_line:25_000 ~max_bytes:22 path with
    | Unix.WEXITED 0, out ->
      Alcotest.(check string) "starts at the requested line, bounded by bytes"
        "line-25000\nline-25001\n" out
    | _, out -> Alcotest.fail ("window read failed: " ^ out))

let test_read_window_line_one_is_a_byte_prefix () =
  with_numbered_lines 3 (fun path ->
    match run_read_window ~start_line:1 ~max_bytes:9 path with
    | Unix.WEXITED 0, out -> Alcotest.(check string) "prefix" "line-1\nli" out
    | _, out -> Alcotest.fail ("prefix read failed: " ^ out))

(* The script names why it read nothing with its own exit code, which is how
   an endpoint's missing file reaches the caller as path_not_found instead of
   a runtime failure. Both line 1 and a later line take the same checks. *)
let test_read_window_missing_file_fails () =
  (* A fresh name, removed, so the path is known to be absent. *)
  let path = Filename.temp_file "read-window-missing-" ".txt" in
  Sys.remove path;
  List.iter
    (fun start_line ->
      match run_read_window ~start_line ~max_bytes:64 path with
      | Unix.WEXITED code, out ->
        Alcotest.(check int) "the missing-file exit"
          (Keeper_sandbox_read_backend.confined_open_exit Keeper_sandbox_read_backend.Path_missing)
          code;
        Alcotest.(check string) "no bytes" "" out
      | (Unix.WSIGNALED _ | Unix.WSTOPPED _), _ -> Alcotest.fail "read window was signalled")
    [ 1; 10 ]

let test_read_window_directory_fails () =
  List.iter
    (fun start_line ->
      let dir = Unix.realpath (Filename.get_temp_dir_name ()) in
      match
        run_confined_read ~root:dir ~path:dir
          (Keeper_sandbox_read_backend.Line_window { start_line; max_bytes = 64 })
      with
      | Unix.WEXITED code, out ->
        Alcotest.(check int) "the not-a-file exit"
          (Keeper_sandbox_read_backend.confined_open_exit
             Keeper_sandbox_read_backend.Not_a_regular_file)
          code;
        Alcotest.(check string) "no bytes" "" out
      | (Unix.WSIGNALED _ | Unix.WSTOPPED _), _ -> Alcotest.fail "read window was signalled")
    [ 1; 10 ]

(* The existence probe runs as-is inside the backend. Running the same argv here
   checks the shell text itself: a file and a directory are both something, a
   missing name is nothing, and shell syntax in a name is looked up, not run. *)
let path_probe_exit path =
  let argv = Masc.Keeper_workspace_read_ops.path_probe_argv path in
  let ic = Unix.open_process_args_in (List.hd argv) (Array.of_list argv) in
  let (_ : string) = In_channel.input_all ic in
  match Unix.close_process_in ic with
  | Unix.WEXITED code -> code
  | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> Alcotest.fail "the path probe was signalled"

let test_path_probe_finds_only_what_exists () =
  let dir = Filename.temp_file "path-probe-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  Fun.protect ~finally:(fun () -> cleanup_fixture_dir dir) @@ fun () ->
  let file = Filename.concat dir "present.txt" in
  Out_channel.with_open_bin file (fun oc -> output_string oc "x");
  let missing = Masc.Keeper_workspace_read_ops.path_missing_exit in
  Alcotest.(check int) "a file is there" 0 (path_probe_exit file);
  Alcotest.(check int) "a directory is there" 0 (path_probe_exit dir);
  Alcotest.(check int) "an absent name is nothing" missing
    (path_probe_exit (Filename.concat dir "absent.txt"));
  let canary = Filename.concat dir "ran" in
  let hostile =
    Printf.sprintf "%s/$(touch %s); \"x' `touch %s`" dir canary canary
  in
  Alcotest.(check int) "shell syntax in a name is only a name" missing
    (path_probe_exit hostile);
  Alcotest.(check bool) "nothing in the name was run" false (Sys.file_exists canary);
  Alcotest.(check int) "a name that looks like an option is only a name" missing
    (path_probe_exit "-f")

let run_tests ~clock ~domain_mgr ~fs ~net ~restore () =
  Alcotest.run "Keeper_sandbox_read_backend"
    [
      ( "path_probe_argv",
        [
          Alcotest.test_case "finds only what exists" `Quick
            test_path_probe_finds_only_what_exists;
        ] );
      ( "confined_read_argv",
        [
          Alcotest.test_case "a symlink to a file outside the root is refused" `Quick
            test_symlink_to_outside_is_refused;
          Alcotest.test_case "a symlink to a file inside the root is read" `Quick
            test_symlink_inside_is_read;
          Alcotest.test_case "a dangling symlink is a missing path" `Quick
            test_dangling_symlink_is_missing;
          Alcotest.test_case "a symlinked directory is held to the root" `Quick
            test_symlinked_directory_component;
          Alcotest.test_case "a root swapped for a link to / is refused" `Quick
            test_root_swapped_for_a_link_to_slash_is_refused;
          Alcotest.test_case "a root swapped for a link elsewhere is refused" `Quick
            test_root_swapped_for_a_link_elsewhere_is_refused;
          Alcotest.test_case "a root spelled through a symlink is refused" `Quick
            test_root_spelled_through_a_symlink_is_refused;
          Alcotest.test_case "an open that fails is open_failed" `Quick
            test_open_failure_is_open_failed;
          Alcotest.test_case "a FIFO is refused without blocking" `Quick
            test_fifo_is_refused_without_blocking;
          Alcotest.test_case "every reader refuses the outside link" `Quick
            test_every_reader_refuses_the_outside_link;
          Alcotest.test_case "reaches lines past the old 200,000-byte prefix" `Quick
            test_read_window_reaches_lines_past_the_prefix;
          Alcotest.test_case "line 1 stays a byte prefix" `Quick
            test_read_window_line_one_is_a_byte_prefix;
          Alcotest.test_case "missing file exits with its own code" `Quick
            test_read_window_missing_file_fails;
          Alcotest.test_case "directory exits with its own code" `Quick
            test_read_window_directory_fails;
        ] );
      ( "browser staging", [Alcotest.test_case "one confined read stages exact binary bytes" `Quick
          test_upload_reads_one_binary_snapshot;
        Alcotest.test_case "the stager refuses inherited and per-file limits" `Quick
          test_upload_limits_before_handoff] );
      ( "search streams", [
          Alcotest.test_case "CLI failure cannot prove no matches" `Quick test_unconfirmed_search_is_runtime_failure;
          Alcotest.test_case "guest argv and diagnostic bytes survive" `Quick test_guest_status_and_payload_are_separate;
          Alcotest.test_case "unconfirmed guest status refuses the payload" `Quick test_unconfirmed_guest_status;
          Alcotest.test_case "reject lossy Docker arguments before launch" `Quick test_unrepresentable_docker_argument_precedes_launch;
          Alcotest.test_case "negative read limit precedes path resolution" `Quick test_negative_limit_before_path;
          Alcotest.test_case "turn reports only the requested stream" `Quick
          test_turn_search_streams] );
      ( "raw_prefix", [Alcotest.test_case "command bounded before binary transport" `Quick
            test_raw_prefix_bounds_command_and_preserves_binary;
          Alcotest.test_case "turn reads release only their transient files" `Quick
            test_turn_raw_reads_leave_no_files;
          Alcotest.test_case "status-only refusal survives Unix fallback" `Quick
            (test_turn_refusal_without_capture ~restore) ] );
      ( "container_path_of_host",
        [
          Alcotest.test_case "a microvm host path maps to the work volume" `Quick
            test_microvm_host_path_maps_to_the_work_volume;
          Alcotest.test_case "docker network args follow policy" `Quick
            test_docker_network_args_follow_masc_policy;
          Alcotest.test_case "docker refuses the policy lane" `Quick
            test_docker_refuses_the_policy_lane;
          Alcotest.test_case "the policy network is matched by id not substring" `Quick
            test_the_policy_network_is_matched_by_id_not_substring;
          Alcotest.test_case "undecodable output is an error not absence" `Quick
            test_undecodable_output_is_an_error_not_absence;
          Alcotest.test_case "only the policy backend has a policy network" `Quick
            test_only_the_policy_backend_has_a_policy_network;
          Alcotest.test_case "a policy boot without its proxy is refused" `Quick
            test_a_policy_boot_without_its_proxy_is_refused;
          Alcotest.test_case "a policy boot points the guest at its proxy" `Quick
            test_a_policy_boot_points_the_guest_at_its_proxy;
          Alcotest.test_case "the gateway is read from the network" `Quick
            test_the_gateway_is_read_from_the_network;
          Alcotest.test_case "each keeper gets its own policy network" `Quick
            test_each_keeper_gets_its_own_policy_network;
          Alcotest.test_case "policy names fit Apple and preserve owner identity" `Quick
            test_policy_network_names_fit_apple_and_preserve_owner_identity;
          Alcotest.test_case "docker config mount args" `Quick
            test_docker_config_mount_args;
          Alcotest.test_case "docker failure class is typed and serializes stable string" `Quick
            test_docker_failure_class_is_typed_and_serializes_stable_string;
          Alcotest.test_case "docker workspace state mount exposes safe subset" `Quick
            test_docker_workspace_state_mount_args_expose_safe_subset;
          Alcotest.test_case "managed label args include ttl" `Quick
            test_sandbox_container_label_args_include_managed_ttl;
          Alcotest.test_case "relative base hash anchors to cwd" `Quick
            test_base_path_hash_relative_input_anchors_to_cwd_not_env_base;
          Alcotest.test_case "playground root maps to container root"
            `Quick test_container_path_root_maps;
          Alcotest.test_case "nested host path maps with suffix" `Quick
            test_container_path_nested_maps_with_suffix;
          Alcotest.test_case "outside playground errors" `Quick
            test_container_path_outside_playground_errors;
        ] );
      ( "read_file",
        [
          Alcotest.test_case "outside playground returns mapping error"
            `Quick test_read_outside_playground_returns_mapping_error;
          Alcotest.test_case "missing file preflight errors" `Quick
            test_read_missing_file_preflight_errors;
          Alcotest.test_case "directory read names a real listing tool" `Quick
            test_read_directory_names_a_real_listing_tool;
          Alcotest.test_case "remote read skips host existence preflight" `Quick
            test_remote_ssh_read_skips_host_existence_preflight;
          Alcotest.test_case "a read asked on a worker domain reaches the endpoint" `Quick
            (test_a_read_asked_on_a_worker_domain_reaches_the_endpoint ~domain_mgr);
          Alcotest.test_case "remote read classifies only declared exit codes" `Quick
            test_remote_read_classifies_only_the_declared_exit_codes;
          Alcotest.test_case "declared endpoint root maps as itself" `Quick
            test_declared_endpoint_root_maps_as_itself;
          Alcotest.test_case "undeclared endpoint root stays refused" `Quick
            test_undeclared_endpoint_root_stays_refused;
          Alcotest.test_case "unresolved endpoint leads and keeps the tree refusal" `Quick
            test_unresolved_endpoint_leads_and_keeps_the_tree_refusal;
          Alcotest.test_case "failed preflight keeps its error and the tree refusal" `Quick
            test_failed_endpoint_preflight_keeps_original_error_and_tree_refusal;
          Alcotest.test_case "evidence asks a down endpoint once per submission" `Quick
            test_evidence_asks_a_down_endpoint_once;
          Alcotest.test_case "a file is not placed over a lane that just failed" `Quick
            test_a_file_is_not_placed_over_a_lane_that_just_failed;
          Alcotest.test_case "file attribution preserves the last Keeper command" `Quick
            test_origin_lookup_keeps_the_keepers_command_result;
          Alcotest.test_case "own tree translates even under a declared root" `Quick
            test_own_tree_translates_even_under_a_declared_root;
          Alcotest.test_case "Read and Grep report the endpoint profile" `Quick
            (test_read_and_grep_report_the_endpoint_profile ~fs ~net);
          Alcotest.test_case "Read and Grep reach the endpoint the call names" `Quick
            test_read_and_grep_reach_the_endpoint_the_call_names;
          Alcotest.test_case "source outside this workspace refuses before preflight" `Quick
            test_source_refusal_precedes_endpoint_preflight;
          Alcotest.test_case "a Read plan keeps its home decision across manifest changes" `Quick
            test_read_plan_pins_the_home_decision;
          Alcotest.test_case "Read plans and acquired endpoints agree on tenant workspaces" `Quick
            test_read_plan_keeps_tenant_workspace;
          Alcotest.test_case "a named endpoint that fails its preflight is unavailable" `Quick
            test_a_named_endpoint_that_fails_its_preflight_is_unavailable;
          Alcotest.test_case "read of a declared path asks the endpoint for that path"
            `Quick test_read_of_a_declared_path_asks_the_endpoint_for_that_path;
          Alcotest.test_case "Grep of a climbing path asks the endpoint for that path"
            `Quick test_grep_of_a_climbing_path_asks_the_endpoint_for_that_path;
          Alcotest.test_case "Grep preserves regex bytes through remote dispatch"
            `Quick test_grep_preserves_regex_bytes_through_remote_dispatch;
          Alcotest.test_case "Grep of a missing endpoint path is a path error"
            `Quick test_grep_of_a_missing_endpoint_path_is_a_path_error;
          Alcotest.test_case "Grep of a pattern rg cannot compile is the caller's"
            `Quick test_grep_of_a_pattern_rg_cannot_compile_is_the_callers;
          Alcotest.test_case "raw prefix keeps remote bytes that spell the workspace root"
            `Quick test_raw_prefix_keeps_remote_bytes_that_spell_the_workspace_root;
        ] );
      ( "run_command",
        [
          Alcotest.test_case "empty command_argv errors" `Quick
            test_run_command_empty_argv_errors;
          Alcotest.test_case "empty image configuration errors" `Quick
            test_run_command_empty_image_errors;
          Alcotest.test_case "remote_ssh endpoint error precedes image guard" `Quick
            test_run_command_remote_ssh_endpoint_error_before_image_guard;
          Alcotest.test_case "factory profile drift is rejected both ways" `Quick
            test_run_command_rejects_factory_profile_drift_in_both_directions;
          Alcotest.test_case "microvm without a turn factory routes to the attached guest"
            `Quick test_microvm_without_a_turn_factory_routes_to_the_attached_guest;
          Alcotest.test_case "an attached endpoint names the derived guest" `Quick
            (test_attached_guest_endpoint_names_the_derived_guest ~fs ~net);
          Alcotest.test_case "attaching refuses a docker keeper" `Quick
            test_attached_guest_endpoint_refuses_docker;
          Alcotest.test_case "docker without a turn factory keeps the container route"
            `Quick test_docker_without_a_turn_factory_still_routes_to_the_container;
          Alcotest.test_case "nonzero exit errors by default" `Quick
            test_run_command_nonzero_exit_errors_by_default;
          Alcotest.test_case "configured nonzero exit is allowed" `Quick
            test_run_command_allows_configured_nonzero_exit;
          Alcotest.test_case "preserves bare command argv" `Quick
            test_run_command_preserves_bare_command_argv;
          Alcotest.test_case "image entrypoint cannot hide a missing search program" `Quick
            test_search_missing_program_is_runtime_failure;
          Alcotest.test_case "entrypoint override preserves real search no-match" `Quick
            test_search_real_no_match_survives_entrypoint_override;
          Alcotest.test_case "a long line does not hide the other matches" `Quick
            test_a_long_line_does_not_hide_the_other_matches;
          Alcotest.test_case "a file with more matches than shown says so" `Quick
            test_a_file_with_more_matches_than_shown_says_so;
          Alcotest.test_case "read asks the sandbox for a bounded prefix" `Quick
            test_read_asks_the_sandbox_for_a_bounded_prefix;
          Alcotest.test_case "fallback uses Docker_spawn slot" `Quick
            (test_run_command_fallback_uses_docker_spawn_slot ~clock);
          Alcotest.test_case "projects keeper secret directory" `Quick
            test_run_command_projects_keeper_secret_dir;
          Alcotest.test_case "turn runtime reuses single container" `Quick
            test_turn_runtime_reuses_single_container;
          Alcotest.test_case "parallel cold reads share one Docker start, not the commands"
            `Quick (test_parallel_first_reads ~clock Starts);
          Alcotest.test_case "a failed Docker start reaches all readers and permits a later start"
            `Quick (test_parallel_first_reads ~clock Refused);
          Alcotest.test_case "cancelling the Docker starter leaves waiting reads runnable"
            `Quick (test_parallel_first_reads ~clock Starter_cancelled);
          Alcotest.test_case
            "typed target leaves image preflight to runtime creation"
            `Quick test_typed_guest_target_leaves_image_preflight_to_runtime_creation;
          Alcotest.test_case "Docker runner deadlines and child exits"
            `Quick test_guest_runner_deadline;
          Alcotest.test_case "buffered exec recovers an absent container before the next call"
            `Quick (test_container_recovery ~after:Container_absent ~status:127 Buffered);
          Alcotest.test_case "streamed exec recovers a stopped container before the next call"
            `Quick (test_container_recovery ~after:Container_stopped ~status:126 Streamed);
          Alcotest.test_case "a failed later probe cannot discard the files"
            `Quick (test_container_recovery ~after:Probe_unavailable ~status:127 Captured);
          Alcotest.test_case "no pipeline stage repeats after a stop"
            `Quick (test_container_recovery ~after:Container_stopped ~status:127 Pipeline);
          Alcotest.test_case
            "streaming exec preserves split stderr"
            `Quick test_streaming_exec_preserves_split_stderr;
          Alcotest.test_case
            "streaming exec forwards timeout to split exec"
            `Quick test_streaming_exec_forwards_timeout_to_split_exec;
          Alcotest.test_case
            "streaming pipeline forwards timeout to split exec"
            `Quick test_streaming_pipeline_forwards_timeout_to_split_exec;
          Alcotest.test_case
            "streaming exec surfaces process failure once"
            `Quick test_streaming_exec_surfaces_process_failure_once;
          Alcotest.test_case
            "streaming exec keeps successful progress live"
            `Quick test_streaming_exec_keeps_successful_progress_live;
          Alcotest.test_case
            "streaming exec keeps sparse progress live"
            `Quick test_streaming_exec_keeps_sparse_progress_live;
        ] );
      ( "docker_preflight",
        [
          Alcotest.test_case "ready image reports ok" `Quick
            test_docker_preflight_reports_ready_image;
          Alcotest.test_case "an unresolved image keeps its reason" `Quick
            test_docker_preflight_keeps_the_unresolved_reason;
          Alcotest.test_case "custom image argument is respected" `Quick
            test_docker_preflight_respects_custom_image_argument;
          Alcotest.test_case "image inspect error stays structural" `Quick
            test_docker_preflight_surfaces_image_inspect_error;
          Alcotest.test_case "daemon stderr does not create a semantic class" `Quick
            test_docker_preflight_does_not_infer_daemon_state_from_stderr;
          Alcotest.test_case "image inspect timeout has distinct failure class" `Quick
            test_docker_preflight_classifies_image_inspect_timeout;
          Alcotest.test_case "hardening parses SecurityOptions tokens without substring match" `Quick
            test_docker_hardening_parses_security_options_tokens;
          Alcotest.test_case "Read preserves the image inspect timeout" `Quick
            test_read_backend_preserves_image_inspect_timeout;
        ] );
      ( "docker_cleanup",
        [
          Alcotest.test_case "label args include owner scope" `Quick
            test_sandbox_container_label_args_include_owner_scope;
        ] );
      ( "run_outcome classification",
        [
          Alcotest.test_case "transport failure is an error, not empty" `Quick
            test_transport_failure_is_error_not_empty;
          Alcotest.test_case "grep real no-match stays ok" `Quick
            test_real_no_match_is_ok;
          Alcotest.test_case "complete binary failure diagnostics are UTF8 safe" `Quick test_complete_binary_failure_has_safe_diagnostic;
          Alcotest.test_case "read lane still rejects exit 1" `Quick
            test_read_lane_still_rejects_exit_1;
          Alcotest.test_case "accepted non-zero exit keeps stderr" `Quick
            test_accepted_nonzero_exit_keeps_stderr;
          Alcotest.test_case "accepted non-zero exit cut keeps the error" `Quick
            test_accepted_nonzero_exit_cut_keeps_the_error;
          Alcotest.test_case "exit 0 and 1 return stdout alone" `Quick
            test_exit_zero_and_one_return_stdout_alone;
        ] );
      ( "defined but never registered until task-1768",
          [ Alcotest.test_case "run command scrubs sensitive env" `Quick test_run_command_scrubs_sensitive_env
          ] );
    ]

let () =
  if Sys.argv = [| Sys.argv.(0); "--upload-limit-probe" |] then upload_limit_probe ();
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  Eio_context.set_clock clock;
  Eio_context.set_switch sw;
  let restore () =
    Process_eio.init
      ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
      ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock
  in
  restore ();
  run_tests ~restore ~clock ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~fs:(Eio.Stdenv.fs env)
    ~net:(Eio.Stdenv.net env) ()
