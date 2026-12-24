(* See the interface. *)

open Authz_types
open Authz_records
module R = Login_routes
module S = Authz_state

let ( let* ) = Result.bind
let entry_prefix = "/api/v1/auth/runtimes/"
let refused status text = R.json status [ "error", `String text ]
let ms_of = R.ms_of
let player_grant_refused = "a Player guest cannot manage Runtime grants"
let no_such_runtime runtime_id = "this person has no Runtime " ^ Runtime_id.to_string runtime_id
let no_such_grant grant_id = "this Runtime has no grant " ^ Grant_id.to_string grant_id

let operator_keeper_effect_refused =
  "only an Admin can grant " ^ Effect.to_string Effect.Manage_operator_keeper
;;

let issue_request ~now_ms body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | json ->
    (match Authz_body.of_yojson json with
     | Error error -> Error (Authz_body.error_to_string error)
     | Ok
         (Authz_body.Object
            [ ("grantee", Authz_body.String grantee_raw)
            ; ("allowed_effects", effects_body)
            ; ("expires_at_ms", expiry)
            ]) ->
       let* grantee =
         Result.map_error
           (fun error -> "the grantee user id is refused: " ^ Authz_id.error_to_string error)
           (User_id.of_string grantee_raw)
       in
       let* allowed_effects =
         Result.map_error
           (fun error ->
              "the allowed_effects are refused: " ^ Authz_scope_body.error_to_string error)
           (Authz_scope_body.effect_set_of_body effects_body)
       in
       let* () =
         if Effect.Set.is_empty allowed_effects
         then Error "allowed_effects must name at least one effect"
         else Ok ()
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
       Ok (grantee, allowed_effects, expires_at_ms)
     | Ok
         ( Authz_body.Null
         | Authz_body.Bool _
         | Authz_body.Int _
         | Authz_body.String _
         | Authz_body.List _
         | Authz_body.Object _ ) ->
       Error
         {|the body is not {"grantee": "...", "allowed_effects": [...], "expires_at_ms": ...} with these three members in this order|})
;;

let grant_answer ~text = function
  | S.Not_the_runtime_owner { runtime_id; author = _ } ->
    R.Not_found_404, no_such_runtime runtime_id
  | S.Grantee_not_active (_ : User_id.t) -> R.Not_found_404, text
  | S.Cannot_grant_to_self (_ : User_id.t)
  | S.Grantee_is_player (_ : User_id.t)
  | S.Empty_grant_effects
  | S.Effects_exceed_runtime _ -> R.Bad_request_400, text
  | S.Active_grant_exists _ -> R.Conflict_409, text
  | S.Grant_author_not_active (_ : User_id.t) -> R.Forbidden_403, text
  | S.Grant_already_named (_ : Grant_id.t)
  | S.Grant_not_a_human (_ : Principal.t)
  | S.Not_a_grant_author (_ : Author.t) -> R.Internal_error_500, text
;;

let revocation_answer ~text = function
  | S.Not_the_grant_owner { grant_id; author = _ } -> R.Not_found_404, no_such_grant grant_id
  | S.Grant_already_revoked (_ : Grant_id.t) -> R.Conflict_409, text
  | S.Revocation_author_not_active (_ : User_id.t) -> R.Forbidden_403, text
  | S.Unsupported_revocation_subject (_ : Subject.t)
  | S.Revocation_not_a_human (_ : Principal.t)
  | S.Not_a_revocation_author (_ : Author.t) -> R.Internal_error_500, text
;;

let state_answer ~text = function
  | S.Runtime_grant refusal -> grant_answer ~text refusal
  | S.Permission_revocation refusal -> revocation_answer ~text refusal
  | S.Author_inactive (_ : User_id.t) | S.Revocation_pending (_ : Subject.t) ->
    R.Forbidden_403, text
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) ->
    R.Service_unavailable_503, text
  | S.Runtime_grant_unreadable _
  | S.Permission_revocation_unreadable _
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Invite_unreadable _
  | S.Invite _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Admin_assignment _
  | S.Admin_grant _
  | S.Principal_unreadable _
  | S.Principal_event _
  | S.Kind_not_read _
  | S.Admission_behind_log _
  | S.Closes_without_reduction
  | S.Closes_not_held _
  | S.Cancel_unreadable _
  | S.Canceller_is_not_an_admin _
  | S.Cancel_not_held _
  | S.Cancel_subject_differs _
  | S.Canceller_owns_the_subject _
  | S.Cancel_owner_unknown _
  | S.Registration_unreadable _
  | S.Registration _
  | S.Session_unreadable _
  | S.Session _
  | S.Slack_link_unreadable _
  | S.Slack_link _
  | S.Slack_guest_unreadable _
  | S.Slack_guest _
  | S.Pat_unreadable _
  | S.Pat _
  | S.Service_credential_unreadable _
  | S.Service_credential _
  | S.Player_credential_unreadable _
  | S.Player_credential _
  | S.Provider_account_unreadable _
  | S.Provider_account _
  | S.Runtime_unreadable _
  | S.Runtime _
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Purge _
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _ -> R.Internal_error_500, text
;;

let error_answer error =
  let text = Authz_runtime_grant.error_to_string error in
  match error with
  | Authz_runtime_grant.Commit_failed (Authz_zone.Refused refusal) -> state_answer ~text refusal
  | Authz_runtime_grant.Id_not_drawn (_ : Authz_id.error)
  | Authz_runtime_grant.Body_not_built (_ : Authz_body.error)
  | Authz_runtime_grant.Commit_failed
      (Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _) ->
    R.Internal_error_500, text
  | Authz_runtime_grant.Commit_failed
      ( Authz_zone.Store_stopped _
      | Authz_zone.Log_stopped _
      | Authz_zone.Uncertain _
      | Authz_zone.Store_holds_no_answer
      | Authz_zone.Store_entry_refused _
      | Authz_zone.Abort_not_confirmed _
      | Authz_zone.Settlement_not_written _
      | Authz_zone.Intent_not_written _
      | Authz_zone.Record_not_appended _
      | Authz_zone.Answer_not_written _ ) -> R.Service_unavailable_503, text
;;

let failed error =
  let status, text = error_answer error in
  refused status text
;;

let check_owns_runtime (state : S.t) ~user_id runtime_id =
  match Authz_runtime_state.owner state.S.runtimes runtime_id with
  | Some owner when User_id.equal owner user_id -> Ok ()
  | Some (_ : User_id.t) | None -> Error (refused R.Not_found_404 (no_such_runtime runtime_id))
;;

let parse_runtime_id raw =
  Result.map_error
    (fun error ->
       refused R.Bad_request_400 ("the Runtime id is refused: " ^ Authz_id.error_to_string error))
    (Runtime_id.of_string raw)
;;

let parse_grant_id raw =
  Result.map_error
    (fun error ->
       refused R.Bad_request_400 ("the grant id is refused: " ^ Authz_id.error_to_string error))
    (Grant_id.of_string raw)
;;

let status_of ~now_s (grant : Runtime_grant.t) =
  match grant.status with
  | Grant_status.Revoked | Grant_status.Purged -> "revoked"
  | Grant_status.Active ->
    (match grant.kind with
     | Runtime_grant.Delegated { expires_at = Some deadline } when now_s >= deadline -> "expired"
     | Runtime_grant.Delegated { expires_at = Some _ | None } | Runtime_grant.Self -> "open")
;;

let grantee_label = function
  | Principal.Human user_id -> User_id.to_string user_id
  | Principal.Service service_id -> Service_id.to_string service_id
;;

let listed ~now_s (grant_id, (grant : Runtime_grant.t)) =
  let* effects = Authz_scope_body.effect_set_to_body grant.allowed_effects in
  let expires_at_ms =
    match grant.kind with
    | Runtime_grant.Delegated { expires_at = Some deadline } ->
      `Int (Float.to_int (Float.round (deadline *. 1000.)))
    | Runtime_grant.Delegated { expires_at = None } | Runtime_grant.Self -> `Null
  in
  Ok
    (`Assoc
        [ "grant_id", `String (Grant_id.to_string grant_id)
        ; "runtime_id", `String (Runtime_id.to_string grant.runtime_id)
        ; "grantee", `String (grantee_label grant.grantee)
        ; "allowed_effects", Authz_body.to_yojson effects
        ; "expires_at_ms", expires_at_ms
        ; "status", `String (status_of ~now_s grant)
        ])
;;

let acting_non_player (t : R.t) request =
  let* ({ Authz_browser_session.user_id; _ }, state) = R.acting_reading t request in
  if Authz_principal_state.has_player_assignment state.S.principals user_id
  then Error (refused R.Forbidden_403 player_grant_refused)
  else Ok (user_id, state)
;;

let list ~expected_user (t : R.t) request ~runtime_id =
  let read =
    let* user_id, state = acting_non_player t request in
    let* () = R.require_expected_user expected_user user_id in
    let* runtime_id = parse_runtime_id runtime_id in
    let* () = check_owns_runtime state ~user_id runtime_id in
    Ok (runtime_id, state)
  in
  match read with
  | Error answer -> answer
  | Ok (runtime_id, state) ->
    let now_s = Float.of_int (ms_of (t.R.now ())) /. 1000. in
    let delegated =
      Authz_runtime_grant_state.of_runtime state.S.runtime_grants runtime_id
      |> List.filter (fun ((_ : Grant_id.t), (grant : Runtime_grant.t)) ->
        match grant.kind with
        | Runtime_grant.Delegated _ -> true
        | Runtime_grant.Self -> false)
    in
    let entries =
      List.fold_right
        (fun entry acc ->
           let* item = listed ~now_s entry in
           let* items = acc in
           Ok (item :: items))
        delegated
        (Ok [])
    in
    (match entries with
     | Error error ->
       refused
         R.Internal_error_500
         ("grant effects were not written: " ^ Authz_body.error_to_string error)
     | Ok entries -> R.json R.Ok_200 [ "grants", `List entries ])
;;

let issue (t : R.t) request ~runtime_id ~body =
  let prepared =
    let* user_id, state = acting_non_player t request in
    let* runtime_id = parse_runtime_id runtime_id in
    let* () = check_owns_runtime state ~user_id runtime_id in
    let* grantee, allowed_effects, expires_at_ms =
      Result.map_error
        (refused R.Bad_request_400)
        (issue_request ~now_ms:(ms_of (t.R.now ())) body)
    in
    let is_admin = Authz_principal_state.is_admin state.S.principals user_id in
    if Effect.Set.mem Effect.Manage_operator_keeper allowed_effects && not is_admin
    then Error (refused R.Forbidden_403 operator_keeper_effect_refused)
    else Ok (user_id, runtime_id, grantee, allowed_effects, expires_at_ms)
  in
  match prepared with
  | Error answer -> answer
  | Ok (user_id, runtime_id, grantee, allowed_effects, expires_at_ms) ->
    (match
       Authz_runtime_grant.issue
         t.R.zone
         ~user_id
         ~runtime_id
         ~grantee
         ~allowed_effects
         ~expires_at_ms
         ~draw:t.R.draw
     with
     | Error error -> failed error
     | Ok grant_id -> R.json R.Ok_200 [ "grant_id", `String (Grant_id.to_string grant_id) ])
;;

let revoke (t : R.t) request ~runtime_id ~grant_id =
  let prepared =
    let* user_id, state = acting_non_player t request in
    let* runtime_id = parse_runtime_id runtime_id in
    let* grant_id = parse_grant_id grant_id in
    let* () = check_owns_runtime state ~user_id runtime_id in
    match Authz_runtime_grant_state.find state.S.runtime_grants grant_id with
    | Some grant when Runtime_id.equal grant.runtime_id runtime_id -> Ok (user_id, grant_id)
    | Some (_ : Runtime_grant.t) | None ->
      Error (refused R.Not_found_404 (no_such_grant grant_id))
  in
  match prepared with
  | Error answer -> answer
  | Ok (user_id, grant_id) ->
    (match Authz_runtime_grant.revoke t.R.zone ~user_id ~grant_id with
     | Ok () -> { R.status = R.No_content_204; headers = [ "cache-control", "no-store" ]; body = "" }
     | Error error -> failed error)
;;
