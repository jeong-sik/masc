(* See the interface. *)

module A = Login_credential_answers
module Bs = Authz_browser_session
module Guests = Authz_slack_guest
module Keepers = Authz_keeper_state
module P = Authz_principal_state
module Pats = Authz_pat_state
module Players = Authz_player_credential_state
module R = Login_routes
module S = Authz_state
module Services = Authz_service_credential_state
module Sessions = Authz_session_state
module Subject = Authz_records.Subject
module T = Authz_types
module Use = Authz_credential_use

open Result.Syntax
let path = "/api/v1/auth/credentials"
let refused ?(fields = []) status text = R.json status (("error", `String text) :: fields)
let not_an_admin = "only an active Admin reads or ends what others are signed in with"

let as_admin (t : R.t) request f =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Bs.user_id = admin; session_id = current; expires_at_ms = _ }, state) ->
    if S.acts_as_admin state admin
    then f ~admin ~current ~state
    else refused R.Forbidden_403 not_an_admin
;;

let owned_by user_id fields = `Assoc (fields @ [ "user_id", `String (T.User_id.to_string user_id) ])

let services zone (state : S.t) =
  List.filter_map
    (fun (credential_id, { Services.service_id; issued_at_ms; _ }) ->
      match Services.find_active state.service_credentials credential_id with
      | Error (_ : Services.inactive) -> None
      | Ok (_ : Services.credential) ->
        Some
          (`Assoc
              ([ "credential_id", `String (T.Service_credential_id.to_string credential_id)
               ; "service_id", `String (T.Service_id.to_string service_id)
               ; "issued_at_ms", `Int issued_at_ms
               ; A.status_of_active state (Subject.Service_credential credential_id)
               ]
               @ A.last_use zone (Use.Service_credential credential_id))))
    (Services.bindings state.service_credentials)
;;

let players zone (state : S.t) ~now_ms =
  List.filter_map
    (fun (credential_id, { Players.player_name; issued_at_ms; expires_at_ms; _ }) ->
      match Players.find_active state.player_credentials credential_id ~now_ms with
      | Error (_ : Players.inactive) -> None
      | Ok (_ : Players.credential) ->
        Some
          (`Assoc
              ([ "credential_id", `String (T.Player_credential_id.to_string credential_id)
               ; "player_name", `String (T.Player_name.to_string player_name)
               ; "issued_at_ms", `Int issued_at_ms
               ; "expires_at_ms", `Int expires_at_ms
               ; A.status_of_active state (Subject.Player_credential credential_id)
               ]
               @ A.last_use zone (Use.Player_credential credential_id))))
    (Players.bindings state.player_credentials)
;;

(* An Admin ends a guest of an Operator Keeper ({!Slack_guest_routes.revoke}), so
   each has a row. The guests of a person's Keeper are its owner's to end, so an
   Admin reads only how many of them are let in. A Slack id is for the registered
   owner alone, so no row holds one. *)
let slack_guests (state : S.t) =
  List.concat_map
    (fun engine_name ->
      let keeper = T.Engine_name.to_string engine_name in
      let guests = Guests.guests state ~engine_name in
      match Keepers.engine_owner state.keepers keeper with
      | None -> []
      | Some Keepers.Operator ->
        List.map
          (fun { Guests.grant_id; let_in = { by; at_ms }; _ } ->
            `Assoc
              [ "grant_id", `String (T.Slack_guest_grant_id.to_string grant_id)
              ; "keeper", `String keeper
              ; "let_in_by", `String (T.User_id.to_string by)
              ; "let_in_at_ms", `Int at_ms
              ; A.status_of_active state (Subject.Slack_guest_grant grant_id)
              ])
          guests
      | Some (Keepers.Person (owner, (_ : T.Keeper_id.t))) ->
        (match List.filter (fun (guest : Guests.guest) -> guest.admitted) guests with
         | [] -> []
         | _ :: _ as admitted ->
           [ `Assoc
               [ "keeper", `String keeper
               ; "owner", `String (T.User_id.to_string owner)
               ; "guests", `Int (List.length admitted)
               ]
           ]))
    (S.keepers_with_slack_guests state)
;;

let list (t : R.t) request =
  as_admin t request (fun ~admin:(_ : T.User_id.t) ~current ~state ->
    let zone = t.R.zone in
    let now_ms = R.ms_of (t.R.now ()) in
    let acting =
      List.filter
        (fun (user_id, (_ : P.principal)) -> S.acts state user_id)
        (P.bindings state.S.principals)
    in
    let user_ids = List.map fst acting in
    let sessions =
      List.concat_map
        (fun user_id ->
          List.map
            (fun session -> owned_by user_id (A.session zone state ~current session))
            (Sessions.active_of_user state.S.sessions user_id ~now_ms))
        user_ids
    in
    let owned_pat ((_ : T.Pat_id.t), (pat : Pats.pat) as listed) =
      Result.map (owned_by pat.user_id) (A.pat zone state ~now_ms listed)
    in
    let shown =
      (* An id alone does not tell the Admin whose a session or a PAT is. *)
      let* people = Masc_result_list.map (Login_member_routes.named state) acting in
      let* pats =
        List.concat_map (fun user_id -> Pats.active_of_user state.S.pats user_id ~now_ms) user_ids
        |> Masc_result_list.map owned_pat
      in
      Ok (people, pats)
    in
    match shown with
    | Error error ->
      refused
        R.Internal_error_500
        ("an identity or a scope was not written: " ^ Authz_body.error_to_string error)
    | Ok (people, pats) ->
      R.json
        R.Ok_200
        [ A.recorded_since zone
        ; "people", `List (List.map (fun fields -> `Assoc fields) people)
        ; "sessions", `List sessions
        ; "pats", `List pats
        ; "service_credentials", `List (services zone state)
        ; "player_credentials", `List (players zone state ~now_ms)
        ; "slack_guests", `List (slack_guests state)
        ])
;;

let end_all_of (t : R.t) request ~user_id =
  as_admin t request (fun ~admin ~current ~state ->
    match T.User_id.of_string user_id with
    | Error error ->
      refused R.Bad_request_400 ("the user id is refused: " ^ Authz_id.error_to_string error)
    | Ok person when Option.is_none (P.find state.S.principals person) ->
      refused
        R.Not_found_404
        (Printf.sprintf "principal %s is not found" (T.User_id.to_string person))
    | Ok person ->
      let now_ms = R.ms_of (t.R.now ()) in
      let counts ~sessions ~pats = [ "ended_sessions", `Int sessions; "ended_pats", `Int pats ] in
      (* An Admin who loses the role half way ends nothing more, and what is left
         of the person is not theirs to end. *)
      let stopped fields error =
        if S.acts_as_admin (Authz_zone.snapshot t.R.zone).state admin
        then A.refused ~fields error
        else refused ~fields R.Forbidden_403 not_an_admin
      in
      (* The session of the request goes after the others: while one of them is
         left, the Admin can ask again. *)
      let of_the_request, elsewhere =
        Sessions.active_of_user state.S.sessions person ~now_ms
        |> List.map fst
        |> List.partition (T.Session_id.equal current)
      in
      (match A.end_each (Bs.sign_out t.R.zone ~user_id:admin) (elsewhere @ of_the_request) with
       | Error (ended, error) -> stopped (counts ~sessions:ended ~pats:0) error
       | Ok ended_sessions ->
         let signed_out answer =
           match of_the_request with
           | [] -> answer
           | _ :: _ -> R.clearing_the_session answer
         in
         (* The tokens are read once the sign-ins have ended. Whoever held one of
            those could issue a token until then, and cannot any more
            ({!Login_pat_routes.issue}). *)
         let pats =
           Pats.active_of_user (Authz_zone.snapshot t.R.zone).state.S.pats person ~now_ms
           |> List.map fst
         in
         (match A.end_each (Authz_pat.revoke t.R.zone ~user_id:admin) pats with
          | Error (ended, error) ->
            signed_out (stopped (counts ~sessions:ended_sessions ~pats:ended) error)
          | Ok ended_pats ->
            signed_out
              (R.json
                 R.Ok_200
                 (("user_id", `String (T.User_id.to_string person))
                  :: counts ~sessions:ended_sessions ~pats:ended_pats)))))
;;
