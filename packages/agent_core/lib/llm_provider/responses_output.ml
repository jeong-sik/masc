open Types
open Result.Syntax
module Blocks = Block_events
module Calls = Stream_tool_calls
module Frame = Responses_frame
module State = Openai_stream_state
module Index_map = Map.Make (Int)
module Index_set = Set.Make (Int)

type place =
  { output_index : int
  ; item_id : string option
  }

let item output_index (t : State.t) =
  Index_map.find_opt output_index t.response_items
  |> Option.value ~default:Responses_item.unseen
;;

let set output_index item (t : State.t) =
  { t with response_items = Index_map.add output_index item t.response_items }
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

let claim { output_index; item_id } t =
  let item = item output_index t in
  match item_id, item.id with
  | None, _ -> Ok t
  | Some id, _ when Api_common.string_is_blank id -> Ok t
  | Some _, None -> Ok (set output_index { item with id = item_id } t)
  | Some id, Some held when String.equal id held -> Ok t
  | Some id, Some held ->
    let raw =
      bounded (Printf.sprintf "idx=%d stored_id=%S incoming_id=%S" output_index held id)
    in
    Error (refusal ~raw "responses_replay:conflicting_output_item_identity")
;;

let claim_kind output_index incoming t =
  let item = item output_index t in
  match Responses_item.join_kind item.kind incoming with
  | None -> Error (refusal ~raw:"" "responses_replay:conflicting_item_kind_or_phase")
  | Some kind -> Ok (set output_index { item with kind = Some kind } t, kind)
;;

let replay_as output_index kind blocks t =
  set output_index { (item output_index t) with disposition = Replay (kind, blocks) } t
;;

(* {1 Blocks} *)

let open_block ?tool_id ~content_type (t : State.t) =
  let blocks, index = Blocks.open_block ?tool_id ~content_type t.blocks in
  { t with blocks }, index
;;

let delta index delta = State.with_blocks (Blocks.delta index delta)

let text_block output_index content_index t =
  let item = item output_index t in
  match Index_map.find_opt content_index item.text_blocks with
  | Some index -> t, index
  | None ->
    let t, index = open_block ~content_type:"text" t in
    let text_blocks = Index_map.add content_index index item.text_blocks in
    set output_index { item with text_blocks } t, index
;;

let think output_index piece t =
  let item = item output_index t in
  match item.thinking_block with
  | Some index -> delta index piece t
  | None ->
    let t, index = open_block ~content_type:"thinking" t in
    set output_index { item with thinking_block = Some index } t |> delta index piece
;;

(* Sealed reasoning takes the place of the text shown so far, or opens a block
   of its own when none was shown. *)
let seal_reasoning output_index sealed t =
  let item = item output_index t in
  match item.thinking_block with
  | Some index -> delta index (RedactedThinkingSnapshot sealed) t
  | None ->
    let t, index = open_block ~tool_id:sealed ~content_type:"redacted_thinking" t in
    set output_index { item with thinking_block = Some index } t
;;

let tool_call output_index ~call_id ~name (t : State.t) =
  let+ blocks, call =
    Blocks.tool_call
      ~protocol:"openai_responses"
      ~wire_index:output_index
      ~id:call_id
      ~name
      ~unnamed:Continues_its_index
      t.blocks
  in
  { t with blocks }, call
;;

let held_calls output_index (t : State.t) =
  Calls.calls_at ~wire_index:output_index (Blocks.tool_calls t.blocks)
;;

(* The call of an item, unless its events named more than one. *)
let held_call output_index t =
  match held_calls output_index t with
  | [ call ] -> Some call
  | [] | _ :: _ :: _ -> None
;;

(* {1 Pieces of an item} *)

let text place ~content_index piece t =
  let+ t = claim place t in
  let t, index = text_block place.output_index content_index t in
  delta index piece t
;;

(* [incoming] describes the delivery that [apply] adds, for a refusal. *)
let add_reasoning output_index ~incoming apply t =
  let item = item output_index t in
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
    let t = set output_index { item with reasoning } t in
    Ok
      (match update with
       | Unchanged -> t
       | Append text -> think output_index (ThinkingDelta text) t
       | Replace text -> think output_index (ThinkingSnapshot text) t
       | Redact sealed -> seal_reasoning output_index sealed t)
;;

type reasoning =
  | Piece of string
  | Whole_part of string

let reasoning place ~channel ~part received t =
  let output_index = place.output_index in
  let* t = claim place t in
  let* t, (_ : Response_replay.kind) = claim_kind output_index Response_replay.Reasoning t in
  match received with
  | None -> Ok t
  | Some received ->
    let incoming () =
      let what, text =
        match received with
        | Piece text -> "delta", text
        | Whole_part text -> "part_done", text
      in
      Printf.sprintf "%s part=%d bytes=%d" what part (String.length text)
    in
    let apply held =
      match received with
      | Piece text -> Responses_reasoning_stream.delta held ~channel ~part text
      | Whole_part text -> Responses_reasoning_stream.part_done held ~channel ~part text
    in
    add_reasoning output_index ~incoming apply t
;;

(* A call may be absent from the terminal array. Even complete argument
   bytes are provisional until the provider finishes the item. *)
let opening_call output_index t =
  let+ t, (_ : Response_replay.kind) =
    claim_kind output_index Response_replay.Function_call t
  in
  let held = item output_index t in
  match held.disposition with
  | Pending -> set output_index { held with disposition = Open_call } t
  | Open_call | Replay _ | Unfinished_call _ -> t
;;

let open_tool place ~kind ~call_id ~name t =
  let* t = claim place t in
  let* t =
    match kind with
    | `Function -> opening_call place.output_index t
    | `Custom -> Ok t
  in
  let+ t, (_ : Calls.call) = tool_call place.output_index ~call_id ~name t in
  t
;;

let tool_arguments place ~call_id piece t =
  let* t = claim place t in
  let* t = opening_call place.output_index t in
  let+ t, call = tool_call place.output_index ~call_id ~name:None t in
  delta call.block_index (InputJsonDelta piece) t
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

let image_block output_index ~media_type base64 (t : State.t) =
  let item = item output_index t in
  match item.image_block with
  | Some index -> t, index
  | None ->
    let piece = MediaDelta { media_type; source = Base64 base64 } in
    let blocks, index = Blocks.add_block ~content_type:"image" piece t.blocks in
    let t = { t with blocks = Blocks.stop index blocks } in
    set output_index { item with image_block = Some index } t, index
;;

let image ~raw output_index image t =
  let* media_type = image_media_type ~raw image in
  let+ t, kind = claim_kind output_index Response_replay.Image_generation t in
  let t, index = image_block output_index ~media_type image.base64 t in
  replay_as output_index kind [ index ] t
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

let message_done output_index json t =
  let* phase =
    Response_replay.phase_of_fields (Yojson.Safe.Util.to_assoc json)
    |> Result.map_error (refusal ~raw:"")
  in
  let+ t, kind = claim_kind output_index (Response_replay.Message phase) t in
  let show t (content_index, text) =
    let t, index = text_block output_index content_index t in
    delta index (TextSnapshot text) t, index
  in
  let t, blocks = List.fold_left_map show t (message_texts json) in
  replay_as output_index kind blocks t
;;

let reasoning_done output_index json t =
  let* t, kind = claim_kind output_index Response_replay.Reasoning t in
  let* whole =
    Responses_reasoning.decode json
    |> Result.map_error (refusal ~raw:(describe output_index json))
  in
  let+ t =
    add_reasoning
      output_index
      ~incoming:(fun () -> Responses_reasoning.describe whole)
      (fun held -> Responses_reasoning_stream.item held whole)
      t
  in
  let held = item output_index t in
  replay_as output_index kind (Option.to_list held.thinking_block) t
;;

(* An unfinished item need not have a complete call payload. *)
let reported_call_id json =
  match Json_util.assoc_member_opt "call_id" json with
  | Some (`String id) when not (Api_common.string_is_blank id) -> Some id
  | Some _ | None -> None
;;

let provider_call_id output_index t =
  match (item output_index t).disposition, held_call output_index t with
  | Unfinished_call (Some id), _ -> Some id
  | ( (Pending | Open_call | Replay _ | Unfinished_call None)
    , Some { id; origin = Provider_supplied; _ } ) -> Some id
  | ( (Pending | Open_call | Replay _ | Unfinished_call None)
    , (Some { origin = Agent_core_allocated; _ } | None) ) -> None
;;

let is_withdrawn output_index t =
  match (item output_index t).disposition with
  | Unfinished_call _ -> true
  | Pending | Open_call | Replay _ -> false
;;

(* A done event may be the first mention of this call. Keep its provider
   identity even when there is no tool block for the terminal echo to find. *)
let withdraw_call output_index ~response_cut_off json t =
  let call_id =
    match provider_call_id output_index t, reported_call_id json with
    | Some held, Some reported when not (response_cut_off || String.equal held reported) ->
      Error invalid_block_identity
    | (Some _ as held), (Some _ | None) -> Ok held
    | None, reported -> Ok reported
  in
  let+ call_id = call_id in
  set output_index { (item output_index t) with disposition = Unfinished_call call_id } t
;;

let with_call_id id item =
  let fields = Yojson.Safe.Util.to_assoc item in
  `Assoc (("call_id", `String id) :: List.remove_assoc "call_id" fields)
;;

(* A finished call may name no id, as its events may have named none. Then it
   goes by the id that this client gave it. That id completes the item, but
   cannot tell where the item is in the provider's final array. *)
let named_call output_index json t =
  let call_id = Frame.nonblank "call_id" json in
  match call_id, held_call output_index t with
  | None, Some { id; origin = Agent_core_allocated; _ } -> None, with_call_id id json
  | None, (Some { origin = Provider_supplied; _ } | None) | Some _, _ -> call_id, json
;;

let function_call_done output_index ~response_cut_off json t =
  let* t, kind = claim_kind output_index Response_replay.Function_call t in
  if response_cut_off
     || is_withdrawn output_index t
     || not (Responses_function_call.is_complete json)
  then withdraw_call output_index ~response_cut_off json t
  else (
    let call_id, json = named_call output_index json t in
    let* whole =
      Responses_function_call.decode json
      |> Result.map_error (fun (_ : string) ->
        refusal ~raw:"" "responses_replay:malformed_function_call")
    in
    let+ t, call = tool_call output_index ~call_id ~name:(Some whole.name) t in
    delta call.block_index (InputJsonSnapshot whole.arguments) t
    |> replay_as output_index kind [ call.block_index ])
;;

let image_done output_index ~response_cut_off json t =
  let unfinished =
    response_cut_off
    ||
    match Frame.string "status" json with
    | Some ("incomplete" | "in_progress" | "generating" | "failed") -> true
    | Some _ | None -> false
  in
  if unfinished
  then Ok t
  else (
    match Frame.nonblank "result" json, (item output_index t).image_block with
    | Some base64, _ ->
      let format_hint = Frame.string "output_format" json in
      image ~raw:"" output_index { base64; format_hint } t
    | None, Some index ->
      Ok (replay_as output_index Response_replay.Image_generation [ index ] t)
    | None, None -> Ok t)
;;

(* Only a call whose pieces were already put together is kept. This client has
   no rule for reading the input of a custom tool from the item. *)
let custom_call_done output_index t =
  match held_call output_index t with
  | None -> t
  | Some call ->
    replay_as output_index Response_replay.Function_call [ call.block_index ] t
;;

let take_item output_index ~response_cut_off json t =
  let* t = claim { output_index; item_id = Frame.string "id" json } t in
  match Frame.string "type" json with
  | Some "message" -> message_done output_index json t
  | Some "reasoning" -> reasoning_done output_index json t
  | Some "function_call" -> function_call_done output_index ~response_cut_off json t
  | Some "image_generation_call" -> image_done output_index ~response_cut_off json t
  | Some "custom_tool_call" -> Ok (custom_call_done output_index t)
  | Some _ | None -> Ok t
;;

let item_done output_index json = take_item output_index ~response_cut_off:false json

(* {1 The finished response} *)

(* Repeated frames may describe one position. Distinct positions are checked
   together after the terminal array has been applied. *)
let place_where matches (t : State.t) =
  Index_map.to_seq t.response_items
  |> Seq.find_map (fun (output_index, item) ->
    if matches output_index item then Some output_index else None)
;;

let place_of_id id =
  place_where (fun _ (item : Responses_item.t) ->
    Option.equal String.equal item.id (Some id))
;;

let place_of_call id t =
  place_where
    (fun output_index _ ->
       Option.equal String.equal (provider_call_id output_index t) (Some id))
    t
;;

(* A sparse echo can identify a call by call_id alone. Only an identity the
   provider supplied can match it across different array positions. *)
let known_place t json =
  match Option.bind (Frame.nonblank "id" json) (fun id -> place_of_id id t) with
  | Some _ as place -> place
  | None ->
    (match Frame.string "type" json, reported_call_id json with
     | Some "function_call", Some id -> place_of_call id t
     | (Some _ | None), (Some _ | None) -> None)
;;

(* Events name an item's place. A terminal array may omit or reorder items.
   An item without a known identity takes the lowest unclaimed place. Two
   entries in one terminal array cannot replace the same group. *)
let places t items =
  let known = List.map (known_place t) items in
  let identified = List.filter_map Fun.id known in
  let claimed = Index_set.of_list identified in
  let rec free place = if Index_set.mem place claimed then free (place + 1) else place in
  let number next = function
    | Some place -> next, place
    | None ->
      let place = free next in
      place + 1, place
  in
  if Index_set.cardinal claimed <> List.length identified
  then Error invalid_block_identity
  else Ok (snd (List.fold_left_map number 0 known))
;;

(* The final array replaces only the groups it echoes. Other completed items
   keep their output_item.done boundaries, even if the array is empty. *)
let take_echo ~response_cut_off (output_index, json) t =
  let held = item output_index t in
  let t =
    match held.disposition with
    | Replay _ -> set output_index { held with disposition = Pending } t
    | Pending | Open_call | Unfinished_call _ -> t
  in
  take_item output_index ~response_cut_off json t
;;

(* Blocks are numbered as items are taken, and the replay names them in that
   order. So the items are taken by place, not in the order of the array. *)
let take_items ~response_cut_off items t =
  let* places = places t items in
  let placed =
    List.combine places items
    |> List.stable_sort (fun (left, _) (right, _) -> Int.compare left right)
  in
  State.each (take_echo ~response_cut_off) placed t
;;

let check_identities t items =
  let identify (output_index, (item : Responses_item.t)) =
    item.id, provider_call_id output_index t
  in
  if Responses_item.distinct_ids ~identify items
  then Ok ()
  else Error invalid_block_identity
;;

(* What the finished response says of an item, or [None]. *)
let terminal_item t ~response_cut_off ~explicit_output
      (output_index, (item : Responses_item.t)) =
  match item.disposition with
  | Pending when explicit_output -> Ok None
  | Pending ->
    (* Reasoning fragments can stand alone only when output was omitted.
       With an explicit array an uncovered fragment must still fail. *)
    let alone index = Replay_item (Response_replay.Reasoning, [ index ]) in
    Ok (Option.map alone item.thinking_block)
  | Replay (kind, indices) -> Ok (Some (Replay_item (kind, indices)))
  | Open_call | Unfinished_call _ ->
    (match held_calls output_index t with
     | [] -> Ok None
     | [ call ] when response_cut_off ->
       (* StreamIncomplete already withdraws every call for the whole response. *)
       Ok (Some (Replay_item (Response_replay.Function_call, [ call.block_index ])))
     | [ call ] -> Ok (Some (Incomplete_function_call call.block_index))
     | _ :: _ :: _ -> Error invalid_block_identity)
;;

(* An empty list still says that the provider grouped its items, and that a
   call or a reasoning block it left out belongs to none of them. *)
let leaves_out ~explicit_output (_, (item : Responses_item.t)) =
  match item.disposition with
  | Open_call | Unfinished_call _ -> true
  | Pending | Replay _ -> explicit_output && Option.is_some item.thinking_block
;;

let response_done ~response_cut_off response t =
  let output =
    match Yojson.Safe.Util.member "output" response with
    | `List items -> Some items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> None
  in
  let explicit_output = Option.is_some output in
  let* t =
    match output with
    | Some items -> take_items ~response_cut_off items t
    | None -> Ok t
  in
  let items = Index_map.bindings t.response_items in
  let* () = if response_cut_off then Ok () else check_identities t items in
  let+ terminal =
    Masc_result_list.map (terminal_item t ~response_cut_off ~explicit_output) items
  in
  let terminal = List.filter_map Fun.id terminal in
  let t =
    if List.is_empty terminal && not (List.exists (leaves_out ~explicit_output) items)
    then t
    else State.emit (ResponsesOutputItems terminal) t
  in
  t, terminal
;;
