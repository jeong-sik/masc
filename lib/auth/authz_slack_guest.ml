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
  | Body_not_built error ->
    "the Slack guest body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let commit zone ~author event =
  let* body =
    Result.map_error (fun error -> Body_not_built error) (Authz_slack_guest_event.to_body event)
  in
  let draft =
    { Authz_zone.author = Author.Authenticated (Principal.Human author)
    ; kind = Authz_record.Kind.Slack_guest
    ; body
    }
  in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

(* An id that the snapshot already names, live or revoked, is drawn again. On
   the last attempt it goes to the zone all the same, which refuses it as
   used. *)
let grant zone ~author ~engine_name ~subject ~draw =
  let rec go left =
    let* grant_id =
      Result.map_error (fun error -> Id_not_drawn error) (Slack_guest_grant_id.of_string (draw ()))
    in
    let slack_guests = (Authz_zone.snapshot zone).state.slack_guests in
    if Authz_slack_guest_state.mem slack_guests grant_id && left > 1
    then go (left - 1)
    else
      Result.map
        (fun (_ : Authz_zone.committed) -> grant_id)
        (commit zone ~author (Authz_slack_guest_event.Granted { grant_id; engine_name; subject }))
  in
  go attempts
;;

let revoke zone ~author grant_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit zone ~author (Authz_slack_guest_event.Revoked { grant_id }))
;;

let grants (trusted : Authz_zone.trusted) ~engine_name =
  Authz_state.slack_guests_of (trusted :> Authz_zone.snapshot).state engine_name
;;
