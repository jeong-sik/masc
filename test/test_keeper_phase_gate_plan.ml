module Plan = Masc.Keeper_unified_turn_phase_plan
module K = Keeper_state_machine
open Alcotest

let observe phase =
  Plan.observe ~stopped:(fun _ -> false) ~phase:Fun.id (fun () -> phase)
;;

let check_row plan ~status ~phase ~reason ~executable =
  let fields = Yojson.Safe.Util.to_assoc (Plan.turn_plan_manifest_decision plan) in
  check string "status" status (Plan.turn_plan_manifest_status plan);
  check bool "phase or explicit absence" true (List.assoc_opt "phase" fields = phase);
  check string "reason" reason (Yojson.Safe.Util.to_string (List.assoc "reason" fields));
  check bool "executable" executable (Yojson.Safe.Util.to_bool (List.assoc "executable" fields))
;;

let stop_precedes_phase () =
  let plan =
    Plan.observe ~stopped:Fun.id ~phase:(fun _ -> fail "read phase after stop")
      (fun () -> Some true)
  in
  (match plan with Plan.Supervisor_stopped -> () | _ -> fail "lost stop");
  check_row plan ~status:"cancelled" ~phase:None ~reason:"supervisor_stop" ~executable:false
;;

let one_snapshot () =
  List.iter (fun first ->
    let lookups = ref 0 in
    let lookup () =
      incr lookups;
      if !lookups = 1 then first else Some K.Running
    in
    let plan = Plan.observe ~stopped:(fun _ -> false) ~phase:Fun.id lookup in
    check int "one registry lookup" 1 !lookups;
    match first, plan with
    | None, Plan.Registry_phase_missing ->
      check_row plan ~status:"error" ~phase:(Some `Null) ~reason:"registry_phase_missing"
        ~executable:false
    | Some K.Paused, Plan.Phase_not_executable K.Paused ->
      check_row plan ~status:"skipped" ~phase:(Some (`String "paused"))
        ~reason:"non_executable_phase" ~executable:false
    | _ -> fail "a replacement entry authorized the earlier turn")
    [None; Some K.Paused]
;;

let all_phases () =
  List.iter (fun p ->
    let plan = observe (Some p) in
    let executable = p = K.Running in
    (match plan with
     | Plan.Phase_executable observed when executable && observed = p -> ()
     | Plan.Phase_not_executable observed when not executable && observed = p -> ()
     | _ -> failf "unexpected plan for %s" (K.phase_to_string p));
    check_row plan ~status:(if executable then "ok" else "skipped")
      ~phase:(Some (`String (K.phase_to_string p)))
      ~reason:(if executable then "executable_phase" else "non_executable_phase") ~executable)
    K.all_phases
;;

let () =
  run "keeper phase gate plan"
    [ "entry",
      [ test_case "stop preempts phase" `Quick stop_precedes_phase
      ; test_case "one registry owner" `Quick one_snapshot
      ; test_case "manifest and dispatch agree on every phase" `Quick all_phases
      ] ]
;;
