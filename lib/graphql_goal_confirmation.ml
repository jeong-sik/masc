open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type authorized =
  { config : Workspace.config
  ; operator_id : string
  }

let confirm auth ~goal_id ~criterion_revision ~request_id ~verification_run_id =
  Workspace_goals.confirm_completion auth.config
    ~after_confirmation:(Candle_payout_worker.after_confirmation auth.config)
    ~goal_id ~operator_id:auth.operator_id ~criterion_revision ~request_id
    ~verification_run_id

let read_goal_id id =
  match Graphql_node_ref.decode_goal id with
  | Some goal_id -> Ok goal_id
  | None -> Error (Gql_field_error.Failed "goalId is not the id of a Goal")

let make_fields ~authorize ~goal_typ =
  let confirmed_typ =
    Schema.obj "GoalConfirmed"
      ~fields:
        [ Schema.field "goal"
            ~typ:(Schema.non_null goal_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (goal : Goal_store.goal) -> goal)
        ]
  in
  let failed_typ =
    Schema.obj "GoalConfirmationFailed"
      ~doc:
        "This confirmation did not complete the Goal. The detail tells a \
         person why. The confirmation may be recorded already; sending the \
         same one again is safe."
      ~fields:
        [ Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (detail : string) -> detail)
        ]
  in
  let result_typ : (_, [ `ConfirmGoalResult ]) Schema.abstract_typ =
    Schema.union "ConfirmGoalResult"
  in
  let as_confirmed = Schema.add_type result_typ confirmed_typ in
  let as_failed = Schema.add_type result_typ failed_typ in
  let name = "confirmGoal" in
  [ Schema.io_field name
      ~typ:(Schema.non_null result_typ)
      ~args:
        Arg.
          [ arg "input"
              ~typ:
                (non_null
                   (obj "ConfirmGoalInput"
                      ~coerce:
                        (fun criterion_revision goal_id request_id
                             verification_run_id ->
                          ( criterion_revision
                          , goal_id
                          , request_id
                          , verification_run_id ))
                      ~fields:
                        [ arg "criterionRevision" ~typ:(non_null string)
                        ; arg "goalId" ~typ:(non_null guid)
                        ; arg "requestId" ~typ:(non_null string)
                        ; arg "verificationRunId" ~typ:(non_null string)
                        ]))
          ]
      ~resolve:
        (fun info ()
             (criterion_revision, goal_id, request_id, verification_run_id) ->
          let* auth = authorize info.Schema.ctx ~field:name in
          let+ goal_id = read_goal_id goal_id in
          match
            confirm auth ~goal_id ~criterion_revision ~request_id
              ~verification_run_id
          with
          | Ok goal -> as_confirmed goal
          | Error error -> as_failed (Goal_store.write_error_to_string error))
  ]
