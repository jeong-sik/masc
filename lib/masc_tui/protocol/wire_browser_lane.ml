open Json_decode_fields
open Wire_common
open Result.Syntax

let browser_lane_path = "/api/v1/dashboard/browser-lane/clients"
let browser_lane_read_path = "/api/v1/dashboard/browser-lane/read"
let browser_lane_scene_path = "/api/v1/dashboard/browser-lane/scene"
let browser_lane_screenshot_path = "/api/v1/dashboard/browser-lane/screenshot"
let browser_lane_command_path = "/api/v1/dashboard/browser-lane/command"
let browser_lane_interact_path = "/api/v1/dashboard/browser-lane/interact"

type browser_space_ref = {
  space_id : int;
  space_name : string;
}

type browser_interaction_row = {
  request_id : string;
  actor : string option;
  action : string;
  tab_id : int option;
  phase : string;
}

type browser_settled_activity = {
  work : browser_interaction_row;
  outcome : string;
}

type browser_client_row = {
  client_id : string;
  browser : string;
  version : string;
  engine_version : string;
  transport : string;
  space : browser_space_ref option;
  ownership : string option;
  presence_state : string option;
  presence_reason : string option;
  interactions : browser_interaction_row list;
  last_activities : browser_settled_activity list;
}

type browser_inventory_issue = {
  kind : string;
  instance_id : string option;
  client_id : string option;
  space : string option;
  space_id : int option;
  message : string;
}

type browser_lane_status = {
  ok : bool;
  available : bool;
  inventory_complete : bool;
  client_count : int;
  issue_count : int;
  automatic_browse_ok : bool;
  detail : string option;
  clients : browser_client_row list;
  issues : browser_inventory_issue list;
}

let decode_browser_interaction json =
  let* request_id = required_nonblank_string json "requestId" in
  let* actor = optional_nonblank_string json "actor" in
  let* action = required_nonblank_string json "action" in
  let* tab_id = optional_int_field json "tabId" in
  let* phase = required_nonblank_string json "phase" in
  Ok { request_id; actor; action; tab_id; phase }

let decode_browser_settled_activity json =
  let* work_json = required_object_field json "work" in
  let* work = decode_browser_interaction work_json in
  let* outcome = required_nonblank_string json "outcome" in
  Ok { work; outcome }

let decode_browser_client_row json =
  let* client_id = required_nonblank_string json "clientId" in
  let* browser_opt = optional_nonblank_string json "browser" in
  let* version_opt = optional_nonblank_string json "version" in
  let* engine_opt = optional_nonblank_string json "engineVersion" in
  let* transport_opt = optional_nonblank_string json "transport" in
  let* space_opt = optional_object_field json "space" in
  let* space =
    match space_opt with
    | None -> Ok None
    | Some sp ->
        let* space_id = required_int_field sp "id" in
        let* space_name = required_nonblank_string sp "name" in
        Ok (Some { space_id; space_name })
  in
  let* obs_opt = optional_object_field json "spaceObservation" in
  let* ownership_obs, space_from_obs =
    match obs_opt with
    | None -> Ok (None, None)
    | Some obs ->
        let* own = optional_nonblank_string obs "ownership" in
        let* sp_id = optional_int_field obs "spaceId" in
        let* sp_name = optional_nonblank_string obs "spaceName" in
        let sp =
          match sp_id, sp_name with
          | Some space_id, Some space_name -> Some { space_id; space_name }
          | _ -> None
        in
        Ok (own, sp)
  in
  let* ownership_top = optional_nonblank_string json "ownership" in
  let ownership =
    match ownership_obs with Some _ -> ownership_obs | None -> ownership_top
  in
  let space = match space with Some _ -> space | None -> space_from_obs in
  let* pres_opt =
    match optional_object_field json "spacePresence" with
    | Ok (Some _ as p) -> Ok p
    | Ok None -> optional_object_field json "presence"
    | Error _ as err -> err
  in
  let* presence_state, presence_reason =
    match pres_opt with
    | None -> Ok (None, None)
    | Some pres ->
        let* st = optional_nonblank_string pres "state" in
        let* reason_obj = optional_object_field pres "reason" in
        let* reason_str =
          match reason_obj with
          | None -> Ok None
          | Some ro -> (
              let* rk = optional_nonblank_string ro "kind" in
              let* rd = optional_nonblank_string ro "detail" in
              match rk, rd with
              | Some k, Some d -> Ok (Some (k ^ ": " ^ d))
              | Some k, None -> Ok (Some k)
              | None, Some d -> Ok (Some d)
              | None, None -> Ok None)
        in
        Ok (st, reason_str)
  in
  let* interactions_raw = optional_list_field json "interactions" in
  let* interactions =
    decode_list "interactions" decode_browser_interaction interactions_raw
  in
  let* settled_raw = optional_list_field json "lastActivities" in
  let* last_activities =
    decode_list "lastActivities" decode_browser_settled_activity settled_raw
  in
  Ok
    {
      client_id;
      browser = Option.value ~default:"browser" browser_opt;
      version = Option.value ~default:"" version_opt;
      engine_version = Option.value ~default:"" engine_opt;
      transport = Option.value ~default:"" transport_opt;
      space;
      ownership;
      presence_state;
      presence_reason;
      interactions;
      last_activities;
    }

let decode_browser_inventory_issue json =
  let* kind_opt = optional_nonblank_string json "kind" in
  let kind = Option.value ~default:"issue" kind_opt in
  let* instance_id = optional_nonblank_string json "instanceId" in
  let* client_id = optional_nonblank_string json "clientId" in
  let* space = optional_nonblank_string json "space" in
  let* space_id = optional_int_field json "spaceId" in
  let* msg_opt = optional_nonblank_string json "message" in
  let instances_list =
    match optional_list_field json "instances" with
    | Ok xs ->
        List.filter_map
          (function `String s when String.trim s <> "" -> Some s | _ -> None)
          xs
    | Error _ -> []
  in
  let message =
    match msg_opt with
    | Some m -> m
    | None -> (
        match kind, instance_id, space, space_id, client_id with
        | "ego_user_owned_space", Some inst, Some sp, _, _ ->
            Printf.sprintf "%s: space %s is user-owned" inst sp
        | "ego_space_missing", Some inst, Some sp, Some sid, _ ->
            Printf.sprintf "%s: space #%d (%s) is closed" inst sid sp
        | "ego_end_unconfirmed", Some inst, Some sp, Some sid, _ ->
            Printf.sprintf "%s: space #%d (%s) may be closed" inst sid sp
        | "duplicate_client", _, _, _, Some cid ->
            Printf.sprintf "duplicate client %s (%s)" cid
              (String.concat ", " instances_list)
        | "duplicate_ego_space", _, _, Some sid, _ ->
            Printf.sprintf "duplicate space #%d (%s)" sid
              (String.concat ", " instances_list)
        | _ -> (
            match instance_id with
            | Some inst -> Printf.sprintf "%s: %s" inst kind
            | None -> kind))
  in
  Ok { kind; instance_id; client_id; space; space_id; message }

let decode_browser_lane json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  if not ok then
    let* err = optional_nonblank_string body "error" in
    Ok
      {
        ok = false;
        available = false;
        inventory_complete = false;
        client_count = 0;
        issue_count = 0;
        automatic_browse_ok = false;
        detail = err;
        clients = [];
        issues = [];
      }
  else
    let* data = required_object_field body "data" in
    let* clients_raw = required_list_field data "clients" in
    let* clients = decode_list "clients" decode_browser_client_row clients_raw in
    let* issues_raw = required_list_field data "inventoryIssues" in
    let* issues =
      decode_list "inventoryIssues" decode_browser_inventory_issue issues_raw
    in
    let* inventory_complete = required_bool_field data "inventoryComplete" in
    let* automatic = required_object_field data "automatic" in
    let* browse = required_object_field automatic "browse" in
    let* automatic_browse_ok = required_bool_field browse "ok" in
    let* detail =
      if automatic_browse_ok then Ok None
      else
        match optional_object_field browse "error" with
        | Ok (Some err_obj) -> optional_nonblank_string err_obj "message"
        | Ok None -> Ok None
        | Error _ as err -> err
    in
    let client_count = List.length clients in
    Ok
      {
        ok = true;
        available = client_count > 0 || automatic_browse_ok;
        inventory_complete;
        client_count;
        issue_count = List.length issues;
        automatic_browse_ok;
        detail;
        clients;
        issues;
      }

type browser_tab_origin =
  | Tab_origin_agent
  | Tab_origin_unknown

type browser_tab_row = {
  id : int;
  title : string;
  url : string;
  active : bool;
  window_id : int option;
  opened_by : browser_tab_origin option;
  label : string option;
  dialog_present : bool;
  dialog_kind : string option;
}

type tab_coverage = All_tabs | Partial_tabs of int

type browser_tabs_response =
  | Tabs_read of {
      client_id : string;
      space_id : int option;
      tabs : browser_tab_row list;
      coverage : tab_coverage;
    }
  | Tabs_deferred
  | Tabs_refused of string option

let encode_browser_tabs_request ~client_id =
  `Assoc [ ("lane", `String "live"); ("clientId", `String client_id) ]

let decode_browser_tab_row json =
  let* id = required_int_field json "id" in
  let* title = required_string_field json "title" in
  let* url = required_string_field json "url" in
  let* active = required_bool_field json "active" in
  let* window_id = optional_int_field json "windowId" in
  let* ego_page_opt = optional_object_field json "egoPage" in
  let* opened_by, label =
    match ego_page_opt with
    | None -> Ok (None, None)
    | Some ep ->
        let* lbl = optional_nonblank_string ep "label" in
        let* ob_raw = optional_nonblank_string ep "openedBy" in
        let ob =
          match ob_raw with
          | Some "agent" -> Some Tab_origin_agent
          | Some _ -> Some Tab_origin_unknown
          | None -> None
        in
        Ok (ob, lbl)
  in
  let* dialog_opt = optional_object_field json "dialog" in
  let* dialog_present, dialog_kind =
    match dialog_opt with
    | None -> Ok (false, None)
    | Some dlg ->
        let* dk = optional_nonblank_string dlg "type" in
        Ok (true, dk)
  in
  Ok
    {
      id;
      title;
      url;
      active;
      window_id;
      opened_by;
      label;
      dialog_present;
      dialog_kind;
    }

let decode_browser_tabs_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* status = optional_nonblank_string body "status" in
  match ok, status with
  | false, Some "deferred" -> Ok Tabs_deferred
  | false, (None | Some _) ->
      let+ reason = optional_nonblank_string body "error" in
      Tabs_refused reason
  | true, Some _ -> Error "unexpected status for a completed browser tab read"
  | true, None ->
      let* data = required_object_field body "data" in
      let* client_id = required_nonblank_string data "clientId" in
      let* space_id =
        if has_field data "browserSpace" then (
          let* space = required_object_field data "browserSpace" in
          let+ id = required_int_field space "id" in
          Some id)
        else Ok None
      in
      let* tabs_raw = required_list_field data "tabs" in
      let* tabs = decode_list "tabs" decode_browser_tab_row tabs_raw in
      (* Browser_surface.project_read omits both fields for a full read.
         An explicit list of unread tabs must agree with that declaration. *)
      let* complete =
        if has_field data "complete" then required_bool_field data "complete" else Ok true
      in
      let* unavailable =
        if complete && not (has_field data "unavailableTabs") then Ok []
        else required_list_field data "unavailableTabs"
      in
      let* () =
        if complete && not (List.is_empty unavailable) then
          Error "complete browser inventory includes unavailable tabs"
        else Ok ()
      in
      let* unavailable_ids =
        decode_list "unavailableTabs" (fun row ->
          let* _ = required_string_field row "error" in
          required_int_field row "id") unavailable
      in
      let ids = List.rev_append unavailable_ids (List.map (fun (tab : browser_tab_row) -> tab.id) tabs) in
      if List.exists (fun id -> id < 0) ids
         || List.length (List.sort_uniq Int.compare ids) <> List.length ids then
        Error "invalid or repeated browser tab ID"
      else
        let coverage = if complete then All_tabs else Partial_tabs (List.length unavailable_ids) in
        Ok (Tabs_read { client_id; space_id; tabs; coverage })

type browser_scene_node_summary = {
  node_id : string;
  kind : string;
  tag : string;
  text : string;
  clickable : bool;
  editable : bool;
}

type browser_scene_snapshot = {
  document_id : string;
  tab_id : int option;
  url : string;
  title : string;
  width : float;
  height : float;
  scroll_x : float;
  scroll_y : float;
  view : string;
  truncated : bool;
  elapsed_ms : float option;
  nodes : browser_scene_node_summary list;
}

let encode_browser_scene_request ~client_id ~tab_id ~view =
  let view_s = match view with `Content -> "content" | `Regions -> "regions" in
  `Assoc
    [
      ("lane", `String "live");
      ("clientId", `String (String.trim client_id));
      ("tabId", `Int tab_id);
      ("view", `String view_s);
    ]

let decode_browser_scene_node row =
  let* node_id = required_nonblank_string row "nodeId" in
  let kind =
    match optional_nonblank_string row "kind" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "text"
  in
  let tag =
    match optional_nonblank_string row "tag" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let text =
    match optional_string_field row "text" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let clickable =
    match optional_bool_field row "clickable" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let editable =
    match optional_bool_field row "editable" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  Ok { node_id; kind; tag; text; clickable; editable }

let decode_browser_scene_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* () =
    match optional_bool_field body "ok" with
    | Ok (Some false) ->
        let msg =
          match optional_nonblank_string body "error" with
          | Ok (Some e) -> e
          | Ok None | Error _ -> "browser scene failed"
        in
        Error msg
    | Ok (Some true | None) | Error _ -> Ok ()
  in
  let data =
    match optional_object_field body "data" with
    | Ok (Some d) -> d
    | Ok None | Error _ -> body
  in
  let* document_id = required_nonblank_string data "documentId" in
  let tab_id =
    match optional_int_field data "tabId" with Ok v -> v | Error _ -> None
  in
  let url =
    match optional_string_field data "url" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let title =
    match optional_string_field data "title" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let width, height, scroll_x, scroll_y =
    match optional_object_field data "viewport" with
    | Ok (Some vp) ->
        let fl k =
          match optional_float_field vp k with
          | Ok (Some f) -> f
          | Ok None | Error _ -> 0.0
        in
        (fl "width", fl "height", fl "scrollX", fl "scrollY")
    | Ok None | Error _ -> (0.0, 0.0, 0.0, 0.0)
  in
  let view =
    match optional_nonblank_string data "view" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "content"
  in
  let truncated =
    match optional_bool_field data "truncated" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> false
  in
  let elapsed_ms =
    match optional_float_field data "elapsed_ms" with
    | Ok v -> v
    | Error _ -> None
  in
  let* raw_nodes = optional_list_field data "nodes" in
  let* nodes = decode_list "nodes" decode_browser_scene_node raw_nodes in
  Ok
    {
      document_id;
      tab_id;
      url;
      title;
      width;
      height;
      scroll_x;
      scroll_y;
      view;
      truncated;
      elapsed_ms;
      nodes;
    }

type browser_screenshot_meta = {
  tab_id : int;
  url : string;
  title : string;
  mime_type : string;
  base64_bytes : int;
  elapsed_ms : float option;
}

let encode_browser_screenshot_request ~client_id ~tab_id =
  `Assoc
    [
      ("lane", `String "live");
      ("clientId", `String (String.trim client_id));
      ("tabId", `Int tab_id);
    ]

let decode_browser_screenshot_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* () =
    match optional_bool_field body "ok" with
    | Ok (Some false) ->
        let msg =
          match optional_nonblank_string body "error" with
          | Ok (Some e) -> e
          | Ok None | Error _ -> "browser screenshot failed"
        in
        Error msg
    | Ok (Some true | None) | Error _ -> Ok ()
  in
  let data =
    match optional_object_field body "data" with
    | Ok (Some d) -> d
    | Ok None | Error _ -> body
  in
  let* tab_id = required_int_field data "tabId" in
  let url =
    match optional_string_field data "url" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let title =
    match optional_string_field data "title" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> ""
  in
  let mime_type =
    match optional_nonblank_string data "mimeType" with
    | Ok (Some s) -> s
    | Ok None | Error _ -> "image/png"
  in
  let base64_bytes =
    match optional_string_field data "data" with
    | Ok (Some s) -> String.length s
    | Ok None | Error _ -> 0
  in
  let elapsed_ms =
    match optional_float_field data "elapsed_ms" with
    | Ok v -> v
    | Error _ -> None
  in
  Ok { tab_id; url; title; mime_type; base64_bytes; elapsed_ms }

let encode_browser_interact_request ~client_id ~tab_id ?expected_url ~action
    ?selector ?text ?x ?y () =
  let base =
    [
      ("lane", `String "live");
      ("clientId", `String (String.trim client_id));
      ("tabId", `Int tab_id);
      ("action", `String (String.trim action));
    ]
  in
  let opt =
    (match expected_url with
    | Some u when not (String.equal (String.trim u) "") ->
        [ ("expectedUrl", `String (String.trim u)) ]
    | Some _ | None -> [])
    @ (match selector with
      | Some s when not (String.equal (String.trim s) "") ->
          [ ("selector", `String (String.trim s)) ]
      | Some _ | None -> [])
    @ (match text with Some t -> [ ("text", `String t) ] | None -> [])
    @ (match x with Some v -> [ ("x", `Int v) ] | None -> [])
    @ match y with Some v -> [ ("y", `Int v) ] | None -> []
  in
  `Assoc (base @ opt)

type browser_op_receipt = {
  ok : bool;
  summary : string;
  data_json : Yojson.Safe.t option;
  error : string option;
}

let decode_browser_op_receipt json =
  let* _, body = unwrap_v2_or_raw json in
  let outer_ok =
    match optional_bool_field body "ok" with
    | Ok (Some b) -> b
    | Ok None | Error _ -> true
  in
  let outer_error =
    match optional_nonblank_string body "error" with
    | Ok v -> v
    | Error _ -> None
  in
  let data_json =
    if has_field body "data" then
      match member "data" body with `Null -> None | v -> Some v
    else Some body
  in
  let inner_is_error, inner_error_text =
    match data_json with
    | Some (`Assoc _ as d) -> (
        match optional_bool_field d "isError" with
        | Ok (Some true) ->
            let txt =
              match optional_list_field d "content" with
              | Ok (first :: _) -> (
                  match optional_nonblank_string first "text" with
                  | Ok (Some s) -> Some s
                  | Ok None | Error _ -> Some "tool error")
              | Ok [] | Error _ -> Some "tool error"
            in
            (true, txt)
        | Ok (Some false) | Ok None | Error _ -> (false, None))
    | Some _ | None -> (false, None)
  in
  let ok = outer_ok && not inner_is_error in
  let error =
    match outer_error with
    | Some _ as e -> e
    | None -> inner_error_text
  in
  let summary =
    match error with
    | Some e -> "error: " ^ e
    | None -> (
        match data_json with
        | Some d ->
            let s = Yojson.Safe.to_string d in
            if String.length s > 180 then
              let cut = Masc_tui_core.Text_util.clamp_utf8_cursor s 180 in
              String.sub s 0 cut ^ "…"
            else s
        | None -> if ok then "ok" else "failed")
  in
  Ok { ok; summary; data_json; error }
