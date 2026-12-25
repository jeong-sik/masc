let refused denial = Gql_field_error.Forbidden (Keeper_access.denial_to_string denial)

let readable ~reads_keeper keeper =
  if not (reads_keeper keeper)
  then Error (refused Keeper_access.Denied_access)
  else if not (Keeper_config.validate_name keeper)
  then Error (Gql_field_error.Failed (Keeper_config.invalid_name_error keeper))
  else Ok ()
;;

let permitted ~state ~caller ~scope keeper =
  Keeper_access.judge ~state ~caller:(Keeper_access.Caller caller) ~scope ~keeper
  |> Result.map_error refused
;;
