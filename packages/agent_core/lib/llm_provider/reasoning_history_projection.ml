open Types

type reasoning_replay_drop_reason =
  | Replay_policy_excluded of Reasoning_replay_contract.replay_policy
  | Missing_reasoning_source
  | Incompatible_reasoning_source of Types.Reasoning_source.t
  | Reasoning_on_non_assistant
[@@deriving show]

type reasoning_replay_drop =
  { message_index : int
  ; reason : reasoning_replay_drop_reason
  }
[@@deriving show]

type reasoning_block_kind =
  | Thinking_block
  | Reasoning_details_block
  | Redacted_thinking_block
[@@deriving show]

type 'source projection =
  { messages : 'source Types.message_with list
  ; source_indices : int list
  ; reasoning_target : Types.Reasoning_source.t
  ; reasoning_replay_drops : reasoning_replay_drop list
  ; removed_empty_assistant_indices : int list
  }
[@@deriving show]

type t = Types.media_source projection [@@deriving show]

type error =
  | Invalid_control_lowering of Message_origin_lowering.error
  | Invalid_reasoning_target of string
  | Invalid_reasoning_source of
      { message_index : int
      ; classification : Types.Reasoning_source.classification
      }
  | Reasoning_source_on_non_assistant of
      { message_index : int
      ; classification : Types.Reasoning_source.classification
      }
  | Invalid_response_replay of { message_index : int; detail : string }
  | Unbound_reasoning_artifact of { message_index : int }
  | Incompatible_reasoning_artifact of
      { message_index : int
      ; stored : Types.Reasoning_source.t
      ; target : Types.Reasoning_source.t
      }
  | Required_reasoning_unreadable of
      { message_index : int
      ; stored : Types.Reasoning_source.t
      ; target : Types.Reasoning_source.t
      }
  | Invalid_reasoning_artifact_role of { message_index : int }
  | Unsupported_reasoning_block of
      { message_index : int
      ; block_index : int
      ; block_kind : reasoning_block_kind
      }
[@@deriving show]

let error_to_string = function
  | Invalid_control_lowering error -> Message_origin_lowering.error_to_string error
  | Invalid_reasoning_target detail -> "invalid reasoning target: " ^ detail
  | Invalid_reasoning_source { message_index; classification } ->
    Printf.sprintf
      "invalid reasoning source at history index %d (%s)"
      message_index
      (Types.Reasoning_source.show_classification classification)
  | Reasoning_source_on_non_assistant { message_index; classification } ->
    Printf.sprintf
      "reasoning source is attached to a non-Assistant message at history index %d (%s)"
      message_index
      (Types.Reasoning_source.show_classification classification)
  | Unbound_reasoning_artifact { message_index } ->
    Printf.sprintf "stored reasoning has no producing source at history index %d" message_index
  | Incompatible_reasoning_artifact { message_index; stored; target } ->
    Printf.sprintf "stored reasoning source is incompatible at history index %d (%s -> %s)"
      message_index (Types.Reasoning_source.show stored) (Types.Reasoning_source.show target)
  | Required_reasoning_unreadable { message_index; stored; target } ->
    (* Name each dimension that differs. A same-model refusal across two
       endpoints would otherwise read as one source refusing itself. Both
       sources are taken apart field by field with no [_], so a new source
       field stops the build here (warning 9) until it has a line below. *)
    let { Types.Reasoning_source.provider_kind = stored_kind
        ; provider_instance = stored_instance
        ; canonical_model_id = stored_model
        ; replay_contract = stored_contract
        } = stored
    in
    let { Types.Reasoning_source.provider_kind = target_kind
        ; provider_instance = target_instance
        ; canonical_model_id = target_model
        ; replay_contract = target_contract
        } = target
    in
    let differences =
      List.filter_map Fun.id
        [ (if stored_kind = target_kind then None
           else
             Some
               (Printf.sprintf "provider %s -> %s" (Provider_kind.to_string stored_kind)
                  (Provider_kind.to_string target_kind)))
        ; (if String.equal stored_model target_model then None
           else Some (Printf.sprintf "model %s -> %s" stored_model target_model))
        ; (if stored_instance = target_instance then None else Some "endpoint")
        ; (if Reasoning_replay_contract.equal stored_contract target_contract then None
           else Some "replay contract")
        ]
    in
    Printf.sprintf
      "reasoning at history index %d must go back to %s %s, which cannot read it \
       (stored source differs in %s)"
      message_index
      (Provider_kind.to_string target_kind)
      target_model
      (String.concat ", " differences)
  | Invalid_reasoning_artifact_role { message_index } ->
    Printf.sprintf "stored reasoning is on a non-Assistant message at history index %d" message_index
  | Invalid_response_replay {message_index; detail} ->
    Printf.sprintf "invalid response replay at history index %d: %s" message_index detail
  | Unsupported_reasoning_block { message_index; block_index; block_kind } ->
    Printf.sprintf
      "reasoning block %s at history index %d block %d is not representable by the \
       resolved provider codec"
      (show_reasoning_block_kind block_kind)
      message_index
      block_index
;;

let validate_and_classify (messages : _ Types.message_with list) =
  let rec loop message_index classified = function
    | [] -> Ok (List.rev classified)
    | (message : _ Types.message_with) :: rest ->
      let classification = Types.Reasoning_source.classify message.metadata in
      let result =
        let open Result.Syntax in
        let* inline_replay = Inline_content_replay.of_metadata ~content:message.content message.metadata
          |> Result.map_error (fun detail -> Invalid_response_replay {message_index;detail}) in
        let* () = match inline_replay,message.role with
          | Some _, (System|User|Tool) -> Error (Invalid_response_replay {message_index;detail="inline_content_replay:non_assistant"})
          | None, _ | Some _, Assistant -> Ok () in
        match Response_replay.of_metadata ~content:message.content message.metadata with
        | Error detail -> Error (Invalid_response_replay {message_index; detail})
        | Ok (Some _) when message.role <> Assistant ->
          Error (Invalid_response_replay {message_index; detail="responses_replay:non_assistant"})
        | Ok _ -> match message.role, classification with
        | Assistant, (Types.Reasoning_source.Absent | Present _) -> Ok ()
        | Assistant, (Invalid | Duplicate) ->
          Error (Invalid_reasoning_source { message_index; classification })
        | (System | User | Tool), Types.Reasoning_source.Absent -> Ok ()
        | (System | User | Tool), (Present _ | Invalid | Duplicate) ->
          Error (Reasoning_source_on_non_assistant { message_index; classification })
      in
      (match result with
       | Error _ as error -> error
       | Ok () ->
         loop
           (message_index + 1)
           ((message_index, message, classification) :: classified)
           rest)
  in
  loop 0 [] messages
;;

let content_has_reasoning content =
  List.exists (function
    | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> true
    | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
    content
;;

type source_change_policy =
  | Reject_incompatible
  | Exclude_unselected

type continuity_boundary =
  | Checkpoint_restore
  | Provider_dispatch of { tools_present : bool }

type replay_disposition =
  | Preserve_reasoning
  | Caller_excluded_reasoning
  | Source_change_admitted of reasoning_replay_drop list

type replay_continuity_admission =
  { capability : Reasoning_dialect.replay_capability
  ; disposition : replay_disposition
  }

type replay_exclusion =
  { boundary : continuity_boundary
  ; target : Types.Reasoning_source.t
  ; drops : reasoning_replay_drop list
  }

let drop_reason_fields = function
  | Replay_policy_excluded replay_policy ->
    [ "reason", `String "replay_policy_excluded"
    ; "replay_policy", Reasoning_replay_contract.replay_policy_to_yojson replay_policy
    ]
  | Missing_reasoning_source -> [ "reason", `String "missing_reasoning_source" ]
  | Incompatible_reasoning_source stored ->
    [ "reason", `String "incompatible_reasoning_source"
    ; "stored", Types.Reasoning_source.to_yojson stored
    ]
  | Reasoning_on_non_assistant -> [ "reason", `String "reasoning_on_non_assistant" ]
;;

(* One entry per distinct reason as the record writes it, in the order each
   first appears, with the indexes of the messages it excluded in the order
   [drops] lists them. Two drops share an entry exactly when the record would
   have written the same reason fields for each, so grouping drops nothing a
   per-drop record held. A history that crossed producers repeats a few
   reasons over thousands of messages (at most five per record in the 11-15
   log); writing the reason with every message made one record reach 4.4MB
   (#52350). The record still lists every excluded index, so it grows with
   the excluded history, by one integer per message. Each drop is compared
   with the entries so far, which stay a handful. *)
let drop_groups drops =
  let same_fields left right = Yojson.Safe.equal (`Assoc left) (`Assoc right) in
  let add groups { message_index; reason } =
    let fields = drop_reason_fields reason in
    let rec place = function
      | [] -> [ fields, [ message_index ] ]
      | (group_fields, indexes) :: rest when same_fields group_fields fields ->
        (group_fields, message_index :: indexes) :: rest
      | group :: rest -> group :: place rest
    in
    place groups
  in
  List.fold_left add [] drops
  |> List.map (fun (fields, indexes) -> fields, List.rev indexes)
;;

let drop_group_to_json (fields, indexes) =
  `Assoc (fields @ [ "message_indexes", `List (List.map (fun index -> `Int index) indexes) ])
;;

let replay_exclusion_to_json { boundary; target; drops } =
  let boundary_fields =
    match boundary with
    | Checkpoint_restore -> [ "boundary", `String "checkpoint_restore" ]
    | Provider_dispatch { tools_present } ->
      [ "boundary", `String "provider_dispatch"; "tools_present", `Bool tools_present ]
  in
  `Assoc
    (boundary_fields
     @ [ "target", Types.Reasoning_source.to_yojson target
       ; "drop_groups", `List (List.map drop_group_to_json (drop_groups drops))
       ])
;;


let content_has_tool_use content =
  List.exists (function
    | ToolUse _ -> true
    | Text _
    | Thinking _
    | ReasoningDetails _
    | RedactedThinking _
    | ToolReference _ | ToolResult _
    | Image _
    | Document _
    | Audio _ -> false)
    content
;;

let filter_content keep content =
  let retained = List.mapi (fun index block -> index, block) content
    |> List.filter (fun (_, block) -> keep block) in
  List.map snd retained, List.map fst retained
;;

let without_reasoning content =
  filter_content
    (function
      | Thinking _ | ReasoningDetails _ | RedactedThinking _ -> false
      | Text _ | ToolUse _ | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> true)
    content
;;

let content_has_generic_reasoning content =
  List.exists (function
    | Thinking _ | ReasoningDetails _ -> true
    | Text _
    | RedactedThinking _
    | ToolUse _
    | ToolReference _ | ToolResult _
    | Image _
    | Document _
    | Audio _ -> false)
    content
;;

let without_generic_reasoning content =
  filter_content
    (function
      | Thinking _ | ReasoningDetails _ -> false
      | Text _
      | RedactedThinking _
      | ToolUse _
      | ToolReference _ | ToolResult _
      | Image _
      | Document _
      | Audio _ -> true)
    content
;;

let unsupported_reasoning_block ~reasoning_block_supported content =
  let rec loop block_index = function
    | [] -> None
    | (Thinking _ as block) :: _ when not (reasoning_block_supported block) ->
      Some (block_index, Thinking_block)
    | (ReasoningDetails _ as block) :: _ when not (reasoning_block_supported block) ->
      Some (block_index, Reasoning_details_block)
    | (RedactedThinking _ as block) :: _ when not (reasoning_block_supported block) ->
      Some (block_index, Redacted_thinking_block)
    | ( Text _
      | Thinking _
      | ReasoningDetails _
      | RedactedThinking _
      | ToolUse _
      | ToolReference _ | ToolResult _
      | Image _
      | Document _
      | Audio _ )
      :: rest -> loop (block_index + 1) rest
  in
  loop 0 content
;;

let validate_supported_reasoning ~reasoning_block_supported ~message_index content =
  match unsupported_reasoning_block ~reasoning_block_supported content with
  | None -> Ok content
  | Some (block_index, block_kind) ->
    Error (Unsupported_reasoning_block { message_index; block_index; block_kind })
;;

(* Only an ordinary caller User opens the semantic query boundary. The wire
   adapter must preserve this boundary when it lowers control messages. *)
let is_caller_query (message : _ Types.message_with) =
  match message.role, message.origin with
  | User, Conversation -> true
  | (System | Assistant | Tool), _
  | User, (System_context | Historical_system_context | Recovery_instruction
          | Tool_result_followup | Agent_instruction | Outside_context) -> false
;;

let find_latest_user_message_index classified_messages =
  List.fold_left
    (fun latest (message_index, (message : _ Types.message_with), _) ->
       match message.role with
       | User when is_caller_query message -> Some message_index
       | User | System | Assistant | Tool -> latest)
    None
    classified_messages
;;

let replay_selected
      replay_policy
      ~assistant_had_tool_call
      ~message_index
      ~latest_user_message_index
  =
  match replay_policy with
  | Reasoning_replay_contract.No_replay | Provider_opaque_state -> false
  | All_assistant_messages -> true
  | Tool_call_assistant_messages_all_history -> assistant_had_tool_call
  | Tool_call_assistant_messages_latest_user_turn ->
    assistant_had_tool_call
    &&
      (match latest_user_message_index with
      | Some user_message_index -> message_index > user_message_index
      (* A transmission window may retain the exchange but omit its caller.
         Missing boundary evidence does not establish a closed exchange. *)
      | None -> true)
;;

let validate_replay_continuity_for_provider_config
    ?(source_change_policy = Reject_incompatible)
    ~boundary
    (config : Provider_config.t) messages =
  let tools_present = match boundary with
    (* Restoration precedes the request; dispatch resolves its actual tools. *)
    | Checkpoint_restore -> false
    | Provider_dispatch { tools_present } -> tools_present in
  Result.bind (validate_and_classify messages) (fun classified ->
    match Reasoning_dialect.replay_capability_for_provider_config ~tools_present config with
    | Error detail -> Error (Invalid_reasoning_target detail)
    | Ok replay_capability ->
      let latest_user_message_index = find_latest_user_message_index classified in
      let target_dialect = Reasoning_dialect.for_provider_config config in
      let target_replay_policy = target_dialect.replay_policy in
      let selected message_index (message : _ Types.message_with) =
        match replay_capability.contract.Reasoning_replay_contract.replay_policy with
        | Provider_opaque_state -> true
        | (No_replay | All_assistant_messages
           | Tool_call_assistant_messages_all_history
           | Tool_call_assistant_messages_latest_user_turn) as policy ->
          replay_selected policy ~message_index ~latest_user_message_index
            ~assistant_had_tool_call:(content_has_tool_use message.content)
      in
      (* Selection is what the request replays when it can; the obligation is
         what an active turn may not go without. Closed prior turns (strictly
         before [latest_user_message_index]) are always admissible to exclude at
         [Provider_dispatch] under [Exclude_unselected]; missing caller-boundary
         evidence keeps the whole history inside the open exchange, as for
         selection. *)
      let is_closed_prior_turn message_index =
        match latest_user_message_index with
        | Some idx -> message_index < idx
        | None -> false
      in
      let required message_index message =
        selected message_index message
        && (match Reasoning_dialect.replay_obligation target_dialect with
            | Reasoning_replay_contract.Every_selected_message -> true
            | Open_exchange_messages ->
              (match latest_user_message_index with
               | Some user_message_index -> message_index > user_message_index
               | None -> true))
      in
      let caller_excluded = match config.preserve_thinking with
        | Some false ->
          (* A temporary absent tools array must not manufacture an exclusion
             permission that disappears when a hook supplies tools. *)
          (match target_replay_policy with
           | No_replay -> true
           | Tool_call_assistant_messages_all_history
           | Tool_call_assistant_messages_latest_user_turn
           | All_assistant_messages | Provider_opaque_state -> false)
        | None | Some true -> false in
      let rec check exclusions = function
        | [] ->
          let disposition = match exclusions with
            | [] -> if caller_excluded then Caller_excluded_reasoning else Preserve_reasoning
            | _ :: _ -> Source_change_admitted (List.rev exclusions) in
          Ok {capability=replay_capability; disposition}
        | (message_index, (message : _ Types.message_with), classification) :: rest ->
          let open Result.Syntax in
          let* inline_replay = Inline_content_replay.of_metadata
              ~content:message.content message.metadata
            |> Result.map_error (fun detail -> Invalid_response_replay {message_index;detail}) in
          if not (content_has_reasoning message.content || Option.is_some inline_replay)
          then check exclusions rest
          else match message.role with
          | System | User | Tool -> Error (Invalid_reasoning_artifact_role {message_index})
          | Assistant ->
            (if caller_excluded then check exclusions rest
             else match classification with
             | Types.Reasoning_source.Absent ->
               Error (Unbound_reasoning_artifact {message_index})
             | Invalid | Duplicate ->
               Error (Invalid_reasoning_source {message_index; classification})
             | Present stored ->
               if Types.Reasoning_source.rotation_admits
                   ~rotation_policy:replay_capability.rotation
                   ~stored ~target:replay_capability.target
               then check exclusions rest
               else match source_change_policy with
                 | Reject_incompatible -> Error (Incompatible_reasoning_artifact
                     {message_index; stored; target=replay_capability.target})
                 | Exclude_unselected ->
                   let admissible = match boundary with
                     | Checkpoint_restore -> true
                     | Provider_dispatch _ ->
                       is_closed_prior_turn message_index
                       || not (required message_index message) in
                   if admissible then
                     check ({message_index; reason=Incompatible_reasoning_source stored}
                       :: exclusions) rest
                   else Error (Required_reasoning_unreadable
                     {message_index; stored; target=replay_capability.target}))
      in
      check [] classified)
;;

let project
      (type source)
      ?(control_lowering = Message_origin_lowering.Preserve_positions)
      ~(assistant_has_payload : source Types.content_block_with list -> bool)
      ~(reasoning_block_supported : source Types.content_block_with -> bool)
      ~(replay_capability : Reasoning_dialect.replay_capability)
      (messages : source Types.message_with list)
  : (source projection, error) result
  =
  let reasoning_target = replay_capability.target in
  let replay_policy =
    replay_capability.contract.Reasoning_replay_contract.replay_policy
  in
  let rotation_policy = replay_capability.rotation in
  (* Validate canonical source stamps before consolidating control messages;
     lowering must never hide corrupt metadata by replacing its carrier. *)
  let classified =
    Result.bind (validate_and_classify messages) (fun canonical ->
      match control_lowering with
      | Message_origin_lowering.Preserve_positions -> Ok canonical
      | Omit_historical_system_context | Initial_system_native_tools | Initial_system_tool_response_media
      | Turn_scoped_system_context ->
        Result.bind
          (Message_origin_lowering.lower control_lowering messages
           |> Result.map_error (fun error -> Invalid_control_lowering error))
          (fun lowered ->
            Result.map
              (List.map2 (fun source_index (_, message, source) -> source_index, message, source)
                 lowered.source_indices)
              (validate_and_classify lowered.messages)))
  in
  match classified with
  | Error _ as error -> error
  | Ok classified_messages ->
    let latest_user_message_index = find_latest_user_message_index classified_messages in
    let rec loop projected sources replay_drops removed_empty = function
      | [] ->
        Ok
          { messages = List.rev projected
          ; source_indices = List.rev sources
          ; reasoning_target
          ; reasoning_replay_drops = List.rev replay_drops
          ; removed_empty_assistant_indices = List.rev removed_empty
          }
      | (message_index, (message : _ Types.message_with), source_classification) :: rest ->
        let has_reasoning = content_has_reasoning message.content in
        let content_result =
          match message.role, has_reasoning with
          | _, false -> Ok ((message.content, List.mapi (fun index _ -> index) message.content), None)
          | Assistant, true ->
            (match source_classification with
             (* Continuity across a source change is a declared decision, not an
                incidental hash comparison: the target dialect's typed
                [rotation_policy] says which differences a stored artifact may
                survive (Agent Core contract S3.1). *)
             | Types.Reasoning_source.Present source
               when not
                      (Types.Reasoning_source.rotation_admits
                         ~rotation_policy
                         ~stored:source
                         ~target:reasoning_target) ->
               Ok
                 ( without_reasoning message.content
                 , Some { message_index; reason = Incompatible_reasoning_source source }
                 )
             | Types.Reasoning_source.Absent ->
               Ok
                 ( without_reasoning message.content
                 , Some { message_index; reason = Missing_reasoning_source } )
             | Types.Reasoning_source.Present _
               when replay_policy = Reasoning_replay_contract.Provider_opaque_state ->
               let content, retained_indices = without_generic_reasoning message.content in
               Result.map
                 (fun content ->
                    let replay_drop =
                      if content_has_generic_reasoning message.content
                      then
                        Some
                          { message_index; reason = Replay_policy_excluded replay_policy }
                      else None
                    in
                    (content, retained_indices), replay_drop)
                 (validate_supported_reasoning
                    ~reasoning_block_supported
                    ~message_index
                    content)
             | Types.Reasoning_source.Present _ ->
               if
                 replay_selected
                   replay_policy
                   ~assistant_had_tool_call:(content_has_tool_use message.content)
                   ~message_index
                   ~latest_user_message_index
               then
                 Result.map
                   (fun content -> (content, List.mapi (fun index _ -> index) content), None)
                   (validate_supported_reasoning
                      ~reasoning_block_supported
                      ~message_index
                      message.content)
               else
                 Ok
                   ( without_reasoning message.content
                   , Some { message_index; reason = Replay_policy_excluded replay_policy }
                   )
             | Types.Reasoning_source.Invalid | Types.Reasoning_source.Duplicate ->
               Ok (without_reasoning message.content, None))
          | (System | User | Tool), true ->
            Ok
              ( without_reasoning message.content
              , Some { message_index; reason = Reasoning_on_non_assistant } )
        in
        (match content_result with
         | Error _ as error -> error
         | Ok ((content, retained_indices), replay_drop) ->
           (match Response_replay.retain_metadata ~original_content:message.content
              ~content ~retained_indices message.metadata with
            | Error detail -> Error (Invalid_response_replay {message_index; detail})
            | Ok metadata ->
           let retain_inline = match source_classification with
             | Types.Reasoning_source.Present source ->
               Types.Reasoning_source.rotation_admits ~rotation_policy ~stored:source ~target:reasoning_target
               && replay_selected replay_policy ~assistant_had_tool_call:(content_has_tool_use message.content)
                    ~message_index ~latest_user_message_index
             | Types.Reasoning_source.Absent | Invalid | Duplicate -> false in
           let metadata = if retain_inline then metadata else Inline_content_replay.remove_metadata metadata in
            (match Inline_content_replay.of_metadata ~content metadata with
             | Error detail -> Error (Invalid_response_replay {message_index; detail})
             | Ok inline_replay ->
           let message = { message with content; metadata } in
           let projected, sources, removed_empty =
              (* A retained, validated scalar carrier is wire payload even when
                 its canonical text/reasoning is blank and there is no tool. *)
              match message.role, (assistant_has_payload content || Option.is_some inline_replay) with
             | Assistant, false -> projected, sources, message_index :: removed_empty
             | (System | User | Tool), _ | Assistant, true ->
               message :: projected, message_index :: sources, removed_empty
           in
           let replay_drops =
             match replay_drop with
             | Some drop -> drop :: replay_drops
             | None -> replay_drops
           in
            loop projected sources replay_drops removed_empty rest)))
    in
    loop [] [] [] [] classified_messages
;;

let project_for_provider_config
      ?(tools_present = false)
      ~assistant_has_payload
      ~reasoning_block_supported
      config
      messages
  =
  match Reasoning_dialect.replay_capability_for_provider_config ~tools_present config with
  | Error detail -> Error (Invalid_reasoning_target detail)
  | Ok replay_capability ->
    Result.bind
      (Message_origin_lowering.policy_for_provider_config config
       |> Result.map_error (fun error -> Invalid_control_lowering error))
      (fun control_lowering ->
        project ~control_lowering ~assistant_has_payload ~reasoning_block_supported
          ~replay_capability messages)
;;

let summarize_drops drops =
  List.fold_left
    (fun (replay_policy_excluded, missing_source, incompatible_source, non_assistant)
      drop ->
       match drop.reason with
       | Replay_policy_excluded _ ->
         replay_policy_excluded + 1, missing_source, incompatible_source, non_assistant
       | Missing_reasoning_source ->
         replay_policy_excluded, missing_source + 1, incompatible_source, non_assistant
       | Incompatible_reasoning_source _ ->
         replay_policy_excluded, missing_source, incompatible_source + 1, non_assistant
       | Reasoning_on_non_assistant ->
         replay_policy_excluded, missing_source, incompatible_source, non_assistant + 1)
    (0, 0, 0, 0)
    drops
;;

(* Creation-prefix binding: admit stored reasoning only when the bytes
   before it still hash to the digest its producing request carried. *)

(* Why one message's reasoning was removed before serialization. Every cause
   fails closed: the block is not sent and the turn proceeds without it.
   - [Prefix_entry_invalid] and [Prefix_entry_duplicate]: the stored digest
     tag cannot be read. They name corrupted history, not a changed request.
   - [Prefix_request_mismatch]: the request digest differs from the chain and
     no earlier drop in this request could have changed the chain.
   - [Prefix_chain_broken_upstream]: the same mismatch after an earlier drop
     that could have changed the chain. Later digests were stamped over the
     history with that block present, so this one is not an independent
     finding. *)
type prefix_drop_cause =
  | Prefix_source_not_present
  | Prefix_digest_absent
  | Prefix_entry_invalid
  | Prefix_entry_duplicate
  | Prefix_request_mismatch
  | Prefix_chain_broken_upstream
  | Prefix_reasoning_mismatch
[@@deriving show]

type prefix_drop =
  { message_index : int
  ; cause : prefix_drop_cause
  ; stored_message_digest : string option
  }
[@@deriving show]

type prefix_verdict =
  { messages : Types.message list
  ; prefix_drops : prefix_drop list
  ; removed_empty_assistant_indices : int list
  ; reasoning_message_count : int
  ; final_digest : string
  }
[@@deriving show]

(* Whether a dropped block can be the reason a later stored digest no longer
   matches the chain. A block that carried no readable stamp was never admitted
   by any request: every request that stamped a later block dropped it too, so
   the later digests already chain over its absence. A block that was stamped,
   or whose stamp is unreadable and so might have been, was sent at some point,
   and removing it moves every digest stamped after it. Listing every
   constructor makes a new cause fail to compile until it is classified. *)
let drop_can_change_later_digests = function
  | Prefix_source_not_present | Prefix_digest_absent -> false
  | Prefix_entry_invalid
  | Prefix_entry_duplicate
  | Prefix_request_mismatch
  | Prefix_chain_broken_upstream
  | Prefix_reasoning_mismatch -> true
;;

let sha256_hex material = Agent_core_sha256.(to_hex (digest_string material))

(* One chain step over a running hex digest and one tagged piece. Chained
   single-shot hashes cost O(total bytes); the fold compares at every
   message start, so a per-message snapshot of one running context would
   either re-feed the whole prefix or rely on context persistence. *)
let chain_extend previous_hex tag payload =
  sha256_hex (previous_hex ^ "\000" ^ tag ^ "\000" ^ payload)
;;

let block_bytes ~encode_block block = Yojson.Safe.to_string (encode_block block)

let frame_block bytes = "blk\000" ^ bytes

let hash_framed_content framed =
  sha256_hex ("msg\000" ^ String.concat "\000" framed)
;;

let content_wire_digest ~encode_block content =
  hash_framed_content
    (List.map (fun block -> frame_block (block_bytes ~encode_block block)) content)
;;

let encoded_content_wire_digest encoded =
  hash_framed_content (List.map frame_block encoded)
;;

let verify_prefix_binding ~head ~encode_block ~message_header messages =
  let head_bytes = Yojson.Safe.to_string (`Assoc head) in
  let chain = ref (sha256_hex ("head\000" ^ head_bytes)) in
  let rec loop message_index projected drops removed reasoning_messages = function
    | [] ->
      { messages = List.rev projected
      ; prefix_drops = List.rev drops
      ; removed_empty_assistant_indices = List.rev removed
      ; reasoning_message_count = reasoning_messages
      ; final_digest = !chain
      }
    | (message : Types.message) :: rest ->
      let has_reasoning = content_has_reasoning message.content in
      let dropped ?stored_message_digest cause =
        ( without_reasoning message.content
        , Some { message_index; cause; stored_message_digest }
        , None )
      in
      let (content, retained_indices), drop, encoded =
        if not has_reasoning
        then (message.content, List.mapi (fun index _ -> index) message.content), None, None
        else (
          match Types.Reasoning_source.classify message.metadata with
          | Types.Reasoning_source.Present _ -> (
            match Types.Reasoning_prefix.classify message.metadata with
            | Types.Reasoning_prefix.Absent -> dropped Prefix_digest_absent
            | Types.Reasoning_prefix.Invalid -> dropped Prefix_entry_invalid
            | Types.Reasoning_prefix.Duplicate -> dropped Prefix_entry_duplicate
            | Types.Reasoning_prefix.Present prefix ->
              let stored_message_digest = prefix.Reasoning_prefix.message_digest in
              if
                not
                  (String.equal prefix.Reasoning_prefix.request_digest !chain)
              then (
                let cause =
                  if
                    List.exists
                      (fun drop -> drop_can_change_later_digests drop.cause)
                      drops
                  then Prefix_chain_broken_upstream
                  else Prefix_request_mismatch
                in
                dropped ~stored_message_digest cause)
              else (
                let encoded = List.map (block_bytes ~encode_block) message.content in
                let current = encoded_content_wire_digest encoded in
                if not (String.equal stored_message_digest current)
                then dropped ~stored_message_digest Prefix_reasoning_mismatch
                else
                  (message.content, List.mapi (fun index _ -> index) message.content),
                  None, Some encoded))
          | Types.Reasoning_source.Absent
          | Types.Reasoning_source.Invalid
          | Types.Reasoning_source.Duplicate ->
            (* Projection strips or refuses these before the fold runs; a
               standalone caller gets the same fail-closed answer. *)
            dropped Prefix_source_not_present)
      in
      (* An emptied assistant is absent from the wire, including its header. *)
      (match message.role, content with
       | Assistant, [] -> ()
       | (System | User | Tool), _ | Assistant, _ :: _ ->
         chain := chain_extend !chain "header" (Yojson.Safe.to_string (`Assoc (message_header message)));
         (* Only an accepted binding owns these bytes. Rejected bindings keep
            the original retained-block encoding order and discard the scratch. *)
         (match encoded with
          | Some encoded ->
            List.iter (fun bytes -> chain := chain_extend !chain "blk" bytes) encoded
          | None ->
            List.iter (fun block ->
              chain := chain_extend !chain "blk" (block_bytes ~encode_block block)) content));
      let metadata = match Response_replay.retain_metadata
          ~original_content:message.content ~content ~retained_indices message.metadata with
        | Ok metadata -> metadata
        | Error detail -> invalid_arg detail in
      let message = { message with content; metadata } in
      let projected, removed =
        match message.role, content with
        | Assistant, [] -> projected, message_index :: removed
        | (System | User | Tool), _ | Assistant, _ :: _ ->
          message :: projected, removed
      in
      let drops =
        match drop with
        | Some drop -> drop :: drops
        | None -> drops
      in
      loop
        (message_index + 1)
        projected
        drops
        removed
        (if has_reasoning then reasoning_messages + 1 else reasoning_messages)
        rest
  in
  loop 0 [] [] [] 0 messages
;;

(* Tag-corruption causes are unexpected state and log at Warn; the other
   causes follow from a changed request and log at Info. Listing every
   constructor makes a new cause fail to compile until it is classified. *)
let is_unreadable_entry_cause = function
  | Prefix_entry_invalid | Prefix_entry_duplicate -> true
  | Prefix_source_not_present
  | Prefix_digest_absent
  | Prefix_request_mismatch
  | Prefix_chain_broken_upstream
  | Prefix_reasoning_mismatch -> false
;;

(* A dropped block is named in the log by the head of its stored message
   digest, which does not move when the history window slides. Counting
   distinct blocks cut is then a log query over this field. *)
let block_id_hex_length = 12
let dropped_block_id_sample_limit = 8

let block_id_of_digest digest =
  if String.length digest <= block_id_hex_length
  then digest
  else String.sub digest 0 block_id_hex_length
;;

let prefix_snapshot_json ~component ~stream verdict =
  let drops = verdict.prefix_drops in
  let count cause =
    List.fold_left
      (fun total drop -> if drop.cause = cause then total + 1 else total)
      0
      drops
  in
  let rec take limit acc = function
    | [] -> List.rev acc
    | _ when limit <= 0 -> List.rev acc
    | id :: rest -> take (limit - 1) (id :: acc) rest
  in
  let block_ids =
    List.filter_map
      (fun drop -> Option.map block_id_of_digest drop.stored_message_digest)
      drops
  in
  let dropped = List.length drops in
  `Assoc
    [ "event", `String "reasoning_prefix_request_snapshot"
    ; "component", `String component
    ; "stream", `Bool stream
    ; "reasoning_messages", `Int verdict.reasoning_message_count
    ; "reasoning_messages_replayed", `Int (verdict.reasoning_message_count - dropped)
    ; "reasoning_messages_dropped", `Int dropped
    ; "source_not_present", `Int (count Prefix_source_not_present)
    ; "digest_absent", `Int (count Prefix_digest_absent)
    ; "entry_invalid", `Int (count Prefix_entry_invalid)
    ; "entry_duplicate", `Int (count Prefix_entry_duplicate)
    ; "request_mismatch", `Int (count Prefix_request_mismatch)
    ; "chain_broken_upstream", `Int (count Prefix_chain_broken_upstream)
    ; "reasoning_mismatch", `Int (count Prefix_reasoning_mismatch)
    ; ( "dropped_block_ids"
      , `List
          (List.map
             (fun id -> `String id)
             (take dropped_block_id_sample_limit [] block_ids)) )
    ; ( "removed_empty_assistant_count"
      , `Int (List.length verdict.removed_empty_assistant_indices) )
    ]
;;

(* A per-request reading of the history window, not an event count: the same
   stale block is dropped again by every request that still carries it. Only
   the first mismatch of a request is [request_mismatch]. *)
let observe_prefix_drops ~component ~stream verdict =
  match verdict.prefix_drops with
  | [] when verdict.removed_empty_assistant_indices = [] -> ()
  | drops ->
    let log =
      if List.exists (fun drop -> is_unreadable_entry_cause drop.cause) drops
      then Diag.warn
      else Diag.info
    in
    log
      component
      "%s"
      (Yojson.Safe.to_string (prefix_snapshot_json ~component ~stream verdict))
;;

(* [stream] tells the two serializations of one request apart. Exact-output
   planning serializes with [stream:false] before admission serializes with the
   transport's real value, so the same history is projected twice and this
   summary is emitted twice with byte-identical payloads. Without the flag the
   pair says nothing about which stage produced it (#28636). *)
let observe ~component ~stream projection =
  let target_json = snd (Types.Reasoning_source.entry projection.reasoning_target) in
  (match projection.reasoning_replay_drops with
   | [] -> ()
   | drops ->
     let replay_policy_excluded, missing_source, incompatible_source, non_assistant =
       summarize_drops drops
     in
     let payload =
       Yojson.Safe.to_string
         (`Assoc
             [ "event", `String "reasoning_replay_dropped"
             ; "component", `String component
             ; "stream", `Bool stream
             ; "target", target_json
             ; "drop_count", `Int (List.length drops)
             ; "replay_policy_excluded", `Int replay_policy_excluded
             ; "missing_source", `Int missing_source
             ; "incompatible_source", `Int incompatible_source
             ; "reasoning_on_non_assistant", `Int non_assistant
             ])
     in
     (* All drop reasons here are outcomes of a *successful* projection: the
        error path raises [invalid_arg] and never reaches this observe hook, so a
        drop summary always accompanies an [Ok projection] the caller proceeds
        with. Stripping untagged (missing_source) or cross-target (incompatible_
        source) prior-turn reasoning is the normal, expected behaviour for
        OpenAI-compat/Ollama backends where reasoning arrives as an untagged
        side-channel — an expected lifecycle event (Info), not a failure (Warn).
        The previous Warn split fired ~973x/day narrating routine replay
        normalisation. Per-reason counts remain in [payload] for diagnostics. *)
     Diag.info component "%s" payload);
  match projection.removed_empty_assistant_indices with
  | [] -> ()
  | indices ->
    Diag.info
      component
      "%s"
      (Yojson.Safe.to_string
         (`Assoc
             [ "event", `String "empty_assistant_history_removed"
             ; "target", target_json
             ; "removed_count", `Int (List.length indices)
             ]))
;;

[@@@coverage off]

let%test "Exclude_unselected at Provider_dispatch admits closed prior turn even for Every_selected_message targets" =
  let source_config =
    Provider_config.make
      ~kind:Provider_config.Anthropic
      ~model_id:"claude-sonnet-4-5"
      ~base_url:"https://api.anthropic.com"
      ()
  in
  let target_caps =
    { Capabilities.glm_capabilities with
      max_context_tokens = Some 200_000
    ; supports_tools = true
    ; supports_reasoning = true
    ; thinking_control_format = Capabilities.Thinking_object_only
    ; reasoning_replay_override = Capabilities.Force_drop_without_tool_preserve_with_tool
    }
  in
  let target_config =
    Provider_config.make
      ~kind:Provider_config.Glm
      ~model_id:"glm-5"
      ~base_url:"https://open.bigmodel.cn/api/paas/v4"
      ~model_capabilities_override:target_caps
      ()
  in
  match Reasoning_dialect.reasoning_source_for_provider_config source_config with
  | Error _ -> false
  | Ok stored ->
    let metadata = Types.Reasoning_source.metadata stored in
    let history =
      [ Types.user_msg "turn 1"
      ; Types.make_message
          ~metadata
          ~role:Assistant
          [ Types.Thinking { signature = Some "sig"; content = "prior thinking" }
          ; Types.ToolUse { id = "call-1"; name = "bash"; input = `Assoc [] }
          ]
      ; Types.tool_result_msg ~tool_use_id:"call-1" ~content:"ok" ()
      ; Types.assistant_msg "done"
      ; Types.user_msg "turn 2"
      ]
    in
    let admit_ok =
      match
        validate_replay_continuity_for_provider_config
          ~source_change_policy:Exclude_unselected
          ~boundary:(Provider_dispatch { tools_present = true })
          target_config
          history
      with
      | Ok { disposition = Source_change_admitted [ { message_index = 1; reason } ]; _ } ->
        (match reason with
         | Incompatible_reasoning_source _ -> true
         | Replay_policy_excluded _ | Missing_reasoning_source | Reasoning_on_non_assistant ->
           false)
      | Ok
          { disposition =
              ( Preserve_reasoning
              | Caller_excluded_reasoning
              | Source_change_admitted ([] | [ _ ] | _ :: _ :: _) )
          ; _
          }
      | Error _ -> false
    in
    let reject_err =
      match
        validate_replay_continuity_for_provider_config
          ~source_change_policy:Reject_incompatible
          ~boundary:(Provider_dispatch { tools_present = true })
          target_config
          history
      with
      | Error (Incompatible_reasoning_artifact { message_index = 1; _ }) -> true
      | Ok _
      | Error
          ( Invalid_control_lowering _
          | Invalid_reasoning_target _
          | Invalid_reasoning_source _
          | Reasoning_source_on_non_assistant _
          | Invalid_response_replay _
          | Unbound_reasoning_artifact _
          | Incompatible_reasoning_artifact _
          | Required_reasoning_unreadable _
          | Invalid_reasoning_artifact_role _
          | Unsupported_reasoning_block _ ) -> false
    in
    admit_ok && reject_err
;;

let%test "Exclude_unselected at Provider_dispatch keeps strictness on active open exchange and absent user boundary" =
  let source_config =
    Provider_config.make
      ~kind:Provider_config.Anthropic
      ~model_id:"claude-sonnet-4-5"
      ~base_url:"https://api.anthropic.com"
      ()
  in
  let target_caps =
    { Capabilities.glm_capabilities with
      max_context_tokens = Some 200_000
    ; supports_tools = true
    ; supports_reasoning = true
    ; thinking_control_format = Capabilities.Thinking_object_only
    ; reasoning_replay_override = Capabilities.Force_drop_without_tool_preserve_with_tool
    }
  in
  let target_config =
    Provider_config.make
      ~kind:Provider_config.Glm
      ~model_id:"glm-5"
      ~base_url:"https://open.bigmodel.cn/api/paas/v4"
      ~model_capabilities_override:target_caps
      ()
  in
  match Reasoning_dialect.reasoning_source_for_provider_config source_config with
  | Error _ -> false
  | Ok stored ->
    let metadata = Types.Reasoning_source.metadata stored in
    let open_exchange =
      [ Types.user_msg "turn 2"
      ; Types.make_message
          ~metadata
          ~role:Assistant
          [ Types.Thinking { signature = Some "sig"; content = "active thinking" }
          ; Types.ToolUse { id = "call-2"; name = "bash"; input = `Assoc [] }
          ]
      ; Types.tool_result_msg ~tool_use_id:"call-2" ~content:"ok" ()
      ]
    in
    let no_user_boundary =
      [ Types.make_message
          ~metadata
          ~role:Assistant
          [ Types.Thinking { signature = Some "sig"; content = "orphan thinking" }
          ; Types.ToolUse { id = "call-3"; name = "bash"; input = `Assoc [] }
          ]
      ; Types.tool_result_msg ~tool_use_id:"call-3" ~content:"ok" ()
      ]
    in
    let is_required_unreadable expected_index = function
      | Error (Required_reasoning_unreadable { message_index; _ }) ->
        Int.equal message_index expected_index
      | Ok _
      | Error
          ( Invalid_control_lowering _
          | Invalid_reasoning_target _
          | Invalid_reasoning_source _
          | Reasoning_source_on_non_assistant _
          | Invalid_response_replay _
          | Unbound_reasoning_artifact _
          | Incompatible_reasoning_artifact _
          | Invalid_reasoning_artifact_role _
          | Unsupported_reasoning_block _ ) -> false
    in
    is_required_unreadable
      1
      (validate_replay_continuity_for_provider_config
         ~source_change_policy:Exclude_unselected
         ~boundary:(Provider_dispatch { tools_present = true })
         target_config
         open_exchange)
    && is_required_unreadable
         0
         (validate_replay_continuity_for_provider_config
            ~source_change_policy:Exclude_unselected
            ~boundary:(Provider_dispatch { tools_present = true })
            target_config
            no_user_boundary)
;;
