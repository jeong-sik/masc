module Schema = Gql_field_error.Schema
module Arg = Schema.Arg

(* One tool call a Keeper's turn is held at until an operator answers. The
   global id carries [approval_id], the id the answering POST takes, so a
   client that holds the id can refetch the wait while it is open. *)
let keeper_tool_approval_typ =
  Schema.obj (Graphql_node_ref.type_name Graphql_node_ref.Keeper_tool_approval_node)
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.guid)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            Graphql_node_ref.encode
              (Graphql_node_ref.Keeper_tool_approval p.approval_id))
      ; Schema.field "approvalId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.approval_id)
      ; Graphql_node_ref.keeper_field Graphql_entity_graph.keeper_edge
          (fun (p : Keeper_tool_approval_registry.pending) -> Some p.keeper_name)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.keeper_name)
      ; Schema.field "toolCallId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.tool_call_id)
      ; Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.tool_name)
      ; Schema.field "args"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) -> p.args)
      ; Schema.field "question"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.question)
      ; Schema.field "because"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.because)
      ; Schema.field "askedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.asked_at)
      ; Schema.field "timeoutSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            p.timeout_sec)
      ; Schema.field "pushedToOperator"
          ~doc:
            "Whether the server pushes this wait to the browsers of the \
             operator's Admin accounts; null when it cannot say whose Keeper \
             asks."
          ~typ:Schema.bool
          ~args:Arg.[]
          ~resolve:(fun _ (p : Keeper_tool_approval_registry.pending) ->
            Result.to_option
              (Operator_wait_push.pushed
                 (Operator_wait_push.Keepers_wait p.keeper_name)))
      ; Schema.field "viewerCanAnswer"
          ~doc:"Whether the reader may approve or deny this call."
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~resolve:(fun info (p : Keeper_tool_approval_registry.pending) ->
            match info.Schema.ctx with
            | Graphql_request_context.Introspection_only -> false
            | Graphql_request_context.Live live -> Graphql_field_permissions.caller_answers_keeper live p.keeper_name)
      ]

(* Why the late-approval journal cannot name the attempts whose outcome is
   unknown. A corrupt journal stays fenced until an operator moves it aside.
   An unreadable one clears when the medium is readable again. *)
type late_approval_unavailable_reason =
  | Laur_corrupt_journal
  | Laur_journal_unavailable
[@@deriving enumerate]

let late_approval_unavailable_reason_name = function
  | Laur_corrupt_journal -> "CORRUPT_JOURNAL"
  | Laur_journal_unavailable -> "JOURNAL_UNAVAILABLE"

(* One consumed late answer whose deliver row is missing, so nobody knows
   whether the Keeper's turn went on to run the tool. *)
let keeper_late_approval_attempt_typ =
  Schema.obj "KeeperLateApprovalAttempt"
    ~fields:
      [ Schema.field "consumeId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.consume_id)
      ; Schema.field "keeperName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.keeper_name)
      ; Schema.field "toolName"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.tool_name)
      ; Schema.field "argsFingerprint"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.args_fingerprint)
      ; Schema.field "consumedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (a : Keeper_late_approval.uncertain_attempt) ->
            a.consumed_at)
      ]

let keeper_late_approval_attempts_typ =
  Schema.obj "KeeperLateApprovalAttempts"
    ~fields:
      [ Schema.field "attempts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null keeper_late_approval_attempt_typ)))
          ~args:Arg.[]
          ~resolve:
            (fun _ (attempts : Keeper_late_approval.uncertain_attempt list) ->
              attempts)
      ]

let keeper_late_approval_unavailable_reason_typ =
  Schema.enum "KeeperLateApprovalUnavailableReason"
    ~values:
      (List.map
         (fun v ->
            Schema.enum_value (late_approval_unavailable_reason_name v) ~value:v)
         all_of_late_approval_unavailable_reason)

let keeper_late_approval_unavailable_typ =
  Schema.obj "KeeperLateApprovalUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null keeper_late_approval_unavailable_reason_typ)
          ~args:Arg.[]
          ~resolve:(fun _ reason -> reason)
      ]

let keeper_late_approval_result_typ :
    (Graphql_request_context.ctx, [ `KeeperLateApprovalResult ]) Schema.abstract_typ =
  Schema.union "KeeperLateApprovalResult"

let late_approval_as_attempts =
  Schema.add_type keeper_late_approval_result_typ keeper_late_approval_attempts_typ

let late_approval_as_unavailable =
  Schema.add_type keeper_late_approval_result_typ
    keeper_late_approval_unavailable_typ

(* The open waits whose Keeper [reads_keeper] lets the caller read, oldest
   first. *)
let readable_keeper_tool_approvals (live : Graphql_request_context.live_ctx) reads_keeper =
  List.filter
    (fun (p : Keeper_tool_approval_registry.pending) ->
      reads_keeper p.keeper_name)
    (Keeper_tool_approval_registry.pending
       ~base_path:live.Graphql_request_context.workspace_config.base_path
       (Keeper_tool_approval_registry.shared ()))

(* The request with the judge the approval reads use: the read context
   [load_keeper_tool_approval_node] gets. *)
let keeper_tool_approval_reader (live : Graphql_request_context.live_ctx) =
  match live.Graphql_request_context.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper -> Ok (live, reads_keeper)

(* The open waits the caller may read, oldest first. Each row is judged by the
   caller's per-Keeper read right. An entry point that supplied no judge fails
   the read: listing every Keeper's waits because nobody could judge them would
   show a person another person's Keeper. *)
let visible_keeper_tool_approvals (live : Graphql_request_context.live_ctx) =
  Result.map
    (fun (live, reads_keeper) -> readable_keeper_tool_approvals live reads_keeper)
    (keeper_tool_approval_reader live)

(* The [KeeperToolApproval] type check: the [keeperToolApprovals] row, then the
   judge that root reads with. *)
let authorize_keeper_tool_approval_node ctx =
  Result.bind
    (Graphql_field_permissions.authorize_node_type ctx Graphql_node_ref.Keeper_tool_approval_node)
    keeper_tool_approval_reader

(* A wait the judge does not let the caller read is left out of the root's
   list, so it is [Hidden] here. *)
let load_keeper_tool_approval_node (live, reads_keeper) approval_id =
  match
    List.find_opt
      (fun (p : Keeper_tool_approval_registry.pending) ->
        String.equal p.approval_id approval_id)
      (readable_keeper_tool_approvals live reads_keeper)
  with
  | Some pending -> Graphql_node_ref.Found pending
  | None -> Graphql_node_ref.Hidden

let keeper_tool_approval_node =
  {
    Graphql_nodes.typ = keeper_tool_approval_typ;
    as_node = Schema.add_type Graphql_nodes.node_typ keeper_tool_approval_typ;
    authorize = authorize_keeper_tool_approval_node;
    load = load_keeper_tool_approval_node;
  }

(* The per-Keeper approval stance. A Keeper no one has moved off [Auto] is not
   listed; [defaultMode] is the stance such a Keeper has. *)
let keeper_tool_approval_mode_name = function
  | Keeper_tool_approval_mode.Auto -> "AUTO"
  | Keeper_tool_approval_mode.Yolo -> "YOLO"

let keeper_tool_approval_mode_typ =
  Schema.enum "KeeperToolApprovalMode"
    ~values:
      (List.map
         (fun v ->
           Schema.enum_value (keeper_tool_approval_mode_name v) ~value:v)
         [ Keeper_tool_approval_mode.Auto; Keeper_tool_approval_mode.Yolo ])

type keeper_tool_approval_modes_snapshot = {
  approval_modes_overrides : (string * Keeper_tool_approval_mode.mode) list;
  approval_modes_restore_error : string option;
}

let keeper_tool_approval_mode_override_typ =
  Schema.obj "KeeperToolApprovalModeOverride"
    ~fields:
      [ Schema.field "keeper"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((keeper_name, _) : string * Keeper_tool_approval_mode.mode)
               -> keeper_name)
      ; Schema.field "mode"
          ~typ:(Schema.non_null keeper_tool_approval_mode_typ)
          ~args:Arg.[]
          ~resolve:
            (fun _ ((_, mode) : string * Keeper_tool_approval_mode.mode) ->
              mode)
      ]

(* [defaultMode] is the stance of a Keeper that is not in [overrides]:
   [Keeper_tool_approval_mode.resolve] answers [Auto] for it. *)
let keeper_tool_approval_modes_typ =
  Schema.obj "KeeperToolApprovalModes"
    ~fields:
      [ Schema.field "overrides"
          ~typ:
            (Schema.non_null
               (Schema.list
                  (Schema.non_null keeper_tool_approval_mode_override_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_tool_approval_modes_snapshot) ->
            s.approval_modes_overrides)
      ; Schema.field "defaultMode"
          ~typ:(Schema.non_null keeper_tool_approval_mode_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : keeper_tool_approval_modes_snapshot) ->
            Keeper_tool_approval_mode.Auto)
      ; Schema.field "restoreError"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (s : keeper_tool_approval_modes_snapshot) ->
            s.approval_modes_restore_error)
      ]

(* The overrides the caller may read, in the order they were set. Each row is
   judged by the caller's per-Keeper read right; an entry point that supplied no
   judge fails the read, as [visible_keeper_tool_approvals] does. *)
let visible_keeper_tool_approval_modes (live : Graphql_request_context.live_ctx) =
  match live.Graphql_request_context.reads_keeper with
  | None -> Error (Gql_field_error.Failed "Keeper read judge is not configured")
  | Some reads_keeper ->
      let store = Keeper_tool_approval_mode.shared () in
      Ok
        {
          approval_modes_overrides =
            List.filter
              (fun (keeper_name, _) -> reads_keeper keeper_name)
              (Keeper_tool_approval_mode.overrides store);
          approval_modes_restore_error =
            Keeper_tool_approval_mode.last_restore_error store;
        }

(* The Gate's tool-rejection counts and approval queue summary over a window.
   A queue whose store cannot be read is its own union member: reporting it as
   an empty queue would hide the reset the operator has to do. *)
let gate_tool_rejection_typ =
  Schema.obj "GateToolRejection"
    ~fields:
      [ Schema.field "tool"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((tool, _, _) : string * string * int) -> tool)
      ; Schema.field "reason"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, reason, _) : string * string * int) -> reason)
      ; Schema.field "count"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, _, count) : string * string * int) -> count)
      ]

let gate_approval_queue_typ =
  Schema.obj "GateApprovalQueue"
    ~fields:
      [ Schema.field "depth"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.depth)
      ; Schema.field "p50WaitSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.p50_wait_sec)
      ; Schema.field "p95WaitSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.p95_wait_sec)
      ; Schema.field "oldestPendingSec"
          ~typ:Schema.float
          ~args:Arg.[]
          ~resolve:(fun _ (q : Keeper_gate_tool_events.approval_summary) ->
            q.oldest_pending_sec)
      ]

let gate_approval_queue_unavailable_typ =
  Schema.obj "GateApprovalQueueUnavailable"
    ~fields:
      [ Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.approval_queue_unavailable_title)
      ; Schema.field "operatorDetail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.storage_error_to_string e)
      ]

let gate_approval_queue_result_typ :
    (Graphql_request_context.ctx, [ `GateApprovalQueueResult ]) Schema.abstract_typ =
  Schema.union "GateApprovalQueueResult"

let gate_approval_queue_as_queue =
  Schema.add_type gate_approval_queue_result_typ gate_approval_queue_typ

let gate_approval_queue_as_unavailable =
  Schema.add_type gate_approval_queue_result_typ
    gate_approval_queue_unavailable_typ

let gate_tool_events_typ =
  Schema.obj "GateToolEvents"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.generated_at)
      ; Schema.field "windowMinutes"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.window_minutes)
      ; Schema.field "toolRejections"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null gate_tool_rejection_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            e.tool_rejections)
      ; Schema.field "approvalQueue"
          ~typ:(Schema.non_null gate_approval_queue_result_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (e : Keeper_gate_tool_events.t) ->
            match e.approval_queue with
            | Ok summary -> gate_approval_queue_as_queue summary
            | Error error -> gate_approval_queue_as_unavailable error)
      ]

(* [Query.gateToolEvents(windowMinutes:)]: absent means one hour, and a value
   outside the bounds is clamped to them, as the REST route it replaces did. *)
let gate_tool_events_default_window_minutes = 60
let gate_tool_events_min_window_minutes = 5
let gate_tool_events_max_window_minutes = 1440

let gate_tool_events_window_minutes = function
  | None -> gate_tool_events_default_window_minutes
  | Some minutes ->
      Int.max gate_tool_events_min_window_minutes
        (Int.min gate_tool_events_max_window_minutes minutes)
