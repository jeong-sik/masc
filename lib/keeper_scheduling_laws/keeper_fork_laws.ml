
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x



module Nat =
 struct
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

(** val free : ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) -> bool **)

let free same occupied0 r =
  negb (existsb (same (fst r)) occupied0)

(** val pick :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> ('a1 * 'a2) list ->
    ('a1 * 'a2) option **)

let pick same slots occupied0 waiting =
  if (<) (Stdlib.List.length occupied0) slots
  then find (free same occupied0) waiting
  else None

type scope =
| Private
| Scoped

(** val eligible :
    ('a1 -> 'a1 -> bool) -> scope -> bool -> 'a1 -> 'a1 option -> bool **)

let eligible equal mode reactive expected = function
| Some live ->
  (&&) (equal expected live)
    (match mode with
     | Private -> true
     | Scoped -> reactive)
| None -> false

type clearance =
| Authorized
| Revoked
| Stale
| Unreadable

type delivery =
| Accepted
| Already_accepted
| Not_confirmed

type basis =
| Same_basis
| Changed_basis
| Missing_basis

type relevance =
| Current
| Historical

(** val relevance_of : basis -> relevance **)

let relevance_of = function
| Same_basis -> Current
| Changed_basis -> Historical
| Missing_basis -> Historical

type ('draft, 'receipt, 'problem) outcome =
| Proposed of 'draft
| Applied of 'draft * 'receipt
| Failed of 'problem
| Cancelled
| Uncertain of 'draft * 'problem

type ('draft, 'receipt, 'problem) phase =
| Awaiting_snapshot
| Waiting
| Running
| Stopping
| Dispatching of 'draft
| Ready of ('draft, 'receipt, 'problem) outcome
| Joined of ('draft, 'receipt, 'problem) outcome

type ('draft, 'receipt, 'problem) action =
| Seal of clearance
| Start
| Stop
| Stopped
| Return of 'draft
| Dispatch of 'draft * clearance
| Confirm of 'receipt
| Reject of 'problem
| Unknown of 'problem
| Recover of 'problem
| Join of delivery

(** val occupied : ('a1, 'a2, 'a3) phase -> bool **)

let occupied = function
| Awaiting_snapshot -> false
| Waiting -> false
| Running -> true
| Stopping -> true
| Dispatching _ -> true
| Ready _ -> false
| Joined _ -> false

(** val settled : ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) outcome option **)

let settled = function
| Awaiting_snapshot -> None
| Waiting -> None
| Running -> None
| Stopping -> None
| Dispatching _ -> None
| Ready o -> Some o
| Joined o -> Some o

(** val step :
    scope -> ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) action -> ('a1, 'a2,
    'a3) phase option **)

let step mode s a =
  match s with
  | Awaiting_snapshot ->
    (match a with
     | Seal auth ->
       (match auth with
        | Authorized ->
          (match mode with
           | Private -> None
           | Scoped -> Some Waiting)
        | Revoked -> None
        | Stale -> None
        | Unreadable -> None)
     | Start -> None
     | Stop -> Some (Ready Cancelled)
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject p -> Some (Ready (Failed p))
     | Unknown _ -> None
     | Recover _ -> None
     | Join _ -> None)
  | Waiting ->
    (match a with
     | Seal _ -> None
     | Start -> Some Running
     | Stop -> Some (Ready Cancelled)
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> None
     | Join _ -> None)
  | Running ->
    (match a with
     | Seal _ -> None
     | Start -> None
     | Stop -> Some Stopping
     | Stopped -> None
     | Return d -> Some (Ready (Proposed d))
     | Dispatch (d, auth) ->
       (match auth with
        | Authorized ->
          (match mode with
           | Private -> None
           | Scoped -> Some (Dispatching d))
        | Revoked -> None
        | Stale -> None
        | Unreadable -> None)
     | Confirm _ -> None
     | Reject p -> Some (Ready (Failed p))
     | Unknown _ -> None
     | Recover _ -> Some Waiting
     | Join _ -> None)
  | Stopping ->
    (match a with
     | Seal _ -> None
     | Start -> None
     | Stop -> None
     | Stopped -> Some (Ready Cancelled)
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> Some (Ready Cancelled)
     | Join _ -> None)
  | Dispatching d ->
    (match a with
     | Seal _ -> None
     | Start -> None
     | Stop -> None
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm r -> Some (Ready (Applied (d, r)))
     | Reject p -> Some (Ready (Failed p))
     | Unknown p -> Some (Ready (Uncertain (d, p)))
     | Recover p -> Some (Ready (Uncertain (d, p)))
     | Join _ -> None)
  | Ready o ->
    (match a with
     | Seal _ -> None
     | Start -> None
     | Stop -> None
     | Stopped -> None
     | Return _ -> None
     | Dispatch (_, _) -> None
     | Confirm _ -> None
     | Reject _ -> None
     | Unknown _ -> None
     | Recover _ -> None
     | Join ack ->
       (match ack with
        | Accepted -> Some (Joined o)
        | Already_accepted -> Some (Joined o)
        | Not_confirmed -> None))
  | Joined _ -> None

(** val transition :
    ('a4 -> 'a4 -> bool) -> scope -> 'a4 -> 'a4 -> ('a1, 'a2, 'a3) phase ->
    ('a1, 'a2, 'a3) action -> ('a1, 'a2, 'a3) phase option **)

let transition equal mode current expected s a =
  if equal current expected then step mode s a else None

(** val issue_allowed :
    ('a4 -> 'a4 -> bool) -> scope -> 'a4 -> 'a4 -> ('a1, 'a2, 'a3) phase ->
    clearance -> bool **)

let issue_allowed equal mode current expected s auth =
  match mode with
  | Private -> false
  | Scoped ->
    (match s with
     | Awaiting_snapshot -> false
     | Waiting -> false
     | Running -> false
     | Stopping -> false
     | Dispatching _ ->
       (match auth with
        | Authorized -> equal current expected
        | Revoked -> false
        | Stale -> false
        | Unreadable -> false)
     | Ready _ -> false
     | Joined _ -> false)

type observation =
| Unresolved
| Destination_closed

(** val quarantined : ('a1, 'a2, 'a3) phase -> observation -> bool **)

let quarantined s obs =
  match settled s with
  | Some o ->
    (match o with
     | Proposed _ -> false
     | Applied (_, _) -> false
     | Failed _ -> false
     | Cancelled -> false
     | Uncertain (_, _) ->
       (match obs with
        | Unresolved -> true
        | Destination_closed -> false))
  | None -> false

(** val held : bool -> ('a1, 'a2, 'a3) phase -> observation -> bool **)

let held channel s obs =
  (&&) (negb channel) (quarantined s obs)

(** val schedule :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> 'a1 list -> ('a1 * 'a2) list
    -> ('a1 * 'a2) option **)

let schedule same slots busy holds waiting =
  pick same slots busy (Stdlib.List.filter (free same holds) waiting)

(** val replay_delivery :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> delivery **)

let replay_delivery equal expected = function
| Some seen -> if equal expected seen then Already_accepted else Not_confirmed
| None -> Not_confirmed

(** val reserve :
    ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 list -> 'a1 list -> ('a1 * 'a2)
    list -> ('a1 * 'a2) list **)

let reserve same =
  let rec reserve0 fuel slots busy holds waiting =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ -> [])
      (fun n ->
      match schedule same slots busy holds waiting with
      | Some r -> r :: (reserve0 n slots ((fst r) :: busy) holds waiting)
      | None -> [])
      fuel
  in reserve0

(** val prepared : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

let prepared equal now = function
| Some prior -> equal now prior
| None -> false

(** val may_launch : bool -> bool -> bool **)

let may_launch busy_at_scan busy_now =
  (&&) (negb busy_at_scan) (negb busy_now)

type admission =
| Released
| Revalidate
| Run

(** val model_admission : bool -> bool -> bool -> admission **)

let model_admission reserved same_owner same_station =
  if reserved
  then if (&&) same_owner same_station then Run else Revalidate
  else Released

(** val before_request : 'a1 option -> (unit -> 'a1 option) -> 'a1 option **)

let before_request previous check =
  match previous with
  | Some why -> Some why
  | None -> check ()

(** val duty_first : ('a1 -> bool) -> bool -> 'a1 list -> 'a1 list **)

let duty_first is_duty urgent rows =
  if urgent
  then Stdlib.List.append (Stdlib.List.filter is_duty rows)
         (Stdlib.List.filter (fun x -> negb (is_duty x)) rows)
  else rows

(** val duty_at : ('a1 -> bool) -> ('a1 -> bool) -> bool -> 'a1 -> bool **)

let duty_at scheduled carried periodic x =
  (||) (scheduled x) ((&&) periodic (carried x))

(** val blocked : bool -> bool -> bool -> bool -> bool -> bool **)

let blocked exclusive reactive proactive periodic resume =
  (&&) exclusive
    (negb ((||) ((||) reactive resume) ((&&) proactive periodic)))

(** val intake_order :
    ('a1 -> bool) -> ('a1 -> bool) -> bool -> bool -> bool -> bool -> bool ->
    'a1 list -> 'a1 list **)

let intake_order scheduled carried exclusive reactive proactive periodic resume =
  duty_first (duty_at scheduled carried periodic)
    (blocked exclusive reactive proactive periodic resume)

(** val allow_peek : bool -> bool -> bool **)

let allow_peek slack_batch slack_grant =
  negb ((||) slack_batch slack_grant)

(** val question_guard :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> clearance option **)

let question_guard same sealed = function
| Some live -> if same sealed live then None else Some Stale
| None -> Some Revoked

(** val next_grace : int -> int -> int **)

let next_grace prior elapsed =
  Stdlib.Int.max prior (Stdlib.Int.succ elapsed)

type journal_gate =
| Available
| Interrupted
| Recovered
| Parked

(** val lost_read : journal_gate -> journal_gate **)

let lost_read = function
| Available -> Interrupted
| Interrupted -> Parked
| Recovered -> Parked
| Parked -> Parked

(** val recovery_committed :
    journal_gate -> ('a1, 'a2, 'a3) phase -> journal_gate **)

let recovery_committed gate row =
  match gate with
  | Available -> gate
  | Interrupted ->
    (match row with
     | Awaiting_snapshot -> gate
     | Waiting -> Recovered
     | Running -> gate
     | Stopping -> gate
     | Dispatching _ -> gate
     | Ready _ -> gate
     | Joined _ -> gate)
  | Recovered -> gate
  | Parked -> gate

(** val can_recheck : journal_gate -> bool **)

let can_recheck = function
| Available -> true
| Interrupted -> false
| Recovered -> true
| Parked -> false

(** val certified :
    ('a2 -> bool) -> scope -> ('a1, 'a2, 'a3) phase -> bool **)

let certified verified mode s =
  match mode with
  | Private ->
    (match settled s with
     | Some o ->
       (match o with
        | Proposed _ -> true
        | Applied (_, _) -> false
        | Failed _ -> false
        | Cancelled -> false
        | Uncertain (_, _) -> false)
     | None -> false)
  | Scoped ->
    (match settled s with
     | Some o ->
       (match o with
        | Proposed _ -> false
        | Applied (_, r) -> verified r
        | Failed _ -> false
        | Cancelled -> false
        | Uncertain (_, _) -> false)
     | None -> false)

(** val recallable :
    ('a4 -> 'a4 -> bool) -> ('a5 -> 'a5 -> bool) -> ('a2 -> bool) -> scope ->
    'a4 -> 'a4 -> 'a5 -> 'a5 -> ('a1, 'a2, 'a3) phase -> bool **)

let recallable same earlier verified mode target origin position prior s =
  (&&) ((&&) (same target origin) (earlier prior position))
    (certified verified mode s)

type exposure =
| Inline_proposal
| Historical_link
| Capacity_link

(** val project_previous : basis -> bool -> bool -> exposure **)

let project_previous b same_task room =
  match relevance_of b with
  | Current ->
    if same_task
    then if room then Inline_proposal else Capacity_link
    else Historical_link
  | Historical -> Historical_link

(** val read_proposal :
    bool -> bool -> ('a1, 'a2, 'a3) phase -> 'a1 option **)

let read_proposal explicit authorized s =
  if (&&) explicit authorized
  then (match settled s with
        | Some o ->
          (match o with
           | Proposed d -> Some d
           | Applied (_, _) -> None
           | Failed _ -> None
           | Cancelled -> None
           | Uncertain (_, _) -> None)
        | None -> None)
  else None

(** val retained_basis :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> 'a2 option -> 'a2
    option **)

let retained_basis same_task continuous expected observed source =
  match observed with
  | Some actual ->
    if (&&) continuous (same_task expected actual) then source else None
  | None -> None

type round_observation =
| Preparing
| Received
| Restored

type round_position =
| Before_response
| After_response

(** val observe_round :
    round_position -> round_observation -> round_position **)

let observe_round p = function
| Preparing -> p
| Received -> After_response
| Restored -> After_response

(** val tool_followup : round_position -> bool -> bool **)

let tool_followup p ends_in_tool =
  match p with
  | Before_response -> false
  | After_response -> ends_in_tool

(** val unique_goal :
    ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let unique_goal alias exact rows =
  match Stdlib.List.filter alias rows with
  | [] -> None
  | r :: l ->
    (match l with
     | [] -> if exact r then Some r else None
     | _ :: _ -> None)

(** val seal_evidence : bool -> bool -> 'a1 option -> 'a1 option **)

let seal_evidence held0 active candidate =
  if (&&) held0 active then candidate else None

type body_stage =
| Local_limit
| Provider_413

type body_action =
| Fit_locally
| Refused_body
| Fence_response

(** val body_decision : body_stage -> bool -> body_action **)

let body_decision stage = function
| true -> Fence_response
| false ->
  (match stage with
   | Local_limit -> Fit_locally
   | Provider_413 -> Refused_body)

(** val local_retry : bool -> bool -> bool -> bool **)

let local_retry permitted reduced settled0 =
  (&&) ((&&) permitted reduced) settled0

type 'id conversation_key =
| SlackThread of 'id * 'id * 'id
| DiscordChannel of 'id * 'id

(** val same_conversation :
    ('a1 -> 'a1 -> bool) -> 'a1 conversation_key -> 'a1 conversation_key ->
    bool **)

let same_conversation eq_id a b =
  match a with
  | SlackThread (t, c, r) ->
    (match b with
     | SlackThread (t', c', r') ->
       (&&) ((&&) (eq_id t t') (eq_id c c')) (eq_id r r')
     | DiscordChannel (_, _) -> false)
  | DiscordChannel (g, c) ->
    (match b with
     | SlackThread (_, _, _) -> false
     | DiscordChannel (g', c') -> (&&) (eq_id g g') (eq_id c c'))

(** val same_reader :
    ('a1 -> 'a1 -> bool) -> 'a1 conversation_key -> 'a1 conversation_key ->
    bool -> bool -> bool -> bool **)

let same_reader eq_id a b speaker binding lifetime =
  (&&) ((&&) ((&&) (same_conversation eq_id a b) speaker) binding) lifetime

type operation_record =
| Unseen
| Matching
| Conflict
| Unavailable_record

type operation_path =
| Queue_turn
| Start_dialogue
| Reuse_turn
| Reuse_dialogue
| Refuse_operation

(** val route_operation :
    operation_record -> operation_record -> bool -> operation_path **)

let route_operation turn fork permitted =
  match turn with
  | Unseen ->
    (match fork with
     | Unseen -> if permitted then Start_dialogue else Queue_turn
     | Matching -> Reuse_dialogue
     | Conflict -> Refuse_operation
     | Unavailable_record -> Refuse_operation)
  | Matching ->
    (match fork with
     | Unseen -> Reuse_turn
     | Matching -> Refuse_operation
     | Conflict -> Refuse_operation
     | Unavailable_record -> Refuse_operation)
  | Conflict -> Refuse_operation
  | Unavailable_record -> Refuse_operation

(** val dialogue_grant : bool -> bool -> bool -> bool -> bool **)

let dialogue_grant eligible0 bound reactive configured =
  (&&) ((&&) ((&&) eligible0 bound) reactive) configured

type reply_check =
| Check_step
| No_proposal
| Bad_receipt

(** val check_reply :
    ('a1 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) action
    -> reply_check **)

let check_reply verified s = function
| Seal _ -> Check_step
| Start -> Check_step
| Stop -> Check_step
| Stopped -> Check_step
| Return _ -> No_proposal
| Dispatch (_, _) -> Check_step
| Confirm r ->
  (match s with
   | Awaiting_snapshot -> Bad_receipt
   | Waiting -> Bad_receipt
   | Running -> Bad_receipt
   | Stopping -> Bad_receipt
   | Dispatching d -> if verified d r then Check_step else Bad_receipt
   | Ready _ -> Bad_receipt
   | Joined _ -> Bad_receipt)
| Reject _ -> Check_step
| Unknown _ -> Check_step
| Recover _ -> Check_step
| Join _ -> Check_step

(** val shares_destination :
    ('a1 -> 'a1 -> bool) -> 'a1 conversation_key option -> 'a1
    conversation_key option -> bool **)

let shares_destination eq_id a b =
  match a with
  | Some x ->
    (match b with
     | Some y -> same_conversation eq_id x y
     | None -> false)
  | None -> (match b with
             | Some _ -> false
             | None -> true)

type 'd channel_line =
| Spoken of 'd
| Reply_unknown
| Reply_cancelled

(** val channel_history :
    ('a1 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) outcome -> 'a1 channel_line option **)

let channel_history verified = function
| Proposed _ -> None
| Applied (d, r) -> if verified d r then Some (Spoken d) else None
| Failed _ -> None
| Cancelled -> Some Reply_cancelled
| Uncertain (_, _) -> Some Reply_unknown

(** val handed_back : ('a1, 'a2, 'a3) phase -> bool **)

let handed_back s =
  match settled s with
  | Some o ->
    (match o with
     | Proposed _ -> false
     | Applied (_, _) -> false
     | Failed _ -> true
     | Cancelled -> false
     | Uncertain (_, _) -> false)
  | None -> false

(** val native_route :
    operation_record -> operation_record -> bool -> bool -> bool -> bool ->
    operation_path **)

let native_route t f returned offered busy pending_turn =
  match f with
  | Unseen ->
    route_operation t f ((&&) ((&&) offered busy) (negb pending_turn))
  | Matching ->
    if returned
    then route_operation t Unseen false
    else route_operation t f ((&&) ((&&) offered busy) (negb pending_turn))
  | Conflict ->
    route_operation t f ((&&) ((&&) offered busy) (negb pending_turn))
  | Unavailable_record ->
    route_operation t f ((&&) ((&&) offered busy) (negb pending_turn))

(** val may_claim_turn :
    ('a1 -> 'a1 -> bool) -> 'a1 conversation_key option -> 'a1
    conversation_key list option -> bool **)

let may_claim_turn eq_id target outstanding =
  match target with
  | Some k ->
    (match outstanding with
     | Some active -> negb (existsb (same_conversation eq_id k) active)
     | None -> false)
  | None -> true

(** val same_dialogue_owner :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> bool **)

let same_dialogue_owner eq_id trace_equal expected = function
| Some actual -> (&&) trace_equal (eq_id expected actual)
| None -> false

(** val room_predecessor : bool -> ('a1, 'a2, 'a3) phase -> bool **)

let room_predecessor same s =
  (||) same (occupied s)

(** val writer_left_room :
    ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) phase -> bool **)

let writer_left_room s next =
  (&&) (occupied s) (negb (room_predecessor false next))

(** val retry_observation : bool -> bool -> bool -> bool -> bool **)

let retry_observation missing due changed ready =
  (||) ((||) ((||) missing due) changed) ready

(** val handoff_capacity : int -> int **)

let handoff_capacity slots =
  (fun z s n -> if n = 0 then z () else s (n - 1))
    (fun _ -> Stdlib.Int.succ 0)
    (fun _ -> slots)
    slots

type release_state =
| Dormant
| Notifying
| Notify_again

(** val signal_release : release_state -> release_state **)

let signal_release = function
| Dormant -> Notifying
| Notifying -> Notify_again
| Notify_again -> Notify_again

(** val finish_release : release_state -> release_state **)

let finish_release = function
| Dormant -> Dormant
| Notifying -> Dormant
| Notify_again -> Notifying

type alias_evidence =
| Absent_alias
| Separate_channel
| Same_event
| Unknown_alias

type turn_identity =
| No_turn
| Scoped_turn
| Legacy_turn
| Identity_conflict

(** val original_turn : bool -> alias_evidence -> turn_identity **)

let original_turn scoped = function
| Absent_alias -> if scoped then Scoped_turn else No_turn
| Separate_channel -> if scoped then Scoped_turn else No_turn
| Same_event -> if scoped then Identity_conflict else Legacy_turn
| Unknown_alias -> Identity_conflict

(** val turn_record : turn_identity -> bool -> operation_record **)

let turn_record id exact =
  match id with
  | No_turn -> Unseen
  | Scoped_turn -> if exact then Matching else Conflict
  | Legacy_turn -> if exact then Matching else Conflict
  | Identity_conflict -> Conflict

(** val new_turn_key : bool -> 'a1 -> 'a1 -> 'a1 **)

let new_turn_key connector wire scoped =
  if connector then scoped else wire
