(** [Mutation.confirmGoal]: who may send it, which proof it accepts, and the
    Goal it answers with. *)

open Masc
open Alcotest
open Yojson.Safe.Util

let with_config f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path =
    Filename.temp_dir "masc-graphql-goal-confirmation-" "" |> Unix.realpath
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let config = Workspace_utils.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  f ~config

let new_goal config ~title =
  match
    Goal_store.upsert_goal_with_events config
      ~actor:(Goal_event_row.Person "operator") ~title
      ~measure:(Goal_measure_fixture.done_when "All checks pass")
      ~procedure:"Run the checks" ()
  with
  | Ok (goal, _, _) -> goal
  | Error error -> fail (Goal_store.write_error_to_string error)

let pending_request config ~goal_id =
  match Goal_verification.get_record_authoritative config ~goal_id with
  | Ok
      (Some
        { completion =
            Goal_verification.Proof_pending { request_id; criterion; _ }
        ; _
        }) ->
      (request_id, criterion)
  | Ok (Some _) | Ok None | Error _ -> fail "expected a pending proof request"

(* The verifier's own way in: the request a Keeper or a person makes, then the
   verdict the verifier commits. *)
let prove config (goal : Goal_store.goal) ~run_id =
  let ctx : Tool_workspace.context = { config; agent_name = "planner" } in
  (match
     Masc_test_deps.dispatch_workspace_as_person ctx
       ~name:"masc_goal_transition"
       ~args:
         (`Assoc
           [ ("goal_id", `String goal.id)
           ; ("action", `String "request_complete")
           ])
   with
  | Some result when Tool_result.is_success result -> ()
  | Some result -> fail (Tool_result.message result)
  | None -> fail "masc_goal_transition is not mounted");
  let request_id, criterion = pending_request config ~goal_id:goal.id in
  let result =
    Workspace_goals.commit_verifier_decision ~tool_name:"goal_verifier_commit"
      ~start_time:(Tool_timing.start ()) config ~goal_id:goal.id
      ~request_id ~criterion ~verification_run_id:run_id ~decision:Workspace_goals.Proof_proven
      ~evidence:"The checks passed."
  in
  if not (Tool_result.is_success result) then
    fail (Tool_result.message result);
  request_id

let confirmation ?(alias = "confirmGoal") ~id ~revision ~request_id ~run_id () =
  Printf.sprintf
    {|%s: confirmGoal(input: {
        goalId: %S, criterionRevision: %S, requestId: %S,
        verificationRunId: %S
      }) {
        __typename
        ... on GoalConfirmed {
          goal {
            id
            phase { kind }
            verification {
              ... on GoalVerificationRecord {
                completion { __typename ... on GoalHumanConfirmed { operatorId } }
              }
            }
          }
        }
        ... on GoalConfirmationFailed { detail }
      }|}
    alias id revision request_id run_id

let send ~config ?(caller = Masc_test_deps.operator_caller ()) fields =
  let query = "mutation { " ^ String.concat " " fields ^ " }" in
  let response = Masc_test_graphql.handle_query ~config ~caller ~query () in
  check bool "answers with HTTP 200" true (response.status = `OK);
  Yojson.Safe.from_string response.body

let confirm ~config ?caller ~id ~revision ~request_id ~run_id () =
  send ~config ?caller [ confirmation ~id ~revision ~request_id ~run_id () ]

let errors json = match member "errors" json with `Null -> [] | list -> to_list list
let answer ?(alias = "confirmGoal") json = json |> member "data" |> member alias
let typename json = json |> member "__typename" |> to_string
let completion goal = goal |> member "verification" |> member "completion"
let id_of (goal : Goal_store.goal) = Graphql_node_ref.(encode (Goal goal.id))

let test_only_the_current_proof_is_confirmed () =
  with_config @@ fun ~config ->
  let goal = new_goal config ~title:"Ship it" in
  let id = id_of goal in
  let revision = goal.criterion_revision in
  let refused label json =
    check int (label ^ ": no field error") 0 (List.length (errors json));
    check string label "GoalConfirmationFailed" (typename (answer json))
  in
  refused "a Goal nobody proved"
    (confirm ~config ~id ~revision ~request_id:"r" ~run_id:"v" ());
  let request_id = prove config goal ~run_id:"run-1" in
  refused "another verifier run"
    (confirm ~config ~id ~revision ~request_id ~run_id:"run-2" ());
  refused "another request"
    (confirm ~config ~id ~revision ~request_id:"r" ~run_id:"run-1" ());
  refused "another criterion revision"
    (confirm ~config ~id ~revision:"older" ~request_id ~run_id:"run-1" ());
  let confirmed = confirm ~config ~id ~revision ~request_id ~run_id:"run-1" () in
  check int "no field error" 0 (List.length (errors confirmed));
  check string "the proof is confirmed" "GoalConfirmed"
    (typename (answer confirmed));
  let after = answer confirmed |> member "goal" in
  check string "the same Goal" id (after |> member "id" |> to_string);
  check string "is completed" "COMPLETED"
    (after |> member "phase" |> member "kind" |> to_string);
  check string "and carries its confirmation" "GoalHumanConfirmed"
    (typename (completion after));
  check string "by the signed-in operator" "test-operator"
    (completion after |> member "operatorId" |> to_string);
  check bool "the same confirmation again answers the same" true
    (answer confirmed
     = answer (confirm ~config ~id ~revision ~request_id ~run_id:"run-1" ()))

let test_each_of_two_answers_after_its_own_change () =
  with_config @@ fun ~config ->
  let field alias =
    let goal = new_goal config ~title:alias in
    let request_id = prove config goal ~run_id:alias in
    confirmation ~alias ~id:(id_of goal) ~revision:goal.criterion_revision
      ~request_id ~run_id:alias ()
  in
  let json = send ~config [ field "first"; field "second" ] in
  List.iter
    (fun alias ->
      check string (alias ^ " carries its confirmation") "GoalHumanConfirmed"
        (answer ~alias json |> member "goal" |> completion |> typename))
    [ "first"; "second" ]

let test_who_and_what_it_names () =
  with_config @@ fun ~config ->
  let goal = new_goal config ~title:"Ship it" in
  let request_id = prove config goal ~run_id:"run-1" in
  let send ?caller id =
    confirm ~config ?caller ~id ~revision:goal.criterion_revision ~request_id
      ~run_id:"run-1" ()
  in
  let one_error label json =
    check int label 1 (List.length (errors json));
    check bool (label ^ ": no answer") true (member "data" json = `Null)
  in
  let worker =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  one_error "a worker may not confirm" (send ~caller:worker (id_of goal));
  one_error "a Task's id names no Goal"
    (send Graphql_node_ref.(encode (Task goal.id)));
  one_error "a Goal's domain id is not its id" (send goal.id);
  match Goal_store.find_goal config ~goal_id:goal.id with
  | Goal_store.Goal_found stored ->
      check string "the Goal still waits" "awaiting_confirmation"
        (Goal_phase.to_string stored.phase)
  | Goal_store.Goal_absent | Goal_store.Store_unavailable _ ->
      fail "the Goal cannot be read"

let () =
  run "graphql_goal_confirmation"
    [ ( "confirmGoal"
      , [ test_case "only the current proof is confirmed" `Quick
            test_only_the_current_proof_is_confirmed
        ; test_case "two in one request" `Quick
            test_each_of_two_answers_after_its_own_change
        ; test_case "the caller and the id are checked first" `Quick
            test_who_and_what_it_names
        ] )
    ]
