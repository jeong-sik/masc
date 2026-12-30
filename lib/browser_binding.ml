module B = Browser_lane
type t = {selected:Browser_selection.selected;connection_fields:(string * Yojson.Safe.t) list;
  transport:B.live_transport;space:B.ego_space option}
let selected t=t.selected
let connection_fields t=t.connection_fields
let transport t=t.transport
let same_connection left right = left.selected.route=right.selected.route
  && left.transport=right.transport && B.same_space_id left.space right.space
let of_client selected (info:B.client_info) = {selected=Browser_selection.bind selected info;
  connection_fields=B.live_connection_fields ~client_id:info.client_id ~browser:info.browser ~transport:info.transport ~space:info.space;
  space=info.space;transport=info.transport}
(* A lane-level command the lane answers without a client: the live lane
   itself is the browser, and the transport it reports is the ego task
   space lane it serves. *)
let of_lane selected =
  {selected;connection_fields=[B.client_id_field,`Null];
   transport=B.Ego_task_space;space=None}
let to_json t=`Assoc ["browserSelection",Browser_selection.to_json t.selected;
  "browserConnection",`Assoc t.connection_fields]
let annotate t = function
  | `Assoc fields ->
      let protected="source"::"lane"::"browserSelection"::"browserConnection"::B.connection_field_names in
      let lane=B.Lane_name.to_wire (B.route_lane_name t.selected.route) in
      `Assoc (["source",`String lane;"lane",`String lane;
        "browserSelection",Browser_selection.to_json t.selected] @ t.connection_fields
        @ List.filter (fun (key,_) -> not (List.mem key protected)) fields)
  | value -> value
