open Types
module Calls = Stream_tool_calls

type channel =
  | Inline_text
  | Inline_thinking

type inline =
  { split : Inline_reasoning_split.t
  ; open_block : (channel * int) option
  ; blocks_rev : int list
  ; raw_rev : string list option  (** [None] when the content is not sent back *)
  }

type t =
  { next : int
  ; text : int option
  ; thinking : int option
  ; reasoning_details : int option
  ; inline : inline option
  ; tool_calls : Calls.t
  ; events_rev : sse_event list
  }

let create ~inline_reasoning ~preserve_inline_content =
  let inline =
    if inline_reasoning
    then
      Some
        { split = Inline_reasoning_split.start
        ; open_block = None
        ; blocks_rev = []
        ; raw_rev = (if preserve_inline_content then Some [] else None)
        }
    else None
  in
  { next = 0
  ; text = None
  ; thinking = None
  ; reasoning_details = None
  ; inline
  ; tool_calls = Calls.empty
  ; events_rev = []
  }
;;

let tool_calls t = t.tool_calls

(* {1 Events} *)

let emit event t = { t with events_rev = event :: t.events_rev }
let has_events t = not (List.is_empty t.events_rev)
let take_events t = List.rev t.events_rev, { t with events_rev = [] }

(* {1 Blocks of their own} *)

let start ~content_type ~tool_id ~tool_name t =
  let index = t.next in
  ( emit
      (ContentBlockStart { index; content_type; tool_id; tool_name })
      { t with next = index + 1 }
  , index )
;;

let open_block ?tool_id ~content_type t = start ~content_type ~tool_id ~tool_name:None t
let delta index delta = emit (ContentBlockDelta { index; delta })
let stop index = emit (ContentBlockStop { index })

let add_block ~content_type piece t =
  let t, index = open_block ~content_type t in
  delta index piece t, index
;;

(* {1 The running text and reasoning} *)

let text piece t =
  match t.text with
  | Some index -> delta index (TextDelta piece) t
  | None ->
    let t, index = add_block ~content_type:"text" (TextDelta piece) t in
    { t with text = Some index }
;;

let thinking piece t =
  match t.thinking with
  | Some index -> delta index (ThinkingDelta piece) t
  | None ->
    let t, index = add_block ~content_type:"thinking" (ThinkingDelta piece) t in
    { t with thinking = Some index }
;;

let reasoning_details piece t =
  match t.reasoning_details with
  | Some index -> delta index piece t
  | None ->
    let t, index = add_block ~content_type:"reasoning_details" piece t in
    { t with reasoning_details = Some index }
;;

let end_text t = { t with text = None }
let end_thinking t = { t with thinking = None }

(* {1 Reasoning inside the content} *)

(* A segment goes on with the block of its channel. A change of channel stops
   the block and opens another. *)
let inline_segment (inline, t) (segment : Inline_reasoning_split.segment) =
  let channel, content_type, piece =
    match segment with
    | Text text -> Inline_text, "text", TextDelta text
    | Reasoning text -> Inline_thinking, "thinking", ThinkingDelta text
  in
  match inline.open_block with
  | Some (open_channel, index) when open_channel = channel -> inline, delta index piece t
  | (Some _ | None) as other ->
    let t = Option.fold other ~none:t ~some:(fun (_, index) -> stop index t) in
    let t, index = add_block ~content_type piece t in
    ( { inline with
        open_block = Some (channel, index)
      ; blocks_rev = index :: inline.blocks_rev
      }
    , t )
;;

let inline_segments inline (split, segments) t =
  let inline, t = List.fold_left inline_segment ({ inline with split }, t) segments in
  { t with inline = Some inline }
;;

let content piece t =
  match t.inline with
  | None -> if String.equal piece "" then t else text piece t
  | Some inline ->
    let raw_rev = Option.map (fun raw_rev -> piece :: raw_rev) inline.raw_rev in
    inline_segments
      { inline with raw_rev }
      (Inline_reasoning_split.feed inline.split piece)
      t
;;

(* {1 Tool calls} *)

let tool_call ?carrier ~protocol ~wire_index ~id ~name ~unnamed t =
  let id =
    match id with
    | Some id when not (Api_common.string_is_blank id) -> Some id
    | Some _ | None -> None
  in
  match Calls.find t.tool_calls ~wire_index ~id ~unnamed with
  | Error reason ->
    let raw = Printf.sprintf "%s tool_call index %d" protocol wire_index in
    Error (SSEParseFailed { raw; reason })
  | Ok (Some call) -> Ok (t, call)
  | Ok None ->
    let id, origin =
      match id with
      | Some id -> id, Calls.Provider_supplied
      | None -> Api_common.fresh_tool_use_id (), Calls.Agent_core_allocated
    in
    let t =
      Option.fold carrier ~none:t ~some:(fun sealed ->
        fst (open_block ~tool_id:(sealed id) ~content_type:"redacted_thinking" t))
    in
    let t, block_index =
      start ~content_type:"tool_use" ~tool_id:(Some id) ~tool_name:name t
    in
    let call : Calls.call = { block_index; wire_index; id; origin } in
    Ok ({ t with tool_calls = Calls.add call t.tool_calls }, call)
;;

let tool_arguments (call : Calls.call) (arguments : Openai_wire.tool_call_arguments option) t =
  match arguments with
  | None | Some (Args_fragment "" | Args_complete "") -> t
  | Some (Args_fragment piece) -> delta call.block_index (InputJsonDelta piece) t
  | Some (Args_complete whole) -> delta call.block_index (InputJsonSnapshot whole) t
;;

(* {1 The end} *)

let release_held_content t =
  match t.inline with
  | None -> t
  | Some inline -> inline_segments inline (Inline_reasoning_split.flush inline.split) t
;;

let open_blocks t =
  let inline =
    Option.bind t.inline (fun inline -> Option.map snd inline.open_block)
  in
  List.filter_map Fun.id [ t.thinking; t.text; t.reasoning_details; inline ]
  @ Calls.block_indices t.tool_calls
  |> List.sort_uniq Int.compare
;;

let finish t =
  let t = release_held_content t in
  List.fold_left (fun t index -> stop index t) t (open_blocks t)
;;

let replay_inline_content t =
  match t.inline with
  | Some { raw_rev = Some (_ :: _ as raw_rev); blocks_rev; _ } ->
    let raw_content = String.concat "" (List.rev raw_rev) in
    let block_indices = List.rev blocks_rev in
    emit (InlineContentReplay { raw_content; block_indices }) t
  | Some { raw_rev = Some [] | None; _ } | None -> t
;;
