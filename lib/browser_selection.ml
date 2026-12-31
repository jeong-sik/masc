module Lane = Browser_lane
type preference = Automatic | Exact of Lane.route
type reason = Explicit_browser | Existing_login | Own_space
[@@deriving enumerate]
type selected = { route : Lane.route; reason : reason }
type error = Binding_required | No_available_browser | Observations_incomplete | Ambiguous_browsers of Lane.route list
  | Required_actions_unavailable of { required : Browser_capabilities.operation list;
      candidates : (Lane.route * Browser_capabilities.operation list) list }
  | Unsupported_required_actions of { route : Lane.route; missing : Browser_capabilities.operation list }
type doubt = Settling | Unread
let doubt_of_unready = function
  | Lane_addon_unready.Starting | Stopping | Detaching -> Settling
  | Failed _ -> Unread
type turn = Nobody | Unsettled | Theirs of Lane.client_info * Lane.client_info list
type snapshot = { live_activity : Lane.activity; live_clients : Lane.client_info list
  ; live_space_presence : (Lane.client_id * Browser_ego_space_observation.presence) list
  ; doubts : (Lane.browser * doubt) list }

let reason_to_wire = function
  | Explicit_browser -> "explicit_browser" | Existing_login -> "existing_login"
  | Own_space -> "own_space"
let route_fields = function
  | Lane.Live_route client -> ["lane",`String "live";"clientId",(match client with
      | Some id -> `String (Lane.client_id_to_string id) | None -> `Null)]
let to_json selected = `Assoc (route_fields selected.route @ ["reason",`String (reason_to_wire selected.reason)])
let route_of_client (info : Lane.client_info) = Lane.Live_route (Some info.client_id)
let bind selected info = {selected with route=route_of_client info}
let operations_json actions = `List (List.map (fun action -> `String (Browser_capabilities.operation_name action)) actions)
let error_message = function
  | Binding_required -> "This tab or document belongs to a browser. Repeat its observed lane and clientId."
  | No_available_browser -> "No compatible browser is available. Connect a browser."
  | Observations_incomplete -> "Browser worker observations are incomplete, so no browser was chosen and no command was dispatched. Inspect the inventory issues and choose an observed client explicitly."
  | Ambiguous_browsers _ -> "More than one browser is available. No command was dispatched; this is a selection refusal, not a browser outage. Repeat the same tool with lane and, for a live browser, clientId from one entry in the returned browsers list."
  | Required_actions_unavailable _ -> "No available browser implements all requiredActions. Inspect candidates and their missingActions; connect a compatible browser or change the task requirements."
  | Unsupported_required_actions _ -> "The selected browser does not implement all requiredActions. Its owner was preserved and no command was dispatched."
let choice_case = function
  | Binding_required | Observations_incomplete -> Lane.Binding_required_case | No_available_browser -> Lane.No_available_browser_case
  | Ambiguous_browsers _ -> Lane.Ambiguous_browsers_case
  | Required_actions_unavailable _ -> Lane.Required_actions_unavailable_case
  | Unsupported_required_actions _ -> Lane.Unsupported_required_actions_case
let error_to_json error = `Assoc (["code",`String (Lane.choice_case_code (choice_case error));
  "message",`String (error_message error)]
  @ match error with Ambiguous_browsers routes ->
        ["browsers",`List (List.map (fun route -> `Assoc (route_fields route)) routes);
         "recovery",`Assoc ["action",`String "repeat_same_tool_with_selected_browser";
           "commandDispatched",`Bool false;"failureScope",`String "browser_selection";
           "browserChoices",`String "browsers"]]
    | Required_actions_unavailable {required;candidates} ->
        ["requiredActions",operations_json required;"candidates",`List (List.map (fun (route,missing) ->
          `Assoc (route_fields route @ ["missingActions",operations_json missing])) candidates)]
    | Unsupported_required_actions {route;missing} -> route_fields route @ ["missingActions",operations_json missing]
    | Binding_required | No_available_browser | Observations_incomplete -> [])

(* The first browser, in the sources' order, that has any of these clients. *)
let of_preferred_browser clients =
  List.find_map (fun backend ->
    match List.filter (fun (info : Lane.client_info) -> info.browser = Lane.browser_of_backend backend) clients with
    | [] -> None
    | _ :: _ as theirs -> Some theirs) Lane.Backend.all
  |> Option.value ~default:[]
let enabled = function Lane.Enabled -> true | Lane.Disabled | Lane.Unobserved -> false
(* The browsers take turns, ego lite first: it has the operator's own sign-ins.
   The turn passes on only from a browser that has no ready connection and
   none that may be on its way. Every Space that a Keeper opens or ends leaves
   an installation that is not settled for a moment, and the other Keepers
   would be sent to a browser without those sign-ins meanwhile. *)
let turn ~doubts clients =
  let rec from = function
    | [] -> (match doubts with [] -> Nobody | _ :: _ -> Unsettled)
    | backend :: later ->
      let browser = Lane.browser_of_backend backend in
      let theirs = List.filter (fun (info : Lane.client_info) -> info.browser = browser) clients in
      let doubted = List.filter_map (fun (about, doubt) -> if about = browser then Some doubt else None) doubts in
      (match theirs, doubted with
       | [], _ when not (List.mem Settling doubted) -> from later
       | first :: others, [] -> Theirs (first, others)
       | ([] | _ :: _), _ -> Unsettled) in
  from Lane.Backend.all
let choose_candidates ~bound ~snapshot preference =
  let ready (info : Lane.client_info) = match info.transport with
    | Lane.Ego_task_space ->
      (match info.space,List.assoc_opt info.client_id snapshot.live_space_presence with
       | Some space,Some {space_id;state=Present;_} -> space.id=space_id
       | (Some _|None),(Some {state=Missing|Unknown _;_}|None)
       | None,Some {state=Present;_} -> false) in
  match preference with
  | Exact (Lane.Live_route None) when bound -> Error Binding_required
  (* The live lane without a client is the browser whose turn it is as well.
     With no client at all, [target] says so. *)
  | Exact (Lane.Live_route None as route) ->
      (match turn ~doubts:snapshot.doubts snapshot.live_clients, snapshot.live_clients with
       | Unsettled, _ :: _ -> Error Observations_incomplete
       | Unsettled, [] | (Nobody | Theirs _), _ -> Ok {route;reason=Explicit_browser})
  | Exact (Lane.Live_route (Some _) as route) -> Ok {route;reason=Explicit_browser}
  | Automatic when bound -> Error Binding_required
  | Automatic when not (enabled snapshot.live_activity) -> Error No_available_browser
  | Automatic ->
      (match turn ~doubts:snapshot.doubts (List.filter ready snapshot.live_clients) with
       | Nobody -> Error No_available_browser
       | Unsettled -> Error Observations_incomplete
       (* A connection carries its browser's profile, whose cookies every task
          space of that browser shares. *)
       | Theirs (info, []) -> Ok {route=route_of_client info;reason=Existing_login}
       | Theirs (first, (_ :: _ as others)) -> Error (Ambiguous_browsers (List.map route_of_client (first :: others))))
let effective_missing (info : Lane.client_info) required =
  let missing=Browser_capabilities.missing_operations info.transport required in
  List.filter (fun operation -> List.mem operation missing) required
let choose ?(required_actions=[]) ~bound ~snapshot preference =
  match preference with
  | Exact _ -> choose_candidates ~bound ~snapshot preference
  | Automatic when bound || required_actions=[] -> choose_candidates ~bound ~snapshot preference
  | Automatic ->
    let missing info = effective_missing info required_actions in
    let candidates = List.map (fun info -> route_of_client info,missing info) snapshot.live_clients in
    let filtered = {snapshot with
      live_clients=List.filter (fun info -> missing info=[]) snapshot.live_clients} in
    (match choose_candidates ~bound ~snapshot:filtered preference with
     | Error No_available_browser -> Error (Required_actions_unavailable {required=required_actions;candidates})
     | (Ok _ | Error (Binding_required | Observations_incomplete | Ambiguous_browsers _ | Required_actions_unavailable _ | Unsupported_required_actions _)) as result -> result)
let require required info =
  match effective_missing info required with
  | [] -> Ok ()
  | missing -> Error (Unsupported_required_actions {route=route_of_client info;missing})
let target ~verb ~snapshot route =
  match Lane.activity_rejection_with ~activity:snapshot.live_activity (Lane.route_lane_name route) verb with
  | Some rejection -> Error (Lane.Activity_rejected rejection)
  | None -> match route with
    | Lane.Live_route (Some id) ->
      (match List.find_opt (fun (info : Lane.client_info) -> Uuidm.equal info.client_id id) snapshot.live_clients with
       | Some info -> Ok info
       | None -> Error (Lane.Selected_client_disconnected id))
    | Lane.Live_route None ->
      match of_preferred_browser snapshot.live_clients with
      | [info] -> Ok info
      | [] -> Error Lane.No_live_client
      | _ :: _ :: _ as several ->
        Error (Lane.Ambiguous_clients (List.map (fun (info : Lane.client_info) -> info.client_id) several
          |> List.sort (fun left right -> String.compare (Lane.client_id_to_string left) (Lane.client_id_to_string right))))
let bound = function
  | Lane.Page_read {tab_id;_} | Lane.Page_elements {tab_id;_} -> Option.is_some tab_id
  | Lane.Page_act (Lane.Action.Open_tab _ | Lane.Action.Control _) | Lane.Tabs_list -> false
  | Lane.Page_document _ | Lane.Page_downloads _ | Lane.Page_cookies _ | Lane.Page_network _ | Lane.Page_console _ | Lane.Page_capture _
  | Lane.Page_scene _ | Lane.Page_snapshot _ | Lane.Page_native_workflow _ | Lane.Page_interact _ | Lane.Page_goto _ | Lane.Page_act (Lane.Action.On_tab _)
  | Lane.Page_context _ -> true
