module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

type task_claimed_view = {
  tc_assignee : string;
  tc_claimed_at : string;
}

type task_in_progress_view = {
  tip_assignee : string;
  tip_started_at : string;
}

type task_awaiting_verification_view = {
  tav_assignee : string;
  tav_started_at : string;
  tav_submitted_at : string;
  tav_verification_id : string;
}

type task_done_view = {
  td_assignee : string;
  td_completed_at : string;
  td_notes : string option;
}

type task_cancelled_view = {
  tcan_cancelled_by : string;
  tcan_cancelled_at : string;
  tcan_reason : string option;
}

let task_todo_typ =
  Schema.obj "TaskTodo"
    ~fields:
      [ Schema.field "todo"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_cancelled_typ =
  Schema.obj "TaskCancelled"
    ~fields:
      [ Schema.field "cancelledBy"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_cancelled_by)
      ; Schema.field "cancelledAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_cancelled_at)
      ; Schema.field "reason"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : task_cancelled_view) -> v.tcan_reason)
      ]

let task_lifecycle_typ : (Graphql_request_context.ctx, [ `TaskLifecycle ]) Schema.abstract_typ =
  Schema.union "TaskLifecycle"

let lifecycle_as_todo = Schema.add_type task_lifecycle_typ task_todo_typ

let lifecycle_as_cancelled =
  Schema.add_type task_lifecycle_typ task_cancelled_typ

let task_contract_typ =
  Schema.obj "TaskContract"
    ~fields:
      [ Schema.field "completionContract"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.completion_contract)
      ; Schema.field "requiredEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) -> c.required_evidence)
      ; Schema.field "inspectGateEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.inspect_gate_evidence)
      ; Schema.field "verifyGateEvidence"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (c : Masc_domain.task_contract) ->
            c.verify_gate_evidence)
      ]

let task_key_codec : (string * string) Graphql_relay_connection.key_codec =
  {
    prefix = "Task";
    encode_key =
      (fun (created_at, task_id) ->
        Base64.encode_string created_at ^ ":" ^ task_id);
    decode_key =
      (fun raw ->
        match String.index_opt raw ':' with
        | None -> Error "Missing Task cursor separator"
        | Some sep ->
            let b64_ts = String.sub raw 0 sep in
            let task_id =
              String.sub raw (sep + 1) (String.length raw - sep - 1)
            in
            if String.length task_id = 0 then Error "Empty Task cursor id"
            else
              (match Base64.decode b64_ts with
               | Error _ -> Error "Invalid Task cursor timestamp"
               | Ok created_at -> Ok (created_at, task_id)));
    equal_key =
      (fun (c1, id1) (c2, id2) ->
        String.equal c1 c2 && String.equal id1 id2);
    compare_key =
      (fun (c1, id1) (c2, id2) ->
        match String.compare c2 c1 with
        | 0 -> String.compare id2 id1
        | order -> order);
  }

let task_connection_key (task : Masc_domain.task) = task.created_at, task.id

type task_rejection_delivery =
  | Task_rejection_awaiting_delivery
  | Task_rejection_delivered

let task_rejection_delivery_typ =
  Schema.enum "TaskRejectionDelivery"
    ~values:
      [ Schema.enum_value "AWAITING_DELIVERY"
          ~value:Task_rejection_awaiting_delivery
      ; Schema.enum_value "DELIVERED" ~value:Task_rejection_delivered
      ]

let task_unanswered_rejection_typ =
  Schema.obj "TaskUnansweredRejection"
    ~fields:
      [ Schema.field "committedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Workspace.unanswered_rejection) ->
            (Workspace.rejection_of_unanswered u).committed_at)
      ; Schema.field "delivery"
          ~typ:(Schema.non_null task_rejection_delivery_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Workspace.unanswered_rejection) ->
            match u with
            | Workspace.Rejection_awaiting_delivery _ ->
                Task_rejection_awaiting_delivery
            | Workspace.Rejection_delivered _ -> Task_rejection_delivered)
      ]

(* A Task's committed rejections that named flaws, oldest first, each with
   how its flaws compare with the chain's baseline (RFC
   a-production-template-brings-qualified-desks-and-typed-checks D5).

   A flaw's id is the field [flawId]. A TaskFlaw is no Node, and a client
   store keys an object by its [id] field, while one id names a different
   flaw on each row that uses it. *)
let task_flaw_typ =
  Schema.obj "TaskFlaw"
    ~fields:
      [ Schema.field "flawId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (flaw : Rejection_flaws.flaw) -> flaw.id)
      ; Schema.field "description"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (flaw : Rejection_flaws.flaw) -> flaw.description)
      ]

let task_flaws_typ = Schema.non_null (Schema.list (Schema.non_null task_flaw_typ))

let task_flaw_progress_first_typ =
  Schema.obj "TaskFlawProgressFirst"
    ~fields:
      [ Schema.field "first"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_flaw_progress_shrunk_typ =
  Schema.obj "TaskFlawProgressShrunk"
    ~fields:
      [ Schema.field "shrunk"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun _ () -> true)
      ]

let task_flaw_progress_not_shrinking_typ =
  Schema.obj "TaskFlawProgressNotShrinking"
    ~fields:
      [ Schema.field "previous"
          ~doc:"The baseline's flaws: the latest earlier rejection that shrank or came first."
          ~typ:task_flaws_typ
          ~args:Arg.[]
          ~resolve:(fun _ (previous : Rejection_flaws.t) ->
            Rejection_flaws.to_list previous)
      ]

let task_flaw_progress_typ : (Graphql_request_context.ctx, [ `TaskFlawProgress ]) Schema.abstract_typ =
  Schema.union "TaskFlawProgress"

let flaw_progress_as_first =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_first_typ

let flaw_progress_as_shrunk =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_shrunk_typ

let flaw_progress_as_not_shrinking =
  Schema.add_type task_flaw_progress_typ task_flaw_progress_not_shrinking_typ

let wrap_task_flaw_progress = function
  | Masc_domain.Flaw_rejection.First -> flaw_progress_as_first ()
  | Masc_domain.Flaw_rejection.Shrunk -> flaw_progress_as_shrunk ()
  | Masc_domain.Flaw_rejection.Not_shrinking { previous } ->
      flaw_progress_as_not_shrinking previous

let task_flaw_rejection_typ =
  Schema.obj "TaskFlawRejection"
    ~fields:
      [ Schema.field "verificationId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            row.verification_id)
      ; Schema.field "authorityKind"
          ~typ:(Schema.non_null Graphql_goal_fields.completion_authority_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            match row.authority with
            | Masc_domain.System_llm_agent _ -> Graphql_goal_fields.Ak_system_llm_agent
            | Masc_domain.Human_operator _ -> Graphql_goal_fields.Ak_human_operator)
      ; Schema.field "authorityActor"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            Masc_domain.completion_authority_actor row.authority)
      ; Schema.field "flaws"
          ~doc:"In the order the rejection named them."
          ~typ:task_flaws_typ
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            Rejection_flaws.to_list row.flaws)
      ; Schema.field "progress"
          ~typ:(Schema.non_null task_flaw_progress_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            wrap_task_flaw_progress row.progress)
      ; Schema.field "rejectedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (row : Masc_domain.Flaw_rejection.t) ->
            row.rejected_at)
      ]

let task_handoff_decoded_typ =
  Schema.obj "TaskHandoffDecoded"
    ~fields:
      [ Schema.field "summary"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.summary)
      ; Schema.field "reason" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.reason)
      ; Schema.field "nextStep" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) -> h.next_step)
      ; Schema.field "failureMode" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.failure_mode)
      ; Schema.field "evidenceRefs"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
          ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.evidence_refs)
      ; Schema.field "updatedAt" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.updated_at)
      ; Schema.field "updatedBy" ~typ:Schema.string ~args:Arg.[]
          ~resolve:(fun _ (h : Masc_domain.task_handoff_context) ->
            h.updated_by)
      ]

let task_handoff_unreadable_typ =
  Schema.obj "TaskHandoffUnreadable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (reason : string) -> reason)
      ]

let task_handoff_typ : (Graphql_request_context.ctx, [ `TaskHandoff ]) Schema.abstract_typ =
  Schema.union "TaskHandoff"

let task_handoff_as_decoded =
  Schema.add_type task_handoff_typ task_handoff_decoded_typ

let task_handoff_as_unreadable =
  Schema.add_type task_handoff_typ task_handoff_unreadable_typ

let wrap_task_handoff = function
  | Masc_domain.Handoff_decoded h -> task_handoff_as_decoded h
  | Masc_domain.Handoff_unreadable { raw = _; reason } ->
      task_handoff_as_unreadable reason
