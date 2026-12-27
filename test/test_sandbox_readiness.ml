open Alcotest
module S = Masc.Sandbox_readiness
let linux = S.Linux S.X64
let mac = S.Macos
let run_fixture responses argv = match List.assoc_opt argv responses with
  | Some reply -> reply | None -> Error S.Missing_command
let docker security = [ ["docker";"info";"--format";"{{json .}}"],
  Ok (Yojson.Safe.to_string (`Assoc ["OSType",`String "linux";
    "SecurityOptions",`List (List.map (fun s -> `String s) security)])) ]
let probe ?(rootless=false) ?(userns=false) host responses backend =
  S.probe ~host ~run:(run_fixture responses) ~require_rootless:rootless ~require_userns:userns backend
let apple_inventory = ["container";"list";"-a";"--format";"json"], Ok "[]"
(* The one property-list reply both builder questions read: [build.rosetta]
   for the VM's start, [kernel.binaryPath] for the kernel its builds boot. *)
let apple_properties ?(kernel="opt/kata/share/kata-containers/vmlinux-6.18.35-197-debug") ~rosetta () =
  ["container";"system";"property";"list";"--format";"json"],
  Ok (Printf.sprintf {|{"build":{"cpus":2,"memory":"2048mb","rosetta":%b},"container":{"cpus":4},"kernel":{"binaryPath":"%s"}}|}
        rosetta kernel)
let apple_build ~rosetta = apple_properties ~rosetta ()
let rosetta_receipt = ["pkgutil";"--pkg-info";"com.apple.pkg.RosettaUpdateAuto"]
let apple_ready = [apple_inventory; rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n"
  ; apple_properties ~rosetta:true ()]
let test_service_not_presence () =
  let missing = probe linux [] S.Docker in
  check bool "missing command classified" true
    (match missing.state with S.Missing_prerequisite _ -> true | _ -> false);
  let stopped = probe linux [["docker";"info";"--format";"{{json .}}"], Error S.Command_failed] S.Docker in
  check bool "stopped daemon refused" true
    (match stopped.state with S.Probe_failed _ -> true | _ -> false);
  let windows = probe linux [["docker";"info";"--format";"{{json .}}"], Ok {|{"OSType":"windows","SecurityOptions":[]}|}] S.Docker in
  check bool "wrong engine refused" true
    (match windows.state with S.Probe_failed _ -> true | _ -> false);
  let malformed = probe linux [["docker";"info";"--format";"{{json .}}"], Ok "linux"] S.Docker in
  check bool "invalid JSON refused" true
    (match malformed.state with S.Probe_failed _ -> true | _ -> false);
  let healthy = probe linux (docker []) S.Docker in
  check bool "service ready" true (healthy.state = S.Service_ready);
  check bool "no guest execution claimed" true (healthy.guest_verification = S.Not_run)
let test_catalog_selection_boundary () =
  let rows = [probe mac (docker []) S.Docker; probe mac [] S.Apple_container] in
  let catalog = S.catalog_json ~host:mac rows in
  let selected_id = Yojson.Safe.Util.member "recommended" catalog |> Yojson.Safe.Util.to_string in
  check bool "serialized recommendation resolves to real backend" true
    (S.backend_of_id selected_id = Some S.Docker);
  List.iter (fun id -> check bool "unknown or host fallback request rejected" true
      (S.backend_of_id id = None)) ["local"; "host"; "docker;sh"; ""];
  let candidates = Yojson.Safe.Util.member "candidates" catalog |> Yojson.Safe.Util.to_list in
  List.iter (fun row -> check bool "catalog does not advertise executed guests" true
    (Yojson.Safe.Util.member "guest_verification" row = `String "not_run")) candidates
let test_catalog_probes_only_the_requested_backend () =
  let responses = [
    ["uname"; "-s"], Ok "Darwin\n";
    ["uname"; "-m"], Ok "arm64\n";
    ["sw_vers"; "-productVersion"], Ok "26.0\n";
  ] @ apple_ready in
  let run argv =
    match List.assoc_opt argv responses with
    | Some response -> response
    | None -> failf "unrelated readiness command: %s" (String.concat " " argv)
  in
  let open Yojson.Safe.Util in
  let catalog = S.inspect ~run ~backend:(Some S.Apple_container) in
  let candidates = catalog |> member "candidates" |> to_list in
  check (list (pair string string)) "only the requested Apple Container is ready"
    ["apple_container", "service_ready"]
    (List.map (fun row -> row |> member "id" |> to_string, row |> member "state" |> to_string)
       candidates)
let test_hardening () =
  check bool "required rootless absent" true
    (match (probe ~rootless:true linux (docker []) S.Docker).state with
     | S.Unsupported_capability _ -> true | _ -> false);
  check bool "required userns absent" true
    (match (probe ~userns:true linux (docker ["name=rootless"]) S.Docker).state with
     | S.Unsupported_capability _ -> true | _ -> false);
  check bool "both guarantees reported" true
    ((probe ~rootless:true ~userns:true linux (docker ["name=rootless";"name=userns"]) S.Docker).state = S.Service_ready)
let test_recommendation () =
  let rows = [probe mac (docker []) S.Docker;
    probe mac apple_ready S.Apple_container] in
  check bool "new supported Mac recommends Apple" true
    (S.recommend ~host:mac rows = Some S.Apple_container);
  List.iter (fun host ->
    let rows = List.map (probe host (docker [])) S.all in
    check bool "named platform recommends Docker" true
      (S.recommend ~host rows = Some S.Docker))
    [S.Linux S.Arm64; S.Linux S.X64];
  check bool "no healthy candidate means no recommendation" true
    (S.recommend ~host:mac [probe mac [] S.Docker] = None);
  let msb = probe linux [] S.Microsandbox in
  check bool "msb is unsupported even before executable discovery" true
    (match msb.state with S.Unsupported_capability _ -> true | _ -> false);
  let open Yojson.Safe.Util in
  let catalog = S.catalog_json ~host:linux [msb] in
  match member "candidates" catalog |> to_list with
  | [row] ->
    check (list string) "the unsupported runtime advertises no network mode" []
      (row |> member "capabilities" |> member "network_modes" |> to_list |> List.map to_string)
  | _ -> fail "missing or ambiguous Microsandbox catalog entry"
let kata_info = ["nerdctl";"info";"--format";"{{json .}}"], Ok {|{"OSType":"linux"}|}
let kata_ready = [kata_info; ["kata-runtime";"check";"--no-network-checks"], Ok ""]
let test_kata_prerequisites () =
  check bool "containerd alone is insufficient" true
    ((probe linux [kata_info] S.Nerdctl_kata).state <> S.Service_ready);
  check bool "Kata host check required" true
    ((probe linux kata_ready S.Nerdctl_kata).state = S.Service_ready)

let test_firecracker_prerequisites () =
  let host_check = ["masc-firecracker"; "check"] in
  let ready = [host_check, Ok {|{"ready":true}|}] in
  let state host replies = (probe host replies S.Firecracker).state in
  check bool "unsupported on macOS even with a CLI" true
    (match state mac ready with S.Unsupported_host _ -> true | _ -> false);
  check bool "no other service can satisfy the host check" true
    (match state linux (docker []) with S.Missing_prerequisite _ -> true | _ -> false);
  List.iter (fun response ->
      check bool "an unavailable or ambiguous KVM host is refused" true
        (match state linux [host_check, response] with S.Probe_failed _ -> true | _ -> false))
    [Error S.Command_failed; Ok "{}"; Ok {|{"ready":false}|}; Ok {|{"ready":true,"ready":false}|}];
  List.iter (fun host ->
      let open Yojson.Safe.Util in
      let entry = probe host ready S.Firecracker in
      check bool "host check succeeds without claiming guest verification" true
        (entry.state = S.Service_ready && entry.guest_verification = S.Not_run);
      let catalog = S.catalog_json ~host [entry; probe host kata_ready S.Nerdctl_kata] in
      check bool "explicit selection only" true (member "recommended" catalog = `Null);
      let offers_policy row =
        row |> member "capabilities" |> member "network_modes" |> to_list
        |> List.exists (fun mode ->
          Keeper_types_profile_sandbox.network_mode_of_string (to_string mode)
          = Some Keeper_types_profile_sandbox.Network_policy) in
      let row = match member "candidates" catalog |> to_list |> List.filter offers_policy with
        | [row] -> row | _ -> fail "expected only Firecracker to offer policy on Linux" in
      check (list string) "setup selects the direct backend"
        ["--sandbox-profile"; "microvm"; "--microvm-backend"; "firecracker"]
        (member "setup_args" row |> to_list |> List.map to_string))
    [S.Linux S.Arm64; S.Linux S.X64]
(* The wizard reaches a microVM backend only through the catalog row's
   setup_args, which name it outright: setup refuses a microvm profile that
   names none. *)
let test_catalog_rows_name_the_backend_for_setup () =
  let catalog = S.catalog_json ~host:mac [probe mac apple_ready S.Apple_container] in
  let row = Yojson.Safe.Util.member "candidates" catalog |> Yojson.Safe.Util.to_list |> List.hd in
  let setup_args = Yojson.Safe.Util.member "setup_args" row |> Yojson.Safe.Util.to_list
    |> List.map Yojson.Safe.Util.to_string in
  check (list string) "recommended row pre-fills the backend for setup"
    ["--sandbox-profile"; "microvm"; "--microvm-backend"; "apple_container"] setup_args
let test_an_apple_builder_that_cannot_start_is_not_ready () =
  let asked = ref [] in
  let recording responses argv = asked := argv :: !asked; run_fixture responses argv in
  let state responses =
    asked := [];
    (S.probe ~host:mac ~run:(recording responses) ~require_rootless:false ~require_userns:false
       S.Apple_container).state in
  let no_rosetta = rosetta_receipt, Error S.Command_failed in
  check bool "with Rosetta installed the builder is ready" true
    (state apple_ready = S.Service_ready);
  check bool "and its property list was read once, for the kernel" true
    (List.mem ["container";"system";"property";"list";"--format";"json"] !asked);
  check bool "without Rosetta, a builder set not to use it is ready" true
    (state [apple_inventory; no_rosetta; apple_build ~rosetta:false] = S.Service_ready);
  let needs_rosetta = [apple_inventory; no_rosetta; apple_build ~rosetta:true] in
  check bool "without Rosetta, a builder that uses it is a missing prerequisite" true
    (match state needs_rosetta with S.Missing_prerequisite _ -> true | _ -> false);
  List.iter (fun unread -> check bool "a setting that cannot be read is Apple's default, which uses Rosetta" true
    (match state (apple_inventory :: no_rosetta :: unread) with S.Missing_prerequisite _ -> true | _ -> false))
    [[]; [["container";"system";"property";"list";"--format";"json"], Ok {|{"build":{}}|}];
     [["container";"system";"property";"list";"--format";"json"], Ok "not json"]];
  check bool "no receipt tool is neither ready nor missing" true
    (match state [apple_inventory] with S.Probe_failed _ -> true | _ -> false);
  check bool "the CLI's answer: a service that answered and needs Rosetta" true
    (S.apple_container_needs_rosetta ~run:(run_fixture needs_rosetta));
  check bool "a stopped service is not a Rosetta question, whatever Rosetta says" false
    (S.apple_container_needs_rosetta
       ~run:(run_fixture [["container";"list";"-a";"--format";"json"], Error S.Command_failed; no_rosetta]));
  check bool "an absent service is not one either" false
    (S.apple_container_needs_rosetta ~run:(run_fixture [no_rosetta]));
  check bool "a Mac whose builder needs Rosetta is not steered to Apple Container" true
    (S.recommend ~host:mac
       [probe mac needs_rosetta S.Apple_container; probe mac (docker []) S.Docker] = Some S.Docker)

(* The same service with Rosetta settled but no default kernel configured:
   the VM starts, and the first [container build] dies asking for one. The
   property list carries the configured kernel as [kernel.binaryPath]; every
   shape that names none -- an empty object, an empty path, the field absent
   -- reads as unconfigured. Measured 2026-09-17 on a fresh Mac. *)
let test_an_apple_builder_without_a_default_kernel_is_not_ready () =
  let state responses =
    (probe mac responses S.Apple_container).state in
  let no_kernel ~rosetta = ["container";"system";"property";"list";"--format";"json"],
    Ok (Printf.sprintf {|{"build":{"rosetta":%b},"kernel":{}}|} rosetta) in
  check bool "a builder that starts but boots no kernel is a missing prerequisite" true
    (match state [apple_inventory; rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n";
                  no_kernel ~rosetta:false] with
     | S.Missing_prerequisite reason -> String.equal reason S.kernel_missing_reason
     | _ -> false);
  List.iter (fun unreadable ->
      check bool "a kernel that cannot be read is not configured" true
        (match state [apple_inventory; rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n";
                      unreadable] with
         | S.Missing_prerequisite _ -> true | _ -> false))
    [ ["container";"system";"property";"list";"--format";"json"], Ok {|{"build":{"rosetta":false}}|}
    ; ["container";"system";"property";"list";"--format";"json"],
      Ok {|{"build":{"rosetta":false},"kernel":{"binaryPath":""}}|}
    ; ["container";"system";"property";"list";"--format";"json"], Ok "not json" ];
  check bool "the CLI's answer: a service that answered and boots no kernel" true
    (S.apple_container_needs_default_kernel
       ~run:(run_fixture [apple_inventory; rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n";
                          no_kernel ~rosetta:false]));
  check bool "a stopped service is not a kernel question" false
    (S.apple_container_needs_default_kernel
       ~run:(run_fixture [["container";"list";"-a";"--format";"json"], Error S.Command_failed;
                          no_kernel ~rosetta:false]));
  check bool "a Mac that boots no kernel is not steered to Apple Container" true
    (S.recommend ~host:mac
       [probe mac [apple_inventory; rosetta_receipt, Ok "package-id: com.apple.pkg.RosettaUpdateAuto\n";
                   no_kernel ~rosetta:false] S.Apple_container;
        probe mac (docker []) S.Docker] = Some S.Docker)
let test_macos_host_detection () =
  let detect arch version extra =
    S.detect_host ~run:(run_fixture
      ((["uname"; "-s"], Ok "Darwin\n") ::
       (["uname"; "-m"], Ok arch) ::
       (["sw_vers"; "-productVersion"], Ok version) :: extra))
  in
  check bool "Apple Silicon is a supported host" true
    (detect "arm64\n" "26.0\n" [] = S.Macos);
  check bool "Rosetta is a supported host" true
    (detect "x86_64\n" "26.0\n"
       [["sysctl"; "-n"; "sysctl.proc_translated"], Ok "1\n"] = S.Macos);
  check bool "an Intel Mac is unsupported" true
    (detect "x86_64\n" "26.0\n" [] = S.Unsupported);
  check bool "macOS 15 is unsupported" true
    (detect "arm64\n" "15.7\n" [] = S.Unsupported)
(* A command that builds nothing, such as the volume GC's listing, asks only
   whether the host can run Apple Container and whether the service answers.
   On a host that cannot, no command runs: #48138 ran [container] on Linux and
   reported the missing command as a runtime failure. *)
let test_apple_service_without_builder_questions () =
  let asked = ref [] in
  let service host responses =
    asked := [];
    S.apple_container_service ~host ~run:(fun argv ->
      asked := !asked @ [argv];
      run_fixture responses argv)
  in
  List.iter (fun host ->
    check bool "a host without Apple Container is refused" true
      (match service host [apple_inventory] with S.Unsupported_host _ -> true | _ -> false);
    check (list (list string)) "no command runs on that host" [] !asked)
    [S.Linux S.Arm64; S.Linux S.X64; S.Unsupported];
  check bool "an absent container command is a missing prerequisite" true
    (match service mac [] with S.Missing_prerequisite _ -> true | _ -> false);
  check bool "a service that does not answer is a failed probe" true
    (match service mac [fst apple_inventory, Error S.Command_failed] with
     | S.Probe_failed _ -> true
     | _ -> false);
  check bool "an answering service is ready" true (service mac [apple_inventory] = S.Service_ready);
  check (list (list string)) "the builder is not asked about" [fst apple_inventory] !asked
let () = run "sandbox readiness" ["selection",[
  test_case "real service reply, not CLI presence" `Quick test_service_not_presence;
  test_case "Apple service answers without builder questions" `Quick
    test_apple_service_without_builder_questions;
  test_case "detect supported macOS hosts" `Quick test_macos_host_detection;
  test_case "catalog selection boundary" `Quick test_catalog_selection_boundary;
  test_case "catalog probes only the requested backend" `Quick test_catalog_probes_only_the_requested_backend;
  test_case "hardening requirements" `Quick test_hardening;
  test_case "OS recommendation" `Quick test_recommendation;
  test_case "a builder without a default kernel" `Quick test_an_apple_builder_without_a_default_kernel_is_not_ready;
  test_case "Kata prerequisites" `Quick test_kata_prerequisites;
  test_case "Firecracker requires an explicit Linux KVM host check" `Quick test_firecracker_prerequisites;
  test_case "catalog rows name the backend for setup" `Quick test_catalog_rows_name_the_backend_for_setup;
  test_case "an Apple builder that cannot start is not ready" `Quick
    test_an_apple_builder_that_cannot_start_is_not_ready]]
