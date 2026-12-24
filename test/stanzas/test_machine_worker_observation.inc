(test
 (name test_machine_worker_observation)
 (modules test_machine_worker_observation)
 (libraries masc.machine_worker_observation masc.machine_observation_packet
  masc.dos_lane ocaml-dos.dosmachine mcp_protocol yojson alcotest))
