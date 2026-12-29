open Alcotest

module Tempo = Masc.Tempo

let test_saved_value_changes_published_interval () =
  List.iter
    (fun interval ->
      Masc_test_deps.with_saved_value Env_config_keeper.KeeperKeepalive.interval_sec_env
        (string_of_int interval)
        (fun () ->
          check (float 0.) "the saved interval is published" (float_of_int interval)
            (Tempo.get_tempo ()).current_interval_s))
    [ 600; 317 ]

let () =
  Alcotest.run
    "Tempo"
    [ ( "published interval"
      , [ test_case "follows a saved value" `Quick test_saved_value_changes_published_interval ] )
    ]
