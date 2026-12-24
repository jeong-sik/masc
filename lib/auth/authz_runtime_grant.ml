(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let issue zone ~user_id ~runtime_id ~grantee ~allowed_effects ~expires_at_ms ~draw =
  let* grant_id =
    Authz_write.draw_id ~draw ~of_string:Grant_id.of_string ~taken:(fun grant_id ->
      Authz_state.grant_id_used (Authz_zone.snapshot zone).state grant_id)
  in
  let* () =
    Authz_write.write
      zone
      ~author:(Author.person user_id)
      ~kind:Authz_record.Kind.Runtime_grant
      (Authz_runtime_grant_event.to_body
         (Authz_runtime_grant_event.Delegated_granted
            { grant_id; runtime_id; grantee; allowed_effects; expires_at_ms }))
  in
  Ok grant_id
;;

let revoke zone ~user_id ~grant_id =
  Authz_write.write
    zone
    ~author:(Author.person user_id)
    ~kind:Authz_record.Kind.Permission_revocation
    (Authz_revocation_event.to_body { Authz_revocation_event.subject = Subject.Grant grant_id })
;;
