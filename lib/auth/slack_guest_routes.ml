(* See the interface. *)

open Authz_types
module R = Login_routes
module Bs = Authz_browser_session
module S = Authz_state
module E = Authz_slack_guest_event
module Gs = Authz_slack_guest_state

open Result.Syntax

type path_refusal =
  | Not_the_granter
  | Patches_refused
  | Patch_not_saved

type refused_file =
  { patch : string
  ; reason : string
  }

type guest_asks =
  | Asks of Outside_text_laws.effect_kind list
  | Asks_unread

type mention_list =
  { channel_ids : string list
  ; member_ids : string list
  }

type path_state =
  | Path_open of
      { patch_id : string
      ; mention_list : mention_list option
      ; asks : guest_asks
      ; reviewed : bool
      }
  | Path_not_wired
  | Path_off of { patch_id : string }
  | Path_writer_filtered of { patch_id : string }
  | Path_not_vouched of { patch_id : string }
  | Path_unreadable of refused_file list

type guest =
  { keeper_name : string
  ; grant_id : Slack_guest_grant_id.t
  ; sender_team_id : string
  ; user_id : string
  }

type profile =
  { user_id : string
  ; team_id : string option
  ; display_name : string option
  ; real_name : string option
  ; handle : string option
  ; bot : bool
  }

type t =
  { login : Login_routes.t
  ; may_change : Authz_state.t -> Authz_browser_session.signed_in -> Engine_name.t -> bool
  ; installation : Engine_name.t -> Oidc_login_transaction.Slack_link.installation option
  ; codes : Slack_guest_codes.store
  ; open_path : author:User_id.t -> Engine_name.t -> (unit, path_refusal) result
  ; path_state : Engine_name.t -> path_state
  ; guest_name : guest -> string option
  ; channel_name : Engine_name.t -> channel_id:string -> string option
  ; profiles : Engine_name.t -> user_ids:string list -> profile list
  ; app_name : Engine_name.t -> string option
  }

let path = "/api/v1/auth/keepers/slack-guests"
let entry_prefix = path ^ "/"
let profiles_path = "/api/v1/auth/keepers/slack-profiles"
let code_path = "/api/v1/auth/keepers/slack-guest-codes"
let code_entry_prefix = code_path ^ "/"
let keeper_member = "keeper"
let team_member = "team_id"
let slack_user_member = "slack_user_id"
let grant_id_member = "grant_id"
let revocation_pending_member = "revocation_pending"
let let_in_at_member = "let_in_at_ms"
let display_name_member = "display_name"
let profiles_member = "profiles"
let code_member = "code"
let app_name_member = "app_name"
let expires_at_ms_member = "expires_at_ms"
let grants_member = "grants"
let invitations_member = "invitations"
let invitation_id_member = "invitation_id"
let issued_at_member = "issued_at_ms"
let state_member = "state"
let former_guests_member = "former_guests"
let former_guest_count_member = "former_guest_count"
let guest_path_member = "guest_path"
let error_member = "error"

(* ---- answers ---- *)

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
  let text = Authz_write.error_to_string error in
  match Authz_write.cause error with
  | Authz_write.State_refused refusal -> state_answer ~text refusal
  | Authz_write.Not_built -> R.Internal_error_500, text
  | Authz_write.Zone_unavailable -> R.Service_unavailable_503, text
;;

let failed error =
  let status, text = error_answer error in
  refused status text
;;

(* The named grant is gone by then, so a request that names it again finds
   nothing: the code sends the owner to the list for the ones that stay. *)
let older_grants_left error =
  let status, text = error_answer error in
  R.json status
    [ error_member, `String text; code_member, `String "slack_guest_older_grants_left" ]
;;

let path_refusal_to_string = function
  | Not_the_granter -> "the person may not let guests in to this Keeper"
  | Patches_refused ->
    "no patch wires the Keeper's guest path, and a patch that was refused may hold it"
  | Patch_not_saved ->
    "the patch that opens the Keeper to its guests was not saved; the server log says why"
;;

let issue_refused status ~code text =
  R.json status [ error_member, `String text; code_member, `String code ]
;;

(* Why can name a path of the server (issue #50018), so only its log says it. *)
let codes_not_kept engine_name error =
  Log.Auth.error
    "the Slack guest codes of the Keeper %s: %s"
    (Engine_name.to_string engine_name)
    (Slack_guest_codes.storage_error_to_string error)
;;

let path_refused engine_name refusal =
  match refusal with
  | Not_the_granter -> refused R.Forbidden_403 (not_allowed engine_name)
  | Patches_refused ->
    issue_refused R.Conflict_409 ~code:"guest_path_patches_refused"
      (path_refusal_to_string refusal)
  | Patch_not_saved ->
    issue_refused R.Internal_error_500 ~code:"guest_path_patch_not_saved"
      (path_refusal_to_string refusal)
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

type ownership =
  | Unregistered
  | Another
  | Suspended
  | Owner of Authz_slack_link_state.binding * Authz_slack_link_state.link

let ownership state user engine =
  match Authz_slack_link_state.registration state.S.slack_links engine with
  | None -> Unregistered
  | Some (_, link) when not (User_id.equal link.owner user) -> Another
  | Some _ ->
    (match S.slack_owner state engine with
     | None -> Suspended
     | Some (binding, link) -> Owner (binding, link))
;;

type connection = Connected | Disconnected | App_changed | Workspace_changed

let connection t engine binding (link : Authz_slack_link_state.link) =
  match t.installation engine with
  | None -> Disconnected
  | Some app when not (Slack_team_id.equal app.team_id link.team_id) -> Workspace_changed
  | Some app ->
    if Authz_slack_link_state.matches_installation (binding, link)
         ~app_id:app.app_id ~team_id:(Slack_team_id.to_string app.team_id)
    then Connected
    else App_changed
;;

let connection_name = function
  | Connected -> "active"
  | Disconnected -> "disconnected"
  | App_changed -> "app_changed"
  | Workspace_changed -> "workspace_changed"
;;

let optional name = function
  | Some text -> [ name, `String text ]
  | None -> []
;;

let listed t engine_name status
    { Authz_slack_guest.grant_id; team_id; slack_user_id; admitted; let_in } =
  let guest =
    { keeper_name = Engine_name.to_string engine_name; grant_id
    ; sender_team_id = Slack_team_id.to_string team_id
    ; user_id = Slack_user_id.to_string slack_user_id }
  in
  let name =
    match status with
    | Connected -> t.guest_name guest
    | Disconnected | App_changed | Workspace_changed -> None
  in
  `Assoc
    ([ grant_id_member, `String (Slack_guest_grant_id.to_string grant_id)
     ; team_member, `String guest.sender_team_id
     ; slack_user_member, `String guest.user_id ]
     @ optional display_name_member name
     @ [ revocation_pending_member, `Bool (not admitted); let_in_at_member, `Int let_in.at_ms ])
;;

let same_account (team_id, slack_user_id) (other_team, other_user) =
  Slack_team_id.equal team_id other_team && Slack_user_id.equal slack_user_id other_user
;;

(* People let in before the current registration: by a direct grant, or by a
   code of an earlier registration. Neither admits anyone now. An account is
   listed once, and not at all once it holds an invitation of [current]. *)
let former_guests state engine ~current =
  let invited, former =
    List.fold_left
      (fun (invited, former) (grant_id, { Gs.engine_name = (_ : Engine_name.t); subject }) ->
        match subject with
        | E.By_code { team_id; slack_user_id; owner_link }
          when Option.equal Authz_record.Hash.equal (Some owner_link) current ->
          (team_id, slack_user_id) :: invited, former
        | E.By_code { team_id; slack_user_id; owner_link = (_ : Authz_record.Hash.t) }
        | E.Person { team_id; slack_user_id } ->
          let account = team_id, slack_user_id in
          if List.exists (fun (_, seen) -> same_account account seen) former
          then invited, former
          else invited, (grant_id, account) :: former
        | E.Channel _ -> invited, former)
      ([], [])
      (S.slack_guests_of state engine)
  in
  List.rev former
  |> List.filter (fun (_, account) -> not (List.exists (same_account account) invited))
;;

let former_guest_fields (grant_id, (team_id, slack_user_id)) =
  `Assoc
    [ grant_id_member, `String (Slack_guest_grant_id.to_string grant_id)
    ; team_member, `String (Slack_team_id.to_string team_id)
    ; slack_user_member, `String (Slack_user_id.to_string slack_user_id)
    ]
;;

let mention_list_fields t engine { channel_ids; member_ids } =
  let channel channel_id =
    `Assoc (("id", `String channel_id) :: optional "name" (t.channel_name engine ~channel_id))
  in
  `Assoc
    [ "channels", `List (List.map channel channel_ids)
    ; "members", `List (List.map (fun id -> `String id) member_ids)
    ]
;;

let path_state_fields t engine state =
  let named name patch_id = [ state_member, `String name; "patch_id", `String patch_id ] in
  `Assoc
    (match state with
     | Path_open { patch_id; mention_list; asks; reviewed } ->
       let asks =
         match asks with
         | Asks kinds ->
           `List (List.map (fun kind -> `String (Outside_text_vocabulary.effect_name kind)) kinds)
         | Asks_unread -> `Null
       in
       named "open" patch_id
       @ [ ( "mention_list"
           , Option.fold ~none:`Null ~some:(mention_list_fields t engine) mention_list )
         ; "asks", asks
         ; "reviewed", `Bool reviewed
         ]
     | Path_not_wired -> [ state_member, `String "not_wired" ]
     | Path_off { patch_id } -> named "off" patch_id
     | Path_writer_filtered { patch_id } -> named "writer_filtered" patch_id
     | Path_not_vouched { patch_id } -> named "not_vouched" patch_id
     | Path_unreadable files ->
       [ state_member, `String "unreadable"
       ; ( "files"
         , `List
             (List.map
                (fun { patch; reason } ->
                  `Assoc [ "patch", `String patch; "reason", `String reason ])
                files) )
       ])
;;

(* The code itself exists on the issue response only. This same projection
   is enough for the owner to close the invitation from another device. *)
let invitation_fields ({ id; issued_at } : Slack_guest_codes.invitation) =
  let issued_ms = R.ms_of issued_at in
  let lifetime_ms = Float.to_int (Ptime.Span.to_float_s Slack_guest_codes.lifetime *. 1000.) in
  [ invitation_id_member, `String (Slack_guest_codes.Invitation_id.to_string id)
  ; issued_at_member, `Int issued_ms
  ; expires_at_ms_member, `Int (issued_ms + lifetime_ms) ]
;;

(* [null] when the codes cannot be read: the owner still sees and removes the
   guests, and no list says that there are no invitations. *)
let pending_invitations t engine_name ~owner_link ~author =
  match
    Slack_guest_codes.pending t.codes ~now:(t.login.R.now ()) ~owner_link ~author ~engine_name
  with
  | Ok pending -> `List (List.map (fun invitation -> `Assoc (invitation_fields invitation)) pending)
  | Error error ->
    codes_not_kept engine_name error;
    `Null
;;

(* The path as the owner reads it. A person's Keeper takes no mention from a
   list ({!Slack_sender_access}), and whom an operator's patch names is not
   that person's to read. *)
let owner_path t state engine =
  match Authz_keeper_state.engine_owner state.S.keepers (Engine_name.to_string engine) with
  | Some Authz_keeper_state.Operator -> t.path_state engine
  | Some (Authz_keeper_state.Person _) | None ->
    (match t.path_state engine with
     | Path_open path -> Path_open { path with mention_list = None }
     | ( Path_not_wired | Path_off _ | Path_writer_filtered _ | Path_not_vouched _
       | Path_unreadable _ ) as path -> path)
;;

let list t request ~query =
  match
    acting_on t request ~parse:(fun () ->
      Result.map (fun engine_name -> engine_name, ()) (keeper_of_query query))
  with
  | Error answer -> answer
  | Ok (session, state, engine, ()) ->
    let former current = former_guests state engine ~current in
    (* Only the count: no Slack ID goes to a manager who is not the owner. *)
    let counted guests = [ former_guest_count_member, `Int (List.length guests) ] in
    let inactive name more = `Assoc [ state_member, `String name ], [], `List [], more in
    let owner, grants, invitations, more =
      match ownership state session.Bs.user_id engine with
      | Unregistered -> inactive "unregistered" (counted (former None))
      | Another ->
        (* [acting_on] already checked management rights in this session.
           For an Operator Keeper the administrator can edit this patch.
           Keep all invitation, approval and Slack identity data private. *)
        let editor =
          match Authz_keeper_state.engine_owner state.S.keepers (Engine_name.to_string engine) with
          | Some Authz_keeper_state.Operator ->
            (match t.path_state engine with
             | Path_open { patch_id; _ } -> [ "editor_patch_id", `String patch_id ]
             | Path_not_wired | Path_off _ | Path_writer_filtered _
             | Path_not_vouched _ | Path_unreadable _ -> [])
          | Some (Authz_keeper_state.Person _) | None -> []
        in
        inactive "another" editor
      | Suspended -> inactive "suspended" (counted (former None))
      | Owner (binding, link) ->
        let id = binding.owner_link in
        let status = connection t engine binding link in
        let former = former (Some id) in
        ( `Assoc [ state_member, `String (connection_name status)
                 ; team_member, `String (Slack_team_id.to_string link.team_id)
                 ; slack_user_member, `String (Slack_user_id.to_string link.slack_user_id) ]
        , List.map (listed t engine status) (Authz_slack_guest.guests state ~engine_name:engine)
        , pending_invitations t engine ~owner_link:id ~author:session.Bs.user_id
        , counted former
          @ [ former_guests_member, `List (List.map former_guest_fields former)
            ; guest_path_member, path_state_fields t engine (owner_path t state engine) ] )
    in
    R.json R.Ok_200
      ([ "owner", owner; grants_member, `List grants; invitations_member, invitations ]
       @ more)
;;

(* Everyone [list] shows the owner by a Slack ID, with the workspace on
   record. The mention list names its members without one. *)
let shown_accounts t state engine ~owner_link (link : Authz_slack_link_state.link) =
  let account team_id slack_user_id =
    Some (Slack_team_id.to_string team_id), Slack_user_id.to_string slack_user_id
  in
  let mentioned =
    match owner_path t state engine with
    | Path_open { mention_list = Some { member_ids; channel_ids = _ }; _ } ->
      List.map (fun user_id -> None, user_id) member_ids
    | Path_open { mention_list = None; _ }
    | Path_not_wired | Path_off _ | Path_writer_filtered _ | Path_not_vouched _
    | Path_unreadable _ -> []
  in
  (account link.team_id link.slack_user_id
   :: List.map
        (fun (guest : Authz_slack_guest.guest) -> account guest.team_id guest.slack_user_id)
        (Authz_slack_guest.guests state ~engine_name:engine))
  @ List.map
      (fun (_, (team_id, slack_user_id)) -> account team_id slack_user_id)
      (former_guests state engine ~current:(Some owner_link))
  @ mentioned
;;

(* A name of an account in another workspace is another person's name. *)
let describes accounts (profile : profile) =
  List.for_all
    (fun (team_id, user_id) ->
      (not (String.equal user_id profile.user_id))
      || Option.is_none team_id
      || Option.equal String.equal team_id profile.team_id)
    accounts
;;

let profile_fields (profile : profile) =
  `Assoc
    ((slack_user_member, `String profile.user_id)
     :: optional team_member profile.team_id
     @ optional display_name_member profile.display_name
     @ optional "real_name" profile.real_name
     @ optional "handle" profile.handle
     @ [ "bot", `Bool profile.bot ])
;;

let profiles t request ~query =
  match
    acting_on t request ~parse:(fun () ->
      Result.map (fun engine_name -> engine_name, ()) (keeper_of_query query))
  with
  | Error answer -> answer
  | Ok (session, state, engine, ()) ->
    (match ownership state session.Bs.user_id engine with
     | Unregistered | Suspended | Another -> refused R.Forbidden_403 (not_allowed engine)
     | Owner (binding, link) ->
       let found =
         match connection t engine binding link with
         | Disconnected | App_changed | Workspace_changed -> []
         | Connected ->
           let accounts = shown_accounts t state engine ~owner_link:binding.owner_link link in
           let user_ids = List.sort_uniq String.compare (List.map snd accounts) in
           let found = List.filter (describes accounts) (t.profiles engine ~user_ids) in
           (* The names are of the app that answered, which must still be the registered one. *)
           (match connection t engine binding link with
            | Connected -> found
            | Disconnected | App_changed | Workspace_changed -> [])
       in
       R.json R.Ok_200 [ profiles_member, `List (List.map profile_fields found) ])
;;

let as_owner t request ~parse =
  let* session, state, engine, named = acting_on t request ~parse in
  match ownership state session.Bs.user_id engine with
  | Owner (binding, _) -> Ok (session.Bs.user_id, binding.owner_link, engine, named)
  | Unregistered | Suspended | Another -> Error (refused R.Forbidden_403 (not_allowed engine))
;;

(* ---- a guest code ---- *)

(* The author comes from the session alone, and the Keeper from the body once
   the session may change it: no request takes a code in another person's
   name, or for a Keeper its person may not change. *)
let code t request ~body =
  let changed () =
    issue_refused R.Service_unavailable_503 ~code:"slack_owner_installation_changed"
      "이 Keeper의 Slack 앱 연결과 주인 인증을 확인한 뒤 코드를 다시 발급해 주세요."
  in
  let authorize () =
    let* session, state, engine, () = acting_on t request ~parse:(fun () -> code_request body) in
    match ownership state session.Bs.user_id engine with
    | Owner (binding, link) ->
      (match connection t engine binding link with
       | Connected -> Ok (session.Bs.user_id, binding.owner_link, engine)
       | Disconnected | App_changed | Workspace_changed -> Error (changed ()))
    | Unregistered | Suspended | Another -> Error (refused R.Forbidden_403 (not_allowed engine))
  in
  let issue () =
    let* author, owner_link, engine_name = authorize () in
    let* () =
      t.open_path ~author engine_name |> Result.map_error (path_refused engine_name)
    in
    (* Opening the path may wait for storage. An intervening re-registration
       must neither revive this request nor issue it under the new owner. *)
    let* user, live, keeper = authorize () in
    if not (User_id.equal author user && Engine_name.equal keeper engine_name
            && Authz_record.Hash.equal owner_link live)
    then Error (changed ())
    else
      let* issued =
        Slack_guest_codes.issue t.codes ~now:(t.login.R.now ()) ~owner_link ~author ~engine_name
        |> Result.map_error (function
          | Slack_guest_codes.Reference_refused (_ : Authz_id.error) ->
            issue_refused R.Internal_error_500 ~code:"guest_invitation_reference_failed"
              "could not allocate a Slack invitation reference"
          | Slack_guest_codes.Storage error ->
            codes_not_kept engine_name error;
            issue_refused R.Internal_error_500 ~code:"guest_invitation_not_saved"
              "the invitation was not saved; the server log says why")
      in
      Ok (issued, t.app_name engine_name)
  in
  match issue () with
  | Error answer -> answer
  | Ok (issued, app_name) ->
    R.json R.Ok_200
      ((code_member, `String issued.code)
       :: (app_name_member, Option.fold ~none:`Null ~some:(fun name -> `String name) app_name)
       :: invitation_fields issued.invitation)
;;

let withdraw t request ~invitation_id ~query =
  let parse () =
    let* engine_name = keeper_of_query query in
    let* id = Slack_guest_codes.Invitation_id.of_string invitation_id
      |> Result.map_error (fun _ -> "invalid Slack invitation reference") in
    Ok (engine_name, id)
  in
  match as_owner t request ~parse with
  | Error answer -> answer
  | Ok (author, owner_link, engine_name, id) ->
    (match
       Slack_guest_codes.withdraw t.codes ~now:(t.login.R.now ()) ~author ~owner_link ~engine_name id
     with
     | Ok true -> R.no_content
     | Ok false -> refused R.Not_found_404 "the Slack invitation is no longer available"
     | Error error ->
       codes_not_kept engine_name error;
       refused R.Internal_error_500 "the withdrawal was not saved; the server log says why")
;;

(* ---- the revocation ---- *)

(* The other live grants of the account a grant names. Left behind, one would
   list the person to the owner as someone to invite again, right after they
   were removed. *)
let other_grants_of_account state engine_name grant_id account =
  List.filter_map
    (fun (other, { Gs.engine_name = (_ : Engine_name.t); subject }) ->
      match subject with
      | E.By_code { team_id; slack_user_id; owner_link = (_ : Authz_record.Hash.t) }
      | E.Person { team_id; slack_user_id }
        when same_account account (team_id, slack_user_id)
             && not (Slack_guest_grant_id.equal other grant_id) -> Some other
      | E.By_code _ | E.Person _ | E.Channel _ -> None)
    (S.slack_guests_of state engine_name)
;;

(* The registered owner may be away, so this asks who may change the Keeper and
   not whose registration it is. No answer says who the guest was.

   A grant of another Keeper is answered as one that is not there, so a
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
  | Ok (session, state, engine_name, grant_id) ->
    (match Gs.find state.S.slack_guests grant_id with
     (* A grant of an earlier registration admits nobody, and it may still be
        taken off the owner's list. *)
     | Some { Gs.engine_name = granted_to; subject =
                ( E.By_code { team_id; slack_user_id; owner_link = (_ : Authz_record.Hash.t) }
                | E.Person { team_id; slack_user_id } ) }
       when Engine_name.equal granted_to engine_name ->
       let revoke = Authz_slack_guest.revoke t.login.R.zone ~author:session.Bs.user_id in
       (* The named grant first: it may be the one that admits the person. *)
       (match revoke grant_id with
        | Error error -> failed error
        | Ok () ->
          (match
             List.fold_left
               (fun done_ id -> Result.bind done_ (fun () -> revoke id))
               (Ok ())
               (other_grants_of_account state engine_name grant_id (team_id, slack_user_id))
           with
           | Ok () -> R.no_content
           | Error error -> older_grants_left error))
     | Some { Gs.subject = E.By_code _ | E.Person _ | E.Channel _; _ } | None -> refused R.Not_found_404 (no_such_grant engine_name grant_id))
;;
