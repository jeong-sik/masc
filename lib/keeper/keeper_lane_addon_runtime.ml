let snapshot ~config ~keeper_name =
  let snapshot = Lane_addon_exports.tool_export_snapshot ~config
    ~access:(Lane_addon_sources.Keeper keeper_name)
    ~reserved:(Unified_tool_registry.reserved_tool_names ()) in
  List.iter (fun conflict -> Log.Keeper.warn
    "Keeper Add-on export quarantined keeper=%s: %s" keeper_name
    (Lane_addon_tool_export.conflict_to_string conflict)) snapshot.conflicts;
  snapshot

let may_use_mac_apps ~base_path ~keeper_name =
  match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name with
  | Ok { mac_apps = Some true; _ } -> true
  | Ok { mac_apps = Some false | None; _ } | Error _ -> false

let withheld_skill_sources ~config ~keeper_name =
  Lane_addon_exports.withheld_skill_sources ~config ~access:(Lane_addon_sources.Keeper keeper_name)

let still_starting ~config ~keeper_name =
  Lane_addon_configuration_pass.still_starting ~config ~access:(Lane_addon_sources.Keeper keeper_name)

let wait_before_turn ~config ~keeper_name start =
  match Keeper_lane_start.check start ~still_starting:(fun () -> still_starting ~config ~keeper_name) with
  | Open -> None
  | Wait remaining -> Some (Float.min remaining (Env_config.KeeperKeepalive.sleep_chunk_sec ()))
  | Expired ->
    Log.Keeper.warn ~keeper_name
      "%s: the server has not finished starting the Add-ons; this Keeper's turns open without the tools of those still missing"
      keeper_name;
    None
;;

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

let store_file ~base_path ~mime blob =
  let open Result.Syntax in
  let* bytes = Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    Keeper_mcp_content.decode_base64 blob) in
  let size = String.length bytes in
  if size > Tool_blob_store.max_served_bytes then
    Error (Printf.sprintf "%d bytes is over the limit of %d bytes"
      size Tool_blob_store.max_served_bytes)
  else
    match Tool_blob_store.put_durable (Tool_blob_store.create ~base_path) ~bytes ~mime with
    | file -> Ok (Tool_output.with_preview file "")
    | exception Sys_error detail -> Error detail

(* What the Keeper reads in a file's place. MCP gives an embedded resource a
   URI and no name, so the whole URI names the file. The marker is a text of
   its own: the blob store's collection counts a transcript's text as a
   reference only when all of it is a marker. *)
let file_texts ~base_path (resource : Mcp_protocol.Mcp_types.embedded_resource) blob =
  let declared = Option.value resource.mime_type ~default:"" in
  let type_ = if String.equal (String.trim declared) "" then "no type given" else declared in
  match store_file ~base_path ~mime:(Keeper_mcp_content.external_blob_mime declared) blob with
  | Ok file ->
      [ Printf.sprintf
          "File %s (%s, %d bytes) is stored. keeper_artifact_transfer action=materialize \
           writes it to a path in your sandbox; pass the sha256 below as its artifact."
          resource.uri type_ file.Tool_output.bytes
      ; Tool_output.encode_for_agent_core (Tool_output.Stored file) ], Some file
  | Error reason ->
      [ Printf.sprintf "File %s (%s) was not stored: %s." resource.uri type_ reason ], None

(* A file in a worker's reply is an embedded resource with a [blob]. It is
   stored before anything else reads the reply and its texts take its place, so
   its base64 is in no content block, no [data] and no failure message. *)
let store_files ~base_path (result : Mcp_protocol.Mcp_types.tool_result) =
  let stored (content : Mcp_protocol.Mcp_types.tool_content) =
    match content with
    | ResourceContent { type_; resource = ({ blob = Some blob; _ } as resource); annotations } ->
        let texts, file = file_texts ~base_path resource blob in
        let texts = List.map (fun text ->
          Mcp_protocol.Mcp_types.make_text_content ?annotations text) texts in
        let beside = match resource.text with
          | None -> []
          | Some _ ->
              [ Mcp_protocol.Mcp_types.ResourceContent
                  { type_; resource = { resource with blob = None }; annotations } ] in
        beside @ texts, Option.to_list file
    | ResourceContent { resource = { blob = None; _ }; _ }
    | TextContent _ | ImageContent _ | AudioContent _ | ResourceLinkContent _ -> [ content ], []
  in
  let contents, files = List.split (List.map stored result.content) in
  { result with content = List.concat contents }, List.concat files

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
  (* Decoding and saving are one job. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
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

(* A worker can say whom a block is for. A picture that is not for the user is
   what the Keeper looked at. It is stored like any other, so that the Keeper can
   read it again and the call can show it, but the reply hands over no such file. *)
let is_for_the_user = function
  | Some { Mcp_protocol.Mcp_types.audience = Some roles; priority = _ } ->
    List.mem Mcp_protocol.Mcp_types.User roles
  | Some { audience = None; priority = _ } | None -> true

type stored_media = { meta : Attachment_store.meta; for_the_user : bool }

let handed_over stored =
  List.filter_map (fun { meta; for_the_user } -> if for_the_user then Some meta else None) stored

let data_of_worker_result_with_store ?persist_media (result : Mcp_protocol.Mcp_types.tool_result) =
  let persisted = ref [] in
  let media ~type_ ~mime_type ~data ~annotations =
    let extra =
      match persist_media with
      | None -> []
      | Some persist ->
        (match persist ~mime_type ~data with
         | None -> []
         | Some (meta : Attachment_store.meta) ->
           persisted := { meta; for_the_user = is_for_the_user annotations } :: !persisted;
           [ "attachment_id", `String meta.id
           ; "url", `String (Attachment_store.url_of_id meta.id)
           ; "artifact", `String (Agent_core_sha256.to_hex meta.sha256)
           ; "bytes", `Int meta.bytes
           ; "width", Json_encode.int_opt meta.width
           ; "height", Json_encode.int_opt meta.height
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
    | ImageContent { type_; data; mime_type; annotations } -> media ~type_ ~mime_type ~data ~annotations
    | AudioContent { type_; data; mime_type; annotations } -> media ~type_ ~mime_type ~data ~annotations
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
      let stored = List.rev !persisted in
      let attachment_fields =
        match handed_over stored with
        | [] -> []
        | metas ->
          [ "attachments", `List (List.map Attachment_store.meta_to_wire_json metas) ]
      in
      `Assoc (updated @ attachment_fields), stored
  | json -> json, List.rev !persisted

let data_of_worker_result (result : Mcp_protocol.Mcp_types.tool_result) =
  fst (data_of_worker_result_with_store result)

(* [data] carries the stored media handles, but a client that sends
   [content_blocks] shows a model only those. One text block names the
   handles, so a later [keeper_image_read] can be given the image this
   result returned. *)
let stored_media_block = function
  | [] -> []
  | stored ->
    let handle { meta; for_the_user = _ } =
      Printf.sprintf "%s (%s)" meta.id (Attachment_store.mime_type_of_content meta.content)
    in
    [ Llm_provider.Types.Text
        (Printf.sprintf
           "Stored media, readable later with keeper_image_read attachment_id: %s"
           (String.concat ", " (List.map handle stored)))
    ]

let success_observer = Atomic.make (fun ~config:_ ~keeper_name:_ ~tool_name:_ _ -> None)

let install_success_observer observe = Atomic.set success_observer observe

let invoke ~model ~config ~keeper_name ~export ~arguments =
  Machine_addon_host.call ~principal:(Lane_addon_call_context.Keeper keeper_name) ~model ~config
    ~access:(Lane_addon_sources.Keeper keeper_name)
    ~reserved:(Unified_tool_registry.reserved_tool_names ()) ~export ~arguments

let explain ~config ~keeper_name ~export ~arguments =
  match
    Lane_addon_tool_call.explain ~principal:(Lane_addon_call_context.Keeper keeper_name) ~config
      ~access:(Lane_addon_sources.Keeper keeper_name)
      ~reserved:(Unified_tool_registry.reserved_tool_names ()) ~export ~arguments
  with
  | Ok (Some explained) -> Ok explained
  | Ok None -> Ok { Lane_addon_call_context.in_words = arguments; window = None }
  | Error
      ( Lane_addon_exports.Unavailable why | Outcome_unknown why
      | Host_refusal
          (Lane_addon_call_context.Rejected why | Unavailable why | Activity_disabled why | Activity_unobserved why) ) ->
    Error why

let complete ~config ~keeper_name ~tool_name ~start_time
    (result:(Mcp_protocol.Mcp_types.tool_result,Lane_addon_exports.tool_call_error) result) =
  let finish result = Keeper_tool_execution.of_tool_result result in
  match result with
    | Error (Lane_addon_exports.Host_refusal refusal) ->
        let class_, message = match refusal with
          | Lane_addon_call_context.Rejected message | Activity_disabled message -> Tool_result.Workflow_rejection, message
          | Unavailable message | Activity_unobserved message -> Tool_result.Runtime_failure, message in
        Tool_result.make_err ~tool_name ~start_time ~class_
          ~effect_disposition:Tool_result.Proven_pre_effect message
        |> finish
    | Error (Lane_addon_exports.Unavailable message) ->
        Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Workflow_rejection
          ~effect_disposition:Tool_result.Proven_pre_effect message
        |> finish
    | Error (Lane_addon_exports.Outcome_unknown message) ->
        Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Runtime_failure message
        |> finish
    | Ok result ->
        let result, files = store_files ~base_path:config.Workspace.base_path result in
        let persist_media =
          match result.is_error with
          | Some true -> None
          | None | Some false ->
            Some (persist_media_block ~base_path:config.Workspace.base_path ~keeper_name)
        in
        let data, stored = data_of_worker_result_with_store ?persist_media result in
        match result.is_error with
        | Some true ->
            let class_, effect_disposition = Lane_addon_tool_result.failure result in
            Tool_result.make_err ~tool_name ~start_time ~class_ ~effect_disposition
              ?metadata:result._meta ~data (Agent_core.Mcp.text_of_tool_result result)
            |> finish
            |> Keeper_tool_execution.with_retained_artifacts files
        | None | Some false ->
            let already_observed_by =
              Option.bind result.structured_content
                (Atomic.get success_observer ~config ~keeper_name ~tool_name)
            in
            Tool_result.make_ok ~tool_name ~start_time ~data
              ?metadata:result._meta
              ~content_blocks:(List.map content_block result.content @ stored_media_block stored) ()
            |> Keeper_tool_execution.of_tool_result ?already_observed_by
            |> Keeper_tool_execution.with_made_attachments (handed_over stored)
            |> Keeper_tool_execution.with_retained_artifacts files

let call ~config ~keeper_name ~(export:Lane_addon_tool_export.t) ~arguments =
  let start_time = Tool_timing.start () in
  invoke ~model:None ~config ~keeper_name ~export ~arguments
  |> complete ~config ~keeper_name ~tool_name:export.tool.name ~start_time

(* [tool_name] is what the model called: the export's own name, or the one the
   machines' tools share. *)
let call_export ~tool_name ~model ~config ~keeper_name ~surface ~(export:Lane_addon_tool_export.t) ~arguments =
  let start_time = Tool_timing.start () in
  let finish = complete ~config ~keeper_name ~tool_name ~start_time in
  let send = invoke ~model ~config ~keeper_name in
  let admitted = Keeper_capability_surface.find_addon_export surface in
  if not (Option.exists (fun held -> held == export) (admitted export.tool.name)) then
    Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      "Lane Add-on export is outside the frozen capability surface"
  else
  match send ~export ~arguments with
  | Error (Lane_addon_exports.Unavailable detail) as refused ->
      let live = (snapshot ~config ~keeper_name).exports in
      (match Keeper_addon_replacement.plan ~original:export ~arguments ~admitted ~live with
       | None -> finish refused
       | Some New_turn ->
           let message = Printf.sprintf
             "%s\nThis turn holds the old %s tool. The installation now serves it from a different worker. \
              The call was not forwarded. Do not retry it in this turn. If the work is still needed, \
              check the target and current state in a new turn before deciding what to do."
             detail tool_name in
           Keeper_tool_execution.failure_data ~class_:Tool_result.Workflow_rejection
             ~effect_disposition:Tool_result.Proven_pre_effect ~message
             (`Assoc ["code",`String "addon_tool_requires_new_turn"; "tool",`String tool_name])
       | Some (Read reader) -> finish (send ~export:reader ~arguments)
       | Some (Check {reader;scope;candidate;revision_field}) ->
           (* A second replacement between the check and dispatch is refused
              by the runtime's owner comparison. Never recurse on that result. *)
           (match send ~export:reader ~arguments:scope with
            | Ok {is_error=(None | Some false);structured_content=Some status;_} ->
                if Keeper_addon_replacement.confirms ~revision_field ~arguments ~status
                then finish (send ~export:candidate ~arguments)
                else
                  let message = Printf.sprintf
                    "The Add-on worker changed. %s was not sent. Review %s for this scope and include its current %s in a new call only if still needed."
                    export.tool.name reader.tool.name revision_field in
                  Keeper_tool_execution.failure_data ~class_:Tool_result.Workflow_rejection
                    ~effect_disposition:Tool_result.Proven_pre_effect ~message
                    (`Assoc ["code",`String "replacement_review_required";
                             "read_tool",`String reader.tool.name; "status",status])
            | (Error _ | Ok {is_error=Some true;_}) as failed ->
                complete ~config ~keeper_name ~tool_name:reader.tool.name ~start_time failed
            | Ok {is_error=(None | Some false);structured_content=None;_} ->
                Keeper_tool_execution.failure ~class_:Tool_result.Workflow_rejection
                  ~effect_disposition:Tool_result.Proven_pre_effect
                  (Printf.sprintf "The Add-on worker changed. %s was not sent. Read %s again before deciding."
                     export.tool.name reader.tool.name)))
  | (Ok _ | Error (Lane_addon_exports.Host_refusal _ | Outcome_unknown _)) as result ->
      finish result

let call_admitted ~model ~config ~keeper_name ~surface ~(export:Lane_addon_tool_export.t) ~arguments =
  call_export ~tool_name:export.tool.name ~model ~config ~keeper_name ~surface ~export ~arguments

let call_machine ~model ~config ~keeper_name ~surface ~served ~arguments =
  match Machine_tools.route served arguments with
  | Error refusal ->
      let { Lane_addon_exports.conflicts; unready; exports = _ } = snapshot ~config ~keeper_name in
      Keeper_tool_execution.failure ~class_:Tool_result.Workflow_rejection
        ~effect_disposition:Tool_result.Proven_pre_effect
        (Machine_tools.refusal_message ~conflicts ~unready served refusal)
  | Ok (export, arguments) ->
      let result = call_export ~tool_name:(Machine_tools.served_name served)
          ~model ~config ~keeper_name ~surface ~export ~arguments in
      (* The turn's events name the tool and not its machine, so what watches
         the machine is woken from here. *)
      Machine_addon_host.notify_activity ~config ~worker_tool:export.tool.name;
      result

let call_checked_webhook ~route ~recheck ~config ~keeper_name ~surface
    ~(export:Lane_addon_tool_export.t) ~arguments =
  let start_time = Tool_timing.start () in
  let admitted = Keeper_capability_surface.find_addon_export surface export.tool.name in
  if not (Option.exists (fun held -> held == export) admitted) then
    Error (Lane_addon_exports.Host_refusal
      (Lane_addon_call_context.Rejected "webhook tool is outside the frozen capability surface"))
  else
    Machine_addon_host.call_checked_webhook ~route ~recheck
      ~principal:(Lane_addon_call_context.Keeper keeper_name) ~config
      ~access:(Lane_addon_sources.Keeper keeper_name)
      ~reserved:(Unified_tool_registry.reserved_tool_names ()) ~export ~arguments
    |> Result.map (fun result -> complete ~config ~keeper_name
          ~tool_name:export.tool.name ~start_time (Ok result))
