(* See the interface. *)

open Authz_types
open Authz_records

let ( let* ) = Result.bind

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

let error_to_string = function
  | Id_not_drawn error -> "a drawn grant id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error -> "the grant body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let grant_id_used (state : Authz_state.t) grant_id =
  Authz_runtime_grant_state.mem state.Authz_state.runtime_grants grant_id
  || Authz_runtime_state.mem_grant state.Authz_state.runtimes grant_id
;;

let issue zone ~user_id ~runtime_id ~grantee ~allowed_effects ~expires_at_ms ~draw =
  let rec go left =
    let* grant_id =
      Result.map_error (fun error -> Id_not_drawn error) (Grant_id.of_string (draw ()))
    in
    let state = (Authz_zone.snapshot zone).Authz_zone.state in
    if grant_id_used state grant_id && left > 1
    then go (left - 1)
    else (
      let event =
        Authz_runtime_grant_event.Delegated_granted
          { grant_id; runtime_id; grantee; allowed_effects; expires_at_ms }
      in
      let* body =
        Result.map_error
          (fun error -> Body_not_built error)
          (Authz_runtime_grant_event.to_body event)
      in
      let draft =
        { Authz_zone.author = Author.Authenticated (Principal.Human user_id)
        ; kind = Authz_record.Kind.Runtime_grant
        ; body
        }
      in
      let* (_ : Authz_zone.committed) =
        Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
      in
      Ok grant_id)
  in
  go attempts
;;

let revoke zone ~user_id ~grant_id =
  let event = { Authz_revocation_event.subject = Subject.Grant grant_id } in
  let* body =
    Result.map_error (fun error -> Body_not_built error) (Authz_revocation_event.to_body event)
  in
  let draft =
    { Authz_zone.author = Author.Authenticated (Principal.Human user_id)
    ; kind = Authz_record.Kind.Permission_revocation
    ; body
    }
  in
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft))
;;
