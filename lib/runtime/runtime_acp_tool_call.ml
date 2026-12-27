open Runtime_acp_protocol
open Runtime_acp_driver
open Runtime_acp_profile
module Frame = Runtime_acp_tool_frame

let is_one_word text = Option.is_some (Frame.one_word (Some text))

(* --- What a call is called --- *)

(* Where a call's MCP identifier was read. The host fills [_meta.tool_name]
   and [name] with the name it registered the tool under. It writes [title]
   for display, often from the call's arguments ("Reading <path>",
   "bash: <command>"), so the model can shape it. *)
type identifier =
  | Host_tool_name of string
  | Display_title of string

let identifier_text = function
  | Host_tool_name text | Display_title text -> text
;;

let identifier_among ~meta_tool_name ~name ~title =
  match meta_tool_name, name, title with
  | Some text, _, _ | None, Some text, _ -> Some (Host_tool_name text)
  | None, None, Some text -> Some (Display_title text)
  | None, None, None -> None
;;

let identifier (call : Frame.t) =
  identifier_among ~meta_tool_name:call.meta_tool_name ~name:call.name ~title:call.title
;;

(* Whether a call of [kind] may name an MCP tool through this identifier. A
   title needs the kind hosts give an MCP call: a native tool whose title
   reads like an MCP name still carries the native tool's kind. A host's tool
   name needs only a kind the client knows, because a host may kind an MCP
   tool by what the tool does. muse acp asked permission for MASC's
   keeper_artifact_read and Read with kind [read], for keeper_memory_search,
   keeper_capability_search, masc_board_search and Grep with kind [search],
   and for Write with kind [edit] (56 frames, 2026-11-26 and 27).
   [Tool_unknown] is also the mark of a conflict
   {!Runtime_acp_tool_frame.merge} found, so it never admits.
   This decides which kinds may carry an MCP call. *)
let kind_admits_mcp_identifier ~kind identifier =
  match identifier, kind with
  | (Host_tool_name _ | Display_title _), (None | Some (Tool_vendor_mcp | Tool_other)) -> true
  | ( Host_tool_name _
    , Some
        ( Tool_read | Tool_edit | Tool_delete | Tool_move | Tool_search | Tool_execute | Tool_think
        | Tool_fetch | Tool_switch_mode ) ) -> true
  | ( Display_title _
    , Some
        ( Tool_read | Tool_edit | Tool_delete | Tool_move | Tool_search | Tool_execute | Tool_think
        | Tool_fetch | Tool_switch_mode ) ) -> false
  | (Host_tool_name _ | Display_title _), Some (Tool_unknown _) -> false
;;

(* --- The paths a call reads --- *)

let read_path_keys =
  [ "Path"
  ; "path"
  ; "file_path"
  ; "filePath"
  ; "AbsolutePath"
  ; "absolute_path"
  ; "target_file"
  ; "TargetFile"
  ; "DirectoryPath"
  ; "directory_path"
  ; "SearchPath"
  ; "search_path"
  ]
;;

(* Every path the call names, or [None] when it names none or its input holds
   something that is not understood: then MASC cannot tell all it reads. *)
let read_paths (call : Frame.t) =
  let open Option.Syntax in
  let* paths_in_input =
    match call.raw_input with
    | None | Some (`Assoc []) -> Some []
    | Some (`Assoc fields) ->
      let named = List.filter (fun (key, _) -> List.mem key read_path_keys) fields in
      let paths =
        List.filter_map
          (function
            | _, `String path when String.trim path <> "" -> Some path
            | _ -> None)
          named
      in
      if List.is_empty named || List.compare_lengths paths named <> 0 then None else Some paths
    | Some _ -> None
  in
  match call.locations @ paths_in_input with
  | [] -> None
  | _ :: _ as paths -> Some paths
;;

(* A path a [Native_read] host may read: absolute, resolvable, and inside one
   of its folders once resolved, so a link or [..] that leads out is
   refused. A relative path or one that does not resolve is refused: MASC
   cannot tell what the host would open. *)
let read_path_within ~read_roots raw =
  (not (Filename.is_relative raw))
  && (not (String.contains raw '\000'))
  &&
  match Unix.realpath raw with
  | exception Unix.Unix_error _ -> false
  | canonical ->
    List.exists
      (fun root -> Runtime_antigravity_policy.path_is_within ~root canonical)
      read_roots
;;

let is_file_read (call : Frame.t) =
  match call.name with
  | None | Some "read_file" -> Option.equal equal_tool_kind call.kind (Some Tool_read)
  | Some _ -> false
;;

(* --- The ways hosts write an MCP tool's name --- *)

let mcp_tool (server, tool_name) = Mcp_tool { server = Explicit_server server; tool_name }

(* [<server><between><tool>], cut at the first [between]. *)
let server_and_tool ~between text =
  match String_util.find_substring text between with
  | Some at when at > 0 && at + String.length between < String.length text ->
    let tool_at = at + String.length between in
    Some (String.sub text 0 at, String.sub text tool_at (String.length text - tool_at))
  | Some _ | None -> None
;;

let after ~prefix text =
  if String.starts_with ~prefix text
  then (
    let from = String.length prefix in
    Some (String.sub text from (String.length text - from)))
  else None
;;

(* [<server>_<tool>] for the one server MASC gave the host. An underscore may
   also be inside either name, so the server has to be known. *)
let tool_of_our_server ~mcp_server_name text =
  match mcp_server_name with
  | None | Some "" -> None
  | Some server ->
    (match after ~prefix:(server ^ "_") text with
     | None | Some "" -> None
     | Some tool -> Some (server, tool))
;;

(* [mcp(<server>/<tool>)] or [mcp(<server>:<tool>)], which Antigravity ACP
   writes (including with [kind = "execute"]). *)
let read_paren_wrapper text =
  let text = String.trim text in
  match after ~prefix:"mcp(" text with
  | Some rest when String.ends_with ~suffix:")" rest && is_one_word text ->
    let inside = String.sub rest 0 (String.length rest - 1) in
    let holds_any marks name = String.exists (String.contains marks) name in
    let cut_at between =
      match server_and_tool ~between inside with
      | Some (server, tool) when not (holds_any "/:" server || holds_any "/:()" tool) ->
        Some (mcp_tool (server, tool))
      | Some _ | None -> None
    in
    (match cut_at "/" with
     | Some _ as call -> call
     | None -> cut_at ":")
  | Some _ | None -> None
;;

let read_syntax ~mcp_server_name ~kind text = function
  (* These are more than a name: see the readers of whole calls below. *)
  | Mcp_call_wrapper | Mcp_paren_wrapper | Grok_use_tool_wrapper -> None
  | Mcp_double_underscore ->
    Option.bind (after ~prefix:"mcp__" text) (server_and_tool ~between:"__") |> Option.map mcp_tool
  | Mcp_dot_prefix ->
    Option.bind (after ~prefix:"mcp_" text) (server_and_tool ~between:".") |> Option.map mcp_tool
  | Mcp_underscore_prefix ->
    Option.bind (after ~prefix:"mcp_" text) (tool_of_our_server ~mcp_server_name)
    |> Option.map mcp_tool
  | Server_underscore_prefix -> tool_of_our_server ~mcp_server_name text |> Option.map mcp_tool
  | Implicit_vendor_mcp_kind ->
    if Option.equal equal_tool_kind kind (Some Tool_vendor_mcp)
    then Some (Mcp_tool { server = Implicit_mcp_kind; tool_name = text })
    else None
;;

let declares driver syntax =
  List.exists
    (equal_mcp_identifier_syntax syntax)
    (profile_of_driver driver).mcp_identifier_syntaxes
;;

let warn_undeclared ~driver ~candidate syntax =
  Log.Runtime_agent.warn
    "rejecting cross-driver ACP MCP identifier %S (syntax %s not declared for driver %s)"
    candidate
    (show_mcp_identifier_syntax syntax)
    (driver_to_string driver)
;;

(* The prefixes that can only be an MCP tool's, whichever host writes them. *)
let mcp_prefixes = [ Mcp_double_underscore; Mcp_dot_prefix; Mcp_underscore_prefix ]

let read_qualified_name ~driver ~mcp_server_name ~kind text =
  let text = String.trim text in
  if String.equal text "" || (not (is_one_word text)) || String.starts_with ~prefix:"mcp(" text
  then None
  else (
    let read = read_syntax ~mcp_server_name ~kind text in
    let of_the_kind_alone = equal_mcp_identifier_syntax Implicit_vendor_mcp_kind in
    let declared =
      List.filter
        (fun syntax -> not (of_the_kind_alone syntax))
        (profile_of_driver driver).mcp_identifier_syntaxes
    in
    match List.find_map read declared with
    | Some _ as call -> call
    | None ->
      (* Another driver's prefix is refused before the kind is looked at, so
         that one paired with [kind = "mcp"] cannot skip the warning. What the
         driver declares did not read the name, so a prefix that does is one
         it does not declare. *)
      let foreign =
        List.filter (fun syntax -> Option.is_some (read syntax)) mcp_prefixes
      in
      List.iter (warn_undeclared ~driver ~candidate:text) foreign;
      if List.is_empty foreign && declares driver Implicit_vendor_mcp_kind
      then read Implicit_vendor_mcp_kind
      else None)
;;

(* --- Whole calls ---

   Each reader below knows one form of call. [None] is a call of another form.
   A call that has the form and breaks its rules is the host's own tool, and
   is not offered to the readers after it. *)

let native_tool (call : Frame.t) =
  Native_tool
    { name = Option.map identifier_text (identifier call)
    ; kind = call.kind
    ; read_paths = read_paths call
    }
;;

(* Mistral Vibe's own names in [_meta.tool_name] for the tools that stay inside
   its session (vibe 3.1.0, 2026-12-23). It names an MCP tool after its server,
   and below [Native_full] the allowlist admits MASC's server alone
   ({!vibe_enabled_tools}), so no other tool carries one of these names there. *)
let vibe_session_tool_of_name = function
  | "vibe.todo" -> Some Plan_list
  | "search_tool_functions" -> Some Mcp_tool_search
  | "self.sleep" | "self.wait" -> Some Session_wait
  | _ -> None
;;

let grok_session_tool_of_name name =
  match Runtime_grok_home.host_tool_of_name name with
  | Some Runtime_grok_home.Todo_write -> Some Plan_list
  | Some Runtime_grok_home.Search_tool -> Some Mcp_tool_search
  | Some Runtime_grok_home.(Use_tool | Read_file | Grep | Image_gen) | None -> None
;;

(* A host tool that touches only the host's own session.

   Grok Build asks before its plan list ([todo_write], kind think) and its
   MCP tool search ([search_tool], kind other) once an [ask] rule applies
   (Runtime_grok_home, grok 1.0.92, 2026-11-30). Neither reads a file, runs a
   command or reaches the network; [search_tool] reads the schemas of the MCP
   servers the session has. Mistral Vibe reports the same tools with kind
   other, and its own compaction as a checkpoint with kind think.
   Only the host's structured name in [_meta] counts, and only with no kind,
   think or other: a kind that reads, edits, runs or fetches, or the conflict
   mark [Tool_unknown], leaves the call native. The kind alone says nothing:
   Vibe's sub-agents are think too. Muse Code's compaction carries no such
   name ({!report_muse_compactions}). *)
let host_session_tool ~driver (call : Frame.t) =
  let tool =
    match call.kind, driver with
    | (None | Some (Tool_think | Tool_other)), Grok_build ->
      Option.bind call.meta_tool_name grok_session_tool_of_name
    | (None | Some (Tool_think | Tool_other)), Mistral_vibe ->
      (match call.checkpoint, call.meta_tool_name with
       | Some Frame.Compaction_checkpoint, None when Option.is_none call.name ->
         Some Context_compaction
       | None, Some name -> vibe_session_tool_of_name name
       | Some Frame.(Compaction_checkpoint | Other_checkpoint _), (Some _ | None) | None, None ->
         None)
    | (None | Some (Tool_think | Tool_other)), (Antigravity | Kimi_code | Muse_code) -> None
    | ( Some
          ( Tool_read | Tool_edit | Tool_delete | Tool_move | Tool_search | Tool_execute
          | Tool_fetch | Tool_switch_mode | Tool_vendor_mcp | Tool_unknown _ )
      , (Grok_build | Mistral_vibe | Antigravity | Kimi_code | Muse_code) ) -> None
  in
  Option.map (fun tool -> Host_session_tool { tool; name = call.meta_tool_name }) tool
;;

(* A read of what the host itself saved for its session: every path the call
   names is a file inside [saved_results_root], once links and [..] are
   resolved. A call that names an MCP server is that server's. *)
let saved_result_read ~saved_results_root (call : Frame.t) =
  match saved_results_root with
  | Some root when is_file_read call && Option.is_none call.meta_server_name ->
    (match read_paths call with
     | Some (_ :: _ as paths) when List.for_all (read_path_within ~read_roots:[ root ]) paths ->
       Some (Host_session_tool { tool = Saved_result_read; name = call.name })
     | Some _ | None -> None)
  | Some _ | None -> None
;;

(* The native tool through which Grok Build calls an MCP tool. *)
let grok_use_tool_name = Runtime_grok_home.host_tool_name Runtime_grok_home.Use_tool

(* The kind a Grok [use_tool] keeps when MASC cannot read it as an MCP
   call, so no kind the host sent can make it pass as a read. *)
let grok_unread_use_tool_kind = "use_tool:unread"

(* Grok Build's [use_tool] (see the Grok_build profile): the host names the
   MCP tool as [<server>__<tool>] in [rawInput.tool_name]. Only a call whose
   host name is [use_tool] and only under a driver that declares the wrapper
   is read this way. [rawInput.tool_name] is the call's identity;
   {!Runtime_acp_tool_frame.merge} marks frames that disagree on it. The title
   is checked only as the merge kept it, which is the first frame's: it
   catches a lone permission frame whose title names another tool. A call that
   is not read as an MCP tool stays a native [use_tool] of kind
   [Tool_unknown], which only [Allow_all] admits, whatever kind the host sent.
   This decides which server and tool a Grok MCP call is judged as. *)
let grok_use_tool ~driver (call : Frame.t) =
  if declares driver Grok_use_tool_wrapper
     && Option.equal String.equal call.meta_tool_name (Some grok_use_tool_name)
  then (
    let title_agrees tool =
      match call.title with
      | None -> true
      | Some title -> String.equal title grok_use_tool_name || String.equal title tool
    in
    let named =
      match Option.bind call.raw_input (first_non_empty_json_string [ "tool_name" ]) with
      | Some tool when Frame.kind_may_wrap_mcp_call call.kind && is_one_word tool && title_agrees tool
        -> server_and_tool ~between:"__" tool
      | Some _ | None -> None
    in
    match named with
    | Some named -> Some (mcp_tool named)
    | None ->
      Some
        (Native_tool
           { name = Some grok_use_tool_name
           ; kind = Some (Tool_unknown grok_unread_use_tool_kind)
           ; read_paths = read_paths call
           }))
  else None
;;

(* The structured proxy Antigravity calls an MCP tool through. *)
let call_mcp_tool_name = "call_mcp_tool"

let antigravity_mcp_call ~driver (call : Frame.t) =
  let name = Option.map identifier_text (identifier call) in
  let input keys = Option.bind call.raw_input (first_non_empty_json_string keys) in
  if not (Option.equal String.equal name (Some call_mcp_tool_name))
  then None
  else if not (declares driver Mcp_call_wrapper)
  then (
    Log.Runtime_agent.warn
      "rejecting cross-driver call_mcp_tool wrapper under driver %s"
      (driver_to_string driver);
    Some (native_tool call))
  else (
    match
      ( input [ "ServerName"; "serverName"; "server_name"; "mcp_server" ]
      , input [ "ToolName"; "toolName"; "tool_name"; "name" ] )
    with
    | Some server, Some tool
      when Frame.kind_may_wrap_mcp_call call.kind
           && is_one_word server
           && is_one_word tool
           && Option.fold ~none:true ~some:(String.equal server) call.meta_server_name ->
      Some (mcp_tool (server, tool))
    | (Some _ | None), (Some _ | None) -> Some (native_tool call))
;;

(* A call whose [_meta] names a server is that server's or native. It is not
   read any further, so a foreign server cannot pass as
   [Implicit_mcp_kind] by leaving out [_meta.tool_name].
   This admits [_meta.server_name]'s server for any driver. No recorded host
   sends that field. *)
let call_of_named_server (call : Frame.t) =
  Option.map
    (fun server ->
       match
         identifier_among
           ~meta_tool_name:(Frame.one_word call.meta_tool_name)
           ~name:(Frame.one_word call.name)
           ~title:(Frame.one_word call.title)
       with
       | Some tool when kind_admits_mcp_identifier ~kind:call.kind tool ->
         mcp_tool (server, identifier_text tool)
       | Some _ | None -> native_tool call)
    call.meta_server_name
;;

let canonical_managed_schema_file ~schema_dir raw_path =
  if String.trim raw_path = ""
     || Filename.is_relative raw_path
     || String.contains raw_path '\000'
  then None
  else (
    try
      let canonical = Unix.realpath raw_path in
      let stat = Unix.lstat canonical in
      let base = Filename.basename canonical in
      if stat.Unix.st_kind = Unix.S_REG
         && String.equal (Filename.dirname canonical) schema_dir
         && Runtime_antigravity_policy.path_is_within ~root:schema_dir canonical
         && (not (String.equal canonical schema_dir))
         && (Filename.check_suffix base ".json" || String.equal base "instructions.md")
      then Some canonical
      else None
    with
    | Unix.Unix_error _ -> None)
;;

(* A read-only look at an MCP tool's schema: one file, a direct child of this
   client's MASC-owned [<gemini_dir>/antigravity-cli/mcp/<server>] folder. *)
let managed_schema_read ~managed_schema_root (call : Frame.t) =
  let open Option.Syntax in
  match managed_schema_root with
  | Some (mcp_server_name, schema_dir) when is_file_read call ->
    let* paths = read_paths call in
    (match List.map (canonical_managed_schema_file ~schema_dir) paths with
     | Some path :: rest when List.for_all (Option.equal String.equal (Some path)) rest ->
       Some (Managed_mcp_schema_read { mcp_server_name; path })
     | Some _ :: _ | None :: _ | [] -> None)
  | Some _ | None -> None
;;

(* An MCP tool by its name alone, in one of the ways the driver declares
   ([driver_profile.mcp_identifier_syntaxes]). *)
let call_by_name ~driver ~mcp_server_name (call : Frame.t) =
  let open Option.Syntax in
  let* identifier = identifier call in
  let text = identifier_text identifier in
  match read_paren_wrapper text with
  | Some tool ->
    if not (Frame.kind_may_wrap_mcp_call call.kind)
    then None
    else if declares driver Mcp_paren_wrapper
    then Some tool
    else (
      warn_undeclared ~driver ~candidate:text Mcp_paren_wrapper;
      None)
  | None ->
    if kind_admits_mcp_identifier ~kind:call.kind identifier
    then read_qualified_name ~driver ~mcp_server_name ~kind:call.kind text
    else None
;;

let classify_tool_call ~driver ?managed_schema_root ?saved_results_root ?mcp_server_name call =
  (* The first that knows the call decides. *)
  let readers =
    [ host_session_tool ~driver
    ; saved_result_read ~saved_results_root
    ; grok_use_tool ~driver
    ; antigravity_mcp_call ~driver
    ; call_of_named_server
    ; managed_schema_read ~managed_schema_root
    ; call_by_name ~driver ~mcp_server_name
    ]
  in
  match List.find_map (fun read -> read call) readers with
  | Some identity -> identity
  | None -> native_tool call
;;

let classify_tool_call_json
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      json
  =
  Frame.parse json
  |> classify_tool_call ~driver ?managed_schema_root ?saved_results_root ?mcp_server_name
;;

let is_acp_image_generation_tool_name raw =
  match String.lowercase_ascii (String.trim raw) with
  | "image_generation"
  | "generate_image"
  | "image_gen"
  | "create_image"
  | "dall_e"
  | "imagen" -> true
  | _ -> false
;;

let acp_tool_identity_emits_generated_media = function
  | Mcp_tool _ | Managed_mcp_schema_read _ | Host_session_tool _ -> false
  | Native_tool { name = Some name; _ } -> is_acp_image_generation_tool_name name
  | Native_tool { name = None; _ } -> false
;;
