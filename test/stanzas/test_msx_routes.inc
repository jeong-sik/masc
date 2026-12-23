; The keys a person presses on the shared MSX machine.
(test
 (name test_msx_routes)
 (modules test_msx_routes)
 (libraries machine_worker_fixture masc.machine_configuration masc_test_deps alcotest yojson bigstringaf unix eio eio_main masc.masc_core masc.msx_lane masc.server))
