(* See the interface. *)

open Authz_types
module R = Login_routes
module Bs = Authz_browser_session
module S = Authz_state
module E = Authz_slack_guest_event
module Gs = Authz_slack_guest_state

let ( let* ) = Result.bind

type reach =
  | Reached of
      { team_id : Slack_team_id.t
      ; channels : (Slack_channel_id.t * string) list
      }
  | Not_reached
  | Unreadable

type path_refusal =
  | Not_the_granter
  | Patches_refused
  | Patch_not_saved

type guest =
  { keeper_name : string
  ; grant_id : Slack_guest_grant_id.t
  ; sender_team_id : string
  ; user_id : string
  }

type t =
  { login : Login_routes.t
  ; may_change : Authz_state.t -> Authz_browser_session.signed_in -> Engine_name.t -> bool
  ; codes : Slack_guest_codes.store
  ; reach : Engine_name.t -> reach
  ; open_path : author:User_id.t -> Engine_name.t -> (unit, path_refusal) result
  ; guest_name : guest -> string option
  ; learn_guest_name : guest -> unit
  }

let path = "/api/v1/auth/keepers/slack-guests"
let entry_prefix = path ^ "/"
let code_path = "/api/v1/auth/keepers/slack-guest-codes"
let keeper_member = "keeper"
let kind_member = "kind"
let team_member = "team_id"
let slack_user_member = "slack_user_id"
let display_name_member = "display_name"
let channel_member = "channel_id"
let grant_id_member = "grant_id"
let revocation_pending_member = "revocation_pending"
let code_member = "code"
let expires_at_ms_member = "expires_at_ms"
let person_kind = "person"
let channel_kind = "channel"
let grants_member = "grants"
let reach_member = "reach"
let state_member = "state"
let channels_member = "channels"
let name_member = "name"
let error_member = "error"
let patches_refused_code = "guest_path_patches_refused"

(* ---- answers ---- *)

let no_store = "cache-control", "no-store"
let refused status text = R.json status [ error_member, `String text ]

let not_allowed engine_name =
  "this person may not change the Keeper " ^ Engine_name.to_string engine_name
;;

let no_such_grant engine_name grant_id =
  Printf.sprintf
    "the Keeper %s has no Slack guest grant %s"
    (Engine_name.to_string engine_name)
    (Slack_guest_grant_id.to_string grant_id)
;;

let guest_answer ~text = function
  | Gs.Unknown_keeper (_ : Engine_name.t) | Gs.Not_granted (_ : Slack_guest_grant_id.t) ->
    R.Not_found_404, text
  | Gs.Not_keeper_owner _ | Gs.Not_admin _ | Gs.User_not_active (_ : User_id.t) ->
    R.Forbidden_403, text
  | Gs.Already_granted (_ : Slack_guest_grant_id.t) -> R.Conflict_409, text
  | Gs.Grant_id_used (_ : Slack_guest_grant_id.t)
  | Gs.Not_a_human (_ : Principal.t)
  | Gs.Not_a_guest_author (_ : Authz_records.Author.t) -> R.Internal_error_500, text
;;

let state_answer ~text = function
  | S.Slack_guest refusal -> guest_answer ~text refusal
  | S.Author_inactive (_ : User_id.t) | S.Revocation_pending (_ : Authz_records.Subject.t) ->
    R.Forbidden_403, text
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) ->
    R.Service_unavailable_503, text
  | S.Slack_guest_unreadable _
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
  | S.Runtime_grant_unreadable _
  | S.Runtime_grant _
  | S.Permission_revocation_unreadable _
  | S.Permission_revocation _
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Purge _
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _
  | S.Slack_link_unreadable _
  | S.Slack_link _ -> R.Internal_error_500, text
;;

let error_answer error =
  let text = Authz_slack_guest.error_to_string error in
  match error with
  | Authz_slack_guest.Commit_failed (Authz_zone.Refused refusal) -> state_answer ~text refusal
  | Authz_slack_guest.Id_not_drawn (_ : Authz_id.error)
  | Authz_slack_guest.Body_not_built (_ : Authz_body.error)
  | Authz_slack_guest.Commit_failed (Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _)
    -> R.Internal_error_500, text
  | Authz_slack_guest.Commit_failed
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

let path_refusal_to_string = function
  | Not_the_granter -> "the person may not let guests in to this Keeper"
  | Patches_refused ->
    "no patch wires the Keeper's guest path, and a patch that was refused may hold it"
  | Patch_not_saved ->
    "the patch that opens the Keeper to its guests was not saved; the server log says why"
;;

let path_refused engine_name refusal =
  match refusal with
  | Not_the_granter -> refused R.Forbidden_403 (not_allowed engine_name)
  (* A grant that is already there is a 409 too, so the card tells the two
     apart by the code. *)
  | Patches_refused ->
    R.json
      R.Conflict_409
      [ error_member, `String (path_refusal_to_string refusal)
      ; code_member, `String patches_refused_code
      ]
  | Patch_not_saved -> refused R.Internal_error_500 (path_refusal_to_string refusal)
;;

(* ---- reading a request ---- *)

let engine_name_of text =
  Result.map_error
    (fun error -> "the Keeper is refused: " ^ Authz_id.error_to_string error)
    (Engine_name.of_string text)
;;

let keeper_of_query = function
  | [ (name, keeper) ] when String.equal name keeper_member -> engine_name_of keeper
  | _ -> Error "the query is not ?keeper=<engine name>"
;;

let grant_shape =
  {|the body is not {"keeper": "...", "kind": "person", "team_id": "...", "slack_user_id": "..."} or {"keeper": "...", "kind": "channel", "team_id": "...", "channel_id": "..."} with these members in this order|}
;;

(* The kind and the name of the last member agree: a person is named by a
   Slack user id, and a channel by a channel id. *)
let subject_of ~kind ~team_id (last, text) =
  if String.equal kind person_kind && String.equal last slack_user_member
  then
    Result.map
      (fun slack_user_id -> E.Person { team_id; slack_user_id })
      (Result.map_error
         (fun error -> "the Slack user id is refused: " ^ Authz_id.error_to_string error)
         (Slack_user_id.of_string text))
  else if String.equal kind channel_kind && String.equal last channel_member
  then
    Result.map
      (fun channel_id -> E.Channel { team_id; channel_id })
      (Result.map_error
         (fun error -> "the Slack channel id is refused: " ^ Authz_id.error_to_string error)
         (Slack_channel_id.of_string text))
  else Error grant_shape
;;

let grant_request body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | `Assoc
      [ (keeper_name, `String keeper)
      ; (kind_name, `String kind)
      ; (team_name, `String team)
      ; (last, `String subject)
      ]
    when String.equal keeper_name keeper_member
         && String.equal kind_name kind_member
         && String.equal team_name team_member ->
    let* engine_name = engine_name_of keeper in
    let* team_id =
      Result.map_error
        (fun error -> "the Slack team id is refused: " ^ Authz_id.error_to_string error)
        (Slack_team_id.of_string team)
    in
    let* subject = subject_of ~kind ~team_id (last, subject) in
    Ok (engine_name, subject)
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error grant_shape
;;

let code_shape = {|the body is not {"keeper": "..."}|}

let code_request body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | `Assoc [ (keeper_name, `String keeper) ] when String.equal keeper_name keeper_member ->
    Result.map (fun engine_name -> engine_name, ()) (engine_name_of keeper)
  | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error code_shape
;;

let grant_id_of text =
  Result.map_error
    (fun error -> "the grant id is refused: " ^ Authz_id.error_to_string error)
    (Slack_guest_grant_id.of_string text)
;;

(* The session first, then what the request names, then whether its person
   may change that Keeper, all in the one trusted snapshot that judged the
   session. *)
let acting_on t request ~parse =
  let* signed_in, state = R.acting_reading t.login request in
  let* engine_name, named = Result.map_error (refused R.Bad_request_400) (parse ()) in
  if t.may_change state signed_in engine_name
  then Ok (signed_in, state, engine_name, named)
  else Error (refused R.Forbidden_403 (not_allowed engine_name))
;;

(* ---- the list ---- *)

let person engine_name grant_id team_id slack_user_id =
  { keeper_name = Engine_name.to_string engine_name; grant_id
  ; sender_team_id = Slack_team_id.to_string team_id
  ; user_id = Slack_user_id.to_string slack_user_id }
;;

(* A grant whose revocation was given up is still live, and its Keeper
   still shows it: the owner sees that it is held and revokes it again,
   which closes the block (design 8.3). *)
let listed t state (grant_id, { Gs.engine_name; subject }) =
  let id = grant_id_member, `String (Slack_guest_grant_id.to_string grant_id) in
  let pending =
    ( revocation_pending_member
    , `Bool
        (match S.revocation state (Authz_records.Subject.Slack_guest_grant grant_id) with
         | Authz_records.Revocation_state.Pending -> true
         | Authz_records.Revocation_state.Not_pending -> false) )
  in
  match subject with
  | E.Person { team_id; slack_user_id } ->
    let display_name =
      match t.guest_name (person engine_name grant_id team_id slack_user_id) with
      | Some name -> [ display_name_member, `String name ]
      | None -> []
    in
    `Assoc
      ([ id
       ; kind_member, `String person_kind
       ; team_member, `String (Slack_team_id.to_string team_id)
       ; slack_user_member, `String (Slack_user_id.to_string slack_user_id)
       ]
       @ display_name
       @ [ pending ])
  | E.Channel { team_id; channel_id } ->
    `Assoc
      [ id
      ; kind_member, `String channel_kind
      ; team_member, `String (Slack_team_id.to_string team_id)
      ; channel_member, `String (Slack_channel_id.to_string channel_id)
      ; pending
      ]
;;

let reach_json = function
  | Reached { team_id; channels } ->
    `Assoc
      [ state_member, `String "reached"
      ; team_member, `String (Slack_team_id.to_string team_id)
      ; ( channels_member
        , `List
            (List.map
               (fun (channel_id, name) ->
                  `Assoc
                    [ channel_member, `String (Slack_channel_id.to_string channel_id)
                    ; name_member, `String name
                    ])
               channels) )
      ]
  | Not_reached -> `Assoc [ state_member, `String "not_reached" ]
  | Unreadable -> `Assoc [ state_member, `String "unreadable" ]
;;

let list t request ~query =
  match
    acting_on t request ~parse:(fun () ->
      Result.map (fun engine_name -> engine_name, ()) (keeper_of_query query))
  with
  | Error answer -> answer
  | Ok ((_ : Bs.signed_in), state, engine_name, ()) ->
    R.json
      R.Ok_200
      [ grants_member, `List (List.map (listed t state) (S.slack_guests_of state engine_name))
      ; reach_member, reach_json (t.reach engine_name)
      ]
;;

(* ---- the grant ---- *)

(* The path comes first: a grant is a record of a hash chain and cannot be
   taken back, and a guest with no path is answered by nobody. *)
let with_path t ~author engine_name let_in =
  match t.open_path ~author engine_name with
  | Error refusal -> path_refused engine_name refusal
  | Ok () -> let_in ()
;;

(* The grant stands whatever Slack answers. A person whose name is not learned
   here is listed by their id until their first message brings the name. *)
let learn_name t engine_name grant_id = function
  | E.Person { team_id; slack_user_id } ->
    (try t.learn_guest_name (person engine_name grant_id team_id slack_user_id) with
     | (Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn -> raise exn
     | _ -> Log.Auth.warn "Slack guest name unavailable after grant")
  | E.Channel { team_id = _; channel_id = _ } -> ()
;;

let grant t request ~body =
  match acting_on t request ~parse:(fun () -> grant_request body) with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = _; expires_at_ms = _ }, (_ : S.t), engine_name, subject) ->
    with_path t ~author:user_id engine_name (fun () ->
      match
        Authz_slack_guest.grant
          t.login.R.zone
          ~author:user_id
          ~engine_name
          ~subject
          ~draw:t.login.R.draw
      with
      | Ok grant_id ->
        learn_name t engine_name grant_id subject;
        R.json R.Ok_200 [ grant_id_member, `String (Slack_guest_grant_id.to_string grant_id) ]
      | Error error -> failed error)
;;

(* ---- a guest code ---- *)

(* The author comes from the session alone, and the Keeper from the body once
   the session may change it: no request takes a code in another person's
   name, or for a Keeper its person may not change. *)
let code t request ~body =
  match acting_on t request ~parse:(fun () -> code_request body) with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = _; expires_at_ms = _ }, (_ : S.t), engine_name, ()) ->
    with_path t ~author:user_id engine_name (fun () ->
      let now = t.login.R.now () in
      let guest_code = Slack_guest_codes.issue t.codes ~now ~author:user_id ~engine_name in
      let expires_at_ms =
        R.ms_of now + Float.to_int (Ptime.Span.to_float_s Slack_guest_codes.lifetime *. 1000.)
      in
      R.json
        R.Ok_200
        [ code_member, `String guest_code; expires_at_ms_member, `Int expires_at_ms ])
;;

(* ---- the revocation ---- *)

(* A grant of another Keeper is answered as one that is not there, so a
   person who may change one Keeper learns nothing of the grants of
   another. *)
let revoke t request ~grant_id ~query =
  match
    acting_on t request ~parse:(fun () ->
      let* engine_name = keeper_of_query query in
      let* grant_id = grant_id_of grant_id in
      Ok (engine_name, grant_id))
  with
  | Error answer -> answer
  | Ok ({ Bs.user_id; session_id = _; expires_at_ms = _ }, state, engine_name, grant_id) ->
    (match Gs.find state.S.slack_guests grant_id with
     | Some { Gs.engine_name = granted_to; subject = _ } when Engine_name.equal granted_to engine_name ->
       (match Authz_slack_guest.revoke t.login.R.zone ~author:user_id grant_id with
        | Ok () -> { R.status = R.No_content_204; headers = [ no_store ]; body = "" }
        | Error error -> failed error)
     | Some (_ : Gs.grant) | None -> refused R.Not_found_404 (no_such_grant engine_name grant_id))
;;
