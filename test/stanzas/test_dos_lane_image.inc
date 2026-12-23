(test
 (name test_dos_lane_image)
 (modules test_dos_lane_image)
 (action (run %{test} --verbose))
 (preprocess (pps ppx_deriving_yojson))
 (libraries alcotest unix eio ocaml-dos.dosmachine ocaml-dos.cpu86core ocaml-dos.core-identity yojson
  masc.time_compat masc.masc_random_id masc.machine_pcm masc.machine_live_publication masc.machine_configuration
  masc.machine_checkpoint masc.machine_pad_laws masc.dos_save_laws masc.fs_compat masc.machine_action_feed))
