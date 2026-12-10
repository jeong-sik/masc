open Alcotest

module Projection = Server_standalone_lane_projection
module Exact = Masc.Exact_lane_run_registry
module Verification = Masc.Verification_run_registry
module Goal_verification = Masc.Goal_verification_run_registry
module Typesafeai = Masc.Typesafeai_config

let verifier_lane_id = Standalone_lane.to_id Standalone_lane.Verifier

let exact_run ~run_id ~lane ~started_at ~status : Exact.run =
  { run_id
  ; lane
  ; actor = "keeper-test"
  ; started_at
  ; input = Exact.Exact_input (`Assoc [])
  ; status
  ; slot_observations = None
  ; input_availability = Exact.Available
  ; output_availability =
      (match status with
       | Exact.Running -> None
       | Exact.Completed _ | Exact.Completion_persistence_failed _ ->
         Some Exact.Available)
  }
;;

let lane_by_id json lane_id =
  json
  |> Yojson.Safe.Util.member "lanes"
  |> Yojson.Safe.Util.to_list
  |> List.find (fun lane ->
    String.equal
      lane_id
      (lane |> Yojson.Safe.Util.member "lane_id" |> Yojson.Safe.Util.to_string))
;;

(* A finished run that names no slot is not one kind of run. On Board
   Attention a success without a slot is Vendor System One's answer, which
   runs before any slot is bound; a run closed on replay after a restart
   never learned its slot; anything else finished before one was bound. The
   lane says which, and with the slot counts they add up to every finished
   run. *)
let test_runs_without_a_slot_are_split_by_why () =
  let completed ~run_id ~lane ~outcome ~selected_slot =
    exact_run ~run_id ~lane ~started_at:50.
      ~status:(Exact.Completed { origin = Exact.Producer; outcome; elapsed_s = Some 1.; output = `Null; selected_slot; usage = None })
  in
  let restarted = Exact.Failed { code = Exact.server_restarted_code; detail = "orphan" } in
  let provider = Exact.Failed { code = "provider"; detail = "offline" } in
  let exact_runs =
    [ completed ~run_id:"board-slot" ~lane:Exact.Board_attention
        ~outcome:Exact.Succeeded ~selected_slot:(Some "board-primary")
    ; completed ~run_id:"board-jev-1" ~lane:Exact.Board_attention
        ~outcome:Exact.Succeeded ~selected_slot:None
    ; completed ~run_id:"board-jev-2" ~lane:Exact.Board_attention
        ~outcome:Exact.Succeeded ~selected_slot:None
    ; exact_run ~run_id:"board-restart" ~lane:Exact.Board_attention ~started_at:50.
        ~status:(Exact.Completed { origin=Exact.Restart_replay; outcome=restarted; elapsed_s=None;
          output=`Null; selected_slot=None; usage=None })
    ; completed ~run_id:"producer-restart-code" ~lane:Exact.Board_attention
        ~outcome:restarted ~selected_slot:None
    ; completed ~run_id:"board-failed" ~lane:Exact.Board_attention
        ~outcome:provider ~selected_slot:None
    ; completed ~run_id:"board-cancelled" ~lane:Exact.Board_attention
        ~outcome:Exact.Cancelled ~selected_slot:None
    ; exact_run ~run_id:"board-persistence" ~lane:Exact.Board_attention ~started_at:40.
        ~status:
          (Exact.Completion_persistence_failed
             { intended_outcome = Exact.Succeeded
             ; elapsed_s = Some 1.
             ; output = `Null
             ; selected_slot = None
             ; usage = None
             ; failure = { detail = "disk"; state = Exact.Not_persisted }
             })
    ; exact_run ~run_id:"board-running" ~lane:Exact.Board_attention ~started_at:60.
        ~status:Exact.Running
    ; completed ~run_id:"librarian-no-slot" ~lane:Exact.Librarian
        ~outcome:Exact.Succeeded ~selected_slot:None
    ]
  in
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane:(fun lane_id ->
        Projection.Configured
          { bindings = []; admitted_slots = [ lane_id ^ "-primary" ]
          ; cli_slots = []
          ; dropped_slots = []
          ; declared_slots = [ lane_id ^ "-primary" ]
          ; declared_cli_slots = []
          ; admission_error = None
          })
      ~jev_readiness:Typesafeai.Off
      ~exact_runs
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  let int_at lane path =
    List.fold_left (fun json key -> Yojson.Safe.Util.member key json) lane path
    |> Yojson.Safe.Util.to_int
  in
  let board = lane_by_id json "board_attention_exact" in
  let without key = int_at board [ "runs_without_slot"; key ] in
  check int "Vendor System One answered the slotless successes, recorded or not" 3
    (without "vendor_system_one");
  check int "a restart orphan is its own count" 1 (without "server_restarted");
  check int "producer failure code grants no replay origin" 3 (without "no_slot");
  let named =
    board |> Yojson.Safe.Util.member "selected_slots" |> Yojson.Safe.Util.to_list
    |> List.fold_left (fun sum slot -> sum + int_at slot [ "count" ]) 0
  in
  check int "slots and the three counts add up to every finished run"
    (int_at board [ "succeeded_count" ] + int_at board [ "failed_count" ]
     + int_at board [ "cancelled_count" ])
    (named + without "vendor_system_one" + without "server_restarted" + without "no_slot");
  let librarian = lane_by_id json "librarian_exact" in
  check int "a slotless success outside Board Attention is not Vendor System One" 0
    (int_at librarian [ "runs_without_slot"; "vendor_system_one" ]);
  check int "it is counted as naming no slot" 1
    (int_at librarian [ "runs_without_slot"; "no_slot" ])
;;

let test_snapshot_names_every_lane_and_keeps_observed_truth () =
  let exact_runs =
    [ exact_run
        ~run_id:"board-running"
        ~lane:Exact.Board_attention
        ~started_at:100.
        ~status:Exact.Running
    ; exact_run
        ~run_id:"hitl-completed"
        ~lane:Exact.Hitl_auto_judge
        ~started_at:90.
        ~status:
          (Exact.Completed
             { origin = Exact.Producer; outcome = Exact.Succeeded
             ; elapsed_s = Some 4.
             ; output = `Assoc []
             ; selected_slot = Some "hitl-primary"
             ; usage = None
             })
    ; exact_run
        ~run_id:"librarian-failed"
        ~lane:Exact.Librarian
        ~started_at:80.
        ~status:
          (Exact.Completed
             { origin = Exact.Producer; outcome = Exact.Failed { code = "provider"; detail = "offline" }
             ; elapsed_s = Some 8.
             ; output = `Null
             ; selected_slot = Some "librarian-secondary"
             ; usage = None
             })
    ]
  in
  let verification_runs : Verification.run list =
    [ { verification_id = "verify-1"
      ; task_id = "task-1"
      ; producer = "keeper-test"
      ; authority_kind = Verification.Human_operator_kind
      ; authority_actor = "operator"
      ; started_at = 70.
      ; status =
          Verification.Completed
            { outcome = Verification.Approved { reason = "" }
            ; evaluator_runtime = Some "verifier-primary"
            ; elapsed_s = 2.
            ; tools = []
            }
      }
    ]
  in
  let resolve_lane lane_id =
    Projection.Configured
      { bindings = []; admitted_slots = [ lane_id ^ "-primary" ]
      ; cli_slots = []
      ; dropped_slots = []
      ; declared_slots = [ lane_id ^ "-primary" ]
      ; declared_cli_slots = []
      ; admission_error = None
      }
  in
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane
      ~jev_readiness:Typesafeai.Off
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs:[]
  in
  check string "schema" "masc.standalone_llm_lanes.v2"
    (json |> Yojson.Safe.Util.member "schema" |> Yojson.Safe.Util.to_string);
  check bool
    "observation only"
    true
    (json
     |> Yojson.Safe.Util.member "observation_only"
     |> Yojson.Safe.Util.to_bool);
  check int
    "one row for every standalone lane"
    (List.length Standalone_lane.all)
    (json |> Yojson.Safe.Util.member "lanes" |> Yojson.Safe.Util.to_list |> List.length);
  let status lane_id =
    lane_by_id json lane_id
    |> Yojson.Safe.Util.member "status"
    |> Yojson.Safe.Util.to_string
  in
  check string "board running" "running" (status "board_attention_exact");
  check string
    "board consumer purpose"
    "Judges one durable Board candidate for Keeper attention."
    (lane_by_id json "board_attention_exact"
     |> Yojson.Safe.Util.member "purpose"
     |> Yojson.Safe.Util.to_string);
  check string "hitl idle" "idle" (status "hitl_auto_judge");
  check string "librarian degraded" "degraded" (status "librarian_exact");
  check string "verifier idle" "idle" (status verifier_lane_id);
  let hitl_slots =
    lane_by_id json "hitl_auto_judge"
    |> Yojson.Safe.Util.member "selected_slots"
    |> Yojson.Safe.Util.to_list
  in
  match hitl_slots with
  | [ slot ] ->
    check string
      "selected slot"
      "hitl-primary"
      (slot |> Yojson.Safe.Util.member "slot_id" |> Yojson.Safe.Util.to_string);
    check int
      "selected slot count"
      1
      (slot |> Yojson.Safe.Util.member "count" |> Yojson.Safe.Util.to_int)
  | _ -> fail "expected one selected HITL slot"
;;

let test_board_lane_projects_credential_free_jev_readiness () =
  let http_lane =
    Projection.Configured
      { bindings = []; admitted_slots = [ "primary" ]; cli_slots = []; dropped_slots = []
      ; declared_slots = [ "primary" ]; declared_cli_slots = []; admission_error = None }
  in
  let snapshot ?(configuration = http_lane) jev_readiness =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane:(fun _ -> configuration)
      ~jev_readiness
      ~exact_runs:[]
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  let jev readiness =
    lane_by_id (snapshot readiness) "board_attention_exact"
    |> Yojson.Safe.Util.member "jev"
  in
  check string "disabled state" "off"
    (jev Typesafeai.Off
     |> Yojson.Safe.Util.member "state"
     |> Yojson.Safe.Util.to_string);
  let direct : Masc.Typesafeai_client.destination_id =
    { destination_uri = "https://jev.invalid/v1/systemone"; model = "jev-next" }
  in
  let reserve : Masc.Typesafeai_client.destination_id =
    { destination_uri = "https://reserve.invalid/api/v1/systemone"
    ; model = "~typesafe/jev-latest"
    }
  in
  let enabled = jev (Typesafeai.Configured { destinations = [ direct; reserve ] }) in
  check string "configured state" "configured"
    (enabled |> Yojson.Safe.Util.member "state" |> Yojson.Safe.Util.to_string);
  check (list (pair string string)) "armed destinations, in walk order"
    [ direct.destination_uri, direct.model; reserve.destination_uri, reserve.model ]
    (enabled
     |> Yojson.Safe.Util.member "destinations"
     |> Yojson.Safe.Util.to_list
     |> List.map (fun destination ->
       ( Yojson.Safe.Util.(member "destination_uri" destination |> to_string)
       , Yojson.Safe.Util.(member "model" destination |> to_string) )));
  List.iter
    (fun (configuration, expected) ->
       let actual =
         snapshot ~configuration (Typesafeai.Configured { destinations = [ direct ] })
         |> fun json -> lane_by_id json "board_attention_exact"
         |> Yojson.Safe.Util.member "jev"
         |> Yojson.Safe.Util.member "state"
         |> Yojson.Safe.Util.to_string
       in
       check string "readiness follows the resolved transport" expected actual)
    [ (Projection.Configured
         { bindings = []; admitted_slots = []; cli_slots = [ "cli" ]; dropped_slots = []
         ; declared_slots = []; declared_cli_slots = [ "cli" ]; admission_error = None }, "cli_only")
    ; (Projection.Configured
         { bindings = []; admitted_slots = []; cli_slots = []; dropped_slots = []
         ; declared_slots = []; declared_cli_slots = []; admission_error = None }, "lane_unavailable")
    ; Projection.Unconfigured "no lane", "lane_unavailable"
    ; Projection.Registry_unavailable "no registry", "lane_unavailable"
    ];
  check bool "no credential field" false
    (match enabled with
     | `Assoc fields -> List.mem_assoc "api_key" fields
     | _ -> true);
  check bool "JEV belongs only to the Board lane" true
    (match
       lane_by_id (snapshot Typesafeai.Off) "librarian_exact"
       |> Yojson.Safe.Util.member "jev"
     with
     | `Null -> true
     | _ -> false)
;;

(* Lane audit W5+W7: the verifier lane's success means A VERDICT WAS
   PRODUCED — an exhausted evaluator (Not_reviewed) counts as failed — and a
   server-restart orphan has no measured duration and must not
   enter the latency percentile or invent last_terminal_at. *)
let test_no_verdict_is_failed_and_unmeasured_elapsed_skips_p50 () =
  let exact_runs =
    [ exact_run
        ~run_id:"librarian-measured"
        ~lane:Exact.Librarian
        ~started_at:80.
        ~status:
          (Exact.Completed
             { origin = Exact.Producer; outcome = Exact.Failed { code = "provider"; detail = "offline" }
             ; elapsed_s = Some 8.
             ; output = `Null
             ; selected_slot = None
             ; usage = None
             })
    ; exact_run
        ~run_id:"librarian-restart-orphan"
        ~lane:Exact.Librarian
        ~started_at:10.
        ~status:
          (Exact.Completed
             { origin = Exact.Restart_replay; outcome =
                 Exact.Failed { code = "server_restarted"; detail = "orphan" }
             ; elapsed_s = None
             ; output = `Null
             ; selected_slot = None
             ; usage = None
             })
    ]
  in
  let verification_runs : Verification.run list =
    [ { verification_id = "verify-exhausted"
      ; task_id = "task-2"
      ; producer = "keeper-test"
      ; authority_kind = Verification.Human_operator_kind
      ; authority_actor = "operator"
      ; started_at = 70.
      ; status =
          Verification.Completed
            { outcome = Verification.Not_reviewed { gate = "Evaluator_unavailable"; detail = "exhausted" }
            ; evaluator_runtime = None
            ; elapsed_s = 2.
            ; tools = []
            }
      }
    ]
  in
  let resolve_lane lane_id =
    Projection.Configured
      { bindings = []; admitted_slots =
          (if String.equal lane_id "hitl_auto_judge" then [] else [ "slot" ])
      ; cli_slots =
          (if String.equal lane_id "hitl_auto_judge"
           then [ "antigravity_subscription.gemini-3-7-flash-high" ]
           else [])
      ; dropped_slots =
          (if String.equal lane_id "librarian_exact"
           then [ "slot-typo" ]
           else [])
      ; declared_slots =
          (if String.equal lane_id "librarian_exact"
           then [ "slot"; "slot-typo" ]
           else if String.equal lane_id "hitl_auto_judge"
           then []
           else [ "slot" ])
      ; declared_cli_slots =
          (if String.equal lane_id "hitl_auto_judge"
           then [ "antigravity_subscription.gemini-3-7-flash-high"; "cli-backup" ]
           else [])
      ; admission_error = None
      }
  in
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane
      ~jev_readiness:Typesafeai.Off
      ~exact_runs
      ~verification_runs
      ~goal_verification_runs:[]
  in
  let field lane_id name =
    lane_by_id json lane_id |> Yojson.Safe.Util.member name
  in
  check int
    "an exhausted evaluator counts as a lane failure"
    1
    (field verifier_lane_id "failed_count"
     |> Yojson.Safe.Util.to_int);
  check int
    "no verdict means no lane success"
    0
    (field verifier_lane_id "succeeded_count"
     |> Yojson.Safe.Util.to_int);
  check bool
    "p50 comes from measured durations only"
    true
    (match field "librarian_exact" "p50_elapsed_s" with
     | `Float value -> Float.equal value 8.
     | _ -> false);
  (* Lane audit W4: a declared-but-inadmissible slot is visible per lane, so
     "configured single" and "configured double, one dropped" stop looking
     identical on this surface. *)
  check bool
    "dropped slots are surfaced per lane"
    true
    (match field "librarian_exact" "dropped_slots" with
     | `List [ `String "slot-typo" ] -> true
     | _ -> false);
  check bool
    "a lane with nothing dropped says so"
    true
    (match field "hitl_auto_judge" "dropped_slots" with
     | `List [] -> true
     | _ -> false);
  check bool "the declared CLI order survives the observation" true
    (field "hitl_auto_judge" "declared_cli_slots"
     = `List
         [ `String "antigravity_subscription.gemini-3-7-flash-high"
         ; `String "cli-backup"
         ]);
  (* The declared cli suffix is on the wire,
     and a lane whose only slots are cli ones is ready, not degraded. *)
  check bool
    "cli slots are surfaced per lane"
    true
    (match field "hitl_auto_judge" "cli_slots" with
     | `List [ `String "antigravity_subscription.gemini-3-7-flash-high" ] -> true
     | _ -> false);
  check string
    "a cli-only lane is ready"
    "ready"
    (field "hitl_auto_judge" "configuration_state" |> Yojson.Safe.Util.to_string);
  check bool
    "an http-only lane carries an empty cli list"
    true
    (match field "librarian_exact" "cli_slots" with
     | `List [] -> true
     | _ -> false)
;;

let test_latest_terminal_uses_completion_time () =
  let exact_runs =
    [ exact_run
        ~run_id:"started-later-finished-first"
        ~lane:Exact.Librarian
        ~started_at:100.
        ~status:
          (Exact.Completed
             { origin = Exact.Producer; outcome = Exact.Failed { code = "early"; detail = "early" }
             ; elapsed_s = Some 1.
             ; output = `Null
             ; selected_slot = Some "secondary"
             ; usage = None
             })
    ; exact_run
        ~run_id:"started-first-finished-last"
        ~lane:Exact.Librarian
        ~started_at:90.
        ~status:
          (Exact.Completed
             { origin = Exact.Producer; outcome = Exact.Succeeded
             ; elapsed_s = Some 20.
             ; output = `Null
             ; selected_slot = Some "primary"
             ; usage = None
             })
    ]
  in
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:120.
      ~resolve_lane:(fun lane_id ->
        Projection.Configured
          { bindings = []; admitted_slots = [ lane_id ^ "-primary" ]
      ; cli_slots = []
      ; dropped_slots = []
      ; declared_slots = [ lane_id ^ "-primary" ]
      ; declared_cli_slots = []
      ; admission_error = None
      })
      ~jev_readiness:Typesafeai.Off
      ~exact_runs
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  let librarian = lane_by_id json "librarian_exact" in
  check string
    "status follows last completion"
    "idle"
    (librarian |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  check string
    "outcome follows last completion"
    "succeeded"
    (librarian
     |> Yojson.Safe.Util.member "last_outcome"
     |> Yojson.Safe.Util.to_string);
  check (float 0.)
    "terminal timestamp"
    110.
    (librarian
     |> Yojson.Safe.Util.member "last_terminal_at"
    |> Yojson.Safe.Util.to_float)
;;

let test_unmeasured_terminal_uses_observation_anchor_without_inventing_finish () =
  let measured = exact_run ~run_id:"measured" ~lane:Exact.Librarian ~started_at:90.
    ~status:(Exact.Completed { origin=Exact.Producer; outcome=Exact.Succeeded; elapsed_s=Some 20.;
      output=`Null; selected_slot=Some "slot"; usage=None }) in
  (* The original request was already terminal when observation first recorded
     it at 200. That registration cannot be treated as its execution start. *)
  let late = exact_run ~run_id:"z-late-observation" ~lane:Exact.Librarian ~started_at:200.
    ~status:(Exact.Completed { origin=Exact.Producer;
      outcome=Exact.Failed {code="original_failure";detail="retained terminal"}; elapsed_s=None;
      output=`Null; selected_slot=None; usage=None }) in
  let tied = {late with run_id="a-late-observation";
    status=Exact.Completed {origin=Exact.Producer;outcome=Exact.Succeeded;elapsed_s=None;
      output=`Null;selected_slot=None;usage=None}} in
  let project runs = Projection.For_testing.snapshot_json_with ~now:250.
    ~resolve_lane:(fun _ -> Projection.Unconfigured "not configured")
    ~jev_readiness:Typesafeai.Off ~exact_runs:runs
    ~verification_runs:[] ~goal_verification_runs:[]
    |> fun json -> lane_by_id json "librarian_exact" in
  List.iter (fun runs ->
    let row=project runs in
    check (option (float 0.)) "unknown finish stays absent" None
      (match Yojson.Safe.Util.member "last_terminal_at" row with `Null -> None | v -> Some (Yojson.Safe.Util.to_float v));
    check (float 0.) "only measured duration enters latency" 20.
      (Yojson.Safe.Util.member "p50_elapsed_s" row |> Yojson.Safe.Util.to_float);
    check string "equal anchors use original ID, independent of traversal" "failed"
      (Yojson.Safe.Util.member "last_outcome" row |> Yojson.Safe.Util.to_string))
    [[measured;tied;late];[late;tied;measured]]
;;

let test_registry_rows_reach_tui_without_synthetic_duration () =
  let root=Filename.temp_dir "retained-identity-" "" in
  let path=Filename.concat root Exact.storage_filename in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree root) (fun () ->
  let registry=Exact.create ~path () in
  Exact.register_running registry ~run_id:"tui-original" ~lane:Exact.Candle_appraiser
    ~actor:"appraiser" ~started_at:10. ~input:(Exact.Exact_input `Null);
  (match Exact.mark_completed registry ~run_id:"tui-original" ~outcome:Exact.Succeeded
    ~elapsed_s:2. ~selected_slot:None ~output:`Null () with
   | Ok () -> () | Error e -> fail (Exact.completion_error_to_string e));
  Exact.register_running registry ~run_id:"tui-unmeasured-original" ~lane:Exact.Candle_appraiser
    ~actor:"appraiser" ~started_at:20. ~input:(Exact.Exact_input `Null);
  (match Exact.mark_completed_unmeasured registry ~run_id:"tui-unmeasured-original"
    ~outcome:Exact.Succeeded ~selected_slot:None ~output:`Null () with
   | Ok () -> () | Error e -> fail (Exact.completion_error_to_string e));
  (* Reopen the real persisted source. A history read neither resolves a
     builtin route nor borrows an Addon's current installation scope ID. *)
  let registry=Exact.replay path in
  let measured=Exact.get registry ~run_id:"tui-original" |> Option.get in
  let unknown=Exact.get registry ~run_id:"tui-unmeasured-original" |> Option.get in
  let float_opt json = match json with
    | `Null -> None
    | `Float f -> Some f
    | `Int i -> Some (float_of_int i)
    | other -> fail ("expected float or null elapsed_s, got " ^ Yojson.Safe.to_string other) in
  List.iter (fun (run,expected) ->
    let listing=match Projection.For_testing.recent_run_page_json_with
      ~limit:1 ~before:None ~lane:(Some "candle_appraiser") ~run_kind:None ~status:None
      ~exact_runs:[run] ~verification_runs:[] ~goal_verification_runs:[] with
      | Ok page -> page | Error e -> fail e in
    (match Yojson.Safe.Util.(listing |> member "runs" |> to_list) with
     | [row] ->
       check string "retained lane identity is independent of current configuration"
         "candle_appraiser" Yojson.Safe.Util.(row |> member "lane" |> to_string);
       check string "original observation ID reaches the wire" run.run_id
         Yojson.Safe.Util.(row |> member "run_id" |> to_string);
       check (option (float 0.)) "original summary duration" expected
         (float_opt (Yojson.Safe.Util.member "elapsed_s" row))
     | _ -> fail "expected one original summary");
    (match Projection.For_testing.run_detail_json_with ~run_id:run.run_id ~exact_runs:[run]
        ~verification_runs:[] ~goal_verification_runs:[] with
     | Projection.Detail_found detail ->
       let row = Yojson.Safe.Util.member "run" detail in
       check (option (float 0.)) "original detail duration" expected
         (float_opt (Yojson.Safe.Util.member "elapsed_s" row))
     | Projection.Detail_not_found | Projection.Detail_ambiguous -> fail "expected original detail"))
    [measured,Some 2.;unknown,None])
;;

let verifier_tool : Verification.tool_observation =
  { tool_name = "masc_task_get"
  ; input = `Assoc [ "task_id", `String "task-9" ]
  ; disposition = Tool_result.Completed ()
  ; output_excerpt = "{\"status\":\"awaiting_verification\"}"
  ; output_truncated = false
  ; duration_ms = 12.
  ; finished_at = 111.
  }
;;

let task_verification_run ~verification_id ~started_at : Verification.run =
  { verification_id
  ; task_id = "task-9"
  ; producer = "keeper-test"
  ; authority_kind = Verification.System_llm_agent_kind
  ; authority_actor = verifier_lane_id
  ; started_at
  ; status =
      Verification.Completed
        { outcome = Verification.Rejected { reason = "missing proof" }
        ; evaluator_runtime = Some "verifier-primary"
        ; elapsed_s = 3.
        ; tools = [ verifier_tool ]
        }
  }
;;

let goal_verification_run ~run_id ~started_at : Goal_verification.run =
  { run_id
  ; goal_id = "goal-4"
  ; request_id = "proof-request-4"
  ; criterion = Goal_store.Criterion
      { revision = "criterion-4"; title = "Four verified services";
        measure = Goal_measure_fixture.done_when "4"; procedure = "verified services" }
  ; review_kind = Goal_verification.Proof
  ; authority_actor = verifier_lane_id
  ; started_at
  ; status =
      Goal_verification.Completed
        { outcome = Goal_verification.Committed
        ; evaluated_verdict = Some (Goal_verification.Approved { reason = "four verified" })
        ; evaluator_runtime = Some "verifier-secondary"
        ; elapsed_s = 2.
        ; tools = []
        }
  }
;;

let run_page_or_fail result =
  match result with
  | Ok json -> json
  | Error detail -> fail detail
;;

let test_verifier_runs_are_filtered_before_pagination () =
  let busy_exact_runs =
    List.init 20 (fun index ->
      exact_run
        ~run_id:(Printf.sprintf "lib-%02d" index)
        ~lane:Exact.Librarian
        ~started_at:(200. +. Float.of_int index)
        ~status:Exact.Running)
  in
  let task = task_verification_run ~verification_id:"vrf-9" ~started_at:100. in
  let goal = goal_verification_run ~run_id:"goal-run-4" ~started_at:90. in
  let page =
    Projection.For_testing.recent_run_page_json_with
      ~run_kind:None
      ~status:None
      ~limit:1
      ~before:None
      ~lane:(Some verifier_lane_id)
      ~exact_runs:busy_exact_runs
      ~verification_runs:[ task ]
      ~goal_verification_runs:[ goal ]
    |> run_page_or_fail
  in
  check int "total counts only verifier runs" 2
    (page |> Yojson.Safe.Util.member "total" |> Yojson.Safe.Util.to_int);
  check bool "one verifier row leaves another page" true
    (page |> Yojson.Safe.Util.member "has_more" |> Yojson.Safe.Util.to_bool);
  let first =
    page |> Yojson.Safe.Util.member "runs" |> Yojson.Safe.Util.to_list
    |> List.hd
  in
  check string "task review is newest" "vrf-9"
    (first |> Yojson.Safe.Util.member "run_id" |> Yojson.Safe.Util.to_string);
  check string "verdict is visible in the list" "rejected"
    (first |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  check string "subject is visible in the list" "task-9"
    (first |> Yojson.Safe.Util.member "subject_id" |> Yojson.Safe.Util.to_string);
  let next =
    Projection.For_testing.recent_run_page_json_with
      ~run_kind:None
      ~status:None
      ~limit:1
      ~before:(Some (100., "vrf-9"))
      ~lane:(Some verifier_lane_id)
      ~exact_runs:busy_exact_runs
      ~verification_runs:[ task ]
      ~goal_verification_runs:[ goal ]
    |> run_page_or_fail
  in
  let second =
    next |> Yojson.Safe.Util.member "runs" |> Yojson.Safe.Util.to_list
    |> List.hd
  in
  check string "goal review is on the next verifier page" "goal-run-4"
    (second |> Yojson.Safe.Util.member "run_id" |> Yojson.Safe.Util.to_string);
  check string "goal review kind" "goal_verification"
    (second |> Yojson.Safe.Util.member "run_kind" |> Yojson.Safe.Util.to_string)
;;

let test_goal_judgement_metric_does_not_depend_on_replacement_request () =
  List.iter (fun outcome ->
    let base = goal_verification_run ~run_id:"judged-old-request" ~started_at:10. in
    let run = match base.status with
      | Goal_verification.Completed completion ->
        { base with status = Goal_verification.Completed { completion with outcome } }
      | Goal_verification.Running -> fail "fixture must have completed evaluation"
    in
    let snapshot = Projection.For_testing.snapshot_json_with ~now:20.
      ~resolve_lane:(fun _ -> Projection.Unconfigured "fixture")
      ~jev_readiness:Typesafeai.Off
      ~exact_runs:[] ~verification_runs:[] ~goal_verification_runs:[ run ] in
    let lane = lane_by_id snapshot verifier_lane_id in
    check int "produced judgement succeeds independently of application" 1
      (Yojson.Safe.Util.member "succeeded_count" lane |> Yojson.Safe.Util.to_int);
    check int "application deferral does not become evaluator failure" 0
      (Yojson.Safe.Util.member "failed_count" lane |> Yojson.Safe.Util.to_int))
    [ Goal_verification.Deferred { detail = "criterion edited without another request" };
      Goal_verification.Superseded { detail = "criterion edited and requested again" };
      Goal_verification.Raised { detail = "persistence failed after evaluation" } ]
;;

let test_native_kind_filter_preserves_quiet_pages_and_mixed_readers () =
  let exact_runs =
    [ exact_run ~run_id:"native-a" ~lane:Exact.Librarian ~started_at:100.
        ~status:Exact.Running
    ; exact_run ~run_id:"native-b" ~lane:Exact.Board_attention ~started_at:100.
        ~status:Exact.Running
    ]
  in
  let verification_runs =
    List.init 4 (fun index ->
      task_verification_run ~verification_id:(Printf.sprintf "task-%d" index)
        ~started_at:(200. +. float_of_int index))
  in
  let goal_verification_runs =
    List.init 3 (fun index ->
      goal_verification_run ~run_id:(Printf.sprintf "goal-%d" index)
        ~started_at:(300. +. float_of_int index))
  in
  let page ~kind ~before ~lane =
    let kind =
      match kind with
      | None -> Ok None
      | Some value -> Projection.run_kind_of_string value |> Result.map Option.some
    in
    Result.bind kind (fun run_kind ->
      Projection.For_testing.recent_run_page_json_with
        ~limit:1 ~before ~lane ~run_kind ~status:None ~exact_runs ~verification_runs
        ~goal_verification_runs)
  in
  let field name json = Yojson.Safe.Util.member name json in
  let rows json = field "runs" json |> Yojson.Safe.Util.to_list in
  let first json = List.hd (rows json) in
  let id row = field "run_id" row |> Yojson.Safe.Util.to_string in
  let page_one =
    page ~kind:(Some "exact_output") ~before:None ~lane:None |> run_page_or_fail
  in
  check string "newer reviews do not hide the first native run" "native-b"
    (id (first page_one));
  check string "native page keeps its declared wire kind" "exact_output"
    (field "run_kind" (first page_one) |> Yojson.Safe.Util.to_string);
  check int "native retained total excludes both verifier registries" 2
    (field "total" page_one |> Yojson.Safe.Util.to_int);
  check bool "native tail remains pageable" true
    (field "has_more" page_one |> Yojson.Safe.Util.to_bool);
  let cursor =
    field "started_at" (first page_one) |> Yojson.Safe.Util.to_float,
    id (first page_one)
  in
  let page_two =
    page ~kind:(Some "exact_output") ~before:(Some cursor) ~lane:None
    |> run_page_or_fail
  in
  check string "the exact ID breaks a timestamp tie on the next page" "native-a"
    (id (first page_two));
  check int "total remains the whole selected kind across cursor pages" 2
    (field "total" page_two |> Yojson.Safe.Util.to_int);
  check bool "the native page ends without a foreign cursor" false
    (field "has_more" page_two |> Yojson.Safe.Util.to_bool);
  let librarian =
    page ~kind:(Some "exact_output") ~before:None ~lane:(Some "librarian_exact")
    |> run_page_or_fail
  in
  check int "kind and lane filters intersect before total" 1
    (field "total" librarian |> Yojson.Safe.Util.to_int);
  check string "the lane-filtered native run remains reachable" "native-a"
    (id (first librarian));
  List.iter
    (fun (kind, expected_total, newest_id) ->
      let selected = page ~kind:(Some kind) ~before:None ~lane:None |> run_page_or_fail in
      check int (kind ^ " has its own retained total") expected_total
        (field "total" selected |> Yojson.Safe.Util.to_int);
      check string (kind ^ " selects its own newest record") newest_id
        (id (first selected));
      check string (kind ^ " preserves the matching wire kind") kind
        (field "run_kind" (first selected) |> Yojson.Safe.Util.to_string))
    [ "task_verification", 4, "task-3"; "goal_verification", 3, "goal-2" ];
  let mixed = page ~kind:None ~before:None ~lane:None |> run_page_or_fail in
  check int "omitted kind preserves the mixed TUI collection" 9
    (field "total" mixed |> Yojson.Safe.Util.to_int);
  check string "mixed chronology remains unchanged" "goal-2" (id (first mixed));
  List.iter
    (fun kind ->
      match page ~kind:(Some kind) ~before:None ~lane:None with
      | Error detail -> check bool "invalid query has an explicit reason" true (String.length detail > 0)
      | Ok _ -> fail "unknown run kind must not become an empty or mixed success")
    [ ""; "made_up" ]
;;

(* Quotas RFC D13: the now tab reads only the runs still open, across all
   three registries. The filter runs before the cursor page, so an old open
   run is not lost behind newer finished ones. A completion that failed to
   persist has finished. Any status other than [running] is a request error. *)
let test_running_filter_keeps_open_runs_before_pagination () =
  let finished_librarian =
    List.init 5 (fun index ->
      exact_run
        ~run_id:(Printf.sprintf "lib-done-%d" index)
        ~lane:Exact.Librarian
        ~started_at:(500. +. Float.of_int index)
        ~status:
          (Exact.Completed
             { origin = Exact.Producer
             ; outcome = Exact.Succeeded
             ; elapsed_s = Some 1.
             ; output = `Null
             ; selected_slot = Some "librarian-primary"
             ; usage = None
             }))
  in
  let unpersisted =
    exact_run ~run_id:"board-unpersisted" ~lane:Exact.Board_attention ~started_at:400.
      ~status:
        (Exact.Completion_persistence_failed
           { intended_outcome = Exact.Succeeded
           ; elapsed_s = Some 1.
           ; output = `Null
           ; selected_slot = None
           ; usage = None
           ; failure = { detail = "disk"; state = Exact.Not_persisted }
           })
  in
  let open_librarian =
    exact_run ~run_id:"lib-open" ~lane:Exact.Librarian ~started_at:100. ~status:Exact.Running
  in
  let finished_task = task_verification_run ~verification_id:"vrf-done" ~started_at:450. in
  let open_task =
    let base = task_verification_run ~verification_id:"vrf-open" ~started_at:300. in
    { base with status = Verification.Running }
  in
  let finished_goal = goal_verification_run ~run_id:"goal-done" ~started_at:460. in
  let open_goal =
    let base = goal_verification_run ~run_id:"goal-open" ~started_at:200. in
    { base with status = Goal_verification.Running }
  in
  let page ~limit ~before ~lane ~run_kind ~status =
    Projection.For_testing.recent_run_page_json_with
      ~limit ~before ~lane ~run_kind ~status
      ~exact_runs:(open_librarian :: unpersisted :: finished_librarian)
      ~verification_runs:[ finished_task; open_task ]
      ~goal_verification_runs:[ finished_goal; open_goal ]
    |> run_page_or_fail
  in
  let running = Some Projection.Running_only in
  let field name json = Yojson.Safe.Util.member name json in
  let total json = field "total" json |> Yojson.Safe.Util.to_int in
  let has_more json = field "has_more" json |> Yojson.Safe.Util.to_bool in
  let ids json =
    field "runs" json
    |> Yojson.Safe.Util.to_list
    |> List.map (fun row -> field "run_id" row |> Yojson.Safe.Util.to_string)
  in
  let first = page ~limit:1 ~before:None ~lane:None ~run_kind:None ~status:running in
  check int "total counts the three open runs only" 3 (total first);
  check (list string) "the newest open run comes first" [ "vrf-open" ] (ids first);
  check bool "older open runs wait on later pages" true (has_more first);
  let rest =
    page ~limit:200 ~before:(Some (300., "vrf-open")) ~lane:None ~run_kind:None
      ~status:running
  in
  check (list string) "the old open Librarian run is not lost behind finished ones"
    [ "goal-open"; "lib-open" ] (ids rest);
  check bool "the last page ends" false (has_more rest);
  let librarian =
    page ~limit:200 ~before:None ~lane:(Some (Exact.lane_id Exact.Librarian))
      ~run_kind:None ~status:running
  in
  check (list string) "the lane filter joins the status filter" [ "lib-open" ] (ids librarian);
  check int "the lane total counts open runs only" 1 (total librarian);
  let goal =
    page ~limit:200 ~before:None ~lane:None ~run_kind:(Some Projection.Goal_verification)
      ~status:running
  in
  check (list string) "the kind filter joins the status filter" [ "goal-open" ] (ids goal);
  let unfiltered = page ~limit:1 ~before:None ~lane:None ~run_kind:None ~status:None in
  check int "without a status every retained run is listed" 11 (total unfiltered);
  (match Projection.status_filter_of_string "running" with
   | Ok Projection.Running_only -> ()
   | Error detail -> fail detail);
  List.iter
    (fun value ->
      match Projection.status_filter_of_string value with
      | Ok Projection.Running_only ->
        fail (Printf.sprintf "status %S must be a request error" value)
      | Error (_ : string) -> ())
    [ "done"; "Running"; "" ]
;;

let test_verifier_detail_keeps_verdict_reason_and_tools () =
  let task = task_verification_run ~verification_id:"vrf-9" ~started_at:100. in
  match
    Projection.For_testing.run_detail_json_with
      ~run_id:"vrf-9"
      ~exact_runs:[]
      ~verification_runs:[ task ]
      ~goal_verification_runs:[]
  with
  | Projection.Detail_not_found | Projection.Detail_ambiguous ->
    fail "expected one verifier detail"
  | Projection.Detail_found json ->
    let run = Yojson.Safe.Util.member "run" json in
    check string "detail kind" "task_verification"
      (run |> Yojson.Safe.Util.member "run_kind" |> Yojson.Safe.Util.to_string);
    let output = Yojson.Safe.Util.member "output" run in
    check string "verdict reason" "missing proof"
      (output |> Yojson.Safe.Util.member "reason" |> Yojson.Safe.Util.to_string);
    let tools = output |> Yojson.Safe.Util.member "tools" |> Yojson.Safe.Util.to_list in
    check int "one durable tool observation" 1 (List.length tools);
    check string "tool name" "masc_task_get"
      (List.hd tools |> Yojson.Safe.Util.member "tool_name"
       |> Yojson.Safe.Util.to_string)
;;

let check_no_keeper_skill_evidence ~label = function
  | Projection.Detail_not_found | Projection.Detail_ambiguous ->
    fail (label ^ " detail is unavailable")
  | Projection.Detail_found json ->
    check string
      (label ^ " Skill evidence")
      "no_keeper_skills"
      (json
       |> Yojson.Safe.Util.member "run"
       |> Yojson.Safe.Util.member "skill_evidence"
       |> Yojson.Safe.Util.member "state"
       |> Yojson.Safe.Util.to_string)
;;

let test_every_retained_run_kind_projects_skill_evidence () =
  [ Exact.Librarian; Exact.Hitl_auto_judge; Exact.Board_attention; Exact.Candle_appraiser ]
  |> List.iteri (fun index lane ->
    let run_id = Printf.sprintf "exact-skill-%d" index in
    let run = exact_run ~run_id ~lane ~started_at:100. ~status:Exact.Running in
    Projection.For_testing.run_detail_json_with
      ~run_id
      ~exact_runs:[ run ]
      ~verification_runs:[]
      ~goal_verification_runs:[]
    |> check_no_keeper_skill_evidence
         ~label:(Exact.lane_id lane));
  let task = task_verification_run ~verification_id:"task-skill" ~started_at:90. in
  Projection.For_testing.run_detail_json_with
    ~run_id:"task-skill"
    ~exact_runs:[]
    ~verification_runs:[ task ]
    ~goal_verification_runs:[]
  |> check_no_keeper_skill_evidence ~label:"task verification";
  let goal = goal_verification_run ~run_id:"goal-skill" ~started_at:80. in
  Projection.For_testing.run_detail_json_with
    ~run_id:"goal-skill"
    ~exact_runs:[]
    ~verification_runs:[]
    ~goal_verification_runs:[ goal ]
  |> check_no_keeper_skill_evidence ~label:"goal verification"
;;

let test_unknown_lane_and_duplicate_identity_fail_explicitly () =
  (match
     Projection.For_testing.recent_run_page_json_with
      ~run_kind:None
      ~status:None
       ~limit:10
       ~before:None
       ~lane:(Some "invented")
       ~exact_runs:[]
       ~verification_runs:[]
       ~goal_verification_runs:[]
   with
   | Ok _ -> fail "unknown lane must not look empty"
   | Error detail -> check bool "error names unknown lane" true (String.length detail > 0));
  let exact =
    exact_run ~run_id:"collision" ~lane:Exact.Librarian ~started_at:10.
      ~status:Exact.Running
  in
  let goal = goal_verification_run ~run_id:"collision" ~started_at:9. in
  match
    Projection.For_testing.run_detail_json_with
      ~run_id:"collision"
      ~exact_runs:[ exact ]
      ~verification_runs:[]
      ~goal_verification_runs:[ goal ]
  with
  | Projection.Detail_ambiguous -> ()
  | Projection.Detail_found _ | Projection.Detail_not_found ->
    fail "duplicate retained run ids must not pick a registry by precedence"
;;

let test_detail_preserves_outcome_when_original_payloads_are_unavailable () =
  let path =
    Filename.concat (Filename.temp_dir "lane-detail-payload-" "") Exact.storage_filename
  in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
      let registry = Exact.create ~path () in
      let run_id = "source-bound-detail" in
      let detail () =
        let run =
          match Exact.get registry ~run_id with
          | Some run -> run
          | None -> fail "registered run disappeared"
        in
        match
          Projection.For_testing.run_detail_json_with ~run_id
            ~exact_runs:[ run ] ~verification_runs:[] ~goal_verification_runs:[]
        with
        | Projection.Detail_found json -> Yojson.Safe.Util.member "run" json
        | Projection.Detail_not_found | Projection.Detail_ambiguous ->
          fail "registered detail is unavailable"
      in
      let availability name run =
        run |> Yojson.Safe.Util.member "payload_availability"
        |> Yojson.Safe.Util.member name
      in
      let state name run =
        availability name run |> Yojson.Safe.Util.member "state"
        |> Yojson.Safe.Util.to_string
      in
      Exact.register_running registry ~run_id ~lane:Exact.Librarian
        ~actor:"keeper-fixture" ~started_at:10. ~input:(Exact.Exact_input `Null);
      let running = detail () in
      check string "running input was read" "available" (state "input" running);
      check bool "running has no output availability yet" true
        (availability "output" running = `Null);
      (match
         Exact.mark_completed registry ~run_id ~outcome:Exact.Succeeded
           ~elapsed_s:1. ~selected_slot:None ~output:`Null ()
       with
       | Ok () -> ()
       | Error error -> fail (Exact.completion_error_to_string error));
      let completed = detail () in
      check string "JSON null is available output" "available"
        (state "output" completed);
      check bool "the output field retains an explicit JSON null" true
        (match completed with
         | `Assoc fields -> List.assoc_opt "output" fields = Some `Null
         | _ -> false);
      let payload_dir =
        Filename.concat (Filename.concat (Filename.dirname path) Exact.payload_dirname) run_id
      in
      Array.iter
        (fun name -> Sys.remove (Filename.concat payload_dir name))
        (Sys.readdir payload_dir);
      let unread = detail () in
      check string "payload read failure does not change execution outcome"
        "succeeded"
        (unread |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
      List.iter
        (fun (name, code) ->
          check string (name ^ " is explicitly unavailable") "unavailable"
            (state name unread);
          let error = availability name unread |> Yojson.Safe.Util.member "error" in
          check string (name ^ " names its missing payload") code
            (error |> Yojson.Safe.Util.member "code" |> Yojson.Safe.Util.to_string);
          check bool (name ^ " retains a failure explanation") true
            (error |> Yojson.Safe.Util.member "message"
             |> Yojson.Safe.Util.to_string |> String.length |> ( < ) 0))
        [ "input", "missing_registration"; "output", "missing_completion" ])
;;

(* A lane that could not admit is not healthy while it runs.

   An [admission_error] can ride beside a non-empty slot list, and a status
   match that did not read that field left the lane reading [idle] or
   [running] with nothing on the row saying otherwise. The table beside this
   word draws slot names rather than the sentence, so the word is where a
   reader learns the lane is not right. *)
let test_a_lane_that_could_not_admit_reads_degraded () =
  let resolve_lane lane_id =
    Projection.Configured
      { bindings = []; admitted_slots = [ lane_id ^ "-primary" ]
      ; cli_slots = [ lane_id ^ "-cli" ]
      ; dropped_slots = []
      ; declared_slots = [ lane_id ^ "-primary" ]
      ; declared_cli_slots = [ lane_id ^ "-cli" ]
      ; admission_error = Some "requires admitted exact-output slots"
      }
  in
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane
      ~jev_readiness:Typesafeai.Off
      ~exact_runs:[]
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  let status lane =
    lane_by_id json lane
    |> Yojson.Safe.Util.member "status"
    |> Yojson.Safe.Util.to_string
  in
  check string "an admission error is a degraded lane" "degraded"
    (status verifier_lane_id);
  (* And a lane with the same shape and no error keeps the word it had. *)
  let clean_lane lane_id =
    Projection.Configured
      { bindings = []; admitted_slots = [ lane_id ^ "-primary" ]
      ; cli_slots = [ lane_id ^ "-cli" ]
      ; dropped_slots = []
      ; declared_slots = [ lane_id ^ "-primary" ]
      ; declared_cli_slots = [ lane_id ^ "-cli" ]
      ; admission_error = None
      }
  in
  let clean =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane:clean_lane
      ~jev_readiness:Typesafeai.Off
      ~exact_runs:[]
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  check string "a lane with no error is not degraded by this" "no_retained_observation"
    (lane_by_id clean verifier_lane_id
    |> Yojson.Safe.Util.member "status"
    |> Yojson.Safe.Util.to_string)

(* One row per lane, and each row's words come from that lane's own arm. The
   rows used to be a table of lane-name strings kept beside two other tables of
   the same names. *)
let test_every_lane_has_one_row_with_its_own_spec () =
  let json =
    Projection.For_testing.snapshot_json_with
      ~now:110.
      ~resolve_lane:(fun lane_id -> Projection.Unconfigured lane_id)
      ~jev_readiness:Typesafeai.Off
      ~exact_runs:[]
      ~verification_runs:[]
      ~goal_verification_runs:[]
  in
  let rows = json |> Yojson.Safe.Util.member "lanes" |> Yojson.Safe.Util.to_list in
  let text name row = row |> Yojson.Safe.Util.member name |> Yojson.Safe.Util.to_string in
  let required row = row |> Yojson.Safe.Util.member "required" |> Yojson.Safe.Util.to_bool in
  let ids lanes = lanes |> List.map Standalone_lane.to_id |> List.sort String.compare in
  let distinct values = List.length (List.sort_uniq String.compare values) in
  check (list string) "one row per lane, no lane twice" (ids Standalone_lane.all)
    (rows |> List.map (text "lane_id") |> List.sort String.compare);
  check int "every row has its own label" (List.length rows)
    (distinct (List.map (text "label") rows));
  check int "every row has its own purpose" (List.length rows)
    (distinct (List.map (text "purpose") rows));
  check (list string) "Board Attention and HITL Auto Judge are the required lanes"
    (ids [ Standalone_lane.Board_attention; Standalone_lane.Hitl_auto_judge ])
    (rows |> List.filter required |> List.map (text "lane_id") |> List.sort String.compare);
  let flags = List.map required rows in
  check (list bool) "the required lanes are drawn first"
    (List.sort (fun left right -> Bool.compare right left) flags)
    flags

let test_off_lane_keeps_declarations_and_running_observation () =
  let json = Projection.For_testing.snapshot_json_with ~now:100.
    ~resolve_lane:(fun _ -> Projection.Disabled
      {declared_slots=["first";"second"];declared_cli_slots=["cli"]})
    ~jev_readiness:Typesafeai.Off
    ~exact_runs:[exact_run ~run_id:"accepted-before-off" ~lane:Exact.Librarian
      ~started_at:50. ~status:Exact.Running]
    ~verification_runs:[] ~goal_verification_runs:[] in
  let lane = lane_by_id json "librarian_exact" in
  let open Yojson.Safe.Util in
  check string "off is configuration, not missing data" "off" (lane |> member "configuration_state" |> to_string);
  check string "off is visible while accepted work finishes" "off" (lane |> member "status" |> to_string);
  check int "running work remains observed" 1 (lane |> member "running_count" |> to_int);
  check (list string) "candidate order retained" ["first";"second"]
    (lane |> member "declared_slots" |> to_list |> List.map to_string)
;;

let test_slot_history_keeps_original_binding_after_republication () =
  let module E = Agent_core.Exact_output in
  let module O = Masc.Exact_lane_slot_observation in
  let catalog base_url = Printf.sprintf {|[[providers]]
id="fixture"
kind="openai_compat"
capabilities_base="models_only"
base_url="%s"
request_path="/v1/chat/completions"
auth="none"
[[models]]
model_id="model"
provider_name="fixture"
max_context_tokens=8192
max_output_tokens=1024
[[targets]]
id="A"
provider_ref="fixture"
model_id="model"
connect_timeout_s=30.0
body_timeout_s=30.0
|} base_url in
  let snapshot=match E.load_resolver_snapshot
    ~catalog:(E.Full_replacement {source="slot-binding fixture";contents=catalog "https://new.example"}) () with
    | Ok snapshot -> snapshot | Error _ -> fail "fixture catalog rejected" in
  let admitted=match E.admit_target_ref snapshot "A" with
    | Ok admitted -> admitted | Error _ -> fail "fixture target rejected" in
  let observation slot_id outcome start finish =
    let json=`Assoc ["slot_id",`String slot_id;"lane_key",`String "librarian_exact";
      "binding",O.binding_to_yojson (O.Http {provider_id=Some "fixture";model_id="model";
        provider_kind="openai_compat";endpoint="https://old.example/v1/chat/completions"});
      "call_id",`String ("call-"^slot_id);"flow_id",`String "original-flow";
      "visit_ordinal",`Int (if slot_id="A" then 1 else 2);
      "plan_fingerprint",`String (String.make 64 'a');"request_body_sha256",`String (String.make 64 'b');
      "catalog_generation",`String (String.make 64 'c');"catalog_evidence",`String (String.make 64 'd');
      "target_identity",`String (String.make 64 'e');"phase",O.phase_to_yojson Terminal;
      "generation_dispatched",`Bool true;"started_at",`Float start;"finished_at",`Float finish;
      "outcome",O.outcome_to_yojson outcome] in
    match O.of_yojson json with Ok observation -> observation | Error error -> fail error in
  let failed=O.Execution_failed (Masc.Keeper_exact_walk_failure.api_observation
    (E.Provider_response_refused {http_status=429;refusal=E.Rate_limited;retry_after_s=None})) in
  let run=exact_run ~run_id:"original" ~lane:Exact.Librarian ~started_at:1.
    ~status:(Exact.Completed {origin=Producer;outcome=Succeeded;elapsed_s=Some 20.;
      output=`Null;selected_slot=Some "B";usage=None}) in
  let run={run with slot_observations=Some (Ok
    [observation "A" failed 10. 11.;observation "B" Accepted 12. 13.])} in
  let undated=observation "A" (Admission_rejected Preparation_failed) 0. 0.
    |> O.to_yojson |> function
      | `Assoc fields -> O.of_yojson (`Assoc (List.map (fun (key,value) ->
          key,(match key with
            | "started_at" | "finished_at" | "call_id" | "plan_fingerprint" | "request_body_sha256" -> `Null
            | "binding" -> O.binding_to_yojson Http_unobserved
            | "phase" -> O.phase_to_yojson Prepared
            | "generation_dispatched" -> `Bool false
            | _ -> value)) fields))
      | _ -> fail "observation object" in
  let undated=match undated with Ok value -> value | Error error -> fail error in
  let overlapping={run with run_id="slow-admission";started_at=999.;
    slot_observations=Some (Ok [undated])} in
  let addon = match Runtime_schema.addon_lane ~declaration_id:"other-installation" ~output:"grade" with
    | Ok addon -> addon | Error error -> fail error in
  let other_owner={run with run_id="other-owner";
    slot_observations=Some (Ok [O.with_owner (Runtime_schema.Addon addon)
      (observation "A" Accepted 1000. 1001.)])} in
  let current_binding = E.admitted_target_binding admitted in
  let ignored_snapshot = match E.load_resolver_snapshot
    ~catalog:(E.Full_replacement {source="duplicate binding fixture";
      contents=catalog "https://ignored.example"}) () with
    | Ok value -> value | Error _ -> fail "duplicate fixture catalog rejected" in
  let ignored_binding = match E.admit_target_ref ignored_snapshot "A" with
    | Ok value -> E.admitted_target_binding value
    | Error _ -> fail "duplicate fixture target rejected" in
  let rows=Server_exact_slot_projection.slots_json
    ~owner:(Runtime_schema.Builtin Standalone_lane.Librarian)
    ~current_http:["A",current_binding;"A",ignored_binding]
    ~declared_http:["A";"B";"C";"A"] ~declared_cli:["A";"A"]
    ~runs:[other_owner;overlapping;run]
    |> Yojson.Safe.Util.to_list in
  let field=Yojson.Safe.Util.member in
  let a=List.hd rows in
  check string "current binding is the newly published endpoint" "https://new.example/v1/chat/completions"
    (field "endpoint" (field "current_binding" a) |> Yojson.Safe.Util.to_string);
  let original=field "observation" (field "last_failure" a) in
  check string "failed predecessor keeps the old endpoint" "https://old.example/v1/chat/completions"
    (field "binding" original |> Yojson.Safe.Util.to_list |> List.tl |> List.hd
     |> field "endpoint" |> Yojson.Safe.Util.to_string);
  check (float 0.) "slot time is not the whole-run start" 10.
    (field "started_at" original |> Yojson.Safe.Util.to_float);
  check bool "a successful successor cannot make A successful" true (field "last_success" a=`Null);
  check string "known dates are never a claim about unknown failure order" "dated_only"
    (field "ordering_scope" a |> Yojson.Safe.Util.to_string);
  check int "overlapping undated admission remains visible without borrowing run start" 1
    (field "undated_outcomes" a |> Yojson.Safe.Util.to_list |> List.length);
  check bool "no retained observation is explicit" true (field "last_observation" (List.nth rows 2)=`Null);
  check bool "official client never borrows same-name HTTP history" true
    (field "last_observation" (List.nth rows 3)=`Null);
  check int "duplicate declarations retain one row per transport and slot" 4
    (List.length rows);
  let owner = Runtime_schema.Builtin Standalone_lane.Librarian in
  let cli outcome =
    O.cli ~slot_id:"H" ~started_at:None ~finished_at:None
      ~generation_dispatched:false ~outcome |> O.with_owner owner
  in
  let accepted = observation "H" Accepted 20. 21. in
  let first = {run with run_id="a";
    slot_observations=Some (Ok [accepted; cli (Admission_rejected Preparation_failed)])} in
  let last = {run with run_id="z";
    slot_observations=Some (Ok [observation "H" failed 20. 21.; accepted; cli Semantic_rejected])} in
  let rows = Server_exact_slot_projection.slots_json ~owner ~current_http:[]
      ~declared_http:["A";"A"] ~declared_cli:["A";"A"]
      ~runs:[other_owner;first;last]
    |> Yojson.Safe.Util.to_list in
  check (list string) "declarations precede first-seen historical keys"
    ["http:A";"official_client:A";"http:H";"official_client:H"]
    (List.map (fun row ->
       (field "transport" row |> Yojson.Safe.Util.to_string) ^ ":" ^
       (field "slot_id" row |> Yojson.Safe.Util.to_string)) rows);
  let historical = List.nth rows 2 in
  check bool "historical-only keys are not declarations" false
    (field "declared" historical |> Yojson.Safe.Util.to_bool);
  List.iter (fun name ->
    let selected = field name historical in
    check string (name ^ " keeps the run-id tie break") "z"
      (field "run_id" selected |> Yojson.Safe.Util.to_string);
    check string (name ^ " keeps the original observation-index tie break")
      (O.to_yojson accepted |> Yojson.Safe.to_string)
      (field "observation" selected |> Yojson.Safe.to_string))
    ["last_observation";"last_attempt";"last_success"];
  check string "a tied failure remains separate from the later accepted visit" "z"
    (field "last_failure" historical |> field "run_id" |> Yojson.Safe.Util.to_string);
  check (list string) "undated observations keep their original run order"
    ["a";"z"]
    (field "undated_outcomes" (List.nth rows 3) |> Yojson.Safe.Util.to_list
     |> List.map (fun row -> field "run_id" row |> Yojson.Safe.Util.to_string))
;;

(* The registry keeps [max_completed_retained] completed runs per lane, so a
   busy lane cannot evict a quiet one. The snapshot read the newest
   [max_completed_retained] runs of all lanes, so a quiet lane behind that many
   newer runs of another lane showed no retained run (2026-11-12:
   candle_appraiser had 14). This is the only test here that fills the
   process-global registry. The busy lane's runs stay Running: the registry
   sorts its completed runs on every mutation, and 2,000 completions took
   seven seconds. *)
let test_snapshot_counts_a_quiet_lane_behind_a_busy_one () =
  let registry = Exact.global () in
  let register ~run_id ~lane ~started_at =
    Exact.register_running registry ~run_id ~lane ~actor:"keeper-test" ~started_at
      ~input:(Exact.Exact_input (`Assoc []))
  in
  register ~run_id:"quiet" ~lane:Exact.Candle_appraiser ~started_at:1.;
  (match
     Exact.mark_completed registry ~run_id:"quiet" ~outcome:Exact.Succeeded ~elapsed_s:1.
       ~selected_slot:None ~output:`Null ()
   with
   | Ok () -> ()
   | Error _ -> fail "the quiet run's completion was refused");
  for index = 1 to Exact.max_completed_retained do
    register ~run_id:(Printf.sprintf "busy-%d" index) ~lane:Exact.Board_attention
      ~started_at:(float_of_int (index + 1))
  done;
  let retained lane_id =
    lane_by_id (Projection.snapshot_json ()) lane_id
    |> Yojson.Safe.Util.member "retained_run_count"
    |> Yojson.Safe.Util.to_int
  in
  check int "the quiet lane keeps its run" 1 (retained "candle_appraiser");
  check int "the busy lane keeps what the registry retains" Exact.max_completed_retained
    (retained "board_attention_exact")
;;

let () =
  run
    "server standalone lane projection"
    [ ( "snapshot"
      , [ test_case
            "a quiet lane behind a busy lane keeps its retained runs"
            `Quick
            test_snapshot_counts_a_quiet_lane_behind_a_busy_one
        ; test_case
            "Goal judgement metric is independent of replacement request"
            `Quick
            test_goal_judgement_metric_does_not_depend_on_replacement_request
        ; test_case
            "all lanes and observation states"
            `Quick
            test_snapshot_names_every_lane_and_keeps_observed_truth
        ; test_case "off retains declarations and accepted running work" `Quick
            test_off_lane_keeps_declarations_and_running_observation
        ; test_case "slot history preserves binding, phase and per-attempt time" `Quick
            test_slot_history_keeps_original_binding_after_republication
        ; test_case
            "runs without a slot are split by why"
            `Quick
            test_runs_without_a_slot_are_split_by_why
        ; test_case
            "latest terminal is ordered by completion time"
            `Quick
            test_latest_terminal_uses_completion_time
        ; test_case
            "Board lane projects credential-free JEV readiness"
            `Quick
            test_board_lane_projects_credential_free_jev_readiness
        ; test_case "unmeasured original and deterministic terminal selection" `Quick
            test_unmeasured_terminal_uses_observation_anchor_without_inventing_finish
        ; test_case "registry summary and detail reach the TUI decoder" `Quick
            test_registry_rows_reach_tui_without_synthetic_duration
        ; test_case
            "no verdict is failed; unmeasured elapsed skips p50"
            `Quick
            test_no_verdict_is_failed_and_unmeasured_elapsed_skips_p50
        ; test_case
            "verifier runs are filtered before pagination"
            `Quick
            test_verifier_runs_are_filtered_before_pagination
        ; test_case
            "native kind filtering preserves quiet cursor pages and mixed readers"
            `Quick
            test_native_kind_filter_preserves_quiet_pages_and_mixed_readers
        ; test_case
            "the running filter keeps open runs before pagination"
            `Quick
            test_running_filter_keeps_open_runs_before_pagination
        ; test_case
            "verifier detail keeps verdict reason and tools"
            `Quick
            test_verifier_detail_keeps_verdict_reason_and_tools
        ; test_case
            "every retained run kind projects Skill evidence"
            `Quick
            test_every_retained_run_kind_projects_skill_evidence
        ; test_case
            "detail preserves outcome when original payloads are unavailable"
            `Quick
            test_detail_preserves_outcome_when_original_payloads_are_unavailable
        ; test_case
            "unknown lane and duplicate identity fail explicitly"
            `Quick
            test_unknown_lane_and_duplicate_identity_fail_explicitly
        ; test_case
            "a lane that could not admit reads degraded"
            `Quick
            test_a_lane_that_could_not_admit_reads_degraded
        ; test_case
            "every lane has one row with its own spec"
            `Quick
            test_every_lane_has_one_row_with_its_own_spec
        ] )
    ]
;;
