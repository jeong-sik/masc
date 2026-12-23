(* See the interface. *)

module Pad = Machine_pad_laws

(* The rules keep a holder that cannot be read. Without this line nothing says
   why the pad stays where it is. *)
let unread what name detail =
  Log.Auth.warn "DOS controller cannot read %s of %s: %s" what name detail
;;

let phase : Keeper_state_machine.phase -> Pad.phase = function
  | Offline -> Offline
  | Running -> Running
  | Draining -> Draining
  | Paused -> Paused
  | Stopped -> Stopped
  | Crashed -> Crashed
  | Restarting -> Restarting
;;

let keeper_of config name : Pad.keeper =
  match Keeper_meta_store.read_meta config name with
  | Ok (Some _) -> Keeper_on_file
  | Ok None -> No_such_keeper
  | Error detail ->
    unread "the Keeper file" name detail;
    Keepers_unreadable
;;

let account_of name : Pad.account =
  match Play_seat.account_presence name with
  | Play_seat.Not_multi_account -> No_accounts
  | Play_seat.Account_holder_absent -> No_such_account
  | Play_seat.Account_holder_present Play_seat.Browser_seat -> Browser_account
  | Play_seat.Account_holder_present Play_seat.No_browser_seat -> Other_account
  | Play_seat.Account_holder_expired -> Expired_account
  | Play_seat.Account_zone_uncertain detail ->
    unread "the account" name detail;
    Accounts_unreadable ("cannot read the account zone: " ^ detail)
;;

let seat_of ~lock ~base_path name : Pad.seat =
  match Play_participation.read_for_seat ~lock ~base_path ~name with
  | Ok Play_participation.Connected -> Connected
  | Ok Play_participation.Departed -> Departed
  | Error detail ->
    unread "the play participation" name detail;
    Seat_unreadable ("cannot read play participation: " ^ detail)
;;

let people_here ~lock config () : Pad.people =
  match Play_seat.hand_to_under_lock ~lock config with
  | Ok names -> People names
  | Error detail -> People_unreadable ("cannot tell who sits at the DOS machine: " ^ detail)
;;

let eyes ~lock ~(config : Workspace.config) : Pad.eyes =
  let base_path = config.base_path in
  { phase_of = (fun name -> Option.map phase (Keeper_registry.get_phase ~base_path name))
  ; keeper_of = keeper_of config
  ; account_of
  ; seat_of = seat_of ~lock ~base_path
  ; people_here = people_here ~lock config
  }
;;

let holder_left ~lock ~config holder = Pad.gone (eyes ~lock ~config) holder
