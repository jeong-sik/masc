(** Mission and shell defaults preserve their compute timeouts. The light
    shell has a strictly shorter timeout than the full shell. *)

open Alcotest

module D = Env_config_runtime.Dashboard

let approx = float 0.001

(* --- 1. Defaults pin the pre-extraction literals --- *)

let test_default_mission () =
  check approx
    "briefing_timeout_sec default (was inline 25.0)"
    25.0 D.briefing_timeout_sec

let test_default_shell () =
  check approx
    "shell_timeout_sec default (was inline 16.0)"
    16.0 D.shell_timeout_sec

let test_default_shell_light () =
  check approx
    "shell_light_timeout_sec default (was inline 8.0)"
    8.0 D.shell_light_timeout_sec

let test_shell_light_strictly_less_than_full () =
  check bool
    "shell_light must strictly precede shell_full (else split-budget \
     signal becomes meaningless)"
    true
    (D.shell_light_timeout_sec < D.shell_timeout_sec)

let () =
  run "env_config_dashboard_compute_timeouts"
    [
      ( "defaults preserve pre-extraction literals",
        [
          test_case "mission = 25.0" `Quick test_default_mission;
          test_case "shell = 16.0" `Quick test_default_shell;
          test_case "shell_light = 8.0" `Quick test_default_shell_light;
        ] );
      ( "light < full ordering",
        [
          test_case "shell_light < shell" `Quick
            test_shell_light_strictly_less_than_full;
        ] );
    ]
