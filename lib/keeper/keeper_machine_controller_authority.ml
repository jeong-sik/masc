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

let participation_departure = function
  | Ok Play_participation.Departed -> Some Machine_controller_contract.Participant_departed
  | Ok Play_participation.Connected -> None
  | Error detail ->
    Log.Auth.warn "DOS controller participation cannot be read: %s" detail;
    None
;;

(* A holder that is not a Keeper is a person or an invited player the
   authorization log knows (Play_seat.account_presence). Anything else holds
   the machine under a name nobody can use any more, so it is released. *)
let account_departure ~transaction ~(config : Workspace.config) holder =
  match auth_mode ~config with
  | Self_declared | Unreadable _ -> None
  | Enforced ->
    (match Play_seat.account_presence holder with
     | Play_seat.Not_multi_account | Play_seat.Account_holder_absent ->
       Some Machine_controller_contract.No_credential
     | Play_seat.Account_holder_present Play_seat.Browser_seat ->
       Play_participation.read_for_seat ~transaction ~base_path:config.base_path ~name:holder
       |> participation_departure
     | Play_seat.Account_holder_present Play_seat.No_browser_seat -> None
     | Play_seat.Account_holder_expired -> Some Machine_controller_contract.Credential_expired
     | Play_seat.Account_zone_uncertain detail ->
       Log.Auth.warn "DOS controller departure cannot read the account zone for %s: %s"
         holder detail;
       None)
;;

let holder_left ~transaction ~(config : Workspace.config) holder =
  match Keeper_registry.get_phase ~base_path:config.base_path holder with
  | Some (Paused | Stopped) -> Some Machine_controller_contract.Keeper_stopped
  | Some (Running | Draining | Restarting | Crashed | Offline) -> None
  | None ->
    (match Keeper_meta_store.read_meta config holder with
     | Ok (Some _) -> Some Machine_controller_contract.Keeper_stopped
     | Ok None -> account_departure ~transaction ~config holder
     | Error _ -> None)
;;

type call_refusal =
  | Refused of string
  | Seats_unknown of string

let cannot_read_auth_config detail = "cannot read the auth config: " ^ detail

(* //Admission to every controller-taking DOS call.
   A seat that explicitly left through the play-session endpoint stays
   invitation-valid but cannot move the machine until it reconnects: its
   input is a client refusal it can correct. This holds whichever route the
   call takes, so an MCP call under a seated person's or player's name reads
   the same record as the browser. Unreadable departure evidence is never
   read as connected, and an auth config or account zone that cannot be read
   does not say whether seats are checked at all, so it refuses like
   [pass_refusal]. Callers without a play session (Keepers, Members,
   services) are always connected. *)
type caller_participation = Legacy_or_non_seat | Verified_account_seat

let seated_name ~participation ~who =
  match participation with
  | Verified_account_seat -> Ok true
  | Legacy_or_non_seat ->
    (match Play_seat.account_presence who with
     | Play_seat.Account_holder_present Play_seat.Browser_seat -> Ok true
     | Play_seat.Account_holder_present Play_seat.No_browser_seat
     | Play_seat.Account_holder_expired
     | Play_seat.Account_holder_absent
     | Play_seat.Not_multi_account -> Ok false
     | Play_seat.Account_zone_uncertain detail -> Error ("cannot read the account zone: " ^ detail))
;;

let participation_refusal ~transaction ~(config : Workspace.config) ~participation ~who =
  match auth_mode ~config with
  | Self_declared -> None
  | Unreadable detail -> Some (Seats_unknown (cannot_read_auth_config detail))
  | Enforced ->
    (match seated_name ~participation ~who with
     | Error detail -> Some (Seats_unknown detail)
     | Ok false -> None
     | Ok true ->
       (match Play_participation.read_for_seat ~transaction ~base_path:config.base_path ~name:who with
        | Ok Play_participation.Connected -> None
        | Ok Play_participation.Departed ->
          Some (Refused "DOS input after disconnect; reconnect the play session first")
        | Error detail -> Some (Seats_unknown ("cannot read play participation: " ^ detail))))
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
      (match Play_seat.hand_to_in_transaction ~transaction config with
       | Error detail -> Some (Seats_unknown ("cannot tell who sits at the DOS machine: " ^ detail))
       | Ok names when List.mem target names -> None
       | Ok _ ->
         Some
           (Refused
              (Printf.sprintf
                 "%s is not at the DOS machine: pass to a Keeper, a person or an invited player"
                 target))))
;;
