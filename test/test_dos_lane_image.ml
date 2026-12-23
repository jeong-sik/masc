[@@@warning "-26-27-32-33-34-35-37-39-60-66-67-69-70"]

(* Scratch: the same facts for the old rules and the extracted ones. *)

module Real_context = Lane_addon_call_context

module Keeper_state_machine = struct
  type phase = Offline | Running | Draining | Paused | Stopped | Crashed | Restarting
end

module Workspace = struct type config = { base_path : string } end

let phase_now : (string -> Keeper_state_machine.phase option) ref = ref (fun _ -> None)
let meta_now : (string -> (unit option, string) result) ref = ref (fun _ -> Ok None)

module Keeper_registry = struct let get_phase ~base_path:(_ : string) name = !phase_now name end
module Keeper_meta_store = struct let read_meta (_ : Workspace.config) name = !meta_now name end

module Play_participation = struct
  type t = Connected | Departed
  type lock = Held
  let seat_now : (string -> (t, string) result) ref = ref (fun _ -> Ok Connected)
  let lock_now : string option ref = ref None
  let with_lock ~base_path:(_ : string) f =
    match !lock_now with Some error -> Error error | None -> Ok (f Held)
  let read_for_seat ~lock:(_ : lock) ~base_path:(_ : string) ~name = !seat_now name
end

module Play_seat = struct
  type account_participation = Browser_seat | No_browser_seat
  type account_presence =
    | Not_multi_account
    | Account_zone_uncertain of string
    | Account_holder_present of account_participation
    | Account_holder_expired
    | Account_holder_absent
  let account_now : (string -> account_presence) ref = ref (fun _ -> Not_multi_account)
  let people_now : (string list, string) result ref = ref (Ok [])
  let account_presence name = !account_now name
  let hand_to_under_lock ~lock:(_ : Play_participation.lock) (_ : Workspace.config) = !people_now
end

module Log = struct module Auth = struct let warn format = Printf.ifprintf stdout format end end

module Lane_addon_call_context = struct
  include (Real_context : module type of struct include Real_context end with type t := Real_context.t)
  type t = { tool : string; arguments : Yojson.Safe.t; principal : principal;
    controller : Machine_controller_contract.admission option; webhook_event_id : string option }
end

module Old = struct
  module Keeper_machine_controller_authority = struct
(** Workspace authority for machine controller liveness and handoff.
    No emulator state is read or mutated here. Keep the Play seat lock ({!Play_participation.with_lock})
    through the controller effect; publish events only after releasing it. *)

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
let account_departure ~lock ~(config : Workspace.config) holder =
  match Play_seat.account_presence holder with
  | Play_seat.Not_multi_account | Play_seat.Account_holder_absent ->
    Some Machine_controller_contract.No_credential
  | Play_seat.Account_holder_present Play_seat.Browser_seat ->
    Play_participation.read_for_seat ~lock ~base_path:config.base_path ~name:holder
    |> participation_departure
  | Play_seat.Account_holder_present Play_seat.No_browser_seat -> None
  | Play_seat.Account_holder_expired -> Some Machine_controller_contract.Credential_expired
  | Play_seat.Account_zone_uncertain detail ->
    Log.Auth.warn "DOS controller departure cannot read the account zone for %s: %s"
      holder detail;
    None
;;

let holder_left ~lock ~(config : Workspace.config) holder =
  match Keeper_registry.get_phase ~base_path:config.base_path holder with
  | Some (Paused | Stopped) -> Some Machine_controller_contract.Keeper_stopped
  | Some (Running | Draining | Restarting | Crashed | Offline) -> None
  | None ->
    (match Keeper_meta_store.read_meta config holder with
     | Ok (Some _) -> Some Machine_controller_contract.Keeper_stopped
     | Ok None -> account_departure ~lock ~config holder
     | Error _ -> None)
;;

type call_refusal =
  | Refused of string
  | Seats_unknown of string

(* //Admission to every controller-taking DOS call.
   A seat that explicitly left through the play-session endpoint stays
   invitation-valid but cannot move the machine until it reconnects: its
   input is a client refusal it can correct. This holds whichever route the
   call takes, so an MCP call under a seated person's or player's name reads
   the same record as the browser. Unreadable departure evidence is never
   read as connected, and an account zone that cannot be read refuses like
   [pass_refusal]. Callers without a play session (Keepers, Members,
   services) are always connected. *)
type caller_participation = Unverified_caller | Verified_account_seat

let seated_name ~participation ~who =
  match participation with
  | Verified_account_seat -> Ok true
  | Unverified_caller ->
    (match Play_seat.account_presence who with
     | Play_seat.Account_holder_present Play_seat.Browser_seat -> Ok true
     | Play_seat.Account_holder_present Play_seat.No_browser_seat
     | Play_seat.Account_holder_expired
     | Play_seat.Account_holder_absent
     | Play_seat.Not_multi_account -> Ok false
     | Play_seat.Account_zone_uncertain detail -> Error ("cannot read the account zone: " ^ detail))
;;

let participation_refusal ~lock ~(config : Workspace.config) ~participation ~who =
  match seated_name ~participation ~who with
  | Error detail -> Some (Seats_unknown detail)
  | Ok false -> None
  | Ok true ->
    (match Play_participation.read_for_seat ~lock ~base_path:config.base_path ~name:who with
     | Ok Play_participation.Connected -> None
     | Ok Play_participation.Departed ->
       Some (Refused "DOS input after disconnect; reconnect the play session first")
     | Error detail -> Some (Seats_unknown ("cannot read play participation: " ^ detail)))
;;

(* A pass to a name nobody sits under leaves the machine held by no one who
   can move it, so it is refused before anything happens. The caller supplies
   the target parsed by the same contract as the worker. *)
let pass_refusal ~lock ~config ~target =
  match target with
  | Error message -> Some (Refused message)
  | Ok None -> None
  | Ok (Some target) ->
    (match Play_seat.hand_to_under_lock ~lock config with
     | Error detail -> Some (Seats_unknown ("cannot tell who sits at the DOS machine: " ^ detail))
     | Ok names when List.mem target names -> None
     | Ok _ ->
       Some
         (Refused
            (Printf.sprintf
               "%s is not at the DOS machine: pass to a Keeper, a person or an invited player"
               target)))
;;

  end
module Authority = Keeper_machine_controller_authority

let refusal = function
  | Authority.Refused message -> Lane_addon_call_context.Host_refusal (Rejected message)
  | Authority.Seats_unknown message -> Lane_addon_call_context.Host_refusal (Unavailable message)

let pass_target arguments =
  Machine_controller_contract.pass_target arguments
    ~parse:(fun name -> Validation.Id_shape.parse name |> Result.map (fun _ -> name))

let mediation ~config ~principal ~participation ~arguments ~handoff ~release_controller:_ ~snapshot ~invoke =
  match principal with
  | Lane_addon_call_context.Operator | Anonymous ->
      Error (refusal (Authority.Refused "DOS controller calls require a verified named host principal"))
  | Keeper who | Authenticated_agent who | Host_actor who ->
      let admitted = Play_participation.with_lock ~base_path:config.Workspace.base_path (fun lock ->
        let target = if handoff then pass_target arguments else Ok None in
        let admission = Authority.participation_refusal ~lock ~config ~participation ~who in
        let refused = if handoff then Authority.pass_refusal ~lock ~config ~target else None in
        match admission, refused with
        | Some reason, _ | None, Some reason -> Error (refusal reason)
        | None, None ->
            match snapshot () with
            | Error detail -> Error (refusal (Authority.Seats_unknown detail))
            | Ok observed_holder ->
                let release = match observed_holder with
                  | Some holder when not (String.equal holder who) ->
                      Authority.holder_left ~lock ~config holder
                  | Some _ | None -> None in
                match target with
                | Error message -> Error (refusal (Authority.Refused message))
                | Ok handoff_target ->
                    invoke (Some (Lane_addon_call_context.Controller
                      {Machine_controller_contract.observed_holder;release;handoff_target}))) in
      match admitted with
      | Ok result -> result
      | Error detail -> Error (refusal (Authority.Seats_unknown detail))


  module Controller = Machine_controller_contract
let writes_slots = function
  | Controller.Dos_save | Controller.Dos_delete -> true
  | Controller.Dos_load | Controller.Dos_eject | Controller.Dos_pass | Controller.Dos_meta
  | Controller.Dos_inventory | Controller.Dos_screen | Controller.Dos_step | Controller.Dos_press
  | Controller.Dos_click | Controller.Dos_type | Controller.Dos_peek | Controller.Dos_restore ->
    false

  let worker ~holder ~release =
    let module Controller = Machine_controller_contract in
    let module Pad = Machine_pad_laws in
    let module Machine = struct
      let off_domain f = f ()
      let pass_target arguments = Controller.pass_target arguments
        ~parse:(fun name -> Validation.Id_shape.parse name |> Result.map (fun _ -> name))
    end in
    let module Dos_lane = struct
      let release_left ~holder ~announce:(_ : unit -> unit) : (bool, string) result = release holder
      let error_to_string (message : string) = message
    end in
  let authorize ~tool (call : Lane_addon_call_context.t) =
    let need = Controller.controller_need tool in
    let controlled = match need with
      | Controller.Takes_controller | Controller.Hands_controller -> true
      | Controller.No_controller -> false in
    let open Result.Syntax in
    let* actor = match call.principal with
      | Keeper name | Authenticated_agent name | Host_actor name ->
          Validation.Id_shape.parse name |> Result.map (fun _ -> name)
      | (Operator | Anonymous) as principal ->
          if controlled then
            Error "DOS controller calls require a verified named host principal"
          else if writes_slots tool then
            Error "DOS saves and deletes require a verified named host principal"
          else Ok (Lane_addon_call_context.actor_label principal) in
    let* released_controller = if not controlled then Ok false else
      match call.controller with
      | None -> Error "DOS controller operations require host admission"
      | Some admission ->
          let* current = holder () in
          if current <> admission.observed_holder then Error "DOS controller changed since host admission"
          else
            let* () = match need with
              | Controller.Hands_controller ->
                  let* target = Machine.pass_target call.arguments in
                  if target = admission.handoff_target then Ok ()
                  else Error "DOS handoff target differs from host admission"
              | Controller.Takes_controller | Controller.No_controller -> Ok () in
            (match admission.observed_holder, admission.release with
             | Some departed, Some _ when not (String.equal departed actor) ->
                 (match Machine.off_domain (fun () -> Dos_lane.release_left ~holder:departed
                   ~announce:ignore) with
                  | Ok true -> Ok true
                  | Ok false -> Error "DOS controller changed before release"
                  | Error error -> Error (Dos_lane.error_to_string error))
             | _, None -> Ok false
             | None, Some _ | Some _, Some _ -> Error "invalid DOS controller release admission") in
    Ok (actor, released_controller) in

    authorize
end

module New = struct
  module Keeper_machine_controller_authority = struct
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

  end
module Authority = Keeper_machine_controller_authority
module Pad = Machine_pad_laws

let refusal (why : Pad.refusal) =
  Lane_addon_call_context.Host_refusal
    (match why with
     | Unnamed -> Rejected "DOS controller calls require a verified named host principal"
     | Caller_left -> Rejected "DOS input after disconnect; reconnect the play session first"
     | Recipient_misnamed message -> Rejected message
     | Recipient_absent name -> Rejected (Printf.sprintf
         "%s is not at the DOS machine: pass to a Keeper, a person or an invited player" name)
     | Not_known detail -> Unavailable detail)

let pass_target arguments =
  Machine_controller_contract.pass_target arguments
    ~parse:(fun name -> Validation.Id_shape.parse name |> Result.map (fun _ -> name))

(* The Play seat lock is held from the first fact read to the end of the call,
   so nobody leaves or arrives in between. *)
let mediation ~config ~principal ~participation ~arguments ~handoff ~release_controller:_ ~snapshot ~invoke =
  let caller = match principal with
    | Lane_addon_call_context.Operator | Anonymous -> None
    | Keeper who | Authenticated_agent who | Host_actor who -> Some who in
  let ask = if handoff then Machine_controller_contract.asked_pass (pass_target arguments) else Pad.Play in
  let look () = match snapshot () with
    | Ok holder -> Pad.Seen holder
    | Error detail -> Pad.Unseen detail in
  let admitted = Play_participation.with_lock ~base_path:config.Workspace.base_path (fun lock ->
    match Pad.admit (Authority.eyes ~lock ~config) participation caller ask look with
    | Pad.Refuse why -> Error (refusal why)
    | Pad.Send word -> invoke (Some (Lane_addon_call_context.Controller word))) in
  match admitted with
  | Ok result -> result
  | Error detail -> Error (refusal (Pad.Not_known detail))


  module Controller = Machine_controller_contract
let writes_slots = function
  | Controller.Dos_save | Controller.Dos_delete -> true
  | Controller.Dos_load | Controller.Dos_eject | Controller.Dos_pass | Controller.Dos_meta
  | Controller.Dos_inventory | Controller.Dos_screen | Controller.Dos_step | Controller.Dos_press
  | Controller.Dos_click | Controller.Dos_type | Controller.Dos_peek | Controller.Dos_restore ->
    false

  let worker ~holder ~release =
    let module Controller = Machine_controller_contract in
    let module Pad = Machine_pad_laws in
    let module Machine = struct
      let off_domain f = f ()
      let pass_target arguments = Controller.pass_target arguments
        ~parse:(fun name -> Validation.Id_shape.parse name |> Result.map (fun _ -> name))
    end in
    let module Dos_lane = struct
      let release_left ~holder ~announce:(_ : unit -> unit) : (bool, string) result = release holder
      let error_to_string (message : string) = message
    end in
  let objection : Pad.objection -> string = function
    | Nobody_named -> "DOS controller calls require a verified named host principal"
    | No_word -> "DOS controller operations require host admission"
    | Pad_unread message | Recipient_unread message -> message
    | Pad_moved -> "DOS controller changed since host admission"
    | Recipient_differs -> "DOS handoff target differs from host admission"
    | Word_contradicts_itself -> "invalid DOS controller release admission" in
  let look () = match holder () with
    | Ok holder -> Pad.Seen holder
    | Error message -> Pad.Unseen message in
  (* Whether a departed holder's controller was freed for this call. *)
  let admit ~caller ~ask (call : Lane_addon_call_context.t) =
    match Pad.recheck caller ask call.controller look with
    | Pad.Stop why -> Error (objection why)
    | Pad.Go -> Ok false
    | Pad.Free_first holder ->
        (match Machine.off_domain (fun () -> Dos_lane.release_left ~holder ~announce:ignore) with
         | Ok true -> Ok true
         | Ok false -> Error "DOS controller changed before release"
         | Error error -> Error (Dos_lane.error_to_string error)) in
  let authorize ~tool (call : Lane_addon_call_context.t) =
    let open Result.Syntax in
    let* caller = match call.principal with
      | Keeper name | Authenticated_agent name | Host_actor name ->
          Validation.Id_shape.parse name |> Result.map (fun _ -> Some name)
      | Operator | Anonymous -> Ok None in
    let* released_controller = match Controller.controller_need tool with
      | Controller.Takes_controller -> admit ~caller ~ask:Pad.Play call
      | Controller.Hands_controller ->
          admit ~caller ~ask:(Controller.asked_pass (Machine.pass_target call.arguments)) call
      | Controller.No_controller -> Ok false in
    let* actor = match caller with
      | Some name -> Ok name
      | None when writes_slots tool ->
          Error "DOS saves and deletes require a verified named host principal"
      | None -> Ok (Lane_addon_call_context.actor_label call.principal) in
    Ok (actor, released_controller) in

    authorize
end


let ( let* ) list f = List.iter f list
let table : (string, int) Hashtbl.t = Hashtbl.create 16
let count name = Hashtbl.replace table name (1 + Option.value ~default:0 (Hashtbl.find_opt table name))

let phases = Keeper_state_machine.[ None; Some Offline; Some Running; Some Draining; Some Paused;
  Some Stopped; Some Crashed; Some Restarting ]
let metas = [ Ok None; Ok (Some ()); Error "no file" ]
let accounts = Play_seat.[ Not_multi_account; Account_zone_uncertain "no zone"; Account_holder_present Browser_seat;
  Account_holder_present No_browser_seat; Account_holder_expired; Account_holder_absent ]
let seats = Play_participation.[ Ok Connected; Ok Departed; Error "no seat" ]
let principals = Real_context.[ Keeper "me"; Authenticated_agent "me"; Host_actor "me"; Operator; Anonymous ]

(* A pass names its recipient in [to]. *)
let arguments = [ `Assoc []; `Assoc [ "to", `Null ]; `Assoc [ "to", `String "me" ]; `Assoc [ "to", `String "holder" ];
  `Assoc [ "to", `String " third " ]; `Assoc [ "to", `String "nobody" ]; `Assoc [ "to", `String "" ];
  `Assoc [ "to", `String "@third" ]; `Assoc [ "to", `Int 7 ]; `Null ]
let people = [ Ok []; Ok [ "me"; "holder"; "third" ]; Ok [ "third" ]; Error "no list" ]

let said_by_host = function
  | Ok None -> "sent no word"
  | Ok (Some (Real_context.Controller (word : Machine_controller_contract.admission))) ->
    (match word.release with None -> "host lets it through" | Some _ -> "host frees the holder's pad")
  | Ok (Some (Real_context.Webhook_recipient _ | Real_context.Checked_webhook_recipient _)) -> "a webhook"
  | Error (Real_context.Host_refusal (Rejected _)) -> "host rejects"
  | Error (Real_context.Host_refusal (Unavailable _)) -> "host does not know"
  | Error _ -> "another error"

let the_hosts_agree () =
  let config = { Workspace.base_path = "" } in
  let ask handoff arguments snapshot principal checked =
    let was = Old.mediation ~config ~principal ~arguments ~handoff ~release_controller:() ~snapshot
        ~participation:(if checked then Old.Authority.Verified_account_seat else Old.Authority.Unverified_caller)
        ~invoke:(fun word -> Ok word)
    and now = New.mediation ~config ~principal ~arguments ~handoff ~release_controller:() ~snapshot
        ~participation:(if checked then Machine_pad_laws.Checked_seat else Machine_pad_laws.Named_only)
        ~invoke:(fun word -> Ok word) in
    count "HOST CALLS COMPARED";
    count (said_by_host was);
    if was <> now then Alcotest.failf "the host said %S and now says %S" (said_by_host was) (said_by_host now) in
  let by_name mine theirs name = if String.equal name "me" then mine else theirs in
  let* my_account = accounts in
  let* my_seat = seats in
  let* principal = principals in
  let* checked = [ false; true ] in
  let* handoff, arguments, listed =
    (false, `Assoc [], Ok []) :: List.concat_map (fun a -> List.map (fun p -> true, a, p) people) arguments in
  Play_seat.people_now := listed;
  let snapshots = [ Error "no worker"; Ok None; Ok (Some "me") ] in
  Play_seat.account_now := by_name my_account Play_seat.Not_multi_account;
  Play_participation.seat_now := by_name my_seat (Ok Play_participation.Connected);
  phase_now := (fun _ -> None);
  meta_now := (fun _ -> Ok None);
  List.iter (fun snapshot -> ask handoff arguments (fun () -> snapshot) principal checked) snapshots;
  Play_participation.lock_now := Some "no lock";
  (* Without the lock both say that they do not know. A nameless call used to be
     refused before the lock was asked for. *)
  (match principal with
   | Real_context.Operator | Real_context.Anonymous -> ()
   | Real_context.Keeper _ | Real_context.Authenticated_agent _ | Real_context.Host_actor _ ->
     ask handoff arguments (fun () -> Ok None) principal checked);
  Play_participation.lock_now := None;
  let* phase = phases in
  let* meta = metas in
  let* account = accounts in
  let* seat = seats in
  phase_now := by_name (Some Keeper_state_machine.Running) phase;
  meta_now := by_name (Ok (Some ())) meta;
  Play_seat.account_now := by_name my_account account;
  Play_participation.seat_now := by_name my_seat seat;
  ask handoff arguments (fun () -> Ok (Some "holder")) principal checked

let the_workers_agree () =
  let names = [ None; Some "me"; Some "holder"; Some "third" ] in
  let releases = Machine_controller_contract.[ None; Some Keeper_stopped; Some Credential_expired;
    Some No_credential; Some Participant_departed ] in
  let words = None :: List.concat_map (fun observed_holder -> List.concat_map (fun release ->
      List.map (fun handoff_target ->
        Some { Machine_controller_contract.observed_holder; release; handoff_target }) names) releases) names in
  let* tool = Machine_controller_contract.all_of_dos_tool in
  let* principal = Real_context.Keeper "bad name" :: Real_context.Keeper "third" :: principals in
  let* controller = words in
  let* arguments = arguments in
  let* now_held = Error "no machine answered" :: List.map Result.ok names in
  let* broken = [ false; true ] in
  let run authorize =
    let freed = ref [] in
    let holder () = now_held in
    let release name =
      freed := name :: !freed;
      if broken then Error "the lane broke" else Ok (now_held = Ok (Some name)) in
    let answer = authorize ~holder ~release ~tool
        { Lane_addon_call_context.tool = Machine_controller_contract.dos_tool_name tool; arguments; principal;
          controller; webhook_event_id = None } in
    answer, !freed in
  let was = run Old.worker and now = run New.worker in
  count "WORKER CALLS COMPARED";
  (match was with
   | Ok (_, false), [] -> count "worker goes on"
   | Ok (_, true), [ _ ] -> count "worker frees the pad and goes on"
   | Error message, _ -> count ("worker stops: " ^ message)
   | Ok _, _ -> Alcotest.fail "freed without saying so");
  if was <> now then
    Alcotest.failf "%s: %s" (Machine_controller_contract.dos_tool_name tool)
      (match was, now with
       | (Error a, _), (Error b, _) -> a ^ " / " ^ b
       | (Ok _, _), (Error b, _) -> "went on / " ^ b
       | (Error a, _), (Ok _, _) -> a ^ " / goes on"
       | (Ok _, _), (Ok _, _) -> "went on otherwise")

let () =
  at_exit (fun () ->
    Hashtbl.fold (fun name n rows -> (name, n) :: rows) table []
    |> List.sort compare
    |> List.iter (fun (name, n) -> Printf.printf "== %-70s %9d\n" name n));
  Alcotest.run ~and_exit:false "the old pad rules and the new ones"
    [ "rules", [ Alcotest.test_case "host" `Quick the_hosts_agree; Alcotest.test_case "worker" `Quick the_workers_agree ] ]
