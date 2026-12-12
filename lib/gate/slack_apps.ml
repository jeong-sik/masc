type entry = {
  connection : Slack_gateway_state.connection_state;
  ready : Channel_gate_connector.ready_info option;
  workspace_id : string option;
  startup_error : string option;
}

module App_map = Map.Make (Slack_app)

let not_started =
  { connection = Slack_gateway_state.Disconnected
  ; ready = None
  ; workspace_id = None
  ; startup_error = None
  }

let table : entry App_map.t Atomic.t = Atomic.make App_map.empty

let entry_in map app =
  match App_map.find_opt app map with
  | Some entry -> entry
  | None -> not_started

let find app = entry_in (Atomic.get table) app

(* [f] runs again when another writer changed the table first, so every
   caller below passes a pure [f]. Returns the entry [f] replaced. *)
let rec update app f =
  let current = Atomic.get table in
  let previous = entry_in current app in
  let next = App_map.add app (f previous) current in
  if Atomic.compare_and_set table current next then previous else update app f

let announce () = Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack

let set_connection app next =
  let previous = update app (fun entry -> { entry with connection = next }) in
  if not (Slack_gateway_state.same_phase previous.connection next) then announce ()

let set_ready app ready =
  ignore (update app (fun entry -> { entry with ready = Some ready }) : entry);
  announce ()

let set_workspace_id app next =
  let previous = update app (fun entry -> { entry with workspace_id = next }) in
  if not (Option.equal String.equal previous.workspace_id next) then announce ()

let set_startup_error app next =
  let previous = update app (fun entry -> { entry with startup_error = next }) in
  if not (Option.equal String.equal previous.startup_error next) then announce ()
