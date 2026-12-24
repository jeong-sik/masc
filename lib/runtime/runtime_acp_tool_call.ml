open Runtime_acp_driver
open Runtime_acp_profile

let is_allowed_mcp_kind = function
  | None | Some (Runtime_acp_protocol.Tool_vendor_mcp | Runtime_acp_protocol.Tool_other) -> true
  | Some
      ( Runtime_acp_protocol.Tool_read
      | Runtime_acp_protocol.Tool_edit
      | Runtime_acp_protocol.Tool_delete
      | Runtime_acp_protocol.Tool_move
      | Runtime_acp_protocol.Tool_search
      | Runtime_acp_protocol.Tool_execute
      | Runtime_acp_protocol.Tool_think
      | Runtime_acp_protocol.Tool_fetch
      | Runtime_acp_protocol.Tool_switch_mode
      | Runtime_acp_protocol.Tool_unknown _ ) -> false
;;

let is_allowed_explicit_mcp_wrapper_kind = function
  | None | Some (Runtime_acp_protocol.Tool_vendor_mcp | Runtime_acp_protocol.Tool_other | Runtime_acp_protocol.Tool_execute) -> true
  | Some
      ( Runtime_acp_protocol.Tool_read
      | Runtime_acp_protocol.Tool_edit
      | Runtime_acp_protocol.Tool_delete
      | Runtime_acp_protocol.Tool_move
      | Runtime_acp_protocol.Tool_search
      | Runtime_acp_protocol.Tool_think
      | Runtime_acp_protocol.Tool_fetch
      | Runtime_acp_protocol.Tool_switch_mode
      | Runtime_acp_protocol.Tool_unknown _ ) -> false
;;

let is_read_only_tool_kind = function
  | Some (Runtime_acp_protocol.Tool_read | Runtime_acp_protocol.Tool_search | Runtime_acp_protocol.Tool_think) -> true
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

(* Partial-order security-restriction join for monotonic tool-kind merging:
   - [Branch_read_only]: [Tool_read] < ({!Tool_search}, {!Tool_think})
     ([Tool_read] additionally permits managed schema reads).
   - [Branch_mcp]: [Tool_vendor_mcp] < [Tool_other] < [Tool_execute]
     (progressively narrower MCP authorization predicates).
   - [Branch_restricted]: Edit/Delete/Move/Fetch/Switch_mode < Unknown —
     a native tool of these kinds is denied and effect-fenced everywhere.
     [Tool_unknown] is never admitted, so it ranks above the others: a
     conflict {!merge_tool_call_wire} marks on an [edit] frame is not lost
     (an MCP tool named by the host's tool-name field is admitted under every
     other kind, see {!kind_admits_mcp_identifier}).
   Merging within a branch takes the more restrictive kind; any cross-branch
   conflict (empty policy intersection, e.g. Read+Execute, Read+Other,
   Execute+Read) escalates to [Tool_unknown "conflict:<prior>-><incoming>"].
   Thus for every non-empty pair [(Some p, Some i)], every authorization
   predicate P satisfies [P(merge(Some p, Some i)) => P(Some p) && P(Some i)]. *)
type tool_kind_branch =
  | Branch_read_only
  | Branch_mcp
  | Branch_restricted

let branch_of_tool_kind = function
  | Runtime_acp_protocol.Tool_read | Runtime_acp_protocol.Tool_search | Runtime_acp_protocol.Tool_think -> Branch_read_only
  | Runtime_acp_protocol.Tool_vendor_mcp | Runtime_acp_protocol.Tool_other | Runtime_acp_protocol.Tool_execute -> Branch_mcp
  | Runtime_acp_protocol.Tool_edit | Runtime_acp_protocol.Tool_delete | Runtime_acp_protocol.Tool_move | Runtime_acp_protocol.Tool_fetch | Runtime_acp_protocol.Tool_switch_mode | Runtime_acp_protocol.Tool_unknown _ ->
    Branch_restricted
;;

(* [Tool_unknown] ranks above the other restricted
   kinds, so a conflict mark survives a merge with an [edit] frame. *)
let within_branch_rank = function
  | Runtime_acp_protocol.Tool_read -> 0
  | Runtime_acp_protocol.Tool_search | Runtime_acp_protocol.Tool_think -> 1
  | Runtime_acp_protocol.Tool_vendor_mcp -> 0
  | Runtime_acp_protocol.Tool_other -> 1
  | Runtime_acp_protocol.Tool_execute -> 2
  | Runtime_acp_protocol.Tool_edit | Runtime_acp_protocol.Tool_delete | Runtime_acp_protocol.Tool_move | Runtime_acp_protocol.Tool_fetch | Runtime_acp_protocol.Tool_switch_mode -> 3
  | Runtime_acp_protocol.Tool_unknown _ -> 4
;;

let merge_tool_kind ~(prior : Runtime_acp_protocol.tool_kind option) ~(incoming : Runtime_acp_protocol.tool_kind option)
  : Runtime_acp_protocol.tool_kind option
  =
  match prior, incoming with
  | None, inc -> inc
  | (Some _ as prev), None -> prev
  | Some p, Some i ->
    if Runtime_acp_protocol.equal_tool_kind p i
    then Some p
    else (
      match branch_of_tool_kind p, branch_of_tool_kind i with
      | Branch_restricted, (Branch_read_only | Branch_mcp) -> Some p
      | (Branch_read_only | Branch_mcp), Branch_restricted -> Some i
      | Branch_read_only, Branch_read_only
      | Branch_mcp, Branch_mcp
      | Branch_restricted, Branch_restricted ->
        if within_branch_rank i > within_branch_rank p then Some i else Some p
      | Branch_read_only, Branch_mcp | Branch_mcp, Branch_read_only ->
        Some
          (Runtime_acp_protocol.Tool_unknown
             (Printf.sprintf
                "conflict:%s->%s"
                (Runtime_acp_protocol.tool_kind_to_string p)
                (Runtime_acp_protocol.tool_kind_to_string i))))
;;

let index_of_sub ~needle haystack =
  let h_len = String.length haystack in
  let n_len = String.length needle in
  if n_len = 0 || n_len > h_len
  then None
  else (
    let rec scan i =
      if i > h_len - n_len
      then None
      else if String.sub haystack i n_len = needle
      then Some i
      else scan (i + 1)
    in
    scan 0)
;;

(* What Mistral Vibe says in [_meta.checkpoint_kind] of a tool call that stands
   for a checkpoint of its session and not for a tool. *)
type checkpoint =
  | Compaction_checkpoint
  | Other_checkpoint of string
[@@deriving eq]

let checkpoint_of_string = function
  | "compaction" -> Compaction_checkpoint
  | other -> Other_checkpoint other
;;

type tool_call_wire =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : Runtime_acp_protocol.tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; checkpoint : checkpoint option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

(* The structured proxy name Antigravity carries for its MCP call.
   Downstream branches on the closed sum, never on the wire string. *)
type antigravity_proxy_call =
  | Call_mcp_tool
  | Not_call_mcp_tool

let call_mcp_tool_name = "call_mcp_tool"

let antigravity_proxy_call_of_wire (wire : tool_call_wire) : antigravity_proxy_call =
  let candidate =
    match wire.meta_tool_name with
    | Some _ as candidate -> candidate
    | None -> (match wire.name with Some _ as candidate -> candidate | None -> wire.title)
  in
  match candidate with Some name when String.equal name call_mcp_tool_name -> Call_mcp_tool | _ -> Not_call_mcp_tool

let grok_tool_meta_key = "x.ai/tool"

(* The native tool through which Grok Build calls an MCP tool. *)
let grok_use_tool_name = Runtime_grok_home.host_tool_name Runtime_grok_home.Use_tool

(* The kind a Grok [use_tool] keeps when MASC cannot read it as an MCP
   call, so no kind the host sent can make it pass as a read. *)
let grok_unread_use_tool_kind = "use_tool:unread"

let parse_tool_call_wire (json : Yojson.Safe.t) : tool_call_wire =
  let tool_call_id =
    Option.value (Runtime_acp_protocol.trim_nonempty_opt (Runtime_acp_protocol.json_string_opt "toolCallId" json)) ~default:""
  in
  let title = Runtime_acp_protocol.trim_nonempty_opt (Runtime_acp_protocol.json_string_opt "title" json) in
  let name = Runtime_acp_protocol.trim_nonempty_opt (Runtime_acp_protocol.json_string_opt "name" json) in
  let kind = Option.map Runtime_acp_protocol.tool_kind_of_string (Runtime_acp_protocol.trim_nonempty_opt (Runtime_acp_protocol.json_string_opt "kind" json)) in
  let meta = Runtime_acp_protocol.json_field "_meta" json in
  let meta_server_name =
    Option.bind
      meta
      (Runtime_acp_protocol.first_non_empty_json_string [ "server_name"; "serverName"; "mcp_server"; "mcpServer" ])
  in
  (* Grok Build names the tool in [_meta."x.ai/tool".name] on the tool_call,
     its updates and the permission frame (grok 1.0.92, 2026-11-30). *)
  let grok_tool_meta = Option.bind meta (Runtime_acp_protocol.json_field grok_tool_meta_key) in
  let meta_tool_name =
    match Option.bind meta (Runtime_acp_protocol.first_non_empty_json_string [ "tool_name"; "toolName" ]) with
    | Some _ as named -> named
    | None -> Option.bind grok_tool_meta (Runtime_acp_protocol.first_non_empty_json_string [ "name" ])
  in
  let checkpoint =
    Option.bind meta (Runtime_acp_protocol.first_non_empty_json_string [ "checkpoint_kind" ])
    |> Option.map checkpoint_of_string
  in
  let raw_input =
    match Runtime_acp_protocol.json_field "rawInput" json with
    | Some _ as v -> v
    | None -> Runtime_acp_protocol.json_field "args" json
  in
  (* Grok Build sends the tool's input bare on the tool_call and adds the
     input's type as [variant] on the updates and the permission frame
     ({"variant": "UseTool", "tool_name": ..., "tool_input": ...} after
     {"tool_name": ..., "tool_input": ...}). The tag names the shape and is
     not an input, so it is read off here; left in, every Grok call would
     look like two frames disagreeing on the input. *)
  let raw_input =
    match grok_tool_meta, raw_input with
    | Some _, Some (`Assoc fields) ->
      Some (`Assoc (List.filter (fun (key, _) -> not (String.equal key "variant")) fields))
    | Some _, (Some _ | None) | None, (Some _ | None) -> raw_input
  in
  let locations =
    match Runtime_acp_protocol.json_list_opt "locations" json with
    | None -> []
    | Some entries ->
      List.filter_map
        (fun item -> Runtime_acp_protocol.trim_nonempty_opt (Runtime_acp_protocol.json_string_opt "path" item))
        entries
  in
  { tool_call_id
  ; title
  ; name
  ; kind
  ; meta_server_name
  ; meta_tool_name
  ; checkpoint
  ; raw_input
  ; locations
  }
;;

let is_non_empty_raw_input = function
  | None | Some (`Assoc []) | Some `Null -> false
  | Some _ -> true
;;

let has_ascii_whitespace s =
  String.exists (function ' ' | '\t' | '\n' | '\r' -> true | _ -> false) s
;;

let string_opt_conflicts prev inc =
  match prev, inc with
  | Some p, Some i -> not (String.equal p i)
  | Some _, None | None, (Some _ | None) -> false
;;

let mcp_title_identifier_conflicts prev inc =
  match prev, inc with
  | Some p, Some i ->
    (not (String.equal p i))
    && (not (has_ascii_whitespace p))
    && not (has_ascii_whitespace i)
  | Some _, None | None, (Some _ | None) -> false
;;

let raw_input_conflicts prev inc =
  if is_non_empty_raw_input prev && is_non_empty_raw_input inc
  then (
    match prev, inc with
    | Some p, Some i -> not (Yojson.Safe.equal (Yojson.Safe.sort p) (Yojson.Safe.sort i))
    | (Some _ | None), (Some _ | None) -> false)
  else false
;;

(* Monotonic merge: first-observed identity fields (meta_server_name,
   meta_tool_name, name, title, non-empty raw_input) are immutable, while [kind]
   follows {!merge_tool_kind}'s security-restriction lattice so neither a later
   downgrade (e.g. Execute -> Read) nor an initial placeholder (e.g. Other ->
   Execute/Edit) can weaken policy enforcement. Missing fields may still be
   enriched and locations are unioned. Any conflicting non-empty structured
   identity field ([name], [_meta.server_name], [_meta.tool_name],
   [_meta.checkpoint_kind], key-order-insensitive [raw_input]), a [name] that
   differs from the other frame's
   [_meta.tool_name] (either order), conflicting whitespace-free MCP identifier [title]
   (under any MCP- or wrapper-eligible kind including [Tool_execute] for
   Antigravity [mcp(<srv>/<tool>)], while preserving live ACP human-display
   title progress such as [kimi acp 2.7.2] "Read" -> "Reading hello.txt"), or
   late introduction of a differing structured name after an identifier-like
   [title] escalates [kind] to [Tool_unknown "conflict:identity"]. *)
let merge_tool_call_wire ~(prior : tool_call_wire) ~(incoming : tool_call_wire) : tool_call_wire =
  let keep_first prev inc = match prev with Some _ -> prev | None -> inc in
  let has_structured_tool_name =
    Option.is_some prior.meta_tool_name
    || Option.is_some incoming.meta_tool_name
    || Option.is_some prior.name
    || Option.is_some incoming.name
  in
  let merged_kind = merge_tool_kind ~prior:prior.kind ~incoming:incoming.kind in
  (* A host's tool name names an MCP call under any kind the client knows
     ([kind_admits_mcp_identifier]), so one that arrives after an
     identifier-like title and differs from it conflicts under every kind. *)
  let structured_name_introduced_conflict =
    Option.is_none prior.name
    && Option.is_none prior.meta_tool_name
    &&
    match prior.title with
    | Some p when not (has_ascii_whitespace p) ->
      let differs = function
        | Some s -> not (String.equal p s)
        | None -> false
      in
      differs incoming.name || differs incoming.meta_tool_name
    | Some _ | None -> false
  in
  (* The host writes both [name] and [_meta.tool_name], and
     {!classify_tool_call} reads [_meta.tool_name] first. If one frame's
     [name] differs from another frame's [_meta.tool_name], the later frame
     would switch which tool the call is judged as. So the two fields
     conflict across frames in either order. *)
  let cross_field_name_conflict =
    string_opt_conflicts prior.name incoming.meta_tool_name
    || string_opt_conflicts prior.meta_tool_name incoming.name
  in
  let checkpoint_conflict =
    match prior.checkpoint, incoming.checkpoint with
    | Some prior, Some incoming -> not (equal_checkpoint prior incoming)
    | Some _, None | None, (Some _ | None) -> false
  in
  (* Decides when two frames of one call disagree on
     which tool runs. A conflict sets [kind] to [Tool_unknown], so the call
     classifies as a native tool that only [Allow_all] admits. *)
  let identity_conflict =
    string_opt_conflicts prior.name incoming.name
    || string_opt_conflicts prior.meta_server_name incoming.meta_server_name
    || string_opt_conflicts prior.meta_tool_name incoming.meta_tool_name
    || cross_field_name_conflict
    || checkpoint_conflict
    || raw_input_conflicts prior.raw_input incoming.raw_input
    || structured_name_introduced_conflict
    || ((not has_structured_tool_name)
        && is_allowed_explicit_mcp_wrapper_kind merged_kind
        && mcp_title_identifier_conflicts prior.title incoming.title)
  in
  let raw_input =
    if is_non_empty_raw_input prior.raw_input
    then prior.raw_input
    else if is_non_empty_raw_input incoming.raw_input
    then incoming.raw_input
    else keep_first prior.raw_input incoming.raw_input
  in
  let locations =
    prior.locations
    @ List.filter (fun p -> not (List.mem p prior.locations)) incoming.locations
  in
  let kind =
    if identity_conflict
    then merge_tool_kind ~prior:merged_kind ~incoming:(Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"))
    else merged_kind
  in
  { tool_call_id =
      if prior.tool_call_id <> "" then prior.tool_call_id else incoming.tool_call_id
  ; title = keep_first prior.title incoming.title
  ; name = keep_first prior.name incoming.name
  ; kind
  ; meta_server_name = keep_first prior.meta_server_name incoming.meta_server_name
  ; meta_tool_name = keep_first prior.meta_tool_name incoming.meta_tool_name
  ; checkpoint = keep_first prior.checkpoint incoming.checkpoint
  ; raw_input
  ; locations
  }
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

let schema_read_path_keys =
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

let extract_schema_read_paths (wire : tool_call_wire) =
  let raw_input_paths =
    match wire.raw_input with
    | None -> Ok []
    | Some (`Assoc []) -> Ok []
    | Some (`Assoc fields) ->
      let matched =
        List.filter_map
          (fun (k, v) ->
             if List.mem k schema_read_path_keys
             then Some v
             else None)
          fields
      in
      if matched = []
      then Error ()
      else (
        let parsed =
          List.map
            (function
              | `String s when String.trim s <> "" -> Some s
              | _ -> None)
            matched
        in
        if List.for_all Option.is_some parsed
        then Ok (List.filter_map Fun.id parsed)
        else Error ())
    | Some _ -> Error ()
  in
  match raw_input_paths with
  | Error () -> None
  | Ok input_paths ->
    let combined = wire.locations @ input_paths in
    if combined = [] then None else Some combined
;;

(* Explicit [mcp(<server>/<tool>)] or [mcp(<server>:<tool>)] wrapper emitted by
   Antigravity ACP (including with [kind = "execute"]). *)
let parse_explicit_mcp_wrapper candidate =
  let trimmed = String.trim candidate in
  let len = String.length trimmed in
  if len > 5
     && not (has_ascii_whitespace trimmed)
     && String.starts_with ~prefix:"mcp(" trimmed
     && trimmed.[len - 1] = ')'
  then (
    let inner = String.sub trimmed 4 (len - 5) in
    let split_at sep =
      match String.index_opt inner sep with
      | Some idx when idx > 0 && idx + 1 < String.length inner ->
        let srv = String.sub inner 0 idx in
        let tool = String.sub inner (idx + 1) (String.length inner - idx - 1) in
        if String.contains srv '/'
           || String.contains srv ':'
           || String.contains tool '/'
           || String.contains tool ':'
           || String.contains tool '('
           || String.contains tool ')'
        then None
        else Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name = tool })
      | _ -> None
    in
    match split_at '/' with
    | Some _ as m -> m
    | None -> split_at ':')
  else None
;;

let driver_allows_mcp_syntax driver syntax =
  let profile = profile_of_driver driver in
  List.exists (equal_mcp_identifier_syntax syntax) profile.mcp_identifier_syntaxes
;;

let accept_syntax_or_warn ~driver ~syntax ~candidate parsed =
  if driver_allows_mcp_syntax driver syntax
  then Some parsed
  else (
    Log.Runtime_agent.warn
      "rejecting cross-driver ACP MCP identifier %S (syntax %s not declared for driver %s)"
      candidate
      (Runtime_acp_driver.show_mcp_identifier_syntax syntax)
      (driver_to_string driver);
    None)
;;

let match_mcp_identifier_syntax ?mcp_server_name ~(kind : Runtime_acp_protocol.tool_kind option) trimmed syntax =
  match syntax with
  | Runtime_acp_driver.Mcp_call_wrapper | Runtime_acp_driver.Mcp_paren_wrapper | Runtime_acp_driver.Grok_use_tool_wrapper -> None
  | Runtime_acp_driver.Mcp_double_underscore ->
    if String.starts_with ~prefix:"mcp__" trimmed
    then (
      let rest = String.sub trimmed 5 (String.length trimmed - 5) in
      match index_of_sub ~needle:"__" rest with
      | Some idx when idx > 0 && idx + 2 < String.length rest ->
        let srv = String.sub rest 0 idx in
        let tool = String.sub rest (idx + 2) (String.length rest - idx - 2) in
        Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Runtime_acp_driver.Mcp_dot_prefix ->
    if String.starts_with ~prefix:"mcp_" trimmed
    then (
      let rest = String.sub trimmed 4 (String.length trimmed - 4) in
      match String.index_opt rest '.' with
      | Some idx when idx > 0 && idx + 1 < String.length rest ->
        let srv = String.sub rest 0 idx in
        let tool = String.sub rest (idx + 1) (String.length rest - idx - 1) in
        Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Runtime_acp_driver.Mcp_underscore_prefix ->
    if String.starts_with ~prefix:"mcp_" trimmed
    then (
      let rest = String.sub trimmed 4 (String.length trimmed - 4) in
      match mcp_server_name with
      | Some expected_srv
        when expected_srv <> ""
             && String.starts_with ~prefix:(expected_srv ^ "_") rest
             && String.length rest > String.length expected_srv + 1 ->
        let prefix_len = String.length expected_srv + 1 in
        let tool = String.sub rest prefix_len (String.length rest - prefix_len) in
        Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server expected_srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Runtime_acp_driver.Server_underscore_prefix ->
    (match mcp_server_name with
     | Some expected_srv
       when expected_srv <> ""
            && String.starts_with ~prefix:(expected_srv ^ "_") trimmed
            && String.length trimmed > String.length expected_srv + 1 ->
       let prefix_len = String.length expected_srv + 1 in
       let tool = String.sub trimmed prefix_len (String.length trimmed - prefix_len) in
       Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server expected_srv; tool_name = tool })
     | Some _ | None -> None)
  | Runtime_acp_driver.Implicit_vendor_mcp_kind ->
    (match kind with
     | Some Runtime_acp_protocol.Tool_vendor_mcp ->
       Some (Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Implicit_mcp_kind; tool_name = trimmed })
     | Some
         ( Runtime_acp_protocol.Tool_read
         | Runtime_acp_protocol.Tool_edit
         | Runtime_acp_protocol.Tool_delete
         | Runtime_acp_protocol.Tool_move
         | Runtime_acp_protocol.Tool_search
         | Runtime_acp_protocol.Tool_execute
         | Runtime_acp_protocol.Tool_think
         | Runtime_acp_protocol.Tool_fetch
         | Runtime_acp_protocol.Tool_switch_mode
         | Runtime_acp_protocol.Tool_other
         | Runtime_acp_protocol.Tool_unknown _ )
     | None -> None)
;;

let parse_qualified_mcp_identifier ~driver ?mcp_server_name ~(kind : Runtime_acp_protocol.tool_kind option) candidate =
  let trimmed = String.trim candidate in
  if trimmed = "" || has_ascii_whitespace trimmed || String.starts_with ~prefix:"mcp(" trimmed
  then None
  else (
    let profile = profile_of_driver driver in
    let explicit_declared =
      List.filter
        (fun s -> not (equal_mcp_identifier_syntax s Runtime_acp_driver.Implicit_vendor_mcp_kind))
        profile.mcp_identifier_syntaxes
    in
    match
      List.find_map
        (match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed)
        explicit_declared
    with
    | Some _ as matched -> matched
    | None ->
      (* Warn and fail closed on unambiguous cross-driver MCP prefixes
         (mcp__, mcp_<srv>., mcp_<srv>_) BEFORE considering
         [Implicit_vendor_mcp_kind] so foreign-driver prefixes paired with
         [kind = "mcp"] cannot silently skip the cross-driver warning. *)
      let explicit_cross_driver_syntaxes =
        [ Runtime_acp_driver.Mcp_double_underscore; Runtime_acp_driver.Mcp_dot_prefix; Runtime_acp_driver.Mcp_underscore_prefix ]
      in
      let matched_cross_driver =
        List.fold_left
          (fun matched syntax ->
             if not (driver_allows_mcp_syntax driver syntax)
             then (
               match match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed syntax with
               | Some _ ->
                 Log.Runtime_agent.warn
                   "rejecting cross-driver ACP MCP identifier %S (syntax %s not declared for driver %s)"
                   trimmed
                   (Runtime_acp_driver.show_mcp_identifier_syntax syntax)
                   (driver_to_string driver);
                 true
               | None -> matched)
             else matched)
          false
          explicit_cross_driver_syntaxes
      in
      if matched_cross_driver
      then None
      else if driver_allows_mcp_syntax driver Runtime_acp_driver.Implicit_vendor_mcp_kind
      then match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed Runtime_acp_driver.Implicit_vendor_mcp_kind
      else None)
;;

(* Where a frame's MCP identifier was read. The host fills [_meta.tool_name]
   and [name] with the name it registered the tool under. It writes [title]
   for display, often from the call's arguments ("Reading <path>",
   "bash: <command>"), so the model can shape it. *)
type identifier_field =
  | Host_tool_name of string
  | Display_title of string

let identifier_text = function
  | Host_tool_name text | Display_title text -> text
;;

(* Whether a frame of [kind] may name an MCP tool through [field]. A title
   needs the kind hosts give an MCP call ({!is_allowed_mcp_kind}): a native
   tool whose title reads like an MCP name still carries the native tool's
   kind. A host's tool name needs only a kind the client knows, because a
   host may kind an MCP tool by what the tool does. muse acp asked permission
   for MASC's keeper_artifact_read and Read with kind [read], for
   keeper_memory_search, keeper_capability_search, masc_board_search and Grep
   with kind [search], and for Write with kind [edit] (56 frames, 2026-11-26
   and 27). [Tool_unknown] is also the mark of a conflict
   {!merge_tool_call_wire} found, so it never admits.
   This decides which kinds may carry an MCP call. *)
let kind_admits_mcp_identifier ~kind = function
  | Display_title _ -> is_allowed_mcp_kind kind
  | Host_tool_name _ ->
    (match kind with
     | None
     | Some
         ( Runtime_acp_protocol.Tool_read
         | Runtime_acp_protocol.Tool_edit
         | Runtime_acp_protocol.Tool_delete
         | Runtime_acp_protocol.Tool_move
         | Runtime_acp_protocol.Tool_search
         | Runtime_acp_protocol.Tool_execute
         | Runtime_acp_protocol.Tool_think
         | Runtime_acp_protocol.Tool_fetch
         | Runtime_acp_protocol.Tool_switch_mode
         | Runtime_acp_protocol.Tool_other
         | Runtime_acp_protocol.Tool_vendor_mcp ) -> true
     | Some (Runtime_acp_protocol.Tool_unknown _) -> false)
;;

(* Mistral Vibe's own names in [_meta.tool_name] for the tools that stay inside
   its session (vibe 3.1.0, 2026-12-23). It names an MCP tool after its server,
   and below [Native_full] the allowlist admits MASC's server alone
   ({!vibe_enabled_tools}), so no other tool carries one of these names there. *)
let vibe_session_tool_of_name = function
  | "vibe.todo" -> Some Runtime_acp_protocol.Plan_list
  | "search_tool_functions" -> Some Runtime_acp_protocol.Mcp_tool_search
  | "self.sleep" | "self.wait" -> Some Runtime_acp_protocol.Session_wait
  | _ -> None
;;

(* Grok Build asks before its plan list ([todo_write], kind think) and its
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
let host_session_tool_of_wire ~driver (wire : tool_call_wire) =
  match wire.kind with
  | None | Some (Runtime_acp_protocol.Tool_think | Runtime_acp_protocol.Tool_other) ->
    (match driver with
     | Runtime_acp_driver.Grok_build ->
       (match Option.bind wire.meta_tool_name Runtime_grok_home.host_tool_of_name with
        | Some Runtime_grok_home.Todo_write -> Some Runtime_acp_protocol.Plan_list
        | Some Runtime_grok_home.Search_tool -> Some Runtime_acp_protocol.Mcp_tool_search
        | Some Runtime_grok_home.(Use_tool | Read_file | Grep | Image_gen) | None -> None)
     | Runtime_acp_driver.Mistral_vibe ->
       (match wire.checkpoint, wire.meta_tool_name with
        | Some Compaction_checkpoint, None when Option.is_none wire.name ->
          Some Runtime_acp_protocol.Context_compaction
        | None, Some tool_name -> vibe_session_tool_of_name tool_name
        | Some (Compaction_checkpoint | Other_checkpoint _), (Some _ | None) | None, None ->
          None)
     | Runtime_acp_driver.Antigravity | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Muse_code -> None)
  | Some
      ( Runtime_acp_protocol.Tool_read
      | Runtime_acp_protocol.Tool_edit
      | Runtime_acp_protocol.Tool_delete
      | Runtime_acp_protocol.Tool_move
      | Runtime_acp_protocol.Tool_search
      | Runtime_acp_protocol.Tool_execute
      | Runtime_acp_protocol.Tool_fetch
      | Runtime_acp_protocol.Tool_switch_mode
      | Runtime_acp_protocol.Tool_vendor_mcp
      | Runtime_acp_protocol.Tool_unknown _ ) -> None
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

let is_file_read (wire : tool_call_wire) =
  match wire.name with
  | None | Some "read_file" -> Option.equal Runtime_acp_protocol.equal_tool_kind wire.kind (Some Runtime_acp_protocol.Tool_read)
  | Some _ -> false
;;

(* A read of what the host itself saved for its session: every path the call
   names is a file inside [saved_results_root], once links and [..] are
   resolved. A call that names an MCP server is that server's. *)
let reads_saved_results ~saved_results_root (wire : tool_call_wire) =
  match saved_results_root with
  | Some root when is_file_read wire && Option.is_none wire.meta_server_name ->
    (match extract_schema_read_paths wire with
     | Some (_ :: _ as paths) -> List.for_all (read_path_within ~read_roots:[ root ]) paths
     | Some [] | None -> false)
  | Some _ | None -> false
;;

let classify_tool_call
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      (wire : tool_call_wire)
  : Runtime_acp_protocol.tool_call_identity
  =
  let fallback () =
    let name =
      match wire.meta_tool_name with
      | Some _ as n -> n
      | None ->
        (match wire.name with
         | Some _ as n -> n
         | None -> wire.title)
    in
    Runtime_acp_protocol.Native_tool { name; kind = wire.kind; read_paths = extract_schema_read_paths wire }
  in
  (* The proxy name Antigravity carries for its structured MCP call.
     Parsed once to a closed sum; downstream branches never compare the
     wire string again. *)
  let is_call_mcp_tool = antigravity_proxy_call_of_wire wire = Call_mcp_tool in
  (* 0. Grok Build's [use_tool] (see the Grok_build profile): the host names
        the MCP tool as [<server>__<tool>] in [rawInput.tool_name]. Only a
        frame whose [_meta."x.ai/tool".name] is [use_tool] and only under a
        driver that declares the wrapper is read this way. [rawInput.tool_name]
        is the call's identity; {!merge_tool_call_wire} marks frames that
        disagree on it. The title is checked only as the frames' merge kept
        it, which is the first frame's: it catches a lone permission frame
        whose title names another tool. A call that is not read as an MCP
        tool stays a native [use_tool] of kind [Tool_unknown], which only
        [Allow_all] admits, whatever kind the host sent.
        This decides which server and tool a Grok MCP call
        is judged as. The host's tool name is [_meta.tool_name] or
        [_meta.toolName] when present, else [_meta."x.ai/tool".name]
        ({!parse_tool_call_wire}); Grok sends the last. *)
  let is_grok_use_tool =
    driver_allows_mcp_syntax driver Runtime_acp_driver.Grok_use_tool_wrapper
    && (match wire.meta_tool_name with
        | Some name -> Runtime_grok_home.host_tool_of_name name = Some Runtime_grok_home.Use_tool
        | None -> false)
  in
  (* -1. A host tool that touches only the host's own session
         ({!host_session_tool_of_wire}). *)
  match host_session_tool_of_wire ~driver wire with
  | Some tool -> Runtime_acp_protocol.Host_session_tool { tool; name = wire.meta_tool_name }
  | None ->
  if reads_saved_results ~saved_results_root wire
  then Runtime_acp_protocol.Host_session_tool { tool = Runtime_acp_protocol.Saved_result_read; name = wire.name }
  else
  if is_grok_use_tool
  then (
    let qualified =
      Option.bind wire.raw_input (Runtime_acp_protocol.first_non_empty_json_string [ "tool_name" ])
    in
    let title_agrees qualified =
      match wire.title with
      | None -> true
      | Some title -> String.equal title grok_use_tool_name || String.equal title qualified
    in
    let unread () =
      Runtime_acp_protocol.Native_tool
        { name = Some grok_use_tool_name
        ; kind = Some (Runtime_acp_protocol.Tool_unknown grok_unread_use_tool_kind)
        ; read_paths = extract_schema_read_paths wire
        }
    in
    match qualified with
    | Some qualified
      when is_allowed_explicit_mcp_wrapper_kind wire.kind
           && (not (has_ascii_whitespace qualified))
           && title_agrees qualified ->
      (match index_of_sub ~needle:"__" qualified with
       | Some idx when idx > 0 && idx + 2 < String.length qualified ->
         let srv = String.sub qualified 0 idx in
         let tool_name = String.sub qualified (idx + 2) (String.length qualified - idx - 2) in
         Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name }
       | Some _ | None -> unread ())
    | Some _ | None -> unread ())
  else if is_call_mcp_tool
  then (
    if not (driver_allows_mcp_syntax driver Runtime_acp_driver.Mcp_call_wrapper)
    then (
      Log.Runtime_agent.warn
        "rejecting cross-driver call_mcp_tool wrapper under driver %s"
        (driver_to_string driver);
      fallback ())
    else if not (is_allowed_explicit_mcp_wrapper_kind wire.kind)
    then fallback ()
    else (
      let server =
        Option.bind
          wire.raw_input
          (Runtime_acp_protocol.first_non_empty_json_string
             [ "ServerName"; "serverName"; "server_name"; "mcp_server" ])
      in
      let tool =
        Option.bind
          wire.raw_input
          (Runtime_acp_protocol.first_non_empty_json_string [ "ToolName"; "toolName"; "tool_name"; "name" ])
      in
      match server, tool with
      | Some srv, Some tool_name
        when (not (has_ascii_whitespace srv))
             && not (has_ascii_whitespace tool_name)
             && (match wire.meta_server_name with
                 | None -> true
                 | Some meta_srv -> String.equal meta_srv srv) ->
        Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name }
      | _ -> fallback ()))
  else (
    (* 2. Structured [_meta] server identity: whenever [_meta] names a server,
          NEVER fall through to [Implicit_mcp_kind] so a foreign server cannot
          bypass server checks by omitting [_meta.tool_name]. *)
    match wire.meta_server_name with
    | Some srv ->
      let candidate_tool =
        let pick_non_empty = function
          | Some s ->
            let t = String.trim s in
            if t <> "" && not (has_ascii_whitespace t) then Some t else None
          | None -> None
        in
        match
          pick_non_empty wire.meta_tool_name, pick_non_empty wire.name, pick_non_empty wire.title
        with
        | Some tool, _, _ | None, Some tool, _ -> Some (Host_tool_name tool)
        | None, None, Some tool -> Some (Display_title tool)
        | None, None, None -> None
      in
      (* Admits [_meta.server_name]'s server for any
         driver. No recorded host sends that field. *)
      (match candidate_tool with
       | Some field when kind_admits_mcp_identifier ~kind:wire.kind field ->
         Runtime_acp_protocol.Mcp_tool { server = Runtime_acp_protocol.Explicit_server srv; tool_name = identifier_text field }
       | Some _ | None -> fallback ())
    | None ->
      (* 3. Read-only lazy MCP schema read strictly targeting a single direct
            child file inside this client's MASC-owned
            [<gemini_dir>/antigravity-cli/mcp/<server>] folder. *)
      let schema_read =
        match managed_schema_root with
        | Some (srv, schema_dir) when is_file_read wire ->
          (match extract_schema_read_paths wire with
           | None -> None
           | Some paths ->
             let canonicalized =
               List.map (canonical_managed_schema_file ~schema_dir) paths
             in
             (match canonicalized with
              | Some first :: rest
                when List.for_all
                       (function
                         | Some p -> String.equal p first
                         | None -> false)
                       rest ->
                Some (Runtime_acp_protocol.Managed_mcp_schema_read { mcp_server_name = srv; path = first })
              | Some _ :: _ | None :: _ | [] -> None))
        | Some _ | None -> None
      in
      (match schema_read with
       | Some id -> id
       | None ->
         (* 4. Driver-scoped protocol-qualified MCP tool identifiers:
               4a. Explicit [mcp(<srv>/<tool>)] / [mcp(<srv>:<tool>)] wrapper
                   (Antigravity only, permitted across None/mcp/other/execute).
               4b. Driver-declared qualified identifiers gated strictly on
                   [kind_admits_mcp_identifier] and
                   [driver_profile.mcp_identifier_syntaxes]. *)
         let field =
           match wire.meta_tool_name, wire.name, wire.title with
           | Some text, _, _ | None, Some text, _ -> Some (Host_tool_name text)
           | None, None, Some text -> Some (Display_title text)
           | None, None, None -> None
         in
         let candidate = Option.map identifier_text field in
         (match Option.bind candidate parse_explicit_mcp_wrapper with
          | Some id ->
            if is_allowed_explicit_mcp_wrapper_kind wire.kind
            then (
              let cand_str = Option.value candidate ~default:"" in
              match accept_syntax_or_warn ~driver ~syntax:Runtime_acp_driver.Mcp_paren_wrapper ~candidate:cand_str id with
              | Some accepted -> accepted
              | None -> fallback ())
            else fallback ()
          | None ->
            (* A driver-qualified name becomes an MCP
               call here. *)
            (match field with
             | Some field when kind_admits_mcp_identifier ~kind:wire.kind field ->
               (match
                  parse_qualified_mcp_identifier
                    ~driver
                    ?mcp_server_name
                    ~kind:wire.kind
                    (identifier_text field)
                with
                | Some id -> id
                | None -> fallback ())
             | Some _ | None -> fallback ()))))
;;

let classify_tool_call_json
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      json
  =
  parse_tool_call_wire json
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
  | Runtime_acp_protocol.Mcp_tool _ | Runtime_acp_protocol.Managed_mcp_schema_read _ | Runtime_acp_protocol.Host_session_tool _ -> false
  | Runtime_acp_protocol.Native_tool { name = Some name; _ } -> is_acp_image_generation_tool_name name
  | Runtime_acp_protocol.Native_tool { name = None; _ } -> false
;;
