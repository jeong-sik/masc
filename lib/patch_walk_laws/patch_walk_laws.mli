
val negb : bool -> bool

val app : 'a1 list -> 'a1 list -> 'a1 list

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val repeated : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list

type walk_tool =
| Web_search
| Browser_look

val all_walk_tools : walk_tool list

val walk_tool_eqb : walk_tool -> walk_tool -> bool

val sends_outside : walk_tool -> bool

val reads_private : walk_tool -> bool

val opens_sites : walk_tool -> bool

val declares_tool : walk_tool list -> walk_tool -> bool

val run_tools : walk_tool list -> walk_tool list

type stage =
| Stage_walk
| Stage_review

type offered_tool =
| Offer_verdict
| Offer_lookup of walk_tool

type memory_mode =
| Memory_none
| Memory_digest

type ('w, 'a) walk_decl = { wd_id : 'w; wd_keeper : 'a;
                            wd_host_is_operator : bool;
                            wd_tools : walk_tool list;
                            wd_names_a_site : bool;
                            wd_memory : memory_mode; wd_review : 'w option }

type walk_out =
| Walk_answered
| Walk_blocked
| Walk_failed

module Fanout :
 sig
  val on_patch :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list
 end

type ('w, 'a) cable_source =
| From_walk of 'w * walk_out
| From_connector_message of 'a
| From_connector_answer of 'a * 'w option
| From_other

type ('w, 'a) cable_target =
| To_walk_run of 'w
| To_connector_turn of 'a
| To_connector_reply of 'a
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
| Private_answer_elsewhere of 'w
| Sites_missing of 'w
| Unknown_walk of 'w
| Connector_message_elsewhere of 'a
| Connector_turn_other_input of 'a
| Connector_answer_elsewhere of 'a
| Connector_reply_other_input of 'a
| Connector_reviewer_elsewhere of 'a
| Connector_message_twice of 'a
| Connector_answer_twice of 'a
| Connector_path_unpaired of 'a

type wiring_rule =
| Rule_unique_walks
| Rule_host
| Rule_digest_tools
| Rule_digest_answer
| Rule_review_target
| Rule_reviewer
| Rule_private_answer
| Rule_sites
| Rule_endpoint
| Rule_connector_message_target
| Rule_connector_turn_input
| Rule_connector_answer_target
| Rule_connector_reply_input
| Rule_connector_reviewer
| Rule_one_connector_message
| Rule_one_connector_answer
| Rule_connector_pair

val all_rules : wiring_rule -> bool

val declares :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> bool

val find_walk :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> ('a1, 'a2)
  walk_decl option

val reviews : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) walk_decl -> bool

val cable_review : ('a1, 'a2) cable -> 'a1 option

val cable_reviews : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool

val is_digest : ('a1, 'a2) walk_decl -> bool

val plugs_run : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool

val from_walk : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool

val answers_from : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool

val answer_stays : ('a1, 'a2) cable -> bool

val message_keeper : ('a1, 'a2) cable -> 'a2 option

val answer_keeper : ('a1, 'a2) cable -> 'a2 option

val keepers :
  (('a1, 'a2) cable -> 'a2 option) -> ('a1, 'a2) cable list -> 'a2 list

val holds : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 -> bool

val host_rule : ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list

val digest_tools_rule : ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list

val digest_answer_rule :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl ->
  ('a1, 'a2) refusal list

val reads_something_private : ('a1, 'a2) walk_decl -> bool

val private_answer_rule :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl ->
  ('a1, 'a2) refusal list

val sites_rule : ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list

val review_target_rule :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) walk_decl
  -> ('a1, 'a2) refusal list

val reviewer_rule :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable list
  -> ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list

val endpoint_rule :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable ->
  ('a1, 'a2) refusal list

val connector_message_target_rule :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val connector_turn_input_rule :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val connector_answer_target_rule :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val connector_reply_input_rule :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val connector_reviewer_rule :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) walk_decl list
  -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val connector_pair_rule :
  ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal list

val gate :
  (wiring_rule -> bool) -> wiring_rule -> ('a1, 'a2) refusal list -> ('a1,
  'a2) refusal list

val walk_refusals_with :
  ('a1 -> 'a1 -> bool) -> (wiring_rule -> bool) -> ('a1, 'a2) walk_decl list
  -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list

val cable_refusals_with :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
  ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list

val check_with :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
  ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal
  list

val check :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) walk_decl list
  -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal list

val review_tools :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> offered_tool
  list option

val stage_tools :
  ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) walk_decl
  -> stage -> offered_tool list option

type block_reason =
| Private_record
| Another_person
| Secret
| Internal_id
| Off_instructions

type verdict =
| Pass
| Block of block_reason

type size_refusal =
| Size_context_overflow
| Size_body_refused

type model_stop =
| Stop_output_limit
| Stop_withheld
| Stop_repeating

type 't failure =
| Runtime_refused
| Walk_error
| Review_runtime_refused
| Review_error
| Review_no_verdict
| Review_many_verdicts
| Input_too_large of size_refusal
| Provider_held of 't
| Model_stopped of model_stop

type ('d, 't) walk_end =
| Walk_answer of 'd
| Walk_refused
| Walk_too_large of size_refusal
| Walk_held of 't
| Walk_stopped of model_stop
| Walk_crashed

type 't review_end =
| Review_verdicts of verdict list
| Review_refused
| Review_too_large of size_refusal
| Review_held of 't
| Review_crashed

type ('d, 't) outcome =
| Answered of 'd
| Answered_reviewed of 'd
| Blocked of block_reason
| Failed of 't failure

type ('d, 't) walk_step =
| Decided of ('d, 't) outcome
| Needs_review of 'd

val after_walk :
  ('a1, 'a2) walk_decl -> ('a3, 'a4) walk_end -> ('a3, 'a4) walk_step

val verdict_outcome : 'a1 -> verdict list -> ('a1, 'a2) outcome

val after_review : 'a1 -> 'a2 review_end -> ('a1, 'a2) outcome

val outcome_port : ('a1, 'a2) outcome -> walk_out

val outcome_draft : ('a1, 'a2) outcome -> 'a1 option

val connector_answer_outcome :
  'a1 option -> 'a2 -> ('a2 -> 'a3 review_end) -> ('a2, 'a3) outcome

type writer_access =
| Let_in
| Let_out
| Access_unread

type ('c, 'w, 'b) answer_cable = { ac_id : 'c; ac_reviewer : 'w option;
                                   ac_closed : 'b option }

type ('b, 't) held_answer =
| Held_closed of 'b
| Held_blocked of block_reason
| Held_failed of 't failure
| Held_path_changed
| Held_let_out
| Held_access_unread

type ('d, 'b, 't) release_decision =
| Goes_out of 'd
| Stays of ('b, 't) held_answer

val held_by_access : writer_access -> ('a1, 'a2) held_answer option

val held_before_review :
  ('a1, 'a2, 'a3) answer_cable -> (unit -> writer_access) -> ('a3, 'a4)
  held_answer option

val held_by_second_reading :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3)
  answer_cable -> 'a2 -> ('a1, 'a2, 'a3) answer_cable option -> ('a3, 'a4)
  held_answer option

val release :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3)
  answer_cable -> ('a4, 'a5) outcome -> (unit -> ('a1, 'a2, 'a3)
  answer_cable option) -> (unit -> writer_access) -> ('a4, 'a3, 'a5)
  release_decision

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

val decide_send : recipient_status -> bool -> send_decision

val status_after_send : send_result -> recipient_status

val all_settled : recipient_status list -> bool

type receipt =
| Receipt_absent
| Receipt_claimed
| Receipt_settled
| Receipt_emitted

type receipt_step =
| Step_claim
| Step_settle
| Step_emit of recipient_status list

val receipt_next : receipt -> receipt_step -> receipt option

type restart_decision =
| Restart_none
| Restart_recover
| Restart_rerun
| Restart_resend

val on_restart : receipt -> bool -> restart_decision
