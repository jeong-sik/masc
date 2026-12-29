module Ks = Authz_keeper_state

type keeper =
  { keeper_id : string
  ; engine_name : string
  ; runtime_id : string option
  ; readers : Authz_keeper_event.readers
  }

let of_owned owned =
  List.map
    (fun (keeper_id, (keeper : Ks.keeper)) ->
      { keeper_id = Authz_types.Keeper_id.to_string keeper_id
      ; engine_name = Authz_types.Engine_name.to_string keeper.Ks.engine_name
      ; runtime_id = Option.map Authz_types.Runtime_id.to_string keeper.Ks.runtime
      ; readers = keeper.Ks.readers
      })
    owned
;;

let load state user_id = of_owned (Authz_keeper.owned state user_id)

module K = Authz_record.Kind

type audience = Personal_list | Shared_reader

let changes_keepers audience = function
  (* A hold can stop the owner acting. The publication does not name
     its subject, so shared records need a fresh visibility check. *)
  | Authz_zone.Held -> true
  | Authz_zone.Stopped (_ : Authz_zone.uncertain) -> audience = Shared_reader
  | Authz_zone.Recorded kind ->
    (match kind with
     (* The person made a Keeper, gave it a Runtime or set who reads it. *)
     | K.Keeper -> true
     (* [Keeper_access.shared_by_its_owner] depends on [Authz_state.acts].
        The reader setting alone does not say if the pool can read it. *)
     | K.Principal | K.Revocation_cancel -> true
     (* A Keeper of the operator is on no person's list. *)
     | K.Operator_keeper -> audience = Shared_reader
     (* A Keeper keeps its owner, and the Runtime it was given stays in its
        record after that Runtime can no longer be used. *)
     | K.Admission -> false
     | K.Provider_account | K.Purge | K.Runtime -> false
     | K.Runtime_grant | K.Permission_revocation -> false
     (* Who may read the list, and who else talks to a Keeper on it. *)
     | K.Invite | K.Registration | K.Session | K.Pat | K.Admin_assignment -> false
     | K.Permission_set | K.Permission_set_attachment -> false
     | K.Internal_service_credential | K.Player_credential | K.Slack_link | K.Slack_guest -> false
     (* No zone of a serving server publishes these
        ({!Provider_accounts_view.changes_the_list}). *)
     | K.Mode_event
     | K.Delegate_policy
     | K.Trigger_evidence
     | K.Lease_terminal_evidence
     | K.Preauthorized_expiry
     | K.Local_recovery -> false)
;;

let subscribe audience changed =
  Authz_zone.subscribe (fun publication -> if changes_keepers audience publication then changed ())
;;

let subscribe_changed = subscribe Personal_list
let affects_readers = changes_keepers Shared_reader
let subscribe_reader_changes = subscribe Shared_reader
