let digest json = Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string (Yojson.Safe.sort json))))
let operator_json keeper = `Assoc ["kind",`String "operator_keeper";"keeper",`String keeper]
let person_json keeper owner keeper_id =
  `Assoc ["kind",`String "person_keeper";"keeper",`String keeper;
          "owner",`String (Authz_types.User_id.to_string owner);
          "keeper_id",`String (Authz_types.Keeper_id.to_string keeper_id)]
let principal_json keeper = match Runtime_account_access.engine_keeper_admission keeper with
  | Registered_operator_keeper -> Ok (operator_json keeper)
  | Active_person_keeper {owner;keeper_id;runtime_assigned=_} -> Ok (person_json keeper owner keeper_id)
  | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> Error "Keeper principal unavailable"
let keeper_subject keeper = Result.map digest (principal_json keeper)

let subject_in ~state keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | None -> None
  | Some Operator -> Some (digest (operator_json keeper))
  | Some (Person (owner, id)) -> Some (digest (person_json keeper owner id))

let keeper_recipient_at_selection keeper =
  match Runtime_account_access.keeper_access_environment () with
  | No_keeper_access -> `Uncertain
  | Test_operator_access | Multi_account_zone _ ->
      (match Runtime_account_access.engine_keeper_admission keeper with
       | Registered_operator_keeper -> `Principal (digest (operator_json keeper))
       | Active_person_keeper {owner; keeper_id; runtime_assigned=_}
       | Owner_disabled {owner; keeper_id} -> `Principal (digest (person_json keeper owner keeper_id))
       | Unregistered_keeper -> `Unregistered
       | Authz_uncertain -> `Uncertain)
let authorized_subject ~caller ~keeper =
  match Runtime_account_access.keeper_access_environment () with
  | No_keeper_access -> None
  | Test_operator_access ->
      if Keeper_access.check_in_process ~caller ~scope:Private_mutate ~keeper
      then Some (digest (operator_json keeper)) else None
  | Multi_account_zone zone ->
      (match Authz_zone.read zone with
       | Error _ -> None
       | Ok trusted ->
           let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
           if not (Keeper_access.check ~state ~caller ~scope:Private_mutate ~keeper)
           then None else
           subject_in ~state keeper)
