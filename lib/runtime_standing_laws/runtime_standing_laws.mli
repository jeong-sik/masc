
val negb : bool -> bool

val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option

val fst : ('a1 * 'a2) -> 'a1

val snd : ('a1 * 'a2) -> 'a2



val fold_right : ('a2 -> 'a1 -> 'a1) -> 'a1 -> 'a2 list -> 'a1

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type attempt_failure =
| Server_error
| Provider_capacity
| Network_transient
| Provider_timeout

val all_attempt_failures : attempt_failure list

type cause =
| Cause_rate
| Cause_window
| Cause_payment
| Cause_credential
| Cause_provider
| Cause_connection
| Cause_request
| Cause_key_missing
| Cause_program_missing

val all_causes : cause list

type state =
| Blocked_account
| Deferred
| Blocked
| Verified
| Unverified

val all_states : state list

type demotion =
| Not_demoted
| Failed_without_rest
| Told_to_rest

val all_demotions : demotion list

module CandidateOrder :
 sig
  val finish : 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list

  val collect :
    ('a1 -> demotion) -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1
    list

  val order : ('a1 -> demotion) -> 'a1 list -> 'a1 list
 end

type until_by =
| By_provider
| By_masc

val all_until_bys : until_by list

type scope_rest_cause =
| Scope_window
| Scope_payment

val attempt_failure_cause : attempt_failure -> cause

val scope_rest_cause_cause : scope_rest_cause -> cause

type account_facts = { af_program_missing : bool; af_key_missing : bool;
                       af_credential_refused : bool;
                       af_payment_refused_undated : bool;
                       af_quota_refused_undated : bool;
                       af_every_request_refused : bool }

val no_account_facts : account_facts

val account_cause : account_facts -> cause option

type 'time rate_limit = { rl_noted_at : 'time; rl_retry_ends : 'time option }

type ('time, 'recorder) failed_attempt = { fa_noted_at : 'time;
                                           fa_failure : attempt_failure;
                                           fa_recorded_by : 'recorder }

type 'time answered = { an_started_at : 'time option; an_at : 'time }

type ('time, 'recorder) cell = { c_rate : 'time rate_limit option;
                                 c_failed : ('time, 'recorder) failed_attempt
                                            option;
                                 c_success : 'time answered option }

type 'time scope_rest = { sr_until : 'time; sr_by : until_by;
                          sr_cause : scope_rest_cause }

type 'time standing = { st_state : state; st_cause : cause option;
                        st_until : ('time * until_by) option }

type 'recorder walk_start =
| Fresh_walk_by of 'recorder
| Every_mark_demotes

val empty_cell : ('a1, 'a2) cell

val note_rate_limit :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> ('a1, 'a2) cell -> ('a1, 'a2)
  cell

val note_failed_attempt :
  ('a1 -> 'a1 -> bool) -> 'a1 -> attempt_failure -> 'a2 -> ('a1, 'a2) cell ->
  ('a1, 'a2) cell

val clear_before_answered_attempt :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2) cell

val note_success :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2)
  cell

val note_answered :
  ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2)
  cell

val observe :
  ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> ('a1, 'a2) cell

val rate_rest :
  ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 rate_limit ->
  'a1 * until_by

val rate_rest_at :
  ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> ('a1, 'a2) cell
  -> ('a1 * until_by) option

val scope_rest_at :
  ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> 'a1 scope_rest
  option

val pick_rest :
  ('a1 -> 'a1 -> bool) -> ('a1 scope_rest -> 'a2) -> (('a1 * until_by) ->
  'a2) -> 'a1 scope_rest option -> ('a1 * until_by) option -> 'a2 option

val scope_deadline : 'a1 scope_rest -> 'a1 * until_by

val deferral :
  ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1 scope_rest
  option -> ('a1, 'a2) cell -> (cause * ('a1 * until_by)) option

val path_release :
  ('a1 -> 'a1 -> bool) -> 'a1 scope_rest option -> ('a1 * until_by) option ->
  ('a1 * until_by) option

val failed_attempt_demotion :
  ('a2 -> 'a2 -> bool) -> 'a2 walk_start -> ('a1, 'a2) failed_attempt option
  -> demotion

val demotion_at :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 rate_limit -> 'a1) ->
  'a1 -> 'a2 walk_start -> 'a1 scope_rest option -> ('a1, 'a2) cell ->
  demotion

val runtime_standing :
  ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> account_facts ->
  'a1 scope_rest option -> ('a1, 'a2) cell -> 'a1 standing

val is_state : state -> 'a1 standing -> bool

val account_standing :
  ('a1 -> 'a1 -> bool) -> 'a1 -> account_facts -> 'a1 scope_rest option ->
  'a1 standing list -> 'a1 standing option

val earlier : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option

val next_change :
  ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1 scope_rest
  option -> ('a1, 'a2) cell -> 'a1 option

module Publication :
 sig
  val eligible : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool

  val extend : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> 'a1 option

  val latest :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a2 -> 'a2 option -> 'a2 option

  val quota_deadline :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> 'a1 option

  val release :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option -> 'a1 option -> 'a1

  val floor_released :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> 'a1 option -> bool
 end

module Waits :
 sig
  val add :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a1) -> 'a2 -> 'a2 list
    -> 'a2 list

  val active :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list

  val clear :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list

  val project : ('a1 -> 'a2) -> 'a1 list -> 'a2 option -> 'a2 option

  val display :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> ('a2 -> 'a3) -> ('a3 -> 'a1
    option) -> 'a2 list -> 'a3 option -> 'a3 option
 end

module Exact :
 sig
  val scope_hold :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> 'a1 option

  val rate_hold : ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cell -> 'a1 option

  val stated :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 scope_rest option -> ('a1, 'a2) cell
    -> 'a1 option

  type 't placement =
  | Ready
  | Resting
  | Held of 't

  val place :
    ('a1 -> 'a1 -> bool) -> ('a1 rate_limit -> 'a1) -> 'a1 -> 'a1 scope_rest
    option -> ('a1, 'a2) cell -> 'a1 placement

  val all_resting : ('a1 -> bool) -> 'a1 list -> bool
 end

module Walk :
 sig
  val offer : 'a1 list -> 'a1 list -> 'a1 list

  type ('value, 'failure, 'reason) visit_end =
  | Answer of 'value
  | Advance of 'failure
  | Stop of 'reason

  type ('slot, 'value, 'failure, 'reason) after =
  | Answered of 'value * 'slot list
  | Stopped of 'reason * 'slot list
  | Goes_on of 'failure * 'slot list

  val spent : ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) list -> 'a1 -> 'a1 -> bool

  val after_visit :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) list -> 'a1 -> 'a1 list
    -> ('a3, 'a4, 'a5) visit_end -> ('a1, 'a3, 'a4, 'a5) after

  val stays_open : ('a1 -> bool) -> 'a1 list -> bool
 end

module ModelPool :
 sig
  type purpose =
  | Display
  | Admission

  val active : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option

  val project :
    ('a1 -> 'a1 -> bool) -> purpose -> 'a1 -> 'a1 scope_rest option -> 'a1
    option -> 'a1 scope_rest option

  val next :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option -> 'a1 option
 end
