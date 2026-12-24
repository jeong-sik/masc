type t =
  { conversation : (Keeper_turn_fragments.recent_messages, string) result
  ; autonomous_reply : (Keeper_turn_fragments.recent_messages, string) result
  }

let collect ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) =
  let trace_id = meta.runtime.trace_id in
  let session_dir = Keeper_types_support.keeper_session_dir config
      (Keeper_id.Trace_id.to_string trace_id) in
  match Keeper_session_record.(conversation ~trace_id
      (place ~base_path:config.base_path ~keeper_name:meta.name)) with
  | Error detail -> { conversation = Error detail; autonomous_reply = Error detail }
  | Ok conversation ->
    let read = Keeper_turn_fragments.read_recent_messages ~conversation ~session_dir in
    (* Same eight-message conversation window as direct-turn context, but tools
       cannot displace conversation and the messages retain their provenance.
       The latest autonomous conclusion is separate: it may contain the next
       step taken after the direct exchange. Neither is inferred open work. *)
    { conversation = read ~roles:[Agent_core.Types.User; Assistant] ~limit:8 Main
    ; autonomous_reply = read ~roles:[Agent_core.Types.Assistant] ~limit:1 Internal
    }

type transmission = Absent | Evidence of string | Preview of string | Unavailable of string

type audience = Request of Agent_core.Tool.t list | Operator_preview

let project ~base_path ~audience work =
  let evidence text = match audience with
    | Request _ -> Evidence text
    | Operator_preview -> Preview text in
  let message_json (observed : Keeper_turn_fragments.observed_message) =
    `Assoc
      [ "turn_ref", Ids.Turn_ref.to_yojson observed.turn_ref
      ; "recorded_at", `Float observed.recorded_at
      ; "source", (match observed.source with None -> `Null | Some s -> `String s)
      ; "message", Keeper_official_client_context_codec.(message_to_json Canonical_source) observed.message ] in
  let observed_json = function
    | Ok window -> `Assoc ["messages", `List (List.map message_json window.Keeper_turn_fragments.messages);
                           "prefix_omitted", `Bool window.prefix_omitted]
    | Error detail -> `Assoc ["unavailable", `String detail] in
  match work.conversation, work.autonomous_reply with
  | Ok {messages=[];prefix_omitted=false}, Ok {messages=[];prefix_omitted=false} -> Absent
  | (Ok { messages = []; prefix_omitted = false }, Ok { messages = []; prefix_omitted = true })
  | (Ok { messages = []; prefix_omitted = false }, Ok { messages = _::_; prefix_omitted = _ })
  | (Ok { messages = []; prefix_omitted = false }, Error _)
  | (Ok { messages = []; prefix_omitted = true }, _)
  | (Ok { messages = _::_; prefix_omitted = _ }, _) | (Error _, _) -> let bytes = Yojson.Safe.to_string (`Assoc
        ["recent_conversation", observed_json work.conversation;
         "latest_autonomous_reply", observed_json work.autonomous_reply]) in
    (* The existing artifact preview envelope is already safe to carry inline.
       Everything larger travels through its canonical reader: this is extra
       pinned context. *)
    if String.length bytes <= Tool_blob_store.preview_max then evidence bytes
    else match (match audience with
      | Operator_preview -> Ok ()
      | Request tools -> Keeper_recovery_transmission.require_reader tools) with
    | Error _ -> Unavailable "Recent-work excerpt requires the canonical artifact reader; this tool surface does not offer it. Use retained conversation; absence of this excerpt does not mean no work remains."
    | Ok () ->
      (try
         let marker = Tool_blob_store.put (Tool_blob_store.create ~base_path)
             ~bytes ~mime:"application/json" |> Tool_output.encode_for_agent_core in
         evidence (if String.length marker < String.length bytes then marker else bytes)
       with Sys_error detail -> Unavailable ("Recent-work artifact could not be stored: " ^ detail))


let transmit ~base_path ~tools work = project ~base_path ~audience:(Request tools) work
let preview ~base_path work = project ~base_path ~audience:Operator_preview work
