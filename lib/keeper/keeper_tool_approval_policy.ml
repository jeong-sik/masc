module Descriptor = Keeper_tool_descriptor

type verdict =
  | Ask of { because : string }
  | Run

let unclassifiable_because = "no descriptor declares what this tool does"
let leaves_masc_because = "this call reaches outside masc"

type undescribed =
  | Control
  | Attached_service of Keeper_identity_tool_index.use
  | Addon_export of Lane_addon_tool_export.t
  | Machine_tool of Machine_tools.served
  | Unknown

let descriptor_for tool_name =
  match Descriptor.descriptors_for_internal tool_name with
  | descriptor :: _ -> Some descriptor
  | [] -> Descriptor.find_public tool_name
;;

let producer_authorizes descriptor ~input =
  match descriptor.Descriptor.runtime_handler with
  | Descriptor.Tool_execute
  | Descriptor.Tool_write_file
  | Descriptor.Tool_edit_file
  | Descriptor.Tool_web_search
  | Descriptor.Tool_web_fetch -> true
  | Descriptor.Tool_peer_artifact ->
      (* A registered share can deliver a new file to other people. The
         operator's Auto approval precedes, and never replaces, its grant.
         Incoming writes still go through the sandbox writer. *)
      (match Keeper_peer_artifact_request.of_json input with
       | Ok (To_host {folder = Shared _; _}) | Error _ -> false
       | Ok (Storage_list | Host_list _ | To_host {folder = Private; _}
            | From_host _ | Export _ | Attach _ | Materialize _) -> true)
  | Descriptor.Tool_search_files
  | Descriptor.Tool_read_file
  | Descriptor.Tool_lane_status
  | Descriptor.Tool_tools_list
  | Descriptor.Tool_capability_search
  | Descriptor.Tool_context_status
  | Descriptor.Tool_artifact_read
  | Descriptor.Tool_skill_validate
  | Descriptor.Tool_identity_link
  | Descriptor.Tool_identity_resource
  | Descriptor.Tool_identity_rest
  | Descriptor.Tool_artifact_draft
  | Descriptor.Tool_artifact_publish
  | Descriptor.Tool_skill_publish
  | Descriptor.Tool_skill_update
  | Descriptor.Tool_workspace_memory_read
  | Descriptor.Tool_memory_search
  | Descriptor.Tool_memory_retract
  | Descriptor.Tool_memory_write
  | Descriptor.Tool_constitution_write
  | Descriptor.Tool_constitution_read
  | Descriptor.Tool_constitution_remove
  | Descriptor.Tool_wiki_search
  | Descriptor.Tool_wiki_read
  | Descriptor.Tool_surface_read
  | Descriptor.Tool_surface_post
  | Descriptor.Tool_surface_react
  | Descriptor.Tool_surface_start_thread
  | Descriptor.Tool_surface_slack_session
  | Descriptor.Tool_ide_annotate
  | Descriptor.Tool_voice_dispatch
  | Descriptor.Tool_task_dispatch
  | Descriptor.Tool_board_dispatch
  | Descriptor.Tool_masc_task_dispatch
  | Descriptor.Tool_masc_plan_dispatch
  | Descriptor.Tool_masc_run_dispatch
  | Descriptor.Tool_masc_agent_dispatch
  | Descriptor.Tool_masc_workspace_dispatch
  | Descriptor.Tool_masc_misc_dispatch
  | Descriptor.Tool_browser_tabs
  | Descriptor.Tool_browser_read
  | Descriptor.Tool_browser_goto
  | Descriptor.Tool_browser_act
  | Descriptor.Tool_browser_interact
  | Descriptor.Tool_masc_agent_timeline_dispatch
  | Descriptor.Tool_masc_schedule_dispatch
  | Descriptor.Tool_keeper_code_query_dispatch
  | Descriptor.Tool_receipt_wait
  | Descriptor.Tool_keeper_fork_dispatch
  | Descriptor.Tool_keeper_check_dispatch
  | Descriptor.Tool_masc_keeper_dispatch
  | Descriptor.Tool_masc_file_dispatch
  | Descriptor.Tool_masc_wiki_dispatch
  | Descriptor.Tool_analyze_image
  | Descriptor.Tool_read_image
  | Descriptor.Tool_generate_image
  | Descriptor.Tool_music_render
  | Descriptor.Tool_lane_addon _
  | Descriptor.Tool_machine _ -> false
;;

let undescribed_kind ~identity_tool_index tool_name =
  if String.equal tool_name Keeper_instruction_skill.skill_tool_name
     || String.equal tool_name Tools.identity_tool_search_schema.name
  then Control
  else (
    match Keeper_identity_tool_index.find identity_tool_index ~tool_name with
    | Some (Keeper_identity_tool_index.Service_tool use) -> Attached_service use
    | Some (Keeper_identity_tool_index.Addon_export export) -> Addon_export export
    | Some (Keeper_identity_tool_index.Machine_tool served) -> Machine_tool served
    | None -> Unknown)
;;

let undescribed_effect ~identity_tool_index ~tool_name =
  match undescribed_kind ~identity_tool_index tool_name with
  | Control -> Outside_text_laws.Within
  | Attached_service use -> Keeper_identity_tool_index.effect_kind use
  | Addon_export export -> Lane_addon_tool_export.effect_kind export
  | Machine_tool served -> Machine_tools.effect_kind served
  | Unknown -> Outside_text_laws.Writes_outside
;;

let verdict_of_effect = function
  | Outside_text_laws.Within -> Run
  | Answers_here | Posts_elsewhere | Hands_off | Persists | Writes_outside
  | Sends_to_network | Runs_code -> Ask { because = leaves_masc_because }
;;

let verdict_for ~identity_tool_index ~tool_name ~input =
  match descriptor_for tool_name with
  | None ->
    (match undescribed_kind ~identity_tool_index tool_name with
     | Control | Attached_service (Declared_read | Undeclared) -> Run
     | Addon_export export -> verdict_of_effect (Lane_addon_tool_export.effect_kind export)
     | Machine_tool served -> verdict_of_effect (Machine_tools.effect_kind served)
     | Unknown -> Ask { because = unclassifiable_because })
  | Some descriptor ->
    if producer_authorizes descriptor ~input
    then Run
    else
      (match Descriptor.readonly_for_input descriptor ~input with
       | Some true -> Run
       | Some false | None ->
         if descriptor.Descriptor.policy.Descriptor.leaves_masc
         then Ask { because = leaves_masc_because }
         else Run)
;;

let classifies ~identity_tool_index ~tool_name =
  match descriptor_for tool_name with
  | Some _ -> true
  | None ->
    (match undescribed_kind ~identity_tool_index tool_name with
     | Control | Attached_service (Declared_read | Undeclared) | Addon_export _ | Machine_tool _ -> true
     | Unknown -> false)
;;

let redact_input ~redact_text input =
  Approval_text_mask.redact_strings ~on_string:redact_text input
  |> Command_secret_mask.redact_json
;;

let mask_secret_keys ~scoped_review input =
  let input =
    match input with
    | `Assoc fields when scoped_review ->
      `Assoc
        (List.map
           (function
             | "arguments", `String text ->
               "arguments", `String (Secret_key_name.mask_json_text text)
             | field -> field)
           fields)
    | input -> input
  in
  Secret_key_name.mask_json input
;;

let printed_input ~redact_text input =
  redact_input ~redact_text input |> Yojson.Safe.to_string |> redact_text
;;

(* The question is one line. With a space for a line end, the command on the next
   line reads as an argument of this one, and a later mask takes its first word
   for the value of a header that ends the line. No mask takes a backslash for
   part of a value. *)
let mark_line_ends text =
  String.split_on_char '\n' text
  |> List.filter_map String_util.trim_nonempty
  |> String.concat {| \n |}
;;

let question_for ~redact_text ~tool_name ~input =
  let subject =
    Keeper_chat_tool_trail.tool_subject
      ~redact_text:(fun text -> mark_line_ends (redact_text text))
      ~args:(Yojson.Safe.to_string (redact_input ~redact_text input))
  in
  match subject with
  | None -> Printf.sprintf "Run %s?" tool_name
  | Some subject -> Printf.sprintf "Run %s on %s?" tool_name subject
;;
