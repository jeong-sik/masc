(* See the interface. *)

module A = Login_credential_answers
module R = Login_routes
module S = Authz_state
module Sessions = Authz_session_state
module Subject = Authz_records.Subject

open Result.Syntax
let path = "/api/v1/auth/pats"
let refused status text = R.json status [ "error", `String text ]
let ms_of = R.ms_of

(* What the person chose. Each member is required, so a PAT never gets a scope
   the person did not state (design 4.4), and never comes without a name they
   can tell it by. *)
let issue_request ~now_ms body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | json ->
    (match Authz_body.of_yojson json with
     | Error error -> Error (Authz_body.error_to_string error)
     | Ok
         (Authz_body.Object
           [ ("name", Authz_body.String name); ("scope", scope); ("expires_at_ms", expiry) ]) ->
       let* name =
         Result.map_error
           (fun error -> "the name is refused: " ^ Authz_name.error_to_string error)
           (Authz_name.of_string name)
       in
       let* scope =
         Result.map_error
           (fun error -> "the scope is refused: " ^ Authz_scope_body.error_to_string error)
           (Authz_scope_body.of_body scope)
       in
       let* expires_at_ms =
         match expiry with
         | Authz_body.Null -> Ok None
         | Authz_body.Int expires_at_ms ->
           if expires_at_ms > now_ms
           then Ok (Some expires_at_ms)
           else Error "the expiry is not after now"
         | Authz_body.Bool _ | Authz_body.String _ | Authz_body.List _ | Authz_body.Object _ ->
           Error "expires_at_ms is neither an integer nor null"
       in
       Ok (name, scope, expires_at_ms)
     | Ok
         ( Authz_body.Null
         | Authz_body.Bool _
         | Authz_body.Int _
         | Authz_body.String _
         | Authz_body.List _
         | Authz_body.Object _ ) ->
       Error
         {|the body is not {"name": "...", "scope": ..., "expires_at_ms": ...} with these three members in this order|})
;;

let player_pat_refused = "a Player guest cannot manage personal access tokens"

(* Why a scope that parsed is still refused to this person. RFC
   keeper-events-reach-their-readers D7: a scope that names
   [Manage_operator_keeper] acts on Operator Keepers like an Admin session, so
   only an Admin's session issues one. *)
type scope_refusal = Operator_keeper_effect_needs_admin

let scope_refusal_text = function
  | Operator_keeper_effect_needs_admin ->
    "only an Admin can issue a PAT whose scope names "
    ^ Authz_types.Effect.to_string Authz_types.Effect.Manage_operator_keeper
;;

let admit_scope ~is_admin (scope : Authz_types.Authorization_scope.t) =
  match
    ( Authz_types.Effect_scope.names
        Authz_types.Effect.Manage_operator_keeper
        scope.Authz_types.Authorization_scope.allowed_effects
    , is_admin )
  with
  | true, false -> Error Operator_keeper_effect_needs_admin
  | true, true | false, (true | false) -> Ok ()
;;

type signed_out = Signed_out

(* The request was judged before its record is written, and its session may end
   in between. Whoever ends all of a person's sign-ins ends their tokens after
   them ({!Login_credential_routes.end_all_of}), so a session that has ended
   must not leave a token behind. *)
let still_signed_in session_id (state : S.t) ~at_ms =
  match Sessions.find_active state.S.sessions session_id ~now_ms:at_ms with
  | Ok (_ : Sessions.session) when not (S.is_held state (Subject.Session session_id)) -> Ok ()
  | Ok (_ : Sessions.session) | Error (_ : Sessions.inactive) -> Error Signed_out
;;

let issue (t : R.t) request ~body =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Authz_browser_session.user_id; session_id; expires_at_ms = _ }, state) ->
    if Authz_principal_state.has_player_assignment state.S.principals user_id
    then refused R.Forbidden_403 player_pat_refused
    else (
      match issue_request ~now_ms:(ms_of (t.R.now ())) body with
      | Error text -> refused R.Bad_request_400 text
      | Ok (name, scope, expires_at_ms) ->
        (match
           admit_scope ~is_admin:(Authz_principal_state.is_admin state.S.principals user_id) scope
         with
         | Error refusal -> refused R.Forbidden_403 (scope_refusal_text refusal)
         | Ok () ->
           (match
              Authz_pat.issue_if
                ~name
                t.R.zone
                ~guard:(still_signed_in session_id)
                ~user_id
                ~draw:t.R.draw
                ~scope
                ~expires_at_ms
            with
            | Error error -> A.refused error
            | Ok (Error Signed_out) ->
              refused R.Unauthorized_401 "the session of the request ended before the PAT was issued"
            | Ok (Ok token) ->
              R.json
                R.Ok_200
                [ ( "pat_id"
                  , `String (Authz_types.Pat_id.to_string (Authz_credential_token.Pat.id token)) )
                ; "token", `String (Authz_credential_token.Pat.to_string token)
                ])))
;;

(* The list commits nothing, so it shows the PATs of the
   trusted snapshot that judged the session ({!R.acting_reading}) and reads
   the zone no second time. *)
let list ?(expected_user = R.expected_user_of_values []) (t : R.t) request =
  let read =
    let* ({ Authz_browser_session.user_id; _ }, state) = R.acting_reading t request in
    if Authz_principal_state.has_player_assignment state.S.principals user_id
    then Error (refused R.Forbidden_403 player_pat_refused)
    else
      let* () = R.require_expected_user expected_user user_id in
      Ok (user_id, state)
  in
  match read with
  | Error answer -> answer
  | Ok (user_id, state) ->
    let now_ms = ms_of (t.R.now ()) in
    let entries =
      List.fold_right
        (fun pat entries ->
          let* fields = A.pat t.R.zone state ~now_ms pat in
          let* entries = entries in
          Ok (`Assoc fields :: entries))
        (Authz_pat_state.of_user state.S.pats user_id)
        (Ok [])
    in
    (match entries with
     | Error error ->
       refused R.Internal_error_500 ("a scope was not written: " ^ Authz_body.error_to_string error)
     | Ok entries -> R.json R.Ok_200 [ A.recorded_since t.R.zone; "pats", `List entries ])
;;

let revoke (t : R.t) request ~pat_id =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Authz_browser_session.user_id; _ }, state) ->
    if Authz_principal_state.has_player_assignment state.S.principals user_id
    then refused R.Forbidden_403 player_pat_refused
    else (
      match Authz_types.Pat_id.of_string pat_id with
      | Error error ->
        refused R.Bad_request_400 ("the PAT id is refused: " ^ Authz_id.error_to_string error)
      | Ok pat_id ->
        (match Authz_pat.revoke t.R.zone ~user_id pat_id with
         | Ok () -> R.no_content
         | Error error -> A.refused error))
;;
