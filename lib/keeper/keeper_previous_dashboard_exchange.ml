module Store = Keeper_chat_store
module D = Keeper_chat_delivery_identity

type row = Store.chat_message
type input = { sender : Authz_types.User_id.t; row : row; id : D.Request_id.t }
type answer = { request : D.Request_id.t; row : row; shown : bool }

type t =
  | Start
  | Current of input
  | Answer of input * answer
  | Missing of row * answer
  | End

let start = Start
let interrupted = End
let seeking = function
  | Current _ | Answer _ -> true
  | Start | Missing _ | End -> false

let missing = function
  | Missing (question, answer) -> Some (question, answer.row, answer.shown)
  | Start | Current _ | Answer _ | End -> None

let same_lane (a : row) (b : row) =
  Option.equal Surface_ref.equal a.surface b.surface
  && Option.equal String.equal a.conversation_id b.conversation_id
  && Option.equal String.equal a.workspace_id b.workspace_id

let owner (row : row) =
  match Keeper_surface_read.user_line_writer row with
  | Outside_text_laws.Masc_person person -> Some person
  | Slack_account _ | Discord_account _ | Operator_console | Bot_app _
  | Web_domain _ | Addon_output _ | Workspace | Unknown_writer -> None

let input (row : row) =
  let open Option.Syntax in
  let* sender = owner row in
  let* provenance = row.delivery_provenance in
  if not (D.transcript_slot_equal provenance.transcript_slot D.Accepted_user) then None
  else
    match provenance.delivery_key with
    | Operation id -> Some { sender; row; id }
    | Operation_checkpoint _ | Operation_native _ | Workspace_message _
    | Connector_message _ | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ -> None

let answered (row : row) =
  let open Option.Syntax in
  let* provenance = row.delivery_provenance in
  let* _turn = row.turn_ref in
  if not (D.transcript_slot_equal provenance.transcript_slot D.Terminal_result) then None
  else
    match provenance.delivery_key with
    | Operation id | Operation_native { operation_id = id; _ } -> Some id
    | Operation_checkpoint _ | Workspace_message _ | Connector_message _
    | Approval_lifecycle _ | Autonomous_turn _ | Operator_reply _ -> None

(* Walk back only as far as the preceding dashboard user. A different
   reader, an unanswered input or a second candidate closes the search.
   In particular we cannot step over them to revive an older exchange. *)
let user state ~supplied ~shown row =
  match state, input row with
  | Start, Some current when supplied row -> Current current
  | Answer (current, answer), Some earlier
    when not shown && not (supplied row)
         && Authz_types.User_id.equal current.sender earlier.sender
         && same_lane current.row row
         && not (D.Request_id.equal current.id earlier.id)
         && D.Request_id.equal earlier.id answer.request ->
      Missing (row, answer)
  | (Start | Current _ | Answer _), (Some _ | None) -> End
  | (End | Missing _), _ -> state

let read state ~supplied ~shown (row : row) =
  match row.surface with
  | Some (Surface_ref.Dashboard _) ->
      (match row.role with
       | User -> user state ~supplied ~shown row
       | Assistant ->
           (match state with
            | Current current ->
                (match answered row with
                 | Some request when same_lane current.row row ->
                     Answer (current, { request; row; shown })
                 | Some _ | None -> End)
            | Answer _ -> End
            | Start | End | Missing _ -> state)
       | Request_failure -> End
       | Tool | System -> state)
  | Some (Slack _ | Discord _ | Webhook _ | Agent | Broadcast | Gate _) -> state
  | None ->
      (match row.role with
       | User -> End
       | Assistant | Tool | System | Request_failure -> state)
