open Result.Syntax
module Vocabulary = Runtime_standing_vocabulary

type state = Runtime_standing_laws.state =
  | Blocked_account
  | Deferred
  | Blocked
  | Verified
  | Unverified

type cause = Runtime_standing_laws.cause =
  | Cause_rate
  | Cause_window
  | Cause_payment
  | Cause_credential
  | Cause_provider
  | Cause_connection
  | Cause_request
  | Cause_key_missing
  | Cause_program_missing

type until_by = Runtime_standing_laws.until_by = By_provider | By_masc

type t = { state : state; cause : cause option; until : (float * until_by) option }

let holds_calls_back { state; cause = _; until = _ } =
  match state with
  | Blocked_account | Deferred | Blocked -> true
  | Verified | Unverified -> false

let known path named word =
  match named word with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: unknown value %S" path word)

let read path ~state ~cause ~until =
  let* state = known (path ^ ".state") Vocabulary.state_named state in
  let* cause =
    match cause with
    | None -> Ok None
    | Some word ->
        Result.map Option.some (known (path ^ ".cause") Vocabulary.cause_named word)
  in
  let* until =
    match until with
    | None -> Ok None
    | Some (at, word) ->
        let* by = known (path ^ ".until.by") Vocabulary.until_by_named word in
        Ok (Some (at, by))
  in
  Ok { state; cause; until }
