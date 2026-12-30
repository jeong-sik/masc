module B = Browser_lane
module S = Browser_selection
type issue =
  | Source_unavailable of {instance_id:string; browser:B.browser; message:string}
  | Source_unreadable of {instance_id:string; browser:B.browser; message:string}
  | Source_unready of {instance_id:string; browser:B.browser; reason:Lane_addon_unready.reason; message:string}
  | Duplicate_client of {client_id:B.client_id; instances:string list}
  | Duplicate_ego_space of {browser:B.browser; space_id:int; instances:string list}
  | Ego_user_owned_space of {instance_id:string; space:string; observed_at:float}
  | Ego_space_missing of {instance_id:string; space:string; space_id:int; observed_at:float}
  | Ego_end_unconfirmed of {instance_id:string; space:string; space_id:int; observed_at:float}
let issue_to_json issue =
  let source kind instance_id message = `Assoc ["kind",`String kind;
    "instanceId",`String instance_id;"message",`String message] in
  let ended kind instance_id space space_id observed_at = `Assoc ["kind",`String kind;
    "instanceId",`String instance_id;"space",`String space;"spaceId",`Int space_id;"observedAt",`Float observed_at] in
  match issue with
  | Source_unavailable {instance_id;message;browser=_} -> source "unavailable" instance_id message
  | Source_unreadable {instance_id;message;browser=_} -> source "unreadable" instance_id message
  | Source_unready {instance_id;message;browser=_;reason=_} -> source "unready" instance_id message
  | Ego_user_owned_space {instance_id;space;observed_at} -> `Assoc ["kind",`String "ego_user_owned_space";
    "instanceId",`String instance_id;"space",`String space;"observedAt",`Float observed_at]
  | Ego_space_missing {instance_id;space;space_id;observed_at} ->
    ended "ego_space_missing" instance_id space space_id observed_at
  | Ego_end_unconfirmed {instance_id;space;space_id;observed_at} ->
    ended "ego_end_unconfirmed" instance_id space space_id observed_at
  | Duplicate_client {client_id;instances} -> `Assoc ["kind",`String "duplicate_client";
      "clientId",`String (B.client_id_to_string client_id);
      "instances",`List (List.map (fun id -> `String id) instances)]
  | Duplicate_ego_space {browser;space_id;instances} -> `Assoc ["kind",`String "duplicate_ego_space";
      "browser",`String (B.browser_name browser);
      "spaceId",`Int space_id;"instances",`List (List.map (fun id -> `String id) instances)]
let issues_to_json issues = `List (List.map issue_to_json issues)

let doubts_of_conflicts conflicts clients =
  List.filter_map (fun (client:B.client_info) ->
    if List.exists (Browser_addon_observation.conflicts_with client) conflicts then Some (client.browser,S.Settling) else None) clients
let doubt = function
  | Source_unavailable {browser;_} | Source_unreadable {browser;_} -> Some (browser,S.Unread)
  | Source_unready {browser;reason;_} -> Some (browser,S.doubt_of_unready reason)
  | Duplicate_client _ | Duplicate_ego_space _ | Ego_user_owned_space _ | Ego_space_missing _ | Ego_end_unconfirmed _ -> None

type observation = {instance_id:string; browser:B.browser; published:Browser_addon_observation.published}
type decision = Selected of S.selected | Refused of S.error | Worker_scope_required
type t = {client_rows:Yojson.Safe.t list; issues:issue list; browse:decision}
module Instance_set = Set.Make (String)
let decide snapshot = match S.choose ~bound:false ~snapshot S.Automatic with
  | Ok selected -> Selected selected | Error error -> Refused error
let breaks_completeness (issue : issue)=match issue with
  | Ego_user_owned_space _ | Ego_space_missing _ | Ego_end_unconfirmed _ -> false
  | Source_unavailable _|Source_unreadable _|Source_unready _|Duplicate_client _|Duplicate_ego_space _ -> true
let build ~observations ~issues =
  let ego_issues=List.concat_map (fun observation ->
    List.map (fun (unavailable:Browser_addon_observation.unavailable) ->
      match unavailable with
      | Browser_addon_observation.Ego_user_owned_name {space;observed_at} ->
        Ego_user_owned_space {instance_id=observation.instance_id;space;observed_at}
      | Browser_addon_observation.Ego_space_missing {space;space_id;observed_at} ->
        Ego_space_missing {instance_id=observation.instance_id;space;space_id;observed_at}
      | Browser_addon_observation.Ego_end_unconfirmed {space;space_id;observed_at} ->
        Ego_end_unconfirmed {instance_id=observation.instance_id;space;space_id;observed_at})
      observation.published.unavailable) observations in
  let pairs,issues=List.fold_left (fun (pairs,issues) observation ->
    let rec align acc clients rows = match clients,rows with
      | [],[] -> Some (List.rev acc)
      | (client:B.client_info)::clients,row::rows -> align ((observation.instance_id,client,row)::acc) clients rows
      | [],_::_ | _::_,[] -> None in
    match align [] observation.published.clients observation.published.client_rows with
    | Some rows -> List.rev_append rows pairs,issues
    | None -> pairs,Source_unreadable {instance_id=observation.instance_id;browser=observation.browser;
        message="client metadata and row inventory do not match"}::issues) ([],List.rev (ego_issues @ issues)) observations in
  let pairs=List.rev pairs and issues=List.rev issues in
  let conflicts=Browser_addon_observation.live_conflicts (List.map (fun (_,client,_) -> client) pairs) in
  let doubts=List.filter_map doubt issues @ doubts_of_conflicts conflicts (List.map (fun (_,client,_) -> client) pairs) in
  let duplicate_issues=List.map (fun conflict ->
    let instances=List.fold_left (fun owners (instance_id,client,_) ->
      if Browser_addon_observation.conflicts_with client conflict then Instance_set.add instance_id owners else owners)
      Instance_set.empty pairs |> Instance_set.elements in
    match conflict with
    | Browser_addon_observation.Duplicate_client client_id -> Duplicate_client {client_id;instances}
    | Duplicate_ego_space (browser,space_id) -> Duplicate_ego_space {browser;space_id;instances}) conflicts in
  let issues=issues @ duplicate_issues in
  let pairs=List.filter (fun (_,client,_) -> not (List.exists (Browser_addon_observation.conflicts_with client) conflicts)) pairs in
  (* An ego Space that is refused or ended is a lane fact the worker answered completely, not
     a missing observation: it stays listed as an issue and leaves no doubt
     about its browser, so a healthy client on the same worker is still
     chosen automatically. *)
  let browse=match decide {S.live_activity=B.Enabled;live_clients=List.map (fun (_,client,_) -> client) pairs;
      live_space_presence=List.concat_map (fun observation -> observation.published.space_presence) observations;doubts},observations with
    | Refused S.No_available_browser,([]|_::_::_) -> Worker_scope_required
    | ((Refused (S.No_available_browser|Binding_required|Observations_incomplete|Ambiguous_browsers _
        |Required_actions_unavailable _|Unsupported_required_actions _)|Selected _|Worker_scope_required) as value),_ -> value in
  {client_rows=List.map (fun (_,_,row) -> row) pairs;issues;browse}
let scoped_refusal message =
  `Assoc ["ok",`Bool false;"error",`Assoc ["code",`String (B.choice_case_code B.Binding_required_case);
    "message",`String message]]
let decision_to_json = function
  | Selected selected -> `Assoc ["ok",`Bool true;"data",S.to_json selected]
  | Refused error -> `Assoc ["ok",`Bool false;"error",S.error_to_json error]
  | Worker_scope_required -> scoped_refusal "Choose an observed client explicitly; this inventory spans several browser workers and none of them serves the request alone."
let to_json t =
  `Assoc ["clients",`List t.client_rows;"inventoryIssues",issues_to_json t.issues;
  "inventoryComplete",`Bool (not (List.exists breaks_completeness t.issues));
  "automatic",`Assoc ["browse",decision_to_json t.browse]]
