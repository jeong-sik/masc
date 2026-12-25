(* Who sits at the shared machine. *)

let keeper_names config =
  Result.map
    (fun persisted ->
      List.sort_uniq String.compare (persisted @ Keeper_meta_store.configured_keeper_names config))
    (Keeper_meta_store.keeper_names_result config)

(* Where the published access is multi-account, a seat is a person or an
   invited player the authorization log knows: an Admin who loaded the
   machine holds it under its User_id, and a player under the name of its
   Player credential. *)
type account_participation = Browser_seat | No_browser_seat

type account_presence =
  | Not_multi_account
  | Account_zone_uncertain of string
  | Account_holder_present of account_participation
  | Account_holder_expired
  | Account_holder_absent

let active_player_credential (state : Authz_state.t) ~now_ms credential_id =
  match
    Authz_player_credential_state.find_active state.Authz_state.player_credentials
      credential_id ~now_ms
  with
  | Ok credential when not (Authz_state.is_held state (Authz_records.Subject.Player_credential credential_id)) ->
    Some credential
  | Ok (_ : Authz_player_credential_state.credential)
  | Error
      ( Authz_player_credential_state.Unknown
      | Authz_player_credential_state.Ended
      | Authz_player_credential_state.Expired ) -> None
;;

(* The trusted authorization state and its clock, or why there is none. *)
let with_account_state f =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Ok None
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error uncertain -> Error (Authz_zone.uncertain_to_string uncertain)
     | Ok trusted -> Ok (Some (f (trusted :> Authz_zone.snapshot).Authz_zone.state ~now_ms:(now_ms ()))))
;;

(* A service credential plays as an agent's MCP client: it is no seat a pass
   can reach, but while it is open its service can still move the machine it
   holds. It has no expiry. *)
let is_open_service (state : Authz_state.t) holder =
  Authz_service_credential_state.bindings state.Authz_state.service_credentials
  |> List.exists
       (fun (credential_id, (credential : Authz_service_credential_state.credential)) ->
         String.equal holder (Authz_types.Service_id.to_string credential.service_id)
         &&
         match credential.status with
         | Authz_service_credential_state.Open ->
           not
             (Authz_state.is_held state
                (Authz_records.Subject.Service_credential credential_id))
         | Authz_service_credential_state.Revoked -> false)
;;

let presence_in state ~now_ms holder =
  let principals = state.Authz_state.principals in
  let person =
    match Authz_types.User_id.of_string holder with
    | Error (_ : Authz_id.error) -> None
    | Ok user_id when Authz_state.acts state user_id ->
      Some
        (if Authz_principal_state.is_admin principals user_id
            || Authz_principal_state.is_player principals user_id
         then Browser_seat
         else No_browser_seat)
    | Ok (_ : Authz_types.User_id.t) -> None
  in
  match person with
  | Some participation -> Account_holder_present participation
  | None ->
    (match Authz_types.Player_name.of_string holder with
     | Error (_ : Authz_id.error) ->
       if is_open_service state holder
       then Account_holder_present No_browser_seat
       else Account_holder_absent
     | Ok player_name ->
       let credentials = state.Authz_state.player_credentials in
       let active =
         Authz_player_credential_state.active_for_name credentials ~now_ms player_name
         |> List.exists (fun (credential_id, (_ : Authz_player_credential_state.credential)) ->
           not (Authz_state.is_held state (Authz_records.Subject.Player_credential credential_id)))
       in
       let open_but_ended =
         Authz_player_credential_state.bindings credentials
         |> List.exists (fun (_, (credential : Authz_player_credential_state.credential)) ->
           Authz_types.Player_name.equal credential.player_name player_name
           &&
           match credential.status with
           | Authz_player_credential_state.Open -> true
           | Authz_player_credential_state.Revoked -> false)
       in
       if active
       then Account_holder_present Browser_seat
       else if is_open_service state holder
       then Account_holder_present No_browser_seat
       else if open_but_ended
       then Account_holder_expired
       else Account_holder_absent)
;;

let account_presence holder =
  match with_account_state (fun state ~now_ms -> presence_in state ~now_ms holder) with
  | Ok None -> Not_multi_account
  | Ok (Some presence) -> presence
  | Error detail -> Account_zone_uncertain detail
;;

(* Active people by User_id and the players of active Player credentials. *)
let seats_in state ~now_ms =
  let people =
    Authz_principal_state.bindings state.Authz_state.principals
    |> List.filter_map (fun (user_id, (_ : Authz_principal_state.principal)) ->
      if Authz_state.acts state user_id then Some (Authz_types.User_id.to_string user_id) else None)
  in
  let guests =
    Authz_player_credential_state.bindings state.Authz_state.player_credentials
    |> List.filter_map (fun (credential_id, (_ : Authz_player_credential_state.credential)) ->
      active_player_credential state ~now_ms credential_id
      |> Option.map (fun (credential : Authz_player_credential_state.credential) ->
        Authz_types.Player_name.to_string credential.player_name))
  in
  people @ guests
;;

let next_seat_expiry () =
  with_account_state (fun state ~now_ms ->
    Authz_player_credential_state.bindings state.Authz_state.player_credentials
    |> List.fold_left
         (fun next (credential_id, (_ : Authz_player_credential_state.credential)) ->
           match active_player_credential state ~now_ms credential_id with
           | None -> next
           | Some { Authz_player_credential_state.expires_at_ms; _ } ->
             Some (Option.fold ~none:expires_at_ms ~some:(Int.min expires_at_ms) next))
         None)
  |> Result.map (fun next ->
    Option.map (fun expires_at_ms -> Float.of_int expires_at_ms /. 1000.0) (Option.join next))
;;

let participants_under_lock ~lock ~base_path ~keepers =
  let open Result.Syntax in
  let* seats =
    with_account_state seats_in
    |> Result.map (Option.value ~default:[])
    |> Result.map_error (fun detail -> "cannot read the account zone: " ^ detail)
  in
  let rec collect connected departed = function
    | [] -> Ok (connected, departed)
    | name :: rest ->
      let* participation = Play_participation.read_for_seat ~lock ~base_path ~name in
      (match participation with
       | Play_participation.Connected -> collect (name :: connected) departed rest
       | Play_participation.Departed -> collect connected (name :: departed) rest)
  in
  let* seats, departed = collect [] [] seats in
  let keepers = List.filter (fun name -> not (List.mem name departed)) keepers in
  Ok (List.sort_uniq String.compare (keepers @ seats))
;;

let participants ~base_path ~keepers =
  Play_participation.with_lock ~base_path (fun lock ->
    participants_under_lock ~lock ~base_path ~keepers)
  |> Result.join
;;

let hand_to config =
  Result.bind (keeper_names config) (fun keepers ->
    participants ~base_path:config.Workspace.base_path ~keepers)
;;

let hand_to_under_lock ~lock config =
  Result.bind (keeper_names config) (fun keepers ->
    participants_under_lock ~lock ~base_path:config.Workspace.base_path ~keepers)
;;
