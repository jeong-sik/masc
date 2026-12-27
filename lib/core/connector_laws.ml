
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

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

type socket_identity =
| No_socket_app
| Wrong_socket_app
| Verified_socket_app

type 'k other_claim =
| Free_app
| Open_peer of 'k
| Conflicting_peer of 'k

type 'k hello_action =
| Reject_absent
| Reject_wrong
| Open_here
| Close_both of 'k
| Stay_closed of 'k

(** val settle_hello :
    socket_identity -> 'a1 other_claim -> 'a1 hello_action **)

let settle_hello seen other =
  match seen with
  | No_socket_app -> Reject_absent
  | Wrong_socket_app -> Reject_wrong
  | Verified_socket_app ->
    (match other with
     | Free_app -> Open_here
     | Open_peer peer -> Close_both peer
     | Conflicting_peer peer -> Stay_closed peer)

type binding =
| Vacant
| Same_account
| Different_account

type registration =
| Bind
| Refuse

(** val register : bool -> binding -> registration **)

let register manager previous =
  if manager
  then (match previous with
        | Vacant -> Bind
        | Same_account -> Bind
        | Different_account -> Refuse)
  else Refuse

type login_source =
| Shared_login
| Installed_login

type 'c login_target =
| Personal_link
| Owner_registration of 'c option

(** val select_login :
    'a1 option -> 'a1 login_target -> (login_source * 'a1) option **)

let select_login shared = function
| Personal_link ->
  (match shared with
   | Some client -> Some (Shared_login, client)
   | None -> None)
| Owner_registration local ->
  (match local with
   | Some client -> Some (Installed_login, client)
   | None -> None)

(** val may_exchange :
    login_source -> login_source -> bool -> bool -> bool -> bool **)

let may_exchange original selected same_id same_redirect same_installation0 =
  match original with
  | Shared_login ->
    (match selected with
     | Shared_login -> (&&) same_id ((&&) same_redirect same_installation0)
     | Installed_login -> false)
  | Installed_login ->
    (match selected with
     | Shared_login -> false
     | Installed_login -> (&&) same_id ((&&) same_redirect same_installation0))

(** val invitation_scope : 'a1 -> 'a1 option -> bool -> bool -> 'a1 **)

let invitation_scope current previous same_link same_app =
  match previous with
  | Some prior ->
    if same_link then if same_app then prior else current else current
  | None -> current

(** val same_installation : bool -> bool -> bool **)

let same_installation =
  (&&)

(** val same_registration :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

let same_registration equal saved live =
  match saved with
  | Some original ->
    (match live with
     | Some current -> equal original current
     | None -> false)
  | None -> false

(** val judged_again :
    ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> 'a2 -> 'a1 option -> 'a2 -> 'a1
    option -> 'a2 **)

let judged_again equal by_registration lapsed saved judged live =
  if by_registration judged
  then if same_registration equal saved live then judged else lapsed
  else judged

type 'r prompt_binding =
| Matching_prompt
| Earlier_prompt of 'r
| Unknown_prompt_binding

(** val bind_prompt :
    ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 prompt_binding **)

let bind_prompt equal saved live =
  match saved with
  | Some _ ->
    (match live with
     | Some current ->
       if same_registration equal saved live
       then Matching_prompt
       else Earlier_prompt current
     | None -> Unknown_prompt_binding)
  | None -> Unknown_prompt_binding

type invitation =
| No_code
| Another_owner_link
| Held
| Current

(** val guest_permitted : bool -> invitation -> bool **)

let guest_permitted owner_active grant =
  if owner_active
  then (match grant with
        | No_code -> false
        | Another_owner_link -> false
        | Held -> false
        | Current -> true)
  else false

type code_lifetime =
| Absent_code
| Before_issue
| Live_code

type code_scope =
| Outside_scope
| Same_owner
| Receiving_app

type code_request =
| List_code
| Withdraw_code
| Redeem_code

type code_result =
| Hidden_code
| Listed_code
| Withdrawn_code
| Spent_code

(** val code_step :
    code_lifetime -> code_scope -> code_request -> code_result * code_lifetime **)

let code_step state scope request =
  match state with
  | Absent_code -> (Hidden_code, state)
  | Before_issue ->
    (match scope with
     | Outside_scope -> (Hidden_code, state)
     | Same_owner ->
       (match request with
        | List_code -> (Hidden_code, state)
        | Withdraw_code -> (Withdrawn_code, Absent_code)
        | Redeem_code -> (Hidden_code, state))
     | Receiving_app -> (Hidden_code, state))
  | Live_code ->
    (match scope with
     | Outside_scope -> (Hidden_code, state)
     | Same_owner ->
       (match request with
        | List_code -> (Listed_code, state)
        | Withdraw_code -> (Withdrawn_code, Absent_code)
        | Redeem_code -> (Hidden_code, state))
     | Receiving_app ->
       (match request with
        | List_code -> (Hidden_code, state)
        | Withdraw_code -> (Hidden_code, state)
        | Redeem_code -> (Spent_code, Absent_code)))

type role =
| Owner
| Code_guest
| Outside

type surface =
| Conversation
| Observation
| Management

type route =
| Owner_turn
| Isolated_reply
| Decline

(** val route_for : role -> surface -> route **)

let route_for who where_ =
  match who with
  | Owner -> Owner_turn
  | Code_guest ->
    (match where_ with
     | Conversation -> Isolated_reply
     | Observation -> Decline
     | Management -> Decline)
  | Outside -> Decline

(** val admit_control : role -> bool -> bool -> bool **)

let admit_control who live same_team =
  match route_for who Management with
  | Owner_turn -> (&&) live same_team
  | Isolated_reply -> false
  | Decline -> false

(** val admit_own_stop : role -> bool -> bool **)

let admit_own_stop who bound =
  match route_for who Conversation with
  | Owner_turn -> bound
  | Isolated_reply -> bound
  | Decline -> false

(** val stop_target : bool -> bool -> bool -> bool **)

let stop_target same_actor same_thread not_later =
  (&&) ((&&) same_actor same_thread) not_later

(** val resume_guest : role -> bool -> bool **)

let resume_guest who same_grant =
  match route_for who Conversation with
  | Owner_turn -> false
  | Isolated_reply -> same_grant
  | Decline -> false

type control =
| Buttons
| Menu
| Dashboard

(** val draw : bool -> bool -> bool -> control **)

let draw multiple buttons_fit menu_fits =
  if multiple
  then if menu_fits then Menu else Dashboard
  else if buttons_fit then Buttons else if menu_fits then Menu else Dashboard

type source =
| SlackActor of role
| DiscordActor of bool

type verdict =
| WrongActor
| WrongMessage
| WrongSelection
| Record

(** val may_answer : source -> bool **)

let may_answer = function
| SlackActor who ->
  (match who with
   | Owner -> true
   | Code_guest -> false
   | Outside -> false)
| DiscordActor opener -> if opener then true else false

(** val answer : source -> bool -> bool -> verdict **)

let answer actor same_message valid_selection =
  if may_answer actor
  then if same_message
       then if valid_selection then Record else WrongSelection
       else WrongMessage
  else WrongActor

type write_intent =
| Preview
| Retire
| Settle

type pacing =
| Write_now
| Coalesce
| Wait_then_write

(** val pace : write_intent -> bool -> bool -> pacing **)

let pace intent limited cooling =
  match intent with
  | Preview ->
    if limited then Coalesce else if cooling then Coalesce else Write_now
  | Retire -> if limited then Wait_then_write else Write_now
  | Settle -> if limited then Wait_then_write else Write_now

type refresh =
| No_change
| Replace_trail
| Clear_text

(** val retire : bool -> bool -> refresh **)

let retire visible trail =
  if visible then if trail then Replace_trail else Clear_text else No_change

type reason =
| Timeout
| Conversation_full
| Input_limit
| Busy
| Interrupted
| Unavailable
| No_answer
| Unspecified

type effect_evidence =
| No_evidence
| Uncertain
| Committed

type issue =
| Explain of reason
| Check_effect
| Already_done

(** val notice : reason -> effect_evidence -> issue **)

let notice why = function
| No_evidence -> Explain why
| Uncertain -> Check_effect
| Committed -> Already_done

(** val combine_effect :
    effect_evidence -> effect_evidence -> effect_evidence **)

let combine_effect outer inner =
  match outer with
  | No_evidence ->
    (match inner with
     | No_evidence -> No_evidence
     | Uncertain -> Uncertain
     | Committed -> Committed)
  | Uncertain ->
    (match inner with
     | No_evidence -> Uncertain
     | Uncertain -> Uncertain
     | Committed -> Committed)
  | Committed -> Committed

type tool_origin =
| Sender_required
| Owner_schedules

(** val tool_origin_of : ('a1 -> bool) -> 'a1 list -> tool_origin **)

let tool_origin_of owner_schedule rows = match rows with
| [] -> Sender_required
| _ :: _ ->
  if forallb owner_schedule rows then Owner_schedules else Sender_required

(** val recheck_sender : tool_origin -> bool -> bool **)

let recheck_sender origin review =
  match origin with
  | Sender_required -> true
  | Owner_schedules -> review

(** val all_issues : issue list **)

let all_issues =
  (Explain Unspecified) :: ((Explain Timeout) :: ((Explain
    Conversation_full) :: ((Explain Input_limit) :: ((Explain
    Busy) :: ((Explain Interrupted) :: ((Explain Unavailable) :: ((Explain
    No_answer) :: (Check_effect :: (Already_done :: [])))))))))

(** val settlement_issue : issue option -> bool -> issue option **)

let settlement_issue current = function
| true ->
  (match current with
   | Some i ->
     (match i with
      | Explain _ -> Some Check_effect
      | Check_effect -> Some Check_effect
      | Already_done -> Some Already_done)
   | None -> Some Check_effect)
| false -> current

(** val may_report_unanswered : issue option -> bool **)

let may_report_unanswered = function
| Some i ->
  (match i with
   | Explain why ->
     (match why with
      | Timeout -> true
      | Conversation_full -> true
      | Input_limit -> true
      | Busy -> true
      | Interrupted -> false
      | Unavailable -> true
      | No_answer -> true
      | Unspecified -> true)
   | Check_effect -> false
   | Already_done -> false)
| None -> false

(** val teardown_issue : issue option -> issue option **)

let teardown_issue = function
| Some i ->
  (match i with
   | Explain _ -> None
   | Check_effect -> Some Check_effect
   | Already_done -> Some Already_done)
| None -> None

(** val waiting_step :
    ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> 'a3) -> ('a3 * bool) ->
    'a1 -> 'a3 * bool **)

let waiting_step scope add s item =
  match scope item with
  | Some p -> let (dest, b) = p in if b then ((add dest (fst s)), true) else s
  | None -> s

(** val waiting_index :
    ('a1 -> ('a2 * bool) option) -> 'a3 -> ('a2 -> 'a3 -> 'a3) -> 'a1 list ->
    'a3 * bool **)

let waiting_index scope empty add rows =
  fold_left (waiting_step scope add) rows (empty, false)

(** val eligible :
    ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 -> bool **)

let eligible scope member held item =
  match scope item with
  | Some p -> let (dest, _) = p in negb (member dest held)
  | None -> true

(** val keep_wake :
    ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 list
    -> 'a1 -> 'a1 list **)

let keep_wake scope member held acc item =
  if eligible scope member held item then item :: acc else acc

(** val available_wakes :
    ('a1 -> ('a2 * bool) option) -> 'a3 -> ('a2 -> 'a3 -> 'a3) -> ('a2 -> 'a3
    -> bool) -> bool -> 'a1 list -> 'a1 list * bool **)

let available_wakes scope empty add member checking rows =
  if checking
  then let (held, waiting) = waiting_index scope empty add rows in
       if waiting
       then ((rev_append (fold_left (keep_wake scope member held) rows []) []),
              true)
       else (rows, false)
  else (rows, false)

(** val show_approval : role -> bool -> bool -> bool **)

let show_approval who operator private_room =
  match route_for who Management with
  | Owner_turn -> (&&) operator private_room
  | Isolated_reply -> false
  | Decline -> false

type approval_hint =
| On_cards
| On_dashboard

(** val approval_hint_for : bool list -> approval_hint option **)

let approval_hint_for receipts = match receipts with
| [] -> None
| _ :: _ -> Some (if existsb negb receipts then On_dashboard else On_cards)

type delivery =
| Ordinary_answer
| Isolated_answer of bool
| Approval_prompt of bool * bool
| Approval_update of bool
| Question_receipt

(** val permit_delivery : role -> bool -> delivery -> bool **)

let permit_delivery who current_app what =
  if current_app
  then (match what with
        | Ordinary_answer ->
          (match route_for who Conversation with
           | Owner_turn -> true
           | Isolated_reply -> false
           | Decline -> false)
        | Isolated_answer fresh -> resume_guest who fresh
        | Approval_prompt (op, dm) -> show_approval who op dm
        | Approval_update op ->
          (match route_for who Management with
           | Owner_turn -> op
           | Isolated_reply -> false
           | Decline -> false)
        | Question_receipt -> may_answer (SlackActor who))
  else false

(** val permit_writer_access : role -> bool -> bool -> bool -> bool **)

let permit_writer_access who current_app same_team original =
  match route_for who Conversation with
  | Owner_turn ->
    (&&) original
      (permit_delivery who ((&&) current_app same_team) Ordinary_answer)
  | Isolated_reply ->
    permit_delivery who current_app (Isolated_answer original)
  | Decline -> false

type read_basis =
| Direct_writer of role * bool * bool
| Observed_message of bool
| Accounts_unread

type read_refusal =
| Read_withdrawn
| Read_unavailable

(** val refuse_read : bool -> read_basis -> read_refusal option **)

let refuse_read current_app = function
| Direct_writer (who, same_team, original) ->
  if permit_writer_access who current_app same_team original
  then None
  else Some Read_withdrawn
| Observed_message stands ->
  if (&&) current_app stands then None else Some Read_withdrawn
| Accounts_unread -> Some Read_unavailable

type failed_reply =
| Nothing_visible
| Possibly_visible

(** val failure_after : effect_evidence -> failed_reply **)

let failure_after = function
| No_evidence -> Nothing_visible
| Uncertain -> Possibly_visible
| Committed -> Possibly_visible

type preview_observation =
| No_preview
| Accepted_preview of bool * bool
| Uncertain_preview of bool * bool * bool * bool

type preview_plan = { on_upload : effect_evidence;
                      on_removal : effect_evidence; may_repeat : bool }

(** val plan_preview : bool -> preview_observation -> preview_plan **)

let plan_preview selected seen =
  let copy =
    match seen with
    | No_preview -> false
    | Accepted_preview (_, exact) -> exact
    | Uncertain_preview (_, _, old, full) -> (||) old full
  in
  let evidence =
    match seen with
    | No_preview -> No_evidence
    | Accepted_preview (prefix, _) ->
      if (&&) selected prefix then Committed else No_evidence
    | Uncertain_preview (written, attempted, _, _) ->
      if (&&) selected written
      then Committed
      else if (||) copy ((&&) selected attempted)
           then Uncertain
           else No_evidence
  in
  { on_upload = evidence; on_removal =
  (if copy then combine_effect evidence Uncertain else evidence);
  may_repeat = copy }

type 'a pending_reply =
| No_pending_reply
| Awaiting_reply of effect_evidence
| Confirmed_reply of 'a

(** val await_reply :
    effect_evidence -> 'a1 pending_reply -> 'a1 pending_reply **)

let await_reply preview pending = match pending with
| No_pending_reply -> Awaiting_reply preview
| Awaiting_reply _ -> Awaiting_reply preview
| Confirmed_reply _ -> pending

(** val confirm_reply : 'a1 -> 'a1 pending_reply -> 'a1 pending_reply **)

let confirm_reply answer0 pending = match pending with
| No_pending_reply -> pending
| Awaiting_reply _ -> Confirmed_reply answer0
| Confirmed_reply _ -> pending

type head_remainder =
| Pending_blocks
| Pending_pages
| Head_complete

(** val after_prose : bool -> bool -> bool -> head_remainder **)

let after_prose has_prose has_visuals has_pages =
  if has_prose
  then if has_visuals
       then Pending_blocks
       else if has_pages then Pending_pages else Head_complete
  else Pending_blocks

(** val retract_preview : 'a1 pending_reply -> 'a1 pending_reply **)

let retract_preview pending = match pending with
| No_pending_reply -> pending
| Awaiting_reply _ -> Awaiting_reply No_evidence
| Confirmed_reply _ -> pending

type 'a interruption =
| Silent
| Completed of 'a
| Incomplete of failed_reply

(** val interrupt_reply :
    effect_evidence -> 'a1 pending_reply -> 'a1 interruption **)

let interrupt_reply prior = function
| No_pending_reply -> Silent
| Awaiting_reply part ->
  Incomplete (failure_after (combine_effect prior part))
| Confirmed_reply answer0 -> Completed answer0

type turn_outcome =
| Visible_reply
| Continuation_checkpoint
| Input_restart
| Terminal_effect_settled
| Awaiting_gate_approval
| Handed_to_next_turn
| No_visible_reply

type media_disposition =
| Include_media
| Omit_media

type 'a reply_body =
| Answer_text of 'a
| Waiting_text of 'a
| Show_checkpoint
| Show_approval
| No_body

(** val reply_plan :
    turn_outcome -> 'a1 option -> 'a1 reply_body * media_disposition **)

let reply_plan outcome text =
  match outcome with
  | Visible_reply ->
    ((match text with
      | Some value -> Answer_text value
      | None -> No_body), Include_media)
  | Continuation_checkpoint -> (Show_checkpoint, Include_media)
  | Input_restart -> (No_body, Omit_media)
  | Terminal_effect_settled -> (No_body, Omit_media)
  | Awaiting_gate_approval ->
    ((match text with
      | Some value -> Waiting_text value
      | None -> Show_approval), Include_media)
  | Handed_to_next_turn -> (No_body, Omit_media)
  | No_visible_reply -> (No_body, Include_media)

(** val retire_settlement :
    ('a1 * media_disposition) option -> ('a1 * media_disposition) option **)

let retire_settlement = function
| Some p -> let (body, _) = p in Some (body, Omit_media)
| None -> None

type reply_receipt =
| No_receipt
| Reply_complete
| Reply_failed of failed_reply

(** val record_part : reply_receipt -> effect_evidence -> reply_receipt **)

let record_part prior part =
  match prior with
  | No_receipt ->
    (match part with
     | No_evidence -> Reply_failed Nothing_visible
     | Uncertain -> Reply_failed Possibly_visible
     | Committed -> Reply_complete)
  | Reply_complete ->
    (match part with
     | No_evidence -> Reply_failed Possibly_visible
     | Uncertain -> Reply_failed Possibly_visible
     | Committed -> Reply_complete)
  | Reply_failed failure ->
    (match failure with
     | Nothing_visible ->
       (match part with
        | No_evidence -> Reply_failed Nothing_visible
        | Uncertain -> Reply_failed Possibly_visible
        | Committed -> Reply_failed Possibly_visible)
     | Possibly_visible -> Reply_failed Possibly_visible)

(** val body_complete : reply_receipt -> bool **)

let body_complete = function
| No_receipt -> false
| Reply_complete -> true
| Reply_failed _ -> false

(** val may_follow_body : bool -> bool -> bool **)

let may_follow_body =
  (||)

(** val may_report_missing : bool -> bool -> bool -> bool **)

let may_report_missing reviewed files_only complete =
  (&&) (negb reviewed) (may_follow_body files_only complete)

type component_slot =
| At_root
| In_container
| In_fold
| In_section
| As_accessory
| In_row
| In_menu

type component_kind =
| Action_row
| Section_layout
| Text_display
| Thumbnail
| Media_gallery
| File_display
| Separator
| Container
| Collapsible
| Overflow
| Link_button
| Link_item
| Callback
| Unsupported

(** val can_place : component_slot -> component_kind -> bool **)

let can_place slot = function
| Action_row ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Section_layout ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Text_display ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> true
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Thumbnail ->
  (match slot with
   | At_root -> false
   | In_container -> false
   | In_fold -> false
   | In_section -> false
   | As_accessory -> true
   | In_row -> false
   | In_menu -> false)
| Media_gallery ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| File_display ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Separator ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> true
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Container ->
  (match slot with
   | At_root -> true
   | In_container -> false
   | In_fold -> false
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Collapsible ->
  (match slot with
   | At_root -> true
   | In_container -> true
   | In_fold -> false
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> false)
| Overflow ->
  (match slot with
   | At_root -> false
   | In_container -> false
   | In_fold -> false
   | In_section -> false
   | As_accessory -> true
   | In_row -> true
   | In_menu -> false)
| Link_button ->
  (match slot with
   | At_root -> false
   | In_container -> false
   | In_fold -> false
   | In_section -> false
   | As_accessory -> true
   | In_row -> true
   | In_menu -> false)
| Link_item ->
  (match slot with
   | At_root -> false
   | In_container -> false
   | In_fold -> false
   | In_section -> false
   | As_accessory -> false
   | In_row -> false
   | In_menu -> true)
| Callback -> false
| Unsupported -> false

type ('f, 'e) upload_group =
| Upload_batch of 'f * 'f list
| Upload_refused of 'f * 'e

(** val start_upload :
    ('a1 -> 'a1 list -> 'a2 option) -> 'a1 -> ('a1, 'a2) upload_group **)

let start_upload check file =
  match check file [] with
  | Some reason0 -> Upload_refused (file, reason0)
  | None -> Upload_batch (file, [])

(** val add_upload :
    ('a1 -> 'a1 list -> 'a2 option) -> ('a1, 'a2) upload_group list -> 'a1 ->
    ('a1, 'a2) upload_group list **)

let add_upload check groups file =
  match groups with
  | [] -> (start_upload check file) :: groups
  | u :: earlier ->
    (match u with
     | Upload_batch (first, rest) ->
       let next = app rest (file :: []) in
       (match check first next with
        | Some _ -> (start_upload check file) :: groups
        | None -> (Upload_batch (first, next)) :: earlier)
     | Upload_refused (_, _) -> (start_upload check file) :: groups)

(** val group_uploads :
    ('a1 -> 'a1 list -> 'a2 option) -> 'a1 list -> ('a1, 'a2) upload_group
    list **)

let group_uploads check files =
  rev_append (fold_left (add_upload check) files []) []

type 'r upload_status =
| Unshared
| Share_unknown
| Shared of 'r

(** val upload_effect : 'a1 upload_status -> effect_evidence **)

let upload_effect = function
| Unshared -> No_evidence
| Share_unknown -> Uncertain
| Shared _ -> Committed

(** val interrupted_upload : bool -> 'a1 upload_status **)

let interrupted_upload = function
| true -> Share_unknown
| false -> Unshared

(** val record_upload :
    bool -> reply_receipt -> 'a1 upload_status -> reply_receipt **)

let record_upload required prior report =
  if required then record_part prior (upload_effect report) else prior

(** val record_upload_visibility :
    effect_evidence -> 'a1 upload_status -> effect_evidence **)

let record_upload_visibility prior report =
  combine_effect prior (upload_effect report)

(** val restore_table : bool -> 'a1 upload_status -> bool **)

let restore_table withdrawn = function
| Unshared -> negb withdrawn
| Share_unknown -> false
| Shared _ -> false

type session_status =
| Session_processing
| Session_active
| Session_suspended
| Session_closed

(** val session_activity :
    session_status option -> session_status option -> session_status ->
    session_status option **)

let session_activity preserve previous requested =
  match preserve with
  | Some _ -> None
  | None ->
    (match previous with
     | Some s ->
       (match s with
        | Session_processing ->
          (match requested with
           | Session_processing -> None
           | Session_active -> Some requested
           | Session_suspended -> Some requested
           | Session_closed -> Some requested)
        | Session_active ->
          (match requested with
           | Session_processing -> Some requested
           | Session_active -> None
           | Session_suspended -> Some requested
           | Session_closed -> Some requested)
        | Session_suspended ->
          (match requested with
           | Session_processing -> Some requested
           | Session_active -> Some requested
           | Session_suspended -> None
           | Session_closed -> Some requested)
        | Session_closed ->
          (match requested with
           | Session_processing -> Some requested
           | Session_active -> Some requested
           | Session_suspended -> Some requested
           | Session_closed -> None))
     | None -> Some requested)

(** val session_stop :
    session_status option -> session_status -> session_status **)

let session_stop preserve requested =
  match preserve with
  | Some latest -> latest
  | None -> requested

type 'c channel_choice =
| Every_channel
| These_channels of 'c list

type ('c, 'a) channel_post = { post_channel : 'c; post_in_channel : bool;
                               post_by_person : bool; post_writer : 'a;
                               post_calls : 'a list; post_calls_keeper : 
                               bool }

type owner_call =
| Owner_call_dropped
| Owner_call_observed

(** val channel_chosen :
    ('a1 -> 'a1 -> bool) -> 'a1 channel_choice -> 'a1 -> bool **)

let channel_chosen same choice channel =
  match choice with
  | Every_channel -> true
  | These_channels chosen -> existsb (same channel) chosen

(** val calls_owner :
    ('a2 -> 'a2 -> bool) -> 'a2 -> ('a1, 'a2) channel_post -> bool **)

let calls_owner same owner post =
  (&&)
    ((&&)
      ((&&) ((&&) post.post_in_channel post.post_by_person)
        (negb post.post_calls_keeper))
      (negb (same owner post.post_writer)))
    (existsb (same owner) post.post_calls)

(** val owner_call_for :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 channel_choice option
    -> 'a2 -> ('a1, 'a2) channel_post -> owner_call **)

let owner_call_for same_channel same_account cable owner post =
  match cable with
  | Some choice ->
    if (&&) (calls_owner same_account owner post)
         (channel_chosen same_channel choice post.post_channel)
    then Owner_call_observed
    else Owner_call_dropped
  | None -> Owner_call_dropped
