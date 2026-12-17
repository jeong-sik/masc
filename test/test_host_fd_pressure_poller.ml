open Alcotest

module Poller = Host_fd_pressure_poller

let base_path = Filename.concat (Filename.get_temp_dir_name ()) "masc-fd-pressure-test"

let test_state_file_is_under_the_workspace () =
  check
    string
    "state file path"
    (Filename.concat (Common.masc_dir_from_base_path ~base_path) "masc-host-pressure.state")
    (Poller.state_file_path ~base_path)

let test_compact_offset_is_applied () =
  check
    (option (float 0.000_001))
    "KST compact offset maps to UTC epoch"
    (Some 0.0)
    (Poller.For_testing.parse_state_timestamp "1970-01-01T09:00:00+0900")

let test_invalid_civil_date_is_rejected () =
  check
    (option (float 0.0))
    "invalid civil date"
    None
    (Poller.For_testing.parse_state_timestamp "2026-02-31T12:00:00+0900")

let () =
  run
    "Host_fd_pressure_poller"
    [ ( "state path"
      , [ test_case "state file is under the workspace" `Quick test_state_file_is_under_the_workspace
        ; test_case "compact offset is applied" `Quick test_compact_offset_is_applied
        ; test_case
            "invalid civil date is rejected"
            `Quick
            test_invalid_civil_date_is_rejected
        ] )
    ]
