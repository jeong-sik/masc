
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1



module Nat :
 sig
 end

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

val free : ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) -> bool

val pick :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> ('a1 * 'a2) list -> ('a1 * 'a2)
  option

type scope =
| Private
| Scoped

val eligible :
  ('a1 -> 'a1 -> bool) -> scope -> bool -> 'a1 -> 'a1 option -> bool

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

val relevance_of : basis -> relevance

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

val occupied : ('a1, 'a2, 'a3) phase -> bool

val settled : ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) outcome option

val step :
  scope -> ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) action -> ('a1, 'a2, 'a3)
  phase option

val transition :
  ('a4 -> 'a4 -> bool) -> scope -> 'a4 -> 'a4 -> ('a1, 'a2, 'a3) phase ->
  ('a1, 'a2, 'a3) action -> ('a1, 'a2, 'a3) phase option

val issue_allowed :
  ('a4 -> 'a4 -> bool) -> scope -> 'a4 -> 'a4 -> ('a1, 'a2, 'a3) phase ->
  clearance -> bool

type observation =
| Unresolved
| Destination_closed

val quarantined : ('a1, 'a2, 'a3) phase -> observation -> bool

val held : bool -> ('a1, 'a2, 'a3) phase -> observation -> bool

val schedule :
  ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> 'a1 list -> ('a1 * 'a2) list ->
  ('a1 * 'a2) option

val replay_delivery : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> delivery

val reserve :
  ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 list -> 'a1 list -> ('a1 * 'a2)
  list -> ('a1 * 'a2) list

val prepared : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool

val may_launch : bool -> bool -> bool

type admission =
| Released
| Revalidate
| Run

val model_admission : bool -> bool -> bool -> admission

val before_request : 'a1 option -> (unit -> 'a1 option) -> 'a1 option

val duty_first : ('a1 -> bool) -> bool -> 'a1 list -> 'a1 list

val duty_at : ('a1 -> bool) -> ('a1 -> bool) -> bool -> 'a1 -> bool

val blocked : bool -> bool -> bool -> bool -> bool -> bool

val intake_order :
  ('a1 -> bool) -> ('a1 -> bool) -> bool -> bool -> bool -> bool -> bool ->
  'a1 list -> 'a1 list

val allow_peek : bool -> bool -> bool

val question_guard :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> clearance option

val next_grace : int -> int -> int

type journal_gate =
| Available
| Interrupted
| Recovered
| Parked

val lost_read : journal_gate -> journal_gate

val recovery_committed : journal_gate -> ('a1, 'a2, 'a3) phase -> journal_gate

val can_recheck : journal_gate -> bool

val certified : ('a2 -> bool) -> scope -> ('a1, 'a2, 'a3) phase -> bool

val recallable :
  ('a4 -> 'a4 -> bool) -> ('a5 -> 'a5 -> bool) -> ('a2 -> bool) -> scope ->
  'a4 -> 'a4 -> 'a5 -> 'a5 -> ('a1, 'a2, 'a3) phase -> bool

type exposure =
| Inline_proposal
| Historical_link
| Capacity_link

val project_previous : basis -> bool -> bool -> exposure

val read_proposal : bool -> bool -> ('a1, 'a2, 'a3) phase -> 'a1 option

val retained_basis :
  ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> 'a2 option -> 'a2
  option

type round_observation =
| Preparing
| Received
| Restored

type round_position =
| Before_response
| After_response

val observe_round : round_position -> round_observation -> round_position

val tool_followup : round_position -> bool -> bool

val unique_goal : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1 option

val seal_evidence : bool -> bool -> 'a1 option -> 'a1 option

type body_stage =
| Local_limit
| Provider_413

type body_action =
| Fit_locally
| Refused_body
| Fence_response

val body_decision : body_stage -> bool -> body_action

val local_retry : bool -> bool -> bool -> bool

type 'id conversation_key =
| SlackThread of 'id * 'id * 'id
| DiscordChannel of 'id * 'id

val same_conversation :
  ('a1 -> 'a1 -> bool) -> 'a1 conversation_key -> 'a1 conversation_key -> bool

val same_reader :
  ('a1 -> 'a1 -> bool) -> 'a1 conversation_key -> 'a1 conversation_key ->
  bool -> bool -> bool -> bool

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

val route_operation :
  operation_record -> operation_record -> bool -> operation_path

val dialogue_grant : bool -> bool -> bool -> bool -> bool

type reply_check =
| Check_step
| No_proposal
| Bad_receipt

val check_reply :
  ('a1 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) action ->
  reply_check

val shares_destination :
  ('a1 -> 'a1 -> bool) -> 'a1 conversation_key option -> 'a1 conversation_key
  option -> bool

type 'd channel_line =
| Spoken of 'd
| Reply_unknown
| Reply_cancelled

val channel_history :
  ('a1 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) outcome -> 'a1 channel_line option

val handed_back : ('a1, 'a2, 'a3) phase -> bool

val native_route :
  operation_record -> operation_record -> bool -> bool -> bool -> bool ->
  operation_path

val may_claim_turn :
  ('a1 -> 'a1 -> bool) -> 'a1 conversation_key option -> 'a1 conversation_key
  list option -> bool

val same_dialogue_owner :
  ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 option -> bool

val room_predecessor : bool -> ('a1, 'a2, 'a3) phase -> bool

val writer_left_room : ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) phase -> bool

val retry_observation : bool -> bool -> bool -> bool -> bool

val handoff_capacity : int -> int

type release_state =
| Dormant
| Notifying
| Notify_again

val signal_release : release_state -> release_state

val finish_release : release_state -> release_state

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

val original_turn : bool -> alias_evidence -> turn_identity

val turn_record : turn_identity -> bool -> operation_record

val new_turn_key : bool -> 'a1 -> 'a1 -> 'a1
