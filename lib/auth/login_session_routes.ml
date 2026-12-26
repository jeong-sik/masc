(* See the interface. *)

module A = Login_credential_answers
module Bs = Authz_browser_session
module R = Login_routes
module S = Authz_state
module Session_id = Authz_types.Session_id
module Sessions = Authz_session_state

open Result.Syntax
let path = "/api/v1/auth/sessions"
let end_others_path = path ^ "/end-others"

(* The browser a person looks for is mostly a recent one. Sessions of one
   millisecond keep the order of their ids. *)
let newest_first sessions =
  List.stable_sort
    (fun ((_ : Session_id.t), (left : Sessions.session)) ((_ : Session_id.t), (right : Sessions.session)) ->
      Int.compare right.issued_at_ms left.issued_at_ms)
    sessions
;;

let list ?(expected_user = R.expected_user_of_values []) (t : R.t) request =
  let read =
    let* signed_in, state = R.acting_reading t request in
    let* () = R.require_expected_user expected_user signed_in.Bs.user_id in
    Ok (signed_in, state)
  in
  match read with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = current; expires_at_ms = _ }, state) ->
    let now_ms = R.ms_of (t.R.now ()) in
    R.json
      R.Ok_200
      [ A.recorded_since t.R.zone
      ; ( "sessions"
        , `List
            (List.map
               (fun session -> `Assoc (A.session t.R.zone state ~current session))
               (newest_first (Sessions.active_of_user state.S.sessions user_id ~now_ms))) )
      ]
;;

let end_one (t : R.t) request ~session_id =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = current; expires_at_ms = _ }, (_ : S.t)) ->
    (match Session_id.of_string session_id with
     | Error error ->
       R.json
         R.Bad_request_400
         [ "error", `String ("the session id is refused: " ^ Authz_id.error_to_string error) ]
     | Ok session_id ->
       (match Bs.sign_out t.R.zone ~user_id session_id with
        | Error error -> A.refused error
        | Ok () ->
          if Session_id.equal session_id current
          then R.clearing_the_session R.no_content
          else R.no_content))
;;

let end_others (t : R.t) request =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = current; expires_at_ms = _ }, state) ->
    let now_ms = R.ms_of (t.R.now ()) in
    let others =
      Sessions.active_of_user state.S.sessions user_id ~now_ms
      |> List.map fst
      |> List.filter (fun session_id -> not (Session_id.equal session_id current))
    in
    let ended count = [ "ended", `Int count ] in
    (match A.end_each (Bs.sign_out t.R.zone ~user_id) others with
     | Ok count -> R.json R.Ok_200 (ended count)
     | Error (count, error) -> A.refused ~fields:(ended count) error)
;;
