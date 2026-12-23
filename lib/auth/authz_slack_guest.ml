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

let invitation state owner id owner_link =
  let open Connector_laws in
  match owner with
  | Some (binding, _) when Authz_record.Hash.equal binding.Authz_slack_link_state.owner_link owner_link ->
    if Authz_state.is_held state (Subject.Slack_guest_grant id) then Held else Current
  | Some _ | None -> Another_owner_link
;;

let admits (trusted : Authz_zone.trusted) ~engine_name ~team_id ~slack_user_id =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match owner_refusal state engine_name with
  | Some refusal -> Error refusal
  | None ->
    let owner = Authz_state.slack_owner state engine_name in
    let classify id (grant : Authz_slack_guest_state.grant) =
      let open Connector_laws in
      match grant.subject with
      | By_code code when Slack_team_id.equal team_id code.team_id
                          && Slack_user_id.equal slack_user_id code.slack_user_id ->
        invitation state owner id code.owner_link
      | By_code _ | Person _ | Channel _ -> No_code
    in
    let rec decide = function
      | [] -> Error Not_a_guest
      | (id, grant) :: rest ->
        let invitation = classify id grant in
        if Connector_laws.guest_permitted (Option.is_some owner) invitation then Ok id
        else
          match invitation with
          | Held -> Error (Person_grant_revocation_pending id)
          | No_code | Another_owner_link | Current -> decide rest
    in
    decide (Authz_state.slack_guests_of state engine_name)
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
      | Some ((_, account) as registration) as owner when User_id.equal caller account.owner ->
        let active (id, grant) =
          match grant.Authz_slack_guest_state.subject with
          | By_code code -> Connector_laws.guest_permitted true (invitation state owner id code.owner_link)
          | Person _ | Channel _ -> false
        in
        List.exists active (Authz_state.slack_guests_of state keeper)
        && Option.exists (fun (app_id, team_id) ->
             Authz_slack_link_state.matches_installation registration ~app_id ~team_id)
             (installation keeper)
      | Some _ | None -> false
    in
    List.filter current (Authz_state.keepers_with_slack_guests state)
;;
