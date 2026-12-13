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
  mounted : Patchbay_first_class.module_addr list;
  bays : Patchbay_bay_layout.bay_pin list;
  utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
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

let split_once ch s =
  match String.index_opt s ch with
  | None -> None
  | Some idx ->
      let left = String.sub s 0 idx in
      let right = String.sub s (idx + 1) (String.length s - idx - 1) in
      Some (left, right)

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
    | Some ("has_ref", kind_raw) -> (
        match Patchbay_first_class.payload_ref_kind_of_string kind_raw with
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
            match split_once '=' rest with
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

let map_layout_err res =
  Result.map_error
    (fun err -> Invalid_schema (Patchbay_bay_layout.layout_error_to_string err))
    res

let parse_header entries =
  let rec walk name desc enabled op_auth archetype cover mounted = function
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
                  walk (Some v) desc enabled op_auth archetype cover mounted rest)
        | "description" ->
            if Option.is_some desc then
              Error (Invalid_schema "duplicate key [patch].description")
            else
              Result.bind (expect_string ~ctx:"[patch].description" value)
                (fun v ->
                  walk name (Some v) enabled op_auth archetype cover mounted rest)
        | "enabled" ->
            if Option.is_some enabled then
              Error (Invalid_schema "duplicate key [patch].enabled")
            else
              Result.bind (expect_bool ~ctx:"[patch].enabled" value) (fun v ->
                  walk name desc (Some v) op_auth archetype cover mounted rest)
        | "operator_authority" ->
            if Option.is_some op_auth then
              Error (Invalid_schema "duplicate key [patch].operator_authority")
            else
              Result.bind (expect_bool ~ctx:"[patch].operator_authority" value)
                (fun v ->
                  walk name desc enabled (Some v) archetype cover mounted rest)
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
                      walk name desc enabled op_auth (Some arch) cover mounted rest))
        | "cover" ->
            if Option.is_some cover then
              Error (Invalid_schema "duplicate key [patch].cover")
            else
              Result.bind (expect_string ~ctx:"[patch].cover" value) (fun raw ->
                  Result.bind
                    (map_schema_err ~ctx:"[patch].cover" (validate_cover raw))
                    (fun cov ->
                      walk name desc enabled op_auth archetype (Some cov) mounted rest))
        | "mounted" ->
            if Option.is_some mounted then
              Error (Invalid_schema "duplicate key [patch].mounted")
            else
              Result.bind
                (map_layout_err (Patchbay_bay_layout.mounted_of_toml value))
                (fun addrs ->
                  walk name desc enabled op_auth archetype cover (Some addrs)
                    rest)
        | unknown ->
            Error
              (Invalid_schema
                 (Printf.sprintf "unknown key '%s' in [patch]" unknown)))
  in
  walk None None None None None None None entries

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

(* A join slot or a switch branch is reached only through its jack, so a name
   the jack grammar refuses is refused where it is declared. *)
let check_addressable_ports ~ctx id (spec : Patchbay_signal.utility_spec) =
  let utilities = [ (id, Patchbay_signal.utility_kind_of_spec spec) ] in
  let utility = Patchbay_first_class.Mod_utility id in
  let errors_of = function
    | Ok () -> []
    | Error errors -> errors
  in
  let errors =
    match spec with
    | `Join slots ->
        List.concat_map
          (fun slot ->
            errors_of
              (Patchbay_first_class.validate_in_jack ~utilities
                 {
                   Patchbay_first_class.target = utility;
                   port = Patchbay_first_class.In_utility_slot slot;
                 }))
          slots
    | `Gate _ | `Fusion_seat _ -> []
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

let parse_fusion_utility ~ctx ~kind entries =
  let ( let* ) = Result.bind in
  let field key =
    match List.filter (fun (k, _) -> String.equal key k) entries with
    | [] -> Ok None
    | [ (_, v) ] -> Result.map Option.some (expect_string ~ctx:(ctx ^ "." ^ key) v)
    | _ :: _ -> Error (Invalid_schema (ctx ^ ": duplicate " ^ key))
  in
  let required key =
    let* value = field key in
    match value with
    | Some s when String.trim s <> "" -> Ok s
    | Some _ | None -> Error (Invalid_schema (ctx ^ ": missing or blank " ^ key))
  in
  match List.find_opt (fun (k, _) -> not (List.mem k ["id"; "kind"; "preset"; "seat"])) entries with
  | Some (k, _) -> Error (Invalid_schema (ctx ^ ": unexpected Fusion seat field " ^ k))
  | None ->
      let* id = required "id" in
      let* _ = required "kind" in
      let* raw_preset = required "preset" in
      let* preset = map_schema_err ~ctx:(ctx ^ ".preset") (Patchbay_first_class.validate_slug raw_preset) in
      let* seat = field "seat" in
      let open Fusion_seat_graph in
      let node = match kind, seat with
        | "fusion_input", None -> Some Input
        | "fusion_output", None -> Some Output
        | "fusion_final", None -> Some (Seat (Judge_seat Single))
        | "fusion_panel", Some who -> Some (Seat (Panel_seat who))
        | "fusion_judge", Some who -> Some (Seat (Judge_seat (First who)))
        | _ -> None in
      match node with
      | None -> Error (Invalid_schema (ctx ^ ": only named panels and first judges require seat"))
      | Some node ->
          let* binding = map_schema_err ~ctx (Patchbay_signal.fusion_seat ~preset node) in
          Ok (id, `Fusion_seat binding)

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
  let parsed =
    match List.assoc_opt "kind" entries with
    | None -> walk None None None None None entries
    | Some raw -> Result.bind (expect_string ~ctx:(ctx ^ ".kind") raw) (function
        | ("fusion_input" | "fusion_output" | "fusion_panel" | "fusion_judge" | "fusion_final") as kind ->
            parse_fusion_utility ~ctx ~kind entries
        | _ -> walk None None None None None entries)
  in
  Result.bind parsed (fun (raw_id, spec) ->
      match Patchbay_first_class.validate_slug raw_id with
      | Ok id -> check_addressable_ports ~ctx id spec
      | Error msg ->
          Error (Invalid_schema (Printf.sprintf "%s.id: %s" ctx msg)))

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
              (map_schema_err ~ctx:(ctx ^ ".from") (Patchbay_first_class.parse_out_jack f_raw))
              (fun from_jack ->
                Result.bind
                  (map_schema_err ~ctx:(ctx ^ ".to") (Patchbay_first_class.parse_in_jack t_raw))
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
                                      "%s.wake: unknown wake mode '%s' (expected steer|now|at_tick|carry)"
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
          (Patchbay_first_class.validate_slug gid_raw)
    | Some ("keeper", name) when not (is_blank name) -> Ok (`Keeper name)
    | Some ("keeper", _) -> Error "insert scope keeper name must not be blank"
    | Some _ | None ->
        Error
          (Printf.sprintf
             "invalid insert scope '%s' (expected all | group:<id> | keeper:<name>)"
             raw)

let insert_scope_to_string = function
  | `All_keepers -> "all"
  | `Group gid -> "group:" ^ Patchbay_first_class.slug_to_string gid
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

let needs_operator_authority cables =
  List.exists
    (fun (cable : Patchbay_signal.cable) ->
      Patchbay_first_class.requires_operator_authority_in_port cable.to_jack.port)
    cables

let has_operator_authority_cable (doc : patch_doc) =
  needs_operator_authority doc.cables

let operator_cable_ports = "in.act:<action_id> or in.deliberate"

(* A card placed by [patch].mounted or [[bays]] for a utility the patch does
   not declare has no kind to draw and no jacks to wire. *)
let utility_slug_of_addr = function
  | Patchbay_first_class.Mod_utility slug -> Some slug
  | Patchbay_first_class.Mod_keeper _
  | Patchbay_first_class.Mod_group _
  | Patchbay_first_class.Mod_goal _
  | Patchbay_first_class.Mod_tasks
  | Patchbay_first_class.Mod_verifier
  | Patchbay_first_class.Mod_fusion _
  | Patchbay_first_class.Mod_board _
  | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _
  | Patchbay_first_class.Mod_tool _ ->
      None

let check_placed_utilities ~utilities ~mounted
    ~(bays : Patchbay_bay_layout.bay_pin list) =
  let declared slug =
    List.exists
      (fun (id, _) -> Patchbay_first_class.equal_slug id slug)
      utilities
  in
  let undeclared_in addrs =
    List.find_opt
      (fun slug -> not (declared slug))
      (List.filter_map utility_slug_of_addr addrs)
  in
  let refuse ~where slug =
    Error
      (Invalid_schema
         (Printf.sprintf "%s places utility:%s, which [[utilities]] does not declare"
            where
            (Patchbay_first_class.slug_to_string slug)))
  in
  match undeclared_in mounted with
  | Some slug -> refuse ~where:"[patch].mounted" slug
  | None -> (
      match
        List.find_map
          (fun (bay : Patchbay_bay_layout.bay_pin) ->
            Option.map (fun slug -> (bay, slug)) (undeclared_in bay.modules))
          bays
      with
      | None -> Ok ()
      | Some (bay, slug) ->
          refuse
            ~where:
              (Printf.sprintf "[[bays]] '%s'"
                 (Patchbay_first_class.slug_to_string bay.id))
            slug)

let parse_toml ~id content =
  match validate_patch_id id with
  | Error msg -> Error (Invalid_schema msg)
  | Ok valid_id -> (
      match Otoml_strings.parse content with
      | Error msg -> Error (Invalid_toml msg)
      | Ok (Otoml.TomlTable pairs) ->
          let rec walk header utilities cables inserts bays = function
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
                      cover,
                      mounted ) -> (
                    let utilities = Option.value utilities ~default:[] in
                    let cables = Option.value cables ~default:[] in
                    let inserts = Option.value inserts ~default:[] in
                    let bays = Option.value bays ~default:[] in
                    if Patchbay_fusion_wiring.presets ~utilities <> [] && not operator_authority then
                      Error (Invalid_schema "Fusion seats require [patch].operator_authority = true")
                    else if inserts <> [] && not operator_authority then
                      Error
                        (Invalid_schema
                           "patches declaring [[inserts]] must set [patch].operator_authority = true")
                    else if
                      needs_operator_authority cables && not operator_authority
                    then
                      Error
                        (Invalid_schema
                           (Printf.sprintf
                              "patches declaring %s cables must set [patch].operator_authority = true"
                              operator_cable_ports))
                    else
                      match
                        Result.bind (check_unique_insert_ids inserts) (fun () ->
                            Result.bind (check_placed_utilities ~utilities ~mounted ~bays) (fun () ->
                              Result.map_error (fun msg -> Invalid_schema msg)
                                (Patchbay_fusion_wiring.check ~utilities ~cables)))
                      with
                      | Error _ as err -> err
                      | Ok () -> (
                          match
                            Patchbay_signal.validate_graph ~patch_id:valid_id
                              ~utilities ~cables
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
                                  mounted;
                                  bays;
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
                              walk (Some h) utilities cables inserts bays rest)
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
                              walk header (Some us) cables inserts bays rest))
                | "cables" ->
                    if Option.is_some cables then
                      Error (Invalid_schema "duplicate [[cables]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[cables]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_cable tbls)
                            (fun cs ->
                              walk header utilities (Some cs) inserts bays rest))
                | "inserts" ->
                    if Option.is_some inserts then
                      Error (Invalid_schema "duplicate [[inserts]] section")
                    else
                      Result.bind (expect_table_array ~ctx:"[[inserts]]" value)
                        (fun tbls ->
                          Result.bind (map_indexed_result parse_insert tbls)
                            (fun ins ->
                              walk header utilities cables (Some ins) bays rest))
                | "bays" ->
                    if Option.is_some bays then
                      Error (Invalid_schema "duplicate [[bays]] section")
                    else
                      Result.bind
                        (map_layout_err (Patchbay_bay_layout.bays_of_toml value))
                        (fun pins ->
                          walk header utilities cables inserts (Some pins) rest)
                | unknown ->
                    Error
                      (Invalid_schema
                         (Printf.sprintf
                            "unexpected top-level key '%s' in patch TOML"
                            unknown)))
          in
          walk None None None None None pairs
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
           (quote_toml_string (Patchbay_first_class.slug_to_string uid)));
      match spec with
      | `Fusion_seat (seat : Patchbay_signal.fusion_seat) ->
          let kind, member = Patchbay_signal.fusion_seat_fields seat.role in
          Buffer.add_string buf (Printf.sprintf "kind = %s\npreset = %s\n"
            (quote_toml_string kind) (quote_toml_string (Patchbay_first_class.slug_to_string seat.preset)));
          Option.iter (fun who -> Buffer.add_string buf
            (Printf.sprintf "seat = %s\n" (quote_toml_string who))) member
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
           (quote_toml_string (Patchbay_first_class.out_jack_to_string cable.from_jack))
           (quote_toml_string (Patchbay_first_class.in_jack_to_string cable.to_jack))
           (quote_toml_string (Patchbay_first_class.wake_mode_to_string cable.wake))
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
  doc.operator_authority || doc.inserts <> [] || Patchbay_fusion_wiring.presets ~utilities:doc.utilities <> []
  || needs_operator_authority doc.cables

let authorize_write ~caller ~existing ~(candidate : patch_doc) =
  if Patchbay_fusion_wiring.presets ~utilities:candidate.utilities <> [] && not candidate.operator_authority then
    Error (Operator_authority_required "Fusion seats require operator_authority = true")
  else if candidate.inserts <> [] && not candidate.operator_authority then
    Error
      (Operator_authority_required
         "patches declaring [[inserts]] must set operator_authority = true")
  else if
    needs_operator_authority candidate.cables
    && not candidate.operator_authority
  then
    Error
      (Operator_authority_required
         (Printf.sprintf
            "patches declaring %s cables must set operator_authority = true"
            operator_cable_ports))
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
            else if needs_operator_authority candidate.cables then
              Error
                (Operator_authority_required
                   (Printf.sprintf "wiring %s cables requires Operator (CanAdmin)"
                      operator_cable_ports))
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
  | Refused_duplicate_id

let refused_reason_to_string = function
  | Refused_dir_error -> "dir_error"
  | Refused_invalid_filename -> "invalid_filename"
  | Refused_io_error -> "io_error"
  | Refused_invalid_toml -> "invalid_toml"
  | Refused_invalid_schema -> "invalid_schema"
  | Refused_invalid_graph -> "invalid_graph"
  | Refused_duplicate_id -> "duplicate_id"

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

let strip_toml_suffix filename =
  if Filename.check_suffix filename ".toml" then
    Some (String.sub filename 0 (String.length filename - 5))
  else
    None

(* Every [<id>.toml] in the patches directory read and parsed, before the
   cross-patch cycle check. [Error] is a directory that cannot be read. *)
type patch_dir_read = {
  parsed : patch_doc list;  (* sorted by id *)
  invalid_files : refused_patch list;
  unreadable_ids : refused_patch list;
}

let read_patch_dir ~config_root : (patch_dir_read, refused_patch) result =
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
      Ok
        {
          parsed =
            List.sort
              (fun (a : patch_doc) (b : patch_doc) -> String.compare a.id b.id)
              !docs;
          invalid_files = !invalid_files;
          unreadable_ids = !refused_ids;
        }

let scan_dir ~config_root =
  match read_patch_dir ~config_root with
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
      let sort_refused =
        List.sort (fun (a : refused_patch) (b : refused_patch) ->
            String.compare a.id_or_file b.id_or_file)
      in
      {
        active_patches;
        refused_patches =
          sort_refused invalid_files
          @ sort_refused (cycle_refused @ unreadable_ids);
      }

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

let cable_source_has_runtime_source ~utilities ~utility_specs
    (jack : Patchbay_first_class.out_jack) =
  Patchbay_producer.has_runtime_source ~utilities jack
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
  | Patchbay_first_class.Mod_verifier | Patchbay_first_class.Mod_fusion _
  | Patchbay_first_class.Mod_board _ | Patchbay_first_class.Mod_schedule _
  | Patchbay_first_class.Mod_addon _ | Patchbay_first_class.Mod_tool _ ->
      true

let validate_produced_cables (doc : patch_doc) =
  let utilities =
    List.map
      (fun (id, spec) -> (id, Patchbay_signal.utility_kind_of_spec spec))
      doc.utilities
  in
  let unproduced =
    List.filter_map
      (fun (cable : Patchbay_signal.cable) ->
        if
          cable_source_has_runtime_source ~utilities
            ~utility_specs:doc.utilities cable.from_jack
        then None
        else Some { cable_id = cable.id; from_jack = cable.from_jack })
      doc.cables
  in
  match unproduced with
  | [] -> Ok ()
  | _ :: _ as errs -> Error errs

(* Why a save did not write. [Save_rejected] and [Save_unproduced_cables] are
   about the patch the caller sent; [Save_storage_failed] is about the disk
   under the patches directory. *)
type storage_step = Read_patches_dir | Make_patches_dir | Write_patch_file

type save_error =
  | Save_rejected of string
  | Save_unproduced_cables of unproduced_cable list
  | Save_storage_failed of { step : storage_step; detail : string }

let save_atomic ~config_root ~caller ~existing (doc : patch_doc) =
  match validate_patch_id doc.id with
  | Error msg -> Error (Save_rejected msg)
  | Ok valid_id -> (
      let trimmed_name = String.trim doc.name in
      if String.equal trimmed_name "" then
        Error (Save_rejected "[patch].name must not be blank")
      else
        match authorize_write ~caller ~existing ~candidate:doc with
        | Error err -> Error (Save_rejected (auth_error_to_string err))
        | Ok () when doc.inserts <> [] ->
            (* Nothing runs [[inserts]] until RFC-a-patch-cable Stage 3. A
               saved hook would read as a guard that nothing applies. Patch
               files already on disk still load. *)
            Error
              (Save_rejected
                 "[[inserts]] do not run yet (RFC-a-patch-cable Stage 3), so a \
                  patch that declares them is not saved; remove [[inserts]] to \
                  save it")
        | Ok () -> (
            match check_unique_insert_ids doc.inserts with
            | Error err -> Error (Save_rejected (parse_error_to_string err))
            | Ok () -> (
                match
                  Patchbay_signal.validate_graph ~patch_id:valid_id
                    ~utilities:doc.utilities ~cables:doc.cables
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
                        let rendered = to_toml_string normalized in
                        match parse_toml ~id:valid_id rendered with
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
                                    match
                                      Patchbay_first_class.validate_turnless_cycles
                                        union_edges
                                    with
                                    | Ok () -> Ok ()
                                    | Error cycles -> (
                                        match cycles_naming ~patch_id:valid_id cycles with
                                        | [] -> Ok ()
                                        | _ :: _ as own ->
                                            Error (Save_rejected (cycles_to_string own))))
                            in
                            match union_check with
                            | Error _ as err -> err
                            | Ok () -> (
                                let dir = patches_dir ~config_root in
                                match Fs_compat.mkdir_p dir with
                                | exception Unix.Unix_error (code, _, _) ->
                                    Error
                                      (Save_storage_failed
                                         {
                                           step = Make_patches_dir;
                                           detail =
                                             Printf.sprintf "mkdir %s: %s" dir
                                               (Unix.error_message code);
                                         })
                                | exception Sys_error msg ->
                                    Error
                                      (Save_storage_failed
                                         { step = Make_patches_dir; detail = msg })
                                | () ->
                                    let path =
                                      patch_file_path ~config_root ~id:valid_id
                                    in
                                    Result.map_error
                                      (fun detail ->
                                        Save_storage_failed
                                          { step = Write_patch_file; detail })
                                      (Fs_compat.save_file_atomic path rendered))))))))
