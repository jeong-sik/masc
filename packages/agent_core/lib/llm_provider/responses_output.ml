open Types
open Result.Syntax
module Frame = Responses_frame
module Index_map = Map.Make (Int)
module Index_set = Set.Make (Int)

type state = Openai_stream_state.openai_stream_state

type place =
  { output_index : int
  ; item_id : string option
  }

let item (state : state) output_index =
  Index_map.find_opt output_index state.responses_items
  |> Option.value ~default:Responses_item.unseen
;;

let set (state : state) output_index item =
  state.responses_items <- Index_map.add output_index item state.responses_items
;;

let refusal ~raw reason = SSEParseFailed { raw; reason }
let invalid_block_identity = refusal ~raw:"" "responses_replay:invalid_block_identity"

(* {1 What a refusal shows}

   The message for the operator is built from [raw] and then cut to 256 bytes,
   so [raw] is cut here: two long ids must not push out what says which two
   deliveries disagreed. It names the item by type, id, length and digest and
   never quotes a prompt, reasoning or ciphertext. *)

let longest_raw = 240
let ellipsis = "..."

let bounded text =
  if String.length text <= longest_raw
  then text
  else
    Agent_core_strings.utf8_prefix ~max_bytes:(longest_raw - String.length ellipsis) text
    ^ ellipsis
;;

let shown_id_bytes = 12
let shown_digest_bytes = 16

let describe output_index item =
  let json = Yojson.Safe.to_string item in
  let id =
    match Frame.string "id" item with
    | Some id when String.length id <= shown_id_bytes -> id
    | Some id -> String.sub id 0 shown_id_bytes ^ "~"
    | None -> "<none>"
  in
  bounded
    (Printf.sprintf
       "idx=%d type=%s id=%s bytes=%d sha=%s"
       output_index
       (Option.value (Frame.string "type" item) ~default:"<none>")
       id
       (String.length json)
       (String.sub (Agent_core_sha256.hex json) 0 shown_digest_bytes))
;;

(* {1 Identity} *)

let claim state { output_index; item_id } =
  let item = item state output_index in
  match item_id, item.id with
  | None, _ -> Ok ()
  | Some id, _ when Api_common.string_is_blank id -> Ok ()
  | Some _, None -> Ok (set state output_index { item with id = item_id })
  | Some id, Some held when String.equal id held -> Ok ()
  | Some id, Some held ->
    let raw =
      bounded (Printf.sprintf "idx=%d stored_id=%S incoming_id=%S" output_index held id)
    in
    Error (refusal ~raw "responses_replay:conflicting_output_item_identity")
;;

let claim_kind state output_index incoming =
  let item = item state output_index in
  match Responses_item.join_kind item.kind incoming with
  | None -> Error (refusal ~raw:"" "responses_replay:conflicting_item_kind_or_phase")
  | Some kind ->
    set state output_index { item with kind = Some kind };
    Ok kind
;;

let replay_as state output_index kind blocks =
  set state output_index { (item state output_index) with disposition = Replay (kind, blocks) }
;;

(* {1 Blocks} *)

let open_block (state : state) emit ~content_type ~tool_id =
  let index = state.next_block_index in
  state.next_block_index <- index + 1;
  emit (ContentBlockStart { index; content_type; tool_id; tool_name = None });
  index
;;

let text_block state emit output_index content_index =
  let item = item state output_index in
  match Index_map.find_opt content_index item.text_blocks with
  | Some index -> index
  | None ->
    let index = open_block state emit ~content_type:"text" ~tool_id:None in
    let text_blocks = Index_map.add content_index index item.text_blocks in
    set state output_index { item with text_blocks };
    index
;;

let thinking_block state emit output_index =
  let item = item state output_index in
  match item.thinking_block with
  | Some index -> index
  | None ->
    let index = open_block state emit ~content_type:"thinking" ~tool_id:None in
    set state output_index { item with thinking_block = Some index };
    index
;;

(* Sealed reasoning takes the place of the text shown so far, or opens a block
   of its own when none was shown. *)
let seal_reasoning state emit output_index data =
  let item = item state output_index in
  match item.thinking_block with
  | Some index ->
    emit (ContentBlockDelta { index; delta = RedactedThinkingSnapshot data })
  | None ->
    let index =
      open_block state emit ~content_type:"redacted_thinking" ~tool_id:(Some data)
    in
    set state output_index { item with thinking_block = Some index }
;;

let tool_block state emit output_index ~call_id ~name =
  let resolution, start =
    Openai_stream_state.resolve_tool_block
      state
      ~protocol:"openai_responses"
      ~wire_index:output_index
      ~provider_tool_id:call_id
      ~tool_name:name
      ~index_policy:Next_available
      ~idless_semantics:Continue_by_wire_index
  in
  Option.iter emit start;
  match resolution with
  | Tool_block_resolved { block_index; _ } -> Ok block_index
  | Tool_block_rejected refused -> Error refused
;;

let held_tool_block (state : state) output_index =
  match Hashtbl.find_opt state.tool_block_indices output_index with
  | Some (Tool_index_single index) -> Some index
  | Some (Tool_index_ambiguous _) | None -> None
;;

(* {1 Pieces of an item} *)

let text state emit place ~content_index delta =
  let+ () = claim state place in
  let index = text_block state emit place.output_index content_index in
  emit (ContentBlockDelta { index; delta })
;;

(* [incoming] describes the delivery that [apply] adds, for a refusal. *)
let add_reasoning state emit output_index ~incoming apply =
  let item = item state output_index in
  match apply item.reasoning with
  | Error reason ->
    let raw =
      bounded
        (Printf.sprintf
           "idx=%d stored{%s} incoming{%s}"
           output_index
           (Responses_reasoning_stream.describe item.reasoning)
           (incoming ()))
    in
    Error (refusal ~raw reason)
  | Ok (reasoning, (update : Responses_reasoning_stream.update)) ->
    set state output_index { item with reasoning };
    let think delta =
      let index = thinking_block state emit output_index in
      emit (ContentBlockDelta { index; delta })
    in
    (match update with
     | Unchanged -> ()
     | Append text -> think (ThinkingDelta text)
     | Replace text -> think (ThinkingSnapshot text)
     | Redact data -> seal_reasoning state emit output_index data);
    Ok ()
;;

type reasoning =
  | Piece of string
  | Whole_part of string

let reasoning state emit place ~channel ~part received =
  let output_index = place.output_index in
  let* () = claim state place in
  let* (_ : Response_replay.kind) = claim_kind state output_index Response_replay.Reasoning in
  match received with
  | None -> Ok ()
  | Some received ->
    let incoming () =
      let what, text =
        match received with
        | Piece text -> "delta", text
        | Whole_part text -> "part_done", text
      in
      Printf.sprintf "%s part=%d bytes=%d" what part (String.length text)
    in
    add_reasoning state emit output_index ~incoming (fun held ->
      match received with
      | Piece text -> Responses_reasoning_stream.delta held ~channel ~part text
      | Whole_part text -> Responses_reasoning_stream.part_done held ~channel ~part text)
;;

(* A call may be absent from the terminal array. Even complete argument
   bytes are provisional until the provider finishes the item. *)
let opening_call state output_index =
  let+ (_ : Response_replay.kind) = claim_kind state output_index Response_replay.Function_call in
  let held = item state output_index in
  match held.disposition with
  | Pending -> set state output_index { held with disposition = Open_call }
  | Open_call | Replay _ | Unfinished_call _ -> ()
;;

let open_tool state emit output_index ~kind ~call_id ~name =
  let* () =
    match kind with
    | `Function -> opening_call state output_index
    | `Custom -> Ok ()
  in
  let+ (_ : int) = tool_block state emit output_index ~call_id ~name in
  ()
;;

let tool_arguments state emit place ~call_id piece =
  let* () = claim state place in
  let* () = opening_call state place.output_index in
  let+ index = tool_block state emit place.output_index ~call_id ~name:None in
  emit (ContentBlockDelta { index; delta = InputJsonDelta piece })
;;

(* {1 Images} *)

type image =
  { base64 : string
  ; format_hint : string option
  }

let image_media_type ~raw { base64; format_hint } =
  Api_common.resolve_image_output_media_type ?format_hint ~base64_data:base64 ()
  |> Result.map_error (fun reason ->
    refusal ~raw ("responses_image_generation:" ^ reason))
;;

let image_block state emit output_index ~media_type base64 =
  let item = item state output_index in
  match item.image_block with
  | Some index -> index
  | None ->
    let index = open_block state emit ~content_type:"image" ~tool_id:None in
    set state output_index { item with image_block = Some index };
    let delta = MediaDelta { media_type; source = Base64 base64 } in
    emit (ContentBlockDelta { index; delta });
    emit (ContentBlockStop { index });
    index
;;

let image state emit ~raw output_index image =
  let* media_type = image_media_type ~raw image in
  let+ kind = claim_kind state output_index Response_replay.Image_generation in
  let index = image_block state emit output_index ~media_type image.base64 in
  replay_as state output_index kind [ index ]
;;

(* {1 Whole items} *)

(* The texts of a message, each with its place among the parts. *)
let message_texts item =
  match Yojson.Safe.Util.member "content" item with
  | `List parts ->
    List.mapi (fun content_index part -> content_index, part) parts
    |> List.filter_map (fun (content_index, part) ->
      match Frame.string "type" part, Frame.string "text" part with
      | Some ("output_text" | "text"), Some text -> Some (content_index, text)
      | (Some _ | None), (Some _ | None) -> None)
  | `String text -> [ 0, text ]
  | `Null | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> []
;;

let message_done state emit output_index item =
  let* phase =
    Response_replay.phase_of_fields (Yojson.Safe.Util.to_assoc item)
    |> Result.map_error (refusal ~raw:"")
  in
  let+ kind = claim_kind state output_index (Response_replay.Message phase) in
  let blocks =
    List.map
      (fun (content_index, text) ->
         let index = text_block state emit output_index content_index in
         emit (ContentBlockDelta { index; delta = TextSnapshot text });
         index)
      (message_texts item)
  in
  replay_as state output_index kind blocks
;;

let reasoning_done state emit output_index json =
  let* kind = claim_kind state output_index Response_replay.Reasoning in
  let* whole =
    Responses_reasoning.decode json
    |> Result.map_error (refusal ~raw:(describe output_index json))
  in
  let+ () =
    add_reasoning
      state
      emit
      output_index
      ~incoming:(fun () -> Responses_reasoning.describe whole)
      (fun held -> Responses_reasoning_stream.item held whole)
  in
  let held = item state output_index in
  replay_as state output_index kind (Option.to_list held.thinking_block)
;;

(* An id allocated here can complete an anonymous item, but cannot identify
   a different position in the provider's final array. *)
let call_id_from (origin : Openai_stream_state.tool_identity_origin) (state : state) output_index =
  let ( let* ) = Option.bind in
  let* index = held_tool_block state output_index in
  let* identity = Hashtbl.find_opt state.tool_block_identities index in
  if identity.origin = origin then Some identity.id else None
;;

(* An unfinished item need not have a complete call payload. *)
let reported_call_id json =
  match Json_util.assoc_member_opt "call_id" json with
  | Some (`String id) -> Openai_stream_state.non_blank_provider_tool_id (Some id)
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None
;;

let provider_call_id state output_index =
  match (item state output_index).disposition with
  | Unfinished_call (Some _ as id) -> id
  | Pending | Open_call | Replay _ | Unfinished_call None ->
    call_id_from Provider_supplied state output_index
;;

let with_call_id id item =
  let fields = Yojson.Safe.Util.to_assoc item in
  `Assoc (("call_id", `String id) :: List.remove_assoc "call_id" fields)
;;

let function_call_done state emit output_index ~response_cut_off json =
  let* kind = claim_kind state output_index Response_replay.Function_call in
  let held = item state output_index in
  let withdrawn =
    match held.disposition with
    | Unfinished_call _ -> true
    | Pending | Open_call | Replay _ -> false
  in
  if response_cut_off || withdrawn || not (Responses_function_call.is_complete json)
  then
    (* A done event may be the first mention of this call. Keep its provider
       identity even when there is no tool block for the terminal echo to find. *)
    (match provider_call_id state output_index, reported_call_id json with
     | Some id, Some incoming when not response_cut_off && not (String.equal id incoming) ->
       Error invalid_block_identity
     | Some id, (Some _ | None) | None, Some id ->
       Ok (set state output_index { held with disposition = Unfinished_call (Some id) })
     | None, None ->
       Ok (set state output_index { held with disposition = Unfinished_call None }))
  else (
    let call_id = Frame.nonblank "call_id" json in
    let item =
      match call_id, call_id_from Agent_core_allocated state output_index with
      | None, Some id -> with_call_id id json
      | None, None | Some _, _ -> json
    in
    let* call =
      Responses_function_call.decode item
      |> Result.map_error (fun (_ : string) ->
        refusal ~raw:"" "responses_replay:malformed_function_call")
    in
    let+ index = tool_block state emit output_index ~call_id ~name:(Some call.name) in
    emit (ContentBlockDelta { index; delta = InputJsonSnapshot call.arguments });
    replay_as state output_index kind [ index ])
;;

let image_done state emit output_index ~response_cut_off json =
  let unfinished =
    response_cut_off
    ||
    match Frame.string "status" json with
    | Some ("incomplete" | "in_progress" | "generating" | "failed") -> true
    | Some _ | None -> false
  in
  if unfinished
  then Ok ()
  else (
    match Frame.nonblank "result" json with
    | Some base64 ->
      let format_hint = Frame.string "output_format" json in
      image state emit ~raw:"" output_index { base64; format_hint }
    | None ->
      Ok
        (Option.iter
           (fun index ->
              replay_as state output_index Response_replay.Image_generation [ index ])
           (item state output_index).image_block))
;;

let take_item state emit output_index ~response_cut_off json =
  let* () = claim state { output_index; item_id = Frame.string "id" json } in
  match Frame.string "type" json with
  | Some "message" -> message_done state emit output_index json
  | Some "reasoning" -> reasoning_done state emit output_index json
  | Some "function_call" ->
    function_call_done state emit output_index ~response_cut_off json
  | Some "image_generation_call" ->
    image_done state emit output_index ~response_cut_off json
  | Some "custom_tool_call" ->
    (* Only a call whose pieces were already put together is kept. This client
       has no rule for reading the input of a custom tool from the item. *)
    Ok
      (Option.iter
         (fun index ->
            replay_as state output_index Response_replay.Function_call [ index ])
         (held_tool_block state output_index))
  | Some _ | None -> Ok ()
;;

let item_done state emit output_index json =
  take_item state emit output_index ~response_cut_off:false json
;;

(* {1 The finished response} *)

(* Repeated frames may describe one position. Distinct positions are checked
   together after the terminal array has been applied. *)
let place_of_id (state : state) id =
  Index_map.to_seq state.responses_items
  |> Seq.find_map (fun (output_index, (item : Responses_item.t)) ->
    if Option.equal String.equal item.id (Some id) then Some output_index else None)
;;

(* A sparse echo can identify a call by call_id alone. Only an identity the
   provider supplied can match it across different array positions. *)
let known_place state json =
  match Option.bind (Frame.nonblank "id" json) (place_of_id state) with
  | Some _ as place -> place
  | None ->
    (match Frame.string "type" json, reported_call_id json with
     | Some "function_call", Some id ->
       Index_map.to_seq state.responses_items
       |> Seq.find_map (fun (output_index, _) ->
         match provider_call_id state output_index with
         | Some held when String.equal held id -> Some output_index
         | Some _ | None -> None)
     | (Some _ | None), (Some _ | None) -> None)
;;

(* Events name an item's place. A terminal array may omit or reorder items.
   An item without a known identity takes the lowest unclaimed place. *)
let places state items =
  let known = List.map (known_place state) items in
  let identified = List.filter_map Fun.id known in
  let claimed = Index_set.of_list identified in
  let rec free place = if Index_set.mem place claimed then free (place + 1) else place in
  let number next = function
    | Some place -> next, place
    | None ->
      let place = free next in
      place + 1, place
  in
  (* Two entries in one terminal array cannot replace the same group. *)
  if Index_set.cardinal claimed <> List.length identified
  then Error invalid_block_identity
  else Ok (snd (List.fold_left_map number 0 known))
;;

(* The final array replaces only the groups it echoes. Other completed items
   keep their output_item.done boundaries, even if the array is empty. *)
let take_echo state emit ~response_cut_off (output_index, json) =
  let held = item state output_index in
  (match held.disposition with
   | Replay _ -> set state output_index { held with disposition = Pending }
   | Pending | Open_call | Unfinished_call _ -> ());
  Result.iter_error emit (take_item state emit output_index ~response_cut_off json)
;;

(* Blocks are numbered as items are taken, and the replay names them in that
   order. So the items are taken by place, not in the order of the array. *)
let take_items state emit ~response_cut_off items =
  match places state items with
  | Error failure -> emit failure
  | Ok indices ->
    List.combine indices items
    |> List.stable_sort (fun (left, _) (right, _) -> Int.compare left right)
    |> List.iter (take_echo state emit ~response_cut_off)
;;

let terminal_item (state : state) emit ~response_cut_off ~explicit_output
      (output_index, (item : Responses_item.t)) =
  match item.disposition with
  | Pending ->
    (* Reasoning fragments can stand alone only when output was omitted.
       With an explicit array an uncovered fragment must still fail. *)
    if explicit_output
    then None
    else
      Option.map
        (fun index -> Replay_item (Response_replay.Reasoning, [ index ]))
        item.thinking_block
  | Replay (kind, indices) -> Some (Replay_item (kind, indices))
  | Open_call | Unfinished_call _ ->
    (match Hashtbl.find_opt state.tool_block_indices output_index with
     | None -> None
     | Some (Tool_index_single index) when response_cut_off ->
       (* StreamIncomplete already withdraws every call for the whole response. *)
       Some (Replay_item (Response_replay.Function_call, [ index ]))
     | Some (Tool_index_single index) -> Some (Incomplete_function_call index)
     | Some (Tool_index_ambiguous _) ->
       emit invalid_block_identity;
       None)
;;

let response_done (state : state) emit ~response_cut_off response =
  let output =
    match Yojson.Safe.Util.member "output" response with
    | `List items -> Some items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None
  in
  Option.iter (take_items state emit ~response_cut_off) output;
  let items = Index_map.bindings state.responses_items in
  let identify (index, (entry : Responses_item.t)) =
    entry.id, provider_call_id state index
  in
  if not response_cut_off && not (Responses_item.distinct_ids ~identify items)
  then emit invalid_block_identity;
  let explicit_output = Option.is_some output in
  let terminal =
    List.filter_map (terminal_item state emit ~response_cut_off ~explicit_output) items
  in
  let needs_empty_grouping =
    List.exists
      (fun (_, (item : Responses_item.t)) ->
         match item.disposition with
         | Open_call | Unfinished_call _ -> true
         | Pending | Replay _ -> explicit_output && Option.is_some item.thinking_block)
      items
  in
  if not (List.is_empty terminal) || needs_empty_grouping
  then emit (ResponsesOutputItems terminal);
  terminal
;;
