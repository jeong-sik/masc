open Result.Syntax
module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Relay = Graphql_relay_connection
module Turns = Keeper_connector_turns

type authorized =
  { config : Workspace.config
  ; reads_keeper : string -> bool
  }

type 'ctx bundle =
  { turn_typ : ('ctx, Turns.turn option) Schema.typ
  ; query_fields : ('ctx, unit) Schema.field list
  }

let load_turn (auth : authorized) ({ keeper_name; turn_ref } : Graphql_node_ref.keeper_turn) =
  if not (Keeper_config.validate_name keeper_name) then Graphql_node_ref.Hidden
  else if not (auth.reads_keeper keeper_name) then
    Graphql_node_ref.Forbidden (Keeper_access.denial_to_string Keeper_access.Denied_access)
  else
    match
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Turns.find ~config:auth.config ~keeper_name ~turn_ref)
    with
    | Ok (Some turn) -> Graphql_node_ref.Found turn
    | Ok None -> Graphql_node_ref.Hidden
    | Error detail -> Graphql_node_ref.Failed (Gql_field_error.Failed detail)

(* {1 The connection} *)

(* The Keeper's name comes last, so whatever it holds is read back whole. *)
let encode_position (position : Turns.position) =
  Printf.sprintf "%s:%d:%s"
    (Relay.encode_float_bits_hex position.closed_at)
    position.opened position.keeper_name

let decode_position raw =
  let position =
    match String.split_on_char ':' raw with
    | stamp :: opened :: name -> (
        match Relay.decode_float_bits_hex stamp, int_of_string_opt opened with
        | Ok closed_at, Some opened ->
            Some { Turns.closed_at; opened; keeper_name = String.concat ":" name }
        | (Ok _ | Error _), (Some _ | None) -> None)
    | [] | [ _ ] -> None
  in
  match position with
  | Some position when String.equal (encode_position position) raw -> Ok position
  | Some _ | None -> Error "not a place in connectorTurns"

let position_codec : Turns.position Relay.key_codec =
  { prefix = "ConnectorTurns"
  ; encode_key = encode_position
  ; decode_key = decode_position
  ; equal_key = (fun a b -> Turns.compare_position a b = 0)
  ; compare_key = Turns.compare_position
  }

let cursor_of position = Relay.encode_key_cursor position_codec position

type connection =
  { edges : Turns.turn Relay.edge list
  ; page_info : Relay.page_info
  ; looked_back_to : float option
  ; unread : Turns.unread list
  ; hidden_keepers : int
  }

let named_keepers (auth : authorized) = function
  | None ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_meta_store.persisted_keeper_names_read_only_result auth.config)
      |> Result.map_error (fun detail -> Gql_field_error.Failed detail)
  | Some names -> (
      match List.find_opt (fun name -> not (Keeper_config.validate_name name)) names with
      | Some invalid ->
          Error (Gql_field_error.Failed (Keeper_config.invalid_name_error invalid))
      | None -> Ok names)

(* Which way a page goes from its cursor. *)
type direction =
  | Older of
      { first : int
      ; after : Turns.position option
      }
  | Newer of
      { last : int
      ; before : Turns.position
      }

let direction_of ~first ~after ~last ~before =
  let refused detail = Error (Gql_field_error.Failed ("connectorTurns " ^ detail)) in
  let count name count =
    if count >= 1 && count <= Turns.max_first then Ok count
    else refused (Printf.sprintf "%s must be from 1 to %d" name Turns.max_first)
  in
  let place name cursor =
    match Relay.decode_key_cursor position_codec cursor with
    | Ok position -> Ok position
    | Error _ -> refused (name ^ " is not one of its cursors")
  in
  match first, after, last, before with
  | Some first, None, None, None ->
      let* first = count "first" first in
      Ok (Older { first; after = None })
  | Some first, Some after, None, None ->
      let* first = count "first" first in
      let* after = place "after" after in
      Ok (Older { first; after = Some after })
  | None, None, Some last, Some before ->
      let* last = count "last" last in
      let* before = place "before" before in
      Ok (Newer { last; before })
  | (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None) ->
      refused "takes first, with or without after, or last with before"

let edges_of turns =
  List.map
    (fun (turn : Turns.turn) -> { Relay.node = turn; cursor = cursor_of turn.position })
    turns

let read (auth : authorized) ~direction ~keepers =
  let* names = named_keepers auth keepers in
  let readable, hidden =
    List.partition auth.reads_keeper (List.sort_uniq String.compare names)
  in
  let hidden_keepers = List.length hidden in
  let now = Unix.gettimeofday () in
  let submit read =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ read
    |> Result.map_error (fun detail -> Gql_field_error.Failed detail)
  in
  match direction with
  | Older { first; after } ->
      let* (page : Turns.page) =
        submit (fun () -> Turns.read_page ~config:auth.config ~now ~keepers:readable ~first ~after)
      in
      let edges = edges_of page.turns in
      let info = Relay.page_info ~has_next_page:page.has_more ~has_previous_page:false edges in
      Ok
        { edges
          (* The pages on either side start at a turn that was looked at, which
             need not be one that is shown. *)
        ; page_info =
            { info with
              start_cursor = Option.map cursor_of page.start
            ; end_cursor = Option.map cursor_of page.through
            }
        ; looked_back_to =
            Option.map (fun (position : Turns.position) -> position.closed_at) page.through
        ; unread = page.unread
        ; hidden_keepers
        }
  | Newer { last; before } ->
      let* (page : Turns.newer) =
        submit (fun () -> Turns.read_newer ~config:auth.config ~now ~keepers:readable ~last ~before)
      in
      let edges = edges_of page.newer in
      (* What [before] names comes next. *)
      let info = Relay.page_info ~has_next_page:true ~has_previous_page:(not page.all) edges in
      Ok
        { edges
        ; page_info = { info with start_cursor = Option.map cursor_of page.start }
        ; looked_back_to = Some before.closed_at
        ; unread = page.newer_unread
        ; hidden_keepers
        }

(* {1 The types} *)

let outcome_name = function
  | Keeper_turn_log.Completed -> "COMPLETED"
  | Keeper_turn_log.Errored -> "ERRORED"
  | Keeper_turn_log.Cancelled -> "CANCELLED"
  | Keeper_turn_log.Save_failed -> "SAVE_FAILED"
  | Keeper_turn_log.Stale_save -> "STALE_SAVE"
  | Keeper_turn_log.Close_missing -> "CLOSE_MISSING"
  | Keeper_turn_log.Process_exited -> "PROCESS_EXITED"
  | Keeper_turn_log.Rolled_over -> "ROLLED_OVER"

let other_cause_name = function
  | Turns.Keeper_answer -> "KEEPER_ANSWER"
  | Turns.Workspace_message -> "WORKSPACE_MESSAGE"
  | Turns.Room_message -> "ROOM_MESSAGE"
  | Turns.Ask_answer -> "ASK_ANSWER"
  | Turns.Approval -> "APPROVAL"
  | Turns.Tool_result -> "TOOL_RESULT"
  | Turns.Patchbay_event -> "PATCHBAY_EVENT"
  | Turns.Check_run -> "CHECK_RUN"
  | Turns.Bootstrap -> "BOOTSTRAP"
  | Turns.Not_recorded -> "NOT_RECORDED"

type absence =
  | Nothing_written
  | No_journal
[@@deriving enumerate]

let absence_name = function
  | Nothing_written -> "NOTHING_WRITTEN"
  | No_journal -> "NO_JOURNAL"

let enum name ~name_of values =
  Schema.enum name
    ~values:(List.map (fun value -> Schema.enum_value (name_of value) ~value) values)

let make_cause_typ ~task ~board_post =
  let typ = Schema.union "KeeperTurnCause" in
  let schedule =
    Schema.add_type typ
      (Schema.obj "KeeperTurnScheduleCause"
         ~fields:
           [ Schema.field "scheduleId"
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ (schedule_id, (_ : string option)) -> schedule_id)
           ; Schema.field "title"
               ~doc:
                 "The title of the schedule's wake as it is now, its secrets replaced. \
                  Null when it was given none, when the schedule is gone or now wakes \
                  another Keeper, and when the schedule store could not be read."
               ~typ:Schema.string
               ~args:Arg.[]
               ~resolve:(fun _ ((_ : string), title) -> title)
           ])
  in
  let held_task =
    Schema.add_type typ
      (Schema.obj "KeeperTurnTaskCause"
         ~fields:
           [ Schema.field "taskId"
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ task_id -> task_id)
           ; Schema.io_field "task" ~typ:task.Graphql_node_ref.typ
               ~args:Arg.[]
               ~resolve:(fun info task_id -> task.Graphql_node_ref.read info.ctx task_id)
           ])
  in
  let post =
    Schema.add_type typ
      (Schema.obj "KeeperTurnBoardCause"
         ~fields:
           [ Schema.field "postId"
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ post_id -> post_id)
           ; Schema.io_field "post" ~typ:board_post.Graphql_node_ref.typ
               ~args:Arg.[]
               ~resolve:(fun info post_id -> board_post.Graphql_node_ref.read info.ctx post_id)
           ])
  in
  let other =
    Schema.add_type typ
      (Schema.obj "KeeperTurnOtherCause"
         ~fields:
           [ Schema.field "kind"
               ~typ:
                 (Schema.non_null
                    (enum "KeeperTurnOtherCauseKind" ~name_of:other_cause_name
                       Turns.all_of_other_cause))
               ~args:Arg.[]
               ~resolve:(fun _ (kind, (_ : string option)) -> kind)
           ; Schema.field "sender"
               ~doc:"Who sent it, as the sender's side wrote the name."
               ~typ:Schema.string
               ~args:Arg.[]
               ~resolve:(fun _ ((_ : Turns.other_cause), sender) -> sender)
           ])
  in
  let wrap = function
    | Turns.Schedule { schedule_id; title } -> schedule (schedule_id, title)
    | Turns.Task { task_id } -> held_task task_id
    | Turns.Board_post { post_id } -> post post_id
    | Turns.Other { kind; from } -> other (kind, from)
  in
  typ, wrap

let make_closing_typ () =
  let typ = Schema.union "KeeperTurnClosing" in
  let text =
    Schema.add_type typ
      (Schema.obj "KeeperTurnClosingText"
         ~fields:
           [ Schema.field "text"
               ~doc:"Markdown as the Keeper wrote it, its secrets replaced."
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ text -> text)
           ])
  in
  let absent =
    Schema.add_type typ
      (Schema.obj "KeeperTurnClosingAbsent"
         ~fields:
           [ Schema.field "reason"
               ~typ:
                 (Schema.non_null
                    (enum "KeeperTurnClosingAbsence" ~name_of:absence_name all_of_absence))
               ~args:Arg.[]
               ~resolve:(fun _ reason -> reason)
           ])
  in
  let unavailable =
    Schema.add_type typ
      (Schema.obj "KeeperTurnClosingUnavailable"
         ~fields:
           [ Schema.field "detail"
               ~typ:(Schema.non_null Schema.string)
               ~args:Arg.[]
               ~resolve:(fun _ detail -> detail)
           ])
  in
  let wrap = function
    | Ok (Keeper_turn_closing.Text written) -> text written
    | Ok Keeper_turn_closing.Nothing_written -> absent Nothing_written
    | Ok Keeper_turn_closing.No_journal -> absent No_journal
    | Error detail -> unavailable detail
  in
  typ, wrap

let make_outcome_typ () =
  enum "KeeperTurnOutcome" ~name_of:outcome_name Keeper_turn_log.all_of_outcome

let make_bundle ~outcome_typ ~page_info_typ ~authorize ~keeper ~task ~board_post =
  let module Coop = Keeper_turn_collaboration in
  let execution_typ =
    Schema.obj "KeeperTurnCollaborationExecution"
      ~fields:
        [ Schema.field "turnRef" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (e : Coop.execution) -> Ids.Turn_ref.to_string e.turn_ref)
        ; Schema.field "openedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Coop.execution) -> e.opened_at)
        ; Schema.field "closedAt" ~typ:(Schema.non_null Schema.float) ~args:Arg.[]
            ~resolve:(fun _ (e : Coop.execution) -> e.closed_at)
        ]
  in
  let relation_typ =
    Schema.enum "KeeperTurnCollaborationRelation"
      ~values:[Schema.enum_value "DISPATCHED" ~value:Coop.Dispatched;
               Schema.enum_value "RECEIVED" ~value:Coop.Received]
  in
  let state_typ =
    Schema.enum "KeeperTurnCollaborationState"
      ~values:
        [ Schema.enum_value "QUEUED" ~value:Coop.Queued
        ; Schema.enum_value "RUNNING" ~value:Coop.Running
        ; Schema.enum_value "SUCCEEDED" ~value:Coop.Succeeded
        ; Schema.enum_value "FAILED" ~value:Coop.Failed
        ; Schema.enum_value "CANCELLED" ~value:Coop.Cancelled
        ; Schema.enum_value "UNKNOWN" ~value:Coop.Unknown ]
  in
  let branch_typ =
    Schema.obj "KeeperTurnCollaborationBranch"
      ~fields:
        [ Schema.field "relation" ~typ:(Schema.non_null relation_typ) ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.relation)
        ; Schema.field "peer" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.peer)
        ; Schema.field "operationRef" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.operation_ref)
        ; Schema.field "state" ~typ:(Schema.non_null state_typ) ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.state)
        ; Schema.field "createdAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.created_at)
        ; Schema.field "startedAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.started_at)
        ; Schema.field "settledAt" ~typ:Schema.float ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.settled_at)
        ; Schema.field "execution" ~typ:execution_typ ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.execution)
        ; Schema.field "returns"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null execution_typ))) ~args:Arg.[]
            ~resolve:(fun _ (b : Coop.branch) -> b.returns)
        ]
  in
  let reply_status_typ =
    Schema.enum "KeeperTurnCollaborationReplyStatus"
      ~values:[Schema.enum_value "AVAILABLE" ~value:`Available;
               Schema.enum_value "MISSING" ~value:`Missing;
               Schema.enum_value "AMBIGUOUS" ~value:`Ambiguous;
               Schema.enum_value "UNREADABLE" ~value:`Unreadable]
  in
  let reply_typ =
    Schema.obj "KeeperTurnCollaborationReply"
      ~fields:
        [ Schema.field "status" ~typ:(Schema.non_null reply_status_typ) ~args:Arg.[]
            ~resolve:(fun _ -> function
              | Coop.Text _ -> `Available | Missing -> `Missing
              | Ambiguous -> `Ambiguous | Unreadable -> `Unreadable)
        ; Schema.field "text" ~typ:Schema.string ~args:Arg.[]
            ~resolve:(fun _ -> function
              | Coop.Text text -> Some text | Missing | Ambiguous | Unreadable -> None)
        ]
  in
  let handoff_typ =
    Schema.obj "KeeperTurnApprovalHandoff"
      ~fields:
        [ Schema.field "turns"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null execution_typ))) ~args:Arg.[]
            ~resolve:(fun _ (h : Coop.handoff) -> h.turns)
        ; Schema.field "pending" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (h : Coop.handoff) -> h.pending)
        ]
  in
  let collaboration_typ =
    Schema.obj "KeeperTurnCollaboration"
      ~fields:
        [ Schema.field "branches"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null branch_typ))) ~args:Arg.[]
            ~resolve:(fun _ (c : Coop.t) -> c.branches)
        ; Schema.field "partial" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
            ~resolve:(fun _ (c : Coop.t) -> c.partial)
        ; Schema.io_field "approvalHandoff"
            ~doc:"Completed turns that received decisions handed over by this reply's request. Receiving a decision does not prove execution."
            ~typ:handoff_typ ~args:Arg.[]
            ~resolve:(fun info (c : Coop.t) ->
              let* auth = authorize info.ctx ~parent:"Query" ~field:"keeperTurnCollaboration" in
              Ok (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Coop.approval_handoff ~config:auth.config ~reads_keeper:auth.reads_keeper c)))
        ; Schema.io_field "reply" ~typ:reply_typ
            ~args:Arg.[arg "peer" ~typ:(non_null string);
                       arg "operationRef" ~typ:(non_null string);
                       arg "executionTurnRef" ~typ:(non_null string)]
            ~resolve:(fun info (c : Coop.t) peer operation_ref execution_turn_ref ->
              let* auth = authorize info.ctx ~parent:"Query" ~field:"keeperTurnCollaboration" in
              Ok (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                Coop.reply ~config:auth.config ~reads_keeper:auth.reads_keeper c
                  ~peer ~operation_ref ~execution_turn_ref)))
        ]
  in
  let service_typ =
    Schema.obj "KeeperTurnService"
      ~fields:
        [ Schema.field "providerId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (use : Turns.service_use) -> use.provider_id)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (use : Turns.service_use) -> use.label)
        ; Schema.field "calls"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (use : Turns.service_use) -> use.calls)
        ; Schema.field "failed"
            ~doc:"The calls among them that ended in failure."
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (use : Turns.service_use) -> use.failed)
        ; Schema.field "held"
            ~doc:
              "The calls among them that were put to an approval, so the turn sent \
               nothing. A call that an approval lets through later is not in any turn."
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (use : Turns.service_use) -> use.held)
        ]
  in
  let subject_typ =
    Schema.obj "KeeperTurnSubject"
      ~doc:
        "Something of a service that the turn's calls worked on, such as a pull \
         request. Two turns with the same providerId, label and reference worked \
         on the same thing."
      ~fields:
        [ Schema.field "providerId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.subject) -> s.provider_id)
        ; Schema.field "label"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.subject) -> s.subject.label)
        ; Schema.field "reference"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.subject) -> s.subject.id)
        ; Schema.field "opaque"
            ~doc:"The reference says nothing to a person: show the label alone."
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.subject) -> s.subject.opaque)
        ; Schema.field "url" ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : Turns.subject) -> s.subject.url)
        ]
  in
  let cause_typ, wrap_cause = make_cause_typ ~task ~board_post in
  let closing_typ, wrap_closing = make_closing_typ () in
  let turn_typ =
    Schema.obj "KeeperTurn"
      ~doc:"One finished turn of a Keeper."
      ~fields:
        [ Schema.field "id" ~typ:(Schema.non_null Schema.guid)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) ->
              Graphql_node_ref.encode
                (Graphql_node_ref.Keeper_turn
                   { keeper_name = turn.position.keeper_name; turn_ref = turn.turn_ref }))
        ; Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.position.keeper_name)
        ; Schema.io_field "keeper" ~typ:keeper.Graphql_node_ref.typ
            ~args:Arg.[]
            ~resolve:(fun info (turn : Turns.turn) ->
              keeper.Graphql_node_ref.read info.ctx turn.position.keeper_name)
        ; Schema.field "turnRef"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> Ids.Turn_ref.to_string turn.turn_ref)
        ; Schema.field "openedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.opened_at)
        ; Schema.field "closedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.position.closed_at)
        ; Schema.field "callsUntil"
            ~doc:"Exclusive upper bound of this turn's tool-call window, starting at openedAt."
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.calls_until)
        ; Schema.field "outcome"
            ~typ:(Schema.non_null outcome_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.outcome)
        ; Schema.field "cause"
            ~doc:"What woke the turn. Turns with the same schedule, Task or post are one thread."
            ~typ:(Schema.non_null cause_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> wrap_cause turn.cause)
        ; Schema.field "services"
            ~doc:"The connected services the turn called, in the order it first did."
            ~typ:(Schema.non_null (Schema.list (Schema.non_null service_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.services)
        ; Schema.field "subjects"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null subject_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> turn.subjects)
        ; Schema.field "closing"
            ~doc:"What the turn wrote after its last tool call."
            ~typ:(Schema.non_null closing_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (turn : Turns.turn) -> wrap_closing turn.closing)
        ]
  in
  let unread_typ =
    Schema.obj "ConnectorTurnsUnread"
      ~doc:
        "A Keeper whose records do not all say what the page needs, and which record \
         it is."
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Turns.unread) -> u.keeper_name)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : Turns.unread) -> u.detail)
        ]
  in
  let connection_typ =
    Schema.obj "ConnectorTurnsConnection"
      ~fields:
        (Graphql_relay_fields.page_fields
           ~edge_typ:(Graphql_relay_fields.edge ~prefix:"ConnectorTurns" turn_typ)
           ~page_info_typ
           ~edges:(fun (c : connection) -> c.edges)
           ~page_info:(fun (c : connection) -> c.page_info)
         @ [ Schema.field "lookedBackTo"
               ~doc:
                 "When the oldest finished turn this page looked at closed, whether or \
                  not it is one of the edges. pageInfo.endCursor stands there. Null when \
                  there was none to look at."
               ~typ:Schema.float
               ~args:Arg.[]
               ~resolve:(fun _ (c : connection) -> c.looked_back_to)
           ; Schema.field "unread"
               ~doc:
                 "Keepers of whom a turn, or a subject of a turn, may be missing from \
                  this page."
               ~typ:(Schema.non_null (Schema.list (Schema.non_null unread_typ)))
               ~args:Arg.[]
               ~resolve:(fun _ (c : connection) -> c.unread)
           ; Schema.field "hiddenKeepers"
               ~doc:"How many of the Keepers asked for this reader may not read."
               ~typ:(Schema.non_null Schema.int)
               ~args:Arg.[]
               ~resolve:(fun _ (c : connection) -> c.hidden_keepers)
           ])
  in
  { turn_typ
  ; query_fields =
      [ Schema.io_field "connectorTurns"
          ~doc:
            "Finished turns in which a Keeper used a connected service, the latest to \
             finish first. Ask for first, and after for the turns that follow a cursor, \
             or for last with before for the turns that finished since a page's start \
             cursor. A turn that had only just finished then comes again. A page looks \
             at a bounded number of turns, so it can hold fewer than first and still have \
             a next page. The last page ends where the tool-call ledger does. A page of \
             newer turns that says it has a previous page may hold none of them: read \
             the first page again."
          ~typ:(Schema.non_null connection_typ)
          ~args:
            Arg.
              [ Arg.arg "first" ~typ:Arg.int
              ; Arg.arg "after" ~typ:Arg.string
              ; Arg.arg "last" ~typ:Arg.int
              ; Arg.arg "before" ~typ:Arg.string
              ; Arg.arg "keepers" ~typ:(Arg.list (Arg.non_null Arg.string))
              ]
          ~resolve:(fun info () first after last before keepers ->
            let* auth = authorize info.ctx ~parent:"Query" ~field:"connectorTurns" in
            let* direction = direction_of ~first ~after ~last ~before in
            read auth ~direction ~keepers)
      ; Schema.io_field "keeperTurnCollaboration"
          ~doc:"Delegations and returns for one exact closed turn. A null result is not an empty history."
          ~typ:collaboration_typ
          ~args:Arg.[arg "keeperName" ~typ:(non_null string); arg "turnRef" ~typ:(non_null string)]
          ~resolve:(fun info () keeper_name reference ->
            let* auth = authorize info.ctx ~parent:"Query" ~field:"keeperTurnCollaboration" in
            match Ids.Turn_ref.of_string reference with
            | None -> Error (Gql_field_error.Failed "invalid turnRef")
            | Some turn_ref when not (String.equal (Ids.Turn_ref.to_string turn_ref) reference) ->
                Error (Gql_field_error.Failed "noncanonical turnRef")
            | Some turn_ref ->
                Ok (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Coop.read ~config:auth.config ~reads_keeper:auth.reads_keeper ~keeper_name ~turn_ref)))
      ]
  }
