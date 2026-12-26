(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let secret_bytes = 32
let secret_length = 2 * secret_bytes

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false
;;

module Cookie = struct
  type t =
    { session_id : Session_id.t
    ; secret : string
    }

  let secret_digest t = Authz_session_event.Secret_digest.of_secret t.secret
  let session_id t = t.session_id
  let to_value t = Session_id.to_string t.session_id ^ "." ^ t.secret

  let of_value value =
    let length = String.length value in
    (* At least one byte of id, the dot, and the secret. *)
    if length < secret_length + 2 || not (Char.equal value.[length - secret_length - 1] '.')
    then None
    else (
      let secret = String.sub value (length - secret_length) secret_length in
      if not (String.for_all is_lower_hex secret)
      then None
      else (
        match Session_id.of_string (String.sub value 0 (length - secret_length - 1)) with
        | Ok session_id -> Some { session_id; secret }
        | Error (_ : Authz_id.error) -> None))
  ;;
end

(* Keeps the token from being the digest of the secret in the log, or of any
   other protocol's text. *)
let csrf_domain = "masc-authz-browser-session-csrf-v1\n"

let csrf_token (cookie : Cookie.t) =
  Agent_core_sha256.hex (csrf_domain ^ cookie.Cookie.secret)
;;

let csrf_matches cookie token = Eqaf.equal (csrf_token cookie) token

let write zone ~user_id event =
  Authz_write.write
    zone
    ~author:(Author.person user_id)
    ~kind:Authz_record.Kind.Session
    (Authz_session_event.to_body event)
;;

(* The state can refuse the record for one that landed between the snapshot
   and the commit, so a refusal is tried again with a new id. *)
let issue zone ~user_id ~draw ~replaces =
  let rec go left =
    let* session_id =
      Authz_write.draw_id ~draw ~of_string:Session_id.of_string ~taken:(fun session_id ->
        Option.is_some (Authz_session_state.find (Authz_zone.snapshot zone).state.sessions session_id))
    in
    let secret = Random_id.hex ~bytes:secret_bytes in
    let secret_digest = Authz_session_event.Secret_digest.of_secret secret in
    match
      write zone ~user_id (Authz_session_event.Issued { session_id; user_id; secret_digest; replaces })
    with
    | Ok () -> Ok { Cookie.session_id; secret }
    | Error error ->
      (match Authz_write.cause error with
       | Authz_write.State_refused (_ : Authz_state.refusal) when left > 1 -> go (left - 1)
       | Authz_write.State_refused (_ : Authz_state.refusal)
       | Authz_write.Not_built
       | Authz_write.Zone_unavailable -> Error error)
  in
  go Authz_write.attempts
;;

type signed_in =
  { user_id : User_id.t
  ; session_id : Session_id.t
  ; expires_at_ms : int
  }

type refusal =
  | Unknown
  | Ended
  | Expired
  | Secret_differs
  | Revocation_pending
  | Principal_revocation_pending of User_id.t

let refusal_to_string = function
  | Unknown -> "no session has the id of the cookie"
  | Ended ->
    "the session of the cookie was ended or replaced, or its person was stopped after it was issued"
  | Expired -> "the session of the cookie has expired"
  | Secret_differs -> "the cookie does not carry the secret of its session"
  | Revocation_pending ->
    "a revocation of the session of the cookie was given up before it reached the log"
  | Principal_revocation_pending user_id ->
    Printf.sprintf
      "a revocation of the principal %s of the session was given up before it reached the log"
      (User_id.to_string user_id)
;;

(* The record that stops a person cuts their open sessions off, so a session of
   someone who is not active has ended. *)
let authenticate (trusted : Authz_zone.trusted) ~now_ms (cookie : Cookie.t) =
  let state = (trusted :> Authz_zone.snapshot).state in
  match Authz_session_state.find_active state.sessions cookie.Cookie.session_id ~now_ms with
  | Error Authz_session_state.Unknown -> Error Unknown
  | Error Authz_session_state.Ended -> Error Ended
  | Error Authz_session_state.Expired -> Error Expired
  | Ok { Authz_session_state.user_id; secret_digest; issued_at_ms; status = _ } ->
    if
      not
        (Authz_session_event.Secret_digest.equal
           secret_digest
           (Authz_session_event.Secret_digest.of_secret cookie.Cookie.secret))
    then Error Secret_differs
    else if Authz_state.is_held state (Subject.Session cookie.Cookie.session_id)
    then Error Revocation_pending
    else (
      match Authz_state.standing state user_id with
      | Authz_state.Inactive -> Error Ended
      | Authz_state.Held -> Error (Principal_revocation_pending user_id)
      | Authz_state.Acting ->
        Ok
          { user_id
          ; session_id = cookie.Cookie.session_id
          ; expires_at_ms = issued_at_ms + Authz_session_state.lifetime_ms
          })
;;

let sign_out zone ~user_id session_id =
  let cut_off (state : Authz_state.t) =
    match Authz_session_state.find state.sessions session_id with
    | Some { Authz_session_state.status = Authz_session_state.Cut_off; _ } ->
      Some (Authz_state.Session (Authz_session_state.Already_ended session_id))
    | Some
        { Authz_session_state.status =
            Authz_session_state.Open | Authz_session_state.Revoked | Authz_session_state.Replaced _
        ; _
        }
    | None -> None
  in
  Authz_write.write_unless
    zone
    ~refused:cut_off
    ~author:(Author.person user_id)
    ~kind:Authz_record.Kind.Session
    (Authz_session_event.to_body (Authz_session_event.Revoked { session_id }))
;;
