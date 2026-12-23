type permission_policy =
  | Allow_all
  | Allow_masc_mcp_only of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      }
  | Allow_read_and_masc_mcp of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      ; read_roots : read_root list
      }
  | Allow_host_image_generation
  | Deny_all

(* An absolute directory as [Unix.realpath] gives it, so a call's resolved
   path is compared with it component by component. *)
and read_root = string

let read_root_of_dir dir =
  if Filename.is_relative dir || String.contains dir '\000'
  then Error (Printf.sprintf "the read folder %S is not an absolute path" dir)
  else (
    match Unix.realpath dir with
    | exception Unix.Unix_error (error, _, _) ->
      Error (Printf.sprintf "the read folder %s: %s" dir (Unix.error_message error))
    | canonical ->
      (match (Unix.stat canonical).Unix.st_kind with
       | exception Unix.Unix_error (error, _, _) ->
         Error (Printf.sprintf "the read folder %s: %s" dir (Unix.error_message error))
       | Unix.S_DIR -> Ok canonical
       | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
         Error (Printf.sprintf "the read folder %s is not a directory" dir)))
;;

let permission_policy_of_posture ~mcp_server_name ~allowed_tool_names ~read_roots = function
  | Runtime_native_tools.Native_none ->
    Allow_masc_mcp_only { mcp_server_name; allowed_tool_names }
  | Runtime_native_tools.Native_read ->
    Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots }
  | Runtime_native_tools.Native_full -> Allow_all
;;

(* A host's own image tool under [Allow_host_image_generation]: a native tool
   named as one ({!is_acp_image_generation_tool_name}) whose frames carry no
   kind or [other]. Grok Build 1.0.92 asked for [image_gen] with kind
   [other] (2026-11-30). A kind that reads, edits, deletes, moves, runs or
   fetches, or the conflict mark [Tool_unknown], is not an image call. *)
let is_host_image_generation_call = function
  | Runtime_acp_protocol.Native_tool { name = Some name; kind = None | Some Runtime_acp_protocol.Tool_other; _ } ->
    Runtime_acp_tool_call.is_acp_image_generation_tool_name name
  | Runtime_acp_protocol.Native_tool
      { name = Some _
      ; kind =
          Some
            ( Runtime_acp_protocol.Tool_read
            | Runtime_acp_protocol.Tool_edit
            | Runtime_acp_protocol.Tool_delete
            | Runtime_acp_protocol.Tool_move
            | Runtime_acp_protocol.Tool_search
            | Runtime_acp_protocol.Tool_execute
            | Runtime_acp_protocol.Tool_think
            | Runtime_acp_protocol.Tool_fetch
            | Runtime_acp_protocol.Tool_switch_mode
            | Runtime_acp_protocol.Tool_vendor_mcp
            | Runtime_acp_protocol.Tool_unknown _ )
      ; _
      }
  | Runtime_acp_protocol.Native_tool { name = None; _ }
  | Runtime_acp_protocol.Mcp_tool _
  | Runtime_acp_protocol.Managed_mcp_schema_read _
  | Runtime_acp_protocol.Host_session_tool _ -> false
;;

(* A path a [Native_read] host may read: absolute, resolvable, and inside
   one of its folders once resolved, so a link or [..] that leads out is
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

(* A [think] call reads nothing. A read or search call is allowed when it
   names at least one path and every path it names is inside; one that
   names none, or whose input carries a path key MASC cannot read, is
   refused. *)
let native_read_allowed ~read_roots ~kind read_paths =
  match kind with
  | Some Runtime_acp_protocol.Tool_think -> true
  | Some (Runtime_acp_protocol.Tool_read | Runtime_acp_protocol.Tool_search) ->
    (match read_paths with
     | Some (_ :: _ as paths) -> List.for_all (read_path_within ~read_roots) paths
     | Some [] | None -> false)
  | Some
      ( Runtime_acp_protocol.Tool_edit
      | Runtime_acp_protocol.Tool_delete
      | Runtime_acp_protocol.Tool_move
      | Runtime_acp_protocol.Tool_execute
      | Runtime_acp_protocol.Tool_fetch
      | Runtime_acp_protocol.Tool_switch_mode
      | Runtime_acp_protocol.Tool_other
      | Runtime_acp_protocol.Tool_vendor_mcp
      | Runtime_acp_protocol.Tool_unknown _ )
  | None -> false
;;

let should_allow_tool_call
      ?(server_isolation = Runtime_acp_protocol.Shared_or_multi_server)
      ~policy
      identity
  =
  let matches_pinned ~mcp_server_name ~allowed_tool_names = function
    | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name } ->
      String.equal srv mcp_server_name && List.mem tool_name allowed_tool_names
    | Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Implicit_mcp_kind; tool_name } ->
      (match server_isolation with
       | Runtime_acp_protocol.Single_pinned_server pinned_srv ->
         String.equal pinned_srv mcp_server_name && List.mem tool_name allowed_tool_names
       | Runtime_acp_protocol.Shared_or_multi_server -> false)
    | Runtime_acp_protocol.Managed_mcp_schema_read { mcp_server_name = srv; path } ->
      String.equal srv mcp_server_name
      && allowed_tool_names <> []
      &&
      let base = Filename.basename path in
      if String.equal base "instructions.md"
      then true
      else if Filename.check_suffix base ".json"
      then List.mem (Filename.chop_suffix base ".json") allowed_tool_names
      else false
    | Runtime_acp_protocol.Host_session_tool _ | Runtime_acp_protocol.Native_tool _ -> false
  in
  (* A policy that admits MASC's MCP tools also admits
     the host's session tools, which a Grok turn needs before any MCP call. *)
  let is_host_session_tool = function
    | Runtime_acp_protocol.Host_session_tool (Runtime_acp_protocol.Plan_list | Runtime_acp_protocol.Mcp_tool_search) -> true
    | Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Native_tool _ -> false
  in
  match policy with
  | Allow_all -> true
  | Deny_all -> false
  (* Admits a native tool by its name and kind. *)
  | Allow_host_image_generation -> is_host_image_generation_call identity
  | Allow_masc_mcp_only { mcp_server_name; allowed_tool_names } ->
    matches_pinned ~mcp_server_name ~allowed_tool_names identity
    || is_host_session_tool identity
  | Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots } ->
    matches_pinned ~mcp_server_name ~allowed_tool_names identity
    || is_host_session_tool identity
    ||
    (match identity with
     | Runtime_acp_protocol.Native_tool { kind; read_paths; _ } -> native_read_allowed ~read_roots ~kind read_paths
     | Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Host_session_tool _ -> false)
;;

let should_allow_permission ~driver ~policy ~title ~kind =
  let mcp_server_name =
    match policy with
    | Allow_masc_mcp_only { mcp_server_name; _ }
    | Allow_read_and_masc_mcp { mcp_server_name; _ } -> Some mcp_server_name
    | Allow_all | Allow_host_image_generation | Deny_all -> None
  in
  let wire =
    { Runtime_acp_tool_call.tool_call_id = ""
    ; title = String_util.option_trim (Some title)
    ; name = None
    ; kind
    ; meta_server_name = None
    ; meta_tool_name = None
    ; raw_input = None
    ; locations = []
    }
  in
  let identity = Runtime_acp_tool_call.classify_tool_call ~driver ?mcp_server_name wire in
  should_allow_tool_call ~policy identity
;;

(* ── Permission policy evaluation for session/request_permission ──────────── *)

type permission_option_kind =
  | Allow_once
  | Allow_always
  | Reject_once
  | Reject_always
  | Other_option_kind of string

let parse_permission_option_kind = function
  | "allow_once" -> Allow_once
  | "allow_always" -> Allow_always
  | "reject_once" -> Reject_once
  | "reject_always" -> Reject_always
  | other -> Other_option_kind other
;;

let choose_permission_option ~allow options_json =
  let parsed =
    List.filter_map
      (fun opt ->
         match Runtime_acp_protocol.json_string_opt "optionId" opt with
         | None -> None
         | Some option_id ->
           let kind =
             Runtime_acp_protocol.json_string_opt "kind" opt
             |> Option.map parse_permission_option_kind
             |> Option.value ~default:(Other_option_kind "")
           in
           Some (option_id, kind))
      options_json
  in
  let find_kind target =
    List.find_map (fun (id, kind) -> if kind = target then Some id else None) parsed
  in
  if allow
  then find_kind Allow_once
  else (
    match find_kind Reject_once with
    | Some id -> Some id
    | None -> find_kind Reject_always)
;;
