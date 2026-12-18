type wait =
  | Keepers_wait of string
  | Gate_request of
      { keeper_name : string
      ; waits_for_person : bool
      }
  | Goal_confirmation

let operators_keeper keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper -> Ok true
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper -> Ok false
  | Runtime_account_access.Authz_uncertain ->
    Error "the authorization zone cannot say whose Keeper asks"
;;

let pushed = function
  | Goal_confirmation -> Ok true
  | Keepers_wait keeper_name -> operators_keeper keeper_name
  | Gate_request { keeper_name = _; waits_for_person = false } -> Ok false
  | Gate_request { keeper_name; waits_for_person = true } -> operators_keeper keeper_name
;;
