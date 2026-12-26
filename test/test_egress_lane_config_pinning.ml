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

let () =
  run "egress_lane_config_pinning"
    [ ( "pinning"
      , [ test_case "the lane reads the file it was given" `Quick
            test_the_lane_reads_the_file_it_was_given
        ; test_case "a vanished file fails rather than finding another" `Quick
            test_a_vanished_file_fails_rather_than_finding_another
        ; test_case "another workspace never answers" `Quick
            test_another_workspace_never_answers
        ] )
    ]
;;
