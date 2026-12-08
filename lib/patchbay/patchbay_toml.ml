type lane_archetype =
  | Archetype_goal
  | Archetype_pipeline
  | Archetype_watch
  | Archetype_solo

let parse_lane_archetype = function
  | "goal" -> Ok Archetype_goal
  | "pipeline" -> Ok Archetype_pipeline
  | "watch" -> Ok Archetype_watch
  | "solo" -> Ok Archetype_solo
  | unknown ->
      Error
        (Printf.sprintf
           "unknown lane archetype '%s' (expected goal|pipeline|watch|solo)"
           unknown)

let lane_archetype_to_string = function
  | Archetype_goal -> "goal"
  | Archetype_pipeline -> "pipeline"
  | Archetype_watch -> "watch"
  | Archetype_solo -> "solo"

type patch_doc = {
  id : string;
  name : string;
  description : string;
  enabled : bool;
  operator_authority : bool;
  archetype : lane_archetype option;
  cover : string option;
  utilities : (string * Patchbay_signal.utility_spec) list;
  cables : Patchbay_signal.cable list;
  inserts : Patchbay_signal.insert_binding list;
}

let is_blank s = String.equal (String.trim s) ""

let is_cover_path_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '_' | '/' | '-' -> true
  | _ -> false

let contains_double_slash s =
  let len = String.length s in
  let rec loop i =
    if i + 1 >= len then
      false
    else if s.[i] = '/' && s.[i + 1] = '/' then
      true
    else
      loop (i + 1)
  in
  loop 0

let validate_cover raw =
  let len = String.length raw in
  if len = 0 then
    Error "cover must not be empty"
  else if raw.[0] = '/' then
    if len < 2 || len > 256 then
      Error
        (Printf.sprintf
           "cover root-relative path '%s' must have length 2..256" raw)
    else if contains_double_slash raw then
      Error
        (Printf.sprintf "cover path '%s' must not contain '//'" raw)
    else
      let rec all_ok i =
        if i = len then
          true
        else if is_cover_path_char raw.[i] then
          all_ok (i + 1)
        else
          false
      in
      if not (all_ok 0) then
        Error
          (Printf.sprintf
             "cover path '%s' contains disallowed characters; allowed: [A-Za-z0-9._/-]"
             raw)
      else
        let segments = String.split_on_char '/' raw in
        if List.exists (String.equal "..") segments then
          Error
            (Printf.sprintf
               "cover path '%s' must not contain '..' path segments" raw)
        else
          Ok raw
  else
    match Keeper_group_config.validate_id raw with
    | Ok _ -> Ok raw
    | Error _ ->
        Error
          (Printf.sprintf
             "invalid cover '%s'; expected lowercase slug [a-z0-9]+(-[a-z0-9]+)* (1..64) or same-origin root-relative path ^/[A-Za-z0-9._/-]+$ (2..256)"
             raw)

let validate_patch_id raw =
  match Keeper_group_config.validate_id raw with
  | Ok id -> Ok (Keeper_group_config.id_to_string id)
  | Error msg -> Error ("invalid patch id: " ^ msg)

let split_once ch s =
  match String.index_opt s ch with
  | None -> None
  | Some idx ->
      let left = String.sub s 0 idx in
      let right = String.sub s (idx + 1) (String.length s - idx - 1) in
      Some (left, right)

let split_on_unique_marker ~marker s =
  let slen = String.length s in
  let mlen = String.length marker in
  let rec find_all start acc =
    if start + mlen > slen then
      List.rev acc
    else if String.equal (String.sub s start mlen) marker then
      find_all (start + mlen) (start :: acc)
    else
      find_all (start + 1) acc
  in
  match find_all 0 [] with
  | [ idx ] ->
      let left = String.sub s 0 idx in
      let right = String.sub s (idx + mlen) (slen - idx - mlen) in
      if is_blank left || is_blank right then
        Error
          (Printf.sprintf "endpoint '%s' has empty module or port around '%s'" s
             marker)
      else
        Ok (left, right)
  | [] ->
      Error (Printf.sprintf "endpoint '%s' must contain '%s'" s marker)
  | _ :: _ :: _ ->
      Error
        (Printf.sprintf "endpoint '%s' contains ambiguous multiple '%s'" s
           marker)

let has_prefix ~prefix s =
  let plen = String.length prefix in
  String.length s >= plen && String.equal (String.sub s 0 plen) prefix

let strip_prefix ~prefix s =
  if has_prefix ~prefix s then
    let plen = String.length prefix in
    Some (String.sub s plen (String.length s - plen))
  else
    None

let parse_strict_positive_int raw =
  let len = String.length raw in
  if len = 0 then
    Error "expected positive integer, got empty string"
  else
    let all_digits = ref true in
    for i = 0 to len - 1 do
      match raw.[i] with
      | '0' .. '9' -> ()
      | _ -> all_digits := false
    done;
    if not !all_digits then
      Error (Printf.sprintf "expected positive integer, got '%s'" raw)
    else
      match int_of_string_opt raw with
      | Some n when n >= 1 -> Ok n
      | Some n -> Error (Printf.sprintf "quorum must be >= 1, got %d" n)
      | None -> Error (Printf.sprintf "integer overflow in '%s'" raw)

let parse_module_addr raw =
  match split_once ':' raw with
  | None ->
      Error
        (Printf.sprintf "module address '%s' must use '<kind>:<id>' syntax" raw)
  | Some ("keeper", name) ->
      if is_blank name then
        Error "keeper name must not be blank"
      else
        Ok (Patchbay_signal.Mod_keeper name)
  | Some ("group", gid_raw) -> (
      match Keeper_group_config.validate_id gid_raw with
      | Ok gid -> Ok (Patchbay_signal.Mod_group gid)
      | Error msg -> Error msg)
  | Some ("addon", rest) -> (
      match split_once '/' rest with
      | None ->
          Error
            (Printf.sprintf
               "addon address 'addon:%s' must use 'addon:<run_id>/<installation_id>'"
               rest)
      | Some (run_id, inst_id) ->
          if is_blank run_id || is_blank inst_id || String.contains inst_id '/'
          then
            Error
              (Printf.sprintf
                 "invalid addon address 'addon:%s'; expected single '/'" rest)
          else
            Ok
              (Patchbay_signal.Mod_addon
                 { run_id; installation_id = inst_id }))
  | Some ("tool", name) ->
      if is_blank name then
        Error "tool name must not be blank"
      else
        Ok (Patchbay_signal.Mod_tool name)
  | Some ("domain", src_raw) -> (
      match Patchbay_signal.domain_source_of_string src_raw with
      | Some src -> Ok (Patchbay_signal.Mod_domain src)
      | None -> Error (Printf.sprintf "unknown domain source '%s'" src_raw))
  | Some ("utility", uid) ->
      if is_blank uid then
        Error "utility id must not be blank"
      else
        Ok (Patchbay_signal.Mod_utility uid)
  | Some (prefix, _) ->
      Error (Printf.sprintf "unknown module prefix '%s'" prefix)

let parse_out_port_for_owner owner port_raw =
  match owner with
  | Patchbay_signal.Mod_tool _ -> (
      match port_raw with
      | "all" -> Ok Patchbay_signal.Out_trigger_all
      | "called" -> Ok Patchbay_signal.Out_tool_called
      | "succeeded" -> Ok Patchbay_signal.Out_tool_succeeded
      | "failed" -> Ok Patchbay_signal.Out_tool_failed
      | unknown ->
          Error
            (Printf.sprintf
               "unknown tool out port '%s'; expected all|called|succeeded|failed"
               unknown))
  | Patchbay_signal.Mod_addon _ -> (
      if String.equal port_raw "all" then
        Ok Patchbay_signal.Out_trigger_all
      else
        match strip_prefix ~prefix:"action_completed:" port_raw with
        | Some action_id when not (is_blank action_id) ->
            Ok (Patchbay_signal.Out_addon_action_completed action_id)
        | Some _ -> Error "addon action_completed id must not be blank"
        | None ->
            if is_blank port_raw then
              Error "addon output_id must not be blank"
            else
              Ok (Patchbay_signal.Out_addon_output port_raw))
  | Patchbay_signal.Mod_utility _ -> (
      if String.equal port_raw "fire" then
        Ok Patchbay_signal.Out_utility_fire
      else
        match strip_prefix ~prefix:"branch:" port_raw with
        | Some branch when not (is_blank branch) ->
            Ok (Patchbay_signal.Out_switch_branch branch)
        | Some _ -> Error "switch branch name must not be blank"
        | None ->
            Error
              (Printf.sprintf
                 "unknown utility out port '%s'; expected 'fire' or 'branch:<name>'"
                 port_raw))
  | Patchbay_signal.Mod_keeper _
  | Patchbay_signal.Mod_group _
  | Patchbay_signal.Mod_domain _ -> (
      match port_raw with
      | "all" -> Ok Patchbay_signal.Out_trigger_all
      | "task_submitted" -> Ok Patchbay_signal.Out_task_submitted
      | "verdict_approved" -> Ok Patchbay_signal.Out_verdict_approved
      | "verdict_rejected" -> Ok Patchbay_signal.Out_verdict_rejected
      | "artifact_published" -> Ok Patchbay_signal.Out_artifact_published
      | "turn_closed" -> Ok Patchbay_signal.Out_turn_closed
      | "all_idle" -> Ok Patchbay_signal.Out_group_all_idle
      | "stalled" -> Ok Patchbay_signal.Out_stalled
      | unknown -> Error (Printf.sprintf "unknown out port '%s'" unknown))

let parse_out_jack raw =
  match split_on_unique_marker ~marker:".out." raw with
  | Error _ as err -> err
  | Ok (owner_raw, port_raw) -> (
      match parse_module_addr owner_raw with
      | Error _ as err -> err
      | Ok owner -> (
          match parse_out_port_for_owner owner port_raw with
          | Error _ as err -> err
          | Ok port -> Ok { Patchbay_signal.owner; port }))

let out_jack_to_string (jack : Patchbay_signal.out_jack) =
  Printf.sprintf "%s.out.%s"
    (Patchbay_signal.module_addr_to_string jack.owner)
    (Patchbay_signal.out_port_to_string jack.port)

let parse_in_port port_raw =
  match port_raw with
  | "inbox" -> Ok Patchbay_signal.In_keeper_inbox
  | "dispatch_one" -> Ok Patchbay_signal.In_group_dispatch_one
  | "route_owner" -> Ok Patchbay_signal.In_group_route_owner
  | "broadcast" -> Ok Patchbay_signal.In_group_broadcast
  | "refresh" -> Ok Patchbay_signal.In_addon_refresh
  | "trigger" -> Ok Patchbay_signal.In_utility_trigger
  | other -> (
      match strip_prefix ~prefix:"quorum:" other with
      | Some k_raw ->
          Result.map
            (fun k -> Patchbay_signal.In_group_quorum k)
            (parse_strict_positive_int k_raw)
      | None -> (
          match strip_prefix ~prefix:"act:" other with
          | Some action_id when not (is_blank action_id) ->
              Ok (Patchbay_signal.In_addon_act action_id)
          | Some _ -> Error "addon act action_id must not be blank"
          | None -> (
              match strip_prefix ~prefix:"slot:" other with
              | Some slot when not (is_blank slot) ->
                  Ok (Patchbay_signal.In_utility_slot slot)
              | Some _ -> Error "utility slot name must not be blank"
              | None -> Error (Printf.sprintf "unknown in port '%s'" other))))

let parse_in_jack raw =
  match split_on_unique_marker ~marker:".in." raw with
  | Error _ as err -> err
  | Ok (target_raw, port_raw) -> (
      match parse_module_addr target_raw with
      | Error _ as err -> err
      | Ok target -> (
          match parse_in_port port_raw with
          | Error _ as err -> err
          | Ok port -> Ok { Patchbay_signal.target; port }))

let in_jack_to_string (jack : Patchbay_signal.in_jack) =
  Printf.sprintf "%s.in.%s"
    (Patchbay_signal.module_addr_to_string jack.target)
    (Patchbay_signal.in_port_to_string jack.port)

let parse_filter raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "any" then
    Ok Patchbay_signal.Filter_any
  else
    match split_once ':' trimmed with
    | None -> Error (Printf.sprintf "unknown filter '%s'" raw)
    | Some ("verdict", v_raw) -> (
        match Patchbay_signal.verdict_of_string v_raw with
        | Some v -> Ok (Patchbay_signal.Filter_verdict v)
        | None -> Error (Printf.sprintf "unknown verdict '%s' in filter" v_raw))
    | Some ("tool", name) ->
        if is_blank name then
          Error "filter tool name must not be blank"
        else
          Ok (Patchbay_signal.Filter_tool_name name)
    | Some ("goal", gid) ->
        if is_blank gid then
          Error "filter goal id must not be blank"
        else
          Ok (Patchbay_signal.Filter_goal_id gid)
    | Some ("has_ref", kind_raw) -> (
        match Patchbay_signal.payload_ref_kind_of_string kind_raw with
        | Some kind -> Ok (Patchbay_signal.Filter_has_ref kind)
        | None ->
            Error (Printf.sprintf "unknown payload_ref_kind '%s'" kind_raw))
    | Some (prefix, _) ->
        Error (Printf.sprintf "unknown filter prefix '%s'" prefix)

let filter_to_string = function
  | Patchbay_signal.Filter_any -> "any"
  | Patchbay_signal.Filter_verdict v ->
      "verdict:" ^ Patchbay_signal.verdict_to_string v
  | Patchbay_signal.Filter_tool_name name -> "tool:" ^ name
  | Patchbay_signal.Filter_goal_id gid -> "goal:" ^ gid
  | Patchbay_signal.Filter_has_ref kind ->
      "has_ref:" ^ Patchbay_signal.payload_ref_kind_to_string kind

let split_top_level_commas s =
  let len = String.length s in
  let rec loop idx depth start acc =
    if idx = len then
      if depth <> 0 then
        Error (Printf.sprintf "unbalanced parentheses in gate '%s'" s)
      else
        Ok (List.rev (String.sub s start (len - start) :: acc))
    else
      match s.[idx] with
      | '(' -> loop (idx + 1) (depth + 1) start acc
      | ')' ->
          if depth = 0 then
            Error (Printf.sprintf "unexpected ')' in gate '%s'" s)
          else
            loop (idx + 1) (depth - 1) start acc
      | ',' when depth = 0 ->
          let chunk = String.sub s start (idx - start) in
          loop (idx + 1) 0 (idx + 1) (chunk :: acc)
      | _ -> loop (idx + 1) depth start acc
  in
  loop 0 0 0 []

let contains_gate_delimiter s =
  String.contains s ',' || String.contains s '(' || String.contains s ')'

let rec parse_gate raw =
  let s = String.trim raw in
  let len = String.length s in
  if String.equal s "true" then
    Ok (Patchbay_signal.Gate_const true)
  else if String.equal s "false" then
    Ok (Patchbay_signal.Gate_const false)
  else if String.equal s "approval_clear" then
    Ok Patchbay_signal.Gate_approval_clear
  else if has_prefix ~prefix:"not(" s && len >= 5 && s.[len - 1] = ')' then
    let inner = String.sub s 4 (len - 5) in
    Result.map (fun g -> Patchbay_signal.Gate_not g) (parse_gate inner)
  else if has_prefix ~prefix:"all(" s && len >= 5 && s.[len - 1] = ')' then (
    let inner = String.sub s 4 (len - 5) in
    if is_blank inner then
      Error "all() gate must contain at least one condition"
    else
      match split_top_level_commas inner with
      | Error _ as err -> err
      | Ok parts ->
          let rec collect acc = function
            | [] -> Ok (Patchbay_signal.Gate_all (List.rev acc))
            | part :: rest -> (
                match parse_gate part with
                | Ok g -> collect (g :: acc) rest
                | Error _ as err -> err)
          in
          collect [] parts)
  else
    match strip_prefix ~prefix:"group_has_idle:" s with
    | Some gid_raw -> (
        match Keeper_group_config.validate_id gid_raw with
        | Ok gid -> Ok (Patchbay_signal.Gate_group_has_idle gid)
        | Error msg -> Error ("invalid group_has_idle gate: " ^ msg))
    | None -> (
        match strip_prefix ~prefix:"goal_phase:" s with
        | Some rest -> (
            match split_once '=' rest with
            | None ->
                Error
                  (Printf.sprintf
                     "goal_phase gate '%s' must use 'goal_phase:<goal_id>=<phase>'"
                     s)
            | Some (goal_id, phase) ->
                if
                  is_blank goal_id || is_blank phase
                  || contains_gate_delimiter goal_id
                  || contains_gate_delimiter phase
                then
                  Error
                    (Printf.sprintf
                       "invalid goal_phase gate '%s'; non-blank without ',', '(', ')'"
                       s)
                else
                  Ok (Patchbay_signal.Gate_goal_phase_is { goal_id; phase }))
        | None -> Error (Printf.sprintf "unknown gate condition '%s'" raw))

let rec gate_to_string = function
  | Patchbay_signal.Gate_const true -> "true"
  | Patchbay_signal.Gate_const false -> "false"
  | Patchbay_signal.Gate_approval_clear -> "approval_clear"
  | Patchbay_signal.Gate_group_has_idle gid ->
      "group_has_idle:" ^ Keeper_group_config.id_to_string gid
  | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } ->
      Printf.sprintf "goal_phase:%s=%s" goal_id phase
  | Patchbay_signal.Gate_not inner ->
      Printf.sprintf "not(%s)" (gate_to_string inner)
  | Patchbay_signal.Gate_all [] -> "true"
  | Patchbay_signal.Gate_all items ->
      Printf.sprintf "all(%s)"
        (items |> List.map gate_to_string |> String.concat ",")

type parse_error =
  | Invalid_toml of string
  | Invalid_schema of string
  | Invalid_graph of Patchbay_signal.validation_error list

let parse_error_to_string = function
  | Invalid_toml msg -> "invalid_toml: " ^ msg
  | Invalid_schema msg -> "invalid_schema: " ^ msg
  | Invalid_graph errs ->
      "invalid_graph: "
      ^ (errs |> List.map Patchbay_signal.validation_error_to_string
       |> String.concat "; ")

let toml_value_kind = function
  | Otoml.TomlString _ -> "string"
  | Otoml.TomlInteger _ -> "integer"
  | Otoml.TomlFloat _ -> "float"
  | Otoml.TomlBoolean _ -> "boolean"
  | Otoml.TomlOffsetDateTime _ -> "offset datetime"
  | Otoml.TomlLocalDateTime _ -> "local datetime"
  | Otoml.TomlLocalDate _ -> "local date"
  | Otoml.TomlLocalTime _ -> "local time"
  | Otoml.TomlArray _ -> "array"
  | Otoml.TomlTable _ -> "table"
  | Otoml.TomlInlineTable _ -> "inline table"
  | Otoml.TomlTableArray _ -> "array of tables"

let expect_string ~ctx = function
  | Otoml.TomlString s -> Ok s
  | ( Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be a string, got %s" ctx
              (toml_value_kind other)))

let expect_bool ~ctx = function
  | Otoml.TomlBoolean b -> Ok b
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be a boolean, got %s" ctx
              (toml_value_kind other)))

let expect_string_array ~ctx = function
  | Otoml.TomlArray items ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest -> (
            match expect_string ~ctx:(Printf.sprintf "%s[%d]" ctx idx) item with
            | Ok s -> loop (idx + 1) (s :: acc) rest
            | Error _ as err -> err)
      in
      loop 0 [] items
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be an array of strings, got %s" ctx
              (toml_value_kind other)))

let expect_table_array ~ctx = function
  | Otoml.TomlTableArray tables ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest -> (
            match item with
            | Otoml.TomlTable entries -> loop (idx + 1) (entries :: acc) rest
            | ( Otoml.TomlString _
              | Otoml.TomlInteger _
              | Otoml.TomlFloat _
              | Otoml.TomlBoolean _
              | Otoml.TomlOffsetDateTime _
              | Otoml.TomlLocalDateTime _
              | Otoml.TomlLocalDate _
              | Otoml.TomlLocalTime _
              | Otoml.TomlArray _
              | Otoml.TomlInlineTable _
              | Otoml.TomlTableArray _ ) as other ->
                Error
                  (Invalid_schema
                     (Printf.sprintf "%s[%d] must be a table, got %s" ctx idx
                        (toml_value_kind other))))
      in
      loop 0 [] tables
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _ ) as other ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s must be an array of tables ([[...]]), got %s" ctx
              (toml_value_kind other)))

let map_schema_err ~ctx = function
  | Ok v -> Ok v
  | Error msg -> Error (Invalid_schema (Printf.sprintf "%s: %s" ctx msg))

let parse_header entries =
  let rec walk name desc enabled op_auth archetype cover = function
    | [] -> (
        match name with
        | None -> Error (Invalid_schema "missing required key [patch].name")
        | Some raw_name ->
            let trimmed = String.trim raw_name in
            if String.equal trimmed "" then
              Error (Invalid_schema "[patch].name must not be blank")
            else
              Ok
                ( trimmed,
                  Option.value desc ~default:"",
                  Option.value enabled ~default:true,
                  Option.value op_auth ~default:false,
                  archetype,
                  cover ))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            Error
              (Invalid_schema
                 "[patch] must not declare 'id'; patch id comes from the filename")
        | "name" ->
            if Option.is_some name then
              Error (Invalid_schema "duplicate key [patch].name")
            else
              Result.bind (expect_string ~ctx:"[patch].name" value) (fun v ->
                  walk (Some v) desc enabled op_auth archetype cover rest)
        | "description" ->
            if Option.is_some desc then
              Error (Invalid_schema "duplicate key [patch].description")
            else
              Result.bind (expect_string ~ctx:"[patch].description" value)
                (fun v ->
                  walk name (Some v) enabled op_auth archetype cover rest)
        | "enabled" ->
            if Option.is_some enabled then
              Error (Invalid_schema "duplicate key [patch].enabled")
            else
              Result.bind (expect_bool ~ctx:"[patch].enabled" value) (fun v ->
                  walk name desc (Some v) op_auth archetype cover rest)
        | "operator_authority" ->
            if Option.is_some op_auth then
              Error (Invalid_schema "duplicate key [patch].operator_authority")
            else
              Result.bind (expect_bool ~ctx:"[patch].operator_authority" value)
                (fun v ->
                  walk name desc enabled (Some v) archetype cover rest)
        | "archetype" ->
            if Option.is_some archetype then
              Error (Invalid_schema "duplicate key [patch].archetype")
            else
              Result.bind (expect_string ~ctx:"[patch].archetype" value)
                (fun raw ->
                  Result.bind
                    (map_schema_err ~ctx:"[patch].archetype"
                       (parse_lane_archetype raw))
                    (fun arch ->
                      walk name desc enabled op_auth (Some arch) cover rest))
        | "cover" ->
            if Option.is_some cover then
              Error (Invalid_schema "duplicate key [patch].cover")
            else
              Result.bind (expect_string ~ctx:"[patch].cover" value) (fun raw ->
                  Result.bind
                    (map_schema_err ~ctx:"[patch].cover" (validate_cover raw))
                    (fun cov ->
                      walk name desc enabled op_auth archetype (Some cov) rest))
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "unknown key '%s' in [patch]" unknown)))
  in
  walk None None None None None None entries

let parse_switch_branch ~ctx raw =
  match split_once '=' raw with
  | None ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s: switch branch '%s' must use '<name>=<filter>'"
              ctx raw))
  | Some (branch_name, filter_raw) ->
      let name = String.trim branch_name in
      if String.equal name "" then
        Error
          (Invalid_schema
             (Printf.sprintf "%s: switch branch name must not be blank" ctx))
      else
        Result.map
          (fun f -> (name, f))
          (map_schema_err ~ctx (parse_filter filter_raw))

let parse_utility idx entries =
  let ctx = Printf.sprintf "[[utilities]][%d]" idx in
  let rec walk uid kind slots gate branches = function
    | [] -> (
        match (uid, kind) with
        | None, _ ->
            Error
              (Invalid_schema (Printf.sprintf "%s: missing required 'id'" ctx))
        | _, None ->
            Error
              (Invalid_schema (Printf.sprintf "%s: missing required 'kind'" ctx))
        | Some id, Some "join" -> (
            if Option.is_some gate || Option.is_some branches then
              Error
                (Invalid_schema
                   (Printf.sprintf
                      "%s: join utility only allows 'slots', not 'gate' or 'branches'"
                      ctx))
            else
              match slots with
              | None ->
                  Error
                    (Invalid_schema
                       (Printf.sprintf
                          "%s: join utility requires 'slots' array" ctx))
              | Some s -> Ok (id, `Join s))
        | Some id, Some "gate" -> (
            if Option.is_some slots || Option.is_some branches then
              Error
                (Invalid_schema
                   (Printf.sprintf
                      "%s: gate utility only allows 'gate', not 'slots' or 'branches'"
                      ctx))
            else
              match gate with
              | None ->
                  Error
                    (Invalid_schema
                       (Printf.sprintf "%s: gate utility requires 'gate' string"
                          ctx))
              | Some g_raw ->
                  Result.map
                    (fun g -> (id, `Gate g))
                    (map_schema_err ~ctx:(ctx ^ ".gate") (parse_gate g_raw)))
        | Some id, Some "switch" -> (
            if Option.is_some slots || Option.is_some gate then
              Error
                (Invalid_schema
                   (Printf.sprintf
                      "%s: switch utility only allows 'branches', not 'slots' or 'gate'"
                      ctx))
            else
              match branches with
              | None ->
                  Error
                    (Invalid_schema
                       (Printf.sprintf
                          "%s: switch utility requires 'branches' array" ctx))
              | Some raw_list ->
                  let rec collect bidx acc = function
                    | [] -> Ok (id, `Switch (List.rev acc))
                    | item :: rest -> (
                        let bctx =
                          Printf.sprintf "%s.branches[%d]" ctx bidx
                        in
                        match parse_switch_branch ~ctx:bctx item with
                        | Ok pair -> collect (bidx + 1) (pair :: acc) rest
                        | Error _ as err -> err)
                  in
                  collect 0 [] raw_list)
        | Some _, Some other ->
            Error
              (Invalid_schema
                 (Printf.sprintf
                    "%s: unknown utility kind '%s' (expected join|gate|switch)"
                    ctx other)))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            if Option.is_some uid then
              Error (Invalid_schema (ctx ^ ": duplicate key 'id'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) kind slots gate branches rest)
        | "kind" ->
            if Option.is_some kind then
              Error (Invalid_schema (ctx ^ ": duplicate key 'kind'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".kind") value) (fun v ->
                  walk uid (Some v) slots gate branches rest)
        | "slots" ->
            if Option.is_some slots then
              Error (Invalid_schema (ctx ^ ": duplicate key 'slots'"))
            else
              Result.bind (expect_string_array ~ctx:(ctx ^ ".slots") value)
                (fun v -> walk uid kind (Some v) gate branches rest)
        | "gate" ->
            if Option.is_some gate then
              Error (Invalid_schema (ctx ^ ": duplicate key 'gate'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".gate") value) (fun v ->
                  walk uid kind slots (Some v) branches rest)
        | "branches" ->
            if Option.is_some branches then
              Error (Invalid_schema (ctx ^ ": duplicate key 'branches'"))
            else
              Result.bind (expect_string_array ~ctx:(ctx ^ ".branches") value)
                (fun v -> walk uid kind slots gate (Some v) rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "%s: unknown key '%s'" ctx unknown)))
  in
  walk None None None None None entries

let parse_cable idx entries =
  let ctx = Printf.sprintf "[[cables]][%d]" idx in
  let rec walk cid from_s to_s wake_s when_s excl gate_s = function
    | [] -> (
        match (cid, from_s, to_s) with
        | None, _, _ -> Error (Invalid_schema (ctx ^ ": missing required 'id'"))
        | _, None, _ ->
            Error (Invalid_schema (ctx ^ ": missing required 'from'"))
        | _, _, None -> Error (Invalid_schema (ctx ^ ": missing required 'to'"))
        | Some id, Some f_raw, Some t_raw ->
            Result.bind
              (map_schema_err ~ctx:(ctx ^ ".from") (parse_out_jack f_raw))
              (fun from_jack ->
                Result.bind
                  (map_schema_err ~ctx:(ctx ^ ".to") (parse_in_jack t_raw))
                  (fun to_jack ->
                    let wake_res =
                      match wake_s with
                      | None -> Ok Patchbay_signal.Wake_now
                      | Some w_raw -> (
                          match Patchbay_signal.wake_mode_of_string w_raw with
                          | Some w -> Ok w
                          | None ->
                              Error
                                (Invalid_schema
                                   (Printf.sprintf
                                      "%s.wake: unknown wake mode '%s' (expected now|at_tick|carry)"
                                      ctx w_raw)))
                    in
                    let filter_res =
                      match when_s with
                      | None -> Ok Patchbay_signal.Filter_any
                      | Some w ->
                          map_schema_err ~ctx:(ctx ^ ".when") (parse_filter w)
                    in
                    let gate_res =
                      match gate_s with
                      | None -> Ok None
                      | Some g ->
                          Result.map Option.some
                            (map_schema_err ~ctx:(ctx ^ ".gate") (parse_gate g))
                    in
                    Result.bind wake_res (fun wake ->
                        Result.bind filter_res (fun filter ->
                            Result.map
                              (fun gate ->
                                {
                                  Patchbay_signal.id;
                                  from_jack;
                                  to_jack;
                                  wake;
                                  filter;
                                  exclude_actor =
                                    Option.value excl ~default:false;
                                  gate;
                                })
                              gate_res)))))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            if Option.is_some cid then
              Error (Invalid_schema (ctx ^ ": duplicate key 'id'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) from_s to_s wake_s when_s excl gate_s rest)
        | "from" ->
            if Option.is_some from_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'from'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".from") value) (fun v ->
                  walk cid (Some v) to_s wake_s when_s excl gate_s rest)
        | "to" ->
            if Option.is_some to_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'to'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".to") value) (fun v ->
                  walk cid from_s (Some v) wake_s when_s excl gate_s rest)
        | "wake" ->
            if Option.is_some wake_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'wake'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".wake") value) (fun v ->
                  walk cid from_s to_s (Some v) when_s excl gate_s rest)
        | "when" ->
            if Option.is_some when_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'when'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".when") value) (fun v ->
                  walk cid from_s to_s wake_s (Some v) excl gate_s rest)
        | "exclude_actor" ->
            if Option.is_some excl then
              Error (Invalid_schema (ctx ^ ": duplicate key 'exclude_actor'"))
            else
              Result.bind (expect_bool ~ctx:(ctx ^ ".exclude_actor") value)
                (fun v ->
                  walk cid from_s to_s wake_s when_s (Some v) gate_s rest)
        | "gate" ->
            if Option.is_some gate_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'gate'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".gate") value) (fun v ->
                  walk cid from_s to_s wake_s when_s excl (Some v) rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "%s: unknown key '%s'" ctx unknown)))
  in
  walk None None None None None None None entries

let parse_insert_scope raw =
  if String.equal raw "all" then
    Ok `All_keepers
  else
    match split_once ':' raw with
    | Some ("group", gid_raw) ->
        Result.map
          (fun gid -> `Group gid)
          (Keeper_group_config.validate_id gid_raw)
    | Some ("keeper", name) when not (is_blank name) -> Ok (`Keeper name)
    | Some ("keeper", _) -> Error "insert scope keeper name must not be blank"
    | Some _ | None ->
        Error
          (Printf.sprintf
             "invalid insert scope '%s' (expected all | group:<id> | keeper:<name>)"
             raw)

let insert_scope_to_string = function
  | `All_keepers -> "all"
  | `Group gid -> "group:" ^ Keeper_group_config.id_to_string gid
  | `Keeper name -> "keeper:" ^ name

let parse_insert_point raw =
  match raw with
  | "before_turn" -> Ok Patchbay_signal.Before_turn
  | "before_transition" -> Ok Patchbay_signal.Before_transition
  | "before_tool" -> Ok (Patchbay_signal.Before_tool { tool_filter = None })
  | "after_tool" -> Ok (Patchbay_signal.After_tool { tool_filter = None })
  | other -> (
      match strip_prefix ~prefix:"before_tool:" other with
      | Some t when not (is_blank t) ->
          Ok (Patchbay_signal.Before_tool { tool_filter = Some t })
      | Some _ -> Error "before_tool filter must not be blank"
      | None -> (
          match strip_prefix ~prefix:"after_tool:" other with
          | Some t when not (is_blank t) ->
              Ok (Patchbay_signal.After_tool { tool_filter = Some t })
          | Some _ -> Error "after_tool filter must not be blank"
          | None -> Error (Printf.sprintf "unknown insert point '%s'" other)))

let insert_point_to_string = function
  | Patchbay_signal.Before_turn -> "before_turn"
  | Patchbay_signal.Before_transition -> "before_transition"
  | Patchbay_signal.Before_tool { tool_filter = None } -> "before_tool"
  | Patchbay_signal.Before_tool { tool_filter = Some t } -> "before_tool:" ^ t
  | Patchbay_signal.After_tool { tool_filter = None } -> "after_tool"
  | Patchbay_signal.After_tool { tool_filter = Some t } -> "after_tool:" ^ t

let parse_addon_tool_ref raw =
  match split_once '/' raw with
  | None ->
      Error
        (Printf.sprintf
           "insert addon '%s' must use '<run_id>/<installation_id>:<tool_name>'"
           raw)
  | Some (run_id, rest) -> (
      match split_once ':' rest with
      | None ->
          Error
            (Printf.sprintf
               "insert addon '%s' must use '<run_id>/<installation_id>:<tool_name>'"
               raw)
      | Some (installation_id, tool_name) ->
          if
            is_blank run_id || is_blank installation_id || is_blank tool_name
            || String.contains installation_id '/'
            || String.contains tool_name ':'
          then
            Error (Printf.sprintf "invalid insert addon reference '%s'" raw)
          else
            Ok { Patchbay_signal.run_id; installation_id; tool_name })

let addon_tool_ref_to_string (r : Patchbay_signal.addon_tool_ref) =
  Printf.sprintf "%s/%s:%s" r.run_id r.installation_id r.tool_name

let parse_insert idx entries =
  let ctx = Printf.sprintf "[[inserts]][%d]" idx in
  let rec walk iid scope_s point_s addon_s gate_s = function
    | [] -> (
        match (iid, scope_s, point_s) with
        | None, _, _ -> Error (Invalid_schema (ctx ^ ": missing required 'id'"))
        | Some id, _, _ when is_blank id ->
            Error (Invalid_schema (ctx ^ ".id must not be blank"))
        | _, None, _ ->
            Error (Invalid_schema (ctx ^ ": missing required 'scope'"))
        | _, _, None ->
            Error (Invalid_schema (ctx ^ ": missing required 'point'"))
        | Some id, Some sc_raw, Some pt_raw -> (
            match (addon_s, gate_s) with
            | None, None ->
                Error
                  (Invalid_schema
                     (ctx ^ ": insert must specify at least 'addon' or 'gate'"))
            | Some _, None | None, Some _ | Some _, Some _ ->
                Result.bind
                  (map_schema_err ~ctx:(ctx ^ ".scope")
                     (parse_insert_scope sc_raw))
                  (fun target_scope ->
                    Result.bind
                      (map_schema_err ~ctx:(ctx ^ ".point")
                         (parse_insert_point pt_raw))
                      (fun point ->
                        let addon_res =
                          match addon_s with
                          | None -> Ok None
                          | Some a ->
                              Result.map Option.some
                                (map_schema_err ~ctx:(ctx ^ ".addon")
                                   (parse_addon_tool_ref a))
                        in
                        let gate_res =
                          match gate_s with
                          | None -> Ok None
                          | Some g ->
                              Result.map Option.some
                                (map_schema_err ~ctx:(ctx ^ ".gate")
                                   (parse_gate g))
                        in
                        Result.bind addon_res (fun handler_addon ->
                            Result.map
                              (fun gate ->
                                {
                                  Patchbay_signal.id;
                                  target_scope;
                                  point;
                                  handler_addon;
                                  gate;
                                })
                              gate_res)))))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            if Option.is_some iid then
              Error (Invalid_schema (ctx ^ ": duplicate key 'id'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) scope_s point_s addon_s gate_s rest)
        | "scope" ->
            if Option.is_some scope_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'scope'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".scope") value) (fun v ->
                  walk iid (Some v) point_s addon_s gate_s rest)
        | "point" ->
            if Option.is_some point_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'point'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".point") value) (fun v ->
                  walk iid scope_s (Some v) addon_s gate_s rest)
        | "addon" ->
            if Option.is_some addon_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'addon'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".addon") value) (fun v ->
                  walk iid scope_s point_s (Some v) gate_s rest)
        | "gate" ->
            if Option.is_some gate_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'gate'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".gate") value) (fun v ->
                  walk iid scope_s point_s addon_s (Some v) rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "%s: unknown key '%s'" ctx unknown)))
  in
  walk None None None None None entries

let map_indexed_result fn items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match fn idx item with
        | Ok v -> loop (idx + 1) (v :: acc) rest
        | Error _ as err -> err)
  in
  loop 0 [] items

let check_unique_insert_ids inserts =
  let rec loop seen = function
    | [] -> Ok ()
    | (ins : Patchbay_signal.insert_binding) :: rest ->
        if List.exists (String.equal ins.id) seen then
          Error
            (Invalid_schema
               (Printf.sprintf "duplicate [[inserts]] id '%s'" ins.id))
        else
          loop (ins.id :: seen) rest
  in
  loop [] inserts

let cable_targets_addon_act (cable : Patchbay_signal.cable) =
  match cable.to_jack.port with
  | Patchbay_signal.In_addon_act _ -> true
  | Patchbay_signal.In_keeper_inbox
  | Patchbay_signal.In_group_dispatch_one
  | Patchbay_signal.In_group_route_owner
  | Patchbay_signal.In_group_broadcast
  | Patchbay_signal.In_group_quorum _
  | Patchbay_signal.In_addon_refresh
  | Patchbay_signal.In_utility_slot _
  | Patchbay_signal.In_utility_trigger ->
      false

let has_addon_act cables = List.exists cable_targets_addon_act cables

let has_addon_act_cable (doc : patch_doc) = has_addon_act doc.cables

let parse_toml ~id content =
  match validate_patch_id id with
  | Error msg -> Error (Invalid_schema msg)
  | Ok valid_id -> (
      match Otoml_strings.parse content with
      | Error msg -> Error (Invalid_toml msg)
      | Ok (Otoml.TomlTable pairs) ->
          let rec walk header utilities cables inserts = function
            | [] -> (
                match header with
                | None ->
                    Error (Invalid_schema "missing required [patch] table")
                | Some
                    ( name,
                      description,
                      enabled,
                      operator_authority,
                      archetype,
                      cover ) -> (
                    let utilities = Option.value utilities ~default:[] in
                    let cables = Option.value cables ~default:[] in
                    let inserts = Option.value inserts ~default:[] in
                    if inserts <> [] && not operator_authority then
                      Error
                        (Invalid_schema
                           "patches declaring [[inserts]] must set [patch].operator_authority = true")
                    else if has_addon_act cables && not operator_authority then
                      Error
                        (Invalid_schema
                           "patches declaring in.act:<action_id> cables must set [patch].operator_authority = true")
                    else
                      match check_unique_insert_ids inserts with
                      | Error _ as err -> err
                      | Ok () -> (
                          match
                            Patchbay_signal.validate_graph ~utilities ~cables
                          with
                          | Error errs -> Error (Invalid_graph errs)
                          | Ok () ->
                              Ok
                                {
                                  id = valid_id;
                                  name;
                                  description;
                                  enabled;
                                  operator_authority;
                                  archetype;
                                  cover;
                                  utilities;
                                  cables;
                                  inserts;
                                })))
            | (key, value) :: rest -> (
                match key with
                | "patch" -> (
                    if Option.is_some header then
                      Error (Invalid_schema "duplicate [patch] table")
                    else
                      match value with
                      | Otoml.TomlTable entries ->
                          Result.bind (parse_header entries) (fun h ->
                              walk (Some h) utilities cables inserts rest)
                      | ( Otoml.TomlString _
                        | Otoml.TomlInteger _
                        | Otoml.TomlFloat _
                        | Otoml.TomlBoolean _
                        | Otoml.TomlOffsetDateTime _
                        | Otoml.TomlLocalDateTime _
                        | Otoml.TomlLocalDate _
                        | Otoml.TomlLocalTime _
                        | Otoml.TomlArray _
                        | Otoml.TomlInlineTable _
                        | Otoml.TomlTableArray _ ) as other ->
                          Error
                            (Invalid_schema
                               (Printf.sprintf
                                  "[patch] must be a table, got %s"
                                  (toml_value_kind other))))
                | "utilities" ->
                    if Option.is_some utilities then
                      Error (Invalid_schema "duplicate [[utilities]] section")
                    else
                      Result.bind
                        (expect_table_array ~ctx:"[[utilities]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_utility tbls)
                            (fun us ->
                              walk header (Some us) cables inserts rest))
                | "cables" ->
                    if Option.is_some cables then
                      Error (Invalid_schema "duplicate [[cables]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[cables]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_cable tbls)
                            (fun cs ->
                              walk header utilities (Some cs) inserts rest))
                | "inserts" ->
                    if Option.is_some inserts then
                      Error (Invalid_schema "duplicate [[inserts]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[inserts]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_insert tbls)
                            (fun ins ->
                              walk header utilities cables (Some ins) rest))
                | unknown ->
                    Error
                      (Invalid_schema
                         (Printf.sprintf
                            "unexpected top-level key '%s' in patch TOML"
                            unknown)))
          in
          walk None None None None pairs
      | Ok
          (( Otoml.TomlString _
           | Otoml.TomlInteger _
           | Otoml.TomlFloat _
           | Otoml.TomlBoolean _
           | Otoml.TomlOffsetDateTime _
           | Otoml.TomlLocalDateTime _
           | Otoml.TomlLocalDate _
           | Otoml.TomlLocalTime _
           | Otoml.TomlArray _
           | Otoml.TomlInlineTable _
           | Otoml.TomlTableArray _ ) as other) ->
          Error
            (Invalid_schema
               (Printf.sprintf "TOML root must be a table, got %s"
                  (toml_value_kind other))))

let quote_toml_string s =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  String.iter
    (fun ch ->
      match ch with
      | '\\' -> Buffer.add_string buf "\\\\"
      | '"' -> Buffer.add_string buf "\\\""
      | '\b' -> Buffer.add_string buf "\\b"
      | '\t' -> Buffer.add_string buf "\\t"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\012' -> Buffer.add_string buf "\\f"
      | '\r' -> Buffer.add_string buf "\\r"
      | c ->
          let code = Char.code c in
          if code < 0x20 || code = 0x7f then
            Buffer.add_string buf (Printf.sprintf "\\u%04x" code)
          else
            Buffer.add_char buf c)
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf

let render_string_array items =
  "[" ^ (items |> List.map quote_toml_string |> String.concat ", ") ^ "]"

let to_toml_string (doc : patch_doc) =
  let buf = Buffer.create 512 in
  Buffer.add_string buf
    (Printf.sprintf
       "[patch]\nname = %s\ndescription = %s\nenabled = %b\noperator_authority = %b\n"
       (quote_toml_string doc.name)
       (quote_toml_string doc.description)
       doc.enabled doc.operator_authority);
  (match doc.archetype with
  | None -> ()
  | Some arch ->
      Buffer.add_string buf
        (Printf.sprintf "archetype = %s\n"
           (quote_toml_string (lane_archetype_to_string arch))));
  (match doc.cover with
  | None -> ()
  | Some cov ->
      Buffer.add_string buf
        (Printf.sprintf "cover = %s\n" (quote_toml_string cov)));
  List.iter
    (fun (uid, spec) ->
      Buffer.add_string buf
        (Printf.sprintf "\n[[utilities]]\nid = %s\n" (quote_toml_string uid));
      match spec with
      | `Join slots ->
          Buffer.add_string buf
            (Printf.sprintf "kind = \"join\"\nslots = %s\n"
               (render_string_array slots))
      | `Gate cond ->
          Buffer.add_string buf
            (Printf.sprintf "kind = \"gate\"\ngate = %s\n"
               (quote_toml_string (gate_to_string cond)))
      | `Switch branches ->
          let rendered =
            List.map
              (fun (b, f) -> Printf.sprintf "%s=%s" b (filter_to_string f))
              branches
          in
          Buffer.add_string buf
            (Printf.sprintf "kind = \"switch\"\nbranches = %s\n"
               (render_string_array rendered)))
    doc.utilities;
  List.iter
    (fun (cable : Patchbay_signal.cable) ->
      Buffer.add_string buf
        (Printf.sprintf
           "\n[[cables]]\nid = %s\nfrom = %s\nto = %s\nwake = %s\nwhen = %s\nexclude_actor = %b\n"
           (quote_toml_string cable.id)
           (quote_toml_string (out_jack_to_string cable.from_jack))
           (quote_toml_string (in_jack_to_string cable.to_jack))
           (quote_toml_string (Patchbay_signal.wake_mode_to_string cable.wake))
           (quote_toml_string (filter_to_string cable.filter))
           cable.exclude_actor);
      match cable.gate with
      | None -> ()
      | Some cond ->
          Buffer.add_string buf
            (Printf.sprintf "gate = %s\n"
               (quote_toml_string (gate_to_string cond))))
    doc.cables;
  List.iter
    (fun (ins : Patchbay_signal.insert_binding) ->
      Buffer.add_string buf
        (Printf.sprintf "\n[[inserts]]\nid = %s\nscope = %s\npoint = %s\n"
           (quote_toml_string ins.id)
           (quote_toml_string (insert_scope_to_string ins.target_scope))
           (quote_toml_string (insert_point_to_string ins.point)));
      (match ins.handler_addon with
      | None -> ()
      | Some addon ->
          Buffer.add_string buf
            (Printf.sprintf "addon = %s\n"
               (quote_toml_string (addon_tool_ref_to_string addon))));
      match ins.gate with
      | None -> ()
      | Some cond ->
          Buffer.add_string buf
            (Printf.sprintf "gate = %s\n"
               (quote_toml_string (gate_to_string cond))))
    doc.inserts;
  Buffer.contents buf

type caller =
  | Operator
  | Keeper of string

type auth_error =
  | Operator_authority_required of string
  | Protected_patch_immutable_by_keeper of string

let auth_error_to_string = function
  | Operator_authority_required reason ->
      "operator_authority_required: " ^ reason
  | Protected_patch_immutable_by_keeper id ->
      Printf.sprintf
        "protected_patch_immutable_by_keeper: patch '%s' requires Operator authority"
        id

let is_protected (doc : patch_doc) =
  doc.operator_authority || doc.inserts <> [] || has_addon_act doc.cables

let authorize_write ~caller ~existing ~(candidate : patch_doc) =
  if candidate.inserts <> [] && not candidate.operator_authority then
    Error
      (Operator_authority_required
         "patches declaring [[inserts]] must set operator_authority = true")
  else if has_addon_act candidate.cables && not candidate.operator_authority then
    Error
      (Operator_authority_required
         "patches declaring in.act:<action_id> cables must set operator_authority = true")
  else
    match caller with
    | Operator -> Ok ()
    | Keeper _ -> (
        match existing with
        | Some prev when is_protected prev ->
            Error (Protected_patch_immutable_by_keeper prev.id)
        | Some _ | None ->
            if candidate.operator_authority then
              Error
                (Operator_authority_required
                   "setting operator_authority = true requires Operator (CanAdmin)")
            else if candidate.inserts <> [] then
              Error
                (Operator_authority_required
                   "wiring [[inserts]] hooks requires Operator (CanAdmin)")
            else if has_addon_act candidate.cables then
              Error
                (Operator_authority_required
                   "wiring in.act:<action_id> cables requires Operator (CanAdmin)")
            else
              Ok ())

let authorize_delete ~caller ~(existing : patch_doc) =
  match caller with
  | Operator -> Ok ()
  | Keeper _ ->
      if is_protected existing then
        Error (Protected_patch_immutable_by_keeper existing.id)
      else
        Ok ()

let patches_dir ~config_root = Filename.concat config_root "patches"

let patch_file_path ~config_root ~id =
  Filename.concat (patches_dir ~config_root) (id ^ ".toml")

type refused_reason =
  | Refused_dir_error
  | Refused_invalid_filename
  | Refused_io_error
  | Refused_invalid_toml
  | Refused_invalid_schema
  | Refused_invalid_graph

let refused_reason_to_string = function
  | Refused_dir_error -> "dir_error"
  | Refused_invalid_filename -> "invalid_filename"
  | Refused_io_error -> "io_error"
  | Refused_invalid_toml -> "invalid_toml"
  | Refused_invalid_schema -> "invalid_schema"
  | Refused_invalid_graph -> "invalid_graph"

let refused_reason_of_parse_error = function
  | Invalid_toml _ -> Refused_invalid_toml
  | Invalid_schema _ -> Refused_invalid_schema
  | Invalid_graph _ -> Refused_invalid_graph

type refused_patch = {
  id_or_file : string;
  reason : refused_reason;
  detail : string;
}

type scan_result = {
  active_patches : patch_doc list;
  refused_patches : refused_patch list;
}

let is_enoent_path path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) -> code = Unix.ENOENT
  | (_ : Unix.stats) -> false

type file_read_outcome =
  | File_absent
  | File_contents of string
  | File_error of string

let read_regular_file path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then
        File_absent
      else
        File_error (Printf.sprintf "stat %s: %s" path (Unix.error_message code))
  | st ->
      if st.Unix.st_kind <> Unix.S_REG then
        File_error (Printf.sprintf "%s is not a regular file" path)
      else (
        match Fs_compat.load_file path with
        | content -> File_contents content
        | exception Unix.Unix_error (code, _, _) ->
            if code = Unix.ENOENT then
              File_absent
            else
              File_error
                (Printf.sprintf "read %s: %s" path (Unix.error_message code))
        | exception Sys_error msg ->
            if is_enoent_path path then File_absent else File_error msg)

let strip_toml_suffix filename =
  if Filename.check_suffix filename ".toml" then
    Some (String.sub filename 0 (String.length filename - 5))
  else
    None

let scan_dir ~config_root =
  let dir = patches_dir ~config_root in
  match Sys.readdir dir with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then
        { active_patches = []; refused_patches = [] }
      else
        {
          active_patches = [];
          refused_patches =
            [
              {
                id_or_file = dir;
                reason = Refused_dir_error;
                detail =
                  Printf.sprintf "readdir %s: %s" dir (Unix.error_message code);
              };
            ];
        }
  | exception Sys_error msg ->
      if is_enoent_path dir then
        { active_patches = []; refused_patches = [] }
      else
        {
          active_patches = [];
          refused_patches =
            [ { id_or_file = dir; reason = Refused_dir_error; detail = msg } ];
        }
  | entries ->
      let docs = ref [] in
      let invalid_files = ref [] in
      let refused_ids = ref [] in
      Array.iter
        (fun filename ->
          match strip_toml_suffix filename with
          | None -> ()
          | Some stem -> (
              match validate_patch_id stem with
              | Error detail ->
                  invalid_files :=
                    {
                      id_or_file = filename;
                      reason = Refused_invalid_filename;
                      detail;
                    }
                    :: !invalid_files
              | Ok id -> (
                  let path = patch_file_path ~config_root ~id in
                  match read_regular_file path with
                  | File_absent -> ()
                  | File_error detail ->
                      refused_ids :=
                        { id_or_file = id; reason = Refused_io_error; detail }
                        :: !refused_ids
                  | File_contents content -> (
                      match parse_toml ~id content with
                      | Ok doc -> docs := doc :: !docs
                      | Error err ->
                          refused_ids :=
                            {
                              id_or_file = id;
                              reason = refused_reason_of_parse_error err;
                              detail = parse_error_to_string err;
                            }
                            :: !refused_ids))))
        entries;
      let sorted_docs =
        List.sort
          (fun (a : patch_doc) (b : patch_doc) -> String.compare a.id b.id)
          !docs
      in
      let enabled_entries =
        sorted_docs
        |> List.filter (fun (d : patch_doc) -> d.enabled)
        |> List.map (fun (d : patch_doc) -> (d.id, d.utilities, d.cables))
      in
      let active_patches, cycle_refused =
        match Patchbay_signal.validate_patch_union enabled_entries with
        | Ok () -> (sorted_docs, [])
        | Error cycles ->
            let cycles_for pid =
              List.filter
                (fun (c : Patchbay_signal.cross_patch_cycle) ->
                  List.exists (String.equal pid) c.patch_ids)
                cycles
            in
            List.fold_right
              (fun (d : patch_doc) (keep, quarantined) ->
                if not d.enabled then
                  (d :: keep, quarantined)
                else
                  match cycles_for d.id with
                  | [] -> (d :: keep, quarantined)
                  | cs ->
                      let detail =
                        cs
                        |> List.map
                             (Patchbay_signal.cross_patch_cycle_to_string
                                ~for_patch_id:d.id)
                        |> String.concat "; "
                      in
                      ( keep,
                        {
                          id_or_file = d.id;
                          reason = Refused_invalid_graph;
                          detail;
                        }
                        :: quarantined ))
              sorted_docs ([], [])
      in
      let sort_refused =
        List.sort (fun (a : refused_patch) (b : refused_patch) ->
            String.compare a.id_or_file b.id_or_file)
      in
      {
        active_patches;
        refused_patches =
          sort_refused !invalid_files
          @ sort_refused (cycle_refused @ !refused_ids);
      }

let save_atomic ~config_root ~caller ~existing (doc : patch_doc) =
  match validate_patch_id doc.id with
  | Error _ as err -> err
  | Ok valid_id -> (
      let trimmed_name = String.trim doc.name in
      if String.equal trimmed_name "" then
        Error "[patch].name must not be blank"
      else
        match authorize_write ~caller ~existing ~candidate:doc with
        | Error err -> Error (auth_error_to_string err)
        | Ok () -> (
            match check_unique_insert_ids doc.inserts with
            | Error err -> Error (parse_error_to_string err)
            | Ok () -> (
                match
                  Patchbay_signal.validate_graph ~utilities:doc.utilities
                    ~cables:doc.cables
                with
                | Error errs ->
                    Error (parse_error_to_string (Invalid_graph errs))
                | Ok () -> (
                    let normalized =
                      { doc with id = valid_id; name = trimmed_name }
                    in
                    let rendered = to_toml_string normalized in
                    match parse_toml ~id:valid_id rendered with
                    | Error err -> Error (parse_error_to_string err)
                    | Ok _ -> (
                        let union_check =
                          if not normalized.enabled then
                            Ok ()
                          else
                            let scan = scan_dir ~config_root in
                            match
                              List.find_opt
                                (fun (r : refused_patch) ->
                                  match r.reason with
                                  | Refused_dir_error -> true
                                  | Refused_invalid_filename | Refused_io_error
                                  | Refused_invalid_toml
                                  | Refused_invalid_schema
                                  | Refused_invalid_graph ->
                                      false)
                                scan.refused_patches
                            with
                            | Some dir_err -> Error dir_err.detail
                            | None -> (
                                let peer_enabled =
                                  List.filter
                                    (fun (p : patch_doc) ->
                                      p.enabled
                                      && not (String.equal p.id valid_id))
                                    scan.active_patches
                                in
                                let union_entries =
                                  ( valid_id,
                                    normalized.utilities,
                                    normalized.cables )
                                  :: List.map
                                       (fun (p : patch_doc) ->
                                         (p.id, p.utilities, p.cables))
                                       peer_enabled
                                in
                                match
                                  Patchbay_signal.validate_patch_union
                                    union_entries
                                with
                                | Ok () -> Ok ()
                                | Error cycles ->
                                    let msg =
                                      cycles
                                      |> List.map
                                           (Patchbay_signal
                                            .cross_patch_cycle_to_string
                                              ~for_patch_id:valid_id)
                                      |> String.concat "; "
                                    in
                                    Error msg)
                        in
                        match union_check with
                        | Error _ as err -> err
                        | Ok () -> (
                            let dir = patches_dir ~config_root in
                            match Fs_compat.mkdir_p dir with
                            | exception Unix.Unix_error (code, _, _) ->
                                Error
                                  (Printf.sprintf "mkdir %s: %s" dir
                                     (Unix.error_message code))
                            | exception Sys_error msg -> Error msg
                            | () ->
                                let path =
                                  patch_file_path ~config_root ~id:valid_id
                                in
                                Fs_compat.save_file_atomic path rendered))))))
