open Alcotest

module S = Keeper_types_profile_sandbox

let test_enumerations_and_tla_symbols () =
  check
    (list string)
    "all_sandbox_profiles canonical order"
    [ "docker"; "microvm"; "remote_ssh" ]
    (List.map S.sandbox_profile_to_string S.all_sandbox_profiles);
  check
    (list string)
    "valid_sandbox_profile_strings"
    [ "docker"; "microvm"; "remote_ssh" ]
    S.valid_sandbox_profile_strings;
  check
    (list string)
    "Sandbox_profile_tla symbols"
    [ "Docker"; "Micro_vm"; "Remote_ssh" ]
    S.Sandbox_profile_tla.all_symbols;
  check
    (list string)
    "all_network_modes canonical order"
    [ "none"; "inherit"; "policy" ]
    (List.map S.network_mode_to_string S.all_network_modes);
  check
    (list string)
    "valid_network_mode_strings"
    [ "none"; "inherit"; "policy" ]
    S.valid_network_mode_strings;
  check
    (list string)
    "network_mode TLA symbols"
    [ "Network_none"; "Network_inherit"; "Network_policy" ]
    S.all_symbols;
  check
    (list string)
    "all_observation_runs canonical order"
    [ "observe"; "guest_local" ]
    (List.map S.observation_run_to_string S.all_observation_runs);
  check
    (list string)
    "valid_observation_run_strings"
    [ "observe"; "guest_local" ]
    S.valid_observation_run_strings;
  check bool "default_observation_run is Observe" true (S.default_observation_run = S.Observe)
;;

let test_defaults_and_self_consistency () =
  let expected_defaults =
    [ S.Docker, S.Network_none
    ; S.Micro_vm, S.Network_none
    ; S.Remote_ssh, S.Network_inherit
    ]
  in
  List.iter
    (fun (profile, expected_mode) ->
      let actual = S.default_network_mode_for_profile profile in
      check
        string
        ("default network_mode for " ^ S.sandbox_profile_to_string profile)
        (S.network_mode_to_string expected_mode)
        (S.network_mode_to_string actual);
      check
        (option string)
        "default network_mode is never rejected"
        None
        (S.network_mode_rejection profile actual))
    expected_defaults
;;

let test_network_mode_rejection_matrix () =
  let expected_remote_none =
    Some
      "remote_ssh_no_network_mode: sandbox_profile \"remote_ssh\" does \
       not support network_mode = \"none\" (only \"inherit\" is \
       accepted in Phase 1; per-VM egress policy arrives with the \
       microVM backend)"
  in
  let expected_remote_policy =
    Some
      "remote_ssh_no_network_mode: sandbox_profile \"remote_ssh\" does not \
       support network_mode = \"policy\" (an endpoint's network is its host's \
       policy, not something masc sets; only \"inherit\" is accepted)"
  in
  let expected_docker_policy =
    Some
      "docker_no_network_policy: sandbox_profile \"docker\" does not support \
       network_mode = \"policy\" because the Docker egress boundary is \
       unmeasured (RFC-0415). Use \"microvm\" for a policy lane, or \"none\" / \
       \"inherit\" here."
  in
  let matrix =
    [ (S.Docker, S.Network_none), None
    ; (S.Docker, S.Network_inherit), None
    ; (S.Docker, S.Network_policy), expected_docker_policy
    ; (S.Micro_vm, S.Network_none), None
    ; (S.Micro_vm, S.Network_inherit), None
    ; (S.Micro_vm, S.Network_policy), None
    ; (S.Remote_ssh, S.Network_none), expected_remote_none
    ; (S.Remote_ssh, S.Network_inherit), None
    ; (S.Remote_ssh, S.Network_policy), expected_remote_policy
    ]
  in
  check int "3x3 network_mode_rejection matrix" 9 (List.length matrix);
  List.iter
    (fun ((profile, mode), expected) ->
      let label =
        Printf.sprintf
          "%s x %s"
          (S.sandbox_profile_to_string profile)
          (S.network_mode_to_string mode)
      in
      check (option string) label expected (S.network_mode_rejection profile mode))
    matrix
;;

let test_observation_run_rejection_matrix () =
  let expected_docker_obs =
    Some
      "docker_no_observation_run: sandbox_profile \"docker\" runs no \
       masc-exec-shim, so there is no box to choose; remove observation_run \
       or move the keeper to \"microvm\" or \"remote_ssh\""
  in
  let matrix =
    [ (S.Docker, S.Observe), expected_docker_obs
    ; (S.Docker, S.Guest_local), expected_docker_obs
    ; (S.Micro_vm, S.Observe), None
    ; (S.Micro_vm, S.Guest_local), None
    ; (S.Remote_ssh, S.Observe), None
    ; (S.Remote_ssh, S.Guest_local), None
    ]
  in
  check int "3x2 observation_run_rejection matrix" 6 (List.length matrix);
  List.iter
    (fun ((profile, run), expected) ->
      let label =
        Printf.sprintf
          "%s x %s"
          (S.sandbox_profile_to_string profile)
          (S.observation_run_to_string run)
      in
      check (option string) label expected (S.observation_run_rejection profile run))
    matrix
;;

let test_disposable_guest_tree_location_and_strings () =
  List.iter
    (fun (profile, exp_guest, exp_loc, exp_msg) ->
      let name = S.sandbox_profile_to_string profile in
      check bool (name ^ " runs_in_disposable_guest") exp_guest (S.runs_in_disposable_guest profile);
      check bool (name ^ " tree_location") true (S.tree_location_of_profile profile = exp_loc);
      check string (name ^ " backend_unimplemented_message") exp_msg (S.backend_unimplemented_message profile))
    [ ( S.Docker
      , true
      , S.Shared_mount
      , "sandbox_profile=docker has no runtime in this build; the call is refused \
         rather than dispatched to another backend" )
    ; ( S.Micro_vm
      , true
      , S.Endpoint_owned
      , "sandbox_profile=microvm has no runtime in this build; the call is refused \
         rather than dispatched to another backend" )
    ; ( S.Remote_ssh
      , false
      , S.Endpoint_owned
      , "sandbox_profile=remote_ssh has no runtime in this build; the call is refused \
         rather than dispatched to another backend" )
    ];
  (* Case-insensitive & whitespace-trimmed string parsing *)
  check bool "parse NONE" true (S.network_mode_of_string "  NONE \n" = Some S.Network_none);
  check bool "parse Inherit" true (S.network_mode_of_string "Inherit" = Some S.Network_inherit);
  check bool "parse policy" true (S.network_mode_of_string "policy" = Some S.Network_policy);
  check bool "reject unknown network_mode" true (S.network_mode_of_string "host" = None);
  check bool "parse OBSERVE" true (S.observation_run_of_string " OBSERVE " = Some S.Observe);
  check bool "parse guest_local" true (S.observation_run_of_string "Guest_Local" = Some S.Guest_local);
  check bool "reject unknown observation_run" true (S.observation_run_of_string "sandbox" = None)
;;

let () =
  run
    "keeper-sandbox-profile"
    [ ( "policy-matrices"
      , [ test_case "enumerations and TLA+ symbol parity" `Quick test_enumerations_and_tla_symbols
        ; test_case "default network_mode self-consistency" `Quick test_defaults_and_self_consistency
        ; test_case "3x3 network_mode_rejection matrix" `Quick test_network_mode_rejection_matrix
        ; test_case "3x2 observation_run_rejection matrix" `Quick test_observation_run_rejection_matrix
        ; test_case
            "disposable guest, tree location, and string parsing"
            `Quick
            test_disposable_guest_tree_location_and_strings
        ] )
    ]
;;
