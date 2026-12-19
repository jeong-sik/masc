(** See [keeper_model_input_demotion.mli] for the contract. *)

type occurrence = int * int

let compare_occurrence (m1, b1) (m2, b2) =
  let c = Int.compare m1 m2 in
  if c <> 0 then c else Int.compare b1 b2

module Occurrences = Map.Make (struct
  type t = occurrence
  let compare = compare_occurrence
end)

type completed_arguments =
  (Agent_core.Types.content_block * string) Occurrences.t

let prepend_argument_messages ~prefix arguments =
  let offset = List.length prefix in
  Occurrences.fold (fun (message_index, block_index) value shifted ->
    Occurrences.add (message_index + offset, block_index) value shifted)
    arguments Occurrences.empty
;;

let protect_argument_prefix ~through_message arguments =
  Occurrences.filter (fun (message_index, _) _ -> message_index > through_message) arguments

type argument_binding_error =
  | Invalid_argument_seed of Keeper_transcript_unit.structural_error
  | Argument_seed_prefix_mismatch of Keeper_replay_prefix.prefix_mismatch
  | Argument_replay_prefix_mismatch of Keeper_replay_prefix.restore_error
  | Argument_occurrence_mismatch

let tool_uses (message : Agent_core.Types.message) =
  List.mapi (fun index block -> index, block) message.content
  |> List.filter (fun (_, block) ->
    match block with
    | Agent_core.Types.ToolUse _ -> true
    | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
    | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
    | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
    | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> false)
;;

let bind_completed_arguments ~completed_before ~seed ~replay_prefix messages =
  let open Result.Syntax in
  (* A cycle can span more than one atom when ordinary Assistant messages
     occur between its ToolUse and final ToolResult. Restrict the source
     before partitioning: an opener below the boundary is insufficient. *)
  let labelled_seed, _ = Runtime_model_input_tail_window.annotate seed in
  let rec completed_prefix = function
    | [] -> []
    | (message, Runtime_model_input_tail_window.Pinned) :: rest ->
      message :: completed_prefix rest
    | (message, Runtime_model_input_tail_window.Atom index) :: rest
        when index < completed_before -> message :: completed_prefix rest
    | (_, Runtime_model_input_tail_window.Atom _) :: _ -> []
  in
  let* partition =
    Keeper_transcript_unit.partition ~quarantine:true (completed_prefix labelled_seed)
    |> Result.map_error (fun error -> Invalid_argument_seed error)
  in
  let closed =
    List.concat_map Keeper_transcript_unit.messages_of_closed_unit partition.closed_prefix
  in
  let* canonical =
    Keeper_replay_prefix.restore_messages replay_prefix messages
    |> Result.map_error (fun error -> Argument_replay_prefix_mismatch error)
  in
  let* _suffix =
    Keeper_replay_prefix.split ~prefix:closed canonical
    |> Result.map_error (fun error -> Argument_seed_prefix_mismatch error)
  in
  let labelled, _ = Runtime_model_input_tail_window.annotate closed in
  let rec bind_blocks message_index arguments expected actual =
    match expected, actual with
    | [], [] -> Ok arguments
    | (_, source) :: expected, (block_index, target) :: actual when source = target ->
      let arguments =
        match target with
        | Agent_core.Types.ToolUse { input; _ } ->
          (match Tool_output.normalized_artifact_ref_of_json input with
           | Tool_output.Not_normalized_artifact_ref ->
             Occurrences.add (message_index, block_index)
               (target, Llm_provider.Compact_json.to_string input) arguments
           | Tool_output.Invalid_normalized_artifact_ref _
           | Tool_output.Decoded_normalized_artifact_ref _ -> arguments)
        | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
        | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
        | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
        | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> arguments
      in
      bind_blocks message_index arguments expected actual
    | [], _ :: _ | _ :: _, [] | _ :: _, _ :: _ ->
      Error Argument_occurrence_mismatch
  in
  let rec bind_messages message_index arguments labelled actual =
    match labelled, actual with
    | [], _ -> Ok arguments
    | _ :: _, [] -> Error Argument_occurrence_mismatch
    | (source, label) :: rest, target :: actual ->
      let* arguments =
        match label with
        | Runtime_model_input_tail_window.Pinned -> Ok arguments
        | Runtime_model_input_tail_window.Atom index ->
          if index < completed_before
          then bind_blocks message_index arguments (tool_uses source) (tool_uses target)
          else Ok arguments
      in
      bind_messages (message_index + 1) arguments rest actual
  in
  bind_messages 0 Occurrences.empty labelled messages
;;

let atom_within_demote_before demote_before atom_index =
  match demote_before with
  | None -> true
  | Some limit -> atom_index < limit
;;

let bind_closed_arguments_in_messages ?demote_before messages =
  let open Result.Syntax in
  let* partition = Keeper_transcript_unit.partition ~quarantine:true messages in
  let closed =
    List.concat_map Keeper_transcript_unit.messages_of_closed_unit partition.closed_prefix
  in
  let closed_count = List.length closed in
  let labelled, _ = Runtime_model_input_tail_window.annotate messages in
  let rec bind_messages message_index arguments = function
    | [] -> Ok arguments
    | _ when message_index >= closed_count -> Ok arguments
    | (message, label) :: rest ->
      let arguments =
        match label with
        | Runtime_model_input_tail_window.Pinned -> arguments
        | Runtime_model_input_tail_window.Atom atom_index
          when not (atom_within_demote_before demote_before atom_index) -> arguments
        | Runtime_model_input_tail_window.Atom _ ->
          List.fold_left
            (fun acc (block_index, block) ->
               match block with
               | Agent_core.Types.ToolUse { input; _ } ->
                 (match Tool_output.normalized_artifact_ref_of_json input with
                  | Tool_output.Not_normalized_artifact_ref ->
                    Occurrences.add (message_index, block_index)
                      (block, Llm_provider.Compact_json.to_string input) acc
                  | Tool_output.Invalid_normalized_artifact_ref _
                  | Tool_output.Decoded_normalized_artifact_ref _ -> acc)
               | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
               | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
               | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _
               | Agent_core.Types.Image _ | Agent_core.Types.Document _
               | Agent_core.Types.Audio _ -> acc)
            arguments
            (tool_uses message)
      in
      bind_messages (message_index + 1) arguments rest
  in
  bind_messages 0 Occurrences.empty labelled
;;

let preview_head_bytes = 256
let preview_tail_bytes = 256
let preview_overhead_slack_bytes = 64

let deterministic_head_tail_preview text =
  let len = String.length text in
  if len <= preview_head_bytes + preview_tail_bytes + preview_overhead_slack_bytes
  then text
  else
    let head = String_util.utf8_prefix ~max_bytes:preview_head_bytes text in
    let tail = String_util.utf8_suffix ~max_bytes:preview_tail_bytes text in
    let omitted = len - String.length head - String.length tail in
    if omitted <= 0
    then text
    else (
      let candidate =
        Printf.sprintf "%s\n... [%d bytes omitted] ...\n%s" head omitted tail
      in
      if String.length candidate < len then candidate else text)
;;

let is_truncated_tool_input_preview = function
  | `Assoc fields -> List.mem_assoc "_truncated_tool_input_bytes" fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> false
;;

let is_plain_text_body text =
  match Tool_output.decode_from_agent_core text with
  | Tool_output.Not_marker -> true
  | Tool_output.Decoded _ | Tool_output.Invalid_marker _ -> false
;;

let preview_fallback_block (block : Agent_core.Types.content_block) =
  match block with
  | Agent_core.Types.ToolResult ({ content; content_blocks; _ } as fields) ->
    let content_changed = ref false in
    let next_content =
      if is_plain_text_body content
      then (
        let candidate = deterministic_head_tail_preview content in
        if candidate <> content then content_changed := true;
        candidate)
      else content
    in
    let next_blocks =
      Option.map
        (List.map (fun (inner : Agent_core.Types.content_block) ->
           match inner with
           | Agent_core.Types.Text text when is_plain_text_body text ->
             let candidate = deterministic_head_tail_preview text in
             if candidate <> text
             then (
               content_changed := true;
               Agent_core.Types.Text candidate)
             else inner
           | Agent_core.Types.Text _
           | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
           | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
           | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _
           | Agent_core.Types.Image _ | Agent_core.Types.Document _
           | Agent_core.Types.Audio _ -> inner))
        content_blocks
    in
    if !content_changed
    then
      Agent_core.Types.ToolResult
        { fields with content = next_content; content_blocks = next_blocks }
    else block
  | Agent_core.Types.ToolUse ({ input; _ } as fields) ->
    if is_truncated_tool_input_preview input
    then block
    else (
      match Tool_output.normalized_artifact_ref_of_json input with
      | Tool_output.Not_normalized_artifact_ref ->
        let raw = Llm_provider.Compact_json.to_string input in
        let preview = deterministic_head_tail_preview raw in
        if String.length preview < String.length raw
        then
          Agent_core.Types.ToolUse
            { fields with
              input =
                `Assoc
                  [ "_truncated_tool_input_bytes", `Int (String.length raw)
                  ; "preview", `String preview
                  ]
            }
        else block
      | Tool_output.Invalid_normalized_artifact_ref _
      | Tool_output.Decoded_normalized_artifact_ref _ -> block)
  | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
  | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
  | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
  | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> block
;;

let preview_fallback_closed_tool_bodies ?demote_before ~measure_message_bytes messages =
  match Keeper_transcript_unit.partition ~quarantine:true messages with
  | Error _ -> messages, false
  | Ok partition ->
    let closed_count =
      List.fold_left
        (fun acc unit -> acc + List.length (Keeper_transcript_unit.messages_of_closed_unit unit))
        0
        partition.closed_prefix
    in
    if closed_count <= 0
    then messages, false
    else (
      let labelled, _ = Runtime_model_input_tail_window.annotate messages in
      let changed = ref false in
      let rewritten =
        List.mapi
          (fun index ((message : Agent_core.Types.message), label) ->
             if index >= closed_count
             then message
             else
               match label with
               | Runtime_model_input_tail_window.Pinned -> message
               | Runtime_model_input_tail_window.Atom atom_index
                 when not (atom_within_demote_before demote_before atom_index) -> message
               | Runtime_model_input_tail_window.Atom _ ->
                 let candidate =
                   { message with content = List.map preview_fallback_block message.content }
                 in
                 if measure_message_bytes candidate < measure_message_bytes message
                 then (
                   changed := true;
                   candidate)
                 else message)
          labelled
      in
      if !changed then rewritten, true else messages, false)
;;

(* Where one stored body sits in its block. A [ToolResult] has its [content],
   and one whose [content_blocks] is [Some] also has each [Text] block, named
   by its index among the blocks. Which of them reaches the wire depends on the
   provider encoder, so every one is a body of its own. *)
type payload_kind =
  | Result_body
  | Result_text_block of int
  | Call_arguments

let payload_mime = function
  | Result_body | Result_text_block _ -> "text/plain"
  | Call_arguments -> "application/json"
;;

let compare_payload_kind left right =
  match left, right with
  | Result_body, Result_body | Call_arguments, Call_arguments -> 0
  | Result_text_block left, Result_text_block right -> Int.compare left right
  | Result_body, (Result_text_block _ | Call_arguments)
  | Result_text_block _, Call_arguments -> -1
  | Result_text_block _, Result_body
  | Call_arguments, (Result_body | Result_text_block _) -> 1
;;

(* One body: the block it belongs to and its place in that block. A result
   has one slot for [content] and one for each demoted [Text] block. *)
type slot = occurrence * payload_kind

module Slots = Map.Make (struct
  type t = slot

  let compare (left_occurrence, left_kind) (right_occurrence, right_kind) =
    let c = compare_occurrence left_occurrence right_occurrence in
    if c <> 0 then c else compare_payload_kind left_kind right_kind
end)

type pending =
  { occurrence : occurrence
  ; original : Agent_core.Types.content_block
  ; placeholder : Agent_core.Types.content_block
  ; placeholder_sha256 : string
  ; bytes : string
  ; kind : payload_kind
  }

type plan_result =
  { messages : Agent_core.Types.message list
  ; pending : pending list
  }

type materialize_outcome =
  { messages : Agent_core.Types.message list
  ; reverted : int
  }

(* [Invalid_marker] is marker-shaped text that failed to parse; storing it
   would give a corrupt payload a permanent content address, so it is left
   untouched and stays visible. *)
let demotable_text text =
  match Tool_output.decode_from_agent_core text with
  | Tool_output.Not_marker -> true
  | Tool_output.Decoded _ | Tool_output.Invalid_marker _ -> false
;;

(* The [Text] blocks of a result's [content_blocks], each with its index. A
   result's blocks hold text and media only: every producer builds them from
   MCP text, image and audio content or from a built-in tool's text and image,
   so no [ToolResult] nests inside one. *)
let inner_texts blocks =
  List.concat
    (List.mapi
       (fun index (inner : Agent_core.Types.content_block) ->
          match inner with
          | Agent_core.Types.Text text -> [ index, text ]
          | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
          | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
          | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
          | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> [])
       blocks)
;;

(* The text one result carries on one lane: [content], or with [Some] the
   longer of [content] and the sum of its [Text] blocks. [min_bytes] checks
   the whole result, as it checks a result whose blocks are [None], so a
   result whose text is split over small blocks is as large as its sum. *)
let result_text_bytes ~content texts =
  max (String.length content)
    (List.fold_left (fun sum (_index, text) -> sum + String.length text) 0 texts)
;;

(* The text bodies of a block that some provider encoder serializes: a
   result's [content], and with [Some] each of its [Text] blocks. Which of
   them a given provider sends is the lane's measure to say ([plan]). Each is
   a candidate once the result reaches [min_bytes]. An image, document or
   audio block has no marker form and keeps its place. *)
let demotable_bodies ~min_bytes (block : Agent_core.Types.content_block) =
  match block with
  | Agent_core.Types.ToolResult { content; content_blocks; _ } ->
    let texts = Option.fold ~none:[] ~some:inner_texts content_blocks in
    if result_text_bytes ~content texts < min_bytes
    then []
    else
      (if demotable_text content then [ Result_body, content ] else [])
      @ List.filter_map
          (fun (index, text) ->
             if demotable_text text then Some (Result_text_block index, text) else None)
          texts
  | Agent_core.Types.Text _
  | Agent_core.Types.Thinking _
  | Agent_core.Types.ReasoningDetails _
  | Agent_core.Types.RedactedThinking _
  | Agent_core.Types.ToolUse _
  | Agent_core.Types.ToolReference _
  | Agent_core.Types.Image _
  | Agent_core.Types.Document _
  | Agent_core.Types.Audio _ -> []
;;

(* The block with its [index]-th tool-result block replaced; [None] when the
   block has no such slot. *)
let with_result_block index replacement (block : Agent_core.Types.content_block) =
  match block with
  | Agent_core.Types.ToolResult ({ content_blocks = Some blocks; _ } as fields)
    when index < List.length blocks ->
    Some
      (Agent_core.Types.ToolResult
         { fields with
           content_blocks =
             Some (List.mapi (fun at inner -> if Int.equal at index then replacement else inner) blocks)
         })
  | Agent_core.Types.ToolResult { content_blocks = Some _ | None; _ }
  | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
  | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
  | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
  | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None
;;

(* The block with its tool-result [content] replaced; [None] when the block
   is not a tool result. *)
let with_result_content content (block : Agent_core.Types.content_block) =
  match block with
  | Agent_core.Types.ToolResult fields -> Some (Agent_core.Types.ToolResult { fields with content })
  | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
  | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
  | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
  | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None
;;

(* The block with the slot [kind] names holding [reference]; [None] when the
   block has no such slot. [plan] names only slots it read from the same
   block. *)
let with_reference kind (block : Agent_core.Types.content_block) reference =
  let marker () = Tool_output.encode_for_agent_core (Tool_output.Stored reference) in
  match kind with
  | Result_body -> with_result_content (marker ()) block
  | Result_text_block index -> with_result_block index (Agent_core.Types.Text (marker ())) block
  | Call_arguments ->
    (match block with
     | Agent_core.Types.ToolUse fields ->
       Some
         (Agent_core.Types.ToolUse
            { fields with input = Tool_output.normalized_artifact_ref_to_json reference })
     | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
     | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
     | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
     | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None)
;;

(* A result's marker carries a short preview, its first 200 B. The blob
   store's own preview holds up to 4 KiB of head and tail, so a marker
   carrying it is no smaller than a result under that bound, and no result
   of that size left the request (#55296).

   A result of an ended turn is one the model received whole in the turn
   that produced it: the preview says which result it was and the address
   reads it again. The age-out RFC measured how often it is read again with
   this preview (1.32% of aged markers, 2026-11-08..10). The one resend that
   answers a size refusal also sends as markers the results of the refused
   request, which the model has not read; it does so for the request to fit,
   and their first 200 B is what the model has of them until it reads the
   address.

   200 B is the preview these markers had until #54361. With it a marker is
   at most about 1,730 B on a lane that escapes it twice (a preview of quote
   characters: the marker's quoting doubles each byte and each JSON encoder
   doubles it again), below the 2,048 B the request assembly demotes from. *)
let result_marker_preview_max_bytes = 200

let result_marker_preview bytes =
  Tool_blob_store.make_head_preview ~max_bytes:result_marker_preview_max_bytes bytes
;;

(* Call arguments keep the blob store's preview, as they have since #54361.
   [plan] replaces the bound arguments of a message together, when the
   message is shorter with the references than without. A message of one
   call therefore keeps an argument the preview holds whole; a message of
   several calls replaces a small argument beside a large one. A short
   preview makes the references win for arguments of a few hundred bytes, so
   a request holds many more [_blob] inputs. While requests held 19 to 108
   of them each (2026-11-17..21), models sent the reference as the input of
   a new call 32 to 1,433 times a day; at 0.6 and 0.9 per request it was 9
   and 13 calls a day (2026-11-23, 24), and at 0.1 to 0.2 none
   (2026-11-25..27). #55372 decides whether arguments are replaced at
   all. *)
let demoted_preview kind bytes =
  match kind with
  | Result_body | Result_text_block _ -> result_marker_preview bytes
  | Call_arguments -> Tool_blob_store.make_preview bytes
;;

(* The plan measures this reference and [materialize] writes the stored one
   with the same preview, so the marker sent is the size that was measured.
   Fixed width hex digits give the planned reference the real address's wire
   size. *)
let planned_reference ~kind ~sha256 ~bytes =
  Tool_output.make_artifact_ref ~sha256 ~bytes:(String.length bytes)
    ~preview:(demoted_preview kind bytes)
    ~mime:(payload_mime kind)
  |> Result.to_option
;;

(* Whether a marker in one body made the lane's request smaller. A body the
   lane does not send leaves its bytes equal, and a marker longer than the
   body once the lane has escaped both makes them grow; neither is kept. A
   measure the lane refused keeps nothing. *)
let shrinks_on_the_wire ~before ~after =
  match before, after with
  | Some before, Some after -> after < before
  | Some (_ : int), None | None, (Some _ | None) -> false
;;

type lane =
  | Provider of (Agent_core.Types.message -> int option)
  | Official_start

(* The official context encodes an input as the JSON stored by the binding.
   A valid UTF-8 input up to [preview_max] keeps its byte length when the
   preview sanitizes control characters. Quoting that preview alone costs
   more than the raw input. Skip a message only if the argument group cannot
   shrink and no result can contribute savings to the same message. *)
let arguments_fit_previews arguments message_index blocks =
  let rec loop index found = function
    | [] -> found
    | Agent_core.Types.ToolResult _ :: _ -> false
    | (ToolUse _ as block) :: rest ->
      (match Occurrences.find_opt (message_index, index) arguments with
       | Some (original, bytes) when original == block ->
         String.length bytes <= Tool_blob_store.preview_max
         && String.is_valid_utf_8 bytes
         && loop (index + 1) true rest
       | Some _ | None -> loop (index + 1) found rest)
    | (Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
      | ToolReference _ | Image _ | Document _ | Audio _) :: rest ->
      loop (index + 1) found rest
  in
  loop 0 false blocks
;;

(* In the canonical envelope a plain ToolResult changes just one JSON
   string. Even without inspecting escapes the old body costs its length
   plus two quotes. When blocks are present they hide that string, so keep
   the normal wire comparison, even for [Some []]. *)
let plain_result_shrinks ~(message : Agent_core.Types.message) ~body
    (candidate : Agent_core.Types.content_block) =
  match candidate with
  | ToolResult { content; content_blocks = None; json; _ } ->
    (* With several blocks, keep the individual check if a JSON field
       could fail. Deferring it could report a later block's error first.
       With one block the final measurement validates that same envelope. *)
    let can_defer =
      match message.content with
      | [ _ ] -> true
      | [] | _ :: _ :: _ -> Option.is_none json && message.metadata = []
    in
    can_defer && Llm_provider.Compact_json.byte_length (`String content) < String.length body + 2
  | ToolResult { content_blocks = Some _; _ }
  | ToolUse _ | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
  | ToolReference _ | Image _ | Document _ | Audio _ -> false
;;

let smaller_wire_size lane ~message ~wire_bytes ~before ~body candidate =
  match lane with
  | Official_start when plain_result_shrinks ~message ~body candidate ->
    Some (lazy (wire_bytes candidate))
  | Official_start | Provider _ ->
    let before = Lazy.force before in
    let after = wire_bytes candidate in
    if shrinks_on_the_wire ~before ~after then Some (Lazy.from_val after) else None
;;

let shorter_message lane ~measure ~staged message candidate =
  let result_only entry =
    match entry.kind with
    | Result_body | Result_text_block _ -> true
    | Call_arguments -> false
  in
  match lane with
  | Official_start when List.for_all result_only staged ->
    (* Every staged result shortened the same encoding. Its blocks compose
       additively. Still measure the retained message for validation and the
       capacity cut. Arguments, if any, must win as a group. *)
    ignore (measure candidate : int);
    true
  | Official_start | Provider _ -> measure candidate < measure message
;;

let plan_with lane ?(completed_arguments = Occurrences.empty) ?(min_result_bytes = 0)
    ~measure_message_bytes ~sent_from ~demote_before messages =
  let measure_wire_bytes =
    match lane with
    | Provider measure -> measure
    | Official_start -> fun message -> Some (measure_message_bytes message)
  in
  let labelled, _atom_count = Runtime_model_input_tail_window.annotate messages in
  if demote_before <= sent_from && Occurrences.is_empty completed_arguments
  then { messages; pending = [] }
  else (
    let pending = ref [] in
    let changed = ref false in
    let rewritten =
      List.mapi
        (fun message_index ((message : Agent_core.Types.message), label) ->
           let unsent, aged =
             match label with
             | Runtime_model_input_tail_window.Pinned -> false, false
             | Runtime_model_input_tail_window.Atom index ->
               index < sent_from, sent_from <= index && index < demote_before
           in
           if unsent || (not aged && Occurrences.is_empty completed_arguments) then message
           else if
             match lane with
             | Provider _ -> false
             | Official_start ->
               arguments_fit_previews completed_arguments message_index message.content
           then (
             (* Measure the retained input once. This still validates unrelated
                JSON fields and warms the capacity cut's measurement cache. *)
             ignore (measure_message_bytes message : int);
             message)
           else (
             (* Per-message staging: the candidate and the entries it would add
                are decided together, so a candidate that is rejected leaves no
                pending entry behind. *)
             let staged = ref [] in
             let content =
               List.mapi
                 (fun block_index block ->
                    let payloads =
                      match Occurrences.find_opt (message_index, block_index) completed_arguments with
                      | Some (original, bytes) when original == block -> [ Call_arguments, bytes ]
                      | Some _ | None ->
                        if aged then demotable_bodies ~min_bytes:min_result_bytes block else []
                    in
                    (* A bounded, distinct lookup token for this plan, not a
                       content address. All digest hex digits encode with
                       equal width. A [Text] block's token opens with [f],
                       which a whole block's never does, so the two never
                       share a token. Physical block identity remains the
                       authority when materializing the token. *)
                    let placeholder_sha256 = function
                      | Result_body | Call_arguments ->
                        Printf.sprintf "%032x%032x" message_index block_index
                      | Result_text_block index ->
                        Printf.sprintf "f%021x%021x%021x" message_index block_index index
                    in
                    (* A result body is kept as a marker only when the lane's
                       request for this block alone shrinks with it, each body
                       measured on top of the ones already kept: the lane
                       decides which bodies it sends and how often it escapes
                       them. Arguments are the whole input and keep the
                       per-message comparison alone. *)
                    let wire_bytes candidate =
                      measure_wire_bytes { message with content = [ candidate ] }
                    in
                    let placeholder, _wire, planned =
                      List.fold_left
                        (fun ((current, wire, planned) as unchanged) (kind, body) ->
                           let token = placeholder_sha256 kind in
                           match
                             Option.bind
                               (planned_reference ~kind ~sha256:token ~bytes:body)
                               (with_reference kind current)
                           with
                           | None -> unchanged
                           | Some candidate ->
                             (match kind with
                              | Call_arguments -> candidate, wire, (kind, body, token) :: planned
                              | Result_body | Result_text_block _ ->
                                match
                                  smaller_wire_size lane ~message ~wire_bytes ~before:wire ~body candidate
                                with
                                | None -> unchanged
                                | Some after -> candidate, after, (kind, body, token) :: planned))
                        (block, lazy (wire_bytes block), [])
                        payloads
                    in
                    match planned with
                    | [] -> block
                    | _ :: _ ->
                      staged :=
                        List.rev_append
                          (List.rev_map
                             (fun (kind, body, token) ->
                                { occurrence = message_index, block_index
                                ; original = block; placeholder; placeholder_sha256 = token
                                ; bytes = body; kind })
                             planned)
                          !staged;
                      placeholder)
                 message.content
             in
             if !staged = []
             then message
             else (
               let candidate = { message with content } in
               if shorter_message lane ~measure:measure_message_bytes ~staged:!staged message candidate
               then (
                 changed := true;
                 pending := List.rev_append !staged !pending;
                 candidate)
               else message)))
        labelled
    in
    if !changed
    then { messages = rewritten; pending = List.rev !pending }
    else { messages; pending = [] })
;;

let plan ?completed_arguments ?min_result_bytes ~measure_message_bytes ~measure_wire_bytes
    ~sent_from ~demote_before messages =
  plan_with (Provider measure_wire_bytes) ?completed_arguments ?min_result_bytes
    ~measure_message_bytes ~sent_from ~demote_before messages
;;

let plan_official_start ?completed_arguments ~min_result_bytes ~measure_message_bytes
    ~demote_before messages =
  plan_with Official_start ?completed_arguments ~min_result_bytes
    ~measure_message_bytes ~sent_from:0 ~demote_before messages
;;

(* Positions keep memo lookup independent of body size and of how often a
   provider reuses a tool ID. The original immutable block guards each hit:
   a rewritten prefix at the same position must be addressed again. *)
type memo_entry =
  { original : Agent_core.Types.content_block
  ; address : Tool_blob_store.addressed
  }

type address_memo = (slot, memo_entry) Hashtbl.t

let create_address_memo () = Hashtbl.create 64

module Sha256_map = Map.Make (String)

(* The entries whose placeholder is this exact block. A result carries one
   placeholder marker per demoted body, its [content] and each demoted [Text]
   block, so it has one entry per body; a call has at most one. *)
let pending_lookup pending =
    let placeholders =
      List.fold_left
        (fun acc (entry : pending) ->
           let prior =
             match Sha256_map.find_opt entry.placeholder_sha256 acc with
             | Some entries -> entries
             | None -> []
           in
           Sha256_map.add entry.placeholder_sha256 (entry :: prior) acc)
        Sha256_map.empty
        pending
    in
    let marker_reference text =
      match Tool_output.decode_from_agent_core text with
      | Tool_output.Not_marker | Tool_output.Invalid_marker _ -> None
      | Tool_output.Decoded reference -> Some reference
    in
    let planned_entries (block : Agent_core.Types.content_block) =
      let references =
        match block with
        | Agent_core.Types.ToolResult { content; content_blocks; _ } ->
          let inner_references =
            match content_blocks with
            | None -> []
            | Some blocks ->
              List.filter_map
                (fun (inner : Agent_core.Types.content_block) ->
                   match inner with
                   | Agent_core.Types.Text text -> marker_reference text
                   | Agent_core.Types.Thinking _ | Agent_core.Types.ReasoningDetails _
                   | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ToolUse _
                   | Agent_core.Types.ToolResult _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _
                   | Agent_core.Types.Document _ | Agent_core.Types.Audio _ -> None)
                blocks
          in
          Option.to_list (marker_reference content) @ inner_references
        | Agent_core.Types.ToolUse { input; _ } ->
          (match Tool_output.normalized_artifact_ref_of_json input with
           | Tool_output.Not_normalized_artifact_ref
           | Tool_output.Invalid_normalized_artifact_ref _ -> []
           | Tool_output.Decoded_normalized_artifact_ref reference -> [ reference ])
        | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
        | Agent_core.Types.RedactedThinking _ | Agent_core.Types.ReasoningDetails _
        | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _ | Agent_core.Types.Document _
        | Agent_core.Types.Audio _ -> []
      in
      List.concat_map
        (fun reference ->
           match Sha256_map.find_opt reference.Tool_output.sha256 placeholders with
           | Some entries ->
             List.filter (fun (entry : pending) -> block == entry.placeholder) entries
           | None -> [])
        references
    in
    planned_entries
;;

(* Outcomes are kept per block: every entry of one block shares its
   occurrence, original and placeholder, and the materialized block holds all
   of its slots at once. *)
type materialized_replay =
  (Agent_core.Types.content_block * Agent_core.Types.content_block) Occurrences.t

let capture_materialized ~pending ~before ~after =
  let lookup = pending_lookup pending in
  let rec blocks outcomes before after =
    match before, after with
    | [], [] -> Some outcomes
    | block :: before, replacement :: after ->
      (match lookup block with
       | entry :: _ ->
         blocks (Occurrences.add entry.occurrence (entry.original, replacement) outcomes) before after
       | [] -> if block = replacement then blocks outcomes before after else None)
    | [], _ :: _ | _ :: _, [] -> None
  in
  let rec messages outcomes before after =
    match before, after with
    | [], [] -> Some outcomes
    | (original : Agent_core.Types.message) :: before,
      (materialized : Agent_core.Types.message) :: after ->
      if original.role <> materialized.role || original.name <> materialized.name
         || original.tool_call_id <> materialized.tool_call_id
         || original.metadata <> materialized.metadata then None
      else Option.bind (blocks outcomes original.content materialized.content)
        (fun outcomes -> messages outcomes before after)
    | [], _ :: _ | _ :: _, [] -> None
  in
  messages Occurrences.empty before after
;;

let replay_materialized captured ~pending messages =
  let lookup = pending_lookup pending in
  List.map (fun (message : Agent_core.Types.message) ->
    let content = List.map (fun block ->
      match lookup block with
      | [] -> block
      | entry :: _ ->
        (match Option.bind captured (Occurrences.find_opt entry.occurrence) with
         | Some (original, replacement) when original == entry.original -> replacement
         | Some _ | None -> entry.original)) message.content in
    {message with content}) messages
;;

let materialize ~store ~addresses ~pending messages =
  if pending = []
  then { messages; reverted = 0 }
  else (
    let planned_entries = pending_lookup pending in
    let slot_of (entry : pending) = entry.occurrence, entry.kind in
    let address_of (entry : pending) =
      match Hashtbl.find_opt addresses (slot_of entry) with
      | Some memo when memo.original == entry.original -> Some memo.address
      | Some _ | None -> None
    in
    (* Only retained placeholders need addressing. The queue is keyed by
       slot, so even repeated IDs with equal previews stay independent, and
       so do the [Text] blocks of one result.
       Hashing stays in the CPU pool; writes remain on the owning fiber. *)
    let queued =
      List.fold_left
        (fun acc (message : Agent_core.Types.message) ->
           List.fold_left
             (fun acc block ->
                List.fold_left
                  (fun acc entry ->
                     match address_of entry with
                     | Some _ -> acc
                     | None -> Slots.add (slot_of entry) entry acc)
                  acc
                  (planned_entries block))
             acc
             message.content)
        Slots.empty
        messages
    in
    List.iter
      (fun (slot, memo) -> Hashtbl.replace addresses slot memo)
      (match Slots.fold (fun _ entry acc -> entry :: acc) queued [] with
       | [] -> []
       | _ :: _ as to_address ->
         Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
           List.map
             (fun (entry : pending) ->
                slot_of entry,
                { original = entry.original
                ; address = Tool_blob_store.address store ~bytes:entry.bytes ~mime:(payload_mime entry.kind)
                })
             to_address));
    (* A placeholder's block is built again from its original, with a real
       marker in each slot whose body was written. A slot whose write failed
       is never touched, so it keeps the original body and the result's other
       slots keep the markers that were written. [plan] read every slot from
       this same original, so a slot it cannot find again is a broken plan. *)
    let reverted = ref 0 in
    let written (entry : pending) current reference =
      match with_reference entry.kind current reference with
      | Some block -> block
      | None ->
        invalid_arg
          "Keeper_model_input_demotion.materialize: a planned slot is not in its original block"
    in
    let messages =
      List.map
        (fun (message : Agent_core.Types.message) ->
           let content =
             List.map
               (fun block ->
                  match planned_entries block with
                  | [] -> block
                  | (first : pending) :: _ as entries ->
                    List.fold_left
                      (fun current (entry : pending) ->
                         match address_of entry with
                         | None ->
                           incr reverted;
                           current
                         | Some address ->
                           (match Tool_blob_store.put_addressed address with
                            | Tool_output.Stored stored ->
                              (* The store answers with its own preview. The
                                 marker carries the one the plan measured. *)
                              written
                                entry
                                current
                                (Tool_output.with_preview
                                   stored
                                   (demoted_preview entry.kind entry.bytes))
                            | exception Sys_error _ ->
                              incr reverted;
                              current))
                      first.original
                      entries)
               message.content
           in
           { message with content })
        messages
    in
    { messages; reverted = !reverted })
;;
