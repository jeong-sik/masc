open Json_decode_fields

let ( let* ) = Result.bind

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

type until_by = Until_by_provider | Until_by_masc

type t = { state : state; cause : cause option; until : (float * until_by) option }

(* The wire words are the server's [Runtime_standing.state_to_wire],
   [cause_to_wire] and [until_by_to_wire]. *)
let state_of_wire = function
  | "blocked_account" -> Some Blocked_account
  | "deferred" -> Some Deferred
  | "blocked" -> Some Blocked
  | "verified" -> Some Verified
  | "unverified" -> Some Unverified
  | _ -> None

let cause_of_wire = function
  | "rate" -> Some Cause_rate
  | "window" -> Some Cause_window
  | "payment" -> Some Cause_payment
  | "credential" -> Some Cause_credential
  | "provider" -> Some Cause_provider
  | "connection" -> Some Cause_connection
  | "request" -> Some Cause_request
  | "key_missing" -> Some Cause_key_missing
  | _ -> None

let until_by_of_wire = function
  | "provider" -> Some Until_by_provider
  | "masc" -> Some Until_by_masc
  | _ -> None

let required_nullable_word json key of_wire =
  let* value = required_member json key in
  match value with
  | `Null -> Ok None
  | `String raw -> (
      match of_wire raw with
      | Some v -> Ok (Some v)
      | None -> Error (Printf.sprintf "unknown standing %s %S" key raw))
  | bad -> field_type_error key "a string or null" bad

let required_nullable_time json key =
  let* value = required_member json key in
  match value with
  | `Null -> Ok None
  | `Float f when Float.is_finite f -> Ok (Some f)
  | `Int i -> Ok (Some (Float.of_int i))
  | bad -> field_type_error key "a finite number or null" bad

let decode json =
  let* state_word = required_string_field json "state" in
  let* state =
    match state_of_wire state_word with
    | Some state -> Ok state
    | None -> Error (Printf.sprintf "unknown standing state %S" state_word)
  in
  let* cause = required_nullable_word json "cause" cause_of_wire in
  let* until_at = required_nullable_time json "until" in
  let* until_by = required_nullable_word json "until_by" until_by_of_wire in
  let* until =
    match (until_at, until_by) with
    | Some at, Some by -> Ok (Some (at, by))
    | None, None -> Ok None
    | Some _, None -> Error "standing until has no until_by"
    | None, Some _ -> Error "standing until_by has no until"
  in
  Ok { state; cause; until }

let holds_calls_back { state; cause = _; until = _ } =
  match state with
  | Blocked_account | Deferred | Blocked -> true
  | Verified | Unverified -> false
