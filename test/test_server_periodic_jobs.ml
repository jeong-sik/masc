open Alcotest

(* Lets every fiber that can run do so. The mock clock stands still. *)
let settle () = for _ = 1 to 20 do Eio.Fiber.yield () done

let test_each_job_keeps_its_own_period () =
  Eio_mock.Backend.run (fun () ->
    let clock = Eio_mock.Clock.make () in
    Eio_mock.Clock.set_time clock 0.0;
    let runs = ref [] in
    let note name () = runs := (name, Eio.Time.now clock) :: !runs in
    Masc_test_deps.with_server_switch (fun sw ->
      Server_periodic_jobs.(
        start ~sw ~clock ~label:"test" ~pass_every_s:10.0
          [ each_pass "raises" (fun () ->
              note "raises" ();
              failwith "refused")
          ; each_pass "each pass" (note "each pass")
          ; every 25.0 At_the_first_pass "first pass" (note "first pass")
          ; every 25.0 After_one_period "one period" (note "one period")
          ]);
      for _ = 1 to 6 do
        settle ();
        check bool "a pass is waiting" true (Eio_mock.Clock.try_advance clock)
      done;
      settle ());
    let times name =
      List.rev !runs
      |> List.filter_map (fun (other, at) -> if String.equal name other then Some at else None)
    in
    let passes = [ 10.0; 20.0; 30.0; 40.0; 50.0; 60.0 ] in
    check (list (float 0.0)) "a job that raises runs again" passes (times "raises");
    check (list (float 0.0)) "and the jobs after it run" passes (times "each pass");
    check (list (float 0.0)) "due from the first pass, then after its period" [ 10.0; 40.0 ]
      (times "first pass");
    check (list (float 0.0)) "due only after its period" [ 30.0; 60.0 ] (times "one period"))
;;

let () =
  run "server periodic jobs"
    [ ( "periods"
      , [ test_case "each job keeps its own period" `Quick test_each_job_keeps_its_own_period ] )
    ]
