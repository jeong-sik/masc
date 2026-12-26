(** Docker routing and Execute result scenarios. Missing-image cases verify
    route selection; Docker CLI fixtures execute real subprocesses and verify
    their outputs. These fixtures do not exercise container isolation. *)

let () =
  Alcotest.run "Keeper_sandbox_docker_route"
    (List.concat
       [ Test_keeper_sandbox_docker_route_execute.suites
       ; Test_keeper_sandbox_docker_route_output.suites
       ; Test_keeper_sandbox_docker_route_contract.suites
       ; Test_keeper_sandbox_docker_route_mounts.suites
       ; Test_keeper_sandbox_docker_route_container.suites
       ])
