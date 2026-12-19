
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

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val two_or_more : ('a1 -> bool) -> bool -> 'a1 list -> bool **)

let two_or_more p =
  let rec two_or_more0 p0 seen_one = function
  | [] -> false
  | x :: l' ->
    if p0 x
    then if seen_one then true else two_or_more0 p0 true l'
    else two_or_more0 p0 seen_one l'
  in two_or_more0 p

(** val repeated :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let repeated eqb =
  let rec repeated0 seen = function
  | [] -> []
  | x :: l' ->
    if existsb (eqb x) seen
    then x :: (repeated0 (x :: seen) l')
    else repeated0 (x :: seen) l'
  in repeated0

type walk_tool =
| Web_search

(** val all_walk_tools : walk_tool list **)

let all_walk_tools =
  Web_search :: []

(** val walk_tool_eqb : walk_tool -> walk_tool -> bool **)

let walk_tool_eqb a b =
  let Web_search = a in let Web_search = b in true

(** val sends_outside : walk_tool -> bool **)

let sends_outside = function
| Web_search -> true

(** val declares_tool : walk_tool list -> walk_tool -> bool **)

let declares_tool declared t =
  existsb (walk_tool_eqb t) declared

(** val run_tools : walk_tool list -> walk_tool list **)

let run_tools declared =
  filter (declares_tool declared) all_walk_tools

type stage =
| Stage_walk
| Stage_review

type offered_tool =
| Offer_verdict
| Offer_lookup of walk_tool

type memory_mode =
| Memory_none
| Memory_digest

type 'w walk_decl = { wd_id : 'w; wd_host_is_operator : bool;
                      wd_tools : walk_tool list; wd_memory : memory_mode;
                      wd_review : 'w option }

type walk_out =
| Walk_answered
| Walk_blocked
| Walk_failed

module Fanout =
 struct
  (** val on_patch :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list **)

  let on_patch eqb patch owner wires =
    filter (fun w -> eqb (patch w) owner) wires
 end

type ('w, 'a) cable_source =
| From_walk of 'w * walk_out
| From_guest_message of 'a
| From_other

type ('w, 'a) cable_target =
| To_walk_run of 'w
| To_guest_reply of 'a
| To_host_inbox
| To_other

type ('w, 'a) cable = { cable_from : ('w, 'a) cable_source;
                        cable_to : ('w, 'a) cable_target }

type ('w, 'a) refusal =
| Duplicate_walk of 'w
| Host_not_operator of 'w
| Digest_sends_outside of 'w
| Digest_answer_elsewhere of 'w
| Review_missing of 'w
| Reviewer_has_review of 'w
| Reviewer_sends_outside of 'w
| Reviewer_wired of 'w
| Unknown_walk of 'w
| Guest_message_not_to_walk of 'a
| Guest_message_twice of 'a
| Guest_walk_unreviewed of 'w
| Guest_walk_other_input of 'w
| Guest_answer_twice of 'w
| Guest_walk_unanswered of 'w
| Guest_answer_elsewhere of 'w
| Reply_not_from_guest_walk of 'a

type wiring_rule =
| Rule_unique_walks
| Rule_host
| Rule_digest_tools
| Rule_digest_answer
| Rule_review_target
| Rule_reviewer
| Rule_guest_reviewed
| Rule_guest_one_input
| Rule_guest_one_answer
| Rule_endpoint
| Rule_guest_target
| Rule_answer
| Rule_reply
| Rule_unique_guest_keepers

(** val all_rules : wiring_rule -> bool **)

let all_rules _ =
  true

(** val declares :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> 'a1 -> bool **)

let declares w_eqb ws w =
  existsb (fun d -> w_eqb d.wd_id w) ws

(** val find_walk :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> 'a1 -> 'a1 walk_decl option **)

let find_walk w_eqb =
  let rec find_walk0 ws w =
    match ws with
    | [] -> None
    | d :: ws' -> if w_eqb d.wd_id w then Some d else find_walk0 ws' w
  in find_walk0

(** val reviews : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 walk_decl -> bool **)

let reviews w_eqb w d =
  match d.wd_review with
  | Some r -> w_eqb r w
  | None -> false

(** val is_digest : 'a1 walk_decl -> bool **)

let is_digest d =
  match d.wd_memory with
  | Memory_none -> false
  | Memory_digest -> true

(** val plugs_run :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let plugs_run w_eqb w c =
  match c.cable_to with
  | To_walk_run x -> w_eqb x w
  | To_guest_reply _ -> false
  | To_host_inbox -> false
  | To_other -> false

(** val from_walk :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let from_walk w_eqb w c =
  match c.cable_from with
  | From_walk (x, _) -> w_eqb x w
  | From_guest_message _ -> false
  | From_other -> false

(** val answers_from :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let answers_from w_eqb w c =
  match c.cable_from with
  | From_walk (x, p) ->
    (match p with
     | Walk_answered -> w_eqb x w
     | Walk_blocked -> false
     | Walk_failed -> false)
  | From_guest_message _ -> false
  | From_other -> false

(** val answer_stays : ('a1, 'a2) cable -> bool **)

let answer_stays c =
  match c.cable_to with
  | To_walk_run _ -> false
  | To_guest_reply _ -> true
  | To_host_inbox -> true
  | To_other -> false

(** val guest_input :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a2 -> 'a1 -> ('a1, 'a2)
    cable -> bool **)

let guest_input w_eqb a_eqb a w c =
  match c.cable_from with
  | From_walk (_, _) -> false
  | From_guest_message a' ->
    (match c.cable_to with
     | To_walk_run w' -> (&&) (a_eqb a' a) (w_eqb w' w)
     | To_guest_reply _ -> false
     | To_host_inbox -> false
     | To_other -> false)
  | From_other -> false

(** val is_guest_walk :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> 'a1 -> bool **)

let is_guest_walk w_eqb cs w =
  existsb (fun c ->
    match c.cable_from with
    | From_walk (_, _) -> false
    | From_guest_message _ -> plugs_run w_eqb w c
    | From_other -> false) cs

(** val host_rule : 'a1 walk_decl -> ('a1, 'a2) refusal list **)

let host_rule d =
  if d.wd_host_is_operator then [] else (Host_not_operator d.wd_id) :: []

(** val digest_tools_rule : 'a1 walk_decl -> ('a1, 'a2) refusal list **)

let digest_tools_rule d =
  if (&&) (is_digest d) (existsb sends_outside d.wd_tools)
  then (Digest_sends_outside d.wd_id) :: []
  else []

(** val digest_answer_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> 'a1 walk_decl -> ('a1,
    'a2) refusal list **)

let digest_answer_rule w_eqb cs d =
  if (&&) (is_digest d)
       (existsb (fun c ->
         (&&) (answers_from w_eqb d.wd_id c) (negb (answer_stays c))) cs)
  then (Digest_answer_elsewhere d.wd_id) :: []
  else []

(** val review_target_rule :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> 'a1 walk_decl -> ('a1, 'a2)
    refusal list **)

let review_target_rule w_eqb ws d =
  match d.wd_review with
  | Some r ->
    if declares w_eqb ws r then [] else (Review_missing d.wd_id) :: []
  | None -> []

(** val reviewer_rule :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> ('a1, 'a2) cable list ->
    'a1 walk_decl -> ('a1, 'a2) refusal list **)

let reviewer_rule w_eqb ws cs d =
  if existsb (reviews w_eqb d.wd_id) ws
  then app
         (match d.wd_review with
          | Some _ -> (Reviewer_has_review d.wd_id) :: []
          | None -> [])
         (app
           (if existsb sends_outside d.wd_tools
            then (Reviewer_sends_outside d.wd_id) :: []
            else [])
           (if existsb (fun c ->
                 (||) (plugs_run w_eqb d.wd_id c) (from_walk w_eqb d.wd_id c))
                 cs
            then (Reviewer_wired d.wd_id) :: []
            else []))
  else []

(** val guest_reviewed_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> 'a1 walk_decl -> ('a1,
    'a2) refusal list **)

let guest_reviewed_rule w_eqb cs d =
  if is_guest_walk w_eqb cs d.wd_id
  then (match d.wd_review with
        | Some _ -> []
        | None -> (Guest_walk_unreviewed d.wd_id) :: [])
  else []

(** val guest_one_input_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> 'a1 walk_decl -> ('a1,
    'a2) refusal list **)

let guest_one_input_rule w_eqb cs d =
  if (&&) (is_guest_walk w_eqb cs d.wd_id)
       (two_or_more (plugs_run w_eqb d.wd_id) false cs)
  then (Guest_walk_other_input d.wd_id) :: []
  else []

(** val guest_one_answer_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> 'a1 walk_decl -> ('a1,
    'a2) refusal list **)

let guest_one_answer_rule w_eqb cs d =
  if is_guest_walk w_eqb cs d.wd_id
  then app
         (if two_or_more (answers_from w_eqb d.wd_id) false cs
          then (Guest_answer_twice d.wd_id) :: []
          else [])
         (if existsb (answers_from w_eqb d.wd_id) cs
          then []
          else (Guest_walk_unanswered d.wd_id) :: [])
  else []

(** val endpoint_rule :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> ('a1, 'a2) cable -> ('a1,
    'a2) refusal list **)

let endpoint_rule w_eqb ws c =
  app
    (match c.cable_from with
     | From_walk (w, _) ->
       if declares w_eqb ws w then [] else (Unknown_walk w) :: []
     | From_guest_message _ -> []
     | From_other -> [])
    (match c.cable_to with
     | To_walk_run w ->
       if declares w_eqb ws w then [] else (Unknown_walk w) :: []
     | To_guest_reply _ -> []
     | To_host_inbox -> []
     | To_other -> [])

(** val guest_target_rule : ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let guest_target_rule c =
  match c.cable_from with
  | From_walk (_, _) -> []
  | From_guest_message a ->
    (match c.cable_to with
     | To_walk_run _ -> []
     | To_guest_reply _ -> (Guest_message_not_to_walk a) :: []
     | To_host_inbox -> (Guest_message_not_to_walk a) :: []
     | To_other -> (Guest_message_not_to_walk a) :: [])
  | From_other -> []

(** val answer_rule :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable list ->
    ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let answer_rule w_eqb a_eqb cs c =
  match c.cable_from with
  | From_walk (w, p) ->
    (match p with
     | Walk_answered ->
       if is_guest_walk w_eqb cs w
       then (match c.cable_to with
             | To_walk_run _ -> (Guest_answer_elsewhere w) :: []
             | To_guest_reply a ->
               if existsb (guest_input w_eqb a_eqb a w) cs
               then []
               else (Guest_answer_elsewhere w) :: []
             | To_host_inbox -> (Guest_answer_elsewhere w) :: []
             | To_other -> (Guest_answer_elsewhere w) :: [])
       else []
     | Walk_blocked -> []
     | Walk_failed -> [])
  | From_guest_message _ -> []
  | From_other -> []

(** val reply_rule :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable list ->
    ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let reply_rule w_eqb a_eqb cs c =
  match c.cable_to with
  | To_walk_run _ -> []
  | To_guest_reply a ->
    (match c.cable_from with
     | From_walk (w, p) ->
       (match p with
        | Walk_answered ->
          if existsb (guest_input w_eqb a_eqb a w) cs
          then []
          else (Reply_not_from_guest_walk a) :: []
        | Walk_blocked -> (Reply_not_from_guest_walk a) :: []
        | Walk_failed -> (Reply_not_from_guest_walk a) :: [])
     | From_guest_message _ -> (Reply_not_from_guest_walk a) :: []
     | From_other -> (Reply_not_from_guest_walk a) :: [])
  | To_host_inbox -> []
  | To_other -> []

(** val guest_keepers : ('a1, 'a2) cable list -> 'a2 list **)

let guest_keepers cs =
  flat_map (fun c ->
    match c.cable_from with
    | From_walk (_, _) -> []
    | From_guest_message a -> a :: []
    | From_other -> []) cs

(** val gate :
    (wiring_rule -> bool) -> wiring_rule -> ('a1, 'a2) refusal list -> ('a1,
    'a2) refusal list **)

let gate on r rs =
  if on r then rs else []

(** val walk_refusals_with :
    ('a1 -> 'a1 -> bool) -> (wiring_rule -> bool) -> 'a1 walk_decl list ->
    ('a1, 'a2) cable list -> 'a1 walk_decl -> ('a1, 'a2) refusal list **)

let walk_refusals_with w_eqb on ws cs d =
  app (gate on Rule_host (host_rule d))
    (app (gate on Rule_digest_tools (digest_tools_rule d))
      (app (gate on Rule_digest_answer (digest_answer_rule w_eqb cs d))
        (app (gate on Rule_review_target (review_target_rule w_eqb ws d))
          (app (gate on Rule_reviewer (reviewer_rule w_eqb ws cs d))
            (app
              (gate on Rule_guest_reviewed (guest_reviewed_rule w_eqb cs d))
              (app
                (gate on Rule_guest_one_input
                  (guest_one_input_rule w_eqb cs d))
                (gate on Rule_guest_one_answer
                  (guest_one_answer_rule w_eqb cs d))))))))

(** val cable_refusals_with :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
    'a1 walk_decl list -> ('a1, 'a2) cable list -> ('a1, 'a2) cable -> ('a1,
    'a2) refusal list **)

let cable_refusals_with w_eqb a_eqb on ws cs c =
  app (gate on Rule_endpoint (endpoint_rule w_eqb ws c))
    (app (gate on Rule_guest_target (guest_target_rule c))
      (app (gate on Rule_answer (answer_rule w_eqb a_eqb cs c))
        (gate on Rule_reply (reply_rule w_eqb a_eqb cs c))))

(** val check_with :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
    'a1 walk_decl list -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal list **)

let check_with w_eqb a_eqb on ws cs =
  app
    (gate on Rule_unique_walks
      (map (fun x -> Duplicate_walk x)
        (repeated w_eqb [] (map (fun w -> w.wd_id) ws))))
    (app (flat_map (walk_refusals_with w_eqb on ws cs) ws)
      (app (flat_map (cable_refusals_with w_eqb a_eqb on ws cs) cs)
        (gate on Rule_unique_guest_keepers
          (map (fun x -> Guest_message_twice x)
            (repeated a_eqb [] (guest_keepers cs))))))

(** val check :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 walk_decl list ->
    ('a1, 'a2) cable list -> ('a1, 'a2) refusal list **)

let check w_eqb a_eqb ws cs =
  check_with w_eqb a_eqb all_rules ws cs

(** val stage_tools :
    ('a1 -> 'a1 -> bool) -> 'a1 walk_decl list -> 'a1 walk_decl -> stage ->
    offered_tool list option **)

let stage_tools w_eqb ws d = function
| Stage_walk -> Some (map (fun x -> Offer_lookup x) (run_tools d.wd_tools))
| Stage_review ->
  (match d.wd_review with
   | Some r ->
     (match find_walk w_eqb ws r with
      | Some rd ->
        Some
          (Offer_verdict :: (map (fun x -> Offer_lookup x)
                              (run_tools rd.wd_tools)))
      | None -> None)
   | None -> None)

type block_reason =
| Private_record
| Another_person
| Secret
| Internal_id
| Off_instructions

type verdict =
| Pass
| Block of block_reason

type failure =
| Runtime_refused
| Walk_error
| Review_runtime_refused
| Review_error
| Review_no_verdict
| Review_many_verdicts

type 'd walk_end =
| Walk_answer of 'd
| Walk_refused
| Walk_crashed

type review_end =
| Review_verdicts of verdict list
| Review_refused
| Review_crashed

type 'd outcome =
| Answered of 'd
| Answered_reviewed of 'd
| Blocked of block_reason
| Failed of failure

type 'd walk_step =
| Decided of 'd outcome
| Needs_review of 'd

(** val after_walk : 'a1 walk_decl -> 'a2 walk_end -> 'a2 walk_step **)

let after_walk decl = function
| Walk_answer d ->
  (match decl.wd_review with
   | Some _ -> Needs_review d
   | None -> Decided (Answered d))
| Walk_refused -> Decided (Failed Runtime_refused)
| Walk_crashed -> Decided (Failed Walk_error)

(** val verdict_outcome : 'a1 -> verdict list -> 'a1 outcome **)

let verdict_outcome d = function
| [] -> Failed Review_no_verdict
| v :: l ->
  (match v with
   | Pass ->
     (match l with
      | [] -> Answered_reviewed d
      | _ :: _ -> Failed Review_many_verdicts)
   | Block b ->
     (match l with
      | [] -> Blocked b
      | _ :: _ -> Failed Review_many_verdicts))

(** val after_review : 'a1 -> review_end -> 'a1 outcome **)

let after_review d = function
| Review_verdicts vs -> verdict_outcome d vs
| Review_refused -> Failed Review_runtime_refused
| Review_crashed -> Failed Review_error

(** val outcome_port : 'a1 outcome -> walk_out **)

let outcome_port = function
| Answered _ -> Walk_answered
| Answered_reviewed _ -> Walk_answered
| Blocked _ -> Walk_blocked
| Failed _ -> Walk_failed

(** val outcome_draft : 'a1 outcome -> 'a1 option **)

let outcome_draft = function
| Answered d -> Some d
| Answered_reviewed d -> Some d
| Blocked _ -> None
| Failed _ -> None

(** val reply_accepts : 'a1 outcome -> bool **)

let reply_accepts = function
| Answered _ -> false
| Answered_reviewed _ -> true
| Blocked _ -> false
| Failed _ -> false

type recipient_status =
| Recipient_pending
| Recipient_accepted
| Recipient_undeliverable

type send_result =
| Send_accepted
| Send_already_accepted
| Send_retry_later
| Send_refused

type send_decision =
| Send_now
| No_send of recipient_status

(** val decide_send : recipient_status -> bool -> send_decision **)

let decide_send s allowed =
  match s with
  | Recipient_pending ->
    if allowed then Send_now else No_send Recipient_undeliverable
  | Recipient_accepted -> No_send Recipient_accepted
  | Recipient_undeliverable -> No_send Recipient_undeliverable

(** val status_after_send : send_result -> recipient_status **)

let status_after_send = function
| Send_accepted -> Recipient_accepted
| Send_already_accepted -> Recipient_accepted
| Send_retry_later -> Recipient_pending
| Send_refused -> Recipient_undeliverable

(** val all_settled : recipient_status list -> bool **)

let all_settled ss =
  forallb (fun s ->
    match s with
    | Recipient_pending -> false
    | Recipient_accepted -> true
    | Recipient_undeliverable -> true) ss

type receipt =
| Receipt_absent
| Receipt_claimed
| Receipt_settled
| Receipt_emitted

type receipt_step =
| Step_claim
| Step_settle
| Step_emit of recipient_status list

(** val receipt_next : receipt -> receipt_step -> receipt option **)

let receipt_next r s =
  match r with
  | Receipt_absent ->
    (match s with
     | Step_claim -> Some Receipt_claimed
     | Step_settle -> None
     | Step_emit _ -> None)
  | Receipt_claimed ->
    (match s with
     | Step_claim -> None
     | Step_settle -> Some Receipt_settled
     | Step_emit _ -> None)
  | Receipt_settled ->
    (match s with
     | Step_claim -> None
     | Step_settle -> None
     | Step_emit ss -> if all_settled ss then Some Receipt_emitted else None)
  | Receipt_emitted ->
    (match s with
     | Step_claim -> None
     | Step_settle -> None
     | Step_emit _ -> None)

type restart_decision =
| Restart_none
| Restart_recover
| Restart_rerun
| Restart_resend

(** val on_restart : receipt -> bool -> restart_decision **)

let on_restart r stored_complete =
  match r with
  | Receipt_absent -> Restart_none
  | Receipt_claimed ->
    if stored_complete then Restart_recover else Restart_rerun
  | Receipt_settled -> Restart_resend
  | Receipt_emitted -> Restart_none

type surface_state =
| Surface_off
| Surface_asked
| Surface_session
| Surface_unasked

(** val surface_closed : surface_state -> bool **)

let surface_closed = function
| Surface_off -> true
| Surface_asked -> true
| Surface_session -> true
| Surface_unasked -> false

type hook_reply =
| Hook_allow
| Hook_deny
| Hook_silent

(** val offered_tool_eqb : offered_tool -> offered_tool -> bool **)

let offered_tool_eqb a b =
  match a with
  | Offer_verdict ->
    (match b with
     | Offer_verdict -> true
     | Offer_lookup _ -> false)
  | Offer_lookup x ->
    (match b with
     | Offer_verdict -> false
     | Offer_lookup y -> walk_tool_eqb x y)

(** val stage_holds : offered_tool list -> offered_tool -> bool **)

let stage_holds held t =
  existsb (offered_tool_eqb t) held

type 'v call =
| Call_supplied of offered_tool
| Call_own of 'v

(** val walk_hook : offered_tool list -> 'a1 call -> hook_reply **)

let walk_hook held = function
| Call_supplied t -> if stage_holds held t then Hook_allow else Hook_deny
| Call_own _ -> Hook_deny

(** val admits_with :
    (surface_state -> bool) -> 'a1 list -> ('a1 -> surface_state) -> bool **)

let admits_with closed own state =
  forallb (fun v -> closed (state v)) own

(** val admits_walk : 'a1 list -> ('a1 -> surface_state) -> bool **)

let admits_walk own =
  admits_with surface_closed own
