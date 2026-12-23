(* See the interface. *)

open Authz_types
open Authz_records

let ( let* ) = Result.bind

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

let error_to_string = function
  | Id_not_drawn error -> "a drawn id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error -> "the Slack link body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let draft ~person event =
  let* body =
    Result.map_error (fun error -> Body_not_built error) (Authz_slack_link_event.to_body event)
  in
  Ok
    { Authz_zone.author = Author.Authenticated (Principal.Human person)
    ; kind = Authz_record.Kind.Slack_link
    ; body
    }
;;

let commit zone ~person event =
  let* draft = draft ~person event in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

(* An id that the snapshot already names, live or unlinked, is drawn again. On
   the last attempt it goes to the zone all the same, which refuses it as
   used. *)
let prepare_link zone ~person ~draw account =
  let team_id = Slack_account.team_id account in
  let slack_user_id = Slack_account.slack_user_id account in
  let rec go left =
    let* link_id =
      Result.map_error (fun error -> Id_not_drawn error) (Slack_link_id.of_string (draw ()))
    in
    let slack_links = (Authz_zone.snapshot zone).state.slack_links in
    if Authz_slack_link_state.mem slack_links link_id && left > 1
    then go (left - 1)
    else
      Ok (link_id, Authz_slack_link_event.Linked { link_id; user_id = person; team_id; slack_user_id })
  in
  go attempts
;;

let link zone ~person ~draw account =
  let* link_id, event = prepare_link zone ~person ~draw account in
  let* (_ : Authz_zone.committed) = commit zone ~person event in
  Ok link_id
;;

let record_if zone ~person ~guard link_id event =
  let* draft = draft ~person event in
  let* checked =
    Authz_zone.commit_if zone ~guard draft
    |> Result.map_error (fun error -> Commit_failed error)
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
    | None -> Result.map_error (fun e -> Id_not_drawn e) (Slack_link_id.of_string (draw ()))
  in
  let event =
    Authz_slack_link_event.Registered { engine_name; app_id; link_id; user_id = person; team_id; slack_user_id }
  in
  record_if zone ~person ~guard link_id event
;;

let unlink zone ~person link_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit zone ~person (Authz_slack_link_event.Unlinked { link_id }))
;;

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
    (match Authz_state.revocation state (Subject.Slack_link link_id) with
     | Revocation_state.Pending -> Error (Link_revocation_pending user_id)
     | Revocation_state.Not_pending ->
       if not (Authz_principal_state.is_active state.principals user_id)
       then Error (Principal_inactive user_id)
       else (
         match Authz_state.revocation state (Subject.Principal (Principal.Human user_id)) with
         | Revocation_state.Pending -> Error (Principal_revocation_pending user_id)
         | Revocation_state.Not_pending -> Ok (link_id, user_id)))
;;

let owner trusted ~team_id ~slack_user_id =
  Result.map snd (active_link trusted ~team_id ~slack_user_id)
;;
