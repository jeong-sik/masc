open Result.Syntax

(* The start event as the provider sent it. *)
type announcement =
  { content_type : string
  ; tool_id : string option
  ; tool_name : string option
  }
[@@deriving eq]

type lifecycle =
  | Open
  | Closed

(* A streamed text in the order it arrived, newest piece first. *)
type pieces = string list

type media_kind =
  | Image
  | Document
  | Audio

type media =
  { media_type : string
  ; chunks : Types.media_chunks
  }

type body =
  | Text of pieces
  | Thinking of
      { text : pieces
      ; signature : pieces
      }
  | Reasoning_details of
      { text : pieces
      ; details_rev : Types.reasoning_detail list
      }
  | Redacted_thinking of string option
  | Tool_use of
      { id : string
      ; name : string
      ; arguments : pieces
      ; last_pieces_rev : Types.tool_argument_piece list
      ; piece_count : int
      }
  | Media of
      { kind : media_kind
      ; received : media option
      }

type t =
  { announced : announcement
  ; lifecycle : lifecycle
  ; body : body
  }

let joined pieces = String.concat "" (List.rev pieces)

let start ~index ~content_type ~tool_id ~tool_name =
  let opened body =
    Ok { announced = { content_type; tool_id; tool_name }; lifecycle = Open; body }
  in
  match content_type with
  | "text" -> opened (Text [])
  | "thinking" -> opened (Thinking { text = []; signature = [] })
  | "reasoning_details" -> opened (Reasoning_details { text = []; details_rev = [] })
  | "redacted_thinking" -> opened (Redacted_thinking tool_id)
  | "tool_use" ->
    (match tool_id, tool_name with
     | Some id, Some name
       when not (Api_common.string_is_blank id || Api_common.string_is_blank name) ->
       opened
         (Tool_use { id; name; arguments = []; last_pieces_rev = []; piece_count = 0 })
     | (Some _ | None), (Some _ | None) ->
       Error (Printf.sprintf "malformed_tool_use:index:%d:missing_identity" index))
  | "image" -> opened (Media { kind = Image; received = None })
  | "document" -> opened (Media { kind = Document; received = None })
  | "audio" -> opened (Media { kind = Audio; received = None })
  | unread ->
    Error (Printf.sprintf "unsupported_content_block_kind:%s:index:%d" unread index)
;;

let is_empty block =
  match block.body with
  | Text []
  | Thinking { text = []; signature = [] }
  | Reasoning_details { text = []; details_rev = [] }
  | Redacted_thinking _
  | Tool_use { piece_count = 0; _ }
  | Media { received = None; _ } -> true
  | Text (_ :: _) | Thinking _ | Reasoning_details _ | Tool_use _ | Media _ -> false
;;

let announced_again ~index block again =
  if not (equal_announcement block.announced again.announced)
  then Error (Printf.sprintf "content_block_start_conflict:index:%d" index)
  else
    match block.lifecycle with
    | Closed -> Error (Printf.sprintf "content_block_start_after_stop:index:%d" index)
    | Open when is_empty block -> Ok ()
    | Open -> Error (Printf.sprintf "content_block_start_after_payload:index:%d" index)
;;

let close block = { block with lifecycle = Closed }

let is_tool_use block =
  match block.body with
  | Tool_use _ -> true
  | Text _ | Thinking _ | Reasoning_details _ | Redacted_thinking _ | Media _ -> false
;;

let delta_name = function
  | Types.TextDelta _ -> "text"
  | Types.TextSnapshot _ -> "text_snapshot"
  | Types.ThinkingDelta _ | Types.ThinkingSnapshot _ -> "thinking"
  | Types.ThinkingSignatureDelta _ -> "thinking_signature"
  | Types.RedactedThinkingSnapshot _ -> "redacted_thinking_snapshot"
  | Types.ReasoningDetailsDelta _ -> "reasoning_details"
  | Types.InputJsonDelta _ -> "input_json_delta"
  | Types.InputJsonSnapshot _ -> "input_json_snapshot"
  | Types.MediaDelta _ -> "media"
;;

(* The end of [whole] that [text] does not have yet. A snapshot older than the
   text holds nothing new. *)
let unseen_end ~index ~text whole =
  let text = joined text in
  if String.starts_with ~prefix:whole text
  then Ok None
  else if String.starts_with ~prefix:text whole
  then (
    let seen = String.length text in
    Ok (Some (String.sub whole seen (String.length whole - seen))))
  else Error (Printf.sprintf "text_snapshot_conflict:index:%d" index)
;;

(* How many of the last argument pieces an unreadable call is reported with. *)
let max_reported_pieces = 32

let last_pieces piece earlier = List.take max_reported_pieces (piece :: earlier)

let add_media ~index received media_type source =
  let chunks =
    match received with
    | None -> Some (Types.media_chunks_start source)
    | Some held when String.equal held.media_type media_type ->
      Types.media_chunks_add held.chunks source
    | Some _ -> None
  in
  match chunks with
  | Some chunks -> Ok { media_type; chunks }
  | None -> Error (Printf.sprintf "media_delta_metadata_conflict:index:%d" index)
;;

(* The provider's final opaque reasoning takes the place of an unsigned
   summary, as if the block had been announced with it. *)
let redact ~index ~signature data =
  match signature with
  | [] when not (Api_common.string_is_blank data) ->
    start ~index ~content_type:"redacted_thinking" ~tool_id:(Some data) ~tool_name:None
  | [] | _ :: _ ->
    Error (Printf.sprintf "invalid_redacted_thinking_snapshot:index:%d" index)
;;

let add_open ~index block (delta : Types.content_delta) =
  let took body = Ok (Some ({ block with body }, delta)) in
  match block.body, delta with
  | Text text, TextDelta piece -> took (Text (piece :: text))
  | Text text, TextSnapshot whole ->
    let+ unseen = unseen_end ~index ~text whole in
    Option.map
      (fun piece -> { block with body = Text (piece :: text) }, Types.TextDelta piece)
      unseen
  | Thinking { text; signature }, ThinkingDelta piece ->
    took (Thinking { text = piece :: text; signature })
  | Thinking { text = _; signature = [] }, ThinkingSnapshot whole ->
    took (Thinking { text = [ whole ]; signature = [] })
  | Thinking { text = _; signature = _ :: _ }, ThinkingSnapshot _ ->
    Error "thinking_snapshot_requires_unsigned_open_block"
  | Thinking { text; signature }, ThinkingSignatureDelta piece ->
    took (Thinking { text; signature = piece :: signature })
  | Thinking { text = _; signature }, RedactedThinkingSnapshot data ->
    let+ redacted = redact ~index ~signature data in
    Some (redacted, delta)
  | ( Reasoning_details { text; details_rev }
    , ReasoningDetailsDelta { reasoning_content; details } ) ->
    took
      (Reasoning_details
         { text = Option.to_list reasoning_content @ text
         ; details_rev = List.rev_append details details_rev
         })
  | Tool_use call, InputJsonDelta piece ->
    took
      (Tool_use
         { call with
           arguments = piece :: call.arguments
         ; last_pieces_rev =
             last_pieces (Types.Argument_delta (String.length piece)) call.last_pieces_rev
         ; piece_count = call.piece_count + 1
         })
  | Tool_use call, InputJsonSnapshot whole ->
    took
      (Tool_use
         { call with
           arguments = [ whole ]
         ; last_pieces_rev =
             last_pieces
               (Types.Argument_snapshot (String.length whole))
               call.last_pieces_rev
         ; piece_count = call.piece_count + 1
         })
  | Media { kind; received }, MediaDelta { media_type; source } ->
    let* received = add_media ~index received media_type source in
    took (Media { kind; received = Some received })
  | ( ( Text _
      | Thinking _
      | Reasoning_details _
      | Redacted_thinking _
      | Tool_use _
      | Media _ )
    , ( TextDelta _
      | TextSnapshot _
      | ThinkingDelta _
      | ThinkingSnapshot _
      | ThinkingSignatureDelta _
      | RedactedThinkingSnapshot _
      | ReasoningDetailsDelta _
      | InputJsonDelta _
      | InputJsonSnapshot _
      | MediaDelta _ ) ) ->
    Error
      (Printf.sprintf
         "content_block_delta_kind_mismatch:index:%d:block:%s:delta:%s"
         index
         block.announced.content_type
         (delta_name delta))
;;

let add ~index block delta =
  match block.lifecycle with
  | Open -> add_open ~index block delta
  | Closed -> Error (Printf.sprintf "content_block_delta_after_stop:index:%d" index)
;;

type content =
  | Block of Types.content_block
  | Tool_call of
      { id : string
      ; name : string
      ; input : Yojson.Safe.t
      }
  | Unreadable_tool_call of Types.unreadable_tool_use

(* A call with no parameters may stream no argument text at all; that is the
   empty object, not an unreadable one. *)
let tool_input arguments =
  if Api_common.string_is_blank arguments
  then Ok (`Assoc [])
  else Result.map fst (Tool_call_input.parse_object arguments)
;;

let reasoning_details ~text ~details_rev =
  let text = joined text in
  let reasoning_content = if Api_common.string_is_blank text then None else Some text in
  match reasoning_content, Reasoning_detail_run.join (List.rev details_rev) with
  | None, [] -> None
  | reasoning_content, details ->
    Some (Block (Types.ReasoningDetails { reasoning_content; details }))
;;

let media_block kind ~media_type ~source =
  match kind with
  | Image -> Types.Image { media_type; source }
  | Document -> Types.Document { media_type; source }
  | Audio -> Types.Audio { media_type; source }
;;

let media ~index ~content_type kind { media_type; chunks } =
  let source = Types.media_chunks_source chunks in
  if Api_common.string_is_blank (Types.media_source_payload source)
  then Ok None
  else if Api_common.string_is_blank media_type
  then Error (Printf.sprintf "malformed_media_block:%s:index:%d" content_type index)
  else Ok (Some (Block (media_block kind ~media_type ~source)))
;;

let content ~index ~tool_calls_are_whole ~tool_use_ordinal block =
  match block.body with
  | Text text -> Ok (Some (Block (Types.Text (joined text))))
  | Thinking { text; signature } ->
    let signature =
      match joined signature with
      | "" -> None
      | signature -> Some signature
    in
    Ok (Some (Block (Types.Thinking { content = joined text; signature })))
  | Reasoning_details { text; details_rev } -> Ok (reasoning_details ~text ~details_rev)
  | Redacted_thinking (None | Some "") -> Ok None
  | Redacted_thinking (Some data) -> Ok (Some (Block (Types.RedactedThinking data)))
  | Tool_use _ when not tool_calls_are_whole -> Ok None
  | Tool_use { id; name; arguments; last_pieces_rev; piece_count } ->
    let arguments = joined arguments in
    Ok
      (Some
         (match tool_input arguments with
          | Ok input -> Tool_call { id; name; input }
          | Error arguments_problem ->
            Unreadable_tool_call
              { tool_use_id = id
              ; tool_name = name
              ; tool_use_ordinal
              ; arguments
              ; arguments_problem
              ; arguments_assembly =
                  Some { last_pieces = List.rev last_pieces_rev; piece_count }
              }))
  | Media { kind = _; received = None } -> Ok None
  | Media { kind; received = Some received } ->
    media ~index ~content_type:block.announced.content_type kind received
;;
