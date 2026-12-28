
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type obligation_state =
| Obs_pending
| Obs_in_outbox
| Obs_source_lost

type awaiting =
| Aw_no_receipts
| Aw_receipt_pending
| Aw_receipts_arrived

type op_row_state =
| Op_queued
| Op_running
| Op_succeeded
| Op_failed
| Op_cancelled

type task_state =
| Tk_queued
| Tk_waiting
| Tk_ready
| Tk_running
| Tk_succeeded
| Tk_failed
| Tk_cancelled

type receipt_presence =
| Rp_written
| Rp_not_written

type wait_event =
| Ev_claim
| Ev_wait of receipt_presence
| Ev_resolve
| Ev_complete
| Ev_fail
| Ev_cancel
| Ev_restart

type step_outcome =
| Out_moves_to of task_state
| Out_stays
| Out_rejected

(** val all_tasks : task_state list **)

let all_tasks =
  Tk_queued :: (Tk_waiting :: (Tk_ready :: (Tk_running :: (Tk_succeeded :: (Tk_failed :: (Tk_cancelled :: []))))))

(** val all_events : wait_event list **)

let all_events =
  Ev_claim :: ((Ev_wait Rp_written) :: ((Ev_wait
    Rp_not_written) :: (Ev_resolve :: (Ev_complete :: (Ev_fail :: (Ev_cancel :: (Ev_restart :: [])))))))

(** val has_pending_obligation : obligation_state list -> bool **)

let rec has_pending_obligation = function
| [] -> false
| ob :: rest ->
  (match ob with
   | Obs_pending -> true
   | Obs_in_outbox -> has_pending_obligation rest
   | Obs_source_lost -> has_pending_obligation rest)

(** val derive_awaiting : obligation_state list -> awaiting **)

let derive_awaiting obs = match obs with
| [] -> Aw_no_receipts
| _ :: _ ->
  if has_pending_obligation obs
  then Aw_receipt_pending
  else Aw_receipts_arrived

(** val derive_task : op_row_state -> awaiting -> task_state **)

let derive_task op aw =
  match op with
  | Op_queued ->
    (match aw with
     | Aw_no_receipts -> Tk_queued
     | Aw_receipt_pending -> Tk_waiting
     | Aw_receipts_arrived -> Tk_ready)
  | Op_running ->
    (match aw with
     | Aw_no_receipts -> Tk_running
     | Aw_receipt_pending -> Tk_running
     | Aw_receipts_arrived -> Tk_running)
  | Op_succeeded ->
    (match aw with
     | Aw_no_receipts -> Tk_succeeded
     | Aw_receipt_pending -> Tk_succeeded
     | Aw_receipts_arrived -> Tk_succeeded)
  | Op_failed ->
    (match aw with
     | Aw_no_receipts -> Tk_failed
     | Aw_receipt_pending -> Tk_failed
     | Aw_receipts_arrived -> Tk_failed)
  | Op_cancelled ->
    (match aw with
     | Aw_no_receipts -> Tk_cancelled
     | Aw_receipt_pending -> Tk_cancelled
     | Aw_receipts_arrived -> Tk_cancelled)

(** val step : task_state -> wait_event -> step_outcome **)

let step t ev =
  match t with
  | Tk_queued ->
    (match ev with
     | Ev_claim -> Out_moves_to Tk_running
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_moves_to Tk_cancelled
     | Ev_restart -> Out_stays)
  | Tk_waiting ->
    (match ev with
     | Ev_claim -> Out_rejected
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_moves_to Tk_ready
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_moves_to Tk_cancelled
     | Ev_restart -> Out_stays)
  | Tk_ready ->
    (match ev with
     | Ev_claim -> Out_moves_to Tk_running
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_moves_to Tk_cancelled
     | Ev_restart -> Out_stays)
  | Tk_running ->
    (match ev with
     | Ev_claim -> Out_rejected
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_moves_to Tk_ready
        | Rp_not_written -> Out_moves_to Tk_waiting)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_moves_to Tk_succeeded
     | Ev_fail -> Out_moves_to Tk_failed
     | Ev_cancel -> Out_rejected
     | Ev_restart -> Out_moves_to Tk_failed)
  | Tk_succeeded ->
    (match ev with
     | Ev_claim -> Out_rejected
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_rejected
     | Ev_restart -> Out_stays)
  | Tk_failed ->
    (match ev with
     | Ev_claim -> Out_rejected
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_rejected
     | Ev_restart -> Out_stays)
  | Tk_cancelled ->
    (match ev with
     | Ev_claim -> Out_rejected
     | Ev_wait rp ->
       (match rp with
        | Rp_written -> Out_rejected
        | Rp_not_written -> Out_rejected)
     | Ev_resolve -> Out_stays
     | Ev_complete -> Out_rejected
     | Ev_fail -> Out_rejected
     | Ev_cancel -> Out_rejected
     | Ev_restart -> Out_stays)

(** val visible_to :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

let visible_to same_scope viewer = function
| Some holder ->
  (match viewer with
   | Some reader -> same_scope reader holder
   | None -> false)
| None -> true

type 'scope access =
| Inspect
| Carry of 'scope option

(** val may_retire :
    ('a1 -> 'a1 -> bool) -> 'a1 access -> 'a1 option -> 'a1 option -> bool **)

let may_retire same_scope grant before current =
  match grant with
  | Inspect -> false
  | Carry viewer ->
    (&&) (visible_to same_scope viewer before)
      (match current with
       | Some _ ->
         (match before with
          | Some _ -> visible_to same_scope viewer current
          | None -> false)
       | None -> true)

type ('scope, 'request) owner_index = 'request -> 'scope option

(** val first_conflict :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) owner_index -> 'a1 -> 'a2 list -> 'a2
    option **)

let first_conflict same_scope =
  let rec first_conflict0 owners who = function
  | [] -> None
  | r :: rest ->
    if visible_to same_scope (Some who) (owners r)
    then first_conflict0 owners who rest
    else Some r
  in first_conflict0

(** val register_once : ('a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list **)

let register_once matches entry entries =
  if existsb matches entries then entries else app entries (entry :: [])

(** val resolve_matching :
    ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1) -> 'a1 -> 'a1 **)

let resolve_matching matches pending arrive entry =
  if matches entry
  then if pending entry then arrive entry else entry
  else entry

type dispatch_decision =
| Dispatch_block
| Dispatch_admit
| Dispatch_phase

(** val dispatch : awaiting -> bool option -> dispatch_decision **)

let dispatch aw gate_resolved =
  match aw with
  | Aw_no_receipts ->
    (match gate_resolved with
     | Some b -> if b then Dispatch_admit else Dispatch_block
     | None -> Dispatch_phase)
  | Aw_receipt_pending -> Dispatch_block
  | Aw_receipts_arrived ->
    (match gate_resolved with
     | Some b -> if b then Dispatch_admit else Dispatch_block
     | None -> Dispatch_phase)

(** val requeue_on_restart : bool -> bool -> bool -> bool -> bool **)

let requeue_on_restart checkpoint retry gate input_restart =
  (||) ((||) ((||) checkpoint retry) gate) input_restart

module Admission =
 struct
  type phase =
  | Plain
  | Saved
  | Preparing
  | Binding
  | Await_input
  | Gate of bool
  | Retry of bool
  | Restart_input of bool

  (** val verdict : phase -> bool option **)

  let verdict = function
  | Plain -> None
  | Saved -> None
  | Preparing -> None
  | Binding -> None
  | Await_input -> None
  | Gate resolved -> Some resolved
  | Retry _ -> None
  | Restart_input _ -> None

  (** val open_phase : phase -> bool **)

  let open_phase = function
  | Plain -> true
  | Saved -> true
  | Preparing -> false
  | Binding -> false
  | Await_input -> false
  | Gate resolved -> resolved
  | Retry early -> negb early
  | Restart_input early -> negb early

  (** val claimable : awaiting -> phase -> bool **)

  let claimable aw p =
    match dispatch aw (verdict p) with
    | Dispatch_block -> false
    | Dispatch_admit -> true
    | Dispatch_phase -> open_phase p

  (** val release_at_tail : bool -> bool -> bool **)

  let release_at_tail before after =
    (&&) (negb before) after

  (** val retain : phase -> bool **)

  let retain = function
  | Plain -> requeue_on_restart false false false false
  | Saved -> requeue_on_restart true false false false
  | Preparing -> requeue_on_restart true false false false
  | Binding -> requeue_on_restart false false false false
  | Await_input -> requeue_on_restart false false false false
  | Gate _ -> requeue_on_restart false false true false
  | Retry _ -> requeue_on_restart false true false false
  | Restart_input _ -> requeue_on_restart false false false true

  (** val observe :
      ('a1 -> 'a1 -> bool) -> (bool -> phase) -> 'a1 -> 'a1 -> 'a1 ->
      phase * bool **)

  let observe lt phase_of placed_at now deadline =
    ((phase_of (lt now deadline)), (lt placed_at deadline))

  type placement =
  | Blocked
  | In_place
  | Join_tail

  (** val place : awaiting -> phase -> bool -> placement **)

  let place aw p scheduled =
    if claimable aw p
    then if scheduled then Join_tail else In_place
    else Blocked

  (** val move : placement -> placement -> bool **)

  let move before after =
    release_at_tail
      (match before with
       | Blocked -> false
       | In_place -> true
       | Join_tail -> false)
      (match after with
       | Blocked -> false
       | In_place -> true
       | Join_tail -> true)

  type choice =
  | Discard
  | Prior
  | Replacement

  (** val witness :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> choice **)

  let witness eqb old proposed = function
  | Some x ->
    let prior = if eqb x old then Prior else Discard in
    (match proposed with
     | Some y -> if eqb x y then Replacement else prior
     | None -> prior)
  | None -> Discard
 end

module Restart =
 struct
  type cause =
  | Process_ended
  | Store_lost

  type call =
  | Unread
  | Still_open
  | Settled
  | Called_off
  | Effect_unknown

  type start =
  | Input
  | Stored of Admission.phase
  | Nowhere

  type verdict =
  | Left_running
  | Comes_back
  | Fails

  (** val verdict_of : cause -> call -> start -> verdict **)

  let verdict_of why its_call from =
    match its_call with
    | Unread ->
      (match why with
       | Process_ended -> Left_running
       | Store_lost -> Fails)
    | Still_open ->
      (match why with
       | Process_ended -> Comes_back
       | Store_lost -> Fails)
    | Settled ->
      (match from with
       | Input ->
         (match why with
          | Process_ended -> Comes_back
          | Store_lost -> Fails)
       | Stored p -> if Admission.retain p then Comes_back else Fails
       | Nowhere -> Fails)
    | Called_off -> Fails
    | Effect_unknown -> Fails
 end

module Approvals =
 struct
  type 'kept reading =
  | Undecided
  | Decided of 'kept
  | Lost of 'kept

  (** val first_decided : 'a1 reading list -> 'a1 option **)

  let first_decided readings =
    let rec first_decided0 = function
    | [] -> None
    | r :: rest ->
      (match r with
       | Undecided -> first_decided0 rest
       | Decided its -> Some its
       | Lost _ -> first_decided0 rest)
    in first_decided0 readings

  (** val first_lost : 'a1 reading list -> 'a1 option **)

  let first_lost readings =
    let rec first_lost0 = function
    | [] -> None
    | r :: rest ->
      (match r with
       | Undecided -> first_lost0 rest
       | Decided _ -> first_lost0 rest
       | Lost its -> Some its)
    in first_lost0 readings

  (** val still_undecided : 'a1 reading list -> bool **)

  let still_undecided readings =
    let rec still_undecided0 = function
    | [] -> false
    | r :: rest ->
      (match r with
       | Undecided -> true
       | Decided _ -> still_undecided0 rest
       | Lost _ -> still_undecided0 rest)
    in still_undecided0 readings

  (** val answer : 'a1 reading list -> 'a1 option **)

  let answer readings =
    match first_decided readings with
    | Some its -> Some its
    | None -> if still_undecided readings then None else first_lost readings
 end

module Place =
 struct
  type 'turn conversation =
  | No_conversation
  | Not_settled
  | Another_conversation
  | Its_conversation of bool * 'turn

  type rule =
  | At_its_own_turn
  | At_the_latest_turn

  type ending =
  | Conversation_gone
  | Conversation_not_settled
  | Conversation_replaced
  | Conversation_moved_on
  | Tools_changed

  type 'turn verdict =
  | Goes_on of 'turn
  | Ends of ending

  (** val still_there : ('a1 -> 'a1 -> bool) -> rule -> 'a1 -> 'a1 -> bool **)

  let still_there same where_to own latest =
    match where_to with
    | At_its_own_turn -> same latest own
    | At_the_latest_turn -> true

  (** val resume :
      ('a1 -> 'a1 -> bool) -> rule -> 'a1 -> 'a1 conversation -> 'a1 verdict **)

  let resume same where_to own = function
  | No_conversation -> Ends Conversation_gone
  | Not_settled -> Ends Conversation_not_settled
  | Another_conversation -> Ends Conversation_replaced
  | Its_conversation (same_tools, latest) ->
    if still_there same where_to own latest
    then if same_tools then Goes_on latest else Ends Tools_changed
    else Ends Conversation_moved_on
 end
