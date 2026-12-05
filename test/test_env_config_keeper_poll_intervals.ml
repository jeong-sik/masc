(** Pin the {!Env_config_keeper.KeeperPollIntervals} reader. Hardcoded
    timing inside fiber loops becomes operator-visible config when extracted
    into a typed module; its default is in the runtime.toml the build carries,
    which the setting registry's parity test compares with the reader.

    Two properties:

    1. A runtime.toml value reaches the reader.
    2. Floor clamp: a value below the documented minimum (100ms drain)
       cannot push the cadence below it. *)

open Alcotest

module P = Env_config_keeper.KeeperPollIntervals

let approx = float 0.001

(* As the server holds a runtime.toml value: the loader declares the name
   file-owned and stores the value, so the stored value alone feeds the
   reader. *)
let with_file_value name value f =
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.declare_file_owned [ name ];
  Config_boot_overrides.set_typed name (Config_boot_overrides.Float value);
  Fun.protect ~finally:Config_boot_overrides.reset_for_tests f

(* --- 1. The file's value reaches the reader ----------------------------- *)

let test_file_value_drain () =
  with_file_value P.crash_persistence_drain_sec_env 5.5 (fun () ->
    check approx "the file's drain interval reaches the reader"
      5.5 (P.crash_persistence_drain_sec ()))

(* --- 2. Floor clamps prevent pathological values ------------------- *)

let test_drain_floor_clamp () =
  with_file_value P.crash_persistence_drain_sec_env 0.001 (fun () ->
    check approx "drain interval floor (0.1s)"
      0.1 (P.crash_persistence_drain_sec ()))

let () =
  run "env_config_keeper_poll_intervals"
    [
      ( "file value reaches the reader",
        [
          test_case "drain interval" `Quick test_file_value_drain;
        ] );
      ( "floor clamps",
        [
          test_case "drain floor 0.1s" `Quick test_drain_floor_clamp;
        ] );
    ]
