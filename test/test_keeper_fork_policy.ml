open Masc
open Alcotest
module Policy = Keeper_fork_policy

let policy text =
  match Policy.parse text with Error detail -> fail detail | Ok p -> p
;;

let test_enrollment () =
  let p = policy {|
    [keepers.sangsu]
    slots = 2
    [keepers.sangsu.panels]
    radio = ["panel-sangsu", "guest-sangsu"]
    [keepers.author]
    slots = 1
    [keepers.paused]
    slots = 0
    [keepers.paused.panels]
    radio = ["panel-paused"]
  |} in
  let allows keeper installation output = Policy.allows_panel p ~keeper ~installation ~output in
  check int "independent" 2 (Policy.slots p ~keeper:"sangsu");
  check bool "accepted" true (allows "sangsu" "radio" "guest-sangsu");
  check bool "installation" false (allows "sangsu" "radio-2" "panel-sangsu");
  check bool "output" false (allows "sangsu" "radio" "panel-sangsu-2");
  check bool "personal only" false (allows "author" "radio" "panel-sangsu");
  check bool "retains controls" true (Policy.enrolled p ~keeper:"paused");
  check bool "zero suspends effects" false (allows "paused" "radio" "panel-paused");
  check bool "missing keeper" false (Policy.enrolled p ~keeper:"other");
  check int "missing keeper" 0 (Policy.slots p ~keeper:"other");
  check int "missing enrollment" 0 (Policy.slots (policy "") ~keeper:"sangsu")
;;

let test_invalid () =
  let bad text =
    match Policy.parse text with
    | Ok _ -> failf "accepted invalid policy: %s" text
    | Error _ -> ()
  in
  List.iter bad
    [ "keppers.sangsu.slots = 1"
    ; "keepers.sangsu.slots = -1"
    ; "keepers.sangsu.slots = 1.5"
    ; "keepers.sangsu.slots = true"
    ; "keepers.sangsu.panels.radio = []"
    ; "[keepers.sangsu]\nslots = 1\nslot = 2"
    ; "[keepers.sangsu]\nslots = 1\npanels.radio = 'panel-sangsu'"
    ; "[keepers.sangsu]\nslots = 1\npanels.radio = [' a']"
    ; "[keepers.sangsu]\nslots = 1\npanels.radio = ['a','a']"
    ; "[keepers.sangsu]\nslots = 1\npanels.radio = [1]"
    ]
;;

let () =
  run "keeper fork policy"
    [ "enrollment",
      [ test_case "keeper, installation and output" `Quick test_enrollment
      ; test_case "reject malformed policy" `Quick test_invalid
      ] ]
;;
