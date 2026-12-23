
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type ('p, 's) identity =
| Slack_account of 's option * 's
| Discord_account of 's
| Masc_person of 'p
| Operator_console
| Bot_app of 's
| Web_domain of 's
| Addon_output of 's * 's
| Workspace
| Unknown_writer

type 'p principal =
| Person of 'p
| Operator
| Nobody

type standing =
| Linked_person
| Guest
| Stranger
| Bot
| Web
| Addon_outside
| Workspace_file
| Unknown

type effect_kind =
| Within
| Answers_here
| Posts_elsewhere
| Hands_off
| Persists
| Writes_outside
| Sends_to_network
| Runs_code

type 'p account_fact =
| Linked of 'p * bool
| Admitted_guest
| No_grant
| Not_read

type 'k rule = { rule_keeper : 'k; rule_writers : standing list;
                 rule_ask : effect_kind list }

type 'k rules_state =
| Rules_read of 'k rule list
| Rules_unread

type ('p, 's) record_state =
| Recorded of ('p, 's) identity list
| Unrecorded

type verdict =
| Run
| Ask

type answerer =
| No_question
| Asks_judge
| Asks_person

type ('p, 's) tool_ref =
| Known of effect_kind * ('p, 's) identity list
| Unresolved

type ('p, 's) entry =
| Installed
| Spoken of ('p, 's) identity
| Embedded of ('p, 's) identity list
| Host_signal of ('p, 's) identity list
| Carried_row of ('p, 's) identity list option
| Tool_result of ('p, 's) tool_ref
| Native_runtime_start

type ('p, 's) session_event =
| Entered of ('p, 's) identity list
| Compacted
| New_session

type 'p speaker =
| Dashboard of 'p option * bool
| Linked_channel_person of 'p
| Unverified_channel_person
| Agent_session
| Keeper_sender of 'p principal
| Autonomous_wake of 'p option
| Schedule_tick of 'p principal
| Resumed of 'p principal

type ('p, 's) grant = { granted_record : ('p, 's) identity list;
                        granted_principal : 'p principal }

type route =
| Proceed
| Chat_ask
| Gate_park

type posture =
| No_client
| Native_none
| Native_read
| Native_full

type refusal =
| Unregistered_keeper
| Native_full_keeper
| No_writers
| No_asks
| Asks_inward

type save_result =
| Saved
| Refused of refusal

type 'k table_read =
| Table_rows of 'k rule list
| Table_disabled
| Table_unreadable

type 'k folder_read =
| Folder_files of 'k table_read list
| Folder_unreadable

val standing_eqb : standing -> standing -> bool

val effect_eqb : effect_kind -> effect_kind -> bool

val target_matches :
  ('a1 -> 'a1 -> bool) -> effect_kind -> 'a1 -> (effect_kind * 'a1) option ->
  bool

val outward : effect_kind -> bool

val mem_standing : standing list -> standing -> bool

val mem_effect : effect_kind list -> effect_kind -> bool

val opt_eqb : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

val identity_eqb :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) identity ->
  ('a1, 'a2) identity -> bool

val mem_identity :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) identity list ->
  ('a1, 'a2) identity -> bool

val principal_eqb :
  ('a1 -> 'a1 -> bool) -> 'a1 principal -> 'a1 principal -> bool

val same_as :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1 principal
  -> ('a1, 'a2) identity -> bool

val operator_identity :
  ('a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2) identity ->
  bool

val own_words :
  ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact)
  -> 'a1 principal -> ('a1, 'a2) identity -> bool

val standing_of :
  ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact)
  -> 'a1 principal -> ('a1, 'a2) identity -> standing option

val standings :
  ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact)
  -> 'a1 principal -> ('a1, 'a2) identity list -> standing list

val rules_for : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 rule list -> 'a1 rule list

val rule_matches : standing list -> effect_kind -> 'a1 rule -> bool

val rule_asks : effect_kind -> 'a1 rule -> bool

val decide :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1 -> bool) -> 'a3 -> 'a3
  rules_state -> ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1 account_fact)
  -> 'a1 principal -> effect_kind -> verdict

val unread_account :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1 principal
  -> ('a1, 'a2) identity -> bool

val needs_person :
  ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a3 rules_state -> ('a1, 'a2)
  record_state -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1 principal -> bool

val unread_account_asks :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a3 -> 'a3 rules_state ->
  ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1
  principal -> effect_kind -> bool

val answered_by :
  ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1 -> bool) -> bool ->
  'a3 -> 'a3 rules_state -> ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1
  account_fact) -> 'a1 principal -> effect_kind -> answerer

val session_step :
  ('a1, 'a2) identity list -> ('a1, 'a2) session_event -> ('a1, 'a2) identity
  list

val session_run :
  ('a1, 'a2) identity list -> ('a1, 'a2) session_event list -> ('a1, 'a2)
  identity list

val carried : ('a1, 'a2) record_state -> ('a1, 'a2) identity list

val tool_effect : ('a1, 'a2) tool_ref -> effect_kind

val tool_writers : ('a1, 'a2) tool_ref -> ('a1, 'a2) identity list

val command_writers : bool -> ('a1, 'a2) identity list

val entry_writers : ('a1, 'a2) entry -> ('a1, 'a2) identity list

val principal_of : 'a1 speaker -> 'a1 principal

val grant_applies :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) grant -> ('a1,
  'a2) record_state -> 'a1 principal -> bool

val persons_of :
  ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2) identity -> 'a1 list

val team_may_match : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool

val same_account :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) identity ->
  ('a1, 'a2) identity -> bool

val person_wrote :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2 -> 'a1
  account_fact) -> ('a1 -> 'a2 list option) -> 'a1 -> ('a1, 'a2) identity ->
  bool

val same_person :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2 -> 'a1
  account_fact) -> ('a1 -> 'a2 list option) -> ('a1, 'a2) identity -> ('a1,
  'a2) identity -> bool

val wrote_in :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2 -> 'a1
  account_fact) -> ('a1 -> 'a2 list option) -> ('a1, 'a2) identity list ->
  ('a1, 'a2) identity -> bool

val answer_accepted :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a2 ->
  'a2 -> 'a1 account_fact) -> ('a1 -> 'a2 list option) -> 'a1 principal ->
  ('a1, 'a2) record_state -> ('a1, 'a2) identity -> bool

val save_check : bool -> posture -> 'a1 rule -> save_result

val row_shape_ok : 'a1 rule -> bool

val read_tables : 'a1 table_read list -> 'a1 rules_state

val read_rules : 'a1 folder_read -> 'a1 rules_state

val route_of : bool -> verdict -> route

type verification =
| Slack_verification
| Authority_snapshot

type reviewer_status =
| Authorized
| Unauthorized
| Verification_pending of verification
| Obsolete

type claim_purpose =
| Answer_waiter
| Retire_waiter

type review_plan =
| Decline_reviewer
| Defer_review
| Consult_timeout
| Try_claim of claim_purpose

val plan_review : reviewer_status option -> review_plan

val may_take_waiter : review_plan -> bool -> bool

type connector_selection =
| No_connector_cable
| All_channel_writers
| Selected_writers of standing list

type connector_choice =
| Ordinary_route
| Path_required
| Test_gate

val choose_connector :
  bool -> connector_selection -> standing -> connector_choice
