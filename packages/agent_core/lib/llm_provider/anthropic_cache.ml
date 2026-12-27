open Types

let marker ~extended_ttl =
  if extended_ttl
  then `Assoc [ "type", `String "ephemeral"; "ttl", `String "1h" ]
  else `Assoc [ "type", `String "ephemeral" ]
;;

type history =
  { automatic : bool
  ; rows : int list
  }

let unmarked = { automatic = false; rows = [] }
let automatic = { automatic = true; rows = [] }

let last_index holds items =
  List.find_index holds (List.rev items)
  |> Option.map (fun from_the_end -> List.length items - 1 - from_the_end)
;;

(* The API refuses a marker on an empty text and takes none on reasoning. *)
let takes_marker = function
  | Text text -> not (Api_common.string_is_blank (Utf8_sanitize.sanitize text))
  | ToolUse _ | ToolResult _ | Image _ | Document _ -> true
  | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _ | Audio _ -> false
;;

let marked_block content = last_index takes_marker content

let mark_history ~caller_marked_tool messages =
  let before_results =
    if caller_marked_tool
    then None
    else Prompt_cache_boundary.retained_context_before_results messages
  in
  let before_fresh_context =
    Option.bind
      (Prompt_cache_boundary.split ~prior_outside:Only_anchors messages)
      (fun (history, _fresh_context) ->
         last_index
           (fun (message : message) -> Option.is_some (marked_block message.content))
           history)
  in
  { automatic = Option.is_none before_fresh_context
  ; rows = List.filter_map Fun.id [ before_results; before_fresh_context ]
  }
;;
