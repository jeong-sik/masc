(* RFC-0480 §3.4: every Goal projection source announces to the workspace's
   observer sessions after it drops the planning cache -- the Goal file, the
   verification ledger and the measurement store. The ledger write below
   leaves the Goal itself unchanged, so only the ledger's own announcement can
   reach a reader. Each announcement also names the goals dataset, which the
   Dashboard's planning reads follow (RFC #60285 §3.4). *)

open Alcotest

let with_workspace f =
  let base_path = Masc_test_deps.setup_test_workspace () in
  let previous_fs = Fs_compat.get_fs_opt () in
  let previous_state = Server_auth.For_testing.snapshot_server_state () in
  let previous_hook = Atomic.get Workspace_hooks.on_goal_projection_mutation_fn in
  Fun.protect ~finally:(fun () ->
    Atomic.set Workspace_hooks.on_goal_projection_mutation_fn previous_hook;
    Dashboard_cache.invalidate_all ();
    Masc.Graphql_api.invalidate_planning_cache ~base_path ();
    Server_auth.For_testing.restore_server_state previous_state;
    (match previous_fs with Some fs -> Fs_compat.set_fs fs | None -> Fs_compat.clear_fs ());
    Masc_test_deps.cleanup_test_workspace base_path)
    (fun () -> Eio_main.run (fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.run (fun sw ->
        Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
          ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
          (fun () ->
            let state = Masc.Mcp_server.For_testing.create_state ~base_path in
            Server_auth.For_testing.restore_server_state (Some state);
            let config = Masc.Mcp_server.workspace_config state in
            ignore (Workspace_core.init config ~agent_name:(Some "test"));
            Server_dashboard_http.install_goal_projection_observer ();
            f config))))

let is_change (delivery : Masc.Sse.delivery) =
  match Yojson.Safe.Util.member "type" delivery.Masc.Sse.payload with
  | `String kind -> String.equal kind Masc.Goal_projection_broadcast.changed_event
  | _ -> false

(* An observer session of the workspace, as a terminal reader holds one. Only
   changes made after the call are delivered. *)
let observing ~(config : Masc.Workspace.config) f =
  let session_id = Printf.sprintf "goal-projection-announce-%d" (Unix.getpid ()) in
  let auth = Masc_test_deps.sse_credential "goal-projection-announce" in
  ignore (Masc.Session.McpSessionStore.get_or_create ~id:session_id ());
  match
    Masc.Sse.register ~may_read:(fun _ -> true) ~kind:Observer ~on_disconnect:ignore ~credential:auth session_id ~last_event_id:(Masc.Sse.current_id ())
  with
  | Error error -> fail (Masc.Sse.registration_error_to_string error)
  | Ok (_, stream) ->
    Fun.protect ~finally:(fun () -> Masc.Sse.unregister session_id) (fun () -> f stream)

let is_goals_dataset (delivery : Masc.Sse.delivery) =
  let field name = Yojson.Safe.Util.member name delivery.Masc.Sse.payload in
  match field "type", field "dataset" with
  | `String kind, `String dataset ->
    String.equal kind Masc.Workspace_dataset_event.event_type
    && String.equal dataset
         (Masc.Workspace_dataset_event.dataset_name Masc.Workspace_dataset_event.Goals)
  | _ -> false

(* The projection changes heard, and the goals dataset notices heard. *)
let heard stream =
  let rec drain (changes, goals) =
    match Masc.Sse.take_delivery_nonblocking stream with
    | None -> (changes, goals)
    | Some delivery ->
      drain
        ( (if is_change delivery then changes + 1 else changes),
          if is_goals_dataset delivery then goals + 1 else goals )
  in
  drain (0, 0)

let graphql_planning ~config query =
  let resp =
    Masc.Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request -> fail ("GraphQL planning query returned 400: " ^ resp.body));
  Yojson.Safe.from_string resp.body

let test_every_source_announces_after_dropping_planning () =
  with_workspace @@ fun config ->
  let open Yojson.Safe.Util in
  let full_query =
    {|{
        planning {
          __typename
          ... on PlanningSnapshot {
            goals {
              goalId
              title
              criterionReview { __typename }
              verification {
                __typename
                ... on GoalVerificationRecord {
                  completion { __typename }
                }
              }
            }
            taskBacklog { todo claimed inProgress awaitingVerification done cancelled }
          }
        }
      }|}
  in
  let work_query =
    {|{
        planning {
          __typename
          ... on PlanningSnapshot {
            goals {
              goalId
              title
              criterionReview { __typename }
            }
            taskBacklog { todo claimed inProgress awaitingVerification done cancelled }
          }
        }
      }|}
  in
  let read_snapshot query =
    graphql_planning ~config query |> member "data" |> member "planning"
  in
  observing ~config @@ fun stream ->
  let before_goals = read_snapshot full_query |> member "goals" |> to_list in
  check int "initial planning cache holds 0 goals" 0 (List.length before_goals);
  let goal, _, _ =
    match Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "dashboard")
            ~title:"Announced Goal" ~measure:(Goal_measure_fixture.done_when "1") ~procedure:"goals" () with
    | Ok result -> result
    | Error error -> fail (Goal_store.write_error_to_string error)
  in
  let changes, goals = heard stream in
  check bool "a Goal write announces" true (changes > 0);
  check int "each announcement names the goals dataset once" changes goals;
  let full = read_snapshot full_query in
  let work = read_snapshot work_query in
  let full_goals = full |> member "goals" |> to_list in
  check int "a Goal write drops GraphQL planning cache" 1 (List.length full_goals);
  let full_goal = List.hd full_goals in
  let work_goal = work |> member "goals" |> index 0 in
  check string "Work retains goalId" goal.id (work_goal |> member "goalId" |> to_string);
  check string "Work retains title" goal.title (work_goal |> member "title" |> to_string);
  check bool "Work carries the same criterion state" true
    (member "__typename" (member "criterionReview" full_goal)
     = member "__typename" (member "criterionReview" work_goal));
  check bool "Work carries the same Task counts" true
    (member "taskBacklog" full = member "taskBacklog" work);
  check bool "the full query carries verification" true
    (List.mem_assoc "verification" (to_assoc full_goal));
  check bool "the Work query omits verification" false
    (List.mem_assoc "verification" (to_assoc work_goal));
  check string "initial completion is idle" "GoalCompletionIdle"
    (full_goal |> member "verification" |> member "completion" |> member "__typename" |> to_string);
  (match Goal_verification.mark_proof_pending config ~goal_id:goal.id
           ~criterion:(Goal_store.criterion_of_goal goal) with
   | Ok _ -> ()
   | Error detail -> fail detail);
  check (pair int int) "a ledger write announces once, with one goals notice" (1, 1)
    (heard stream);
  let after_ledger = read_snapshot full_query |> member "goals" |> index 0 in
  check string "a ledger write reflects fresh verification in GraphQL planning" "GoalProofPending"
    (after_ledger |> member "verification" |> member "completion" |> member "__typename" |> to_string);
  (match Goal_measurement.record config ~goal_id:goal.id
           ~criterion_revision:goal.criterion_revision ~observed_value:"1"
           ~evidence:"note:announced" ~actor:(Goal_event_row.Person "dashboard") with
   | Ok _ -> ()
   | Error _ -> fail "measurement was refused");
  (* The store announces its write, and the measured row it queued announces
     again when it reaches the Goal event ledger. *)
  check (pair int int) "a measurement announces from the store and from the ledger" (2, 2)
    (heard stream)

let () =
  run "goal_projection_announce"
    [ ( "sources"
      , [ test_case "every Goal source announces after dropping planning" `Quick
            test_every_source_announces_after_dropping_planning
        ] )
    ]
