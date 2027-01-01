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

module Owner = struct
  type t = string

  let of_string text = text
  let to_string owner = owner
  let equal = String.equal
end

type authority =
  | Operator_authority
  | Owned of Owner.t
  | Shared

type patch_doc = {
  id : string;
  name : string;
  description : string;
  enabled : bool;
  authority : authority;
  archetype : lane_archetype option;
  cover : string option;
  mounted : Patchbay_first_class.module_addr list;
  bays : Patchbay_bay_layout.bay_pin list;
  utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
  walks : Patchbay_walks.walk list;
  judges : Patchbay_judges.judge list;
  outside_text : string Outside_text_laws.rule list;
  cables : Patchbay_signal.cable list;
}

(* Only an operator's patch may wire operator parts, open a panel seat or
   run a walk. A person's own patch is no operator's. *)
let authority_is_operator = function
  | Operator_authority -> true
  | Owned _ | Shared -> false

let has_operator_authority (doc : patch_doc) = authority_is_operator doc.authority

let wiring (doc : patch_doc) : Patchbay_wiring.patch =
  {
    patch_id = doc.id;
    walks = doc.walks;
    judges = doc.judges;
    utilities = doc.utilities;
    cables = doc.cables;
  }

let walk_ids (walks : Patchbay_walks.walk list) =
  List.map (fun (walk : Patchbay_walks.walk) -> walk.id) walks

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
    match Patchbay_first_class.validate_slug raw with
    | Ok _ -> Ok raw
    | Error _ ->
        Error
          (Printf.sprintf
             "invalid cover '%s'; expected lowercase slug [a-z0-9]+(-[a-z0-9]+)* (1..64) or same-origin root-relative path ^/[A-Za-z0-9._/-]+$ (2..256)"
             raw)

let validate_patch_slug raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> Ok id
  | Error msg -> Error ("invalid patch id: " ^ msg)

let validate_patch_id raw =
  Result.map Patchbay_first_class.slug_to_string (validate_patch_slug raw)

let has_prefix ~prefix s =
  let plen = String.length prefix in
  String.length s >= plen && String.equal (String.sub s 0 plen) prefix

let strip_prefix ~prefix s =
  if has_prefix ~prefix s then
    let plen = String.length prefix in
    Some (String.sub s plen (String.length s - plen))
  else
    None

(* A goal id in a patch follows the Goal store's rule: not blank and not
   padded. The store refuses a padded id for every Goal it creates, so a
   cable that waits on one waits on a Goal no one can make. *)
let check_goal_id ~what goal_id =
  Result.map_error
    (fun error ->
      Printf.sprintf "%s goal id %S: %s" what goal_id
        (Goal_id_rule.error_to_string error))
    (Goal_id_rule.validate goal_id)

let parse_simple_filter raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "any" then
    Ok Patchbay_signal.Filter_any
  else
    match String.split_first ~sep:":" trimmed with
    | None -> Error (Printf.sprintf "unknown filter '%s'" raw)
    | Some ("writer", raw) ->
        let rec parse seen = function
          | [] -> Ok (Patchbay_signal.Filter_writers (List.rev seen))
          | name :: rest -> (
              match Outside_text_vocabulary.channel_writer_named name with
              | None -> Error (Printf.sprintf "unknown channel writer %S" name)
              | Some writer when Outside_text_laws.mem_standing seen writer ->
                  Error (Printf.sprintf "duplicate channel writer %S" name)
              | Some writer -> parse (writer :: seen) rest)
        in
        parse [] (String.split_on_char ',' raw)
    | Some (name, value) when String.equal name Patchbay_channel_filter.name ->
        Result.map (fun channels -> Patchbay_signal.Filter_channels channels)
          (Patchbay_channel_filter.of_value value)
    | Some ("effect", raw) ->
        let rec parse seen = function
          | [] -> Ok (Patchbay_signal.Filter_effects (List.rev seen))
          | name :: rest -> (
              match Outside_text_vocabulary.effect_named name with
              | None -> Error (Printf.sprintf "unknown effect %S" name)
              | Some kind when Outside_text_laws.mem_effect seen kind ->
                  Error (Printf.sprintf "duplicate effect %S" name)
              | Some kind -> parse (kind :: seen) rest)
        in
        parse [] (String.split_on_char ',' raw)
    | Some ("verdict", v_raw) -> (
        match Patchbay_signal.verdict_of_string v_raw with
        | Some v -> Ok (Patchbay_signal.Filter_verdict v)
        | None -> Error (Printf.sprintf "unknown verdict '%s' in filter" v_raw))
    | Some ("tool", name) -> (
        (* A tool event reaches a patch only through a [tool:<name>] cable,
           so a filter names a tool the way that address does. *)
        match
          Patchbay_first_class.validate_out_jack
            {
              Patchbay_first_class.owner = Patchbay_first_class.Mod_tool name;
              port = Patchbay_first_class.Out_all;
            }
        with
        | Ok () -> Ok (Patchbay_signal.Filter_tool_name name)
        | Error errors ->
            Error
              (Printf.sprintf "invalid filter '%s': %s" raw
                 (errors
                 |> List.map Patchbay_first_class.jack_error_to_string
                 |> String.concat "; ")))
    | Some ("goal", gid) ->
        Result.map
          (fun () -> Patchbay_signal.Filter_goal_id gid)
          (check_goal_id ~what:"filter" gid)
    | Some ("group_goals", name) ->
        Patchbay_first_class.validate_slug name
        |> Result.map (fun id -> Patchbay_signal.Filter_group_goals id)
        |> Result.map_error (fun reason -> "invalid group in Goal filter: " ^ reason)
    | Some ("has_ref", kind_raw) -> (
        match Patchbay_first_class.payload_ref_kind_of_string kind_raw with
        | Some kind -> Ok (Patchbay_signal.Filter_has_ref kind)
        | None ->
            Error (Printf.sprintf "unknown payload_ref_kind '%s'" kind_raw))
    | Some (prefix, _) ->
        Error (Printf.sprintf "unknown filter prefix '%s'" prefix)

let parse_filter raw =
  match String.split_first ~sep:Patchbay_slack_mentions.separator (String.trim raw) with
  | None -> parse_simple_filter raw
  | Some (selection, value) ->
      let add writers =
        Result.map
          (fun allow -> Patchbay_signal.Filter_slack_mentions { writers; allow })
          (Patchbay_slack_mentions.of_value value)
      in
      match parse_simple_filter selection with
      | Ok Filter_any -> add None
      | Ok (Filter_writers writers) when Outside_text_laws.mem_standing writers Guest ->
          add (Some writers)
      | Ok (Filter_writers _ | Filter_slack_mentions _ | Filter_channels _ | Filter_effects _
           | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _)
      | Error _ -> Error "Slack mentions require a writer selection including guest"

let writer_filter writers =
  "writer:" ^ String.concat "," (List.map Outside_text_vocabulary.standing writers)

let filter_to_string = function
  | Patchbay_signal.Filter_any -> "any"
  | Patchbay_signal.Filter_writers writers -> writer_filter writers
  | Patchbay_signal.Filter_slack_mentions { writers; allow } ->
      Option.fold ~none:"any" ~some:writer_filter writers
      ^ Patchbay_slack_mentions.separator ^ Patchbay_slack_mentions.to_value allow
  | Patchbay_signal.Filter_channels channels -> Patchbay_channel_filter.to_string channels
  | Patchbay_signal.Filter_effects kinds ->
      "effect:" ^ String.concat "," (List.map Outside_text_vocabulary.effect_name kinds)
  | Patchbay_signal.Filter_verdict v ->
      "verdict:" ^ Patchbay_signal.verdict_to_string v
  | Patchbay_signal.Filter_tool_name name -> "tool:" ^ name
  | Patchbay_signal.Filter_goal_id gid -> "goal:" ^ gid
  | Patchbay_signal.Filter_group_goals group ->
      "group_goals:" ^ Patchbay_first_class.slug_to_string group
  | Patchbay_signal.Filter_has_ref kind ->
      "has_ref:" ^ Patchbay_first_class.payload_ref_kind_to_string kind

let contains_gate_delimiter s =
  String.contains s ',' || String.contains s '(' || String.contains s ')'

(* A condition with no brackets: everything up to the next ',' or ')',
   trimmed. *)
let parse_gate_leaf text =
  if String.equal text "true" then
    Ok (Patchbay_signal.Gate_const true)
  else if String.equal text "false" then
    Ok (Patchbay_signal.Gate_const false)
  else if String.equal text "approval_clear" then
    Ok Patchbay_signal.Gate_approval_clear
  else
    match strip_prefix ~prefix:"group_has_idle:" text with
    | Some gid_raw -> (
        match Patchbay_first_class.validate_slug gid_raw with
        | Ok gid -> Ok (Patchbay_signal.Gate_group_has_idle gid)
        | Error msg -> Error ("invalid group_has_idle gate: " ^ msg))
    | None -> (
        match strip_prefix ~prefix:"goal_phase:" text with
        | None -> Error (Printf.sprintf "unknown gate condition '%s'" text)
        | Some rest -> (
            match String.split_first ~sep:"=" rest with
            | None ->
                Error
                  (Printf.sprintf
                     "goal_phase gate '%s' must use 'goal_phase:<goal_id>=<phase>'"
                     text)
            | Some (goal_id, phase) -> (
                match check_goal_id ~what:"goal_phase gate" goal_id with
                | Error _ as err -> err
                | Ok () when contains_gate_delimiter goal_id ->
                    Error
                      (Printf.sprintf
                         "invalid goal_phase gate '%s'; goal id must not hold ',', '(', ')'"
                         text)
                | Ok () -> (
                    match Patchbay_signal.goal_phase_of_string phase with
                    | Some phase ->
                        Ok (Patchbay_signal.Gate_goal_phase_is { goal_id; phase })
                    | None ->
                        Error
                          (Printf.sprintf "unknown goal phase '%s' in gate '%s'"
                             phase text)))))

(* An open bracket the gate parser is inside. [not(] waits for one
   condition; [all(] holds the conditions read so far, newest first. *)
type gate_frame =
  | Inside_not
  | Inside_all of Patchbay_signal.gate_condition list

(* The characters [String.trim] removes. *)
let is_gate_space = function
  | ' ' | '\012' | '\n' | '\r' | '\t' -> true
  | _ -> false

(* Reads [raw] once from left to right. Open brackets go on a stack instead of
   the call stack, and only a leaf's own text is copied, so the work and the
   stack depth stay in step with the input whatever its nesting. *)
let parse_gate raw =
  let len = String.length raw in
  let rec skip_space i =
    if i < len && is_gate_space raw.[i] then skip_space (i + 1) else i
  in
  let opens_with i keyword =
    let n = String.length keyword in
    let rec same k = k = n || (raw.[i + k] = keyword.[k] && same (k + 1)) in
    i + n <= len && same 0
  in
  let rec leaf_end i =
    if i < len && raw.[i] <> ',' && raw.[i] <> ')' then leaf_end (i + 1) else i
  in
  let unexpected i =
    if i >= len then
      Error (Printf.sprintf "gate '%s' ends before a closing ')'" raw)
    else
      Error (Printf.sprintf "unexpected '%c' at %d in gate '%s'" raw.[i] i raw)
  in
  let rec condition i frames =
    let i = skip_space i in
    if opens_with i "not(" then condition (i + 4) (Inside_not :: frames)
    else if opens_with i "all(" then
      let first = skip_space (i + 4) in
      if first < len && raw.[first] = ')' then
        Error "all() gate must contain at least one condition"
      else condition first (Inside_all [] :: frames)
    else
      let stop = leaf_end i in
      match parse_gate_leaf (String.trim (String.sub raw i (stop - i))) with
      | Error _ as err -> err
      | Ok leaf -> close leaf stop frames
  and close cond i frames =
    let i = skip_space i in
    match frames with
    | [] -> if i = len then Ok cond else unexpected i
    | Inside_not :: outer ->
        if i < len && raw.[i] = ')' then
          close (Patchbay_signal.Gate_not cond) (i + 1) outer
        else unexpected i
    | Inside_all read :: outer ->
        if i < len && raw.[i] = ',' then
          condition (i + 1) (Inside_all (cond :: read) :: outer)
        else if i < len && raw.[i] = ')' then
          close (Patchbay_signal.Gate_all (List.rev (cond :: read))) (i + 1) outer
        else unexpected i
  in
  condition 0 []

let gate_to_string gate =
  let buf = Buffer.create 64 in
  let rec add = function
    | Patchbay_signal.Gate_const true -> Buffer.add_string buf "true"
    | Patchbay_signal.Gate_const false -> Buffer.add_string buf "false"
    | Patchbay_signal.Gate_approval_clear ->
        Buffer.add_string buf "approval_clear"
    | Patchbay_signal.Gate_group_has_idle gid ->
        Buffer.add_string buf "group_has_idle:";
        Buffer.add_string buf (Patchbay_first_class.slug_to_string gid)
    | Patchbay_signal.Gate_goal_phase_is { goal_id; phase } ->
        Buffer.add_string buf "goal_phase:";
        Buffer.add_string buf goal_id;
        Buffer.add_char buf '=';
        Buffer.add_string buf (Patchbay_signal.goal_phase_to_string phase)
    | Patchbay_signal.Gate_not inner ->
        Buffer.add_string buf "not(";
        add inner;
        Buffer.add_char buf ')'
    | Patchbay_signal.Gate_all [] -> Buffer.add_string buf "true"
    | Patchbay_signal.Gate_all (first :: rest) ->
        Buffer.add_string buf "all(";
        add first;
        List.iter
          (fun item ->
            Buffer.add_char buf ',';
            add item)
          rest;
        Buffer.add_char buf ')'
  in
  add gate;
  Buffer.contents buf

type parse_error =
  | Invalid_toml of string
  | Invalid_schema of string
  | Unknown_jack of string
  | Invalid_graph of Patchbay_signal.validation_error list

let parse_error_to_string = function
  | Invalid_toml msg -> "invalid_toml: " ^ msg
  | Invalid_schema msg | Unknown_jack msg -> "invalid_schema: " ^ msg
  | Invalid_graph errs ->
      "invalid_graph: "
      ^ (errs |> List.map Patchbay_signal.validation_error_to_string
       |> String.concat "; ")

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
              (Otoml_strings.value_kind other)))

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
              (Otoml_strings.value_kind other)))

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
              (Otoml_strings.value_kind other)))

let expect_table_array ?(allow_empty_array = false) ~ctx = function
  | Otoml.TomlArray [] when allow_empty_array -> Ok []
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
                        (Otoml_strings.value_kind other))))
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
              (Otoml_strings.value_kind other)))

let map_schema_err ~ctx = function
  | Ok v -> Ok v
  | Error msg -> Error (Invalid_schema (Printf.sprintf "%s: %s" ctx msg))

let map_jack_err ~ctx =
  Result.map_error (fun msg -> Unknown_jack (Printf.sprintf "%s: %s" ctx msg))

let map_layout_err res =
  Result.map_error
    (fun err -> Invalid_schema (Patchbay_bay_layout.layout_error_to_string err))
    res

let parse_header entries =
  let rec walk name desc enabled op_auth owner archetype cover mounted = function
    | [] -> (
        let authority =
          match Option.value op_auth ~default:false, owner with
          | true, None -> Ok Operator_authority
          | false, None -> Ok Shared
          | false, Some person -> Ok (Owned person)
          | true, Some _ ->
              Error
                (Invalid_schema
                   "[patch].owner cannot be set on a patch with \
                    operator_authority = true")
        in
        match name, authority with
        | _, (Error _ as err) -> err
        | None, Ok _ -> Error (Invalid_schema "missing required key [patch].name")
        | Some raw_name, Ok authority ->
            let trimmed = String.trim raw_name in
            if String.equal trimmed "" then
              Error (Invalid_schema "[patch].name must not be blank")
            else
              Ok
                ( trimmed,
                  Option.value desc ~default:"",
                  Option.value enabled ~default:true,
                  authority,
                  archetype,
                  cover,
                  Option.value mounted ~default:[] ))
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
                  walk (Some v) desc enabled op_auth owner archetype cover mounted rest)
        | "description" ->
            if Option.is_some desc then
              Error (Invalid_schema "duplicate key [patch].description")
            else
              Result.bind (expect_string ~ctx:"[patch].description" value)
                (fun v ->
                  walk name (Some v) enabled op_auth owner archetype cover mounted rest)
        | "enabled" ->
            if Option.is_some enabled then
              Error (Invalid_schema "duplicate key [patch].enabled")
            else
              Result.bind (expect_bool ~ctx:"[patch].enabled" value) (fun v ->
                  walk name desc (Some v) op_auth owner archetype cover mounted rest)
        | "operator_authority" ->
            if Option.is_some op_auth then
              Error (Invalid_schema "duplicate key [patch].operator_authority")
            else
              Result.bind (expect_bool ~ctx:"[patch].operator_authority" value)
                (fun v ->
                  walk name desc enabled (Some v) owner archetype cover mounted rest)
        | "owner" ->
            if Option.is_some owner then
              Error (Invalid_schema "duplicate key [patch].owner")
            else
              Result.bind (expect_string ~ctx:"[patch].owner" value) (fun raw ->
                  if String.equal raw "" then
                    Error (Invalid_schema "[patch].owner must not be empty")
                  else
                    walk name desc enabled op_auth (Some (Owner.of_string raw))
                      archetype cover mounted rest)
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
                      walk name desc enabled op_auth owner (Some arch) cover mounted rest))
        | "cover" ->
            if Option.is_some cover then
              Error (Invalid_schema "duplicate key [patch].cover")
            else
              Result.bind (expect_string ~ctx:"[patch].cover" value) (fun raw ->
                  Result.bind
                    (map_schema_err ~ctx:"[patch].cover" (validate_cover raw))
                    (fun cov ->
                      walk name desc enabled op_auth owner archetype (Some cov) mounted rest))
        | "mounted" ->
            if Option.is_some mounted then
              Error (Invalid_schema "duplicate key [patch].mounted")
            else
              Result.bind
                (map_layout_err (Patchbay_bay_layout.mounted_of_toml value))
                (fun addrs ->
                  walk name desc enabled op_auth owner archetype cover (Some addrs)
                    rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "unknown key '%s' in [patch]" unknown)))
  in
  walk None None None None None None None None entries

let parse_switch_branch ~ctx raw =
  match String.split_first ~sep:"=" raw with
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
          (map_schema_err ~ctx (parse_simple_filter filter_raw))

(* A switch branch is reached only through its jack, so a name the jack
   grammar refuses is refused where it is declared. *)
let check_addressable_ports ~ctx id (spec : Patchbay_signal.utility_spec) =
  let utilities = [ (id, Patchbay_signal.utility_kind_of_spec spec) ] in
  let utility = Patchbay_first_class.Mod_utility id in
  let errors_of = function
    | Ok () -> []
    | Error errors -> errors
  in
  let errors =
    match spec with
    | `Gate _ | `Panel_seat _ -> []
    | `Switch branches ->
        List.concat_map
          (fun (branch, _) ->
            errors_of
              (Patchbay_first_class.validate_out_jack ~utilities
                 {
                   Patchbay_first_class.owner = utility;
                   port = Patchbay_first_class.Out_switch_branch branch;
                 }))
          branches
  in
  match errors with
  | [] -> Ok (id, spec)
  | first :: _ ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s: %s" ctx
              (Patchbay_first_class.jack_error_to_string first)))

let parse_utility idx entries =
  let ctx = Printf.sprintf "[[utilities]][%d]" idx in
  let rec walk uid kind gate branches = function
    | [] -> (
        match (uid, kind) with
        | None, _ ->
            Error
              (Invalid_schema (Printf.sprintf "%s: missing required 'id'" ctx))
        | _, None ->
            Error
              (Invalid_schema (Printf.sprintf "%s: missing required 'kind'" ctx))
        | Some id, Some "gate" -> (
            if Option.is_some branches then
              Error
                (Invalid_schema
                   (Printf.sprintf
                      "%s: gate utility only allows 'gate', not 'branches'"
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
            if Option.is_some gate then
              Error
                (Invalid_schema
                   (Printf.sprintf
                      "%s: switch utility only allows 'branches', not 'gate'"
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
                    "%s: unknown utility kind '%s' (expected gate|switch)"
                    ctx other)))
    | (key, value) :: rest -> (
        match key with
        | "id" ->
            if Option.is_some uid then
              Error (Invalid_schema (ctx ^ ": duplicate key 'id'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) kind gate branches rest)
        | "kind" ->
            if Option.is_some kind then
              Error (Invalid_schema (ctx ^ ": duplicate key 'kind'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".kind") value) (fun v ->
                  walk uid (Some v) gate branches rest)
        | "gate" ->
            if Option.is_some gate then
              Error (Invalid_schema (ctx ^ ": duplicate key 'gate'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".gate") value) (fun v ->
                  walk uid kind (Some v) branches rest)
        | "branches" ->
            if Option.is_some branches then
              Error (Invalid_schema (ctx ^ ": duplicate key 'branches'"))
            else
              Result.bind (expect_string_array ~ctx:(ctx ^ ".branches") value)
                (fun v -> walk uid kind gate (Some v) rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "%s: unknown key '%s'" ctx unknown)))
  in
  let parsed =
    match List.assoc_opt "kind" entries with
    | None -> walk None None None None entries
    | Some raw -> Result.bind (expect_string ~ctx:(ctx ^ ".kind") raw) (fun kind ->
            match Patchbay_panel.parse ~kind entries with
            | None -> walk None None None None entries
            | Some parsed ->
                parsed |> map_schema_err ~ctx
                |> Result.map (fun (id, seat) -> id, `Panel_seat seat))
  in
  Result.bind parsed (fun (raw_id, spec) ->
      match Patchbay_first_class.validate_slug raw_id with
      | Ok id -> check_addressable_ports ~ctx id spec
      | Error msg ->
          Error (Invalid_schema (Printf.sprintf "%s.id: %s" ctx msg)))

(* The line of a cable that says who reads what it carries. No port takes
   both. *)
type cable_reader = Review_line of string | Judge_line of string

let parse_cable idx entries =
  let ctx = Printf.sprintf "[[cables]][%d]" idx in
  let rec walk cid from_s to_s members wake_s when_s excl gate_s reader = function
    | [] -> (
        match (cid, from_s, to_s) with
        | None, _, _ -> Error (Invalid_schema (ctx ^ ": missing required 'id'"))
        | _, None, _ ->
            Error (Invalid_schema (ctx ^ ": missing required 'from'"))
        | _, _, None -> Error (Invalid_schema (ctx ^ ": missing required 'to'"))
        | Some id, Some f_raw, Some t_raw ->
            (* An answer cable says who reviews it, [""] for no one. A page
               that does not know the key leaves it out, and the cable without
               its reviewer is a legal straight one: read as "no one", that
               save would send reviewed answers unreviewed. A tool cable says who
               judges the calls. It has no straight form: [""] is read, and the
               law refuses it. *)
            let read_by (from_jack : Patchbay_first_class.out_jack) =
              let named key raw with_reader =
                let ctx = ctx ^ "." ^ key in
                Result.bind
                  (map_schema_err ~ctx (Patchbay_first_class.validate_slug raw))
                  (fun id -> map_schema_err ~ctx (with_reader from_jack id))
              in
              match
                (Patchbay_first_class.path_source_of_port from_jack.port, reader)
              with
              | ( Some
                    (Patchbay_first_class.Connector_answer_source
                      (_ : Patchbay_first_class.slug option)),
                  None ) ->
                  Error
                    (Invalid_schema
                       (ctx
                      ^ ": a cable from out.connector_answer must say who reviews \
                         the answer: 'review' is a walk id of this patch, or \
                         \"\" for no one"))
              | ( Some
                    (Patchbay_first_class.Tool_input_source
                      (_ : Patchbay_first_class.slug option)),
                  None ) ->
                  Error
                    (Invalid_schema
                       (ctx
                      ^ ": a cable from out.tool_input must say who judges the \
                         calls: 'judge' is a judge id of this patch"))
              | ( Some
                    (Patchbay_first_class.Connector_answer_source
                      (_ : Patchbay_first_class.slug option)),
                  Some (Review_line "") )
              | ( Some
                    (Patchbay_first_class.Tool_input_source
                      (_ : Patchbay_first_class.slug option)),
                  Some (Judge_line "") )
              | (Some Patchbay_first_class.Connector_message_source | None), None ->
                  Ok from_jack
              | ( ( Some
                      ( Patchbay_first_class.Connector_answer_source
                          (_ : Patchbay_first_class.slug option)
                      | Patchbay_first_class.Tool_input_source
                          (_ : Patchbay_first_class.slug option)
                      | Patchbay_first_class.Connector_message_source )
                  | None ),
                  Some (Review_line raw) ) ->
                  named "review" raw Patchbay_first_class.with_connector_review
              | ( ( Some
                      ( Patchbay_first_class.Connector_answer_source
                          (_ : Patchbay_first_class.slug option)
                      | Patchbay_first_class.Tool_input_source
                          (_ : Patchbay_first_class.slug option)
                      | Patchbay_first_class.Connector_message_source )
                  | None ),
                  Some (Judge_line raw) ) ->
                  named "judge" raw Patchbay_first_class.with_tool_judge
            in
            Result.bind
              (Result.bind
                 (map_jack_err ~ctx:(ctx ^ ".from")
                    (Patchbay_first_class.parse_out_jack f_raw))
                 read_by)
              (fun from_jack ->
                Result.bind
                  (map_jack_err ~ctx:(ctx ^ ".to") (Patchbay_first_class.parse_in_jack t_raw))
                  (fun to_jack ->
                    let wake_res =
                      match wake_s with
                      | None -> Ok Patchbay_first_class.Wake_now
                      | Some w_raw -> (
                          match Patchbay_first_class.wake_mode_of_string w_raw with
                          | Some w -> Ok w
                          | None ->
                              Error
                                (Invalid_schema
                                   (Printf.sprintf
                                      "%s.wake: unknown wake mode '%s' (expected %s)"
                                      ctx w_raw (String.concat "|" Patchbay_first_class.wake_mode_names))))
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
                                  to_members =
                                    Option.fold members
                                      ~none:Patchbay_signal.Every_member
                                      ~some:(fun names ->
                                        Patchbay_signal.These_members names);
                                  wake;
                                  filter;
                                  exclude_actor =
                                    Option.value excl ~default:false;
                                  gate;
                                })
                              gate_res)))))
    | (key, value) :: rest -> (
        let reader_line named =
          if Option.is_some reader then
            Error
              (Invalid_schema
                 (Printf.sprintf
                    "%s: '%s' is a second line that says who reads what the cable \
                     carries"
                    ctx key))
          else
            Result.bind (expect_string ~ctx:(ctx ^ "." ^ key) value) (fun v ->
                walk cid from_s to_s members wake_s when_s excl gate_s (Some (named v)) rest)
        in
        match key with
        | "id" ->
            if Option.is_some cid then
              Error (Invalid_schema (ctx ^ ": duplicate key 'id'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".id") value) (fun v ->
                  walk (Some v) from_s to_s members wake_s when_s excl gate_s reader rest)
        | "from" ->
            if Option.is_some from_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'from'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".from") value) (fun v ->
                  walk cid (Some v) to_s members wake_s when_s excl gate_s reader rest)
        | "to" ->
            if Option.is_some to_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'to'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".to") value) (fun v ->
                  walk cid from_s (Some v) members wake_s when_s excl gate_s reader rest)
        | "members" ->
            if Option.is_some members then
              Error (Invalid_schema (ctx ^ ": duplicate key 'members'"))
            else
              Result.bind (expect_string_array ~ctx:(ctx ^ ".members") value)
                (fun names ->
                  walk cid from_s to_s (Some names) wake_s when_s excl gate_s reader
                    rest)
        | "wake" ->
            if Option.is_some wake_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'wake'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".wake") value) (fun v ->
                  walk cid from_s to_s members (Some v) when_s excl gate_s reader rest)
        | "when" ->
            if Option.is_some when_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'when'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".when") value) (fun v ->
                  walk cid from_s to_s members wake_s (Some v) excl gate_s reader rest)
        | "exclude_actor" ->
            if Option.is_some excl then
              Error (Invalid_schema (ctx ^ ": duplicate key 'exclude_actor'"))
            else
              Result.bind (expect_bool ~ctx:(ctx ^ ".exclude_actor") value)
                (fun v ->
                  walk cid from_s to_s members wake_s when_s (Some v) gate_s reader rest)
        | "gate" ->
            if Option.is_some gate_s then
              Error (Invalid_schema (ctx ^ ": duplicate key 'gate'"))
            else
              Result.bind (expect_string ~ctx:(ctx ^ ".gate") value) (fun v ->
                  walk cid from_s to_s members wake_s when_s excl (Some v) reader rest)
        | "review" -> reader_line (fun v -> Review_line v)
        | "judge" -> reader_line (fun v -> Judge_line v)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "%s: unknown key '%s'" ctx unknown)))
  in
  walk None None None None None None None None None entries

let parse_walk idx entries =
  Result.map_error
    (fun err ->
      Invalid_schema
        (Printf.sprintf "[[walks]][%d]: %s" idx
           (Patchbay_walks.parse_error_to_string err)))
    (Patchbay_walks.parse_walk entries)

let map_indexed_result fn items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match fn idx item with
        | Ok v -> loop (idx + 1) (v :: acc) rest
        | Error _ as err -> err)
  in
  loop 0 [] items

(* Operator authority covers walks, judges, outside-text rules and cables
   that run actions, wake a Keeper on an owner mention or submit a tool
   call to a judge. *)
let declares_operator_parts ~walks ~judges ~outside_text ~cables =
  not (List.is_empty walks) || not (List.is_empty judges)
  || not (List.is_empty outside_text)
  || List.exists
       (fun (cable : Patchbay_signal.cable) ->
         Option.is_some (Patchbay_signal.slack_mentions cable.filter)
         || Patchbay_first_class.requires_operator_authority_in_port cable.to_jack.port
         || Patchbay_first_class.requires_operator_authority_out_port
              cable.from_jack.port)
       cables

let needs_operator_authority (doc : patch_doc) =
  declares_operator_parts ~walks:doc.walks ~judges:doc.judges
    ~outside_text:doc.outside_text ~cables:doc.cables

let operator_parts =
  "[[outside_text]], [[walks]], [[judges]] or in.act:<action_id>, in.deliberate, \
   in.run, in.tool_run, out.tool_input, out.owner_mention or slack_mention cables"

(* A card placed by [patch].mounted or [[bays]] for a utility or a walk the
   patch does not declare has no kind to draw and no jacks to wire. *)
let utility_slug_of_addr = function
  | Patchbay_first_class.Mod_utility slug -> Some slug
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_panel _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_walk _ ->
      None

let walk_slug_of_addr = function
  | Patchbay_first_class.Mod_walk slug -> Some slug
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_panel _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _ ->
      None

(* The first slug [slug_of_addr] reads from a placed card that [declared]
   does not name, with the place that holds the card. *)
let first_undeclared_placement ~slug_of_addr ~declared ~mounted
    ~(bays : Patchbay_bay_layout.bay_pin list) =
  let undeclared_in addrs =
    List.find_opt
      (fun slug -> not (declared slug))
      (List.filter_map slug_of_addr addrs)
  in
  match undeclared_in mounted with
  | Some slug -> Some ("[patch].mounted", slug)
  | None ->
      List.find_map
        (fun (bay : Patchbay_bay_layout.bay_pin) ->
          Option.map
            (fun slug ->
              ( Printf.sprintf "[[bays]] '%s'"
                  (Patchbay_first_class.slug_to_string bay.id),
                slug ))
            (undeclared_in bay.modules))
        bays

let check_placed_utilities ~utilities ~mounted ~bays =
  let declared slug =
    List.exists
      (fun (id, _) -> Patchbay_first_class.equal_slug id slug)
      utilities
  in
  match
    first_undeclared_placement ~slug_of_addr:utility_slug_of_addr ~declared
      ~mounted ~bays
  with
  | None -> Ok ()
  | Some (where, slug) ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s places utility:%s, which [[utilities]] does not declare"
              where
              (Patchbay_first_class.slug_to_string slug)))

let check_placed_walks ~walks ~mounted ~bays =
  let declared slug = List.exists (Patchbay_first_class.equal_slug slug) (walk_ids walks) in
  match
    first_undeclared_placement ~slug_of_addr:walk_slug_of_addr ~declared
      ~mounted ~bays
  with
  | None -> Ok ()
  | Some (where, slug) ->
      Error
        (Invalid_schema
           (Printf.sprintf "%s places walk:%s, which [[walks]] does not declare"
              where
              (Patchbay_first_class.slug_to_string slug)))

type outside_text_keeper =
  | Not_registered
  | Posture_unavailable
  | Registered of Outside_text_laws.posture

(* Check the same facts on a save and on a later inspection. A runtime
   assignment can change after the operator has enabled a rule. *)
let outside_text_problems ~keeper rows =
  let open Outside_text_laws in
  let checked = Hashtbl.create 8 in
  let lookup name =
    match Hashtbl.find_opt checked name with
    | Some value -> value
    | None ->
        let value = keeper name in
        Hashtbl.add checked name value;
        value
  in
  let problem row =
    let name = row.rule_keeper in
    let check registered posture =
      match save_check registered posture row with
      | Saved -> None
      | Refused Unregistered_keeper ->
          Some (Printf.sprintf "등록된 Keeper 목록에 %s가 없습니다." name)
      | Refused Native_full_keeper ->
          Some (Printf.sprintf
            "%s의 내장 도구는 승인 없이 외부에서 작업할 수 있습니다. 실행 도구 설정에서 내장 도구를 읽기 전용으로 바꾸거나 꺼 주세요."
            name)
      | Refused (No_writers | No_asks | Asks_inward) ->
          Some "글의 출처와 승인할 작업을 선택해 주세요."
    in
    match lookup name with
    | Not_registered -> check false Native_none
    | Posture_unavailable ->
        Some (Printf.sprintf "Keeper %s의 실행 도구 설정을 확인할 수 없습니다." name)
    | Registered posture -> check true posture
  in
  List.filter_map problem rows |> List.sort_uniq String.compare

let parse_outside_text idx entries =
  let open Result.Syntax in
  let ctx = Printf.sprintf "[[outside_text]][%d]" idx in
  let invalid detail = Error (Invalid_schema (ctx ^ ": " ^ detail)) in
  let required key =
    match List.filter (fun (k, _) -> String.equal key k) entries with
    | [ (_, v) ] -> Ok v
    | [] -> invalid ("missing " ^ key)
    | _ :: _ -> invalid ("duplicate " ^ key)
  in
  let names key decode =
    let* value = required key in
    let* items = expect_string_array ~ctx:(ctx ^ "." ^ key) value in
    map_indexed_result
      (fun i name ->
        match decode name with
        | Some v -> Ok v
        | None -> invalid (Printf.sprintf "%s[%d] unknown name %S" key i name))
      items
  in
  match List.find_opt (fun (k, _) -> not (List.mem k ["keeper"; "writers"; "ask"])) entries with
  | Some (k, _) -> invalid ("unexpected field " ^ k)
  | None ->
      let* key = required "keeper" in
      let* name = expect_string ~ctx:(ctx ^ ".keeper") key in
      let* rule_keeper =
        map_schema_err ~ctx:(ctx ^ ".keeper") (Patchbay_first_class.validate_keeper_name name)
      in
      let* rule_writers = names "writers" Outside_text_vocabulary.standing_named in
      let* rule_ask = names "ask" Outside_text_vocabulary.effect_named in
      let rule = Outside_text_laws.{ rule_keeper; rule_writers; rule_ask } in
      if Outside_text_laws.row_shape_ok rule then Ok rule
      else invalid "choose writers, and effects other than within"

(* Split out the policy independently of the graph. A bad cable cannot
   erase a request for human approval in the same file. *)
let take_outside_text pairs =
  let open Result.Syntax in
  match List.partition (fun (k, _) -> String.equal k "outside_text") pairs with
  | [], rest -> Ok (None, rest)
  | [ (_, value) ], rest ->
      let* tables = expect_table_array ~allow_empty_array:true ~ctx:"[[outside_text]]" value in
      let* rules = map_indexed_result parse_outside_text tables in
      Ok (Some rules, rest)
  | _ :: _, _ -> Error (Invalid_schema "duplicate [[outside_text]] section")

(* A judge has no address, so no card or jack of the graph names one. *)
let take_judges pairs =
  let ( let* ) = Result.bind in
  let ctx = "[[judges]]" in
  match List.partition (fun (k, _) -> String.equal k "judges") pairs with
  | [], rest -> Ok (None, rest)
  | [ (_, value) ], rest ->
      let* tables = expect_table_array ~allow_empty_array:true ~ctx value in
      let* judges =
        Result.map_error
          (fun (index, error) ->
            Invalid_schema
              (Printf.sprintf "%s[%d]: %s" ctx index
                 (Patchbay_judges.parse_error_to_string error)))
          (Patchbay_judges.parse tables)
      in
      Ok (Some judges, rest)
  | _ :: _ :: _, _ -> Error (Invalid_schema "duplicate [[judges]] section")

type sections = { has_rules : bool; has_judges : bool }

let parse_submission ~id content =
  match validate_patch_id id with
  | Error msg -> Error (Invalid_schema msg)
  | Ok valid_id -> (
      match Otoml_strings.parse content with
      | Error msg -> Error (Invalid_toml msg)
      | Ok (Otoml.TomlTable pairs) ->
          let open Result.Syntax in
          let* rules, pairs = take_outside_text pairs in
          let* declared, pairs = take_judges pairs in
          let named =
            { has_rules = Option.is_some rules; has_judges = Option.is_some declared }
          in
          let outside_text = Option.value ~default:[] rules in
          let judges = Option.value ~default:[] declared in
          let rec walk header utilities walks cables bays = function
            | [] -> (
                match header with
                | None ->
                    Error (Invalid_schema "missing required [patch] table")
                | Some
                    ( name,
                      description,
                      enabled,
                      authority,
                      archetype,
                      cover,
                      mounted ) -> (
                    let operator_authority = authority_is_operator authority in
                    let utilities = Option.value utilities ~default:[] in
                    let walks = Option.value walks ~default:[] in
                    let cables = Option.value cables ~default:[] in
                    let bays = Option.value bays ~default:[] in
                    if Patchbay_panel_wiring.presets ~utilities <> [] && not operator_authority then
                      Error (Invalid_schema "Panel seats require [patch].operator_authority = true")
                    else if
                      declares_operator_parts ~walks ~judges ~outside_text ~cables
                      && not operator_authority
                    then
                      Error
                        (Invalid_schema
                           (Printf.sprintf
                              "patches declaring %s must set [patch].operator_authority = true"
                              operator_parts))
                    else
                      let* () = check_placed_utilities ~utilities ~mounted ~bays in
                      let* () = check_placed_walks ~walks ~mounted ~bays in
                      let placed = mounted @ List.concat_map
                        (fun (bay : Patchbay_bay_layout.bay_pin) -> bay.modules) bays in
                      let* () = Patchbay_panel_wiring.check ~utilities ~cables ~placed
                        |> Result.map_error (fun msg -> Invalid_schema msg) in
                      let* () =
                        Patchbay_producer.validate_graph ~patch_id:valid_id
                          ~utilities ~walks:(walk_ids walks) ~cables
                        |> Result.map_error (fun errs -> Invalid_graph errs)
                      in
                      Ok { id = valid_id; name; description; enabled; authority; archetype;
                           cover; mounted; bays; utilities; walks; judges; outside_text; cables }))
            | (key, value) :: rest -> (
                match key with
                | "patch" -> (
                    if Option.is_some header then
                      Error (Invalid_schema "duplicate [patch] table")
                    else
                      match value with
                      | Otoml.TomlTable entries ->
                          Result.bind (parse_header entries) (fun h ->
                              walk (Some h) utilities walks cables bays rest)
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
                                  (Otoml_strings.value_kind other))))
                | "utilities" ->
                    if Option.is_some utilities then
                      Error (Invalid_schema "duplicate [[utilities]] section")
                    else
                      Result.bind
                        (expect_table_array ~ctx:"[[utilities]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_utility tbls)
                            (fun us ->
                              walk header (Some us) walks cables bays rest))
                | "walks" ->
                    if Option.is_some walks then
                      Error (Invalid_schema "duplicate [[walks]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[walks]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_walk tbls)
                            (fun ws ->
                              walk header utilities (Some ws) cables bays rest))
                | "cables" ->
                    if Option.is_some cables then
                      Error (Invalid_schema "duplicate [[cables]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[cables]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_cable tbls)
                            (fun cs ->
                              walk header utilities walks (Some cs) bays rest))
                | "bays" ->
                    if Option.is_some bays then
                      Error (Invalid_schema "duplicate [[bays]] section")
                    else
                      Result.bind
                        (map_layout_err (Patchbay_bay_layout.bays_of_toml value))
                        (fun pins ->
                          walk header utilities walks cables (Some pins) rest)
                | unknown ->
                    Error
                      (Invalid_schema
                         (Printf.sprintf
                            "unexpected top-level key '%s' in patch TOML"
                            unknown)))
          in
          let* doc = walk None None None None None pairs in
          Ok (doc, named)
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
                  (Otoml_strings.value_kind other))))

let parse_toml ~id content = Result.map fst (parse_submission ~id content)

let render_string_array items =
  "[" ^ (items |> List.map Otoml_strings.quote |> String.concat ", ") ^ "]"

let to_toml_string (doc : patch_doc) =
  let buf = Buffer.create 512 in
  Buffer.add_string buf
    (Printf.sprintf
       "[patch]\nname = %s\ndescription = %s\nenabled = %b\noperator_authority = %b\n"
       (Otoml_strings.quote doc.name)
       (Otoml_strings.quote doc.description)
       doc.enabled (has_operator_authority doc));
  (match doc.authority with
  | Owned person ->
      Buffer.add_string buf
        (Printf.sprintf "owner = %s\n" (Otoml_strings.quote (Owner.to_string person)))
  | Operator_authority | Shared -> ());
  (match doc.archetype with
  | None -> ()
  | Some arch ->
      Buffer.add_string buf
        (Printf.sprintf "archetype = %s\n"
           (Otoml_strings.quote (lane_archetype_to_string arch))));
  (match doc.cover with
  | None -> ()
  | Some cov ->
      Buffer.add_string buf
        (Printf.sprintf "cover = %s\n" (Otoml_strings.quote cov)));
  (match doc.mounted with
  | [] -> ()
  | _ :: _ as mounted ->
      Buffer.add_string buf
        (Printf.sprintf "mounted = %s\n"
           (render_string_array
              (List.map Patchbay_first_class.module_addr_to_string mounted))));
  (match doc.bays with
  | [] -> ()
  | _ :: _ as bays ->
      Buffer.add_char buf '\n';
      Buffer.add_string buf (Patchbay_bay_layout.render_bays_toml bays));
  List.iter
    (fun (uid, spec) ->
      Buffer.add_string buf
        (Printf.sprintf "\n[[utilities]]\nid = %s\n"
           (Otoml_strings.quote (Patchbay_first_class.slug_to_string uid)));
      match spec with
      | `Panel_seat seat -> Patchbay_panel.write buf seat
      | `Gate cond ->
          Buffer.add_string buf
            (Printf.sprintf "kind = \"gate\"\ngate = %s\n"
               (Otoml_strings.quote (gate_to_string cond)))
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
    (fun walk ->
      Buffer.add_string buf (Patchbay_walks.to_toml ~quote:Otoml_strings.quote walk))
    doc.walks;
  List.iter
    (fun judge ->
      Buffer.add_string buf (Patchbay_judges.to_toml ~quote:Otoml_strings.quote judge))
    doc.judges;
  List.iter
    (fun (rule : string Outside_text_laws.rule) ->
      Buffer.add_string buf
        (Printf.sprintf "\n[[outside_text]]\nkeeper = %s\nwriters = %s\nask = %s\n"
           (Otoml_strings.quote rule.rule_keeper)
           (render_string_array (List.map Outside_text_vocabulary.standing rule.rule_writers))
           (render_string_array (List.map Outside_text_vocabulary.effect_name rule.rule_ask))))
    doc.outside_text;
  List.iter
    (fun (cable : Patchbay_signal.cable) ->
      Buffer.add_string buf
        (Printf.sprintf
           "\n[[cables]]\nid = %s\nfrom = %s\nto = %s\nwake = %s\nwhen = %s\nexclude_actor = %b\n"
           (Otoml_strings.quote cable.id)
           (Otoml_strings.quote (Patchbay_first_class.out_jack_to_string cable.from_jack))
           (Otoml_strings.quote (Patchbay_first_class.in_jack_to_string cable.to_jack))
           (Otoml_strings.quote (Patchbay_first_class.wake_mode_to_string cable.wake))
           (Otoml_strings.quote (filter_to_string cable.filter))
           cable.exclude_actor);
      (match cable.to_members with
      | Patchbay_signal.Every_member -> ()
      | Patchbay_signal.These_members names ->
          Buffer.add_string buf
            (Printf.sprintf "members = %s\n" (render_string_array names)));
      let read_by key reader =
        Buffer.add_string buf
          (Printf.sprintf "%s = %s\n" key
             (Otoml_strings.quote
                (Option.fold ~none:"" ~some:Patchbay_first_class.slug_to_string
                   reader)))
      in
      (match Patchbay_first_class.path_source_of_port cable.from_jack.port with
      | Some (Patchbay_first_class.Connector_answer_source review) ->
          read_by "review" review
      | Some (Patchbay_first_class.Tool_input_source judge) -> read_by "judge" judge
      | Some Patchbay_first_class.Connector_message_source | None -> ());
      match cable.gate with
      | None -> ()
      | Some cond ->
          Buffer.add_string buf
            (Printf.sprintf "gate = %s\n"
               (Otoml_strings.quote (gate_to_string cond))))
    doc.cables;
  Buffer.contents buf

let revision_of_canonical_toml toml = Agent_core_sha256.digest_string toml
let revision doc = revision_of_canonical_toml (to_toml_string doc)

(* Save the grant identity with its cable in the same atomic replacement.
   The current document comes from the locked store. A draft, a copied
   patch or a recreated cable cannot choose the identity of an old grant. *)
let stored_toml ~existing (doc : patch_doc) =
  let previous =
    match existing with
    | Some (before : patch_doc) when before.enabled = doc.enabled
        && before.authority = doc.authority && String.equal before.id doc.id -> before.cables
    | Some _ | None -> []
  in
  Patchbay_slack_generations.encode ~previous ~cables:doc.cables (to_toml_string doc)

type caller =
  | Operator of Owner.t
  | Person of Owner.t
  | Service

let admission ~owner_standing ~receiver (doc : patch_doc) keeper_name =
  let authority : string Patchbay_loop_laws.Recipients.authority =
    match doc.authority with
    | Operator_authority -> Operator
    | Owned owner -> Owned (Owner.to_string owner)
    | Shared -> Shared
  in
  Patchbay_loop_laws.Recipients.admission String.equal owner_standing authority
    (fun () -> receiver keeper_name)

let keeper_of = function
  | Patchbay_first_class.Mod_keeper name -> [ name ]
  | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_panel _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_utility _
  | Patchbay_first_class.Mod_walk _ ->
      []

(* A person's Keeper is not woken by what it observes, so a cable that would
   wake one is refused when it is saved. *)
let owner_mention_of_a_person ~is_operator_keeper (doc : patch_doc) =
  List.concat_map
    (fun (cable : Patchbay_signal.cable) ->
      if Patchbay_first_class.requires_channel_filter cable.from_jack.port
      then keeper_of cable.from_jack.owner
      else [])
    doc.cables
  |> List.find_opt (fun name -> not (is_operator_keeper name))

(* A cable with a connector jack at one end only counts too. The laws refuse it
   once the patch is on; whose Keeper it names is asked on every save. *)
let connector_path_keepers (doc : patch_doc) =
  List.concat_map
    (fun (cable : Patchbay_signal.cable) ->
      (if Patchbay_first_class.is_connector_source cable.from_jack.port then
         keeper_of cable.from_jack.owner
       else [])
      @
      if Patchbay_first_class.is_connector_target cable.to_jack.port then
        keeper_of cable.to_jack.target
      else [])
    doc.cables
  |> List.sort_uniq String.compare

let unvouched_connector_path keeper_name =
  Printf.sprintf
    "keeper:%s takes guests only through a patch with operator_authority = \
     true or, when it is a person's Keeper, a patch of that person"
    keeper_name

let parse_stored ~id content =
  let open Result.Syntax in
  let* doc = parse_toml ~id content in
  match (doc.authority, connector_path_keepers doc) with
  | Shared, keeper_name :: (_ : string list) ->
      Error (Invalid_schema (unvouched_connector_path keeper_name))
  | Shared, [] | (Operator_authority | Owned _), (_ : string list) ->
      let+ cables = map_schema_err ~ctx:"stored patch"
          (Patchbay_slack_generations.restore content doc.cables) in
      { doc with cables }

type auth_error =
  | Operator_authority_required of string
  | Protected_patch_immutable_by_keeper of string
  | Owned_by_another of string
  | Owner_set_by_server of string
  | Connector_path_unvouched of string
  | Keeper_owner_unread of string

let auth_error_to_string = function
  | Operator_authority_required reason ->
      "operator_authority_required: " ^ reason
  | Protected_patch_immutable_by_keeper id ->
      Printf.sprintf
        "protected_patch_immutable_by_keeper: patch '%s' requires Operator authority"
        id
  | Owned_by_another id ->
      Printf.sprintf "owned_by_another: patch '%s' belongs to another person" id
  | Owner_set_by_server id ->
      Printf.sprintf
        "owner_set_by_server: patch '%s' names an owner the server does not \
         write for this caller"
        id
  | Connector_path_unvouched keeper_name ->
      "connector_path_unvouched: " ^ unvouched_connector_path keeper_name
  | Keeper_owner_unread keeper_name ->
      Printf.sprintf
        "keeper_owner_unread: whose Keeper keeper:%s is could not be read, so \
         its connector path was not saved"
        keeper_name

let operator_parts_need_operator =
  Operator_authority_required
    (Printf.sprintf "declaring %s requires Operator (CanAdmin)" operator_parts)

let operator_flag_needs_operator =
  Operator_authority_required
    "setting operator_authority = true requires Operator (CanAdmin)"

let is_protected (doc : patch_doc) =
  has_operator_authority doc
  || Patchbay_panel_wiring.presets ~utilities:doc.utilities <> []
  || needs_operator_authority doc

(* The authority a save writes. The server writes [owner]: a request may name
   only the owner the server would write. A person's new patch is theirs; a
   person or the operator keeps their own patch's owner; nobody but the
   operator edits an operator's patch, and nobody edits another person's. *)
let settle_authority ~caller ~(existing : patch_doc option)
    ~(candidate : patch_doc) =
  let id = candidate.id in
  let keep_owner ~operator_flag person =
    match candidate.authority with
    | Shared -> Ok (Owned person)
    | Owned requested ->
        if Owner.equal requested person then Ok (Owned person)
        else Error (Owner_set_by_server id)
    | Operator_authority -> Error operator_flag
  in
  let unowned ~operator =
    match candidate.authority with
    | Owned _ -> Error (Owner_set_by_server id)
    | Operator_authority ->
        if operator then Ok Operator_authority
        else Error operator_flag_needs_operator
    | Shared -> Ok Shared
  in
  let owned_patch_flag =
    Operator_authority_required
      "an owned patch cannot set operator_authority = true; save an \
       operator patch under another id"
  in
  match existing with
  | Some { authority = Owned holder; _ } -> (
      match caller with
      | Operator me | Person me ->
          if Owner.equal me holder then
            keep_owner ~operator_flag:owned_patch_flag holder
          else Error (Owned_by_another id)
      | Service -> Error (Owned_by_another id))
  | Some ({ authority = Operator_authority | Shared; _ } as prev) -> (
      match caller with
      | Operator _ -> unowned ~operator:true
      | Person _ | Service ->
          if is_protected prev then
            Error (Protected_patch_immutable_by_keeper prev.id)
          else unowned ~operator:false)
  | None -> (
      match caller with
      | Operator _ -> unowned ~operator:true
      | Person me -> keep_owner ~operator_flag:operator_flag_needs_operator me
      | Service -> unowned ~operator:false)

(* A connector path opens the turns of a Keeper to people outside masc, so the
   patch must vouch for the Keeper. The owner a save settles is the caller,
   who is signed in. *)
let check_connector_paths ~receiver (settled : patch_doc) =
  let owner_standing (_ : string) = Patchbay_loop_laws.Recipients.Active in
  let refusal keeper_name =
    match admission ~owner_standing ~receiver settled keeper_name with
    | Patchbay_loop_laws.Recipients.Allow true -> None
    | Allow false | Withhold _ -> Some (Connector_path_unvouched keeper_name)
    | Await -> Some (Keeper_owner_unread keeper_name)
  in
  match List.find_map refusal (connector_path_keepers settled) with
  | None -> Ok settled
  | Some err -> Error err

let authorize_write ~receiver ~caller ~existing ~(candidate : patch_doc) =
  if Patchbay_panel_wiring.presets ~utilities:candidate.utilities <> []
     && not (has_operator_authority candidate)
  then
    Error (Operator_authority_required "Panel seats require operator_authority = true")
  else if
    needs_operator_authority candidate
    && not (has_operator_authority candidate)
  then
    Error
      (Operator_authority_required
         (Printf.sprintf
            "patches declaring %s must set operator_authority = true"
            operator_parts))
  else
    Result.bind (settle_authority ~caller ~existing ~candidate)
      (fun authority -> check_connector_paths ~receiver { candidate with authority })

let authorize_delete ~caller ~(existing : patch_doc) =
  match existing.authority, caller with
  | (Operator_authority | Owned _ | Shared), Operator _ -> Ok ()
  | Owned holder, Person me ->
      if Owner.equal holder me then Ok ()
      else Error (Owned_by_another existing.id)
  | Owned _, Service -> Error (Owned_by_another existing.id)
  | (Operator_authority | Shared), (Person _ | Service) ->
      if is_protected existing then
        Error (Protected_patch_immutable_by_keeper existing.id)
      else Ok ()

let patches_dir ~config_root = Filename.concat config_root "patches"

let patch_file_path ~config_root ~id =
  Filename.concat (patches_dir ~config_root) (id ^ ".toml")

type refused_reason =
  | Refused_dir_error
  | Refused_invalid_filename
  | Refused_io_error
  | Refused_not_regular_file
  | Refused_invalid_toml
  | Refused_invalid_schema
  | Refused_invalid_graph
  | Refused_walk_law
  | Refused_duplicate_id

let refused_reason_to_string = function
  | Refused_dir_error -> "dir_error"
  | Refused_invalid_filename -> "invalid_filename"
  | Refused_io_error -> "io_error"
  | Refused_not_regular_file -> "not_regular_file"
  | Refused_invalid_toml -> "invalid_toml"
  | Refused_invalid_schema -> "invalid_schema"
  | Refused_invalid_graph -> "invalid_graph"
  | Refused_walk_law -> "walk_law"
  | Refused_duplicate_id -> "duplicate_id"

let refused_reason_of_parse_error = function
  | Invalid_toml _ -> Refused_invalid_toml
  | Invalid_schema _ | Unknown_jack _ -> Refused_invalid_schema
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
  | File_not_regular of string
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
        File_not_regular (Printf.sprintf "%s is not a regular file" path)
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

let cycle_patch_ids = function
  | Patchbay_first_class.Combinational_utility_cycle { patch_ids; path = _ }
  | Patchbay_first_class.Turnless_async_cycle { patch_ids; path = _ } ->
      patch_ids

let cycles_naming ~patch_id cycles =
  List.filter
    (fun cycle -> List.exists (String.equal patch_id) (cycle_patch_ids cycle))
    cycles

let cycles_to_string cycles =
  cycles |> List.map Patchbay_first_class.cycle_error_to_string |> String.concat "; "

(* An editor keeps a lock or a copy of an open file beside it under a name that
   starts with a dot. No patch id does. *)
let strip_toml_suffix filename =
  if Filename.check_suffix filename ".toml" && not (String.starts_with ~prefix:"." filename)
  then
    Some (String.sub filename 0 (String.length filename - 5))
  else
    None

let patch_doc_cache : patch_doc File_version_cache.Strict.t =
  File_version_cache.Strict.create ()

(* Every [<id>.toml] in the patches directory read and parsed, before the
   cross-patch cycle check. [Error] is a directory that cannot be read.
   [rejected] receives the actual read outcome of each refused file. *)
type patch_dir_read = {
  parsed : patch_doc list;  (* sorted by id *)
  invalid_files : refused_patch list;
  unreadable_ids : refused_patch list;
}

let read_patch_dir_with ~config_root ~rejected : (patch_dir_read, refused_patch) result =
  let dir = patches_dir ~config_root in
  let empty = { parsed = []; invalid_files = []; unreadable_ids = [] } in
  match Sys.readdir dir with
  | exception Unix.Unix_error (code, _, _) ->
      if code = Unix.ENOENT then Ok empty
      else
        Error
          {
            id_or_file = dir;
            reason = Refused_dir_error;
            detail = Printf.sprintf "readdir %s: %s" dir (Unix.error_message code);
          }
  | exception Sys_error msg ->
      if is_enoent_path dir then Ok empty
      else Error { id_or_file = dir; reason = Refused_dir_error; detail = msg }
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
                    :: !invalid_files;
                  rejected (read_regular_file (Filename.concat dir filename))
              | Ok id -> (
                  let path = patch_file_path ~config_root ~id in
                  let refused reason detail =
                    Error (Some { id_or_file = id; reason; detail })
                  in
                  (* [Error None] is a file that went away after the listing. *)
                  let decode () =
                    match read_regular_file path with
                    | File_absent -> Error None
                    | File_not_regular detail ->
                        rejected (File_not_regular detail);
                        refused Refused_not_regular_file detail
                    | File_error detail ->
                        rejected (File_error detail);
                        refused Refused_io_error detail
                    | File_contents content -> (
                        match parse_stored ~id content with
                        | Ok doc -> Ok doc
                        | Error err ->
                            rejected (File_contents content);
                            refused
                              (refused_reason_of_parse_error err)
                              (parse_error_to_string err))
                  in
                  match
                    File_version_cache.Strict.load_lstat_regular
                      patch_doc_cache path ~decode
                  with
                  | Ok doc -> docs := doc :: !docs
                  | Error None -> ()
                  | Error (Some refusal) ->
                      refused_ids := refusal :: !refused_ids)))
        entries;
      Ok
        {
          parsed =
            List.sort
              (fun (a : patch_doc) (b : patch_doc) -> String.compare a.id b.id)
              !docs;
          invalid_files = !invalid_files;
          unreadable_ids = !refused_ids;
        }

let read_patch_dir ~config_root = read_patch_dir_with ~config_root ~rejected:ignore

let table_of_rules ~enabled ~authority rows =
  let open Outside_text_laws in
  if not enabled then Table_disabled
  else if List.is_empty rows || authority_is_operator authority then Table_rows rows
  else Table_unreadable

let as_table = function
  | Otoml.TomlTable entries -> Some entries
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _ -> None

let rejected_tables content =
  Option.bind (Result.to_option (Otoml_strings.parse content)) as_table

(* The normal path reuses the file cache. Only a document rejected as a
   graph needs a second look at its header and policy in isolation. *)
let rejected_header content =
  let open Option.Syntax in
  let* pairs = rejected_tables content in
  let* entries = Option.bind (List.assoc_opt "patch" pairs) as_table in
  let* _, _, enabled, authority, _, _, _ = Result.to_option (parse_header entries) in
  Some (enabled, authority, pairs)

(* Even disabled rules belong to the saved document. During repair only
   a readable declaration can establish that there are none. *)
let refused_patch_may_have_rules content =
  match rejected_header content with
  | None -> true
  | Some (_, _, pairs) -> (
      match take_outside_text pairs with
      | Ok ((None | Some []), _) -> false
      | Ok (Some (_ :: _), _) | Error _ -> true)

(* One mistyped judge or header says nothing about the judges beside it. *)
let refused_patch_may_have_judges content =
  match rejected_tables content with
  | None -> true
  | Some pairs -> (
      match take_judges pairs with
      | Ok ((None | Some []), _) -> false
      | Ok (Some (_ :: _), _) | Error _ -> true)

let rejected_table content =
  let open Outside_text_laws in
  let open Option.Syntax in
  let read () =
    let* enabled, authority, pairs = rejected_header content in
    if not enabled then Some Table_disabled
    else
      let* rows, _ = Result.to_option (take_outside_text pairs) in
      Some (table_of_rules ~enabled ~authority (Option.value ~default:[] rows))
  in
  Option.value (read ()) ~default:Table_unreadable

let not_read (file : refused_patch) =
  match file.reason with
  | Refused_not_regular_file | Refused_io_error | Refused_dir_error
  | Refused_invalid_filename -> true
  | Refused_invalid_schema | Refused_invalid_toml | Refused_invalid_graph
  | Refused_walk_law | Refused_duplicate_id -> false

(* A request may need several views of the same files. Keep refused text
   local to that request, never in the version cache. *)
type directory_read = {
  directory : (patch_dir_read, refused_patch) result;
  rejected : file_read_outcome list;
}

let read_for_policy ~config_root =
  let rejected = ref [] in
  let directory = read_patch_dir_with ~config_root
      ~rejected:(fun file -> rejected := file :: !rejected) in
  { directory; rejected = !rejected }

let rules_of_read { directory; rejected } =
  let open Outside_text_laws in
  let source =
    match directory with
    | Error _ -> Folder_unreadable
    | Ok { invalid_files = _ :: _; _ } -> Folder_unreadable
    | Ok { invalid_files = []; parsed; unreadable_ids } ->
        if List.exists not_read unreadable_ids then Folder_unreadable
        else
          let table (doc : patch_doc) =
            table_of_rules ~enabled:doc.enabled ~authority:doc.authority doc.outside_text
          in
          let rejected_rows = List.filter_map (function
            | File_contents content -> Some (rejected_table content)
            | File_absent | File_not_regular _ | File_error _ -> None) rejected in
          Folder_files (List.rev_append rejected_rows (List.map table parsed))
  in
  read_rules source

let outside_text_rules ~config_root = rules_of_read (read_for_policy ~config_root)

let rules_for_keeper ~keeper_name rules =
  let open Outside_text_laws in
  match rules with
  | Rules_unread -> Rules_unread
  | Rules_read rows -> Rules_read (rules_for String.equal keeper_name rows)

let outside_text_rules_for ~config_root ~keeper_name =
  rules_for_keeper ~keeper_name (outside_text_rules ~config_root)

let scan_read = function
  | Error dir_error -> { active_patches = []; refused_patches = [ dir_error ] }
  | Ok { parsed = sorted_docs; invalid_files; unreadable_ids } ->
      let enabled_edges =
        sorted_docs
        |> List.filter (fun (d : patch_doc) -> d.enabled)
        |> List.map (fun (d : patch_doc) ->
               Patchbay_signal.patch_edges ~patch_id:d.id d.cables)
      in
      let active_patches, cycle_refused =
        match Patchbay_first_class.validate_turnless_cycles enabled_edges with
        | Ok () -> (sorted_docs, [])
        | Error cycles ->
            List.fold_right
              (fun (d : patch_doc) (keep, quarantined) ->
                if not d.enabled then
                  (d :: keep, quarantined)
                else
                  match cycles_naming ~patch_id:d.id cycles with
                  | [] -> (d :: keep, quarantined)
                  | _ :: _ as own ->
                      ( keep,
                        {
                          id_or_file = d.id;
                          reason = Refused_invalid_graph;
                          detail = cycles_to_string own;
                        }
                        :: quarantined ))
              sorted_docs ([], [])
      in
      (* A file put in the folder by hand never went through [save_atomic],
         so the enabled patches that are left are held here to the wiring laws
         a file can break by what is written in it. *)
      let walk_refusals =
        Patchbay_wiring.check_written
          (active_patches
          |> List.filter (fun (d : patch_doc) -> d.enabled)
          |> List.map wiring)
      in
      let active_patches, walk_refused =
        List.fold_right
          (fun (d : patch_doc) (keep, quarantined) ->
            match
              List.filter
                (fun refusal ->
                  String.equal (Patchbay_wiring.refused_patch refusal) d.id)
                walk_refusals
            with
            | [] -> (d :: keep, quarantined)
            | _ :: _ as own ->
                ( keep,
                  {
                    id_or_file = d.id;
                    reason = Refused_walk_law;
                    detail =
                      String.concat "; "
                        (List.map Patchbay_wiring.refusal_to_string own);
                  }
                  :: quarantined ))
          active_patches ([], [])
      in
      let sort_refused =
        List.sort (fun (a : refused_patch) (b : refused_patch) ->
            String.compare a.id_or_file b.id_or_file)
      in
      {
        active_patches;
        refused_patches =
          sort_refused invalid_files
          @ sort_refused (cycle_refused @ walk_refused @ unreadable_ids);
      }

let rec tables_in = function
  | Otoml.TomlTable entries | Otoml.TomlInlineTable entries ->
      entries :: List.concat_map (fun (_, value) -> tables_in value) entries
  | Otoml.TomlTableArray values | Otoml.TomlArray values ->
      List.concat_map tables_in values
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ -> []

(* The switch alone, so that a mistake elsewhere in the header does not turn a
   patch back on. *)
let switched_off pairs =
  let open Option.Syntax in
  let enabled =
    let* header = Option.bind (List.assoc_opt "patch" pairs) as_table in
    let* value = List.assoc_opt "enabled" header in
    Result.to_option (expect_bool ~ctx:"[patch].enabled" value)
  in
  Option.equal Bool.equal enabled (Some false)

(* A rejected document is evidence of a possible restriction only. Its
   gate, reviewer and authority are never used to open a path. A table with an
   end of a cable counts wherever it stands: a mistyped [[cable]] is why the
   document is refused, and the cable it was meant to be may still apply. What
   cannot be read may be any cable. Nothing in it tells whose. *)
let rejected_cables_concern ~concerns content =
  let field entries key parse =
    let open Option.Syntax in
    let* raw = List.assoc_opt key entries in
    let* text = Result.to_option (expect_string ~ctx:key raw) in
    Result.to_option (parse text)
  in
  let cable entries =
    concerns
      ~from_jack:(field entries "from" Patchbay_first_class.parse_out_jack)
      ~to_jack:(field entries "to" Patchbay_first_class.parse_in_jack)
      ~filter:(field entries "when" parse_filter)
  in
  match rejected_tables content with
  | None -> true
  | Some pairs when switched_off pairs -> false
  | Some pairs ->
      let has_an_end entries =
        List.mem_assoc "from" entries || List.mem_assoc "to" entries
      in
      let rows =
        match List.assoc_opt "cables" pairs with
        | None -> Ok []
        | Some value -> expect_table_array ~ctx:"[[cables]]" value
      in
      Result.fold ~ok:(List.exists cable)
        ~error:(fun (_ : parse_error) -> true)
        rows
      || List.exists
           (fun entries -> has_an_end entries && cable entries)
           (List.concat_map (fun (_, value) -> tables_in value) pairs)

type cable_read_error = Storage_unavailable | Wiring_rejected

type cable_scan = { files : directory_read; scan : scan_result }

let scan_cables ~config_root =
  let files = read_for_policy ~config_root in
  { files; scan = scan_read files.directory }

let cable_status view = view.scan

let cable_rules_for view ~keeper_name =
  rules_for_keeper ~keeper_name (rules_of_read view.files)

let scan_for_cable { files = { directory; rejected }; scan } ~concerns =
  let uncertain = function
    | File_contents content -> rejected_cables_concern ~concerns content
    | File_not_regular _ -> true
    | File_absent | File_error _ -> false
  in
  let io_failed = function
    | File_error _ -> true
    | File_absent | File_contents _ | File_not_regular _ -> false
  in
  match directory with
  | Error _ -> Error Storage_unavailable
  | Ok { parsed; _ } ->
      if List.exists io_failed rejected then Error Storage_unavailable
      else if List.exists uncertain rejected then Error Wiring_rejected
      else
        (* Cross-patch cycle and walk checks can reject readable files. *)
        let affected (doc : patch_doc) =
          doc.enabled
          && List.exists (fun refusal -> String.equal refusal.id_or_file doc.id)
               scan.refused_patches
          && List.exists (fun (c : Patchbay_signal.cable) ->
               concerns ~from_jack:(Some c.from_jack) ~to_jack:(Some c.to_jack)
                 ~filter:(Some c.filter)) doc.cables
        in
        if List.exists affected parsed then Error Wiring_rejected else Ok scan.active_patches

let scan_dir ~config_root = scan_read (read_patch_dir ~config_root)

let scan_with_rules ~config_root =
  let view = scan_cables ~config_root in
  view.scan, rules_of_read view.files

type unproduced_cable = {
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
}

let unproduced_cable_to_string { cable_id; from_jack } =
  Printf.sprintf
    "cable '%s' starts from unproduced jack '%s' (no runtime producer rings \
     this jack)"
    cable_id
    (Patchbay_first_class.out_jack_to_string from_jack)

let cable_source_has_runtime_source ~utilities ~utility_specs ~walks
    (jack : Patchbay_first_class.out_jack) =
  Patchbay_producer.has_runtime_source ~utilities ~walks jack
  &&
  match jack.owner with
  | Patchbay_first_class.Mod_utility uid -> (
      match
        List.find_opt
          (fun (id, _) -> Patchbay_first_class.equal_slug id uid)
          utility_specs
      with
      | Some (_, spec) ->
          List.exists
            (Patchbay_first_class.equal_out_port jack.port)
            (Patchbay_signal.utility_out_ports spec)
      | None -> false)
  | Patchbay_first_class.Mod_keeper _ | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _ | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier | Patchbay_first_class.Mod_panel _
  | Patchbay_first_class.Mod_board _ | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _ | Patchbay_first_class.Mod_tool _
  | Patchbay_first_class.Mod_walk _ ->
      true

let validate_produced_cables (doc : patch_doc) =
  let utilities =
    List.map
      (fun (id, spec) -> (id, Patchbay_signal.utility_kind_of_spec spec))
      doc.utilities
  in
  let walks =
    List.map (fun (walk : Patchbay_walks.walk) -> walk.id) doc.walks
  in
  let unproduced =
    List.filter_map
      (fun (cable : Patchbay_signal.cable) ->
        if
          cable_source_has_runtime_source ~utilities
            ~utility_specs:doc.utilities ~walks cable.from_jack
        then None
        else Some { cable_id = cable.id; from_jack = cable.from_jack })
      doc.cables
  in
  match unproduced with
  | [] -> Ok ()
  | _ :: _ as errs -> Error errs

(* Why a save did not write. [Save_rejected], [Save_unproduced_cables] and
   [Save_walk_refused] are about the patch the caller sent;
   [Save_storage_failed] is about the disk under the patches directory. *)
type storage_step = Read_patches_dir | Make_patches_dir | Write_patch_file

type save_error =
  | Save_rejected of string
  | Save_unproduced_cables of unproduced_cable list
  | Save_walk_refused of Patchbay_wiring.refusal list
  | Save_storage_failed of { step : storage_step; detail : string }

(* Keep the stored reader able to open older selections for repair. Check
   the same bounds on both a dry run and a write. *)
let oversized_slack_selection (c : Patchbay_signal.cable) =
  match c.filter with
  | Filter_slack_mentions { allow; _ } -> not (Patchbay_slack_mentions.within_id_limit allow)
  | Filter_channels channels -> not (Patchbay_channel_filter.within_id_limit channels)
  | Filter_any | Filter_writers _ | Filter_effects _ | Filter_verdict _ | Filter_tool_name _
  | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ -> false

(* An operator can always stop a previously accepted oversized selection
   without editing it. Do not let that exception admit a new selection,
   an authority change, a different route or a subsequent reactivation. *)
let only_switching_off ~existing (doc : patch_doc) =
  match existing with
  | Some (before : patch_doc) when before.enabled && not doc.enabled ->
      let same (left : Patchbay_signal.cable) (right : Patchbay_signal.cable) =
        String.equal left.id right.id && Patchbay_cable_changes.same_route left right
      in
      { before with enabled = false; cables = [] } = { doc with cables = [] }
      && List.equal same before.cables doc.cables
  | Some _ | None -> false

let check_slack_selections ~existing (doc : patch_doc) =
  match List.find_opt oversized_slack_selection doc.cables with
  | None -> Ok ()
  | Some _ when only_switching_off ~existing doc -> Ok ()
  | Some cable ->
      Error (Save_rejected
        (Printf.sprintf "cable %S limits Slack channel and member IDs to %d bytes each"
           cable.id Slack_identifier.max_length))

let checked_for_save ~render ~config_root ~caller ~existing ~group_members
    ~is_operator_keeper ~receiver (doc : patch_doc) =
  match validate_patch_id doc.id with
  | Error msg -> Error (Save_rejected msg)
  | Ok valid_id -> (
      let trimmed_name = String.trim doc.name in
      if String.equal trimmed_name "" then
        Error (Save_rejected "[patch].name must not be blank")
      else
        match authorize_write ~receiver ~caller ~existing ~candidate:doc with
        | Error err -> Error (Save_rejected (auth_error_to_string err))
        | Ok doc -> (
            let open Result.Syntax in
            let* () = check_slack_selections ~existing doc in
            match owner_mention_of_a_person ~is_operator_keeper doc with
            | Some name ->
                Error
                  (Save_rejected
                     (Printf.sprintf
                        "keeper:%s is not an operator's Keeper, and \
                         out.owner_mention wakes no other"
                        name))
            | None ->
            match
              Patchbay_producer.validate_graph ~patch_id:valid_id
                ~utilities:doc.utilities ~walks:(walk_ids doc.walks)
                ~cables:doc.cables
            with
            | Error errs ->
                Error
                  (Save_rejected (parse_error_to_string (Invalid_graph errs)))
            | Ok () -> (
                match validate_produced_cables doc with
                | Error errs -> Error (Save_unproduced_cables errs)
                | Ok () -> (
                    let normalized =
                      { doc with id = valid_id; name = trimmed_name }
                    in
                    let rendered = render normalized in
                    match parse_stored ~id:valid_id rendered with
                    | Error err -> Error (Save_rejected (parse_error_to_string err))
                    | Ok _ -> (
                        let union_check =
                          if not normalized.enabled then
                            Ok ()
                          else
                            (* Every enabled peer on disk, quarantined ones
                               too: a cycle with a quarantined peer would
                               quarantine this patch at the next scan. Only a
                               cycle through this patch refuses the save; a
                               cycle among peers alone is the scan's to
                               quarantine. *)
                            match read_patch_dir ~config_root with
                            | Error dir_err ->
                                Error
                                  (Save_storage_failed
                                     { step = Read_patches_dir; detail = dir_err.detail })
                            | Ok { parsed; invalid_files = _; unreadable_ids = _ }
                              -> (
                                let peer_enabled =
                                  List.filter
                                    (fun (p : patch_doc) ->
                                      p.enabled
                                      && not (String.equal p.id valid_id))
                                    parsed
                                in
                                let union_edges =
                                  Patchbay_signal.patch_edges
                                    ~patch_id:valid_id normalized.cables
                                  :: List.map
                                       (fun (p : patch_doc) ->
                                         Patchbay_signal.patch_edges
                                           ~patch_id:p.id p.cables)
                                       peer_enabled
                                in
                                (* A loop that turns with no Keeper choosing
                                   a step, under the rosters as they are now.
                                   Only a loop a cable of this patch is on
                                   refuses the save. *)
                                let no_loop () =
                                  match
                                    Patchbay_loop.loop_through
                                      (Patchbay_loop.read ~members:group_members
                                         (List.map
                                            (fun (p : patch_doc) ->
                                              {
                                                Patchbay_loop.patch_id = p.id;
                                                utilities = p.utilities;
                                                cables = p.cables;
                                              })
                                            (normalized :: peer_enabled)))
                                      ~patch_id:valid_id
                                  with
                                  | None -> Ok ()
                                  | Some steps ->
                                      Error
                                        (Save_rejected
                                           (Patchbay_loop.loop_to_string steps))
                                in
                                (* The wiring laws, as [scan_dir] reads them:
                                   over this patch alone, so that no peer's
                                   cable completes its connector path, and then
                                   beside the peers that break none on their
                                   own. Only a refusal about this patch refuses
                                   the save. This patch goes last so that an
                                   overlap by Keeper and writer or effect
                                   refuses this save, never an earlier one. *)
                                let walk_laws () =
                                  let sound_peers =
                                    List.filter
                                      (fun peer ->
                                        List.is_empty
                                          (Patchbay_wiring.check_written [ wiring peer ]))
                                      peer_enabled
                                  in
                                  let hold patches =
                                    match
                                      List.filter
                                        (fun refusal ->
                                          String.equal
                                            (Patchbay_wiring.refused_patch refusal)
                                            valid_id)
                                        (Patchbay_wiring.check ~is_operator_keeper
                                           (List.map wiring patches))
                                    with
                                    | [] -> Ok ()
                                    | _ :: _ as refusals ->
                                        Error (Save_walk_refused refusals)
                                  in
                                  Result.bind
                                    (hold [ normalized ])
                                    (fun () -> hold (sound_peers @ [ normalized ]))
                                in
                                let after_cycles () =
                                  Result.bind (no_loop ()) walk_laws
                                in
                                match
                                  Patchbay_first_class.validate_turnless_cycles
                                    union_edges
                                with
                                | Ok () -> after_cycles ()
                                | Error cycles -> (
                                    match cycles_naming ~patch_id:valid_id cycles with
                                    | [] -> after_cycles ()
                                    | _ :: _ as own ->
                                        Error (Save_rejected (cycles_to_string own))))
                        in
                        Result.map (fun () -> (valid_id, rendered)) union_check)))))

let check_save ~config_root ~caller ~existing ~group_members ~is_operator_keeper
    ~receiver doc =
  checked_for_save ~render:to_toml_string ~config_root ~caller ~existing ~group_members
    ~is_operator_keeper ~receiver doc
  |> Result.map (fun ((_ : string), (_ : string)) -> ())

let replace_patch_file path rendered =
  let forget () = File_version_cache.Strict.forget patch_doc_cache path in
  forget ();
  Fun.protect ~finally:forget (fun () -> Fs_compat.save_file_atomic path rendered)

let register_mentions_locked ~config_root (observed : patch_doc) =
  let open Result.Syntax in
  let* id = Result.map_error (fun _ -> Wiring_rejected) (validate_patch_id observed.id) in
  let path = patch_file_path ~config_root ~id in
  match read_regular_file path with
  | File_error _ -> Error Storage_unavailable
  | File_not_regular _ -> Error Wiring_rejected
  | File_absent -> Ok ()
  | File_contents content ->
    let* current = Result.map_error (fun _ -> Wiring_rejected) (parse_stored ~id content) in
    let needs_identity (c : Patchbay_signal.cable) =
      Option.fold ~none:false
        ~some:(fun allow -> Option.is_none (Patchbay_slack_mentions.generation allow))
        (Patchbay_signal.slack_mentions c.filter)
    in
    if current.enabled && has_operator_authority current
       && List.exists needs_identity current.cables && current = observed
    then
      (* Use the actual file, never the observed document, as the body.
         Keep operator formatting, comments and all other cables. *)
      let rendered = Patchbay_slack_generations.encode ~previous:[] ~cables:current.cables content in
      let* (_ : patch_doc) = Result.map_error (fun _ -> Wiring_rejected)
          (parse_stored ~id rendered) in
      Result.map_error (fun _ -> Storage_unavailable) (replace_patch_file path rendered)
    else Ok ()

let save_atomic ~config_root ~caller ~existing ~group_members ~is_operator_keeper
    ~receiver doc =
  match
    checked_for_save ~render:(stored_toml ~existing) ~config_root ~caller ~existing ~group_members
      ~is_operator_keeper ~receiver doc
  with
  | Error _ as err -> err
  | Ok (valid_id, rendered) -> (
      let dir = patches_dir ~config_root in
      match Fs_compat.mkdir_p dir with
      | exception Unix.Unix_error (code, _, _) ->
          Error
            (Save_storage_failed
               {
                 step = Make_patches_dir;
                 detail =
                   Printf.sprintf "mkdir %s: %s" dir (Unix.error_message code);
               })
      | exception Sys_error msg ->
          Error (Save_storage_failed { step = Make_patches_dir; detail = msg })
      | () ->
          let path = patch_file_path ~config_root ~id:valid_id in
          Result.map_error
            (fun detail -> Save_storage_failed { step = Write_patch_file; detail })
            (replace_patch_file path rendered))
