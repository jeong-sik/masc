type state = Blocked_account | Deferred | Blocked | Verified | Unverified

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

type until_by = Until_by_provider | Until_by_masc

type t = { state : state; cause : cause option; until : (float * until_by) option }

let holds_calls_back { state; cause = _; until = _ } =
  match state with
  | Blocked_account | Deferred | Blocked -> true
  | Verified | Unverified -> false
