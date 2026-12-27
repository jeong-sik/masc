
val negb : bool -> bool

val fst : ('a1 * 'a2) -> 'a1

val app : 'a1 list -> 'a1 list -> 'a1 list

val rev_append : 'a1 list -> 'a1 list -> 'a1 list

val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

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

val settle_hello : socket_identity -> 'a1 other_claim -> 'a1 hello_action

type binding =
| Vacant
| Same_account
| Different_account

type registration =
| Bind
| Refuse

val register : bool -> binding -> registration

type login_source =
| Shared_login
| Installed_login

type 'c login_target =
| Personal_link
| Owner_registration of 'c option

val select_login :
  'a1 option -> 'a1 login_target -> (login_source * 'a1) option

val may_exchange :
  login_source -> login_source -> bool -> bool -> bool -> bool

val invitation_scope : 'a1 -> 'a1 option -> bool -> bool -> 'a1

val same_installation : bool -> bool -> bool

val same_registration :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

val judged_again :
  ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> 'a2 -> 'a1 option -> 'a2 -> 'a1
  option -> 'a2

type 'r prompt_binding =
| Matching_prompt
| Earlier_prompt of 'r
| Unknown_prompt_binding

val bind_prompt :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 prompt_binding

type invitation =
| No_code
| Another_owner_link
| Held
| Current

val guest_permitted : bool -> invitation -> bool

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

val code_step :
  code_lifetime -> code_scope -> code_request -> code_result * code_lifetime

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

val route_for : role -> surface -> route

val admit_control : role -> bool -> bool -> bool

val admit_own_stop : role -> bool -> bool

val stop_target : bool -> bool -> bool -> bool

val resume_guest : role -> bool -> bool

type control =
| Buttons
| Menu
| Dashboard

val draw : bool -> bool -> bool -> control

type source =
| SlackActor of role
| DiscordActor of bool

type verdict =
| WrongActor
| WrongMessage
| WrongSelection
| Record

val may_answer : source -> bool

val answer : source -> bool -> bool -> verdict

type write_intent =
| Preview
| Retire
| Settle

type pacing =
| Write_now
| Coalesce
| Wait_then_write

val pace : write_intent -> bool -> bool -> pacing

type refresh =
| No_change
| Replace_trail
| Clear_text

val retire : bool -> bool -> refresh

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

val notice : reason -> effect_evidence -> issue

val combine_effect : effect_evidence -> effect_evidence -> effect_evidence

type tool_origin =
| Sender_required
| Owner_schedules

val tool_origin_of : ('a1 -> bool) -> 'a1 list -> tool_origin

val recheck_sender : tool_origin -> bool -> bool

val all_issues : issue list

val settlement_issue : issue option -> bool -> issue option

val may_report_unanswered : issue option -> bool

val teardown_issue : issue option -> issue option

val waiting_step :
  ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> 'a3) -> ('a3 * bool) -> 'a1
  -> 'a3 * bool

val waiting_index :
  ('a1 -> ('a2 * bool) option) -> 'a3 -> ('a2 -> 'a3 -> 'a3) -> 'a1 list ->
  'a3 * bool

val eligible :
  ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 -> bool

val keep_wake :
  ('a1 -> ('a2 * bool) option) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 list ->
  'a1 -> 'a1 list

val available_wakes :
  ('a1 -> ('a2 * bool) option) -> 'a3 -> ('a2 -> 'a3 -> 'a3) -> ('a2 -> 'a3
  -> bool) -> bool -> 'a1 list -> 'a1 list * bool

val show_approval : role -> bool -> bool -> bool

type approval_hint =
| On_cards
| On_dashboard

val approval_hint_for : bool list -> approval_hint option

type delivery =
| Ordinary_answer
| Isolated_answer of bool
| Approval_prompt of bool * bool
| Approval_update of bool
| Question_receipt

val permit_delivery : role -> bool -> delivery -> bool

val permit_writer_access : role -> bool -> bool -> bool -> bool

type read_basis =
| Direct_writer of role * bool * bool
| Observed_message of bool
| Accounts_unread

type read_refusal =
| Read_withdrawn
| Read_unavailable

val refuse_read : bool -> read_basis -> read_refusal option

type failed_reply =
| Nothing_visible
| Possibly_visible

val failure_after : effect_evidence -> failed_reply

type preview_observation =
| No_preview
| Accepted_preview of bool * bool
| Uncertain_preview of bool * bool * bool * bool

type preview_plan = { on_upload : effect_evidence;
                      on_removal : effect_evidence; may_repeat : bool }

val plan_preview : bool -> preview_observation -> preview_plan

type 'a pending_reply =
| No_pending_reply
| Awaiting_reply of effect_evidence
| Confirmed_reply of 'a

val await_reply : effect_evidence -> 'a1 pending_reply -> 'a1 pending_reply

val confirm_reply : 'a1 -> 'a1 pending_reply -> 'a1 pending_reply

type head_remainder =
| Pending_blocks
| Pending_pages
| Head_complete

val after_prose : bool -> bool -> bool -> head_remainder

val retract_preview : 'a1 pending_reply -> 'a1 pending_reply

type 'a interruption =
| Silent
| Completed of 'a
| Incomplete of failed_reply

val interrupt_reply : effect_evidence -> 'a1 pending_reply -> 'a1 interruption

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

val reply_plan :
  turn_outcome -> 'a1 option -> 'a1 reply_body * media_disposition

val retire_settlement :
  ('a1 * media_disposition) option -> ('a1 * media_disposition) option

type reply_receipt =
| No_receipt
| Reply_complete
| Reply_failed of failed_reply

val record_part : reply_receipt -> effect_evidence -> reply_receipt

val body_complete : reply_receipt -> bool

val may_follow_body : bool -> bool -> bool

val may_report_missing : bool -> bool -> bool -> bool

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

val can_place : component_slot -> component_kind -> bool

type ('f, 'e) upload_group =
| Upload_batch of 'f * 'f list
| Upload_refused of 'f * 'e

val start_upload :
  ('a1 -> 'a1 list -> 'a2 option) -> 'a1 -> ('a1, 'a2) upload_group

val add_upload :
  ('a1 -> 'a1 list -> 'a2 option) -> ('a1, 'a2) upload_group list -> 'a1 ->
  ('a1, 'a2) upload_group list

val group_uploads :
  ('a1 -> 'a1 list -> 'a2 option) -> 'a1 list -> ('a1, 'a2) upload_group list

type 'r upload_status =
| Unshared
| Share_unknown
| Shared of 'r

val upload_effect : 'a1 upload_status -> effect_evidence

val interrupted_upload : bool -> 'a1 upload_status

val record_upload :
  bool -> reply_receipt -> 'a1 upload_status -> reply_receipt

val record_upload_visibility :
  effect_evidence -> 'a1 upload_status -> effect_evidence

val restore_table : bool -> 'a1 upload_status -> bool

type session_status =
| Session_processing
| Session_active
| Session_suspended
| Session_closed

val session_activity :
  session_status option -> session_status option -> session_status ->
  session_status option

val session_stop : session_status option -> session_status -> session_status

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

val channel_chosen : ('a1 -> 'a1 -> bool) -> 'a1 channel_choice -> 'a1 -> bool

val calls_owner :
  ('a2 -> 'a2 -> bool) -> 'a2 -> ('a1, 'a2) channel_post -> bool

val owner_call_for :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 channel_choice option
  -> 'a2 -> ('a1, 'a2) channel_post -> owner_call
