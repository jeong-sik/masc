(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let write zone ~author event =
  Authz_write.write
    zone
    ~author:(Author.person author)
    ~kind:Authz_record.Kind.Slack_guest
    (Authz_slack_guest_event.to_body event)
;;

(* An id that a revoked grant had stays used. *)
let grant zone ~author ~engine_name ~subject ~draw =
  let* grant_id =
    Authz_write.draw_id ~draw ~of_string:Slack_guest_grant_id.of_string ~taken:(fun grant_id ->
      Authz_slack_guest_state.mem (Authz_zone.snapshot zone).state.slack_guests grant_id)
  in
  let* () = write zone ~author (Authz_slack_guest_event.Granted { grant_id; engine_name; subject }) in
  Ok grant_id
;;

let revoke zone ~author grant_id =
  write zone ~author (Authz_slack_guest_event.Revoked { grant_id })
;;

type refusal =
  | Not_a_guest
  | Person_grant_revocation_pending of Slack_guest_grant_id.t
  | Owner_inactive of User_id.t
  | Owner_revocation_pending of User_id.t

let refusal_to_string = function
  | Not_a_guest -> "no current invitation for this Slack person and Keeper"
  | Person_grant_revocation_pending grant_id ->
    Printf.sprintf
      "a revocation of the Slack guest grant %s that names the person was given up before it reached the log"
      (Slack_guest_grant_id.to_string grant_id)
  | Owner_inactive user_id ->
    Printf.sprintf "the owner %s of the Keeper is disabled or deleted" (User_id.to_string user_id)
  | Owner_revocation_pending user_id ->
    Printf.sprintf
      "a revocation of the owner %s of the Keeper was given up before it reached the log"
      (User_id.to_string user_id)
;;

(* The owner of a Person Keeper answers for its guests. An Operator Keeper
   has no owner to ask, and a Keeper the state does not know has no grant. *)
let owner_refusal (state : Authz_state.t) engine_name =
  match
    Authz_keeper_state.engine_owner state.Authz_state.keepers (Engine_name.to_string engine_name)
  with
  | None | Some Authz_keeper_state.Operator -> None
  | Some (Authz_keeper_state.Person (owner, (_ : Keeper_id.t))) ->
    (match Authz_state.standing state owner with
     | Authz_state.Inactive -> Some (Owner_inactive owner)
     | Authz_state.Held -> Some (Owner_revocation_pending owner)
     | Authz_state.Acting -> None)
;;

type guest =
  { grant_id : Slack_guest_grant_id.t
  ; team_id : Slack_team_id.t
  ; slack_user_id : Slack_user_id.t
  ; let_in : Authz_slack_guest_state.let_in
  ; admitted : bool
  }

let invitation state owner id owner_link =
  let open Connector_laws in
  match owner with
  | Some (binding, _) when Authz_record.Hash.equal binding.Authz_slack_link_state.owner_link owner_link ->
    if Authz_state.is_held state (Subject.Slack_guest_grant id) then Held else Current
  | Some _ | None -> Another_owner_link
;;

(* Only this asks the law, so a guest who is shown as admitted is one whom
   {!admits} lets in. *)
let guests (state : Authz_state.t) ~engine_name =
  let owner = Authz_state.slack_owner state engine_name in
  let guest (grant_id, (grant : Authz_slack_guest_state.grant), let_in) =
    match grant.subject with
    | Authz_slack_guest_event.Person _ | Authz_slack_guest_event.Channel _ -> None
    | Authz_slack_guest_event.By_code { owner_link; team_id; slack_user_id } ->
      (match invitation state owner grant_id owner_link with
       | Connector_laws.No_code | Connector_laws.Another_owner_link -> None
       | (Connector_laws.Held | Connector_laws.Current) as invitation ->
         let admitted = Connector_laws.guest_permitted (Option.is_some owner) invitation in
         Some { grant_id; team_id; slack_user_id; let_in; admitted })
  in
  List.filter_map
    guest
    (Authz_slack_guest_state.let_in_to_keeper state.Authz_state.slack_guests engine_name)
;;

let admits (trusted : Authz_zone.trusted) ~engine_name ~team_id ~slack_user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match owner_refusal state engine_name with
  | Some refusal -> Error refusal
  | None ->
    let sent (guest : guest) =
      Slack_team_id.equal team_id guest.team_id
      && Slack_user_id.equal slack_user_id guest.slack_user_id
    in
    (match List.find_opt sent (guests state ~engine_name) with
     | None -> Error Not_a_guest
     | Some { admitted = true; grant_id; _ } -> Ok grant_id
     | Some { admitted = false; grant_id; _ } -> Error (Person_grant_revocation_pending grant_id))
;;

(* Patchbay saves the path on behalf of the one active owner. The same
   snapshot also accounts for a held revocation of the owner or link. *)
let granters (trusted : Authz_zone.trusted) ~engine_name =
  match Authz_state.slack_owner (trusted :> Authz_zone.snapshot).state engine_name with
  | Some (_, account) -> [ account.owner ]
  | None -> []
;;

let current_keepers (trusted : Authz_zone.trusted) ~principal ~installation =
  let state = (trusted :> Authz_zone.snapshot).state in
  match principal with
  | Principal.Service _ -> []
  | Principal.Human caller ->
    let current keeper =
      match Authz_state.slack_owner state keeper with
      | Some ((_, account) as registration) when User_id.equal caller account.owner ->
        List.exists (fun (guest : guest) -> guest.admitted) (guests state ~engine_name:keeper)
        && Option.exists (fun (app_id, team_id) ->
             Authz_slack_link_state.matches_installation registration ~app_id ~team_id)
             (installation keeper)
      | Some _ | None -> false
    in
    List.filter current (Authz_state.keepers_with_slack_guests state)
;;
