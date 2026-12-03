(** Workspace authority for machine controller liveness and handoff.
    No emulator state is read or mutated here. Keep the credential transaction
    through the controller effect; publish events only after releasing it. *)

type auth_mode =
  | Enforced
  | Self_declared
  | Unreadable of string

let auth_mode ~(config : Workspace.config) =
  match Auth.load_auth_config config.base_path with
  | auth -> if auth.Masc_domain.enabled && auth.require_token then Enforced else Self_declared
  | exception Auth.Auth_config_error { file; reason } -> Unreadable (file ^ ": " ^ reason)
;;

(* Where the published access is multi-account, a holder is a person or an
   invited player the authorization log knows, not a legacy credential file:
   an Admin who loaded the machine holds it under its User_id, and a player
   under the name of its Player credential. Neither has a file, so the file
   check alone read every account holder as gone and let any caller take the
   controller from them. *)
type account_participation = Browser_seat | No_browser_seat

type account_presence =
  | Not_multi_account
  | Account_zone_uncertain of string
  | Account_holder_present of account_participation
  | Account_holder_expired
  | Account_holder_absent

let not_revoked (state : Authz_state.t) subject =
  match Authz_state.revocation state subject with
  | Authz_records.Revocation_state.Not_pending -> true
  | Authz_records.Revocation_state.Pending -> false
;;

let account_presence holder =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Not_multi_account
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error uncertain -> Account_zone_uncertain (Authz_zone.uncertain_to_string uncertain)
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       let person =
         match Authz_types.User_id.of_string holder with
         | Error (_ : Authz_id.error) -> None
         | Ok user_id ->
           let principals = state.Authz_state.principals in
           if Authz_principal_state.is_active principals user_id
              && not_revoked state
                   (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
           then
             Some
               (if Authz_principal_state.is_admin principals user_id
                   || Authz_principal_state.is_player principals user_id
                then Browser_seat
                else No_browser_seat)
           else None
       in
       match person with
       | Some participation -> Account_holder_present participation
       | None ->
         match Authz_types.Player_name.of_string holder with
         | Error (_ : Authz_id.error) -> Account_holder_absent
         | Ok player_name ->
           let credentials = state.Authz_state.player_credentials in
           let active =
             Authz_player_credential_state.active_for_name credentials ~now_ms:(now_ms ())
               player_name
             |> List.exists (fun (credential_id, (_ : Authz_player_credential_state.credential)) ->
               not_revoked state (Authz_records.Subject.Player_credential credential_id))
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
           else if open_but_ended
           then Account_holder_expired
           else Account_holder_absent)
;;

let participation_departure = function
  | Ok Play_participation.Departed -> Some Machine_controller_contract.Participant_departed
  | Ok Play_participation.Connected -> None
  | Error detail ->
    Log.Auth.warn "DOS controller participation cannot be read: %s" detail;
    None
;;

let credential_departure ~transaction ~(config : Workspace.config) ~now holder =
  let credential =
    try Ok (Auth.load_credential config.base_path holder) with
    | (Sys_error _ | Unix.Unix_error _ | Eio.Io _) as exn ->
      Error (Printexc.to_string exn)
  in
  match credential with
  | Error detail ->
    Log.Auth.warn "DOS controller departure cannot read credential for %s: %s" holder detail;
    None
  | Ok (Some ({ Masc_domain.agent_name; _ } as credential))
    when String.equal agent_name holder ->
    (match Play_invite.expired ~now credential with
     | Ok true ->
       (match auth_mode ~config with
        | Enforced -> Some Machine_controller_contract.Credential_expired
        | Self_declared | Unreadable _ -> None)
     | Ok false -> None
     | Error (Masc_domain.Credential_expiry.Invalid_timestamp stamp) ->
       Log.Auth.warn "DOS controller cannot read credential expiry for %s: %S" holder stamp;
       None)
  | Ok (Some _) -> None
  | Ok None ->
    (match auth_mode ~config with
     | Enforced ->
       (match Auth.credential_exists_in_transaction transaction holder with
        | Ok false ->
          (match account_presence holder with
           | Not_multi_account | Account_holder_absent ->
             Some Machine_controller_contract.No_credential
           | Account_holder_present Browser_seat ->
             Play_participation.read_for_seat
               ~transaction ~base_path:config.base_path ~name:holder
             |> participation_departure
           | Account_holder_present No_browser_seat -> None
           | Account_holder_expired -> Some Machine_controller_contract.Credential_expired
           | Account_zone_uncertain detail ->
             Log.Auth.warn "DOS controller departure cannot read the account zone for %s: %s"
               holder detail;
             None)
        | Ok true -> None
        | Error error ->
          Log.Auth.warn "DOS controller departure cannot check credential file for %s: %s"
            holder (Masc_domain.masc_error_to_string error);
          None)
     | Self_declared | Unreadable _ -> None)
;;

let keeper_or_credential_left ~transaction ~(config : Workspace.config) ~now holder =
  match Keeper_registry.get_phase ~base_path:config.base_path holder with
  | Some (Paused | Stopped) -> Some Machine_controller_contract.Keeper_stopped
  | Some (Running | Draining | Restarting | Crashed | Offline) -> None
  | None ->
    (match Keeper_meta_store.read_meta config holder with
     | Ok (Some _) -> Some Machine_controller_contract.Keeper_stopped
     | Ok None -> credential_departure ~transaction ~config ~now holder
     | Error _ -> None)
;;

let holder_left ~transaction ~(config : Workspace.config) ~now holder =
  match keeper_or_credential_left ~transaction ~config ~now holder with
  | Some _ as departure -> departure
  | None ->
    (match auth_mode ~config with
     | Self_declared | Unreadable _ -> None
     | Enforced ->
       Play_participation.current ~transaction ~base_path:config.base_path ~name:holder
       |> participation_departure)
;;

type call_refusal =
  | Refused of string
  | Seats_unknown of string

let cannot_read_auth_config detail = "cannot read the auth config: " ^ detail

(* //Admission to every controller-taking DOS call.
   A seat that explicitly left through the play-session endpoint stays
   invitation-valid but cannot move the machine until it reconnects: its
   input is a client refusal it can correct. Unreadable departure evidence is
   never read as connected, and an auth config that cannot be read does not
   say whether seats are checked at all, so it refuses like [pass_refusal].
   Principals without a play session (Keepers, operators, Workers) are always
   connected. *)
type caller_participation = Legacy_or_non_seat | Verified_account_seat

let participation_refusal ~transaction ~(config : Workspace.config) ~participation ~who =
  match auth_mode ~config with
  | Self_declared -> None
  | Unreadable detail -> Some (Seats_unknown (cannot_read_auth_config detail))
  | Enforced ->
    let read =
      match participation with
      | Legacy_or_non_seat -> Play_participation.current
      | Verified_account_seat -> Play_participation.read_for_seat
    in
    (match read ~transaction ~base_path:config.base_path ~name:who with
     | Ok Play_participation.Connected -> None
     | Ok Play_participation.Departed ->
       Some (Refused "DOS input after disconnect; reconnect the play session first")
     | Error detail -> Some (Seats_unknown ("cannot read play participation: " ^ detail)))
;;

(* A pass to a name nobody sits under leaves the machine held by no one who
   can move it, so it is refused before anything happens. The caller supplies
   the target parsed by the same contract as the worker. Where a name may be
   self-declared there is no list to check it against. *)
let pass_refusal ~transaction ~config ~target =
  match auth_mode ~config with
  | Self_declared -> None
  | Unreadable detail -> Some (Seats_unknown (cannot_read_auth_config detail))
  | Enforced -> (
    match target with
    | Error message -> Some (Refused message)
    | Ok None -> None
    | Ok (Some target) ->
      (match Play_seat.hand_to_in_transaction ~transaction config ~now:(Time_compat.now ()) with
       | Error detail -> Some (Seats_unknown ("cannot tell who sits at the DOS machine: " ^ detail))
       | Ok names when List.mem target names -> None
       | Ok _ ->
         Some
           (Refused
              (Printf.sprintf
                 "%s is not at the DOS machine: pass to a Keeper, an operator or an invited player"
                 target))))
;;
