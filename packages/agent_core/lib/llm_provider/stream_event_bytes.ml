(* What a record costs beside the text it holds. *)
let delta_overhead = 32
let block_overhead = 64
let reasoning_detail_overhead = 64
let index_list_overhead = 32
let index_bytes = 16

let add = Json_util.saturating_add_non_negative
let total = List.fold_left add 0
let length_of_option = Option.fold ~none:0 ~some:String.length
let index_list indices = add index_list_overhead (List.length indices * index_bytes)

let message_start ~id ~model = add (String.length id) (String.length model)

let block_start ~content_type ~tool_id ~tool_name =
  total
    [ block_overhead
    ; String.length content_type
    ; length_of_option tool_id
    ; length_of_option tool_name
    ]
;;

(* Iterative, so a deeply nested value cannot exhaust the stack. *)
let json_up_to ~limit json =
  let rec walk size = function
    | [] -> size
    | _ :: _ when size > limit -> size
    | value :: rest ->
      (match value with
       | `Null -> walk (add size 4) rest
       | `Bool _ -> walk (add size 5) rest
       | `Int _ -> walk (add size 16) rest
       | `Float _ -> walk (add size 24) rest
       | `Intlit digits -> walk (add size (add (String.length digits) 8)) rest
       | `String text -> walk (add size (add (String.length text) 16)) rest
       | `List items -> walk (add size 16) (List.rev_append items rest)
       | `Assoc fields ->
         let size, rest =
           List.fold_left
             (fun (size, rest) (key, value) ->
                add size (add (String.length key) 24), value :: rest)
             (add size 16, rest)
             fields
         in
         walk size rest)
  in
  walk 0 [ json ]
;;

let reasoning_detail ~limit (detail : Types.reasoning_detail) =
  total
    [ reasoning_detail_overhead
    ; length_of_option detail.text
    ; json_up_to ~limit detail.raw
    ]
;;

let delta ~limit = function
  | Types.TextDelta text
  | Types.TextSnapshot text
  | Types.ThinkingDelta text
  | Types.ThinkingSnapshot text
  | Types.ThinkingSignatureDelta text
  | Types.RedactedThinkingSnapshot text
  | Types.InputJsonDelta text
  | Types.InputJsonSnapshot text -> add delta_overhead (String.length text)
  | Types.ReasoningDetailsDelta { reasoning_content; details } ->
    List.fold_left
      (fun size detail -> add size (reasoning_detail ~limit detail))
      (add delta_overhead (length_of_option reasoning_content))
      details
  | Types.MediaDelta { media_type; source } ->
    total
      [ delta_overhead
      ; String.length media_type
      ; String.length (Types.media_source_payload source)
      ]
;;

let inline_content ~raw_content ~block_indices =
  add (String.length raw_content) (index_list block_indices)
;;

let output_items groups =
  List.fold_left
    (fun size (_, indices) -> add size (index_list indices))
    index_list_overhead
    groups
;;
