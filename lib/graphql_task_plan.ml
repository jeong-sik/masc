open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type problem = Invalid_revision | Revision_not_found | Unreadable
[@@deriving enumerate]

let problem_name = function
  | Invalid_revision -> "INVALID_REVISION"
  | Revision_not_found -> "REVISION_NOT_FOUND"
  | Unreadable -> "UNREADABLE"

(* The plan store numbers revisions with OCaml ints. Pass the exact decimal
   spelling through GraphQL and Relay, including numbers outside the Int range. *)
let read ~config ~task_id requested =
  let from_store = function
    | Ok run -> Ok (Some run)
    | Error (Run_eio.Missing_run _) -> Ok None
    | Error (Run_eio.Missing_revision _) -> Error Revision_not_found
    | Error (Run_eio.Invalid_text _ | Run_eio.Invalid_run _
            | Run_eio.Unreadable_run _ | Run_eio.Publication_refused _
            | Run_eio.Storage_failure _) ->
        Error Unreadable
  in
  let stored read =
    match Validation.Task_id.validate task_id with
    | Ok task_id -> from_store (read task_id)
    | Error _ -> Error Unreadable
  in
  match requested with
  | None -> stored (Run_eio.read_run config)
  | Some text ->
      match int_of_string_opt text with
      | Some revision when revision >= 0 && String.equal text (string_of_int revision) ->
          stored (fun task_id -> Run_eio.read_revision config ~task_id ~revision)
      | Some _ | None -> Error Invalid_revision

let make_field ~authorize ~task_id_of =
  let result_typ : (_, [ `TaskPlanResult ]) Schema.abstract_typ =
    Schema.union "TaskPlanResult"
  in
  let text = Schema.non_null Schema.string in
  let as_revision =
    Schema.add_type result_typ
      (Schema.obj "TaskPlanRevision"
         ~fields:
           [ Schema.field "taskId" ~typ:text ~args:Arg.[]
               ~resolve:(fun _ (run : Run_eio.run_record) -> run.task_id)
           ; Schema.field "revision" ~typ:text ~args:Arg.[]
               ~resolve:(fun _ run -> string_of_int (Run_eio.revision run))
           ; Schema.field "previousRevision" ~typ:Schema.string ~args:Arg.[]
               ~resolve:(fun _ (run : Run_eio.run_record) ->
                 Option.map string_of_int run.previous_revision)
           ; Schema.field "updatedAt" ~typ:text ~args:Arg.[]
               ~resolve:(fun _ (run : Run_eio.run_record) -> run.updated_at)
           ; Schema.field "plan" ~typ:text ~args:Arg.[]
               ~resolve:(fun _ (run : Run_eio.run_record) -> run.plan)
           ])
  in
  let as_empty =
    Schema.add_type result_typ
      (Schema.obj "TaskPlanNotStarted"
         ~fields:[ Schema.field "taskId" ~typ:text ~args:Arg.[] ~resolve:(fun _ id -> id) ])
  in
  let problem_typ =
    Schema.enum "TaskPlanProblem"
      ~values:(List.map (fun value -> Schema.enum_value (problem_name value) ~value) all_of_problem)
  in
  let as_unavailable =
    Schema.add_type result_typ
      (Schema.obj "TaskPlanUnavailable"
         ~fields:
           [ Schema.field "taskId" ~typ:text ~args:Arg.[] ~resolve:(fun _ (id, _) -> id)
           ; Schema.field "reason" ~typ:(Schema.non_null problem_typ) ~args:Arg.[]
               ~resolve:(fun _ (_, problem) -> problem)
           ])
  in
  let field = "runPlan" in
  fun ~parent ->
    Schema.io_field field ~typ:(Schema.non_null result_typ)
      ~args:Arg.[ arg "revision" ~typ:string ]
      ~resolve:(fun info found revision ->
        let* config = authorize info.Schema.ctx ~parent ~field in
        let task_id = task_id_of found in
        let stored =
          Domain_pool_ref.submit_io_or_inline ~name:"Graphql_task_plan.read"
            (fun () -> read ~config ~task_id revision)
        in
        Ok (match stored with
            | Ok (Some run) -> as_revision run
            | Ok None -> as_empty task_id
            | Error reason -> as_unavailable (task_id, reason)))
