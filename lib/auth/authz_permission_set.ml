(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let write_set zone ~admin event =
  Authz_write.write
    zone
    ~author:(Author.person admin)
    ~kind:Authz_record.Kind.Permission_set
    (Authz_permission_set_event.to_body event)
;;

let write_attachment zone ~admin event =
  Authz_write.write
    zone
    ~author:(Author.person admin)
    ~kind:Authz_record.Kind.Permission_set_attachment
    (Authz_permission_set_attachment_event.to_body event)
;;

let create zone ~admin ~draw definition =
  let* permission_set_id =
    Authz_write.draw_id ~draw ~of_string:Permission_set_id.of_string ~taken:(fun id ->
      Option.is_some
        (Authz_permission_set_state.find (Authz_zone.snapshot zone).state.permission_sets id))
  in
  let* () =
    write_set zone ~admin (Authz_permission_set_event.Created { permission_set_id; definition })
  in
  Ok permission_set_id
;;

let revise zone ~admin permission_set_id definition =
  write_set zone ~admin (Authz_permission_set_event.Revised { permission_set_id; definition })
;;

let delete zone ~admin permission_set_id =
  write_set zone ~admin (Authz_permission_set_event.Deleted { permission_set_id })
;;

let attach zone ~admin ~user_id permission_set_id =
  write_attachment
    zone
    ~admin
    (Authz_permission_set_attachment_event.Attached { user_id; permission_set_id })
;;

let detach zone ~admin ~user_id =
  write_attachment zone ~admin (Authz_permission_set_attachment_event.Detached { user_id })
;;
