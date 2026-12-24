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
    "the permission set body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let commit_record zone ~admin ~kind body_result =
  let* body = Result.map_error (fun error -> Body_not_built error) body_result in
  let draft =
    { Authz_zone.author = Author.Authenticated (Principal.Human admin); kind; body }
  in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

let commit_set zone ~admin event =
  commit_record
    zone
    ~admin
    ~kind:Authz_record.Kind.Permission_set
    (Authz_permission_set_event.to_body event)
;;

let commit_attachment zone ~admin event =
  commit_record
    zone
    ~admin
    ~kind:Authz_record.Kind.Permission_set_attachment
    (Authz_permission_set_attachment_event.to_body event)
;;

(* An id that the snapshot already names is drawn again. On the last attempt
   it goes to the zone all the same, which refuses it as already created. *)
let create zone ~admin ~draw definition =
  let rec go left =
    let* permission_set_id =
      Result.map_error
        (fun error -> Id_not_drawn error)
        (Permission_set_id.of_string (draw ()))
    in
    let sets = (Authz_zone.snapshot zone).state.permission_sets in
    match Authz_permission_set_state.find sets permission_set_id with
    | Some (_ : Authz_permission_set_state.permission_set) when left > 1 -> go (left - 1)
    | Some (_ : Authz_permission_set_state.permission_set) | None ->
      let* (_ : Authz_zone.committed) =
        commit_set
          zone
          ~admin
          (Authz_permission_set_event.Created { permission_set_id; definition })
      in
      Ok permission_set_id
  in
  go attempts
;;

let revise zone ~admin permission_set_id definition =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit_set
       zone
       ~admin
       (Authz_permission_set_event.Revised { permission_set_id; definition }))
;;

let delete zone ~admin permission_set_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit_set zone ~admin (Authz_permission_set_event.Deleted { permission_set_id }))
;;

let attach zone ~admin ~user_id permission_set_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit_attachment
       zone
       ~admin
       (Authz_permission_set_attachment_event.Attached { user_id; permission_set_id }))
;;

let detach zone ~admin ~user_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit_attachment
       zone
       ~admin
       (Authz_permission_set_attachment_event.Detached { user_id }))
;;
