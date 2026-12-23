(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let kind = Authz_record.Kind.Slack_link

let write zone ~person event =
  Authz_write.write
    zone
    ~author:(Author.person person)
    ~kind
    (Authz_slack_link_event.to_body event)
;;

(* An id that an ended link had stays used. *)
let prepare_link zone ~person ~draw account =
  let team_id = Slack_account.team_id account in
  let slack_user_id = Slack_account.slack_user_id account in
  let* link_id =
    Authz_write.draw_id ~draw ~of_string:Slack_link_id.of_string ~taken:(fun link_id ->
      Authz_slack_link_state.mem (Authz_zone.snapshot zone).state.slack_links link_id)
  in
  Ok (link_id, Authz_slack_link_event.Linked { link_id; user_id = person; team_id; slack_user_id })
;;

let link zone ~person ~draw account =
  let* link_id, event = prepare_link zone ~person ~draw account in
  let* () = write zone ~person event in
  Ok link_id
;;

let record_if zone ~person ~guard link_id event =
  let* draft =
    Authz_write.draft ~author:(Author.person person) ~kind (Authz_slack_link_event.to_body event)
  in
  let* checked =
    Authz_zone.commit_if zone ~guard draft
    |> Result.map_error (fun error -> Authz_write.Commit_failed error)
  in
  Ok (Result.map (fun (_ : Authz_zone.committed) -> link_id) checked)
;;

let link_if zone ~person ~guard ~draw account =
  let* link_id, event = prepare_link zone ~person ~draw account in
  record_if zone ~person ~guard link_id event
;;

let register_owner zone ~person ~engine_name ~app_id ~guard ~draw account =
  let team_id = Slack_account.team_id account in
  let slack_user_id = Slack_account.slack_user_id account in
  (* A prior account link can be reused only by the same verified author.
     The writer compares the current account and the first registration
     under its lock, including if this snapshot was superseded. *)
  let links = (Authz_zone.snapshot zone).state.slack_links in
  let* link_id =
    match Authz_slack_link_state.link_of_account links ~team_id ~slack_user_id with
    | Some (id, _) -> Ok id
    | None ->
      Authz_write.draw_id ~draw ~of_string:Slack_link_id.of_string ~taken:(fun link_id ->
        Authz_slack_link_state.mem links link_id)
  in
  let event =
    Authz_slack_link_event.Registered { engine_name; app_id; link_id; user_id = person; team_id; slack_user_id }
  in
  record_if zone ~person ~guard link_id event
;;

let unlink zone ~person link_id = write zone ~person (Authz_slack_link_event.Unlinked { link_id })

type owner_refusal =
  | Not_linked
  | Link_revocation_pending of User_id.t
  | Principal_inactive of User_id.t
  | Principal_revocation_pending of User_id.t

let owner_refusal_to_string = function
  | Not_linked -> "no live link names the Slack account"
  | Link_revocation_pending user_id ->
    Printf.sprintf
      "an unlink of the link of the Slack account to the person %s was given up before it \
       reached the log"
      (User_id.to_string user_id)
  | Principal_inactive user_id ->
    Printf.sprintf "the person %s of the Slack account is disabled" (User_id.to_string user_id)
  | Principal_revocation_pending user_id ->
    Printf.sprintf
      "a revocation of the person %s of the Slack account was given up before it reached the log"
      (User_id.to_string user_id)
;;

let active_link (trusted : Authz_zone.trusted) ~team_id ~slack_user_id =
  let state = (trusted :> Authz_zone.snapshot).state in
  match Authz_slack_link_state.link_of_account state.slack_links ~team_id ~slack_user_id with
  | None -> Error Not_linked
  | Some (link_id, user_id) ->
    if Authz_state.is_held state (Subject.Slack_link link_id)
    then Error (Link_revocation_pending user_id)
    else (
      match Authz_state.standing state user_id with
      | Authz_state.Inactive -> Error (Principal_inactive user_id)
      | Authz_state.Held -> Error (Principal_revocation_pending user_id)
      | Authz_state.Acting -> Ok (link_id, user_id))
;;

let owner trusted ~team_id ~slack_user_id =
  Result.map snd (active_link trusted ~team_id ~slack_user_id)
;;
