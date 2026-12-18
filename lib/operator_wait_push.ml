type wait =
  | Keepers_wait of string
  | Goal_confirmation

let pushed = function
  | Goal_confirmation -> Ok true
  | Keepers_wait keeper_name ->
    (match Runtime_account_access.engine_keeper_admission keeper_name with
     | Runtime_account_access.Registered_operator_keeper -> Ok true
     | Runtime_account_access.Active_person_keeper _
     | Runtime_account_access.Owner_disabled _
     | Runtime_account_access.Unregistered_keeper -> Ok false
     | Runtime_account_access.Authz_uncertain ->
       Error "the authorization zone cannot say whose Keeper asks")
;;
