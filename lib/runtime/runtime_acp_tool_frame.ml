open Runtime_acp_protocol

(* --- Kinds --- *)

(* Which policies may admit a kind:
   - [Read_only]: [Tool_read] < ({!Tool_search}, {!Tool_think})
     ([Tool_read] additionally permits managed schema reads).
   - [Mcp]: [Tool_vendor_mcp] < [Tool_other] < [Tool_execute]
     (progressively narrower MCP authorization predicates).
   - [Restricted]: Edit/Delete/Move/Fetch/Switch_mode < Unknown.
     A native tool of these kinds is denied and effect-fenced everywhere.
     [Tool_unknown] is never admitted, so it ranks above the others: a
     conflict {!merge} marks on an [edit] frame is not lost (an MCP tool named
     by the host's tool-name field is admitted under every other kind, see
     [Runtime_acp_tool_call.kind_admits_mcp_identifier]). *)
type branch =
  | Read_only
  | Mcp
  | Restricted

let branch_of_kind = function
  | Tool_read | Tool_search | Tool_think -> Read_only
  | Tool_vendor_mcp | Tool_other | Tool_execute -> Mcp
  | Tool_edit | Tool_delete | Tool_move | Tool_fetch | Tool_switch_mode | Tool_unknown _ -> Restricted
;;

(* How strict a kind is among those of its branch. *)
let rank_in_branch = function
  | Tool_read | Tool_vendor_mcp -> 0
  | Tool_search | Tool_think | Tool_other -> 1
  | Tool_execute -> 2
  | Tool_edit | Tool_delete | Tool_move | Tool_fetch | Tool_switch_mode -> 3
  | Tool_unknown _ -> 4
;;

let is_read_only_kind = function
  | None -> false
  | Some kind ->
    (match branch_of_kind kind with
     | Read_only -> true
     | Mcp | Restricted -> false)
;;

let kind_may_wrap_mcp_call = function
  | None -> true
  | Some kind ->
    (match branch_of_kind kind with
     | Mcp -> true
     | Read_only | Restricted -> false)
;;

(* Within a branch the stricter kind wins. No policy admits a kind of
   [Read_only] and one of [Mcp] both (Read+Execute, Read+Other), so those two
   leave [Tool_unknown]. For every pair of kinds, each authorization predicate
   P then satisfies [P(merge p i) => P p && P i]. *)
let merge_kind ~prior ~incoming =
  match prior, incoming with
  | None, kind | (Some _ as kind), None -> kind
  | Some p, Some i when equal_tool_kind p i -> prior
  | Some p, Some i ->
    (match branch_of_kind p, branch_of_kind i with
     | Restricted, (Read_only | Mcp) -> prior
     | (Read_only | Mcp), Restricted -> incoming
     | Read_only, Read_only | Mcp, Mcp | Restricted, Restricted ->
       if rank_in_branch i > rank_in_branch p then incoming else prior
     | Read_only, Mcp | Mcp, Read_only ->
       Some
         (Tool_unknown
            (Printf.sprintf "conflict:%s->%s" (tool_kind_to_string p) (tool_kind_to_string i))))
;;

(* --- One frame --- *)

(* What Mistral Vibe says in [_meta.checkpoint_kind] of a tool call that stands
   for a checkpoint of its session and not for a tool. *)
type checkpoint =
  | Compaction_checkpoint
  | Other_checkpoint of string
[@@deriving eq]

let checkpoint_of_string = function
  | "compaction" -> Compaction_checkpoint
  | other -> Other_checkpoint other
;;

type t =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; checkpoint : checkpoint option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

let grok_tool_meta_key = "x.ai/tool"

(* Grok Build sends the tool's input bare on the tool_call and adds the
   input's type as [variant] on the updates and the permission frame
   ({"variant": "UseTool", "tool_name": ..., "tool_input": ...} after
   {"tool_name": ..., "tool_input": ...}). The tag names the shape and is
   not an input, so it is read off here; left in, every Grok call would
   look like two frames disagreeing on the input. *)
let without_grok_input_type = function
  | `Assoc fields -> `Assoc (List.filter (fun (key, _) -> not (String.equal key "variant")) fields)
  | input -> input
;;

let parse json =
  let text key json = String_util.option_trim (json_string_opt key json) in
  let meta = json_field "_meta" json in
  let in_meta keys = Option.bind meta (first_non_empty_json_string keys) in
  (* Grok Build names the tool in [_meta."x.ai/tool".name] on the tool_call,
     its updates and the permission frame (grok 1.0.92, 2026-11-30). *)
  let grok_meta = Option.bind meta (json_field grok_tool_meta_key) in
  let raw_input =
    match json_field "rawInput" json with
    | Some _ as input -> input
    | None -> json_field "args" json
  in
  { tool_call_id = Option.value (text "toolCallId" json) ~default:""
  ; title = text "title" json
  ; name = text "name" json
  ; kind = Option.map tool_kind_of_string (text "kind" json)
  ; meta_server_name = in_meta [ "server_name"; "serverName"; "mcp_server"; "mcpServer" ]
  ; meta_tool_name =
      (match in_meta [ "tool_name"; "toolName" ] with
       | Some _ as named -> named
       | None -> Option.bind grok_meta (first_non_empty_json_string [ "name" ]))
  ; checkpoint = Option.map checkpoint_of_string (in_meta [ "checkpoint_kind" ])
  ; raw_input =
      (if Option.is_some grok_meta
       then Option.map without_grok_input_type raw_input
       else raw_input)
  ; locations =
      List.filter_map (text "path") (Option.value (json_list_opt "locations" json) ~default:[])
  }
;;

(* --- Two frames of one call --- *)

let one_word = function
  | Some text when not (String.exists (function ' ' | '\t' | '\n' | '\r' -> true | _ -> false) text) ->
    Some text
  | Some _ | None -> None
;;

(* Both frames said it, and not the same. *)
let differ ~equal prior incoming =
  match prior, incoming with
  | Some prior, Some incoming -> not (equal prior incoming)
  | Some _, None | None, (Some _ | None) -> false
;;

let names_differ = differ ~equal:String.equal

(* An empty input is what a host sends before it has the input. *)
let input_said = function
  | None | Some (`Assoc [] | `Null) -> None
  | Some _ as input -> input
;;

let same_input a b = Yojson.Safe.equal (Yojson.Safe.sort a) (Yojson.Safe.sort b)

let names_its_tool frame = Option.is_some frame.name || Option.is_some frame.meta_tool_name

(* Whether two frames of one call disagree on which tool runs. [kind] is the
   merged one. The call then classifies as a native tool that only [Allow_all]
   admits. *)
let disagree ~kind prior incoming =
  names_differ prior.name incoming.name
  || names_differ prior.meta_server_name incoming.meta_server_name
  || names_differ prior.meta_tool_name incoming.meta_tool_name
  (* The host writes both [name] and [_meta.tool_name], and
     [Runtime_acp_tool_call.classify_tool_call] reads [_meta.tool_name] first.
     If one frame's [name] differs from another frame's [_meta.tool_name], the
     later frame would switch which tool the call is judged as. So the two
     fields conflict across frames in either order. *)
  || names_differ prior.name incoming.meta_tool_name
  || names_differ prior.meta_tool_name incoming.name
  || differ ~equal:equal_checkpoint prior.checkpoint incoming.checkpoint
  || differ ~equal:same_input (input_said prior.raw_input) (input_said incoming.raw_input)
  (* A host's tool name names an MCP call under any kind the client knows
     ([Runtime_acp_tool_call.kind_admits_mcp_identifier]), so one that arrives
     after an identifier-like title and differs from it conflicts under every
     kind. *)
  || ((not (names_its_tool prior))
      && (names_differ (one_word prior.title) incoming.name
          || names_differ (one_word prior.title) incoming.meta_tool_name))
  (* With no name in either frame the title is what names the tool, under the
     kinds that may wrap an MCP call (Antigravity's [mcp(<srv>/<tool>)] comes
     with [Tool_execute]). A title for people may change as the call goes on:
     [kimi acp 2.7.2] sends "Read" and then "Reading hello.txt". *)
  || ((not (names_its_tool prior || names_its_tool incoming))
      && kind_may_wrap_mcp_call kind
      && names_differ (one_word prior.title) (one_word incoming.title))
;;

(* What the first frame said of the call stays, and a later one fills in what
   was missing, so no later frame can weaken what policy enforces: neither a
   downgrade (Execute -> Read) nor an initial placeholder (Other ->
   Execute/Edit). [locations] are those of both. *)
let merge ~prior ~incoming =
  let first_said said_by =
    match said_by prior with
    | Some _ as said -> said
    | None -> said_by incoming
  in
  let kind = merge_kind ~prior:prior.kind ~incoming:incoming.kind in
  { tool_call_id = (if prior.tool_call_id <> "" then prior.tool_call_id else incoming.tool_call_id)
  ; title = first_said (fun frame -> frame.title)
  ; name = first_said (fun frame -> frame.name)
  ; kind =
      (if disagree ~kind prior incoming
       then merge_kind ~prior:kind ~incoming:(Some (Tool_unknown "conflict:identity"))
       else kind)
  ; meta_server_name = first_said (fun frame -> frame.meta_server_name)
  ; meta_tool_name = first_said (fun frame -> frame.meta_tool_name)
  ; checkpoint = first_said (fun frame -> frame.checkpoint)
  ; raw_input =
      (match first_said (fun frame -> input_said frame.raw_input) with
       | Some _ as input -> input
       | None -> first_said (fun frame -> frame.raw_input))
  ; locations =
      prior.locations
      @ List.filter (fun path -> not (List.mem path prior.locations)) incoming.locations
  }
;;
