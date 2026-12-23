(test
 (name test_dos_lane_image)
 (modules test_dos_lane_image)
 (action (run %{test} --verbose))
 (preprocess (pps ppx_enumerate))
 (libraries alcotest unix yojson masc.masc_core masc.machine_controller_contract masc.machine_pad_laws
  masc.lane_addon_call_context))
