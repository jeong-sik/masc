let snapshot ~config ~keeper_name =
  let snapshot = Lane_addon_runtime.tool_export_snapshot ~config
    ~access:(Lane_addon_sources.Keeper keeper_name)
    ~reserved:(Unified_tool_registry.reserved_tool_names ()) in
  List.iter (fun conflict -> Log.Keeper.warn
    "Keeper Add-on export quarantined keeper=%s: %s" keeper_name
    (Lane_addon_tool_export.conflict_to_string conflict)) snapshot.conflicts;
  snapshot

let content_block (content : Mcp_protocol.Mcp_types.tool_content) =
  match content with
  | TextContent { text; _ } -> Llm_provider.Types.Text text
  | ImageContent { data; mime_type; _ } ->
      Llm_provider.Types.Image { source = Llm_provider.Types.Base64 data; media_type = mime_type }
  | AudioContent { data; mime_type; _ } ->
      Llm_provider.Types.Audio { source = Llm_provider.Types.Base64 data; media_type = mime_type }
  | ResourceContent _ | ResourceLinkContent _ ->
      Llm_provider.Types.Text
        (Yojson.Safe.to_string (Mcp_protocol.Mcp_types.tool_content_to_yojson content))

(* A worker's reply reaches the Keeper twice. Its content blocks become the
   result's [content_blocks], which is what a model reads. The whole reply
   becomes [data], which the ledger and the inline-size limit read. With the
   PNG in both, a DOS screen read put its base64 into [data] too, past the
   lane's inline limit (64 KiB for agent_core, 32 KiB for Claude Code, 16 KiB
   for the others), so every read wrote the same PNG to the blob store again.
   [data] keeps each media block's type, MIME type and size and drops its
   bytes. A failed result has no [content_blocks]; the DOS and MSX workers
   attach images to successful replies only. *)
let persist_media_block ~base_path ~keeper_name ~mime_type ~data =
  match Base64.decode data with
  | Error (`Msg _) -> None
  | Ok bytes ->
    let store = Attachment_store.create ~base_path in
    (match
       Attachment_store.put
         ~declared_mime:mime_type
         ~origin:Attachment_store.Tool_capture
         ~created_by:keeper_name
         ~retention:(Attachment_store.Ephemeral { keeper = keeper_name })
         store
         ~bytes
     with
     | Ok meta -> Some meta
     | Error err ->
       Log.Keeper.warn
         "Lane add-on media persistence skipped keeper=%s: %s"
         keeper_name
         (Attachment_store.put_error_to_string err);
       None)

let data_of_worker_result_with_store ?persist_media (result : Mcp_protocol.Mcp_types.tool_result) =
  let persisted_metas = ref [] in
  let media ~type_ ~mime_type ~data =
    let extra =
      match persist_media with
      | None -> []
      | Some persist ->
        (match persist ~mime_type ~data with
         | None -> []
         | Some (meta : Attachment_store.meta) ->
           persisted_metas := meta :: !persisted_metas;
           [ "attachment_id", `String meta.id
           ; "url", `String (Attachment_store.url_of_id meta.id)
           ; "artifact", `String meta.sha256
           ; "bytes", `Int meta.bytes
           ])
    in
    `Assoc
      ([ "type", `String type_
       ; "mimeType", `String mime_type
       ; "base64_chars", `Int (String.length data)
       ]
       @ extra)
  in
  let block (content : Mcp_protocol.Mcp_types.tool_content) =
    match content with
    | ImageContent { type_; data; mime_type; _ } -> media ~type_ ~mime_type ~data
    | AudioContent { type_; data; mime_type; _ } -> media ~type_ ~mime_type ~data
    | TextContent _ | ResourceContent _ | ResourceLinkContent _ ->
        Mcp_protocol.Mcp_types.tool_content_to_yojson content in
  (* A worker returns its value as [structuredContent] and, as MCP asks, once
     more serialized in a text block. [data] holds the value once: with both,
     it was twice the reply's size wherever it is stored or sent as the
     result's string. A text block with annotations stays, because they are
     not part of the value. *)
  let restates_structured (content : Mcp_protocol.Mcp_types.tool_content) =
    match content with
    | TextContent { text; annotations = None; _ } ->
      (match result.structured_content with
       | Some structured -> Keeper_mcp_content.restates_structured ~structured text
       | None -> false)
    | TextContent { annotations = Some _; _ }
    | ImageContent _ | AudioContent _ | ResourceContent _ | ResourceLinkContent _ -> false
  in
  match Mcp_protocol.Mcp_types.tool_result_to_yojson result with
  | `Assoc fields ->
      let kept =
        List.filter (fun content -> not (restates_structured content)) result.content
      in
      let updated =
        List.map (function
          | "content", _ -> "content", `List (List.map block kept)
          | field -> field) fields
      in
      let attachment_fields =
        match List.rev !persisted_metas with
        | [] -> []
        | metas ->
          [ "attachments", `List (List.map Attachment_store.meta_to_wire_json metas) ]
      in
      `Assoc (updated @ attachment_fields)
  | json -> json

let data_of_worker_result (result : Mcp_protocol.Mcp_types.tool_result) =
  data_of_worker_result_with_store result

let success_observer = Atomic.make (fun ~config:_ ~keeper_name:_ ~tool_name:_ _ -> None)

let install_success_observer observe = Atomic.set success_observer observe

let call ~config ~keeper_name ~(export : Lane_addon_tool_export.t) ~arguments =
  let start_time = Tool_timing.start () in
  let tool_name = export.tool.name in
  let finish result = Keeper_tool_execution.of_tool_result result in
  match Machine_addon_host.call ~principal:(Lane_addon_call_context.Keeper keeper_name) ~config
      ~access:(Lane_addon_sources.Keeper keeper_name)
      ~reserved:(Unified_tool_registry.reserved_tool_names ())
      ~export ~arguments with
    | Error (Lane_addon_runtime.Host_refusal refusal) ->
        let class_, message = match refusal with
          | Lane_addon_call_context.Rejected message | Activity_disabled message -> Tool_result.Workflow_rejection, message
          | Unavailable message | Activity_unobserved message -> Tool_result.Runtime_failure, message in
        Tool_result.make_err ~tool_name ~start_time ~class_
          ~effect_disposition:Tool_result.Proven_pre_effect message
        |> finish
    | Error (Lane_addon_runtime.Unavailable message) ->
        Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect message
        |> finish
    | Error (Lane_addon_runtime.Outcome_unknown message) ->
        Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Runtime_failure message
        |> finish
    | Ok result ->
        let persist_media =
          match result.is_error with
          | Some true -> None
          | None | Some false ->
            Some (persist_media_block ~base_path:config.Workspace.base_path ~keeper_name)
        in
        let data = data_of_worker_result_with_store ?persist_media result in
        match result.is_error with
        | Some true ->
            let class_, effect_disposition = Lane_addon_tool_result.failure result in
            Tool_result.make_err ~tool_name ~start_time ~class_ ~effect_disposition
              ?metadata:result._meta ~data (Agent_core.Mcp.text_of_tool_result result)
            |> finish
        | None | Some false ->
            let already_observed_by =
              Option.bind result.structured_content
                (Atomic.get success_observer ~config ~keeper_name ~tool_name)
            in
            Tool_result.make_ok ~tool_name ~start_time ~data
              ?metadata:result._meta ~content_blocks:(List.map content_block result.content) ()
            |> Keeper_tool_execution.of_tool_result ?already_observed_by
