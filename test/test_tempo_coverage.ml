open Alcotest

module Tempo = Masc.Tempo

let test_publishes_the_configured_interval () =
  let tempo = Tempo.get_tempo () in
  check
    (float 0.001)
    "published interval is the Keeper execution interval"
    (float_of_int (Env_config_keeper.KeeperKeepalive.interval_sec ()))
    tempo.Tempo.current_interval_s

let test_saved_value_changes_published_interval () =
  List.iter
    (fun interval ->
      Masc_test_deps.with_saved_value Env_config_keeper.KeeperKeepalive.interval_sec_env
        (string_of_int interval)
        (fun () ->
          check (float 0.) "the saved interval is published" (float_of_int interval)
            (Tempo.get_tempo ()).current_interval_s))
    [ 600; 317 ]

let test_interval_is_usable_as_a_period () =
  let tempo = Tempo.get_tempo () in
  check bool "interval is positive" true (tempo.Tempo.current_interval_s > 0.0)

let () =
  Alcotest.run
    "Tempo"
    [ ( "published interval"
      , [ test_case "follows a saved value" `Quick test_saved_value_changes_published_interval
        ; test_case "is the configured one" `Quick
            test_publishes_the_configured_interval
        ; test_case "is positive" `Quick test_interval_is_usable_as_a_period
        ] )
    ]
