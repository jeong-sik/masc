open Masc
open Alcotest
module Policy = Keeper_fork_policy

let policy text =
  match Policy.parse text with Error detail -> fail detail | Ok p -> p
;;

let uid = Some (Keeper_id.Uid.of_string "keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11" |> Result.get_ok)

let test_enrollment () =
  let p = policy {|
    [keepers.sangsu]
    keeper_id = "keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11"
    slots = 2
    [keepers.sangsu.panels]
    radio = ["panel-sangsu", "return-sangsu"]
    [keepers.author]
    keeper_id = "keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11"
    slots = 1
    [keepers.paused]
    keeper_id = "keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11"
    slots = 0
    [keepers.paused.panels]
    radio = ["panel-paused"]
  |} in
  let allows keeper installation output =
    Policy.allows_panel p ~keeper ~uid ~reactive:true ~installation ~output in
  check int "independent" 2 (Policy.slots p ~keeper:"sangsu" ~uid);
  List.iter (fun uid ->
      check int "unknown or replaced owner has no new slots" 0 (Policy.slots p ~keeper:"sangsu" ~uid);
      check bool "a name cannot authorize the successor" false
        (Policy.allows_panel p ~keeper:"sangsu" ~uid ~reactive:true
           ~installation:"radio" ~output:"panel-sangsu");
      check bool "configuration is distinguishable from an active grant" true
        (Policy.binding p ~keeper:"sangsu" ~uid = Unbound 2))
    [None; Some (Keeper_id.Uid.generate ())];
  check bool "reaction switch off" false
    (Policy.allows_panel p ~keeper:"sangsu" ~uid ~reactive:false ~installation:"radio" ~output:"panel-sangsu");
  check bool "accepted" true (allows "sangsu" "radio" "return-sangsu");
  check bool "installation" false (allows "sangsu" "radio-2" "panel-sangsu");
  check bool "output" false (allows "sangsu" "radio" "panel-sangsu-2");
  check bool "personal only" false (allows "author" "radio" "panel-sangsu");
  check bool "retains controls" true (Policy.binding p ~keeper:"paused" ~uid = Configured 0);
  check bool "zero suspends effects" false (allows "paused" "radio" "panel-paused");
  check bool "missing keeper" true (Policy.binding p ~keeper:"other" ~uid = Unconfigured);
  check int "missing keeper" 0 (Policy.slots p ~keeper:"other" ~uid);
  check int "missing enrollment" 0 (Policy.slots (policy "") ~keeper:"sangsu" ~uid)
;;

let test_invalid () =
  let bad text =
    match Policy.parse text with
    | Ok _ -> failf "accepted invalid policy: %s" text
    | Error _ -> ()
  in
  bad "keepers.sangsu.slots = 2";
  bad "[keepers.sangsu]\nkeeper_id = 'not-an-id'\nslots = 1";
  List.iter (fun text -> bad ("keepers.sangsu.keeper_id = 'keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11'\n" ^ text))
    [ "keppers.sangsu.slots = 1"
    ; "keepers.sangsu.slots = -1"
    ; "keepers.sangsu.slots = 1.5"
    ; "keepers.sangsu.slots = true"
    ; "keepers.sangsu.panels.radio = []"
    ; "keepers.sangsu.slots = 1\nkeepers.sangsu.slot = 2"
    ; "keepers.sangsu.slots = 1\nkeepers.sangsu.panels.radio = 'panel-sangsu'"
    ; "keepers.sangsu.slots = 1\nkeepers.sangsu.panels.radio = [' a']"
    ; "keepers.sangsu.slots = 1\nkeepers.sangsu.panels.radio = ['a','a']"
    ; "keepers.sangsu.slots = 1\nkeepers.sangsu.panels.radio = [1]"
    ]
;;

let test_routes () =
  let module C = Keeper_continuation_channel in
  let channel user_id thread =
    Some (C.slack ~user_id ~team_id:(Some "T") ~sender_team_id:(Some "T")
      ~channel_id:"C" ~thread_ts:(Some thread) |> Result.get_ok) in
  let a = channel "A" "1" and b = channel "B" "1" and c = channel "A" "2" in
  let allows = Policy.one_destination in
  check bool "private only" true (allows [None; None]);
  check bool "one sender on one thread" true (allows [a; a]);
  List.iter (fun sources -> check bool "ambiguous origin" false (allows sources))
    [[a; b]; [a; c]; [None; a]; [a; None]; [Some (C.unrouted "unknown")]]
;;

let test_release () =
  let module L = Keeper_lifecycle_reservation in
  let base_path = Filename.temp_dir "keeper-fork-release" ".base" and keeper_name = "host" in
  let seen = ref [] in
  Fun.protect ~finally:(fun () ->
      L.install_reopen_observer (fun ~base_path:_ -> ());
      Unix.rmdir base_path) (fun () ->
    let token = match L.acquire ~base_path ~keeper_name ~purpose:Keepalive_launch with
      | Ok token -> token
      | Error _ -> fail "unexpected previous owner" in
    let resolved = L.base_path token in
    let available () = Result.is_ok (L.authorize_for_base_path ~base_path:resolved ~keeper_name ()) in
    L.install_reopen_observer (fun ~base_path -> seen := (base_path,available ()) :: !seen);
    check bool "running can be published before release" false (available ());
    check bool "released" true (L.release token = Released);
    check bool "duplicate" true (L.release token = Release_missing);
    check (list (pair string bool)) "one hint after actual release"
      [Keeper_registry_types.Registry_base_path.to_string resolved,true] !seen)
;;

let () =
  run "keeper fork policy"
    [ "enrollment",
      [ test_case "keeper, installation and output" `Quick test_enrollment
      ; test_case "mixed input provenance" `Quick test_routes
      ; test_case "reject malformed policy" `Quick test_invalid
      ; test_case "release after resume" `Quick test_release
      ] ]
;;
