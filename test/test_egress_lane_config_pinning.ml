(* A policy keeper is judged by its workspace's runtime.toml and by no other
   file. The lane reads the allowlist per request, so an operator's edit
   reaches the next connection; while the file is gone the read fails. *)

open Alcotest

module Lane = Masc.Keeper_egress_lane
module Resolver = Config_dir_resolver

let temp_base () =
  let base = Filename.temp_file "egress_lane_pin_" "" in
  Sys.remove base;
  Unix.mkdir base 0o700;
  base
;;

let write path content =
  let dir = Filename.dirname path in
  let rec ensure d =
    if not (Sys.file_exists d)
    then (
      ensure (Filename.dirname d);
      Unix.mkdir d 0o700)
  in
  ensure dir;
  let oc = open_out path in
  output_string oc content;
  close_out oc
;;

let allowlist_toml = {|
[egress.keepers.pinned]
allow = ["github.com"]
|}

let test_the_lane_reads_the_file_it_was_given () =
  let base = temp_base () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let workspace = Resolver.runtime_toml_path_for_base_path ~base_path:base in
  write workspace allowlist_toml;
  match Lane.resolve_config_path ~base_path:base ~keeper_name:"pinned" with
  | Error detail -> failf "the workspace file did not resolve: %s" detail
  | Ok config_path ->
    check string "the workspace file governs" workspace config_path;
    (match Lane.read_allowlist ~config_path ~keeper_name:"pinned" with
     | Error detail -> failf "the allowlist did not read: %s" detail
     | Ok rules ->
       check (list string) "and it is the one that was written"
         [ "github.com" ]
         (List.map Egress_host.rule_to_string rules))
;;

(* The save window. The path is already settled, so the read simply fails and
   the caller holds the rules it had. Nothing here reaches another file. *)
let test_a_vanished_file_fails_rather_than_finding_another () =
  let base = temp_base () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let workspace = Resolver.runtime_toml_path_for_base_path ~base_path:base in
  write workspace allowlist_toml;
  let config_path =
    match Lane.resolve_config_path ~base_path:base ~keeper_name:"pinned" with
    | Ok path -> path
    | Error detail -> failf "the workspace file did not resolve: %s" detail
  in
  Sys.remove workspace;
  check bool "the read fails rather than answering from somewhere else"
    true
    (Result.is_error (Lane.read_allowlist ~config_path ~keeper_name:"pinned"));
  check bool "a lane that starts now is refused rather than given another file"
    true
    (Result.is_error (Lane.resolve_config_path ~base_path:base ~keeper_name:"pinned"))
;;

(* The process itself works in another workspace that does allow a host. *)
let test_another_workspace_never_answers () =
  let base = temp_base () and other = temp_base () in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base;
      Fs_compat.remove_tree other)
  @@ fun () ->
  write (Resolver.runtime_toml_path_for_base_path ~base_path:other) allowlist_toml;
  Adopted_workspace.with_adopted (Some other) @@ fun () ->
  check bool "a workspace with no file has no rules of its own"
    true
    (Result.is_error (Lane.resolve_config_path ~base_path:base ~keeper_name:"pinned"))
;;

let config_reads_on_a_worker () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with
      ~suffix:"Keeper_sandbox_runtime_toml.read"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* The file is parsed away from the fiber that asks, and it is still the file
   as it stands at that request. *)
let test_an_edit_reaches_the_next_read_from_a_fiber () =
  let base = temp_base () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base) @@ fun () ->
  let config_path = Resolver.runtime_toml_path_for_base_path ~base_path:base in
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  let read () =
    match Lane.read_allowlist ~config_path ~keeper_name:"pinned" with
    | Error detail -> failf "the allowlist did not read: %s" detail
    | Ok rules -> List.map Egress_host.rule_to_string rules
  in
  let before = config_reads_on_a_worker () in
  write config_path allowlist_toml;
  check (list string) "the file as written" [ "github.com" ] (read ());
  write config_path "[egress.keepers.pinned]\nallow = [\"example.com\"]\n";
  check (list string) "the edit" [ "example.com" ] (read ());
  check int "each read is a worker's" 2 (config_reads_on_a_worker () - before)
;;

let test_a_listener_holds_only_the_last_valid_rules () =
  let base_path = temp_base () in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let path = Resolver.runtime_toml_path_for_base_path ~base_path in
  Eio_main.run @@ fun _ ->
  let warnings = ref 0 in
  let start () =
    Lane.open_rules ~base_path ~keeper_name:"pinned"
      ~on_unreadable:(fun _ -> incr warnings)
  in
  check bool "a lane with no file cannot open" true (Result.is_error (start ()));
  write path allowlist_toml;
  let count, read = match start () with
    | Ok opened -> opened
    | Error detail -> fail detail in
  check int "initial allowlist" 1 count;
  Sys.remove path;
  let stale = read () in
  check bool "a vanished config keeps the previous rule and reports it"
    true (stale.freshness = Egress_proxy_net.Serving_last_good
          && List.map Egress_host.rule_to_string stale.rules = ["github.com"] && !warnings = 1);
  write path "[egress.keepers.another]\nallow = [\"github.com\"]\n";
  let fresh = read () in
  check bool "another keeper's rule cannot preserve the old grant" true
    (fresh.rules = [] && fresh.freshness = Egress_proxy_net.Fresh && !warnings = 1)
;;

let test_a_turn_can_defer_only_with_the_right_listener () =
  let module Backend = Masc.Keeper_microvm_backend in
  Eio_main.run @@ fun env ->
  let listening transport =
    Some (Lane.with_listener ~net:(Eio.Stdenv.net env) ~transport ~slot:(Atomic.make None)
            (fun endpoint _listener -> endpoint)) in
  let mounted = listening Backend.Mounted_socket and vsock = listening Backend.Guest_vsock in
  let change backend mode endpoint =
    Lane.listener_change ~backend ~mode endpoint in
  let policy backend endpoint =
    change backend Keeper_types_profile_sandbox.Network_policy endpoint in
  List.iter (fun (backend, own, other) ->
    check bool "a listener for this runtime can stay" true
      (policy (Some backend) own = Lane.Keep_listener);
    check bool "a listener for the other runtime is replaced" true
      (policy (Some backend) other = Lane.Restart_lane))
    [ Backend.Apple_container, mounted, vsock; Backend.Firecracker, vsock, mounted ];
  List.iter (fun backend ->
    check bool "restarting cannot add a missing policy transport" true
      (policy backend None = Lane.Unsupported_policy);
    check bool "an old listener cannot supply the missing transport" true
      (policy backend mounted = Lane.Unsupported_policy))
    [ None; Some Backend.Microsandbox; Some Backend.Nerdctl_kata ];
  List.iter (fun backend ->
    check bool "the policy listener must start before the change can apply" true
      (policy (Some backend) None = Lane.Restart_lane))
    [ Backend.Firecracker; Backend.Apple_container ];
  List.iter (fun backend ->
    List.iter (fun mode ->
      check bool "removing policy requires stopping the open listener" true
        (change backend mode mounted = Lane.Restart_lane);
      check bool "no listener needed" true
        (change backend mode None = Lane.Keep_listener))
      Keeper_types_profile_sandbox.[Network_none; Network_inherit])
    (None :: List.map Option.some Backend.all)
;;

let () =
  run "egress_lane_config_pinning"
    [ ( "pinning"
      , [ test_case "the lane reads the file it was given" `Quick
            test_the_lane_reads_the_file_it_was_given
        ; test_case "a vanished file fails rather than finding another" `Quick
            test_a_vanished_file_fails_rather_than_finding_another
        ; test_case "another workspace never answers" `Quick
            test_another_workspace_never_answers
        ; test_case "a turn can defer only with the right listener" `Quick
            test_a_turn_can_defer_only_with_the_right_listener
        ; test_case "a listener holds only the last valid rules" `Quick
            test_a_listener_holds_only_the_last_valid_rules
        ; test_case "an edit reaches the next read from a fiber" `Quick
            test_an_edit_reaches_the_next_read_from_a_fiber
        ] )
    ]
;;
