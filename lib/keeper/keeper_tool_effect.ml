module L = Outside_text_laws
module D = Keeper_tool_descriptor
module V = Keeper_tool_effect_vocabulary
module Channel = Keeper_continuation_channel

type 'a known = 'a V.known =
  | Before_call of 'a
  | At_handler

type t = V.t =
  | Known of
      { effect_kind : L.effect_kind known
      ; writers : Outside_text_writer.identity list known
      }
  | Unresolved

let known effect_kind writers = Known { effect_kind = Before_call effect_kind; writers }
let nothing = Before_call []
let unknown = Before_call [ L.Unknown_writer ]
let workspace = Before_call [ L.Workspace ]

type destination = Surface of [ `Post | `Reaction | `Slack_session ] | Question

type place = Discord_thread | Document | Draft | Speech

type handling =
  | Fixed of t
  | Placed of t * place
  | Addressed of destination

let classify ~command_writers ~file_writers (descriptor : D.t) input =
  let placed place kind writers = Placed (known kind writers, place) in
  let known kind writers = Fixed (known kind writers) in
  let name = descriptor.D.internal_name in
  match descriptor.D.runtime_handler with
  | D.Tool_lane_addon (export : Lane_addon_tool_export.t) ->
    known
      (Lane_addon_tool_export.effect_kind export)
      (Before_call
         (L.addon_writers
            [ Lane_addon_tool_export.installation_id export.owner, export.tool.name ]))
  | D.Tool_machine served ->
    (* The machine the call names is the one that answers it. A call that names
       none goes nowhere, and is judged as any of them. *)
    let kind, exports = match Machine_tools.route served input with
      | Ok (export, (_ : Yojson.Safe.t)) -> Lane_addon_tool_export.effect_kind export, [ export ]
      | Error (_ : Machine_tools.refusal) ->
        Machine_tools.effect_kind served, Machine_tools.served_exports served in
    known kind
      (Before_call
         (L.addon_writers
            (List.map (fun (export : Lane_addon_tool_export.t) ->
               Lane_addon_tool_export.installation_id export.owner, export.tool.name) exports)))
  | D.Tool_execute ->
    let stored_stdin = Keeper_tool_execute_typed_input.reads_stored_result input in
    known V.runs_command (command_writers ~stored_stdin)
  | D.Tool_search_files | D.Tool_read_file ->
    let given name = String.trim (Safe_ops.json_string ~default:"" name input) in
    let cwd = match given "cwd" with "" -> None | cwd -> Some cwd in
    known L.Within (file_writers ~path:(given "path") ~cwd)
  | D.Tool_edit_file | D.Tool_write_file | D.Tool_ide_annotate ->
    known V.writes_file nothing
  | D.Tool_lane_status | D.Tool_context_status | D.Tool_skill_validate
  | D.Tool_identity_link ->
    known L.Within nothing
  (* A read leaves the host for the service's own server and brings back what
     whoever wrote the document, or the record a REST read names, wrote. *)
  | D.Tool_identity_resource | D.Tool_identity_rest -> known L.Sends_to_network At_handler
  (* The listing describes the skills Keepers published, too. *)
  | D.Tool_tools_list | D.Tool_capability_search -> known L.Within unknown
  | D.Tool_peer_artifact -> Fixed (V.peer_artifact input)
  (* The blob store keeps no producer of a file. *)
  | D.Tool_artifact_read -> known L.Within unknown
  | D.Tool_artifact_draft -> Placed (V.artifact_draft input, Draft)
  | D.Tool_artifact_publish -> Placed (V.artifact_publish input, Document)
  | D.Tool_skill_publish | D.Tool_skill_update | D.Tool_memory_retract
  | D.Tool_memory_write | D.Tool_constitution_write | D.Tool_constitution_remove ->
    known L.Persists nothing
  | D.Tool_workspace_memory_read | D.Tool_memory_search
  | D.Tool_constitution_read | D.Tool_wiki_search | D.Tool_wiki_read ->
    known L.Within unknown
  (* Each message of a thread read carries its writer. *)
  | D.Tool_surface_read -> known L.Within At_handler
  | D.Tool_surface_post -> Addressed (Surface `Post)
  | D.Tool_surface_react -> Addressed (Surface `Reaction)
  | D.Tool_surface_slack_session -> Addressed (Surface `Slack_session)
  | D.Tool_surface_start_thread -> placed Discord_thread V.starts_thread nothing
  | D.Tool_voice_dispatch ->
    let module Voice = Keeper_tool_voice_runtime in
    (match Voice.command_of_string name with
     | Some Voice.Speak -> Placed (V.voice name, Speech)
     | Some (Voice.Clip | Voice.Listen | Voice.Agent) | None -> Fixed (V.voice name))
  | D.Tool_task_dispatch -> Fixed (V.task name)
  | D.Tool_board_dispatch -> Fixed (V.board name)
  | D.Tool_masc_task_dispatch -> Fixed (V.masc_task name)
  | D.Tool_masc_plan_dispatch -> Fixed (V.plan name)
  | D.Tool_masc_run_dispatch -> Fixed (V.run name)
  | D.Tool_masc_agent_dispatch -> Fixed (V.agent name)
  | D.Tool_masc_workspace_dispatch -> Fixed (V.workspace name)
  | D.Tool_masc_misc_dispatch ->
    (* The miscellaneous vocabulary leaves the question's destination to
       its handler. Its other operations already have a kind. *)
    (match V.misc descriptor input with
     | Known { effect_kind = At_handler; _ } -> Addressed Question
     | (Known { effect_kind = Before_call _; _ } | Unresolved) as res -> Fixed res)
  | D.Tool_web_search -> Fixed (V.web_search)
  | D.Tool_web_fetch -> Fixed (V.web_fetch)
  | D.Tool_browser_tabs | D.Tool_browser_read -> Fixed (V.browser_read)
  | D.Tool_browser_goto -> Fixed (V.browser_goto)
  | D.Tool_browser_act -> Fixed (V.browser_act input)
  | D.Tool_browser_interact -> Fixed (V.browser_interact)
  | D.Tool_masc_agent_timeline_dispatch -> Fixed (V.agent_timeline name)
  | D.Tool_masc_schedule_dispatch -> Fixed (V.schedule name)
  | D.Tool_keeper_fork_dispatch -> Fixed (V.fork name)
  | D.Tool_keeper_check_dispatch -> Fixed (V.check name)
  (* Both read the Keeper's own tree and no other place. *)
  | D.Tool_keeper_code_query_dispatch -> known (V.code_query input) workspace
  (* The awaited call's writers. *)
  | D.Tool_receipt_wait -> known L.Within At_handler
  | D.Tool_masc_keeper_dispatch -> Fixed (V.keeper name)
  | D.Tool_masc_file_dispatch -> Fixed (V.file name)
  | D.Tool_masc_wiki_dispatch -> Fixed (V.wiki name)
  | D.Tool_analyze_image | D.Tool_read_image -> Fixed (V.image_read ~file_writers input)
  (* The operator's image model, and a renderer on the host. Both keep what
     they made as an attachment. *)
  | D.Tool_generate_image | D.Tool_music_render -> known L.Persists nothing
;;

let of_call ~sandbox:(profile, mode) descriptor input =
  let command_writers ~stored_stdin =
    let offline = Keeper_types_profile_sandbox.command_is_offline profile mode in
    Before_call (L.command_writers offline stored_stdin)
  in
  (* Every account of an SSH host writes to its /tmp. A file there is anyone's
     text, as it is when a command prints it. *)
  let file_writers ~path ~cwd =
    if Keeper_sandbox_remote_lane.names_shared_tmp profile ~path ~cwd then unknown else workspace
  in
  match classify ~command_writers ~file_writers descriptor input with
  | Fixed res | Placed (res, _) -> res
  | Addressed _ -> Known { effect_kind = At_handler; writers = nothing }
;;

(* Reading just the kind, or the place, needs no sandbox facts about whose text
   comes in. *)
let handling =
  classify
    ~command_writers:(fun ~stored_stdin:(_ : bool) -> At_handler)
    ~file_writers:(fun ~path:(_ : string) ~cwd:(_ : string option) -> At_handler)
;;

let with_destination ~fixed ~resolve descriptor input =
  match handling descriptor input with
  | Addressed destination -> resolve destination
  | Fixed known | Placed (known, _) -> fixed (V.kind known)
;;

let place descriptor input =
  match handling descriptor input with
  | Placed (_, place) -> Some place
  | Fixed _ | Addressed _ -> None
;;

let same_thread a b = Option.equal String.equal a b

(* A Discord thread is in the channel it hangs from. *)
let discord_channel_of place =
  Option.value (Channel_gate_discord_state.parent_channel_of_thread ~channel_id:place)
    ~default:place
;;

let landing ~continuation target =
  match target, (continuation : Channel.t option) with
  | Keeper_surface_post.To_native (_ : Keeper_native_origin_reply.t), (_ : Channel.t option) ->
    L.In_the_conversation
  (* A dashboard post names no thread: whoever reads the dashboard thread the
     turn came from reads it. *)
  | Keeper_surface_post.To_dashboard, Some (Channel.Dashboard { thread_id = (_ : string) }) ->
    L.In_the_conversation
  | ( Keeper_surface_post.To_slack
        { channel_id; thread_ts; blocks = (_ : Keeper_surface_post.rich_block list option) }
    , Some (Channel.Slack here) ) ->
    let same_channel = String.equal channel_id here.channel_id in
    L.landing_of (same_channel && same_thread thread_ts here.thread_ts) same_channel
  | Keeper_surface_post.To_discord { channel_id }, Some (Channel.Discord here) ->
    L.landing_of
      (String.equal channel_id here.channel_id)
      (String.equal (discord_channel_of channel_id)
         (Option.value here.parent_channel_id ~default:(discord_channel_of here.channel_id)))
  | ( ( Keeper_surface_post.To_dashboard
      | Keeper_surface_post.To_slack _
      | Keeper_surface_post.To_discord _ )
    , ( Some
          ( Channel.Dashboard _ | Channel.Discord _ | Channel.Slack _ | Channel.Telegram _
          | Channel.Imessage _ | Channel.Gate _ | Channel.Keeper _ | Channel.Unrouted _ )
      | None ) ) ->
    L.In_another_channel
;;

let post_effect ~continuation target = L.landing_effect (landing ~continuation target)

(* A Slack reaction names a message, not its thread. A thread root is its
   own timestamp. For replies require the exact inbound message and surface.
   An outbound receipt records what we sent, not a new target for a reaction.
   Absent or conflicting evidence cannot establish that a reply is local. *)
let slack_reaction_effect ~base_path ~keeper_name ~continuation ~channel_id ~message_ts =
  match (continuation : Channel.t option) with
  | Some (Slack here) when String.equal channel_id here.channel_id ->
    if Option.equal String.equal here.thread_ts (Some message_ts) then L.Answers_here
    else
      let destination (row : Keeper_chat_store.chat_message) =
        match row.surface, row.external_message_id with
        | Some (Surface_ref.Slack item), Some id
          when Keeper_chat_store.Role.equal row.role User
               && String.equal message_ts id && String.equal channel_id item.channel_id
               && Option.equal String.equal here.team_id item.team_id ->
          Some (post_effect ~continuation
            (Keeper_surface_post.To_slack { channel_id; thread_ts = item.thread_ts; blocks = None }))
        | None, _ | Some (Surface_ref.Dashboard _ | Discord _ | Slack _ | Webhook _
                            | Agent | Broadcast | Gate _), _ -> None
      in
      (match
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Keeper_chat_store.load_result ~base_dir:base_path ~keeper_name)
       with
       | Error _ -> L.Posts_elsewhere
       | Ok rows ->
         match List.filter_map destination rows with
         | [] -> L.Posts_elsewhere
         | (_ :: _) as evidence ->
           if List.for_all (( = ) L.Answers_here) evidence
           then L.Answers_here
           else L.Posts_elsewhere)
  | None
  | Some (Channel.Slack _ | Dashboard _ | Discord _ | Telegram _ | Imessage _
         | Gate _ | Keeper _ | Unrouted _) -> L.Posts_elsewhere
;;

let ask_effect ~continuation ~asked =
  match continuation with
  | Some here when Channel.same_conversation here asked -> L.Answers_here
  | Some (_ : Channel.t) | None -> L.Posts_elsewhere
;;

(* A browser reads a backslash in a web address as a slash, so
   "https://host\\path" goes to that host. [source_host] refuses the text
   because curl reads another host in it. *)
let browser_url_writers ~url =
  let as_browsers_read = String.map (function '\\' -> '/' | c -> c) url in
  match Tool_misc_web_fetch.source_host as_browsers_read with
  | Some host -> [ L.Unknown_writer; L.Web_domain host ]
  | None -> [ L.Unknown_writer ]
;;

(* Extract normalized [Web_domain] hosts only from top-level document/tab URL
   metadata, never from nested page content, DOM elements, or body links
   (RFC §3.3). *)
let browser_result_domains data =
  let url_field_hosts fields =
    List.filter_map
      (fun (key, value) ->
         match key, value with
         | ("url" | "finalUrl" | "currentUrl" | "pageUrl"), `String raw ->
           Option.map (fun host -> L.Web_domain host) (Tool_misc_web_fetch.source_host raw)
         | _, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
           None)
      fields
  in
  let nested_object_urls fields key =
    match List.assoc_opt key fields with
    | Some (`Assoc inner) -> url_field_hosts inner
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) | None -> []
  in
  let tab_urls fields =
    match List.assoc_opt "tabs" fields with
    | Some (`List items) ->
      List.concat_map
        (function
          | `Assoc tab_fields -> url_field_hosts tab_fields
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> [])
        items
    | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) | None -> []
  in
  let raw_domains =
    match data with
    | `Assoc fields ->
      url_field_hosts fields
      @ nested_object_urls fields "page"
      @ nested_object_urls fields "tab"
      @ tab_urls fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
  in
  List.fold_left
    (fun acc writer ->
       if L.mem_identity Authz_types.User_id.equal String.equal acc writer
       then acc
       else writer :: acc)
    [] raw_domains
  |> List.rev
;;

let browser_result_writers ~tool_name data =
  L.Unknown_writer :: L.Addon_output ("browser", tool_name) :: browser_result_domains data
;;

let browser_tabs_result_writers ~tool_name data =
  let has_tabs =
    match data with
    | `Assoc fields ->
      (match List.assoc_opt "tabs" fields with
       | Some (`List (_ :: _)) -> true
       | Some (`List [] | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
       | None -> false)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
  in
  let domains = browser_result_domains data in
  if has_tabs || domains <> []
  then L.Unknown_writer :: L.Addon_output ("browser", tool_name) :: domains
  else []
;;

let attached_service = known L.Writes_outside unknown
let skill_reader = known L.Within At_handler
let tool_search = known L.Within unknown

let writers_before_call = function
  | Known { writers = Before_call writers; effect_kind = (_ : L.effect_kind known) } -> writers
  | Known { writers = At_handler; effect_kind = (_ : L.effect_kind known) } | Unresolved ->
    [ L.Unknown_writer ]
;;
