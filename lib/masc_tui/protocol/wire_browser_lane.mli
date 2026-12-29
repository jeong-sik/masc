(** Browser lane wire codecs: its clients, tabs, scenes, screenshots, and commands. *)

val browser_lane_path : string

val browser_lane_read_path : string

val browser_lane_scene_path : string

val browser_lane_screenshot_path : string

val browser_lane_command_path : string

val browser_lane_interact_path : string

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

val decode_browser_lane : Yojson.Safe.t -> (browser_lane_status, string) result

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

(** [Partial_tabs n] counts the unread entries reported by the connector.
    A partial read can contain no usable rows. *)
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

val encode_browser_tabs_request : client_id:string -> Yojson.Safe.t

(** The live endpoint omits both completeness fields on a full read.
    A partial inventory explicitly supplies its unread entries. *)
val decode_browser_tabs_response :
  Yojson.Safe.t -> (browser_tabs_response, string) result

type 'a browser_view =
  | View_read of 'a
  | View_deferred
  | View_refused of string option

type browser_target = {
  target_client : string;
  target_space : int option;
  target_tab : int;
}

type node_kind =
  | Text
  | Raster
  | Region
  | Control of { clickable : bool; editable : bool; disabled : bool }

type browser_scene_node_summary = {
  node_id : string;
  kind : node_kind;
  tag : string;
  text : string;
}

type browser_scene_snapshot = {
  document_id : string;
  target : browser_target;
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

val encode_browser_scene_request :
  client_id:string -> tab_id:int -> view:[ `Content | `Regions ] -> Yojson.Safe.t

val decode_browser_scene_response :
  client_id:string -> tab_id:int -> view:[ `Content | `Regions ] ->
  Yojson.Safe.t -> (browser_scene_snapshot browser_view, string) result

type browser_screenshot_meta = {
  target : browser_target;
  url : string;
  title : string;
  mime_type : string;
  image_bytes : int;
  elapsed_ms : float option;
}

val encode_browser_screenshot_request :
  client_id:string -> tab_id:int -> Yojson.Safe.t

(** Check the requested tab, declared type, Base64, PNG dimensions and chunks.
    [image_bytes] measures the decoded payload. *)
val decode_browser_screenshot_response :
  client_id:string -> tab_id:int -> Yojson.Safe.t -> (browser_screenshot_meta browser_view, string) result

val encode_browser_interact_request :
  client_id:string ->
  tab_id:int ->
  ?expected_url:string ->
  action:string ->
  ?selector:string ->
  ?text:string ->
  ?x:int ->
  ?y:int ->
  unit ->
  Yojson.Safe.t

type browser_operation =
  | Command
  | Interaction of {
      client_id : string;
      tab_id : int;
      action : string;
      expected_url : string option;
    }

type browser_op_receipt =
  | Command_completed
  | Interaction_completed of browser_target
  | Operation_deferred
  | Operation_failed of string

(** A command needs the browser's answer inside the MCP result. An
    interaction needs a receipt for its own client, tab and action. *)
val decode_browser_op_receipt :
  request:browser_operation -> Yojson.Safe.t -> (browser_op_receipt, string) result
