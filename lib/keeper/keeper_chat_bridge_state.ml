(* See [keeper_chat_bridge_state.mli]. *)

module Events = Keeper_chat_events

type occurrence = Events.tool_stream_occurrence

type call =
  { row : occurrence option
  ; tool_call_id : string option
  }

type tool =
  { occurrence : occurrence
  ; tool_call_id : string option
  ; name : string
  ; has_arguments : bool
  }

type media =
  { media_type : string
  ; chunks : Agent_core.Types.media_chunks
  ; encoded_bytes : int
  }

type non_tool =
  | Content of Events.model_content_channel option
  | Media of media
  | Broken_media

type block =
  | Tool of tool
  | Broken_tool of call
  | Native_tool of Events.native_tool
  | Ended_native_tool of Events.native_tool
  | Non_tool of non_tool

type content =
  { channel : Events.model_content_channel
  ; ended : bool
  }

type disposition =
  | Live
  | Cut
  | Poisoned

type prelude =
  { id : string
  ; model : string
  ; usage : Agent_core.Types.api_usage option
  }

module Blocks = Map.Make (Int)

type response =
  { scope : int option
  ; phase : Keeper_stream_phase.t
  ; disposition : disposition
  ; prelude : prelude option
  ; message_open : bool
  ; message_has_text : bool
  ; blocks : block Blocks.t
  ; content : content Blocks.t
  }

type finished_message =
  { scope : int
  ; had_text : bool
  }

type t =
  { generation : int
  ; response : response
  ; last_message : finished_message option
  ; finished_tools : tool list
  ; quarantined : occurrence list
  ; tools_with_result : occurrence list
  ; max_media_bytes : int
  }

type step =
  { bridge_state : t
  ; chat_events : Events.keeper_chat_event list
  }

let says bridge_state chat_events = { bridge_state; chat_events }
let silent bridge_state = says bridge_state []

(* ------------------------------------------------------------------ *)
(* Scopes *)

let unread : response =
  { scope = None
  ; phase = Keeper_stream_phase.Accepting_content
  ; disposition = Live
  ; prelude = None
  ; message_open = false
  ; message_has_text = false
  ; blocks = Blocks.empty
  ; content = Blocks.empty
  }
;;

let empty ~generation =
  { generation
  ; response = unread
  ; last_message = None
  ; finished_tools = []
  ; quarantined = []
  ; tools_with_result = []
  ; max_media_bytes = Keeper_chat_media_store.max_wire_bytes ()
  }
;;

let is_reading t ~scope = Option.equal Int.equal t.response.scope (Some scope)

let enter t ~scope =
  if is_reading t ~scope
  then t
  else { t with response = { unread with scope = Some scope } }
;;

let next_attempt t = { t with response = unread; last_message = None }

let response_id t ~scope : Events.response_identity =
  { response_generation = t.generation; response_scope = scope }
;;

let message_id t =
  Option.bind t.response.prelude (fun { id; _ } ->
    if String.equal (String.trim id) "" then None else Some id)
;;

(* ------------------------------------------------------------------ *)
(* Blocks *)

let block_at t index = Blocks.find_opt index t.response.blocks

let set_block t index block =
  { t with response = { t.response with blocks = Blocks.add index block t.response.blocks } }
;;

let occurrence_at t ~scope index : occurrence =
  { stream_scope = scope; provider_message_id = message_id t; block_index = index }
;;

let same_row (a : occurrence) (b : occurrence) =
  Int.equal a.stream_scope b.stream_scope && Int.equal a.block_index b.block_index
;;

type place =
  | Free
  | Held of block
  | After_tool of tool

let place_at t ~scope index =
  match block_at t index with
  | Some block -> Held block
  | None ->
    let row = occurrence_at t ~scope index in
    (match
       List.find_opt (fun (tool : tool) -> same_row tool.occurrence row) t.finished_tools
     with
     | Some tool -> After_tool tool
     | None -> Free)
;;

let finish_tool t index tool =
  { t with
    response = { t.response with blocks = Blocks.remove index t.response.blocks }
  ; finished_tools = tool :: t.finished_tools
  }
;;

(* ------------------------------------------------------------------ *)
(* Calls and their rows *)

let call_of_tool ({ occurrence; tool_call_id; _ } : tool) : call =
  { row = Some occurrence; tool_call_id }
;;

let call_of_native ({ occurrence; tool_call_id; _ } : Events.native_tool) : call =
  { row = Some occurrence; tool_call_id }
;;

let call_at t ~scope index =
  match place_at t ~scope index with
  | Held (Tool tool) | After_tool tool -> Some (call_of_tool tool)
  | Held (Broken_tool call) -> Some call
  | Held (Native_tool _ | Ended_native_tool _ | Non_tool _) | Free -> None
;;

let loses_row t row =
  not
    (Tool_dispatch_laws.keeps_tool_row
       (List.exists (same_row row) t.tools_with_result)
       Tool_dispatch_laws.Cut_off)
;;

let is_quarantined t (row : occurrence) =
  List.exists (same_row row) t.quarantined
  ||
  match block_at t row.block_index with
  | Some (Broken_tool { row = Some broken; _ }) -> same_row broken row
  | Some
      ( Broken_tool { row = None; _ }
      | Tool _
      | Native_tool _
      | Ended_native_tool _
      | Non_tool _ )
  | None -> false
;;

let by_row (a : tool) (b : tool) =
  match Int.compare a.occurrence.stream_scope b.occurrence.stream_scope with
  | 0 -> Int.compare a.occurrence.block_index b.occurrence.block_index
  | order -> order
;;

let tools_in_scope t =
  let open_tools =
    List.filter_map
      (fun (_, block) ->
         match block with
         | Tool tool -> Some tool
         | Broken_tool _ | Native_tool _ | Ended_native_tool _ | Non_tool _ -> None)
      (Blocks.bindings t.response.blocks)
  in
  let finished =
    List.filter
      (fun (tool : tool) ->
         Option.equal Int.equal t.response.scope (Some tool.occurrence.stream_scope))
      t.finished_tools
  in
  open_tools @ finished
  |> List.filter (fun (tool : tool) -> not (is_quarantined t tool.occurrence))
  |> List.sort_uniq by_row
;;

let tools_owed_a_result t =
  List.filter (fun (tool : tool) -> loses_row t tool.occurrence) (tools_in_scope t)
;;

(* ------------------------------------------------------------------ *)
(* Protocol errors *)

let protocol_error ?index ?tool_call_id ?event_type ?reason ?raw_bytes kind =
  Events.Agent_core_stream_protocol_error
    { kind
    ; quarantined_occurrence = None
    ; index
    ; tool_call_id
    ; event_type
    ; reason
    ; raw_bytes
    }
;;

let call_error t ({ row; tool_call_id } : call) ~index ~reason kind =
  let quarantined_occurrence =
    match row with
    | Some row when loses_row t row -> Some row
    | Some _ | None -> None
  in
  Events.Agent_core_stream_protocol_error
    { kind
    ; quarantined_occurrence
    ; index = Some index
    ; tool_call_id
    ; event_type = None
    ; reason = Some reason
    ; raw_bytes = None
    }
;;

let break_call t ~index call ~reason kind =
  says (set_block t index (Broken_tool call)) [ call_error t call ~index ~reason kind ]
;;

let outside_tools t ~scope ~index ~delta accept =
  let break call =
    break_call t ~index call
      ~reason:(Printf.sprintf "non-input %s delta arrived for a tool-use block" delta)
      Events.Tool_delta_invalid_kind
  in
  match place_at t ~scope index with
  | Held (Tool tool) | After_tool tool -> break (call_of_tool tool)
  | Held (Native_tool tool | Ended_native_tool tool) -> break (call_of_native tool)
  | Held (Broken_tool call) ->
    says t
      [ call_error t call ~index
          ~reason:
            (Printf.sprintf "non-input %s delta arrived for an invalid tool-use block" delta)
          Events.Tool_delta_invalid_kind
      ]
  | Held (Non_tool block) -> accept (Some block)
  | Free -> accept None
;;
