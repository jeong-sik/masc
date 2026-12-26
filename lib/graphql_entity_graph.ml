module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)
open Graphql_goal_activity

(* ------------------------------------------------------------------------- *)
(* Mutually recursive entity graph (Goal <-> Task <-> VerificationRun)       *)
(* ------------------------------------------------------------------------- *)

type entity_graph_types = {
  eg_goal : (Graphql_request_context.live_ctx, string, Goal_store.goal) Graphql_nodes.node_entry;
  eg_task : (Graphql_request_context.live_ctx, string, Masc_domain.task) Graphql_nodes.node_entry;
  eg_task_connection_typ :
    (Graphql_request_context.ctx, Masc_domain.task Graphql_relay_connection.connection option) Schema.typ;
  eg_verification_run :
    (Graphql_request_context.live_ctx, string, Verification_run_registry.run) Graphql_nodes.node_entry;
  eg_goal_verification_review_run :
    (Graphql_request_context.live_ctx, string, Goal_verification_run_registry.run) Graphql_nodes.node_entry;
  eg_verification_run_result_typ :
    (Graphql_request_context.ctx, [ `VerificationRunResult ]) Schema.abstract_typ;
  wrap_verification_run_result :
    Verification_run_registry.run option ->
    (Graphql_request_context.ctx, [ `VerificationRunResult ]) Schema.abstract_value;
  eg_keeper_roster_page_typ : Graphql_request_context.ctx Graphql_keepers.roster_page_typ;
  eg_keeper :
    (Graphql_request_context.live_ctx, Keeper_id.Keeper_name.t, Graphql_keepers.keeper) Graphql_nodes.node_entry;
}

(* The Keeper an edge names, or null when the roster lists none of that name.
   The edge asks what [Query.keepers] asks and fails as it fails. *)
let read_keeper_edge
    (eg_keeper :
      (Graphql_request_context.live_ctx, Keeper_id.Keeper_name.t, Graphql_keepers.keeper) Graphql_nodes.node_entry)
    ctx keeper_name =
  match eg_keeper.Graphql_nodes.authorize ctx with
  | Error error -> Error error
  | Ok live ->
      (match Keeper_id.Keeper_name.of_string keeper_name with
       | Error (_ : string) -> Ok None
       | Ok name ->
           Result.bind (Graphql_request_context.consume_entity_edge_budget live 1) (fun () ->
               Graphql_node_ref.answer_one (eg_keeper.Graphql_nodes.load live name)))

(* The two fields that name who holds a Task. A holder can be a caller that is
   no Keeper, and a Keeper can be deleted: the edge is null then, and
   [assigneeName] still gives the name. *)
let task_assignee_fields
    (eg_keeper :
      (Graphql_request_context.live_ctx, Keeper_id.Keeper_name.t, Graphql_keepers.keeper) Graphql_nodes.node_entry)
    assignee_of =
  [ Schema.io_field "assignee"
      ~doc:
        "The Keeper that holds the Task. Null when the roster lists no Keeper \
         named assigneeName."
      ~typ:eg_keeper.Graphql_nodes.typ
      ~args:Arg.[]
      ~resolve:(fun info view ->
        read_keeper_edge eg_keeper info.ctx (assignee_of view))
  ; Schema.field "assigneeName"
      ~typ:(Schema.non_null Schema.string)
      ~args:Arg.[]
      ~resolve:(fun _ view -> assignee_of view)
  ]

(* Goal, Task, TaskConnection, VerificationRun and GoalVerificationReviewRun
   fields are defined inside this [Schema.fix] block so their cross-entity
   edges can reference one another without cycles. A proof verdict names the
   review run that produced it, and that run names its Goal, so the verdict
   types and the completion states that hold them are built here too. *)
let entity_graph : entity_graph_types =
  Schema.fix (fun recurse ->
      let task_claimed_typ =
        recurse.obj "TaskClaimed" ~fields:(fun self ->
            task_assignee_fields self.eg_keeper
              (fun (v : Graphql_task_fields.task_claimed_view) -> v.Graphql_task_fields.tc_assignee)
            @
            [ Schema.field "claimedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_claimed_view) -> v.Graphql_task_fields.tc_claimed_at)
            ])
      in
      let task_in_progress_typ =
        recurse.obj "TaskInProgress" ~fields:(fun self ->
            task_assignee_fields self.eg_keeper
              (fun (v : Graphql_task_fields.task_in_progress_view) -> v.Graphql_task_fields.tip_assignee)
            @
            [ Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_in_progress_view) ->
                  v.Graphql_task_fields.tip_started_at)
            ])
      in
      let task_done_typ =
        recurse.obj "TaskDone" ~fields:(fun self ->
            task_assignee_fields self.eg_keeper
              (fun (v : Graphql_task_fields.task_done_view) -> v.Graphql_task_fields.td_assignee)
            @
            [ Schema.field "completedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_done_view) -> v.Graphql_task_fields.td_completed_at)
            ; Schema.field "notes"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_done_view) -> v.Graphql_task_fields.td_notes)
            ])
      in
      let task_awaiting_verification_typ =
        recurse.obj "TaskAwaitingVerification" ~fields:(fun self ->
            task_assignee_fields self.eg_keeper
              (fun (v : Graphql_task_fields.task_awaiting_verification_view) -> v.Graphql_task_fields.tav_assignee)
            @
            [ Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_awaiting_verification_view) ->
                  v.Graphql_task_fields.tav_started_at)
            ; Schema.field "submittedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_awaiting_verification_view) ->
                  v.Graphql_task_fields.tav_submitted_at)
            ; Schema.field "verificationId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_task_fields.task_awaiting_verification_view) ->
                  v.Graphql_task_fields.tav_verification_id)
            ; Schema.io_field "verificationRun"
                ~typ:(Schema.non_null self.eg_verification_run_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (v : Graphql_task_fields.task_awaiting_verification_view) ->
                  match
                    self.eg_verification_run.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Graphql_request_context.consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           Result.map self.wrap_verification_run_result
                             (Graphql_node_ref.answer_one
                                (self.eg_verification_run.Graphql_nodes.load live
                                   v.Graphql_task_fields.tav_verification_id))))
            ])
      in
      let lifecycle_as_claimed =
        Schema.add_type Graphql_task_fields.task_lifecycle_typ task_claimed_typ
      in
      let lifecycle_as_in_progress =
        Schema.add_type Graphql_task_fields.task_lifecycle_typ task_in_progress_typ
      in
      let lifecycle_as_done =
        Schema.add_type Graphql_task_fields.task_lifecycle_typ task_done_typ
      in
      let lifecycle_as_awaiting_verification =
        Schema.add_type Graphql_task_fields.task_lifecycle_typ task_awaiting_verification_typ
      in
      let wrap_task_lifecycle = function
        | Masc_domain.Todo -> Graphql_task_fields.lifecycle_as_todo ()
        | Masc_domain.Claimed { assignee; claimed_at } ->
            lifecycle_as_claimed
              { Graphql_task_fields.tc_assignee = assignee; tc_claimed_at = claimed_at }
        | Masc_domain.InProgress { assignee; started_at } ->
            lifecycle_as_in_progress
              { Graphql_task_fields.tip_assignee = assignee; tip_started_at = started_at }
        | Masc_domain.AwaitingVerification
            { assignee; started_at; submitted_at; verification_id } ->
            lifecycle_as_awaiting_verification
              {
                Graphql_task_fields.tav_assignee = assignee;
                tav_started_at = started_at;
                tav_submitted_at = submitted_at;
                tav_verification_id = verification_id;
              }
        | Masc_domain.Done { assignee; completed_at; notes } ->
            lifecycle_as_done
              {
                Graphql_task_fields.td_assignee = assignee;
                td_completed_at = completed_at;
                td_notes = notes;
              }
        | Masc_domain.Cancelled { cancelled_by; cancelled_at; reason } ->
            Graphql_task_fields.lifecycle_as_cancelled
              {
                Graphql_task_fields.tcan_cancelled_by = cancelled_by;
                tcan_cancelled_at = cancelled_at;
                tcan_reason = reason;
              }
      in
      let eg_task_typ =
        recurse.obj
          (Graphql_node_ref.type_name Graphql_node_ref.Task_node)
          ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  Graphql_node_ref.encode (Graphql_node_ref.Task t.id))
            ; Schema.field "taskId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.id)
            ; Schema.field "title"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.title)
            ; Schema.field "description"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.description)
            ; Schema.field "priority"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.priority)
            ; Schema.field "createdAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.created_at)
            ; Schema.field "lastTransitionAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  Masc_domain.task_last_transition_at t)
            ; Schema.io_field "goalId"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Graphql_request_context.load_task_goal_map_memoized live
                  |> Result.map (fun task_goal_map ->
                         match
                           Workspace_goal_index.goals_for_task
                             task_goal_map ~task_id:t.id
                         with
                         | goal_id :: _ -> Some goal_id
                         | [] -> None)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.field "lifecycle"
                ~typ:(Schema.non_null Graphql_task_fields.task_lifecycle_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  wrap_task_lifecycle t.task_status)
            ; Schema.field "contract"
                ~typ:Graphql_task_fields.task_contract_typ
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.contract)
            ; Schema.io_field "goal"
                ~typ:self.eg_goal.Graphql_nodes.typ
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  match
                    self.eg_goal.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Graphql_request_context.consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           (match Graphql_request_context.load_task_goal_map_memoized live with
                            | Error detail -> Error (Gql_field_error.Failed detail)
                            | Ok task_goal_map ->
                                (match
                                   Workspace_goal_index.goals_for_task
                                     task_goal_map ~task_id:t.id
                                 with
                                 | [] -> Ok None
                                 | goal_id :: _ ->
                                     Graphql_node_ref.answer_one
                                       (self.eg_goal.Graphql_nodes.load live goal_id)))))
            ; Schema.io_field "unansweredRejection"
                ~typ:Graphql_task_fields.task_unanswered_rejection_typ
                ~args:Arg.[]
                ~resolve:(fun info (t : Masc_domain.task) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Graphql_request_context.load_tasks_memoized live
                  |> Result.map (fun mt ->
                         StringMap.find_opt t.id mt.Graphql_goal_ledgers.mt_unanswered_by_task_id)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.field "flawRejections"
                ~doc:
                  "The Task's committed rejections that named flaws, oldest \
                   first."
                ~typ:
                  (Schema.non_null
                     (Schema.list (Schema.non_null Graphql_task_fields.task_flaw_rejection_typ)))
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) -> t.flaw_rejections)
            ; Schema.field "handoff"
                ~typ:Graphql_task_fields.task_handoff_typ
                ~args:Arg.[]
                ~resolve:(fun _ (t : Masc_domain.task) ->
                  Option.map Graphql_task_fields.wrap_task_handoff t.handoff_context)
              (* Every field that returns a Task has checked CanReadState.
                 The history needs no more than that, so this field checks
                 no permission of its own. *)
            ; Schema.io_field "history"
                ~doc:
                  "This Task's claims, transitions, links and completion \
                   verdicts, newest first."
                ~typ:(Schema.non_null Graphql_connections.task_history_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:(Arg.non_null Arg.int)
                    ; Arg.arg "after" ~typ:Arg.string
                    ]
                ~resolve:(fun info (t : Masc_domain.task) first after ->
                  let live = Graphql_request_context.require_live info.ctx in
                  (* Charged by the size asked for, before the read. A list
                     of Tasks resolves this field once per Task even after
                     one of them failed, and each read goes through the
                     Task ledger. *)
                  Result.bind (Graphql_request_context.consume_entity_edge_budget live first)
                    (fun () ->
                      Domain_pool_ref.submit_io_or_inline
                        ~name:"Graphql_api.Task.history" (fun () ->
                          Graphql_task_history.read
                            ~config:live.Graphql_request_context.workspace_config ~task_id:t.id ~first
                            ~after)
                      |> Result.map_error Gql_field_error.failed))
            ])
      in
      let task_edge_typ =
        recurse.obj "TaskEdge" ~fields:(fun self ->
            Graphql_relay_fields.edge_fields self.eg_task.Graphql_nodes.typ)
      in
      let eg_task_connection_typ =
        recurse.obj "TaskConnection" ~fields:(fun _self ->
            Graphql_relay_fields.counted_fields ~edge_typ:task_edge_typ
              ~page_info_typ:Graphql_connections.page_info_typ ~total_count_doc:"Count of tasks in this backlog snapshot." ())
      in
      let eg_goal_verification_review_run_typ =
        recurse.obj
          (Graphql_node_ref.type_name Graphql_node_ref.Goal_verification_review_run_node)
          ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  Graphql_node_ref.encode
                    (Graphql_node_ref.Goal_verification_review_run r.run_id))
            ; Schema.field "runId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.run_id)
            ; Schema.field "goalId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.goal_id)
            ; Schema.field "requestId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.request_id)
            ; Schema.field "criterion"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_criterion_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.criterion)
            ; Schema.field "reviewKind"
                ~typ:(Schema.non_null Graphql_verification_runs.goal_verification_review_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  Graphql_verification_runs.goal_verification_review_kind_of r.review_kind)
            ; Schema.field "authorityActor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.authority_actor)
            ; Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.float)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Goal_verification_run_registry.run) ->
                  r.started_at)
            ; Schema.field "state"
                ~typ:(Schema.non_null Graphql_verification_runs.goal_verification_run_state_typ)
                ~args:Arg.[]
                ~resolve:(fun info (r : Goal_verification_run_registry.run) ->
                  match r.status with
                  | Goal_verification_run_registry.Running ->
                      Graphql_verification_runs.gvr_state_as_running ()
                  | Goal_verification_run_registry.Completed
                      { outcome; evaluated_verdict; evaluator_runtime;
                        elapsed_s; tools } ->
                      let live = Graphql_request_context.require_live info.ctx in
                      (* The verifier of a Goal may read the folder of every
                         Keeper, so its calls belong to no one Keeper.
                         [laneRun] asks [CanAdmin] for the same calls. *)
                      let words_readable =
                        Result.is_ok
                          (Auth_gate.holds live.Graphql_request_context.caller
                             Masc_domain.CanAdmin)
                      in
                      Graphql_verification_runs.gvr_state_as_completed
                        {
                          Graphql_verification_runs.gvr_outcome = outcome;
                          gvr_evaluated_verdict = evaluated_verdict;
                          gvr_evaluator_runtime = evaluator_runtime;
                          gvr_elapsed_seconds = elapsed_s;
                          gvr_tools =
                            Graphql_verification_runs.tool_calls ~words_readable
                              tools;
                        })
            ; Schema.io_field "goal"
                ~typ:self.eg_goal.Graphql_nodes.typ
                ~args:Arg.[]
                ~resolve:(fun info (r : Goal_verification_run_registry.run) ->
                  match
                    self.eg_goal.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Graphql_request_context.consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           Graphql_node_ref.answer_one
                             (self.eg_goal.Graphql_nodes.load live r.goal_id)))
            ])
      in
      let goal_verification_review_run_as_result =
        Schema.add_type Graphql_verification_runs.goal_verification_review_run_result_typ
          eg_goal_verification_review_run_typ
      in
      let wrap_goal_verification_review_run_result = function
        | Some run -> goal_verification_review_run_as_result run
        | None ->
            Graphql_verification_runs.goal_verification_review_run_unavailable_as_result Graphql_verification_runs.Vru_absent
      in
      let goal_verification_review_run_connection_typ =
        Graphql_connections.make_connection_typ ~prefix:"GoalVerificationReviewRun"
          ~total_count_doc:Graphql_verification_runs.goal_verification_review_run_total_count_doc
          eg_goal_verification_review_run_typ
      in
      let goal_proof_verdict_typ =
        recurse.obj "GoalProofVerdict"
          ~fields:(fun self ->
            [ Schema.field "requestId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.request_id)
            ; Schema.field "criterion"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_criterion_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.criterion)
            ; Schema.field "verificationRunId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  v.verification_run_id)
            ; Schema.io_field "verificationRun"
                ~doc:
                  "The review run that produced this verdict, while the \
                   verification-run registry holds it, as an unavailable \
                   member once retention has dropped the run or, after a \
                   restart, until the verifier publishes it again."
                ~typ:(Schema.non_null Graphql_verification_runs.goal_verification_review_run_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (v : Goal_verification.verdict) ->
                  match
                    self.eg_goal_verification_review_run.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Graphql_request_context.consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           Result.map wrap_goal_verification_review_run_result
                             (Graphql_node_ref.answer_one
                                (self.eg_goal_verification_review_run.Graphql_nodes.load live
                                   v.verification_run_id))))
            ; Schema.field "authorityKind"
                ~typ:(Schema.non_null Graphql_goal_fields.completion_authority_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  match v.authority with
                  | Masc_domain.System_llm_agent _ -> Graphql_goal_fields.Ak_system_llm_agent
                  | Masc_domain.Human_operator _ -> Graphql_goal_fields.Ak_human_operator)
            ; Schema.field "actor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  match v.authority with
                  | Masc_domain.System_llm_agent { agent_run_id } -> agent_run_id
                  | Masc_domain.Human_operator { operator_id } -> operator_id)
            ; Schema.field "evidence"
                ~typ:(Schema.non_null Graphql_evidence_references.evidence_reference_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) ->
                  Graphql_evidence_references.wrap_evidence_reference
                    (Graphql_evidence_references.evidence_reference_or_unresolvable v.evidence))
            ; Schema.field "recordedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Goal_verification.verdict) -> v.recorded_at)
            ])
      in
      let goal_proof_proven_typ =
        Schema.obj "GoalProofProven"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_proven_view) -> p.Graphql_goal_ledgers.verdict)
            ; Schema.field "timing"
                ~typ:Graphql_goal_fields.goal_confirmation_timing_typ
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_proven_view) ->
              Option.map Graphql_goal_fields.timing_as_goal_confirmation_timing p.Graphql_goal_ledgers.timing)
            ]
      in
      let goal_proof_refuted_typ =
        Schema.obj "GoalProofRefuted"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_refuted_view) -> p.Graphql_goal_ledgers.verdict)
            ; Schema.field "reason"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_refuted_view) -> p.Graphql_goal_ledgers.reason)
            ]
      in
      let goal_human_confirmed_typ =
        Schema.obj "GoalHumanConfirmed"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.verdict)
            ; Schema.field "operatorId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.operator_id)
            ; Schema.field "confirmedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.confirmed_at)
            ; Schema.field "timing"
                ~typ:Graphql_goal_fields.goal_confirmation_timing_typ
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) ->
              Option.map Graphql_goal_fields.timing_as_goal_confirmation_timing p.Graphql_goal_ledgers.timing)
            ]
      in
      let goal_historical_proof_proven_typ =
        Schema.obj "GoalHistoricalProofProven"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.proof_proven_view) -> p.Graphql_goal_ledgers.verdict)
            ]
      in
      let goal_historical_human_confirmed_typ =
        Schema.obj "GoalHistoricalHumanConfirmed"
          ~fields:
            [ Schema.field "verdict"
                ~typ:(Schema.non_null goal_proof_verdict_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.verdict)
            ; Schema.field "operatorId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.operator_id)
            ; Schema.field "confirmedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (p : Graphql_goal_ledgers.human_confirmed_view) -> p.Graphql_goal_ledgers.confirmed_at)
            ]
      in
      let hist_as_proven =
        Schema.add_type Graphql_goal_fields.goal_historical_completion_typ
          goal_historical_proof_proven_typ
      in
      let hist_as_refuted =
        Schema.add_type Graphql_goal_fields.goal_historical_completion_typ goal_proof_refuted_typ
      in
      let hist_as_confirmed =
        Schema.add_type Graphql_goal_fields.goal_historical_completion_typ
          goal_historical_human_confirmed_typ
      in
      let wrap_historical_completion = function
        | Goal_verification.Completion_idle -> None
        | Goal_verification.Proof_pending { requested_at; request_id; criterion } ->
            Some (Graphql_goal_fields.hist_as_pending { Graphql_goal_ledgers.request_id; requested_at; criterion })
        | Goal_verification.Proof_proven verdict ->
            Some (hist_as_proven { verdict; Graphql_goal_ledgers.timing = None })
        | Goal_verification.Proof_refuted verdict ->
            let reason =
              match verdict.outcome with
              | Goal_verification.Refuted { reason } -> Some reason
              | Goal_verification.Proven -> None
            in
            Some (hist_as_refuted { Graphql_goal_ledgers.verdict; reason })
        | Goal_verification.Human_confirmed (verdict, confirmation) ->
            Some
              (hist_as_confirmed
                 {
                   verdict;
                   Graphql_goal_ledgers.operator_id = confirmation.operator_id;
                   Graphql_goal_ledgers.confirmed_at = confirmation.confirmed_at;
                   Graphql_goal_ledgers.timing = None;
                 })
      in
      let goal_stale_criterion_typ =
        Schema.obj "GoalStaleCriterion"
          ~fields:
            [ Schema.field "historicalCompletion"
                ~typ:Graphql_goal_fields.goal_historical_completion_typ
                ~args:Arg.[]
                ~resolve:(fun _ (c : Goal_verification.completion_state) ->
                  wrap_historical_completion c)
            ]
      in
      let comp_as_proven =
        Schema.add_type Graphql_goal_fields.goal_completion_state_typ goal_proof_proven_typ
      in
      let comp_as_refuted =
        Schema.add_type Graphql_goal_fields.goal_completion_state_typ goal_proof_refuted_typ
      in
      let comp_as_confirmed =
        Schema.add_type Graphql_goal_fields.goal_completion_state_typ goal_human_confirmed_typ
      in
      let comp_as_stale =
        Schema.add_type Graphql_goal_fields.goal_completion_state_typ goal_stale_criterion_typ
      in
      let wrap_completion_state ~(goal : Goal_store.goal)
          (record : Goal_verification.record) =
        match Goal_verification.relation_for_goal ~goal record with
        | Goal_verification.Stale_criterion -> comp_as_stale record.completion
        | Goal_verification.Current ->
            (match record.completion with
             | Goal_verification.Completion_idle -> Graphql_goal_fields.comp_as_idle ()
             | Goal_verification.Proof_pending { requested_at; request_id; criterion } ->
                 Graphql_goal_fields.comp_as_pending { Graphql_goal_ledgers.request_id; requested_at; criterion }
             | Goal_verification.Proof_proven verdict ->
                 comp_as_proven { verdict; Graphql_goal_ledgers.timing = Graphql_goal_ledgers.timing_for_proven ~goal verdict }
             | Goal_verification.Proof_refuted verdict ->
                 let reason =
                   match verdict.outcome with
                   | Goal_verification.Refuted { reason } -> Some reason
                   | Goal_verification.Proven -> None
                 in
                 comp_as_refuted { Graphql_goal_ledgers.verdict; reason }
             | Goal_verification.Human_confirmed (verdict, confirmation) ->
                 comp_as_confirmed
                   {
                     verdict;
                     Graphql_goal_ledgers.operator_id = confirmation.operator_id;
                     Graphql_goal_ledgers.confirmed_at = confirmation.confirmed_at;
                     Graphql_goal_ledgers.timing = Graphql_goal_ledgers.timing_for_confirmed ~goal verdict confirmation;
                   })
      in
      let goal_verification_record_typ =
        Schema.obj "GoalVerificationRecord"
          ~fields:
            [ Schema.field "updatedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_goal_ledgers.verification_record_view) -> v.Graphql_goal_ledgers.record.updated_at)
            ; Schema.field "completion"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_completion_state_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_goal_ledgers.verification_record_view) ->
                  wrap_completion_state ~goal:v.Graphql_goal_ledgers.goal v.Graphql_goal_ledgers.record)
            ; Schema.field "submittedEvidenceCount"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (v : Graphql_goal_ledgers.verification_record_view) ->
                  List.length v.Graphql_goal_ledgers.record.submitted_evidence)
            ]
      in
      let verif_as_record =
        Schema.add_type Graphql_goal_fields.goal_verification_result_typ goal_verification_record_typ
      in
      let verif_as_error =
        Schema.add_type Graphql_goal_fields.goal_verification_result_typ
          Graphql_goal_fields.goal_verification_ledger_error_typ
      in
      let eg_goal_typ =
        recurse.obj
          (Graphql_node_ref.type_name Graphql_node_ref.Goal_node)
          ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) ->
                  Graphql_node_ref.encode (Graphql_node_ref.Goal g.id))
            ; Schema.field "goalId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.id)
            ; Schema.field "criterionRevision"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.criterion_revision)
            ; Schema.field "title"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.title)
            ; Schema.field "measure"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_measure_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) ->
                  Graphql_goal_fields.wrap_goal_measure g.measure)
            ; Schema.field "procedure"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.procedure)
            ; Schema.field "dueDate"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.due_date)
            ; Schema.field "priority"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.priority)
            ; Schema.field "phase"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_phase_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.phase)
            ; Schema.field "lastReviewNote"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.last_review_note)
            ; Schema.field "lastReviewAt"
                ~typ:Schema.string
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.last_review_at)
            ; Schema.field "createdAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.created_at)
            ; Schema.field "updatedAt"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (g : Goal_store.goal) -> g.updated_at)
            ; Schema.field "criterionReview"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_criterion_review_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Graphql_goal_fields.criterion_review_as_goal_criterion_review
                    ((Lazy.force live.Graphql_request_context.criterion_review_lookup) g))
            ; Schema.field "verification"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_verification_result_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  match (Lazy.force live.Graphql_request_context.verification_lookup) g with
                  | Ok view -> verif_as_record view
                  | Error detail -> verif_as_error detail)
            ; Schema.field "measurement"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_measurement_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Graphql_goal_fields.goal_measurement_of (Lazy.force live.Graphql_request_context.measurement_lookup) g)
            ; Schema.io_field "linkedTaskSummary"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_linked_task_summary_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Lazy.force live.Graphql_request_context.goal_links_lookup
                  |> Result.map (fun table -> (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.summary)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "pendingApprovalCount"
                ~typ:(Schema.non_null Schema.int)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Lazy.force live.Graphql_request_context.goal_links_lookup
                  |> Result.map (fun table ->
                         (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.pending_approval_count)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "linkedKeeperNames"
                ~typ:
                  (Schema.non_null (Schema.list (Schema.non_null Schema.string)))
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Lazy.force live.Graphql_request_context.goal_links_lookup
                  |> Result.map (fun table ->
                         (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.linked_keeper_names)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "linkedKeepers"
                ~doc:
                  "The Keepers of linkedKeeperNames, in that order. A name the \
                   roster no longer lists is left out. Null when the edge cannot be read."
                ~typ:(Schema.list (Schema.non_null self.eg_keeper.Graphql_nodes.typ))
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  match self.eg_keeper.Graphql_nodes.authorize info.ctx with
                  | Error error -> Error error
                  | Ok live ->
                      (match Lazy.force live.Graphql_request_context.goal_links_lookup with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok { Graphql_goal_ledgers.keeper_names_unread = Some detail; _ } ->
                           Error (Gql_field_error.Keeper_roster_unavailable detail)
                       | Ok ({ Graphql_goal_ledgers.keeper_names_unread = None; _ } as table) ->
                           let names =
                             List.filter_map
                               (fun name ->
                                 Result.to_option
                                   (Keeper_id.Keeper_name.of_string name))
                               (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.linked_keeper_names
                           in
                           Result.bind
                             (Graphql_request_context.consume_entity_edge_budget live
                                (List.length names))
                             (fun () ->
                               Graphql_node_ref.answer_each
                                 (self.eg_keeper.Graphql_nodes.load live) names
                               |> Result.map Option.some)))
            ; Schema.io_field "activity"
                ~typ:(Schema.non_null Graphql_goal_fields.goal_activity_typ)
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  let live = Graphql_request_context.require_live info.ctx in
                  Lazy.force live.Graphql_request_context.goal_activity_lookup
                  |> Result.map (fun lookup ->
                         match lookup g with
                         | Activity_observed obs -> Graphql_goal_fields.activity_as_observed obs
                         | Activity_unavailable detail ->
                             Graphql_goal_fields.activity_as_unavailable detail)
                  |> Result.map_error Gql_field_error.failed)
            ; Schema.io_field "tasks"
                ~typ:
                  (Schema.non_null (Schema.list (Schema.non_null self.eg_task.Graphql_nodes.typ)))
                ~args:Arg.[]
                ~resolve:(fun info (g : Goal_store.goal) ->
                  match
                    self.eg_task.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Lazy.force live.Graphql_request_context.goal_links_lookup with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok table ->
                           Result.bind
                             (Graphql_node_ref.answer_each
                                (fun (t : Masc_domain.task) ->
                                  self.eg_task.Graphql_nodes.load live t.id)
                                (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.linked_tasks)
                             (fun tasks ->
                               Result.map (fun () -> tasks)
                                 (Graphql_request_context.consume_entity_edge_budget live
                                    (List.length tasks)))))
            ; Schema.io_field
                ~doc:
                  "Relay cursor connection over canonical Task nodes linked to \
                   this Goal, ordered newest-first by (createdAt, taskId) with \
                   identity-anchored keyset cursors."
                "tasksConnection"
                ~typ:(Schema.non_null self.eg_task_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:Arg.int
                    ; Arg.arg "after" ~typ:Arg.string
                    ; Arg.arg "last" ~typ:Arg.int
                    ; Arg.arg "before" ~typ:Arg.string
                    ]
                ~resolve:(fun info (g : Goal_store.goal) first after last before ->
                  match
                    self.eg_task.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Lazy.force live.Graphql_request_context.goal_links_lookup with
                       | Error detail -> Error (Gql_field_error.Failed detail)
                       | Ok table ->
                           (match
                              Result.bind
                                (Graphql_node_ref.answer_each
                                   (fun (t : Masc_domain.task) ->
                                     self.eg_task.Graphql_nodes.load live t.id)
                                   (Graphql_goal_ledgers.links_for_goal table g.id).Graphql_goal_ledgers.linked_tasks)
                                (fun tasks ->
                                  Graphql_relay_connection.slice_by_key
                                    ~codec:Graphql_task_fields.task_key_codec
                                    ~key_of:Graphql_task_fields.task_connection_key
                                    ?first ?after ?last ?before
                                    (Graphql_connections.in_cursor_order ~codec:Graphql_task_fields.task_key_codec
                                       ~key_of:Graphql_task_fields.task_connection_key tasks)
                                  |> Result.map_error Gql_field_error.failed)
                            with
                            | Error error -> Error error
                            | Ok conn ->
                                Result.map (fun () -> conn)
                                  (Graphql_request_context.consume_entity_edge_budget live
                                     (List.length
                                        conn.Graphql_relay_connection.edges)))))
            ; Schema.io_field
                ~doc:
                  "Relay cursor connection over this Goal's review runs that \
                   the verification-run registry still holds, newest first \
                   by (startedAt, runId)."
                "verificationRuns"
                ~typ:
                  (Schema.non_null goal_verification_review_run_connection_typ)
                ~args:
                  Arg.
                    [ Arg.arg "first" ~typ:Arg.int
                    ; Arg.arg "after" ~typ:Arg.string
                    ]
                ~resolve:(fun info (g : Goal_store.goal) first after ->
                  match
                    self.eg_goal_verification_review_run.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match
                         Result.bind
                           (Graphql_node_ref.answer_each
                              (fun (run : Goal_verification_run_registry.run) ->
                                self.eg_goal_verification_review_run.Graphql_nodes.load live
                                  run.run_id)
                              (Graphql_verification_runs.goal_review_runs live ~goal_id:g.id))
                           (fun runs ->
                             Graphql_relay_connection.slice_by_key
                               ~codec:Graphql_verification_runs.goal_verification_review_run_key_codec
                               ~key_of:Graphql_verification_runs.goal_verification_review_run_key ?first
                               ?after runs
                             |> Result.map_error Gql_field_error.failed)
                       with
                       | Error error -> Error error
                       | Ok conn ->
                           Result.map (fun () -> conn)
                             (Graphql_request_context.consume_entity_edge_budget live
                                (List.length
                                   conn.Graphql_relay_connection.edges))))
            ; Schema.field "pushedToOperator"
                ~doc:
                  "Whether the server pushes this Goal's wait for a \
                   completion confirmation, while it awaits one, to the \
                   browsers of the operator's Admin accounts."
                ~typ:Schema.bool
                ~args:Arg.[]
                ~resolve:(fun _ (_ : Goal_store.goal) ->
                  Result.to_option
                    (Operator_wait_push.pushed
                       Operator_wait_push.Goal_confirmation))
            ])
      in
      let eg_verification_run_typ =
        recurse.obj
          (Graphql_node_ref.type_name Graphql_node_ref.Verification_run_node)
          ~fields:(fun self ->
            [ Schema.field "id"
                ~typ:(Schema.non_null Schema.guid)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  Graphql_node_ref.encode
                    (Graphql_node_ref.Verification_run r.verification_id))
            ; Schema.field "verificationId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.verification_id)
            ; Schema.field "taskId"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) -> r.task_id)
            ; Schema.field "producer"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.producer)
            ; Schema.io_field "authorityKind"
                ~typ:(Schema.non_null Graphql_goal_fields.completion_authority_kind_typ)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  Graphql_goal_fields.authority_kind_of_stored_string
                    (Verification_run_registry.authority_kind_to_string
                       r.authority_kind))
            ; Schema.field "authorityActor"
                ~typ:(Schema.non_null Schema.string)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.authority_actor)
            ; Schema.field "startedAt"
                ~typ:(Schema.non_null Schema.float)
                ~args:Arg.[]
                ~resolve:(fun _ (r : Verification_run_registry.run) ->
                  r.started_at)
            ; Schema.field "state"
                ~typ:(Schema.non_null Graphql_verification_runs.verification_run_state_typ)
                ~args:Arg.[]
                ~resolve:(fun info (r : Verification_run_registry.run) ->
                  match r.status with
                  | Verification_run_registry.Running -> Graphql_verification_runs.vr_state_as_running ()
                  | Verification_run_registry.Completed
                      { outcome; evaluator_runtime; elapsed_s; tools } ->
                      let live = Graphql_request_context.require_live info.ctx in
                      (* The verifier of a Task reads the files of the Keeper
                         that did the work. *)
                      let words_readable =
                        live.Graphql_request_context.sources.reads_keeper r.producer
                      in
                      Graphql_verification_runs.vr_state_as_completed
                        {
                          Graphql_verification_runs.vr_outcome = outcome;
                          vr_evaluator_runtime = evaluator_runtime;
                          vr_elapsed_seconds = elapsed_s;
                          vr_tools =
                            Graphql_verification_runs.tool_calls ~words_readable
                              tools;
                        })
            ; Schema.io_field "task"
                ~typ:self.eg_task.Graphql_nodes.typ
                ~args:Arg.[]
                ~resolve:(fun info (r : Verification_run_registry.run) ->
                  match
                    self.eg_task.Graphql_nodes.authorize info.ctx
                  with
                  | Error msg -> Error msg
                  | Ok live ->
                      (match Graphql_request_context.consume_entity_edge_budget live 1 with
                       | Error msg -> Error msg
                       | Ok () ->
                           Graphql_node_ref.answer_one
                             (self.eg_task.Graphql_nodes.load live r.task_id)))
            ])
      in
      let verification_run_as_result =
        Schema.add_type Graphql_verification_runs.verification_run_result_typ eg_verification_run_typ
      in
      let wrap_verification_run_result = function
        | Some run -> verification_run_as_result run
        | None -> Graphql_verification_runs.verification_run_unavailable_as_result Graphql_verification_runs.Vru_absent
      in
      let eg_goal =
        Graphql_nodes.make_node_entry Graphql_node_ref.Goal_node ~load:Graphql_nodes.load_goal_node
          eg_goal_typ
      in
      let eg_task =
        Graphql_nodes.make_node_entry Graphql_node_ref.Task_node ~load:Graphql_nodes.load_task_node
          eg_task_typ
      in
      let eg_verification_run =
        Graphql_nodes.make_node_entry Graphql_node_ref.Verification_run_node
          ~load:Graphql_nodes.load_verification_run_node eg_verification_run_typ
      in
      let eg_goal_verification_review_run =
        Graphql_nodes.make_node_entry Graphql_node_ref.Goal_verification_review_run_node
          ~load:Graphql_nodes.load_goal_verification_review_run_node
          eg_goal_verification_review_run_typ
      in
      let eg_keeper_roster_page_typ =
        Graphql_keepers.make_roster_page_typ ~node_typ:Graphql_nodes.node_typ ()
      in
      let eg_keeper =
        {
          Graphql_nodes.typ = Graphql_keepers.keeper_typ eg_keeper_roster_page_typ;
          as_node = Graphql_keepers.keeper_as_node eg_keeper_roster_page_typ;
          authorize =
            (fun ctx -> Graphql_field_permissions.authorize_node_type ctx Graphql_node_ref.Keeper_node);
          load = Graphql_nodes.load_keeper_node;
        }
      in
      {
        eg_goal;
        eg_task;
        eg_task_connection_typ;
        eg_verification_run;
        eg_goal_verification_review_run;
        eg_verification_run_result_typ = Graphql_verification_runs.verification_run_result_typ;
        wrap_verification_run_result;
        eg_keeper_roster_page_typ;
        eg_keeper;
      })

let goal_typ = entity_graph.eg_goal.Graphql_nodes.typ
let task_typ = entity_graph.eg_task.Graphql_nodes.typ
let task_connection_typ = entity_graph.eg_task_connection_typ
let verification_run_typ = entity_graph.eg_verification_run.Graphql_nodes.typ
let goal_verification_review_run_typ =
  entity_graph.eg_goal_verification_review_run.Graphql_nodes.typ

let keeper_edge : (Graphql_request_context.ctx, Graphql_keepers.keeper) Graphql_node_ref.pointed =
  { typ = entity_graph.eg_keeper.Graphql_nodes.typ
  ; read = read_keeper_edge entity_graph.eg_keeper
  }
