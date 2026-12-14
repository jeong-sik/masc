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

let commit zone ~person event =
  let* body =
    Result.map_error (fun error -> Body_not_built error) (Authz_slack_link_event.to_body event)
  in
  let draft =
    { Authz_zone.author = Author.Authenticated (Principal.Human person)
    ; kind = Authz_record.Kind.Slack_link
    ; body
    }
  in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

(* An id that the snapshot already names, live or unlinked, is drawn again. On
   the last attempt it goes to the zone all the same, which refuses it as
   used. *)
let link zone ~person ~draw ~team_id ~slack_user_id =
  let rec go left =
    let* link_id =
      Result.map_error (fun error -> Id_not_drawn error) (Slack_link_id.of_string (draw ()))
    in
    let slack_links = (Authz_zone.snapshot zone).state.slack_links in
    if Authz_slack_link_state.mem slack_links link_id && left > 1
    then go (left - 1)
    else
      Result.map
        (fun (_ : Authz_zone.committed) -> link_id)
        (commit
           zone
           ~person
           (Authz_slack_link_event.Linked { link_id; user_id = person; team_id; slack_user_id }))
  in
  go attempts
;;

let unlink zone ~person link_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit zone ~person (Authz_slack_link_event.Unlinked { link_id }))
;;
