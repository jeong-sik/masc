(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

type registered =
  { registration_id : Registration_id.t
  ; previously_deleted : bool
  }

let commit zone ~admin event =
  Authz_write.commit
    zone
    ~author:(Author.person admin)
    ~kind:Authz_record.Kind.Registration
    (Authz_registration_event.to_body event)
;;

let register zone ~admin ~draw ~narrowed_to identity =
  let* registration_id =
    Authz_write.draw_id ~draw ~of_string:Registration_id.of_string ~taken:(fun id ->
      Option.is_some
        (Authz_registration_state.find (Authz_zone.snapshot zone).state.registrations id))
  in
  let* committed =
    commit
      zone
      ~admin
      (match narrowed_to with
       | None -> Authz_registration_event.Registered { registration_id; identity }
       | Some permission_set_id ->
         Authz_registration_event.Registered_narrowed
           { registration_id; identity; permission_set_id })
  in
  Ok
    { registration_id
    ; previously_deleted =
        Authz_principal_state.was_deleted committed.Authz_zone.snapshot.state.principals identity
    }
;;

let remove zone ~admin registration_id =
  let* (_ : Authz_zone.committed) =
    commit zone ~admin (Authz_registration_event.Removed { registration_id })
  in
  Ok ()
;;
