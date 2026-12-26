open Result.Syntax

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

let not_committed zone_text = function
  | Id_not_drawn error -> "a drawn id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error -> "the record body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> zone_text error
;;

let error_to_string = not_committed Authz_zone.error_to_string
let error_detail = not_committed Authz_zone.error_detail

type cause =
  | State_refused of Authz_state.refusal
  | Not_built
  | Zone_unavailable

let zone_cause = function
  | Authz_zone.Refused refusal -> State_refused refusal
  | Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _ -> Not_built
  | Authz_zone.Store_stopped _
  | Authz_zone.Log_stopped _
  | Authz_zone.Uncertain _
  | Authz_zone.Store_holds_no_answer
  | Authz_zone.Store_entry_refused _
  | Authz_zone.Abort_not_confirmed _
  | Authz_zone.Settlement_not_written _
  | Authz_zone.Intent_not_written _
  | Authz_zone.Record_not_appended _
  | Authz_zone.Answer_not_written _ -> Zone_unavailable
;;

let cause = function
  | Id_not_drawn (_ : Authz_id.error) | Body_not_built (_ : Authz_body.error) -> Not_built
  | Commit_failed error -> zone_cause error
;;

let attempts = 3

let draw_id ~draw ~of_string ~taken =
  let rec go left =
    let* id = Result.map_error (fun error -> Id_not_drawn error) (of_string (draw ())) in
    if left > 1 && taken id then go (left - 1) else Ok id
  in
  go attempts
;;

let draft ~author ~kind body =
  let* body = Result.map_error (fun error -> Body_not_built error) body in
  Ok { Authz_zone.author; kind; body }
;;

let commit zone ~author ~kind body =
  let* draft = draft ~author ~kind body in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

let commit_if zone ~guard ~author ~kind body =
  let* draft = draft ~author ~kind body in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit_if zone ~guard draft)
;;

let write zone ~author ~kind body =
  let* (_ : Authz_zone.committed) = commit zone ~author ~kind body in
  Ok ()
;;

let write_unless zone ~refused ~author ~kind body =
  let guard state ~at_ms:(_ : int) =
    match refused state with
    | None -> Ok ()
    | Some refusal -> Error refusal
  in
  let* committed = commit_if zone ~guard ~author ~kind body in
  match committed with
  | Ok (_ : Authz_zone.committed) -> Ok ()
  | Error refusal -> Error (Commit_failed (Authz_zone.Refused refusal))
;;
